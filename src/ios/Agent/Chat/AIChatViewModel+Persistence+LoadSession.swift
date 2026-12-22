import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// For UI, the implementation merge consecutive assistant + tool-result turns into a single
    /// ChatMessage, matching how they appeared during the live session.
    func loadSession() async {
        offloadScanCache.removeAll()
        guard let sessionId else { return }

        let sinceAppear = (CFAbsoluteTimeGetCurrent() - Self.onAppearTimestamp) * 1000
        logger.info("[SessionLoad] loadSession START T+\(String(format: "%.0f", sinceAppear))ms session=\(sessionId) msgs=\(self.messages.count)")

        let cacheState = self.messages.isEmpty ? "MISS/empty" : "HIT(msgs=\(self.messages.count))"
        logger.info("[SessionLoad] ViewModelCache \(cacheState) sid=\(sessionId.prefix(8)) suspended=\(self.streamingUIUpdatesSuspended)")

        if streamingUIUpdatesSuspended {
            logger.warning("[SessionLoad] ⚠️ re-enter with stale streamingUIUpdatesSuspended=true — clearing to unblock pending snapshot")
            setStreamingUIUpdatesSuspended(false)
        }
        let stack = Thread.callStackSymbols.prefix(10).joined(separator: " | ")
        logger.info("[ReloadTrace] loadSession() → spinner ON sid=\(sessionId.prefix(8)) callerStack=\(stack)")

        SessionBadgeStore.shared.remove(.unread, for: sessionId)
        isLoadingSession = true
        defer {
            isLoadingSession = false
            hasCompletedInitialLoad = true
        }

        toolLoopDetector.reset()

        memoryEnabled = await ChatStore.shared.getMemoryEnabled(sessionId: sessionId)
        AppLogger(category: "MemDiag").info("[MemDiag] loadSession sid=\(sessionId.prefix(8)) → vm.memoryEnabled=\(self.memoryEnabled)")

        await hydrateBotContext(for: sessionId)

        skipCompactCheck = false
        if isCompacting {
            compactTask?.cancel()
            compactTask = nil
            isCompacting = false
        }
        if showCompactBeforeSendPrompt {
            showCompactBeforeSendPrompt = false
            pendingSendText = nil
            pendingSendAttachments = []
            pendingSendIsFromComposer = false
        }

        let loadStart = CFAbsoluteTimeGetCurrent()

        let dbStart = CFAbsoluteTimeGetCurrent()
        let rawMessages: [RawMessage]
        if let remoteDeviceId {
            rawMessages = await ChatStore.shared.loadRemoteMessages(sessionId: sessionId, deviceId: remoteDeviceId)
        } else {
            rawMessages = await ChatStore.shared.loadMessages(sessionId: sessionId)
        }
        let dbElapsed = (CFAbsoluteTimeGetCurrent() - dbStart) * 1000
        lastKnownDbSortOrder = rawMessages.last?.sortOrder ?? 0
        lastKnownDbCount = rawMessages.count
        lastKnownDbOrderHash = Self.computeOrderHash(of: rawMessages)
        sessionInputTokens = 0
        sessionOutputTokens = 0
        sessionCacheReadTokens = 0
        sessionCacheWriteTokens = 0
        guard !rawMessages.isEmpty else {
            logger.info("[SessionLoad] \(sessionId) — empty session, DB query took \(String(format: "%.1f", dbElapsed))ms")
            logger.info("🔍MOUNT loadSession empty-session fallback, still mounting for \(sessionId)")
            mountPsyche(for: sessionId)
            return
        }

        let resolver = await ChatStore.shared.mediaFileURLResolver()
        logger.info("[SessionLoad] \(sessionId) — Phase 1 DB load: \(String(format: "%.1f", dbElapsed))ms (\(rawMessages.count) messages)")

        let buildStart = CFAbsoluteTimeGetCurrent()
        let phase2aStart = CFAbsoluteTimeGetCurrent()
        var loadedUIMessages: [ChatMessage] = []
        var loadedHistory: [AgentMessage] = []

        var currentAssistant: ChatMessage? = nil

        let showThinking = ProviderConfigStore.shared.inferenceConfig(for: sessionId)?.thinkingLevel.isEnabled ?? false

        for raw in rawMessages {
            var agentMsg = raw.toAgentMessage(mediaResolver: resolver)
            agentMsg.dbMessageId = raw.id
            loadedHistory.append(agentMsg)

            if raw.isInternalBridge {
                continue
            }

            if raw.role == .user && raw.isToolResultOnly {
                if let assistant = currentAssistant {
                    Self.applyToolResults(from: raw, to: assistant, mediaResolver: resolver)
                }
                continue
            }

            if raw.role == .assistant {
                if let assistant = currentAssistant {
                    let continuation = raw.toChatMessage(mediaResolver: resolver, showThinking: showThinking)
                    let textParts = raw.parts.compactMap { if case .text(let s) = $0 { return s }; return nil }
                    let textBlockSummary = continuation.blocks.enumerated().compactMap { (i, b) -> String? in
                        guard b.kind == .text else { return nil }
                        return "len=\(b.content.count)"
                    }.joined(separator: ",")
                    logger.debug("[BlocksLost] RAW-MERGE so=\(raw.sortOrder) id=\(raw.id.prefix(8)) partsCount=\(raw.parts.count) textParts=\(textParts.count) rawTextLens=[\(textParts.map { "\($0.count)" }.joined(separator: ","))] blocks=\(continuation.blocks.count) textBlocks=[\(textBlockSummary)]")
                    for block in continuation.blocks {
                        assistant.blocks.append(block)
                    }
                    if let usage = continuation.usage {
                        assistant.usage = usage
                        assistant.completedAt = continuation.completedAt
                    }
                    if continuation.error != nil {
                        logger.info("[ErrorPersist] reload: carrying error from so=\(raw.sortOrder) onto merged message")
                        assistant.error = continuation.error
                    } else if assistant.error != nil {
                        logger.info("[ErrorPersist] reload: clearing stale mid-run error at so=\(raw.sortOrder) — later assistant rows exist")
                        assistant.error = nil
                    }
                    assistant.lastSourceSortOrder = raw.sortOrder
                } else {
                    let msg = raw.toChatMessage(mediaResolver: resolver, showThinking: showThinking)
                    msg.sourceSortOrder = raw.sortOrder
                    msg.lastSourceSortOrder = raw.sortOrder
                    currentAssistant = msg
                    loadedUIMessages.append(msg)
                }
                continue
            }

            let msg = raw.toChatMessage(mediaResolver: resolver, showThinking: showThinking)
            if msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               msg.attachments.isEmpty,
               msg.blocks.isEmpty {
                if let assistant = currentAssistant {
                    Self.applyToolResults(from: raw, to: assistant, mediaResolver: resolver)
                }
                continue
            }

            // Real user message — finalize any pending assistant and start fresh
            if currentAssistant != nil {
                let chainBreakBlocks = currentAssistant!.blocks.count
                let lastTextLen = currentAssistant!.blocks.last(where: { $0.kind == .text })?.content.count ?? -1
                logger.info("[BlocksLost] MERGE-CHAIN-BREAK at so=\(raw.sortOrder) userParts=\(raw.parts.count) isToolResultOnly=\(raw.isToolResultOnly) prevAssistantBlocks=\(chainBreakBlocks) prevLastTextLen=\(lastTextLen) sid=\(sessionId.prefix(8))")
            }
            currentAssistant = nil
            msg.sourceSortOrder = raw.sortOrder
            msg.lastSourceSortOrder = raw.sortOrder
            msg.historyAnchorId = agentMsg.anchorId
            loadedUIMessages.append(msg)
        }

        for msg in loadedUIMessages where msg.role == .assistant {
            UserAskNotSentGrouping.annotate(msg.blocks)
        }

        let assistantMsgCount = loadedUIMessages.filter { $0.role == .assistant }.count
        logger.info("[BlocksLost] MERGE totalUIMessages=\(loadedUIMessages.count) assistantMessages=\(assistantMsgCount) sid=\(sessionId.prefix(8))")
        for (aIdx, aMsg) in loadedUIMessages.enumerated() where aMsg.role == .assistant {
            let textBlocks = aMsg.blocks.enumerated().compactMap { (i, b) -> String? in
                guard b.kind == .text else { return nil }
                return "[\(i)] len=\(b.content.count)"
            }
            let toolBlocks = aMsg.blocks.filter { $0.kind != .text && $0.kind != .thinking }.count
            let isLast = aIdx == loadedUIMessages.lastIndex(where: { $0.role == .assistant })
            logger.debug("[BlocksLost] MERGE assistant[\(aIdx)] totalBlocks=\(aMsg.blocks.count) textBlocks=\(textBlocks.count) toolBlocks=\(toolBlocks) isLast=\(isLast) srcSO=\(aMsg.sourceSortOrder ?? -1)...\(aMsg.lastSourceSortOrder ?? -1) blocks=[\(textBlocks.joined(separator: " "))]")
        }

        for uiMsg in loadedUIMessages {
            for block in uiMsg.blocks {
                guard let status = block.toolStatus else { continue }
                switch status {
                case .running, .streaming:
                    block.toolStatus = .cancelled
                default:
                    break
                }
            }
        }

        let phase2aElapsed = (CFAbsoluteTimeGetCurrent() - phase2aStart) * 1000

        let compactMarker = remoteDeviceId == nil ? await ChatStore.shared.latestCompactMarker(sessionId: sessionId) : nil
        self.cachedLatestMarker = compactMarker
        if let marker = compactMarker {
            logger.info("[Compact] ━━━ Phase 2.5: restore (Phase B id-first) ━━━")
            logger.info("[Compact] marker: id=\(marker.id.prefix(8)) fkmId=\(marker.firstKeptMessageId?.prefix(8) ?? "nil") bmId=\(marker.boundaryMessageId?.prefix(8) ?? "nil") lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") fkSO=\(marker.firstKeptSortOrder) compactedCount=\(marker.compactedCount) summary=\(marker.summary.count)chars createdAt=\(marker.createdAt)")
            logger.info("[Compact] DB: totalRaw=\(rawMessages.count) range=\(rawMessages.first?.sortOrder ?? -1)...\(rawMessages.last?.sortOrder ?? -1)")
            logger.info("[Compact] Memory: history=\(loadedHistory.count) uiMessages=\(loadedUIMessages.count)")
            if let lcmId = marker.lastCompactedMessageId,
               let lcmRaw = rawMessages.first(where: { $0.id == lcmId }) {
                let uiHit = loadedUIMessages.firstIndex(where: { $0.sourceSortOrder == lcmRaw.sortOrder })
                logger.info("[Compact] marker.lcmId → raw.sortOrder=\(lcmRaw.sortOrder) role=\(lcmRaw.role) → UIIdx=\(uiHit.map(String.init) ?? "MISS")")
            } else {
                logger.info("[Compact] marker.lcmId → \(marker.lastCompactedMessageId == nil ? "nil (marker has no lcmId)" : "NOT in rawMessages — orphaned id")")
            }

            let isCompactAllShape = marker.firstKeptMessageId == nil
                && marker.boundaryMessageId == nil
                && marker.lastCompactedMessageId != nil
            var boundaryMsgId: String? = marker.firstKeptMessageId ?? marker.boundaryMessageId
            var boundaryResolutionPath: String = "none"
            if let mid = boundaryMsgId, rawMessages.contains(where: { $0.id == mid }) {
                boundaryResolutionPath = (marker.firstKeptMessageId == mid) ? "firstKeptMessageId" : "boundaryMessageId"
            } else if isCompactAllShape {
                boundaryResolutionPath = "compactAll(skipLegacySortOrder)"
            } else {
                boundaryMsgId = rawMessages.first(where: { $0.sortOrder >= marker.firstKeptSortOrder })?.id
                if boundaryMsgId != nil {
                    boundaryResolutionPath = "firstKeptSortOrder(legacy)"
                } else {
                    boundaryResolutionPath = "failed"
                }
            }
            logger.info("[Compact] boundary resolution path=\(boundaryResolutionPath) resolvedMsgId=\(boundaryMsgId?.prefix(8) ?? "nil")")

            let insertIdx: Int

            if marker.version >= 2 {
                let lcmRaw = marker.lastCompactedMessageId.flatMap { id in rawMessages.first(where: { $0.id == id }) }
                if let lcmId = marker.lastCompactedMessageId, let lcmRaw,
                   let lcmUIIdx = Self.uiIndexForAnchorRaw(lcmRaw, in: loadedUIMessages) {
                    insertIdx = lcmUIIdx + 1
                    boundaryResolutionPath = "v2(lcmId)"
                    logger.info("[Compact] Phase2.5 v2 OK: divider after UIIdx=\(lcmUIIdx) (lcmId=\(lcmId.prefix(8)) raw.sortOrder=\(lcmRaw.sortOrder), UI range=[\(loadedUIMessages[lcmUIIdx].sourceSortOrder ?? -1)…\(loadedUIMessages[lcmUIIdx].lastSourceSortOrder ?? -1)]) → insertIdx=\(insertIdx)/uiCount=\(loadedUIMessages.count)")
                } else if lcmRaw == nil {
                    let historyDbIds = Set(loadedHistory.compactMap { $0.dbMessageId })
                    let healAnchor = Self.anchorByCreatedAt(in: rawMessages, markerCreatedAt: marker.createdAt, historyDbIds: historyDbIds)
                    let healUIIdx = healAnchor.flatMap { Self.uiIndexForAnchorRaw($0, in: loadedUIMessages) }
                    logger.info("[Compact] Phase2.5 v2 self-heal attempt: rawCount=\(rawMessages.count) historyDbIdsCount=\(historyDbIds.count) markerCreatedAt=\(marker.createdAt) → healAnchor=\(healAnchor?.id.prefix(8) ?? "nil") (sortOrder=\(healAnchor?.sortOrder.description ?? "nil"), createdAt=\(healAnchor?.createdAt.description ?? "nil")) → healUIIdx=\(healUIIdx?.description ?? "nil")")
                    if let healAnchor, let healUIIdx {
                        insertIdx = healUIIdx + 1
                        boundaryResolutionPath = "v2(orphan→healByCreatedAt)"
                        logger.warning("[Compact] Phase2.5 v2 self-heal: orphaned lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") → newAnchor=\(healAnchor.id.prefix(8)) (sortOrder=\(healAnchor.sortOrder)) → UIIdx=\(healUIIdx) insertIdx=\(insertIdx)")
                        let healed = Self.rewriteMarkerForHeal(marker, newAnchor: healAnchor, lastRaw: rawMessages.last)
                        await ChatStore.shared.updateCompactMarker(healed)
                        self.cachedLatestMarker = healed
                        logger.info("[Compact] Phase2.5 v2 self-heal: marker rewritten id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil")→\(healAnchor.id.prefix(8)) version=\(marker.version)→2")
                    } else {
                        logger.warning("[Compact] Phase2.5 v2 unresolved (heal failed): marker.id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") healAnchor=\(healAnchor?.id.prefix(8) ?? "nil") healUIIdx=\(healUIIdx?.description ?? "nil") — placing divider at top, no graying (use revert to clear)")
                        insertIdx = 0
                        boundaryResolutionPath = "v2(unresolved→noGray)"
                    }
                } else {
                    logger.warning("[Compact] Phase2.5 v2 unresolved (UI miss with lcmRaw present): marker.id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") raw.sortOrder=\(lcmRaw?.sortOrder ?? -1) uiCount=\(loadedUIMessages.count) — placing divider at top, no graying")
                    insertIdx = 0
                    boundaryResolutionPath = "v2(uiMiss→noGray)"
                }
            } else if boundaryMsgId == nil && marker.firstKeptMessageId == nil && marker.boundaryMessageId == nil {
                if let lcmId = marker.lastCompactedMessageId,
                   let lcmRaw = rawMessages.first(where: { $0.id == lcmId }),
                   let lcmUIIdx = loadedUIMessages.firstIndex(where: { $0.sourceSortOrder == lcmRaw.sortOrder }) {
                    insertIdx = lcmUIIdx + 1
                    boundaryResolutionPath = "compactAll(lastCompactedMessageId)"
                    logger.info("[Compact] Phase2.5 compactAll OK: divider after UIIdx=\(lcmUIIdx) (lcmId=\(lcmId.prefix(8)) raw.sortOrder=\(lcmRaw.sortOrder)) → insertIdx=\(insertIdx)/uiCount=\(loadedUIMessages.count)")
                } else {
                    let lcmIdStr = marker.lastCompactedMessageId?.prefix(8) ?? "nil"
                    let rawHit = marker.lastCompactedMessageId.flatMap { id in rawMessages.first(where: { $0.id == id }) }
                    let stage: String
                    if marker.lastCompactedMessageId == nil {
                        stage = "marker.lcmId is nil"
                    } else if rawHit == nil {
                        stage = "lcmId not in rawMessages(count=\(rawMessages.count))"
                    } else {
                        stage = "lcmId raw.sortOrder=\(rawHit!.sortOrder) not matched by any UI msg.sourceSortOrder (loadedUI.count=\(loadedUIMessages.count))"
                    }
                    let uiTail = loadedUIMessages.suffix(5).enumerated().map { (off, m) -> String in
                        let abs = loadedUIMessages.count - 5 + off
                        return "[\(abs)] role=\(m.role) sortOrder=\(m.sourceSortOrder.map(String.init) ?? "nil")"
                    }.joined(separator: " | ")
                    logger.warning("[Compact] Phase2.5 compactAll DIAG: marker.id=\(marker.id.prefix(8)) lcmId=\(lcmIdStr) reason=\(stage) uiTail5=\(uiTail)")

                    let historyDbIds = Set(loadedHistory.compactMap { $0.dbMessageId })
                    let healAnchor = Self.anchorByCreatedAt(in: rawMessages, markerCreatedAt: marker.createdAt, historyDbIds: historyDbIds)
                    let healUIIdx = healAnchor.flatMap { Self.uiIndexForAnchorRaw($0, in: loadedUIMessages) }
                    logger.info("[Compact] Phase2.5 compactAll self-heal attempt: rawCount=\(rawMessages.count) historyDbIdsCount=\(historyDbIds.count) markerCreatedAt=\(marker.createdAt) → healAnchor=\(healAnchor?.id.prefix(8) ?? "nil") (sortOrder=\(healAnchor?.sortOrder.description ?? "nil"), createdAt=\(healAnchor?.createdAt.description ?? "nil")) → healUIIdx=\(healUIIdx?.description ?? "nil")")
                    if let healAnchor, let healUIIdx {
                        insertIdx = healUIIdx + 1
                        boundaryResolutionPath = "compactAll(orphanedLcm→healByCreatedAt)"
                        logger.warning("[Compact] Phase2.5 compactAll self-heal: orphaned lcmId → newAnchor=\(healAnchor.id.prefix(8)) (sortOrder=\(healAnchor.sortOrder)) → UIIdx=\(healUIIdx) insertIdx=\(insertIdx)")
                        let healed = Self.rewriteMarkerForHeal(marker, newAnchor: healAnchor, lastRaw: rawMessages.last)
                        await ChatStore.shared.updateCompactMarker(healed)
                        self.cachedLatestMarker = healed
                        logger.info("[Compact] Phase2.5 compactAll self-heal: marker rewritten id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil")→\(healAnchor.id.prefix(8)) version=\(marker.version)→2")
                    } else {
                        let anchor = Self.uiAnchorIndexForKeptTail(
                            in: loadedUIMessages,
                            keepUserTurns: Self.compactKeepRecentUserTurns
                        )
                        insertIdx = anchor
                        boundaryResolutionPath = "compactAll(orphanedLcm→tailAnchor)"
                        logger.warning("[Compact] Phase2.5 compactAll fallback: divider before UIIdx=\(anchor) (kept=\(loadedUIMessages.count - anchor) tail messages active, \(anchor) grayed)")
                    }
                }
            } else if let mid = boundaryMsgId,
               let bmRaw = rawMessages.first(where: { $0.id == mid }),
               let bmUIIdx = loadedUIMessages.firstIndex(where: { $0.sourceSortOrder == bmRaw.sortOrder }) {
                insertIdx = bmUIIdx
            } else {
                logger.warning("[Compact] UI boundary unresolved; placing divider at top. This marker will not render a grayed zone.")
                insertIdx = 0
            }

            let compactedUICount = insertIdx
            logger.info("[Compact] UI: insertIdx=\(insertIdx) compactedUI=\(compactedUICount) totalUI=\(loadedUIMessages.count)")

            let divider = ChatMessage(role: .compactDivider, content: "\(compactedUICount) messages compacted")
            divider.compactSummary = marker.summary
            loadedUIMessages.insert(divider, at: insertIdx)
            for i in 0..<insertIdx {
                if loadedUIMessages[i].role != .systemInfo {
                    loadedUIMessages[i].isCompactedHistory = true
                }
            }

            let keptUICount = loadedUIMessages.count - insertIdx - 1
            logger.info("[Compact] History (Phase B): full-retain, loadedHistory=\(loadedHistory.count) (no trim, no summary injection)")
            logger.info("[Compact] ━━━ Phase 2.5 DONE: \(compactedUICount) compacted + divider + \(keptUICount) active ━━━")
        }

        agentHistory = loadedHistory

        lastBadgedAssistantTurnCount = loadedHistory.reduce(0) { $0 + ($1.role == .assistant ? 1 : 0) }

        let phase25Elapsed = (CFAbsoluteTimeGetCurrent() - phase2aStart) * 1000 - phase2aElapsed
        let phase2sigStart = CFAbsoluteTimeGetCurrent()

        pendingThoughtSignatures = [:]
        for raw in rawMessages {
            for part in raw.parts {
                if case .toolUse(let tu) = part, let sig = tu.thoughtSignature {
                    pendingThoughtSignatures[tu.toolUseId] = ToolCallMetadata(thoughtSignature: sig)
                }
            }
        }

        let phase2sigElapsed = (CFAbsoluteTimeGetCurrent() - phase2sigStart) * 1000

        let precacheTail = Self.coldLoadPrecacheTailMessages
        let assistantMessages = loadedUIMessages.filter { $0.role == .assistant }
        let precacheTargets = assistantMessages.count > precacheTail
            ? Array(assistantMessages.suffix(precacheTail))
            : assistantMessages
        for msg in precacheTargets {
            for block in msg.blocks where block.kind == .text && !block.content.isEmpty {
                cacheAttributedString(for: block)
            }
        }
        if assistantMessages.count > precacheTail {
            logger.info("[SessionLoad] Phase 2b tail-limited: pre-cached \(precacheTargets.count)/\(assistantMessages.count) assistant messages (older ones render lazily on scroll)")
        }

        let phase2bElapsed = (CFAbsoluteTimeGetCurrent() - buildStart) * 1000 - phase2aElapsed - phase25Elapsed - phase2sigElapsed
        let buildElapsed = (CFAbsoluteTimeGetCurrent() - buildStart) * 1000
        let restoredEstimate = estimateContextTokens()
        logger.info("[SessionLoad] \(sessionId) — Phase 2 build messages: \(String(format: "%.1f", buildElapsed))ms (\(loadedUIMessages.count) UI messages, \(loadedHistory.count) history entries, estimated ~\(restoredEstimate) context tokens)")
        logger.info("[SessionLoad] \(sessionId) — Phase 2 breakdown: [2a iterate: \(String(format: "%.1f", phase2aElapsed)) | 2.5 compact: \(String(format: "%.1f", phase25Elapsed)) | 2sig thoughts: \(String(format: "%.1f", phase2sigElapsed)) | 2b attrStr: \(String(format: "%.1f", phase2bElapsed))]ms")

        let snapshotStart = CFAbsoluteTimeGetCurrent()
        var loadedSnapshots: [ToolSnapshotItem] = []
        var toolNameById: [String: String] = [:]
        for raw in rawMessages {
            for part in raw.parts {
                if case .toolUse(let tu) = part, toolNameById[tu.toolUseId] == nil {
                    toolNameById[tu.toolUseId] = tu.name
                }
            }
        }
        for raw in rawMessages {
            for part in raw.parts {
                if case .toolResult(let tr) = part, let snap = tr.snapshot {
                    let toolName = toolNameById[tr.toolUseId] ?? "tool"
                    let finalSnap: ToolSnapshot
                    if toolName == "file_write",
                       let text = snap.text, text.hasPrefix("Wrote to ") || text.hasPrefix("Appended to ") {
                        let fileContent = Self.recoverFileWriteContent(for: tr.toolUseId, in: rawMessages)
                        if let fileContent, !fileContent.isEmpty {
                            let lines = fileContent.components(separatedBy: "\n")
                            let preview = lines.prefix(200).joined(separator: "\n")
                            finalSnap = ToolSnapshot(type: .text, text: preview, mediaRef: nil, duration: snap.duration)
                        } else {
                            finalSnap = snap
                        }
                    } else {
                        finalSnap = snap
                    }
                    loadedSnapshots.append(ToolSnapshotItem(
                        id: tr.toolUseId, toolName: toolName, snapshot: finalSnap, mediaResolver: resolver
                    ))
                }
            }
        }
        toolSnapshots = loadedSnapshots
        messages = loadedUIMessages
        markLostQueuedDelegations()
        if loadedUIMessages.contains(where: { m in m.blocks.contains { b in
            if case .lead = UserAskNotSentStore.shared.role(b.id) { return true }; return false } }) {
            trackUserAskRetry()
        }

        let lastTextLen = loadedUIMessages.last.map { m in
            m.blocks.compactMap { b -> String? in
                if case .text = b.kind { return b.content }; return nil
            }.joined(separator: " ").count
        } ?? -1
        logger.info("[SessionLoad] DB raw=\(rawMessages.count) → VM messages=\(loadedUIMessages.count) suspended=\(self.streamingUIUpdatesSuspended) lastTextLen=\(lastTextLen)")

        if let lastAssistant = loadedUIMessages.last(where: { $0.role == .assistant }) {
            let lastTextBlock = lastAssistant.blocks.last(where: { $0.kind == .text })
            let lastRawSO = rawMessages.last(where: { $0.role == .assistant })?.sortOrder ?? -1
            let lastRawTextLen = rawMessages.last(where: { $0.role == .assistant })?.parts.compactMap {
                if case .text(let s) = $0 { return s }; return nil
            }.joined().count ?? 0
            logger.info("[BlocksLost] POST-ASSIGN lastAssistant totalBlocks=\(lastAssistant.blocks.count) lastTextLen=\(lastTextBlock?.content.count ?? -1) lastRawSO=\(lastRawSO) lastRawTextLen=\(lastRawTextLen) sid=\(sessionId.prefix(8))")
        }

        for raw in rawMessages where raw.role == .assistant {
            if let u = raw.tokenUsage {
                sessionInputTokens += u.inputTokens
                sessionOutputTokens += u.outputTokens
                sessionCacheReadTokens += u.cacheReadTokens
                sessionCacheWriteTokens += u.cacheCreationTokens
            }
        }

        let snapshotElapsed = (CFAbsoluteTimeGetCurrent() - snapshotStart) * 1000
        logger.info("[SessionLoad] \(sessionId) — Phase 3 tool snapshots: \(String(format: "%.1f", snapshotElapsed))ms (\(loadedSnapshots.count) snapshots)")

        let mountStart = CFAbsoluteTimeGetCurrent()
        migrateOffloadsIfNeeded(for: sessionId)
        let migrateElapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("🔍MOUNT loadSession Phase4 calling mountPsyche for \(sessionId) (msgs=\(rawMessages.count))")
        mountPsyche(for: sessionId)
        let mountElapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("🔍MOUNT loadSession Phase4 done in \(String(format: "%.1f", mountElapsed))ms")

        if let session = await ChatStore.shared.getSession(sessionId) {
            if session.title != nil {
                titleGenAttempts = 3
            }
            cachedSessionModelId = session.modelId
        }

        ensureSessionBindingFromDefaults(sessionId: sessionId)

        recheckCanResumeFromHistory()
        publishContextUsage()
        if seedContextCalibration() {
            publishMeasuredContextUsage()
        }
        contextTierTracker.reset(to: contextUsage?.tier ?? .normal)

        let totalElapsed = (CFAbsoluteTimeGetCurrent() - loadStart) * 1000
        let totalSinceAppear = (CFAbsoluteTimeGetCurrent() - Self.onAppearTimestamp) * 1000
        logger.info("[SessionLoad] \(sessionId) — TOTAL: \(String(format: "%.1f", totalElapsed))ms T+\(String(format: "%.0f", totalSinceAppear))ms [DB: \(String(format: "%.1f", dbElapsed)) | Build: \(String(format: "%.1f", buildElapsed)) | Snapshots: \(String(format: "%.1f", snapshotElapsed)) | Mount: \(String(format: "%.1f", mountElapsed))]")
    }

}
