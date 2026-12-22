import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    func effectiveAgentHistory() -> [AgentMessage] {
        let sliced = effectiveAgentHistoryUncounted()
        return Self.effectiveHistoryFilters(sliced, agentHistoryCount: agentHistory.count, markerId: cachedLatestMarker?.id)
    }

    /// The request-side filters of effectiveAgentHistory(), moved verbatim into a static so
    /// RequestContextBuilder runs the same code: legacy bridge rows dropped, then the orphan tool-part pass
    /// (last).
    static func effectiveHistoryFilters(_ sliced: [AgentMessage], agentHistoryCount: Int, markerId: String?) -> [AgentMessage] {
        let withoutBridges = Self.droppingLegacyBridgeRows(sliced)
        if withoutBridges.count != sliced.count {
            logger.info("[Bridge] dropped \(sliced.count - withoutBridges.count) legacy bridge row(s) from the request")
        }
        let result = Self.dropOrphanedToolParts(withoutBridges, logger: logger)
        logger.info("[Compact] effectiveAgentHistory: returning \(result.count) msg(s) from agentHistory.count=\(agentHistoryCount) markerId=\(markerId?.prefix(8) ?? "nil")")
        return result
    }

    /// Bridge texts never go out again: the model learned to write that line itself.
    static func droppingLegacyBridgeRows(_ history: [AgentMessage]) -> [AgentMessage] {
        func isBridgePart(_ part: AgentContentPart) -> Bool {
            if case .text(let s) = part { return RawMessage.isInternalBridgeText(s) }
            return false
        }
        guard history.contains(where: { $0.role == .assistant && $0.parts.contains(where: isBridgePart) })
        else { return history }
        return history.compactMap { msg in
            guard msg.role == .assistant, msg.parts.contains(where: isBridgePart) else { return msg }
            var kept = msg
            kept.parts.removeAll(where: isBridgePart)
            return kept.parts.isEmpty ? nil : kept
        }
    }

    /// Last line of defence before a history slice becomes a provider request: every `toolResult`
    /// (function_call_output) must have a matching `toolUse` (function_call) somewhere in the same slice,
    /// and vice versa.
    static func pairingKey(_ id: String) -> String {
        guard let pipe = id.firstIndex(of: "|") else { return id }
        return String(id[id.startIndex..<pipe])
    }

    static func dropOrphanedToolParts(_ history: [AgentMessage], logger: AppLogger) -> [AgentMessage] {
        var toolUseIds: Set<String> = []
        var toolResultIds: Set<String> = []
        for msg in history {
            for part in msg.parts {
                switch part {
                case .toolUse(let id, _, _, _): toolUseIds.insert(Self.pairingKey(id))
                case .toolResult(let id, _, _, _, _, _, _, _, _): toolResultIds.insert(Self.pairingKey(id))
                default: break
                }
            }
        }
        let orphanedResults = toolResultIds.subtracting(toolUseIds)
        var orphanedUses = toolUseIds.subtracting(toolResultIds)

        if let last = history.last, last.role == .assistant {
            for part in last.parts {
                if case .toolUse(let id, _, _, _) = part { orphanedUses.remove(Self.pairingKey(id)) }
            }
        }

        guard !orphanedResults.isEmpty || !orphanedUses.isEmpty else { return history }

        logger.warning("[CompactDiag] orphan tool parts in OUTGOING history — repairing. orphanedOutputs=\(orphanedResults.count) [\(orphanedResults.sorted().prefix(3).joined(separator: ","))] orphanedCalls=\(orphanedUses.count) [\(orphanedUses.sorted().prefix(3).joined(separator: ","))] historyCount=\(history.count)")

        var cleaned: [AgentMessage] = []
        cleaned.reserveCapacity(history.count)
        for var msg in history {
            let kept = msg.parts.filter { part in
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    return !orphanedResults.contains(Self.pairingKey(id))
                }
                return true
            }
            if kept.isEmpty { continue }
            msg.parts = kept
            cleaned.append(msg)

            guard msg.role == .assistant else { continue }
            let unanswered = kept.compactMap { part -> (String, String)? in
                if case .toolUse(let id, let name, _, _) = part, orphanedUses.contains(Self.pairingKey(id)) {
                    return (id, name)
                }
                return nil
            }
            if !unanswered.isEmpty {
                cleaned.append(AgentMessage(
                    role: .user,
                    parts: unanswered.map { id, name in
                        AgentContentPart.toolResult(
                            id: id, name: name,
                            content: "Tool execution was interrupted by an unexpected error.",
                            isError: true
                        )
                    }
                ))
            }
        }
        return cleaned
    }

    /// The compaction slice with the frozen trim plan applied.
    func effectiveAgentHistoryUncounted() -> [AgentMessage] {
        applyFrozenTrim(compactedAgentHistory())
    }

    /// The compaction slice + summary, before any trim: what the trim planner plans on.
    func compactedAgentHistory() -> [AgentMessage] {
        var drop = warmUpDropByMarker
        let result = Self.effectiveHistory(agentHistory, marker: cachedLatestMarker,
                                           warmUpDrop: &drop, helpers: effectiveHistoryHelpers())
        if drop != warmUpDropByMarker { warmUpDropByMarker = drop }
        return result
    }

    /// The three history helpers effectiveHistory needs, bound to this view model (they read `agentHistory`
    /// and the model's context settings).
    func effectiveHistoryHelpers() -> EffectiveHistoryHelpers {
        EffectiveHistoryHelpers(
            walkBack: { self.walkBackUserTurnsBounded(anchorIdx: $0, maxUserTextTurns: $1, maxMessages: $2) },
            nthFromLastUserText: { self.indexOfNthFromLastUserText($0) },
            trimWarmUp: { self.trimWarmUpToFit($0, rest: $1, summaryText: $2) }
        )
    }

    struct EffectiveHistoryHelpers {
        let walkBack: (_ anchorIdx: Int, _ maxUserTextTurns: Int, _ maxMessages: Int) -> WalkBackResult
        let nthFromLastUserText: (_ n: Int) -> Int?
        let trimWarmUp: (_ warmUp: [AgentMessage], _ rest: [AgentMessage], _ summaryText: String) -> (kept: [AgentMessage], decided: Bool)
    }

    /// Moved verbatim from effectiveAgentHistoryUncounted(): the compaction slice + summary injection, with
    /// the view model's state passed in (history, marker, warm-up cache, helpers).
    static func effectiveHistory(_ history: [AgentMessage], marker: CompactMarker?,
                                 warmUpDrop warmUpDropByMarker: inout [String: Int],
                                 helpers: EffectiveHistoryHelpers) -> [AgentMessage] {
        func walkBackUserTurnsBounded(anchorIdx: Int, maxUserTextTurns: Int, maxMessages: Int) -> WalkBackResult {
            helpers.walkBack(anchorIdx, maxUserTextTurns, maxMessages)
        }
        func indexOfNthFromLastUserText(_ n: Int) -> Int? { helpers.nthFromLastUserText(n) }
        func trimWarmUpToFit(_ warmUp: [AgentMessage], rest: [AgentMessage], summaryText: String) -> (kept: [AgentMessage], decided: Bool) {
            helpers.trimWarmUp(warmUp, rest, summaryText)
        }
        guard let marker = marker else { return history }

        if marker.version >= 2 {
            guard let anchorId = marker.lastCompactedMessageId,
                  let anchorIdx = history.lastIndex(where: { $0.dbMessageId == anchorId }) else {
                logger.warning("[Compact] effectiveAgentHistory v2: anchorId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") not in agentHistory(count=\(history.count)) — degrading to full history (no summary)")
                return history
            }

            let preAnchorCap = 100
            let walkBack = walkBackUserTurnsBounded(
                anchorIdx: anchorIdx,
                maxUserTextTurns: Self.compactKeepRecentUserTurns,
                maxMessages: preAnchorCap
            )
            let priorIdxResolved: Int? = walkBack.priorIdx
            let priorIdx = walkBack.priorIdx ?? (anchorIdx + 1)
            if walkBack.stopReason != "userTextTargetMet" {
                logger.verbose("[CompactDiag] eAH v2 walkBack stopped: reason=\(walkBack.stopReason) priorIdx=\(priorIdx) userTextTurnsFound=\(walkBack.userTextTurnsFound) preAnchorMsgs=\(walkBack.messageCount)")
            }

            let summaryText = Self.compactSummaryWrappedText(marker.summary)

            let pinnedRequestIdx: Int? = (priorIdxResolved == nil && walkBack.stopReason == "messageCapWouldExceed")
                ? Self.lastRealUserTextIndex(in: history, upToIncluding: anchorIdx) : nil
            let preAnchorRaw: [AgentMessage]
            if let pinnedRequestIdx {
                preAnchorRaw = [history[pinnedRequestIdx]]
                logger.verbose("[CompactDiag] eAH v2 round over the \(preAnchorCap)-message cap: keeping the user's request at \(pinnedRequestIdx) verbatim")
            } else {
                preAnchorRaw = (priorIdx <= anchorIdx) ? Array(history[priorIdx...anchorIdx]) : []
            }
            var droppedToolIds: Set<String> = []
            var droppedCount = 0
            for msg in preAnchorRaw {
                for part in msg.parts {
                    if case .toolResult(let id, _, let content, _, _, _, _, _, _) = part,
                       content.count > 1000 {
                        droppedToolIds.insert(id)
                        droppedCount += 1
                    }
                }
            }
            var preAnchorPruned: [AgentMessage] = []
            preAnchorPruned.reserveCapacity(preAnchorRaw.count)
            for var msg in preAnchorRaw {
                let kept = msg.parts.filter { part in
                    switch part {
                    case .toolUse(let id, _, _, _):
                        return !droppedToolIds.contains(id)
                    case .toolResult(let id, _, _, _, _, _, _, _, _):
                        return !droppedToolIds.contains(id)
                    default:
                        return true
                    }
                }
                if kept.isEmpty { continue }
                msg.parts = kept
                preAnchorPruned.append(msg)
            }
            if droppedCount > 0 {
                logger.verbose("[CompactDiag] eAH v2 preAnchor prune: dropped \(droppedCount) toolResult(>1kc) + paired toolUse, \(preAnchorRaw.count - preAnchorPruned.count) messages emptied; pruned slice=\(preAnchorPruned.count)")
            }

            while let first = preAnchorPruned.first, first.role != .user {
                preAnchorPruned.removeFirst()
            }

            let postAnchor = (anchorIdx + 1) < history.count
                ? Array(history[(anchorIdx + 1)...])
                : []

            if pinnedRequestIdx != nil {
            } else if let drop = warmUpDropByMarker[marker.id] {
                preAnchorPruned = Array(preAnchorPruned.dropFirst(min(drop, preAnchorPruned.count)))
            } else {
                let fitted = trimWarmUpToFit(preAnchorPruned, rest: postAnchor, summaryText: summaryText)
                if fitted.decided {
                    warmUpDropByMarker[marker.id] = preAnchorPruned.count - fitted.kept.count
                }
                preAnchorPruned = fitted.kept
            }

            var result: [AgentMessage] = []
            result.append(contentsOf: preAnchorPruned)

            let preAnchorCountSent = preAnchorPruned.count
            let postAnchorCount = postAnchor.count
            let priorIdxSource = priorIdxResolved == nil ? "fallback=0(<\(Self.compactKeepRecentUserTurns) user-text turns before anchor)" : "userTextWalkBack(N=\(Self.compactKeepRecentUserTurns))"
            let preAnchorRawCount = max(0, anchorIdx - priorIdx + 1)
            logger.verbose("[CompactDiag] eAH v2 slice: priorIdx=\(priorIdx) anchorIdx=\(anchorIdx) agentHistory.count=\(history.count) → preAnchorRaw=\(preAnchorRawCount) preAnchorSent=\(preAnchorCountSent) postAnchor=\(postAnchorCount) summaryChars=\(marker.summary.count) priorIdxSource=\(priorIdxSource) markerId=\(marker.id.prefix(8))")
            let preAnchorTags = preAnchorPruned.map { msg -> String in
                let dbId = msg.dbMessageId?.prefix(8) ?? "----"
                return "\(msg.role.rawValue)/db=\(dbId)"
            }
            let postAnchorTags = postAnchor.enumerated().map { (off, m) -> String in
                "\(anchorIdx + 1 + off):\(m.role.rawValue)"
            }
            logger.verbose("[CompactDiag] eAH v2 layout: preAnchorSent=[\(preAnchorTags.joined(separator: ","))] | SUMMARY injected into first postAnchor user | postAnchorAbsIdx=[\(postAnchorTags.joined(separator: ","))]")

            if let firstUserOffset = postAnchor.firstIndex(where: { $0.role == .user }) {
                if firstUserOffset > 0 {
                    result.append(contentsOf: postAnchor[0..<firstUserOffset])
                }
                var injected = postAnchor[firstUserOffset]
                if let lastToolResult = injected.parts.lastIndex(where: {
                    if case .toolResult = $0 { return true }; return false
                }) {
                    injected.parts.insert(.text(summaryText), at: lastToolResult + 1)
                } else {
                    injected.parts.insert(.text(summaryText), at: 0)
                }
                result.append(injected)
                if firstUserOffset + 1 < postAnchor.count {
                    result.append(contentsOf: postAnchor[(firstUserOffset + 1)...])
                }
            } else {
                result.append(contentsOf: postAnchor)
                result.append(AgentMessage(role: .user, parts: [.text(summaryText)]))
            }

            return result
        }

        if let fkmId = marker.firstKeptMessageId ?? marker.boundaryMessageId,
           let keepStart = history.firstIndex(where: { $0.dbMessageId == fkmId }) {
            let summaryMsg = Self.summaryAsAgentMessage(marker.summary)
            var result: [AgentMessage] = [summaryMsg]
            result.append(contentsOf: history[keepStart...])
            return result
        }
        if marker.firstKeptMessageId == nil && marker.boundaryMessageId == nil {
            let summaryMsg = Self.summaryAsAgentMessage(marker.summary)
            var result: [AgentMessage] = [summaryMsg]

            if let lcmId = marker.lastCompactedMessageId,
               let lcmIdx = history.lastIndex(where: { $0.dbMessageId == lcmId }) {
                if lcmIdx + 1 < history.count {
                    result.append(contentsOf: history[(lcmIdx + 1)...])
                }
                return result
            }


            let withDbId = history.filter { $0.dbMessageId != nil }.count
            let tailSlice = history.suffix(5).enumerated().map { (offset, m) -> String in
                let absoluteIdx = history.count - 5 + offset
                let preview: String = m.parts.first.map { part -> String in
                    switch part {
                    case .text(let t):                 return "text(\(t.prefix(40)))"
                    case .toolUse(_, let name, _, _):     return "tool_use(\(name))"
                    case .toolResult(let id, _, _, _, _, _, _, _, _): return "tool_result(id=\(id.prefix(8)))"
                    case .imageData:                   return "imageData"
                    }
                } ?? "(empty)"
                return "[\(absoluteIdx)] role=\(m.role) dbId=\(m.dbMessageId?.prefix(8) ?? "nil") \(preview)"
            }.joined(separator: " | ")
            logger.warning("[Compact] effectiveAgentHistory DIAG: marker.id=\(marker.id.prefix(8)) marker.lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") agentHistory.count=\(history.count) entriesWithDbId=\(withDbId) tail5=\(tailSlice)")

            if let nthIdx = indexOfNthFromLastUserText(Self.compactKeepRecentUserTurns) {
                result.append(contentsOf: history[nthIdx...])
                logger.warning("[Compact] effectiveAgentHistory: lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") not in agentHistory(count=\(history.count)); falling back to last \(Self.compactKeepRecentUserTurns) user turns (anchorIdx=\(nthIdx), kept=\(history.count - nthIdx))")
            } else {
                result.append(contentsOf: history)
                logger.warning("[Compact] effectiveAgentHistory: lcmId unresolved AND <\(Self.compactKeepRecentUserTurns) user turns in agentHistory(count=\(history.count)); falling back to full history")
            }
            return result
        }
        logger.warning("[Compact] effectiveAgentHistory: marker id=\(marker.id.prefix(8)) unresolvable in agentHistory — returning full history")
        return history
    }

    /// Persist an agent message to DB.
    @discardableResult
    func persistAgentMessage(_ msg: AgentMessage, tokenUsage: TokenUsage? = nil, snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:], thoughtSignatures: [String: String] = [:], reasoningContent: String? = nil, streamInterruptCount: Int = 0, modelEntryId: String? = nil, pastedParts: [String: [ContentPart]] = [:]) async -> String? {
        let sid = self.sessionId ?? "nil"
        logger.info("[Persist] enter sid=\(sid.prefix(8)) role=\(msg.role.rawValue) parts=\(msg.parts.count)")
        guard let raw = await buildRawMessage(msg, tokenUsage: tokenUsage, snapshots: snapshots, thoughtSignatures: thoughtSignatures, reasoningContent: reasoningContent, streamInterruptCount: streamInterruptCount, modelEntryId: modelEntryId, pastedParts: pastedParts) else {
            logger.warning("[Persist] buildRawMessage returned nil sid=\(sid.prefix(8)) role=\(msg.role.rawValue) — NOT WRITTEN")
            return nil
        }
        logger.info("[Persist] built raw.sid=\(raw.sessionId.prefix(8)) raw.id=\(raw.id.prefix(8)) role=\(raw.role.rawValue)")
        await ChatStore.shared.appendMessage(raw)
        let stats = await ChatStore.shared.sessionWriteStats(sessionId: raw.sessionId)
        logger.info("[Persist] post-write sid=\(raw.sessionId.prefix(8)) dbCount=\(stats.count) dbMaxSortOrder=\(stats.maxSortOrder)")
        lastKnownDbSortOrder += 1
        lastKnownDbCount = min(lastKnownDbCount + 1, stats.count)
        return raw.id
    }

    /// Persist (or clear, when `error == nil`) the device-local error string for the CURRENT assistant
    /// turn, so the indicator survives session reload / app restart.
    func persistErrorInfo(_ error: String?) async {
        var thisTurnHasRow = true
        if error != nil {
            let turnStart = Self.currentTurnStartIndex(in: agentHistory)
            thisTurnHasRow = agentHistory.indices.contains {
                $0 >= turnStart && agentHistory[$0].role == .assistant && agentHistory[$0].dbMessageId != nil
            }
        }
        if thisTurnHasRow,
           let dbId = agentHistory.last(where: { $0.role == .assistant && $0.dbMessageId != nil })?.dbMessageId {
            let ok = await ChatStore.shared.updateMessageErrorInfo(messageId: dbId, errorInfo: error)
            logger.info("[ErrorPersist] wrote error_info to msg=\(dbId.prefix(8)) cleared=\(error == nil) ok=\(ok)")
            return
        }

        guard let error else {
            logger.info("[ErrorPersist] skip clear — no persisted assistant row")
            return
        }

        guard sessionId != nil else {
            logger.info("[ErrorPersist] skip — no sessionId (draft)")
            return
        }

        let carrier = AgentMessage(role: .assistant, parts: [])
        guard let newId = await persistAgentMessage(carrier) else {
            logger.warning("[ErrorPersist] failed to persist error-carrier assistant row")
            return
        }
        var stamped = carrier
        stamped.dbMessageId = newId
        agentHistory.append(stamped)

        let ok = await ChatStore.shared.updateMessageErrorInfo(messageId: newId, errorInfo: error)
        logger.info("[ErrorPersist] created carrier row msg=\(newId.prefix(8)) for early failure ok=\(ok)")
    }

}
