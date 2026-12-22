//
//  AIChatViewModel+AgentLoop.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    // MARK: - Agent Loop

    /// Clear only the uncommitted streaming tail of an assistant message after a mid-stream failure,
    /// preserving every block already committed+persisted in an earlier round of the same loop.
    @MainActor
    static func clearUncommittedStreamTail(_ message: ChatMessage, committedBlockCount: Int) {
        let lowerBound = max(0, min(committedBlockCount, message.blocks.count))
        guard lowerBound < message.blocks.count else { return }
        var kept = Array(message.blocks[0..<lowerBound])
        for block in message.blocks[lowerBound...] {
            if block.kind == .text { continue }
            if block.kind == .thinking { continue }
            if case .streaming = block.toolStatus { continue }
            if case .running = block.toolStatus { continue }
            kept.append(block)
        }
        message.blocks = kept
    }

    /// A request is about to start for `messageId`.
    private func noteToolFoldRequestStarting(messageId: UUID) {
        guard toolFoldRunningMessageId != messageId else { return }
        toolFoldRunningMessageId = messageId
        if let last = messages.first(where: { $0.id == messageId })?.blocks.last {
            toolFoldSeparators[messageId, default: []].insert(last.id)
        }
    }

    /// One request of the running task just finished streaming (its stop reason is known; its tool calls
    /// have not run yet).
    private func noteToolFoldRequestEnded(messageId: UUID, startBlockIds: Set<UUID>) {
        guard ToolFoldPlanner.isEnabled,
              let message = messages.first(where: { $0.id == messageId }),
              let lastBlock = message.blocks.last,
              !startBlockIds.contains(lastBlock.id) else { return }
        let text = message.blocks
            .filter { !startBlockIds.contains($0.id) && $0.kind == .text }
            .map(\.content)
            .joined(separator: "\n")
        guard ToolFoldPlanner.isFoldSeparator(requestText: text) else { return }
        toolFoldSeparators[messageId, default: []].insert(lastBlock.id)
        toolFoldSeparatorSignal.send(messageId)
    }

    func runAgentLoop(resumingAt existingMsgIdx: Int? = nil, committedBlocks: Int? = nil) async throws {
        do {
            try await runAgentLoopCore(resumingAt: existingMsgIdx, committedBlocks: committedBlocks)
        } catch {
            // [T-ctx-measure-outbound] A context-length rejection is the one
            // ground truth that our size estimate was too low (a borrowed ratio
            // after a model switch, a stale one on a legacy session, content the
            // estimator under-reads). Raise the ratio so the retry / next send
            // compacts instead of being rejected again, then surface the error
            // exactly as before.
            let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            noteContextOverflow(errorText: text, modelId: nil)
            throw error
        }
    }

    private func runAgentLoopCore(resumingAt existingMsgIdx: Int? = nil, committedBlocks: Int? = nil) async throws {
        // REPRO-DIAG(2026-05-16): bump global round counter and emit a clear
        // BEGIN/END marker so the user can grep `ROUND \d+` to slice the log
        // by attempt. A "round" = one runAgentLoop invocation, which is
        // triggered by a new user message send or a retry.
        let _diagRound = Self.bumpDiagRound()
        AppLogger(category: "RoundMarker").warning("══════════════ ROUND BEGIN \(_diagRound) ══════════════ vm=\(self.vmInstanceId) session=\(self.sessionId ?? "nil") history=\(self.agentHistory.count) resuming=\(existingMsgIdx != nil)")
        defer { AppLogger(category: "RoundMarker").warning("══════════════ ROUND END \(_diagRound) ════════════════ vm=\(self.vmInstanceId) session=\(self.sessionId ?? "nil") history=\(self.agentHistory.count) estimated ~\(self.estimateContextTokens()) tokens") }
        logger.info("🔄SESSION [vm=\(self.vmInstanceId)] runAgentLoop START session=\(self.sessionId ?? "nil") history=\(self.agentHistory.count) resuming=\(existingMsgIdx != nil)")
        defer { logger.info("🔄SESSION [vm=\(self.vmInstanceId)] runAgentLoop END session=\(self.sessionId ?? "nil") history=\(self.agentHistory.count) estimated ~\(self.estimateContextTokens()) tokens") }
        if let botId = activeBotId {
            Task { await ChatStore.shared.touchBot(botId) }
        }
        let retryKey = retryLogKey
        if existingMsgIdx == nil { RetryLogStore.shared.beginRun(key: retryKey) }
        defer {
            RetryLogStore.shared.endRun(key: retryKey)
            if retryLogKey != retryKey { RetryLogStore.shared.endRun(key: retryLogKey) }
        }

        let loopSetupStart = CFAbsoluteTimeGetCurrent()
        var scheduledResumeNudgeOwed = false

        clearSupersededErrors(reason: "agent-loop-start",
                              keeping: existingMsgIdx.flatMap { messages.indices.contains($0) ? messages[$0] : nil })

        didInjectEmptyToolReminderThisRun = false

        pendingModelSwitch = false

        // Resolve provider from ProviderConfigStore
        guard let entry = resolveCurrentEntry() else {
            let errMsg = ChatMessage(role: .assistant, content: "", blocks: [])
            errMsg.error = AppLocalized("No model configured. Add a provider in Settings.")
            messages.append(errMsg)
            return
        }
        var provider = await makeAgentProvider(for: entry)

        RequestBodyPatcher.setExtendedCacheTTL(self.enhancedCacheEnabled)


        var activeGroupId: String?
        var activeEntryId: String? = entry.id

        if let sid = sessionId,
           let binding = ProviderConfigStore.shared.binding(for: sid),
           case .group(let gid, _) = binding.primarySource {
            activeGroupId = gid
        }

        if activeGroupId == nil,
           sessionId.flatMap({ ProviderConfigStore.shared.binding(for: $0) }) == nil {
            let store = ProviderConfigStore.shared
            if let gid = store.defaultPrimaryGroupId,
               let group = store.group(for: gid),
               group.memberEntryIds.contains(entry.id) {
                activeGroupId = gid
            }
        }
        let userAskDecision = computeUserAskExposure()
        userAskExposedThisRun = userAskDecision.exposed
        userAskDeferredThisRun = userAskDecision.deferred
        userAskAskedThisRun = false  // [T-user-ask-fallback]
        logger.info("[UserAsk] exposure=\(userAskDecision.exposed) deferred=\(userAskDecision.deferred) reason=\(userAskDecision.reason)")
        var tools = makeAgentTools()
        var helperWrapUpInjected = false
        var textAskNudgeSent = false
        var helperTurnWarningInjected = false
        var helperClosingNudgeSent = false

        var userSystemPrompt = baseSystemPrompt
        var activeModel = ProviderConfigStore.shared.entry(for: entry.id)?.model ?? selectedModel
        AppLogger(category: "MemDiag").info("[MemDiag] inject-decision sid=\(self.sessionId?.prefix(8) ?? "nil") vm.memoryEnabled=\(self.memoryEnabled) effective=\(self.effectiveMemoryEnabled)")
        if let bot = activeBotProfile, !isHelper {
            userSystemPrompt = assembleBotSystemPrompt(base: baseSystemPrompt, model: activeModel, bot: bot)
        } else {
            if let capFragment = activeModel.capabilityPromptFragment {
                userSystemPrompt += "\n\n" + capFragment
            }
            if let behaviorFragment = activeModel.agentBehaviorPromptFragment {
                userSystemPrompt += "\n\n" + behaviorFragment
            }

            let allowedSkills = policyBotProfile?.toolPolicy.allowedSkillIds.map { Set($0) }
            if let sid = helperConfig?.parentSessionId ?? sessionId,
               let skillFragment = SkillStore.shared.skillPromptFragment(for: sid, allowedSkillIds: allowedSkills) {
                userSystemPrompt += "\n\n" + skillFragment
            }

            let allowedMCPs = policyBotProfile?.toolPolicy.allowedMCPServerIds.map { Set($0) }
            if let sid = helperConfig?.parentSessionId ?? sessionId,
               let mcpFragment = MCPStore.shared.systemPromptSnippet(for: sid, allowedServerIds: allowedMCPs) {
                userSystemPrompt += "\n\n" + mcpFragment
            }

            if effectiveMemoryEnabled {
                if let bot = activeBotProfile {
                    if let memoryFragment = Self.loadBotMemoryFragment(botId: bot.id, isPrivate: bot.isPrivate) {
                        userSystemPrompt += "\n\n" + memoryFragment
                    }
                    if let dailyFragment = Self.loadRecentDailyMemoryFragment(botId: bot.id) {
                        userSystemPrompt += "\n\n" + dailyFragment
                    }
                } else {
                    if let memoryFragment = Self.loadGlobalMemoryFragment() {
                        userSystemPrompt += "\n\n" + memoryFragment
                    }
                    if let dailyFragment = Self.loadRecentDailyMemoryFragment() {
                        userSystemPrompt += "\n\n" + dailyFragment
                    }
                }
            }
            userSystemPrompt += memoryStatusFragment
        }

        let promptBuildMs = (CFAbsoluteTimeGetCurrent() - loopSetupStart) * 1000
        logger.info("⏱️ [runAgentLoop] prompt build elapsed=\(String(format: "%.1f", promptBuildMs))ms history=\(self.agentHistory.count)")
        await Task.yield()

        var msgIdx: Int
        if let existingMsgIdx {
            msgIdx = existingMsgIdx
            let okBounds = existingMsgIdx >= 0 && existingMsgIdx < messages.count
            let role = okBounds ? (messages[existingMsgIdx].role == .assistant ? "assistant" : "user") : "OOB"
            let blocks = okBounds ? messages[existingMsgIdx].blocks.count : -1
            AppLogger(category: "RetryDiag").info("[RetryDiag] runAgentLoop RESUME existingMsgIdx=\(existingMsgIdx) role=\(role) blocks=\(blocks) committedBlocks=\(committedBlocks ?? -1) messagesCount=\(self.messages.count)")
        } else {
            messages.append(ChatMessage(role: .assistant, content: "", blocks: []))
            msgIdx = messages.count - 1
        }
        var runMsgId: UUID = msgIdx < messages.count ? messages[msgIdx].id : UUID()
        toolFoldRunningMessageId = nil
        toolFoldSeparators.removeAll()
        defer {
            toolFoldRunningMessageId = nil
            toolFoldSeparators.removeAll()
        }
        /// Track how many blocks were already committed to agentHistory so subsequent iterations only add new
        /// blocks.
        var committedBlockCount = committedBlocks ?? 0
        self.committedBlockCount = committedBlockCount
        if existingMsgIdx == nil {
            self.prevCommittedBlockCount = 0
        }
        var turnUsage = TokenUsage()

        let estimatedTokens = estimateContextTokens()
        logger.info("📐 Context baseline: agentHistory=\(self.agentHistory.count) msgs, estimated ~\(estimatedTokens) tokens, turnUsage.latestContextTokens=\(turnUsage.latestContextTokens) (model window: \(ProviderConfigStore.shared.entry(for: entry.id)?.model.contextWindowTokens ?? 0))")

        if let lastAssistant = agentHistory.last, lastAssistant.role == .assistant, lastAssistant.isInterrupted {
            agentHistory.removeLast()
            logger.warning("Dropped interrupted assistant message with partial tool_use(s) — will retry from previous turn")
        }

        dumpHistoryPairing("runAgentLoop-entry (pre-orphan-scan)")
        await Task.yield()

        var allToolUseIds = Set<String>()
        var allToolResultIds = Set<String>()
        for msg in agentHistory {
            for part in msg.parts {
                if case .toolUse(let id, _, _, _) = part {
                    allToolUseIds.insert(Self.pairingKey(id))
                }
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    allToolResultIds.insert(Self.pairingKey(id))
                }
            }
        }

        var removedOrphanedResults = 0
        for i in (0..<agentHistory.count).reversed() {
            let msg = agentHistory[i]
            guard msg.role == .user else { continue }
            let beforeCount = msg.parts.count
            let cleanedParts = msg.parts.filter { part in
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    if !allToolUseIds.contains(Self.pairingKey(id)) {
                        logger.warning("Removing orphaned tool_result id=\(id) at history[\(i)]")
                        removedOrphanedResults += 1
                        return false
                    }
                }
                return true
            }
            if cleanedParts.count < beforeCount {
                if cleanedParts.isEmpty {
                    agentHistory.remove(at: i)
                } else {
                    agentHistory[i].parts = cleanedParts
                }
            }
        }
        if removedOrphanedResults > 0 {
            logger.warning("Removed \(removedOrphanedResults) orphaned tool_result(s) without matching tool_use")
        }

        allToolResultIds.removeAll()
        for msg in agentHistory {
            for part in msg.parts {
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    allToolResultIds.insert(Self.pairingKey(id))
                }
            }
        }

        var insertions: [(index: Int, message: AgentMessage)] = []
        for (i, msg) in agentHistory.enumerated() {
            guard msg.role == .assistant else { continue }
            let orphanedToolUses = msg.parts.compactMap { part -> (String, String)? in
                if case .toolUse(let id, let name, _, _) = part, !allToolResultIds.contains(Self.pairingKey(id)) {
                    return (id, name)
                }
                return nil
            }
            guard !orphanedToolUses.isEmpty else { continue }

            let insertIdx = i + 1
            let placeholderParts = orphanedToolUses.map { (id, name) in
                AgentContentPart.toolResult(
                    id: id, name: name,
                    content: "Tool execution was interrupted by an unexpected error.",
                    isError: true
                )
            }
            let placeholderMsg = AgentMessage(role: .user, parts: placeholderParts)
            insertions.append((index: insertIdx, message: placeholderMsg))
            logger.warning("Found \(orphanedToolUses.count) orphaned tool_use(s) in assistant message at index \(i)")
        }
        for insertion in insertions.reversed() {
            agentHistory.insert(insertion.message, at: insertion.index)
        }
        if !insertions.isEmpty {
            logger.warning("Injected placeholder tool results for \(insertions.count) assistant message(s) with orphaned tool_use(s)")
        }

        let orphanScanMs = (CFAbsoluteTimeGetCurrent() - loopSetupStart) * 1000
        logger.info("⏱️ [runAgentLoop] setup complete elapsed=\(String(format: "%.1f", orphanScanMs))ms (prompt+orphanScan)")
        await Task.yield()

        var turnCount = 0
        var hitTurnLimit = true
        var compactionsThisLoop = 0
        var lastInLoopCompactionMadeNoProgress = false
        let turnCap = helperConfig?.maxTurns ?? Self.maxAgentTurns
        loopLabel: while turnCount < turnCap {
            defer { turnCount += 1 }
            if pendingModelSwitch {
                pendingModelSwitch = false
                if let newEntry = resolveCurrentEntry(), newEntry.id != activeEntryId {
                    let oldEntryId = activeEntryId
                    let promptModel = ProviderConfigStore.shared.entry(for: activeEntryId ?? "")?.model ?? activeModel
                    provider = await makeAgentProvider(for: newEntry)
                    activeEntryId = newEntry.id
                    activeGroupId = nil
                    if let sid = sessionId,
                       let binding = ProviderConfigStore.shared.binding(for: sid),
                       case .group(let gid, _) = binding.primarySource {
                        activeGroupId = gid
                    }
                    activeModel = newEntry.model
                    let oldPrefix = baseSystemPrompt + Self.modelPromptFragments(promptModel)
                    if userSystemPrompt.hasPrefix(oldPrefix) {
                        userSystemPrompt = baseSystemPrompt + Self.modelPromptFragments(newEntry.model)
                            + String(userSystemPrompt.dropFirst(oldPrefix.count))
                    } else {
                        logger.warning("🔀 model switch: system prompt prefix did not match — kept previous model fragments")
                    }
                    noteEffectiveEntry(activeEntryId)
                    logger.info("🔀 model switch applied at next request: \(oldEntryId ?? "nil") → \(newEntry.id) turn=\(turnCount + 1)")
                }
            }
            if helperConfig != nil, !helperWrapUpInjected,
               helperWrapUpRequested || turnCount == turnCap - 1 {
                helperWrapUpInjected = true
                tools = []
                let note = Self.helperWrapUpPrompt(reason: helperWrapUpRequested ? .budget : .turns)
                if let lastIdx = agentHistory.indices.last, agentHistory[lastIdx].role == .user {
                    agentHistory[lastIdx].parts.append(.text(note))
                } else {
                    agentHistory.append(AgentMessage(role: .user, parts: [.text(note)]))
                }
                logger.info("[delegate_task] wrap-up turn injected reason=\(helperWrapUpRequested ? "budget" : "turns") turn=\(turnCount + 1)/\(turnCap)")
            }
            if helperConfig != nil, !helperWrapUpInjected, !helperTurnWarningInjected {
                let remaining = turnCap - 1 - turnCount
                if remaining >= 1, remaining <= Self.turnWarningLead {
                    helperTurnWarningInjected = true
                    let note = Self.turnBudgetWarning(remaining: remaining)
                    if let lastIdx = agentHistory.indices.last, agentHistory[lastIdx].role == .user {
                        agentHistory[lastIdx].parts.append(.text(note))
                    } else {
                        agentHistory.append(AgentMessage(role: .user, parts: [.text(note)]))
                    }
                    logger.info("[subagent_task] turn budget warning injected remaining=\(remaining) turn=\(turnCount + 1)/\(turnCap)")
                }
            }
            if helperConfig != nil, !pendingSteerMessages.isEmpty {
                let steers = pendingSteerMessages
                pendingSteerMessages.removeAll()
                let note = steers
                    .map { "[Course correction from the delegating agent] \($0)" }
                    .joined(separator: "\n")
                let steerMsg = AgentMessage(role: .user, parts: [.text(note)])
                let steerIdx = agentHistory.count
                agentHistory.append(steerMsg)
                let uiMsg = ChatMessage(role: .user, content: note)
                uiMsg.historyAnchorId = steerMsg.anchorId  // [T-edit-anchor-link]
                let insertAt = (msgIdx >= 0 && msgIdx <= messages.count) ? msgIdx : messages.count
                messages.insert(uiMsg, at: insertAt)
                if let raw = await buildRawMessage(steerMsg) {
                    await ChatStore.shared.appendMessages([raw])
                    if steerIdx < agentHistory.count {
                        agentHistory[steerIdx].dbMessageId = raw.id
                    }
                }
                logger.info("[subagent_task] steer delivered count=\(steers.count) turn=\(turnCount + 1)/\(turnCap)")
            }
            logger.info("[LoopHeartbeat] turnCount=\(turnCount) session=\(self.sessionId ?? "nil") time=\(Self.diagTimestamp(Date()))")
            try Task.checkCancellation()
            if let sid = self.sessionId {
                SessionActivityTracker.shared.updateLoopIteration(sid, iteration: turnCount + 1)
            }

            if msgIdx < 0 || msgIdx >= messages.count || messages[msgIdx].id != runMsgId {
                if let resynced = messages.firstIndex(where: { $0.id == runMsgId }) {
                    AppLogger(category: "BlocksLost").warning("[BlocksLost] LOOP-RESYNC msgIdx \(msgIdx)→\(resynced) after external messages mutation (count=\(messages.count))")
                    msgIdx = resynced
                } else if let lastIdx = messages.indices.last, messages[lastIdx].role == .assistant {
                    AppLogger(category: "BlocksLost").warning("[BlocksLost] LOOP-REBIND msgIdx \(msgIdx)→\(lastIdx) — streaming message instance gone, adopting trailing assistant (count=\(messages.count))")
                    msgIdx = lastIdx
                    runMsgId = messages[lastIdx].id
                    committedBlockCount = messages[lastIdx].blocks.count
                    self.committedBlockCount = committedBlockCount
                } else {
                    AppLogger(category: "BlocksLost").warning("[BlocksLost] LOOP-REAPPEND — streaming message gone and no trailing assistant (count=\(messages.count)); appending fresh assistant message")
                    messages.append(ChatMessage(role: .assistant, content: "", blocks: []))
                    msgIdx = messages.count - 1
                    runMsgId = messages[msgIdx].id
                    committedBlockCount = 0
                    self.committedBlockCount = 0
                    self.prevCommittedBlockCount = 0   // [T-double-stop-empty-bubble] fresh bubble
                }
            }

            trimOldImagesFromHistory()

            contextFixedTokens = ContextSizeMeter.estimateFixedTokens(systemPrompt: userSystemPrompt, tools: tools)
            contextEchoesReasoning = provider.echoesReasoningContent(thinkingLevel: currentThinkingLevel)
            contextProviderMaxOutput = provider.defaultMaxTokens

            let activeModelForOffload = ProviderConfigStore.shared.entry(for: activeEntryId ?? "")?.model ?? selectedModel
            offloadContextIfNeeded(model: activeModelForOffload, lastContextTokens: measureOutboundContextTokens())

            let inLoopCompactAvailable = contextPolicyAllowsAutoCompact()
                && compactionsThisLoop < Self.maxInLoopCompactions && !lastInLoopCompactionMadeNoProgress
            replanTrim(site: "in-loop", allowCollapse: !inLoopCompactAvailable)
            var inLoopVerdict = checkContextBeforeSend(site: "in-loop")
            if inLoopVerdict == .ok, inLoopCompactAvailable, lastTrimPlanEscalates,
               !canTryFirstRequest(for: activeModelForOffload) {
                logger.info("[ctx-trim] the re-plan recovered too little without collapse - escalating to the compaction branch")
                inLoopVerdict = .needsCompact
            }
            lastTrimPlanEscalates = false
            if !inLoopCompactAvailable, trimmedOverHard(), !canTryFirstRequest(for: activeModelForOffload) {
                logger.warning("[ctx-trim] trimmed request still over the hard watermark - stopping (context full)")
                inLoopVerdict = .exhausted
            }
            switch inLoopVerdict {
            case .ok:
                break
            case .needsCompact:
                let compactAnchorId = messages.last(where: {
                    $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory
                })?.id
                if compactionsThisLoop < Self.maxInLoopCompactions,
                   !lastInLoopCompactionMadeNoProgress,
                   let anchorId = compactAnchorId {
                    if summaryWouldFreeLittle(measured: measureOutboundContextTokens()) {
                        trimReplanPending = true
                        replanTrim(site: "collapse-first", allowCollapse: true)
                        if checkContextBeforeSend(site: "collapse-first") == .ok {
                            logger.info("[Context] In-loop: collapse brought the request back under the compaction line - no summary needed")
                            break
                        }
                    }
                    compactionsThisLoop += 1
                    let sizeBefore = measureOutboundContextTokens()
                    logger.info("[Context] In-loop near capacity — auto-compacting (\(compactionsThisLoop)/\(Self.maxInLoopCompactions)) turnCount=\(turnCount) measured=\(sizeBefore)")
                    let markerBefore = cachedLatestMarker?.id
                    await compactBefore(anchorId, allowDuringProcessing: true)
                    trimReplanPending = true
                    replanTrim(site: cachedLatestMarker?.id == markerBefore ? "compact-failed" : "after-compact",
                               allowCollapse: true)
                    let sizeAfter = measureOutboundContextTokens()
                    lastInLoopCompactionMadeNoProgress = sizeAfter >= sizeBefore
                    logger.info("[Context] In-loop compact result: measured \(sizeBefore) → \(sizeAfter)\(lastInLoopCompactionMadeNoProgress ? " (no progress — will not retry)" : "")")

                    if let sealedIdx = messages.firstIndex(where: { $0.id == runMsgId }) {
                        let sealed = messages[sealedIdx]
                        sealed.isAwaitingModelResponse = false
                        if sealed.blocks.isEmpty && sealed.content.isEmpty {
                            messages.remove(at: sealedIdx)
                            logger.info("[Context] In-loop compact: dropped empty sealed bubble at \(sealedIdx)")
                        }
                    }
                    let fresh = ChatMessage(role: .assistant, content: "", blocks: [])
                    fresh.isAwaitingModelResponse = true
                    messages.append(fresh)
                    msgIdx = messages.count - 1
                    runMsgId = fresh.id
                    committedBlockCount = 0
                    self.committedBlockCount = 0
                    self.prevCommittedBlockCount = 0   // [T-double-stop-empty-bubble] fresh bubble
                    logger.info("[Context] In-loop compact: continuing in fresh bubble idx=\(msgIdx) id=\(runMsgId.uuidString.prefix(8)) below the divider")

                    turnCount -= 1
                    continue
                }
                fallthrough
            case .exhausted:
                let settle = settleWithoutCompacting()
                if settle.step == .sendWithinWindow {
                    logger.info("[Context] In-loop above compact threshold after \(compactionsThisLoop) compaction(s) but within the window — sending")
                    break
                }
                if settle.step == .sendUncalibratedOnce {
                    sentPastExtrapolatedLimitThisLoop = true
                    logger.warning("[Context] In-loop: calibrated size is over the window but the raw estimate fits (\(settle.measurement.history + settle.measurement.fixed)) — sending once for the provider to decide (ratio=\(String(format: "%.2f", settle.measurement.ratio)))")
                    break
                }
                logger.info("[Context] In-loop exhausted after \(compactionsThisLoop) compaction(s): raw=\(settle.measurement.history + settle.measurement.fixed) fixed=\(settle.measurement.fixed) measured=\(settle.measurement.measured) turnCount=\(turnCount)")
                let contextFull = AppLocalized("Context is full and could not be compacted further. Start a new session or clear the chat to continue.")
                appendSystemInfo(contextFull, icon: "exclamationmark.triangle")
                if let reply = currentTurnAssistantMessage(), reply.error == nil {
                    reply.error = contextFull
                    Task { await self.persistErrorInfo(contextFull) }
                }
                canResume = true
                hitTurnLimit = false
                break loopLabel
            }

            CrashReporter.shared.setLastAPI(provider: provider.name, model: activeModelForOffload.id)
            logger.info("Calling \(provider.name) API (streaming) with \(self.agentHistory.count) messages")
            Self.diagRequestSeq &+= 1
            let diagReqSeq = Self.diagRequestSeq
            logger.info("[StreamDiag] req#\(diagReqSeq) DISPATCH turnCount=\(turnCount) session=\(self.sessionId ?? "nil") provider=\(provider.name) model=\(activeModelForOffload.id) messages=\(self.agentHistory.count) at=\(Self.diagTimestamp(Date()))")

            #if DEBUG
            AgentRequestTrace.shared.begin()
            AgentRequestTrace.shared.step("agentLoop.start", detail: "provider=\(provider.name) messages=\(agentHistory.count)")

            if agentHistory.count < lastDumpedAgentHistoryCount {
                lastDumpedAgentHistoryCount = 0
            }
            let deltaStart = lastDumpedAgentHistoryCount
            logger.debug("📋 agentHistory dump: total=\(agentHistory.count) newSince=\(deltaStart)")
            for (i, msg) in agentHistory.enumerated() {
                var partSummaries: [String] = []
                for part in msg.parts {
                    switch part {
                    case .text(let t):
                        let preview = String(t.prefix(200))
                        partSummaries.append("text(\(t.count)ch): \"\(preview)\(t.count > 200 ? "..." : "")\"")
                    case .toolUse(let id, let name, _, _):
                        partSummaries.append("tool_use(\(name), id:\(id.prefix(20)))")
                    case .toolResult(let id, let name, let content, let isError, let imgData, _, _, _, _):
                        let head = String(content.prefix(200))
                        let tail = content.count > 400 ? String(content.suffix(200)) : ""
                        let errTag = isError ? " [ERROR]" : ""
                        let imgTag = imgData != nil ? " [IMG]" : ""
                        partSummaries.append("tool_result(\(name), id:\(id.prefix(20)), \(content.count)ch\(errTag)\(imgTag)): head=\"\(head)\(content.count > 200 ? "..." : "")\"" + (tail.isEmpty ? "" : " tail=\"...\(tail)\""))
                    case .imageData(_, let mime, _):
                        partSummaries.append("image(\(mime))")
                    }
                }
                AgentRequestTrace.shared.step("agentHistory[\(i)]", detail: "\(msg.role.rawValue): \(partSummaries.joined(separator: " | "))")
                if i >= deltaStart {
                    logger.debug("📋 agentHistory[\(i)] \(msg.role.rawValue): \(partSummaries.joined(separator: " | "))")
                }
            }
            lastDumpedAgentHistoryCount = agentHistory.count
            #endif

            #if DEBUG
            let iterationStart = Date()
            var iterationUsage = TokenUsage()
            AgentRequestTrace.shared.step("streamAgentMessage.call", detail: "maxTokens=\(provider.defaultMaxTokens)")
            #endif
            let iterationStreamStart = Date()
            let prevEntryId = activeEntryId
            fallbackReasons.removeAll()
            var contextHistory = effectiveAgentHistory()
            if personaReminderIsDue(contextTokens: turnUsage.latestContextTokens) {
                appendPersonaReminderToHistory(contextTokens: turnUsage.latestContextTokens)
                contextHistory = effectiveAgentHistory()
                logger.info("[PersonaReminder] appended at ~\(turnUsage.latestContextTokens) ctx tokens (agentHistory.count=\(self.agentHistory.count))")
            }
            // [T-queued-callback-reminder] A finished sub agent's result is
            // queued (deferUntilIdle) and will only arrive at the turn end;
            // tell the model on this request so it can choose to wrap up.
            // Request copy only — agentHistory / messages are untouched, so
            // it is never persisted or shown. The jobs are marked reminded
            // once the stream opens (below), so a request that fails before
            // that lists them again, with the same text, on its retry.
            var queuedCallbackReminderIds: [UUID] = []
            do {
                let pendingCallbacks = QueuedCallbackReminder.pending(queuedCallbackReminderCandidates())
                if let reminder = QueuedCallbackReminder.text(for: pendingCallbacks) {
                    let jobs = pendingCallbacks.map { $0.jobId.prefix(8) }.joined(separator: ",")
                    if let withReminder = Self.historyAppendingRequestReminder(reminder, to: contextHistory) {
                        contextHistory = withReminder
                        queuedCallbackReminderIds = pendingCallbacks.map(\.promptId)
                        logger.info("[CallbackReminder] injected jobs=[\(jobs)] queue=\(self.promptQueue.count)")
                    } else {
                        logger.warning("[CallbackReminder] SKIPPED jobs=[\(jobs)] — request tail is not a user/tool_result turn (role=\(contextHistory.last?.role.rawValue ?? "nil"))")
                    }
                }
            }
            let dispatchInputTokens = recordContextDispatch(history: contextHistory, model: activeModel)
            logger.info("[CtxMeter] dispatch model=\(activeModel.id) estimate=\(self.lastDispatchEstimate) ratio=\(String(format: "%.3f", self.lastDispatchRatio)) predicted=\(dispatchInputTokens) maxTokens=\(self.dynamicMaxTokens(provider: provider, model: activeModel, lastContextTokens: dispatchInputTokens))")
            contextHistory = applyRequestImageBudget(contextHistory)
            if msgIdx < 0 || msgIdx >= messages.count || messages[msgIdx].id != runMsgId {
                guard let resynced = messages.firstIndex(where: { $0.id == runMsgId }) else {
                    logger.error("🔀STREAM round-start: assistant message id=\(runMsgId) vanished (count=\(messages.count)) — aborting round")
                    throw LLMError.transientError(message: "The assistant message was removed while preparing the request.")
                }
                logger.warning("🔀STREAM round-start: msgIdx resynced → \(resynced) (count=\(messages.count))")
                msgIdx = resynced
            }
            let foldRequestStartBlockIds = Set(messages[msgIdx].blocks.map(\.id))
            noteToolFoldRequestStarting(messageId: runMsgId)
            let stream: AsyncThrowingStream<AgentStreamEvent, Error>
            if let preset = takePresetToolStream(tools: tools) {
                stream = preset
            } else {
                stream = try await streamWithGroupFallback(
                    provider: provider,
                    messages: contextHistory,
                    baseSystemPrompt: baseSystemPrompt,
                    systemPrompt: userSystemPrompt,
                    tools: tools,
                    model: activeModel,
                    lastContextTokens: dispatchInputTokens,
                    chatMessage: messages[msgIdx],
                    activeGroupId: &activeGroupId,
                    activeEntryId: &activeEntryId
                )
                if !queuedCallbackReminderIds.isEmpty {
                    markQueuedCallbacksReminded(queuedCallbackReminderIds)
                    logger.info("[CallbackReminder] marked \(queuedCallbackReminderIds.count) queued callback(s) reminded")
                }
            }
            noteEffectiveEntry(activeEntryId)
            logger.info("[StreamDiag] req#\(diagReqSeq) STREAM-OPEN elapsed=\(String(format: "%.2f", Date().timeIntervalSince(iterationStreamStart)))s at=\(Self.diagTimestamp(Date()))")

            @discardableResult
            func applyFallbackSwitch() async -> Bool {
                noteEffectiveEntry(activeEntryId)
                guard activeEntryId != prevEntryId, let newEntryId = activeEntryId,
                      let newEntry = ProviderConfigStore.shared.entry(for: newEntryId) else {
                    return false
                }
                logger.info("🔀AGENT_LOOP provider updated after fallback: \(prevEntryId ?? "nil") → \(newEntryId)")
                provider = await makeAgentProvider(for: newEntry)
                activeModel = newEntry.model
                userSystemPrompt = baseSystemPrompt
                if let capFragment = newEntry.model.capabilityPromptFragment {
                    userSystemPrompt += "\n\n" + capFragment
                }
                if let behaviorFragment = newEntry.model.agentBehaviorPromptFragment {
                    userSystemPrompt += "\n\n" + behaviorFragment
                }
                if let bot = activeBotProfile, !isHelper {
                    userSystemPrompt = assembleBotSystemPrompt(base: baseSystemPrompt, model: newEntry.model, bot: bot)
                } else {
                    let allowedSkills = policyBotProfile?.toolPolicy.allowedSkillIds.map { Set($0) }
                    if let sid = helperConfig?.parentSessionId ?? sessionId,
                       let skillFragment = SkillStore.shared.skillPromptFragment(for: sid, allowedSkillIds: allowedSkills) {
                        userSystemPrompt += "\n\n" + skillFragment
                    }
                    let allowedMCPs = policyBotProfile?.toolPolicy.allowedMCPServerIds.map { Set($0) }
                    if let sid = helperConfig?.parentSessionId ?? sessionId,
                       let mcpFragment = MCPStore.shared.systemPromptSnippet(for: sid, allowedServerIds: allowedMCPs) {
                        userSystemPrompt += "\n\n" + mcpFragment
                    }
                    if effectiveMemoryEnabled {
                        if let bot = activeBotProfile {
                            if let memoryFragment = Self.loadBotMemoryFragment(botId: bot.id, isPrivate: bot.isPrivate) {
                                userSystemPrompt += "\n\n" + memoryFragment
                            }
                            if let dailyFragment = Self.loadRecentDailyMemoryFragment(botId: bot.id) {
                                userSystemPrompt += "\n\n" + dailyFragment
                            }
                        } else {
                            if let memoryFragment = Self.loadGlobalMemoryFragment() {
                                userSystemPrompt += "\n\n" + memoryFragment
                            }
                            if let dailyFragment = Self.loadRecentDailyMemoryFragment() {
                                userSystemPrompt += "\n\n" + dailyFragment
                            }
                        }
                    }
                    userSystemPrompt += memoryStatusFragment
                }
                fallbackTrigger += 1
                if !fallbackReasons.isEmpty {
                    if let resynced = messages.firstIndex(where: { $0.id == runMsgId }) {
                        msgIdx = resynced
                        let trailLines = fallbackReasons.map { "⚠️ \($0.model) (\($0.instance)): \($0.reason)" }
                        let instanceLabel = ProviderConfigStore.shared.instance(for: newEntry.providerInstanceId)?.label ?? newEntry.model.provider
                        let noticeText = trailLines.joined(separator: "\n") + "\n" + AppLocalized("Switched to \(newEntry.model.displayName) (\(instanceLabel))")
                        let infoBlock = AssistantBlock(kind: .info, content: noticeText)
                        messages[msgIdx].blocks.insert(infoBlock, at: 0)
                        if let first = fallbackReasons.first {
                            RetryLogStore.shared.record(RetryLogEvent(
                                kind: .modelSwitch,
                                reason: fallbackReasons.map(\.reason).joined(separator: "; "),
                                model: "\(first.model) (\(first.instance))",
                                switchedTo: "\(newEntry.model.displayName) (\(instanceLabel))",
                                outcome: .succeeded
                            ), key: retryLogKey)
                        }
                        fallbackReasons.removeAll()
                    } else {
                        logger.error("🔀AGENT_LOOP applyFallbackSwitch: assistant message id=\(runMsgId) no longer in messages (count=\(self.messages.count)) — skipping fallback notice")
                        fallbackReasons.removeAll()
                    }
                }
                return true
            }

            await applyFallbackSwitch()
            scrollToBottomSignal.send()

            func isEmptyResponse(_ r: StreamResult) -> Bool {
                return r.assistantText.isEmpty && r.toolEntries.isEmpty
                    && !r.isStreamInterrupted
                    && r.stopReason != .maxTokens
                    && r.stopReason != .refusal
            }

            let streamResult: StreamResult
            do {
                let result = try await processStreamEvents(
                    stream: stream,
                    msgIdx: msgIdx,
                    provider: provider
                )
                if isEmptyResponse(result) {
                    let tailIsToolResult = lastEffectiveMessageIsToolResult()
                    let tailIsBareCallback = !tailIsToolResult && lastEffectiveMessageIsBareAgentCallback()
                    guard !didInjectEmptyToolReminderThisRun, tailIsToolResult || tailIsBareCallback else {
                        logger.error("🔁STREAM empty response (no content, no stop reason) — treating as transient error")
                        throw LLMError.transientError(message: "Server returned an empty response (overloaded or upstream error)")
                    }
                    didInjectEmptyToolReminderThisRun = true
                    RetryLogStore.shared.record(RetryLogEvent(
                        kind: .emptyResponse,
                        reason: AppLocalized("Empty response"),
                        model: retryLogModelLabel(entryId: activeEntryId)
                    ), key: retryLogKey)
                    logger.error("🔁STREAM empty after \(tailIsToolResult ? "tool result" : "agent callback") — injecting <system-reminder> and retrying one round")
                    if msgIdx < 0 || msgIdx >= messages.count || messages[msgIdx].id != runMsgId {
                        guard let resynced = messages.firstIndex(where: { $0.id == runMsgId }) else {
                            logger.error("🔁STREAM empty-reminder: assistant message id=\(runMsgId) vanished (count=\(messages.count)) — aborting round")
                            throw LLMError.transientError(message: "Server returned an empty response (overloaded or upstream error)")
                        }
                        logger.warning("🔁STREAM empty-reminder: msgIdx resynced → \(resynced) (count=\(messages.count))")
                        msgIdx = resynced
                    }
                    let reminderHistory = applyRequestImageBudget(tailIsToolResult ? historyWithEmptyToolResultReminder() : historyWithEmptyCallbackReminder())
                    let reminderStream: AsyncThrowingStream<AgentStreamEvent, Error>
                    if providerProblem(forEntryId: activeEntryId) != nil {
                        reminderStream = try await streamWithGroupFallback(
                            provider: provider,
                            messages: reminderHistory,
                            baseSystemPrompt: baseSystemPrompt,
                            systemPrompt: userSystemPrompt,
                            tools: tools,
                            model: activeModel,
                            lastContextTokens: dispatchInputTokens,
                            chatMessage: messages[msgIdx],
                            activeGroupId: &activeGroupId,
                            activeEntryId: &activeEntryId
                        )
                        await applyFallbackSwitch()
                    } else {
                        reminderStream = try await streamWithAutoRetry(
                            provider: provider,
                            messages: reminderHistory,
                            systemPrompt: userSystemPrompt,
                            tools: tools,
                            maxTokens: dynamicMaxTokens(provider: provider, model: activeModel, lastContextTokens: dispatchInputTokens),
                            chatMessage: messages[msgIdx],
                            entryId: activeEntryId
                        )
                    }
                    let reminderResult = try await processStreamEvents(
                        stream: reminderStream,
                        msgIdx: msgIdx,
                        provider: provider
                    )
                    if isEmptyResponse(reminderResult) {
                        logger.error("🔁STREAM still empty after <system-reminder> retry — reporting error")
                        throw LLMError.providerError(message: "The model returned no response after a tool result, even after a reminder. It may be overloaded — please retry or switch models.")
                    }
                    streamResult = reminderResult
                } else {
                    streamResult = result
                }
            } catch let streamError as LLMError where streamError.isRetryable || streamError.isFallbackable {
                logger.error("🔁STREAM mid-stream error (retryable=\(streamError.isRetryable) fallbackable=\(streamError.isFallbackable)): \(streamError.localizedDescription)")
                if let resynced = messages.firstIndex(where: { $0.id == runMsgId }) {
                    msgIdx = resynced
                } else {
                    logger.error("🔁STREAM mid-stream catch: assistant message id=\(runMsgId) no longer in messages (count=\(messages.count)) — aborting retry")
                    throw streamError
                }
                await MainActor.run {
                    guard msgIdx < messages.count else { return }
                    Self.clearUncommittedStreamTail(messages[msgIdx], committedBlockCount: committedBlockCount)
                    messages[msgIdx].streamInterruptCount += 1
                    messages[msgIdx].isAwaitingModelResponse = true
                }
                RetryLogStore.shared.record(RetryLogEvent(
                    kind: .streamInterrupted,
                    reason: Self.retryLogReason(streamError),
                    model: retryLogModelLabel(entryId: activeEntryId)
                ), key: retryLogKey)
                let midStreamFbStrategy = activeGroupId
                    .flatMap { ProviderConfigStore.shared.group(for: $0) }?.fallbackStrategy ?? .limited
                if midStreamFbStrategy == .always || streamError.isFallbackable {
                    logger.error("🔀STREAM \(midStreamFbStrategy == .always ? "always-strategy" : "fallbackable error"), skipping autoRetry — direct group fallback: \(streamError.localizedDescription)")
                    if let eid = activeEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                        fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: streamError.fallbackReason))
                    }
                    guard let resynced = messages.firstIndex(where: { $0.id == runMsgId }) else {
                        logger.error("🔀STREAM always-strategy: assistant message id=\(runMsgId) vanished post-await (count=\(messages.count)) — aborting fallback")
                        throw streamError
                    }
                    msgIdx = resynced
                    streamResult = try await streamWithGroupFallbackUntilContent(
                        provider: provider,
                        messages: applyRequestImageBudget(effectiveAgentHistory()),
                        baseSystemPrompt: baseSystemPrompt,
                        systemPrompt: userSystemPrompt,
                        tools: tools,
                        model: activeModel,
                        lastContextTokens: dispatchInputTokens,
                        chatMessage: messages[msgIdx],
                        msgIdx: msgIdx,
                        activeGroupId: &activeGroupId,
                        activeEntryId: &activeEntryId
                    )
                    await applyFallbackSwitch()
                } else {
                    guard let resynced = messages.firstIndex(where: { $0.id == runMsgId }) else {
                        logger.error("🔁STREAM autoRetry path: assistant message id=\(runMsgId) vanished post-await (count=\(messages.count)) — aborting retry")
                        throw streamError
                    }
                    msgIdx = resynced
                    do {
                        let retryStream = try await streamWithAutoRetry(
                            provider: provider,
                            messages: applyRequestImageBudget(effectiveAgentHistory()),
                            systemPrompt: userSystemPrompt,
                            tools: tools,
                            maxTokens: dynamicMaxTokens(provider: provider, model: activeModel, lastContextTokens: dispatchInputTokens),
                            chatMessage: messages[msgIdx],
                            entryId: activeEntryId
                        )
                        let retryResult = try await processStreamEvents(
                            stream: retryStream,
                            msgIdx: msgIdx,
                            provider: provider
                        )
                        if isEmptyResponse(retryResult) {
                            logger.error("🔁STREAM autoRetry also returned empty — triggering group fallback")
                            throw LLMError.providerError(message: "Server is overloaded")
                        }
                        streamResult = retryResult
                    } catch let retryError as LLMError where retryError.isFallbackable || retryError.isRetryable {
                        logger.error("🔀STREAM retries exhausted, attempting group fallback: \(retryError.localizedDescription)")
                        if let eid = activeEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                            let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                            fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: retryError.fallbackReason))
                        }
                        if let resynced = messages.firstIndex(where: { $0.id == runMsgId }) {
                            msgIdx = resynced
                        } else {
                            logger.error("🔀STREAM retry-exhausted catch: assistant message id=\(runMsgId) gone (count=\(messages.count)) — aborting fallback")
                            throw retryError
                        }
                        await MainActor.run {
                            guard msgIdx < messages.count else { return }
                            Self.clearUncommittedStreamTail(messages[msgIdx], committedBlockCount: committedBlockCount)
                            messages[msgIdx].streamInterruptCount += 1
                            messages[msgIdx].isAwaitingModelResponse = true
                        }
                        RetryLogStore.shared.record(RetryLogEvent(
                            kind: .streamInterrupted,
                            reason: Self.retryLogReason(retryError),
                            model: retryLogModelLabel(entryId: activeEntryId)
                        ), key: retryLogKey)
                        guard let resynced2 = messages.firstIndex(where: { $0.id == runMsgId }) else {
                            logger.error("🔀STREAM retry-exhausted fallback: assistant message id=\(runMsgId) vanished post-await (count=\(messages.count)) — aborting")
                            throw retryError
                        }
                        msgIdx = resynced2
                        streamResult = try await streamWithGroupFallbackUntilContent(
                            provider: provider,
                            messages: applyRequestImageBudget(effectiveAgentHistory()),
                            baseSystemPrompt: baseSystemPrompt,
                            systemPrompt: userSystemPrompt,
                            tools: tools,
                            model: activeModel,
                            lastContextTokens: dispatchInputTokens,
                            chatMessage: messages[msgIdx],
                            msgIdx: msgIdx,
                            activeGroupId: &activeGroupId,
                            activeEntryId: &activeEntryId
                        )
                        await applyFallbackSwitch()
                    }
                }
            }

            let streamEnd = Date()
            RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .succeeded)
            let bridgeEchoRemainder = RawMessage.strippingInternalBridgeEcho(streamResult.assistantText)
            let droppedBridgeEcho = bridgeEchoRemainder != nil
            let assistantText = bridgeEchoRemainder ?? streamResult.assistantText
            if droppedBridgeEcho {
                logger.warning("[Bridge] model echoed a bridge text (\(streamResult.assistantText.count) chars) — dropped, kept \(assistantText.count) chars after it")
            }
            let toolEntries = streamResult.toolEntries
            let stopReason = streamResult.stopReason
            turnUsage = streamResult.turnUsage
            noteToolFoldRequestEnded(messageId: runMsgId, startBlockIds: foldRequestStartBlockIds)
            logger.info("📐 Context after API: latestContextTokens=\(turnUsage.latestContextTokens) (in:\(turnUsage.inputTokens) cache_read:\(turnUsage.cacheReadTokens) cache_create:\(turnUsage.cacheCreationTokens))")
            if turnUsage.latestContextTokens > 0 {
                noteContextUsageMidLoop(liveContextTokens: turnUsage.latestContextTokens)
                let servedModelId = ProviderConfigStore.shared.entry(for: activeEntryId ?? "")?.model.id ?? activeModel.id
                if calibrateContextSize(reportedTokens: turnUsage.latestContextTokens, servedModelId: servedModelId) {
                    turnUsage.estimatedRequestTokens = lastDispatchEstimate
                    turnUsage.estimatedFixedTokens = contextFixedTokens
                    turnUsage.calibrationModelId = servedModelId
                    turnUsage.estimatorVersion = ContextSizeMeter.estimatorVersion
                }
                lastInLoopCompactionMadeNoProgress = false
                sentPastExtrapolatedLimitThisLoop = false
            }

            let iterationStreamDuration = streamEnd.timeIntervalSince(iterationStreamStart)
            let iterUsage = streamResult.turnUsage
            sessionInputTokens += iterUsage.inputTokens
            sessionOutputTokens += iterUsage.outputTokens
            sessionCacheReadTokens += iterUsage.cacheReadTokens
            sessionCacheWriteTokens += iterUsage.cacheCreationTokens
            if iterationStreamDuration > 0 && iterUsage.outputTokens > 0 {
                sessionStreamDuration += iterationStreamDuration
                sessionStreamOutputTokens += iterUsage.outputTokens
            }
            #if DEBUG
            iterationUsage = streamResult.iterationUsage
            #endif

            if !assistantText.isEmpty, msgIdx >= 0, msgIdx < messages.count,
               let textBlockIdx = messages[msgIdx].blocks.indices.last(where: { messages[msgIdx].blocks[$0].kind == .text }),
               messages[msgIdx].blocks[textBlockIdx].content != assistantText {
                logger.info("[StreamEnd] FINAL FLUSH text len=\(assistantText.count) blockContent len=\(messages[msgIdx].blocks[textBlockIdx].content.count) uiSuspended=\(streamingUIUpdatesSuspended) appState=\(UIApplication.shared.applicationState.rawValue)")
                setStreamingTextBlockContent(
                    msgIdx: msgIdx,
                    blockIdx: textBlockIdx,
                    text: assistantText,
                    parsedMarkdown: MarkdownContent(prepareMarkdownForRender(assistantText)),
                    cacheAttributedString: true,
                    requestScroll: true
                )
            } else if !assistantText.isEmpty, msgIdx >= 0, msgIdx < messages.count {
                let textBlockIdx = messages[msgIdx].blocks.indices.last(where: { messages[msgIdx].blocks[$0].kind == .text })
                let blockContent = textBlockIdx.map { messages[msgIdx].blocks[$0].content } ?? "<no text block>"
                logger.info("[StreamEnd] SKIP FLUSH — content already matches. text len=\(assistantText.count) blockContent len=\(blockContent.count) hasCachedAttr=\(textBlockIdx.map { messages[msgIdx].blocks[$0].cachedAttributedString != nil } ?? false) hasCachedMD=\(textBlockIdx.map { messages[msgIdx].blocks[$0].cachedMarkdown != nil } ?? false)")
            } else if assistantText.isEmpty {
                logger.info("[StreamEnd] NO TEXT — tool-only response, nothing to flush")
            }

            Self.triggerAutoPlayAudio(in: assistantText)

            #if DEBUG
            logger.debug("📊 Turn usage — in: \(turnUsage.inputTokens), out: \(turnUsage.outputTokens), cache_create: \(turnUsage.cacheCreationTokens), cache_read: \(turnUsage.cacheReadTokens)")
            let elapsed = Int(Date().timeIntervalSince(iterationStart) * 1000)
            LastAPIRequestBody.shared.updateLatest(
                usage: CapturedUsage(
                    inputTokens: iterationUsage.inputTokens,
                    outputTokens: iterationUsage.outputTokens,
                    cacheCreationTokens: iterationUsage.cacheCreationTokens,
                    cacheReadTokens: iterationUsage.cacheReadTokens
                ),
                durationMs: elapsed
            )
            #endif

            flushDeferredStreamingTextUpdateIfNeeded()

            if droppedBridgeEcho, msgIdx >= 0, msgIdx < messages.count,
               let echoIdx = messages[msgIdx].blocks.indices.last(where: { $0 >= committedBlockCount && messages[msgIdx].blocks[$0].kind == .text }),
               RawMessage.strippingInternalBridgeEcho(messages[msgIdx].blocks[echoIdx].content) != nil {
                if assistantText.isEmpty {
                    messages[msgIdx].blocks.remove(at: echoIdx)
                } else {
                    setStreamingTextBlockContent(
                        msgIdx: msgIdx,
                        blockIdx: echoIdx,
                        text: assistantText,
                        parsedMarkdown: MarkdownContent(prepareMarkdownForRender(assistantText)),
                        cacheAttributedString: true,
                        requestScroll: false
                    )
                }
            }

            generateSessionTitleIfNeeded(toolEntries: toolEntries.map { (name: $0.name, args: $0.args) })

            guard msgIdx >= 0, msgIdx < messages.count else {
                logger.error("⚠️ Agent loop: msgIdx \(msgIdx) out of bounds after streaming, breaking")
                hitTurnLimit = false
                break
            }

            var assistantParts: [AgentContentPart] = []
            let allBlocks = messages[msgIdx].blocks
            for i in min(committedBlockCount, allBlocks.count)..<allBlocks.count {
                let block = allBlocks[i]
                if case .text = block.kind {
                    let isLastTextBlock = !allBlocks[(i+1)..<allBlocks.count].contains(where: { $0.kind == .text })
                    let content = (isLastTextBlock && assistantText.count > block.content.count)
                        ? assistantText : block.content
                    if !content.isEmpty {
                        assistantParts.append(.text(content))
                        if content.count > block.content.count {
                            block.content = content
                        }
                    }
                }
            }
            for tu in toolEntries {
                assistantParts.append(.toolUse(id: tu.id, name: tu.name, input: tu.args))
            }
            self.prevCommittedBlockCount = self.committedBlockCount
            committedBlockCount = allBlocks.count
            self.committedBlockCount = committedBlockCount
            var assistantMessage = AgentMessage(role: .assistant, parts: assistantParts)
            assistantMessage.isInterrupted = streamResult.isStreamInterrupted
            assistantMessage.reasoningContent = streamResult.reasoningContent
            assistantMessage.reasoningEcho = streamResult.reasoningEcho
            let assistantAgentIdx = agentHistory.count
            agentHistory.append(assistantMessage)

            if provider is AnthropicAgentProvider, let sid = sessionId {
                keepAliveHistory = effectiveAgentHistory()
                keepAliveSystemPrompt = userSystemPrompt
                keepAliveTools = tools
                keepAliveEntry = ProviderConfigStore.shared.entry(for: activeEntryId ?? "")
                logger.info("🔥 cache keep-alive: snapshot updated — session=\(sid.prefix(8)) history=\(self.agentHistory.count) tools=\(tools.count) sysPromptLen=\(userSystemPrompt.count) enhancedCache=\(self.enhancedCacheEnabled) cacheRead=\(turnUsage.cacheReadTokens) cacheCreate=\(turnUsage.cacheCreationTokens)")
                CacheKeepAliveManager.shared.recordRequest(sessionId: sid, vm: self)
            }

            var sigMap: [String: String] = [:]
            for tu in toolEntries {
                if let sig = tu.metadata?.thoughtSignature { sigMap[tu.id] = sig }
            }
            for (id, sig) in sigMap {
                pendingThoughtSignatures[id] = ToolCallMetadata(thoughtSignature: sig)
            }
            applyPendingThoughtSignatures(to: provider)

            guard !toolEntries.isEmpty else {
                logger.info("Agent loop ending — no tool calls. stopReason=\(String(describing: stopReason))")

                canResume = false

                if stopReason == nil {
                    logger.warning("Agent loop ended with nil stopReason (stream closed unexpectedly)")
                    if assistantText.isEmpty {
                        messages[msgIdx].error = AppLocalized("Response ended unexpectedly (no content received)")
                    } else {
                        messages[msgIdx].error = AppLocalized("The connection dropped — this reply may be incomplete. Tap Resume to continue.")
                    }
                    canResume = true
                } else if stopReason == .maxTokens {
                    logger.warning("Agent loop ended at max_tokens with no tool calls")
                    messages[msgIdx].error = AppLocalized("Response truncated (max tokens reached)")
                    canResume = true
                } else if stopReason == .refusal {
                    logger.warning("Agent loop ended with stop_reason=refusal — model declined the request")
                    messages[msgIdx].error = AppLocalized("The model declined to respond to this request. Try rephrasing, or switch to a different model.")
                    canResume = true
                } else if stopReason == .endTurn && assistantText.isEmpty
                            && (streamResult.reasoningContent ?? "").isEmpty
                            && !droppedBridgeEcho
                            && !textAskNudgeSent
                            && !(userAskDeferred && userAskAskedThisRun) {
                    logger.warning("Agent loop ended at endTurn with empty content")
                    let freshModel = ProviderConfigStore.shared.entry(for: activeEntryId ?? entry.id)?.model ?? activeModel
                    let maxCtx = effectiveContextWindow(for: freshModel)
                    let curCtx = estimateContextTokens()
                    if maxCtx > 0 && curCtx > Int(Double(maxCtx) * 0.7) {
                        messages[msgIdx].error = AppLocalized("The model returned an empty response. The conversation context may be too large — try compacting or starting a new session.")
                    } else {
                        messages[msgIdx].error = AppLocalized("Model returned an empty response. Please try again or switch models.")
                    }
                    canResume = true
                }

                let remainingSpeak: String
                if streamResult.spokenTextOffset < streamResult.assistantText.count {
                    let startIdx = streamResult.assistantText.index(streamResult.assistantText.startIndex, offsetBy: streamResult.spokenTextOffset)
                    remainingSpeak = String(streamResult.assistantText[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    remainingSpeak = ""
                }
                if !remainingSpeak.isEmpty { speakQueued(remainingSpeak) }
                let interruptCount = await MainActor.run { messages[msgIdx].streamInterruptCount }
                let uiBlockCount = await MainActor.run { msgIdx < messages.count ? messages[msgIdx].blocks.count : -1 }
                logger.info("[BlocksLost] PERSIST final (no-tool) sid=\(sessionId?.prefix(8) ?? "nil") agentParts=\(assistantMessage.parts.count) uiBlocks=\(uiBlockCount)")
                if turnCount > 0 && streamResult.assistantText.count < 10 {
                    logger.warning("[ModelDiag] SUSPICIOUS short final text after \(turnCount) tool turn(s): \(streamResult.assistantText.count) chars, sid=\(sessionId?.prefix(8) ?? "nil") outputTokens=\(turnUsage.outputTokens) contextTokens=\(turnUsage.latestContextTokens ?? 0)")
                }
                if let persistedId = await persistAgentMessage(assistantMessage, tokenUsage: turnUsage, thoughtSignatures: sigMap, streamInterruptCount: interruptCount, modelEntryId: activeEntryId),
                   assistantAgentIdx < agentHistory.count {
                    agentHistory[assistantAgentIdx].dbMessageId = persistedId
                    if msgIdx < messages.count {
                        await ChatStore.shared.updateMessageErrorInfo(messageId: persistedId, errorInfo: messages[msgIdx].error)
                    }
                }
                hitTurnLimit = false

                let endInjection = await injectQueuedPromptsAsNewTurn(
                    msgIdx: &msgIdx,
                    committedBlockCount: &committedBlockCount,
                    turnUsage: turnUsage,
                    at: .turnEnd
                )
                if endInjection != .none {
                    if endInjection == .prompts { scheduledResumeNudgeOwed = false }
                    if msgIdx < messages.count { runMsgId = messages[msgIdx].id }
                    canResume = false
                    turnUsage = TokenUsage()
                    continue
                }
                if scheduledResumeNudgeOwed, stopReason == .endTurn, !canResume, !self.userDidCancel {
                    scheduledResumeNudgeOwed = false
                    let nudge = AgentMessage(role: .user, parts: [.text(RawMessage.scheduledResumeNudgeText)])
                    let nudgeIdx = agentHistory.count
                    agentHistory.append(nudge)
                    if let pid = await persistAgentMessage(nudge), nudgeIdx < agentHistory.count {
                        agentHistory[nudgeIdx].dbMessageId = pid
                    }
                    self.prevCommittedBlockCount = self.committedBlockCount
                    committedBlockCount = messages[msgIdx].blocks.count
                    self.committedBlockCount = committedBlockCount
                    messages[msgIdx].isAwaitingModelResponse = true
                    logger.info("⏰[ScheduledPreempt] model stopped after an inserted scheduled fire — sent the one-shot resume nudge sid=\(self.sessionId?.prefix(8) ?? "nil")")
                    continue
                }
                if UserAskSettings.load().textAskNudge, userAskExposed, !textAskNudgeSent, !userAskAskedThisRun,
                   helperConfig == nil, stopReason == .endTurn, !canResume, !self.userDidCancel,
                   UserAskTextAsk.endsWithDecisionRequest(assistantText) {
                    textAskNudgeSent = true
                    let nudge = AgentMessage(role: .user, parts: [.text(RawMessage.userAskTextAskNudgeText)])
                    let nudgeIdx = agentHistory.count
                    agentHistory.append(nudge)
                    if let pid = await persistAgentMessage(nudge), nudgeIdx < agentHistory.count {
                        agentHistory[nudgeIdx].dbMessageId = pid
                    }
                    self.prevCommittedBlockCount = self.committedBlockCount
                    committedBlockCount = messages[msgIdx].blocks.count
                    self.committedBlockCount = committedBlockCount
                    messages[msgIdx].isAwaitingModelResponse = true
                    logger.info("[UserAsk] text-ask nudge sent sid=\(self.sessionId?.prefix(8) ?? "nil") textLen=\(assistantText.count)")
                    continue
                }
                if helperConfig != nil, !pendingSteerMessages.isEmpty {
                    logger.info("[subagent_task] steer arrived at loop end — continuing for another turn")
                    canResume = false
                    turnUsage = TokenUsage()
                    continue
                }
                // [T-subagent-termination] A sub agent whose turn ended with
                // neither tool calls nor text has handed the parent nothing:
                // an empty endTurn, a stream that closed without a stop
                // reason, a max_tokens cut inside reasoning. Field case
                // 2026-10-04: child transcripts that stop right after a tool
                // result, because the empty assistant row is dropped by
                // ChatStore's empty-assistant filter. Ask ONCE for the final
                // report with the tools withdrawn, the same mechanism as the
                // budget wrap-up. Not after a refusal (the same request is
                // declined again), not after a stop, not on the last round.
                if helperConfig != nil, !helperClosingNudgeSent, !self.userDidCancel,
                   stopReason != .refusal, turnCount + 1 < turnCap,
                   assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    helperClosingNudgeSent = true
                    helperClosingAttempted = true
                    tools = []
                    let nudge = AgentMessage(role: .user, parts: [.text(RawMessage.helperClosingNudgeText)])
                    let nudgeIdx = agentHistory.count
                    agentHistory.append(nudge)
                    if let pid = await persistAgentMessage(nudge), nudgeIdx < agentHistory.count {
                        agentHistory[nudgeIdx].dbMessageId = pid
                    }
                    if msgIdx < messages.count {
                        messages[msgIdx].error = nil
                        messages[msgIdx].isAwaitingModelResponse = true
                    }
                    canResume = false
                    self.prevCommittedBlockCount = self.committedBlockCount
                    committedBlockCount = messages[msgIdx].blocks.count
                    self.committedBlockCount = committedBlockCount
                    turnUsage = TokenUsage()
                    logger.warning("[subagent_term] empty turn end (stopReason=\(String(describing: stopReason))) — sent the one-shot closing request, tools withdrawn, turn=\(turnCount + 1)/\(turnCap)")
                    continue
                }
                logger.info("[UserAsk] turn-end exposed=\(userAskExposed) asked=\(userAskAskedThisRun) textAsk=\(UserAskTextAsk.endsWithDecisionRequest(assistantText)) nudged=\(textAskNudgeSent) origin=\(programmaticTurnOrigin?.logLabel ?? "user") helper=\(helperConfig != nil)")
                break
            }

            let deferredAssistantRaw = await buildRawMessage(assistantMessage, thoughtSignatures: sigMap,
                                                             modelEntryId: activeEntryId)
            if let raw = deferredAssistantRaw, assistantAgentIdx < agentHistory.count {
                agentHistory[assistantAgentIdx].dbMessageId = raw.id
            }
            do {
                let remainingSpeak: String
                if streamResult.spokenTextOffset < streamResult.assistantText.count {
                    let startIdx = streamResult.assistantText.index(streamResult.assistantText.startIndex, offsetBy: streamResult.spokenTextOffset)
                    remainingSpeak = String(streamResult.assistantText[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    remainingSpeak = ""
                }
                if !remainingSpeak.isEmpty { speakQueued(remainingSpeak) }
            }

            var toolResultParts: [AgentContentPart] = []
            var pendingSnapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:]
            var cancelledDuringToolExecution = false

            let imageBudgetActor = BatchImageBudget(initial: Self.kImageContextKeepCount)

            #if DEBUG
            let _batchBlockCount = (msgIdx >= 0 && msgIdx < self.messages.count) ? self.messages[msgIdx].blocks.count : -1
            logger.info("[ConcurrentTools] BATCH START — entries=\(toolEntries.count) msgIdx=\(msgIdx) blocks=\(_batchBlockCount)")
            for (idx, tu) in toolEntries.enumerated() {
                logger.info("[ConcurrentTools]   DISPATCH [\(idx)] tu.id=\(tu.id) name=\(tu.name) blockIdx=\(tu.blockIdx)")
            }
            if msgIdx < self.messages.count {
                var seen: [String: Int] = [:]
                for blk in self.messages[msgIdx].blocks {
                    guard let tid = blk.toolUseId else { continue }
                    seen[tid, default: 0] += 1
                }
                let dupes = seen.filter { $0.value > 1 }
                if !dupes.isEmpty {
                    logger.error("[ToolUseId] COLLISION! Duplicate toolUseId across blocks: \(dupes)")
                }
            }
            #endif

            commandCancelledByUser = false

            let toolsSnapshot = tools
            currentBatchAssistantRaw = deferredAssistantRaw
            currentBatchToolUseIds = toolEntries.map(\.id)
            var outcomesByIndex: [Int: ToolExecOutcome] = [:]
            await withTaskGroup(of: (Int, ToolExecOutcome).self) { group in
                var added = 0
                var harvested = 0
                for (idx, tu) in toolEntries.enumerated() {
                    // Rate-limit: hold here until we're below the in-flight cap.
                    while added - harvested >= Self.maxConcurrentTools {
                        if let pair = await group.next() {
                            outcomesByIndex[pair.0] = pair.1
                            harvested += 1
                        } else {
                            break
                        }
                    }
                    let earlierWriters = BatchToolOrder.writersBefore(index: idx, in: toolEntries.map(\.name))
                    if !earlierWriters.isEmpty {
                        let waitStart = Date()
                        while earlierWriters.contains(where: { outcomesByIndex[$0] == nil }),
                              let pair = await group.next() {
                            outcomesByIndex[pair.0] = pair.1
                            harvested += 1
                        }
                        logger.info("[BatchOrder] \(tu.name) [\(idx)] waited \(String(format: "%.2f", Date().timeIntervalSince(waitStart)))s for writer(s) \(earlierWriters) in the same batch")
                    }
                    logger.info("[ToolLifecycle] DISPATCHED toolId=\(tu.id.prefix(20)) tool=\(tu.name) sid=\(self.sessionId?.prefix(8) ?? "nil") appState=\(UIApplication.shared.applicationState == .active ? "fg" : "bg") suspended=\(self.streamingUIUpdatesSuspended) isProcessing=\(self.isProcessing)")
                    group.addTask { [weak self] in
                        guard let self else {
                            let cancelMsg = "<system-reminder>The session was torn down before this tool could execute.</system-reminder>"
                            return (idx, ToolExecOutcome(
                                toolId: tu.id, toolName: tu.name,
                                resultPart: .toolResult(id: tu.id, name: tu.name, content: cancelMsg, isError: true),
                                snapshotEntry: nil, snapshotItem: nil, cancelled: true
                            ))
                        }
                        let outcome = await self.executeSingleToolUse(
                            tu: tu, msgIdx: msgIdx, tools: toolsSnapshot, batchBudget: imageBudgetActor
                        )
                        return (idx, outcome)
                    }
                    added += 1
                }
                for await pair in group {
                    outcomesByIndex[pair.0] = pair.1
                    harvested += 1
                }
            }

            for idx in 0..<toolEntries.count {
                guard let outcome = outcomesByIndex[idx] else { continue }
                toolResultParts.append(outcome.resultPart)
                if let se = outcome.snapshotEntry {
                    pendingSnapshots[outcome.toolId] = se
                }
                if let si = outcome.snapshotItem {
                    toolSnapshots.append(si)
                }
                if outcome.cancelled {
                    cancelledDuringToolExecution = true
                }
            }

            let strippedImageCount = await imageBudgetActor.strippedSoFar
            if strippedImageCount > 0 {
                toolResultParts.append(.text(
                    "<system-reminder>\(strippedImageCount) image(s) from read_image were replaced with text placeholders"
                    + " because the context image limit (\(Self.kImageContextKeepCount)) was reached."
                    + " Summarize your findings so far, then use read_image again"
                    + " to view the remaining images in a new batch.</system-reminder>"
                ))
            }

            let toolResultMessage = AgentMessage(role: .user, parts: toolResultParts)
            logger.info("Appending tool result message with \(toolResultParts.count) part(s) to agentHistory (now \(self.agentHistory.count + 1) messages)")
            let toolResultAgentIdx = agentHistory.count
            agentHistory.append(toolResultMessage)

            var toolStatusStrings: [String: String] = [:]
            if msgIdx < messages.count {
                for block in messages[msgIdx].blocks {
                    guard let id = block.toolUseId, let status = block.toolStatus else { continue }
                    switch status {
                    case .success: toolStatusStrings[id] = "success"
                    case .failed: toolStatusStrings[id] = "failed"
                    case .cancelled: toolStatusStrings[id] = "cancelled"
                    case .streaming, .running: break
                    }
                }
            }

            let uiBlockCountMid = await MainActor.run { msgIdx < messages.count ? messages[msgIdx].blocks.count : -1 }
            logger.info("[BlocksLost] PERSIST mid-loop (tool) sid=\(sessionId?.prefix(8) ?? "nil") agentParts=\(assistantMessage.parts.count) uiBlocks=\(uiBlockCountMid)")
            if let toolResultRaw = await buildRawMessage(toolResultMessage, snapshots: pendingSnapshots, toolStatuses: toolStatusStrings) {
                var batch: [RawMessage] = []
                if let assistantRaw = deferredAssistantRaw { batch.append(assistantRaw) }
                batch.append(toolResultRaw)
                await ChatStore.shared.appendMessages(batch)
                let askIds = toolEntries.filter { $0.name == UserAskTool.name }.map(\.id)
                if !askIds.isEmpty { UserAskCenter.shared.markDelivered(toolUseIds: askIds) }
                if toolResultAgentIdx < agentHistory.count {
                    agentHistory[toolResultAgentIdx].dbMessageId = toolResultRaw.id
                }
            } else if let assistantRaw = deferredAssistantRaw {
                await ChatStore.shared.appendMessage(assistantRaw)
            }

            guard msgIdx < messages.count else { break }
            messages[msgIdx].isAwaitingModelResponse = true

            if cancelledDuringToolExecution, helperConfig != nil, helperWrapUpRequested, !self.userDidCancel {
                logger.info("[delegate_task] tool stopped for wrap-up — committed \(toolResultParts.count) tool result(s), continuing to the wrap-up turn")
                self.prevCommittedBlockCount = self.committedBlockCount
                committedBlockCount = messages[msgIdx].blocks.count
                self.committedBlockCount = committedBlockCount
                continue
            }
            if cancelledDuringToolExecution || self.userDidCancel || self.delegationResultsMuted {
                logger.info("⏹️ User cancelled during tool execution — committed \(toolResultParts.count) tool result(s), stopping agent loop (muted=\(self.delegationResultsMuted))")
                self.prevCommittedBlockCount = self.committedBlockCount
                committedBlockCount = messages[msgIdx].blocks.count
                self.committedBlockCount = committedBlockCount
                messages[msgIdx].usage = turnUsage
                publishContextUsage()
                messages[msgIdx].completedAt = Date()
                hitTurnLimit = false
                break
            }

            let gapTake = planQueueTake(at: .toolGap)
            if let gapTake, gapTake.scheduledJobId == nil || stopReason == .toolUse {
                logger.info("📨[QueueInterrupt] \(self.promptQueue.count) queued prompt(s) — interrupting after current tool call to start a standalone turn (scheduled=\(gapTake.scheduledJobId?.prefix(8) ?? "-"))")
                self.prevCommittedBlockCount = self.committedBlockCount
                committedBlockCount = messages[msgIdx].blocks.count
                self.committedBlockCount = committedBlockCount
                let gapInjection = await injectQueuedPromptsAsNewTurn(
                    msgIdx: &msgIdx,
                    committedBlockCount: &committedBlockCount,
                    turnUsage: turnUsage,
                    at: .toolGap
                )
                if gapInjection != .none {
                    scheduledResumeNudgeOwed = gapInjection == .scheduledFire
                    if msgIdx < messages.count { runMsgId = messages[msgIdx].id }
                    canResume = false
                    turnUsage = TokenUsage()
                    continue
                }
            }

            await waitIfBackgroundSuspended()

            await waitIfBrowserTakeover()

            if stopReason != .toolUse {
                if stopReason == .maxTokens {
                    logger.warning("Agent loop stopped: max_tokens reached")
                    messages[msgIdx].error = AppLocalized("Response truncated (max tokens reached)")
                    canResume = true
                }
                if stopReason == nil {
                    logger.warning("Agent loop stopped: stream ended without stop reason")
                    if assistantText.isEmpty {
                        messages[msgIdx].error = AppLocalized("Response ended unexpectedly (no content received)")
                    } else {
                        messages[msgIdx].error = AppLocalized("The connection dropped — this reply may be incomplete. Tap Resume to continue.")
                    }
                    canResume = true
                }
                hitTurnLimit = false
                break
            }
        }

        if hitTurnLimit, msgIdx >= 0, msgIdx < messages.count {
            logger.warning("⚠️ runAgentLoop hit turnCap=\(turnCap) — finalizing as resumable")
            messages[msgIdx].error = helperConfig != nil
                ? "The agent used all \(turnCap) tool rounds without writing a final answer."
                : "Stopped after \(turnCap) agent turns to prevent runaway tool use. " +
                  "The model kept calling tools without finishing — tap Resume to continue from here, " +
                  "or send a new message to start over."
            canResume = true
        }

        guard msgIdx < messages.count else { return }
        messages[msgIdx].isAwaitingModelResponse = false
        messages[msgIdx].usage = turnUsage
        publishContextUsage()
        messages[msgIdx].completedAt = Date()

        for block in messages[msgIdx].blocks {
            switch block.toolStatus {
            case .streaming:
                logger.warning("[SafetyNet] force-closing .streaming → .cancelled toolUseId=\(block.toolUseId ?? "nil") kind=\(block.kind) content_len=\(block.content.count)")
                block.toolStatus = .cancelled
            case .running:
                logger.warning("[SafetyNet] force-closing .running → .cancelled toolUseId=\(block.toolUseId ?? "nil") kind=\(block.kind) content_len=\(block.content.count)")
                block.toolStatus = .cancelled
            default:
                break
            }
        }

        for i in messages[msgIdx].blocks.indices {
            if case .text = messages[msgIdx].blocks[i].kind, !messages[msgIdx].blocks[i].content.isEmpty {
                messages[msgIdx].blocks[i].cachedMarkdown = MarkdownContent(prepareMarkdownForRender(messages[msgIdx].blocks[i].content))
                cacheAttributedString(for: messages[msgIdx].blocks[i])
            }
        }

    }
}
