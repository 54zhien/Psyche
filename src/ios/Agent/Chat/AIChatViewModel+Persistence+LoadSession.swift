import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// For UI, we merge consecutive assistant + tool-result turns into a single ChatMessage,
    /// matching how they appeared during the live session.
    func loadSession() async {
        // [T-offload-scan-cache] Per-session caches belong to the session they
        // were computed for; drop them up front (including before the empty-
        // session early return) so switching sessions never retains stale state.
        offloadScanCache.removeAll()
        warmUpDropByMarker.removeAll()
        trimOffloadPaths.removeAll()
        pendingThoughtSignatures.removeAll()
        guard let sessionId else { return }

        let sinceAppear = (CFAbsoluteTimeGetCurrent() - Self.onAppearTimestamp) * 1000
        logger.info("[SessionLoad] loadSession START T+\(String(format: "%.0f", sinceAppear))ms session=\(sessionId) msgs=\(self.messages.count)")

        // [T-ios-scroll-suspend-leak] This vm may be re-entered via a cached VM
        // (ViewModelCache HIT) that still carries `messages` from a prior view of
        // this session. Annotate that state — a HIT with a non-empty `messages`
        // is exactly the reload path where a stale scroll-suspend would freeze the
        // UI on the pre-switch snapshot.
        let cacheState = self.messages.isEmpty ? "MISS/empty" : "HIT(msgs=\(self.messages.count))"
        logger.info("[SessionLoad] ViewModelCache \(cacheState) sid=\(sessionId.prefix(8)) suspended=\(self.streamingUIUpdatesSuspended)")

        // [T-ios-scroll-suspend-leak] Clear any scroll-induced suspend that leaked
        // from a previous view of this (or another) session. `scrollViewWillBeginDragging`
        // sets streamingUIUpdatesSuspended=true; if the user switches away or
        // backgrounds before scroll deceleration settles, `scrollViewDidEndDecelerating`
        // never fires (the collection view left the window), `setSuspendedForTransition`
        // only touches the outgoing vm, and `resumeAllStreamingUI` only runs on
        // foreground return — so the flag stays true and the Coordinator's pending
        // snapshot can never flush. Re-entering the session (this path) is the
        // guaranteed chokepoint: clear it here so the UI re-shows with fresh content.
        if streamingUIUpdatesSuspended {
            logger.warning("[SessionLoad] ⚠️ re-enter with stale streamingUIUpdatesSuspended=true — clearing to unblock pending snapshot")
            setStreamingUIUpdatesSuspended(false)
        }
        // [ReloadTrace] Caller stack at the spinner-on moment. UIKit
        // backtrace on device is unsymbolicated but the offsets are
        // enough to disambiguate whether the spinner came from a sync
        // inbound, AIChatView.onAppear, force-pull, or some unrelated
        // SwiftUI body re-evaluation.
        let stack = Thread.callStackSymbols.prefix(10).joined(separator: " | ")
        logger.info("[ReloadTrace] loadSession() → spinner ON sid=\(sessionId.prefix(8)) callerStack=\(stack)")

        // [T-psycheurl-wrong-active-session] Deliberately NOT setting
        // Self.activeSessionId here: loadSession also runs for sessions the
        // user is NOT looking at (debug RPC, sync-triggered reloads, share
        // flows). The global means "session whose chat UI is frontmost" and is
        // written only by AIChatView (onAppear + sessionId onChange) — a
        // background write here made every relative psyche:// resolution (tap
        // preview, bubble thumbnails, edit-box images) land in the wrong
        // session's directory ("无法找到" / broken previews).
        // [T-ios-session-unread-badge] Opening the session reads its new message,
        // so clear the transient red "unread" dot. Only `.unread` is removed; the
        // `.paused` entry (a different concern) is left to its canResume-driven
        // lifecycle below.
        SessionBadgeStore.shared.remove(.unread, for: sessionId)
        // [T-session-paused-badge-active-false-positive] No clear-on-open here:
        // merely opening an interrupted session doesn't resolve it. The PAUSED
        // badge is driven by `canResume` (AIChatViewModel's canResume didSet) —
        // the interrupted-loop detection later in this method sets canResume,
        // which raises/keeps the badge; resolving (Resume / new turn) clears it.
        isLoadingSession = true
        defer {
            isLoadingSession = false
            hasCompletedInitialLoad = true
        }

        // Loop detector state is per-runtime; reload of a session clears it.
        toolLoopDetector.reset()

        // Load persisted memory-write toggle
        memoryEnabled = await ChatStore.shared.getMemoryEnabled(sessionId: sessionId)
        // [T-memory-enabled-new-session-bug DIAG] confirm loadSession set
        // vm.memoryEnabled from the DB/global default, and which session.
        AppLogger(category: "MemDiag").info("[MemDiag] loadSession sid=\(sessionId.prefix(8)) → vm.memoryEnabled=\(self.memoryEnabled)")

        // [WP-4] Bind the Bot BEFORE the empty-session early return below:
        // a brand-new segment (Part 1, or a `/new-part` segment) has no
        // messages yet, and still needs its persona, filesystem isolation and
        // seeded model/thinking config ready before the user's first send.
        await hydrateBotContext(for: sessionId)

        // Clear stale compact/pending state from previous lifecycle.
        // Await the cancelled compaction task so any in-flight DB write /
        // defer cleanup finishes before loadMessages reads the database.
        skipCompactCheck = false
        if isCompacting || compactTask != nil {
            let oldCompact = compactTask
            compactTask = nil
            oldCompact?.cancel()
            await oldCompact?.value
            isCompacting = false
        }
        if showCompactBeforeSendPrompt {
            showCompactBeforeSendPrompt = false
            pendingSendText = nil
            pendingSendAttachments = []
            pendingSendIsFromComposer = false
        }

        let loadStart = CFAbsoluteTimeGetCurrent()

        // Phase 1: Load raw messages from DB
        let dbStart = CFAbsoluteTimeGetCurrent()
        let rawMessages: [RawMessage]
        if let remoteDeviceId {
            rawMessages = await ChatStore.shared.loadRemoteMessages(sessionId: sessionId, deviceId: remoteDeviceId)
        } else {
            if !isProcessing && conversationInputs.entries.isEmpty {
                await ChatStore.shared.recoverConversationInputs(sessionId: sessionId)
            }
            rawMessages = await ChatStore.shared.loadMessages(sessionId: sessionId)
        }
        let dbElapsed = (CFAbsoluteTimeGetCurrent() - dbStart) * 1000
        // Track the highest sortOrder and count so iCloud sync reload triggers for new or removed messages.
        lastKnownDbSortOrder = rawMessages.last?.sortOrder ?? 0
        lastKnownDbCount = rawMessages.count
        // ...and the order hash, from the same rows. Left at its old value (0 on
        // a fresh view model), the first reload after a load could not tell a
        // reorder from "no baseline yet" (hasReorderedMessages requires != 0).
        lastKnownDbOrderHash = Self.computeOrderHash(of: rawMessages)
        // [T-ios-token-usage-reload-per-iteration] Zero the session token
        // accumulators BEFORE the empty-session early return below, so switching
        // this vm from a non-empty session to an empty one doesn't leave the old
        // session's totals stranded in the sheet. Rebuilt from rawMessages further
        // down for non-empty sessions. loadSession can run repeatedly for one vm
        // (reopen, sync catch-up), and these are never zeroed elsewhere — without
        // this a reopened session would double-count on each reload.
        sessionInputTokens = 0
        sessionOutputTokens = 0
        sessionCacheReadTokens = 0
        sessionCacheWriteTokens = 0
        guard !rawMessages.isEmpty else {
            logger.info("[SessionLoad] \(sessionId) — empty session, DB query took \(String(format: "%.1f", dbElapsed))ms")
            // Still mount psyche even for empty sessions so /var/psyche works in terminal
            logger.info("🔍MOUNT loadSession empty-session fallback, still mounting for \(sessionId)")
            mountPsyche(for: sessionId)
            return
        }

        let resolver = await ChatStore.shared.mediaFileURLResolver()
        logger.info("[SessionLoad] \(sessionId) — Phase 1 DB load: \(String(format: "%.1f", dbElapsed))ms (\(rawMessages.count) messages)")

        // Phase 2: Build UI messages and agent history
        let buildStart = CFAbsoluteTimeGetCurrent()
        let phase2aStart = CFAbsoluteTimeGetCurrent()
        var loadedUIMessages: [ChatMessage] = []
        var loadedHistory: [AgentMessage] = []

        // The current merged assistant ChatMessage (accumulates blocks across loop iterations)
        var currentAssistant: ChatMessage? = nil

        // Determine whether thinking blocks should be shown based on session config
        let showThinking = ProviderConfigStore.shared.inferenceConfig(for: sessionId)?.thinkingLevel.isEnabled ?? false

        for raw in rawMessages {
            // Always rebuild agent history (every message matters for API context).
            // Phase B: stamp the DB row id into dbMessageId so compact can resolve
            // boundaries by id after restore.
            var agentMsg = raw.toAgentMessage(mediaResolver: resolver)
            agentMsg.dbMessageId = raw.id
            loadedHistory.append(agentMsg)

            // [T-bridge-message-ui-leak] The #579 role-alternation bridge is
            // LLM-context-only: it stays in loadedHistory (appended above, so
            // the …user(tool_result) → assistant(bridge) → user(queued)…
            // sequence survives reload) but must never surface as a chat
            // bubble. Without this skip it either merged into the previous
            // assistant message's blocks or rendered standalone after app
            // restart. currentAssistant is deliberately left untouched — the
            // bridge is invisible, so it must not affect the merge chain
            // either (the queued user message that follows breaks it anyway).
            if raw.isInternalBridge {
                continue
            }

            if raw.role == .user && raw.isToolResultOnly {
                // Tool-result user messages: apply results to the current assistant's tool blocks
                if let assistant = currentAssistant {
                    Self.applyToolResults(from: raw, to: assistant, mediaResolver: resolver)
                }
                // Don't create a UI message for tool results
                continue
            }

            if raw.role == .assistant {
                if let assistant = currentAssistant {
                    // Continuation of an agent loop — append new blocks to
                    // existing assistant message AND extend the source-sort
                    // range so compact-marker resolution can map raw[i] back
                    // to this merged UI row even when i is mid-stream.
                    let continuation = raw.toChatMessage(mediaResolver: resolver, showThinking: showThinking)
                    let textParts = raw.parts.compactMap { if case .text(let s) = $0 { return s }; return nil }
                    let textBlockSummary = continuation.blocks.enumerated().compactMap { (i, b) -> String? in
                        guard b.kind == .text else { return nil }
                        return "len=\(b.content.count)"
                    }.joined(separator: ",")
                    // [T-log-noise-privacy 2026-07-18] info → debug: fires once
                    // per raw assistant row on EVERY session load.
                    logger.debug("[BlocksLost] RAW-MERGE so=\(raw.sortOrder) id=\(raw.id.prefix(8)) partsCount=\(raw.parts.count) textParts=\(textParts.count) rawTextLens=[\(textParts.map { "\($0.count)" }.joined(separator: ","))] blocks=\(continuation.blocks.count) textBlocks=[\(textBlockSummary)]")
                    for block in continuation.blocks {
                        assistant.blocks.append(block)
                    }
                    if let usage = continuation.usage {
                        assistant.usage = usage
                        // [T-usage-capsule-time] Carry the completion clock with
                        // the usage it belongs to. These two are written as a
                        // pair (live: both set when the turn is declared
                        // finished; reload: both set from the same row), and the
                        // capsule renders the clock INSIDE the usage capsule —
                        // so a merge that moved one without the other produced a
                        // capsule with the later row's numbers and no time at
                        // all, which is exactly what was reported.
                        //
                        // Last-writer-wins, matching `usage`: a merged bubble
                        // shows one agent run, and the run finished when its
                        // FINAL row finished. Taking the first row's time would
                        // report the moment the loop's opening turn ended, which
                        // for a long run is minutes early.
                        assistant.completedAt = continuation.completedAt
                    }
                    // [T-error-persist-retry-clear-ios] Resolve stale-vs-genuine
                    // persisted errors across a merged agent run. A persisted
                    // error_info always sits on the row that was LAST at stall
                    // time; if further assistant rows follow, the loop provably
                    // progressed past that error (a retry succeeded), so the
                    // banner is stale — clear it rather than showing a red error
                    // mid-way through a visibly completed conversation (observed
                    // on device: DeepSeek stream stalled silently, watchdog
                    // persisted the error, retry() resumed and finished, reload
                    // re-materialised the banner from the orphaned row). A
                    // NEWER row's error wins in the other direction: a run that
                    // genuinely ends in a stall keeps its banner because the
                    // final row carries it (this also fixes the inverse bug
                    // where a mid-run continuation row's error was silently
                    // dropped by this merge and the banner vanished on reload).
                    if continuation.error != nil {
                        logger.info("[ErrorPersist] reload: carrying error from so=\(raw.sortOrder) onto merged message")
                        assistant.error = continuation.error
                    } else if assistant.error != nil {
                        logger.info("[ErrorPersist] reload: clearing stale mid-run error at so=\(raw.sortOrder) — later assistant rows exist")
                        assistant.error = nil
                    }
                    assistant.lastSourceSortOrder = raw.sortOrder
                } else {
                    // First assistant message in this turn
                    let msg = raw.toChatMessage(mediaResolver: resolver, showThinking: showThinking)
                    msg.sourceSortOrder = raw.sortOrder
                    msg.lastSourceSortOrder = raw.sortOrder
                    currentAssistant = msg
                    loadedUIMessages.append(msg)
                }
                continue
            }

            // [T-invisible-user-row-merge] A user row that renders nothing — the
            // app's own mid-loop `<system-reminder>` (the persona reminder,
            // persisted as its own row between a tool result and the next
            // assistant row) — is not the user speaking. It used to end the
            // merge chain here, so on reload one agent run came back as TWO
            // assistant messages with nothing visible between them: the list
            // looked unchanged, but anything per-message (tool-call folding)
            // saw two halves. Live, that run is one message. Skip it before
            // the chain break, not after.
            //
            // Its tool results, if any, go to the open message's calls exactly
            // as a tool-result-only row's do. A tool-result row that also
            // carries a hidden note (the image-budget reminder appended in the
            // agent loop) is not `isToolResultOnly`, so it lands here, and its
            // results used to reach no card: every call it answered reloaded
            // as "cancelled" with no output.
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
                // [T-log-noise-privacy 2026-07-18] Log the tail LENGTH, not the
                // tail text — message content must not land in log files.
                let lastTextLen = currentAssistant!.blocks.last(where: { $0.kind == .text })?.content.count ?? -1
                logger.info("[BlocksLost] MERGE-CHAIN-BREAK at so=\(raw.sortOrder) userParts=\(raw.parts.count) isToolResultOnly=\(raw.isToolResultOnly) prevAssistantBlocks=\(chainBreakBlocks) prevLastTextLen=\(lastTextLen) sid=\(sessionId.prefix(8))")
            }
            currentAssistant = nil
            msg.sourceSortOrder = raw.sortOrder
            msg.lastSourceSortOrder = raw.sortOrder
            // [T-edit-anchor-link] Bubble and entry come from the same row.
            msg.historyAnchorId = agentMsg.anchorId
            loadedUIMessages.append(msg)
        }

        // [T-user-ask-notsent-merge] Not-sent user_ask runs, now that every
        // tool result has set its block's status.
        for msg in loadedUIMessages where msg.role == .assistant {
            UserAskNotSentGrouping.annotate(msg.blocks)
        }

        // [BlocksLost] MERGE TRACE — log every text block of the last assistant
        // message so we can confirm whether the final 839-char (or whatever)
        // block actually made it through the merge.
        let assistantMsgCount = loadedUIMessages.filter { $0.role == .assistant }.count
        logger.info("[BlocksLost] MERGE totalUIMessages=\(loadedUIMessages.count) assistantMessages=\(assistantMsgCount) sid=\(sessionId.prefix(8))")
        // [T-log-noise-privacy 2026-07-18] Per-assistant / per-block trace rows
        // demoted to debug (they fire for EVERY assistant message on EVERY
        // session load — hundreds of info lines for a long session), and the
        // block descriptors carry lengths only: the old head/tail excerpts put
        // 40 chars of message content per block into the log files.
        for (aIdx, aMsg) in loadedUIMessages.enumerated() where aMsg.role == .assistant {
            let textBlocks = aMsg.blocks.enumerated().compactMap { (i, b) -> String? in
                guard b.kind == .text else { return nil }
                return "[\(i)] len=\(b.content.count)"
            }
            let toolBlocks = aMsg.blocks.filter { $0.kind != .text && $0.kind != .thinking }.count
            let isLast = aIdx == loadedUIMessages.lastIndex(where: { $0.role == .assistant })
            logger.debug("[BlocksLost] MERGE assistant[\(aIdx)] totalBlocks=\(aMsg.blocks.count) textBlocks=\(textBlocks.count) toolBlocks=\(toolBlocks) isLast=\(isLast) srcSO=\(aMsg.sourceSortOrder ?? -1)...\(aMsg.lastSourceSortOrder ?? -1) blocks=[\(textBlocks.joined(separator: " "))]")
        }

        // Finalize any tool blocks still seeded as .running / .streaming — these
        // are orphaned tool_uses whose tool_result user message was never
        // persisted (app killed / run cancelled mid-flight). Mark them .cancelled
        // so the UI no longer shows a spinner forever.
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

        // Phase 2.5 (Phase B): Apply compact marker if present.
        //
        // New model: marker.firstKeptMessageId is the authoritative boundary. agentHistory
        // is NOT trimmed — it stays full and summary injection is moved to effectiveAgentHistory()
        // at inference time. Here we only:
        //   1. Locate the UI boundary for the divider
        //   2. Gray all UI messages before the divider
        //
        // Fallback chain for legacy markers (no firstKeptMessageId):
        //   firstKeptMessageId → boundaryMessageId → firstKeptSortOrder
        let compactMarker = remoteDeviceId == nil ? await ChatStore.shared.latestCompactMarker(sessionId: sessionId) : nil
        self.cachedLatestMarker = compactMarker
        if let marker = compactMarker {
            logger.info("[Compact] ━━━ Phase 2.5: restore (Phase B id-first) ━━━")
            logger.info("[Compact] marker: id=\(marker.id.prefix(8)) fkmId=\(marker.firstKeptMessageId?.prefix(8) ?? "nil") bmId=\(marker.boundaryMessageId?.prefix(8) ?? "nil") lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") fkSO=\(marker.firstKeptSortOrder) compactedCount=\(marker.compactedCount) summary=\(marker.summary.count)chars createdAt=\(marker.createdAt)")
            logger.info("[Compact] DB: totalRaw=\(rawMessages.count) range=\(rawMessages.first?.sortOrder ?? -1)...\(rawMessages.last?.sortOrder ?? -1)")
            logger.info("[Compact] Memory: history=\(loadedHistory.count) uiMessages=\(loadedUIMessages.count)")
            // Diag: locate marker.lcmId in rawMessages so we can see the exact
            // sortOrder that needs to match a UI msg.sourceSortOrder later.
            if let lcmId = marker.lastCompactedMessageId,
               let lcmRaw = rawMessages.first(where: { $0.id == lcmId }) {
                let uiHit = loadedUIMessages.firstIndex(where: { $0.sourceSortOrder == lcmRaw.sortOrder })
                logger.info("[Compact] marker.lcmId → raw.sortOrder=\(lcmRaw.sortOrder) role=\(lcmRaw.role) → UIIdx=\(uiHit.map(String.init) ?? "MISS")")
            } else {
                logger.info("[Compact] marker.lcmId → \(marker.lastCompactedMessageId == nil ? "nil (marker has no lcmId)" : "NOT in rawMessages — orphaned id")")
            }

            // --- Resolve boundary messageId with priority: firstKeptMessageId → boundaryMessageId → sortOrder ---
            //
            // sortOrder fallback is SKIPPED when this is a compactAll-shape
            // marker (both firstKeptMessageId and boundaryMessageId are nil
            // but lastCompactedMessageId is set). For those markers,
            // firstKeptSortOrder was written as a past-end sentinel at
            // compact time — using it as a real boundary today (after the
            // session has grown past that sortOrder) silently points at a
            // coincidental row and bypasses the compactAll/v2 branches that
            // would otherwise heal via createdAt. Spec: compactAll markers
            // are anchored by lcmId alone.
            let isCompactAllShape = marker.firstKeptMessageId == nil
                && marker.boundaryMessageId == nil
                && marker.lastCompactedMessageId != nil
            var boundaryMsgId: String? = marker.firstKeptMessageId ?? marker.boundaryMessageId
            var boundaryResolutionPath: String = "none"
            if let mid = boundaryMsgId, rawMessages.contains(where: { $0.id == mid }) {
                boundaryResolutionPath = (marker.firstKeptMessageId == mid) ? "firstKeptMessageId" : "boundaryMessageId"
            } else if isCompactAllShape {
                // Leave boundaryMsgId nil so the compactAll branch (which
                // resolves via lcmId + createdAt heal) takes over.
                boundaryResolutionPath = "compactAll(skipLegacySortOrder)"
            } else {
                // Legacy fallback: use sort_order. This path is best-effort on broken data.
                boundaryMsgId = rawMessages.first(where: { $0.sortOrder >= marker.firstKeptSortOrder })?.id
                if boundaryMsgId != nil {
                    boundaryResolutionPath = "firstKeptSortOrder(legacy)"
                } else {
                    boundaryResolutionPath = "failed"
                }
            }
            logger.info("[Compact] boundary resolution path=\(boundaryResolutionPath) resolvedMsgId=\(boundaryMsgId?.prefix(8) ?? "nil")")

            // --- UI graying: locate divider position. ---
            //
            // Resolution order:
            //   1) compactAll marker (no firstKept/boundaryMessageId): use
            //      lastCompactedMessageId. The kept tail (last N user turns +
            //      tool/assistant follow-ups) sits AFTER the divider; only
            //      messages up to and including lastCompactedMessageId are
            //      grayed. If lcmId is missing (legacy marker), fall back to
            //      "gray everything" so behavior matches old builds.
            //   2) compactBefore marker (firstKept/boundaryMessageId set):
            //      divider goes BEFORE that boundary message (boundary is
            //      first kept/active).
            //   3) Total failure: divider at top, no graying.
            let insertIdx: Int

            // ─── v2 markers (id-only model) ───────────────────────────
            // Single source of truth: lastCompactedMessageId. Divider
            // sits AFTER that UI row; everything before is grayed; the
            // active anchor + new messages live below.
            if marker.version >= 2 {
                // Match by INCLUSIVE source-sort-order range. Phase 2 may have
                // folded multiple raw assistant continuation rows into a
                // single UI message — its sourceSortOrder is the FIRST raw's
                // sortOrder, lastSourceSortOrder is the LAST. The marker's
                // anchor can sit anywhere inside that range and still belongs
                // to that UI message.
                let lcmRaw = marker.lastCompactedMessageId.flatMap { id in rawMessages.first(where: { $0.id == id }) }
                if let lcmId = marker.lastCompactedMessageId, let lcmRaw,
                   let lcmUIIdx = Self.uiIndexForAnchorRaw(lcmRaw, in: loadedUIMessages) {
                    insertIdx = lcmUIIdx + 1
                    boundaryResolutionPath = "v2(lcmId)"
                    logger.info("[Compact] Phase2.5 v2 OK: divider after UIIdx=\(lcmUIIdx) (lcmId=\(lcmId.prefix(8)) raw.sortOrder=\(lcmRaw.sortOrder), UI range=[\(loadedUIMessages[lcmUIIdx].sourceSortOrder ?? -1)…\(loadedUIMessages[lcmUIIdx].lastSourceSortOrder ?? -1)]) → insertIdx=\(insertIdx)/uiCount=\(loadedUIMessages.count)")
                } else if lcmRaw == nil {
                    // lcmId genuinely orphaned (id not in rawMessages at all).
                    // Heal by createdAt. We deliberately do NOT heal when
                    // lcmRaw is present but UI failed to map it — that's a
                    // UI-fold edge case, not a corrupt marker, and rewriting
                    // would silently shrink the grayed range.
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
                        // createdAt fallback failed (no qualifying raw predates
                        // the marker). Place divider at top, no graying.
                        logger.warning("[Compact] Phase2.5 v2 unresolved (heal failed): marker.id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") healAnchor=\(healAnchor?.id.prefix(8) ?? "nil") healUIIdx=\(healUIIdx?.description ?? "nil") — placing divider at top, no graying (use revert to clear)")
                        insertIdx = 0
                        boundaryResolutionPath = "v2(unresolved→noGray)"
                    }
                } else {
                    // lcmRaw present but UI failed to map it (UI-fold edge
                    // case, not a corrupt marker). Don't rewrite — that would
                    // silently shrink grayed range. Place divider at top.
                    logger.warning("[Compact] Phase2.5 v2 unresolved (UI miss with lcmRaw present): marker.id=\(marker.id.prefix(8)) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") raw.sortOrder=\(lcmRaw?.sortOrder ?? -1) uiCount=\(loadedUIMessages.count) — placing divider at top, no graying")
                    insertIdx = 0
                    boundaryResolutionPath = "v2(uiMiss→noGray)"
                }
            } else if boundaryMsgId == nil && marker.firstKeptMessageId == nil && marker.boundaryMessageId == nil {
                // compactAll marker — use lastCompactedMessageId for cutoff.
                if let lcmId = marker.lastCompactedMessageId,
                   let lcmRaw = rawMessages.first(where: { $0.id == lcmId }),
                   let lcmUIIdx = loadedUIMessages.firstIndex(where: { $0.sourceSortOrder == lcmRaw.sortOrder }) {
                    insertIdx = lcmUIIdx + 1
                    boundaryResolutionPath = "compactAll(lastCompactedMessageId)"
                    logger.info("[Compact] Phase2.5 compactAll OK: divider after UIIdx=\(lcmUIIdx) (lcmId=\(lcmId.prefix(8)) raw.sortOrder=\(lcmRaw.sortOrder)) → insertIdx=\(insertIdx)/uiCount=\(loadedUIMessages.count)")
                } else {
                    // Diagnostic: explain WHICH stage of resolution failed.
                    // Used to silently slide divider to messages.count, manifesting
                    // as "divider drifted to bottom + every UI message grayed."
                    // Real-world cause (M-team session, marker created 2026-05-06):
                    // marker.lcmId pointed at a row id that no longer exists in DB
                    // — the underlying messages were re-indexed by a v1→v2 sync
                    // migration, leaving the marker's lcmId orphaned.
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

                    // Self-heal: recompute anchor by marker.createdAt — the
                    // last raw message that predates the marker is the natural
                    // replacement for the orphaned lcmId. On success, rewrite
                    // the marker and upgrade to v2 so subsequent loads /
                    // effectiveAgentHistory() resolve through the corrected id
                    // without recomputing. Avoids the marker-position drift
                    // bug where indexOfNthFromLastUserText slides forward as
                    // new messages arrive.
                    //
                    // Anchor candidate is filtered to raw rows whose id is
                    // present as a dbMessageId in agentHistory — otherwise the
                    // rewrite would be cosmetic (effectiveAgentHistory still
                    // can't resolve the new lcmId and stays in degraded mode).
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
                        // createdAt fallback also failed — walk back N user
                        // turns as last resort. This is the legacy behavior
                        // that drifts on every send but at least keeps SOME
                        // active tail rather than graying everything.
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
                insertIdx = bmUIIdx  // divider BEFORE boundary (boundary message is first active)
            } else {
                // Total resolution failure: don't gray anything, but still show divider at top for the summary.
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

        // Defer assigning messages until after Phase 3 (tool snapshots) so the
        // UI never sees messages without their corresponding snapshot data.
        agentHistory = loadedHistory

        // [T-ios-unread-dot-reappears] Opening the session means the user has
        // now seen every completed assistant turn in it, so align the unread
        // badge baseline to the current assistant-turn count. Without this, a
        // late/duplicate endBackgroundProcessing() after read (baseline still
        // at its -1 init) would see turns > -1 and re-badge with no new content.
        lastBadgedAssistantTurnCount = loadedHistory.reduce(0) { $0 + ($1.role == .assistant ? 1 : 0) }

        let phase25Elapsed = (CFAbsoluteTimeGetCurrent() - phase2aStart) * 1000 - phase2aElapsed
        let phase2sigStart = CFAbsoluteTimeGetCurrent()

        // Restore Gemini thought signatures from persisted tool calls
        pendingThoughtSignatures = [:]
        for raw in rawMessages {
            for part in raw.parts {
                if case .toolUse(let tu) = part, let sig = tu.thoughtSignature {
                    pendingThoughtSignatures[tu.toolUseId] = ToolCallMetadata(thoughtSignature: sig)
                }
            }
        }

        let phase2sigElapsed = (CFAbsoluteTimeGetCurrent() - phase2sigStart) * 1000

        // Phase 2b: Pre-cache NSAttributedString for completed text blocks.
        // This ensures the first sizeThatFits call returns the correct height,
        // eliminating the estimated→actual contentSize oscillation that causes
        // scroll jitter when cells first enter the viewport.
        //
        // [T-ios-longsession-coldload #278] Pre-caching is a MAIN-ACTOR cmark
        // parse + UIKit render (UIFont/UIColor/NSTextAttachment) per block, so
        // its cost scales with the session's total text volume, not its message
        // count. A 547-message agent session measured ~4.2 MB of block text;
        // rendering all of it before `messages` is even assigned is what makes
        // the session appear to hang behind a spinner with no way out.
        //
        // The render path already handles a nil cache — it falls through to the
        // same on-demand render the streaming path uses
        // (SelectableMarkdownView, `if let prebuilt = cachedAttributedString …
        // else { renderer.render(…) }`) — so skipping it costs a first-scroll
        // render, not correctness.
        //
        // Only the TAIL is pre-cached, because that is what the user actually
        // lands on (the list opens scrolled to the bottom). Everything above is
        // rendered lazily by LazyVStack when scrolled to, which is what that
        // container is for. Deliberately NOT dropped entirely: the prebuilt
        // string is what lets a recycled cell present a correct first frame
        // (T-ios-reuse-cachewipe / bea0ecfcf), so the visible region keeps it.
        //
        // The tail size is a two-sided trade — a block outside it lays out from
        // the coarse estimate and visibly settles when first measured. See
        // `coldLoadPrecacheTailMessages` for why 80 and why prewarming further
        // ahead is the wrong lever here.
        //
        // Sessions at or below the threshold take the identical code path as
        // before — same blocks, same order, same work — so short and medium
        // sessions cannot regress.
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

        // Phase 3: Extract tool snapshots
        let snapshotStart = CFAbsoluteTimeGetCurrent()
        var loadedSnapshots: [ToolSnapshotItem] = []
        // [T-ios-longsession-coldload #278] Index toolUseId → name ONCE instead
        // of calling findToolName() per tool result, which rescanned every
        // message and every part each time — O(n²) on exactly the tool-heavy
        // sessions this issue is about (547 messages ≈ 447 rescans).
        //
        // Semantics are identical to the old linear scan: it returned the FIRST
        // match in message order, so the index keeps the first write for a
        // duplicate id (`if index[id] == nil`) rather than letting a later one
        // win. Unmatched ids still fall back to "tool" below.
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
                    // For file_write: ensure snapshot contains file content, not just tool result
                    let finalSnap: ToolSnapshot
                    if toolName == "file_write",
                       let text = snap.text, text.hasPrefix("Wrote to ") || text.hasPrefix("Appended to ") {
                        // Old-format snapshot — recover file content from ToolUse input or disk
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
        // Assign snapshots and messages together so the UI renders with
        // complete data — prevents tables/images from rendering without snapshots.
        toolSnapshots = loadedSnapshots
        messages = loadedUIMessages
        markLostQueuedDelegations()
        // [T-user-ask-notsent-retry] Offer Retry on the last not-sent run.
        if loadedUIMessages.contains(where: { m in m.blocks.contains { b in
            if case .lead = UserAskNotSentStore.shared.role(b.id) { return true }; return false } }) {
            trackUserAskRetry()
        }

        // [T-ios-scroll-suspend-leak] UI/DB consistency snapshot. `rawMessages` is
        // the source of truth (one row per persisted turn/iteration); `messages`
        // is the merged UI view (tool-result rows fold into their assistant turn,
        // so UI count is normally ≤ raw count). Log both plus the last UI message's
        // preview so a "UI shows old content but DB is fresh" report can be pinned
        // to whether loadSession itself under-loaded, vs the snapshot never flushing.
        // [T-log-noise-privacy 2026-07-18] Length instead of a 40-char content
        // preview — the consistency check only needs "is the last message the
        // fresh one", which the length + counts answer without putting user
        // text into the log files.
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
            // [T-log-noise-privacy 2026-07-18] Tail excerpt dropped — the
            // UI-vs-raw length pair already answers "did the final block
            // survive the merge" without logging message content.
            logger.info("[BlocksLost] POST-ASSIGN lastAssistant totalBlocks=\(lastAssistant.blocks.count) lastTextLen=\(lastTextBlock?.content.count ?? -1) lastRawSO=\(lastRawSO) lastRawTextLen=\(lastRawTextLen) sid=\(sessionId.prefix(8))")
        }

        // [T-ios-token-usage-reload-per-iteration] Rebuild the session token
        // accumulators from EVERY persisted assistant turn (rawMessages), not
        // the merged UI messages. One agent loop persists a separate assistant
        // row per iteration (each with its own tokenUsage), but the UI build
        // above MERGES those iterations into a single ChatMessage and OVERWRITES
        // `.usage` with only the last iteration's value (see the merge at
        // `assistant.usage = usage`). Summing loadedUIMessages therefore counted
        // just the final iteration of each turn — e.g. a 30-iteration session
        // whose per-turn cache_read is ~46k reported only ~tens of k instead of
        // the billed cumulative total. The Token Usage sheet uses billing
        // semantics (every iteration is charged), so sum the raw per-iteration
        // usage. Runtime totals were already correct via the per-iteration `+=`.
        // (Accumulators were already zeroed above, before the empty-session guard.)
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

        // Phase 4: Migrate offloads + mount psyche
        let mountStart = CFAbsoluteTimeGetCurrent()
        migrateOffloadsIfNeeded(for: sessionId)
        let migrateElapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("🔍MOUNT loadSession Phase4 calling mountPsyche for \(sessionId) (msgs=\(rawMessages.count))")
        mountPsyche(for: sessionId)
        let mountElapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("🔍MOUNT loadSession Phase4 done in \(String(format: "%.1f", mountElapsed))ms")

        // If the session already has a title, skip further generation attempts.
        // Also cache `session.modelId` so resolveCurrentEntry can fall back to
        // the session's persisted model when no in-memory binding exists
        // (e.g. iCloud-synced sessions where SessionModelBinding doesn't carry
        // across devices). Without this, compact / title gen silently jumps
        // to the global default group, running on a different model than the
        // one the chat header is showing.
        if let session = await ChatStore.shared.getSession(sessionId) {
            if session.title != nil {
                titleGenAttempts = 3 // max out so no more attempts
            }
            cachedSessionModelId = session.modelId
        }

        // iCloud-synced sessions never went through ensureSession() on this
        // device, so createInitialBinding() was never called and the local
        // store has no SessionModelBinding for them. Without a binding, the
        // resolver falls into step 2 (cachedSessionModelId lookup), which can
        // pick an entry that lives outside the default group — observed bug:
        // synced session routes to Anthropic(account A) whose OAuth token is
        // org-blocked, even though Default Model group's only sonnet-4-6
        // member is Anthropic(53) (and that's what the UI subtitle showed).
        //
        // Build the binding the same way ensureSession does, so that loading
        // a synced session converges to the exact same state as creating a
        // local one: a group-bound binding pointing into the default primary
        // group. If the cached modelId matches a specific member of the
        // default group, route the binding to THAT member (so synced session
        // sticks to the user-visible model). Otherwise fall back to the
        // group's normal resolve (first available member).
        ensureSessionBindingFromDefaults(sessionId: sessionId)

        // Detect interrupted agent loop:
        // Case A: last history entry is user with all toolResult parts → tools completed, next model call never happened
        // Case B: last history entry is assistant with toolUse parts → model called tools, but they never executed
        // Case C: last history entry is user with synthetic "Continue" message → text streaming was cancelled
        recheckCanResumeFromHistory()
        // [T-ios-context-usage-hint] The glow reflects the loaded history's
        // last reported usage as soon as the session is on screen.
        publishContextUsage()
        // [T-ctx-measure-outbound] Re-seed the size meter's calibration from the
        // loaded transcript. Only the ratio (report ÷ our estimate of the same
        // request) is carried over, never a raw size: a raw size here is what
        // used to keep a compacted session judged at its pre-compaction size
        // forever, since the last stamped turn predates the compaction. Also
        // runs after a revert (revertCompact → loadSession), which is what
        // lets the restored full history be measured at its real size.
        //
        // When the transcript carries a calibration pair the glow switches to
        // the measurement too; rows written before the pair existed keep the
        // stamped report until the next response, rather than showing an
        // uncalibrated number.
        if seedContextCalibration() {
            publishMeasuredContextUsage()
        }
        // [T-ios-context-usage-realtime-crossing] Adopt the loaded tier as the
        // baseline: opening a session that is already at 75% is not a
        // crossing, and the previous session's rate-limit state must not
        // leak into this one.
        contextTierTracker.reset(to: contextUsage?.tier ?? .normal)

        let totalElapsed = (CFAbsoluteTimeGetCurrent() - loadStart) * 1000
        let totalSinceAppear = (CFAbsoluteTimeGetCurrent() - Self.onAppearTimestamp) * 1000
        logger.info("[SessionLoad] \(sessionId) — TOTAL: \(String(format: "%.1f", totalElapsed))ms T+\(String(format: "%.0f", totalSinceAppear))ms [DB: \(String(format: "%.1f", dbElapsed)) | Build: \(String(format: "%.1f", buildElapsed)) | Snapshots: \(String(format: "%.1f", snapshotElapsed)) | Mount: \(String(format: "%.1f", mountElapsed))]")
    }

}
