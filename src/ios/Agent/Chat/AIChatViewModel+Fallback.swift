import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Auto-Retry + Group-Level Fallback

extension AIChatViewModel {

    // MARK: - Auto-Retry on Network Errors

    nonisolated static let retryDelays = [3, 5, 10, 15, 30]

    /// Budget for a transient the SERVER answered with a 5xx (`isServerCapacityTransient`).
    nonisolated static let serverCapacityRetryDelays = [2, 5]

    /// Which retry budget this error gets on the current model before the group falls back.
    nonisolated static func retryDelaysFor(error: Error, hasGroup: Bool) -> [Int] {
        guard hasGroup, (error as? LLMError)?.isServerCapacityTransient == true else {
            return retryDelays
        }
        return serverCapacityRetryDelays
    }

    nonisolated func retryDelaysFor(error: Error, hasGroup: Bool) -> [Int] {
        Self.retryDelaysFor(error: error, hasGroup: hasGroup)
    }

    func streamWithAutoRetry(
        provider initialProvider: any AgentProvider,
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        chatMessage: ChatMessage?,
        delays: [Int]? = nil,
        entryId: String? = nil
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        var lastError: Error?
        var currentProvider = initialProvider
        var checkedEntryId = entryId
        let retryDelays = delays ?? Self.retryDelays
        for attempt in 0...retryDelays.count {
            if attempt > 0 {
                try Task.checkCancellation()
                let delay = retryDelays[attempt - 1]
                self.autoRetryAttempt = attempt
                if let lastError {
                    let desc = (lastError as? LocalizedError)?.errorDescription ?? String(describing: lastError)
                    chatMessage?.error = desc
                }
                RetryLogStore.shared.record(RetryLogEvent(
                    kind: .autoRetry,
                    attempt: attempt, maxAttempts: retryDelays.count, delaySeconds: delay,
                    reason: lastError.map(Self.retryLogReason) ?? "",
                    model: retryLogModelLabel(entryId: resolveCurrentEntry()?.id)
                ), key: retryLogKey)
                do {
                    for remaining in stride(from: delay, through: 1, by: -1) {
                        self.autoRetryCountdown = remaining
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        try Task.checkCancellation()
                    }
                } catch {
                    self.autoRetryAttempt = 0
                    self.autoRetryCountdown = 0
                    chatMessage?.error = nil
                    throw error
                }
                self.autoRetryCountdown = 0
                chatMessage?.error = nil

                if let entry = resolveCurrentEntry() {
                    let newProvider = await makeAgentProvider(for: entry)
                    if newProvider.model.id != currentProvider.model.id {
                        logger.info("🔄 Retry: model changed during countdown \(currentProvider.model.id) → \(newProvider.model.id)")
                        currentProvider = newProvider
                        checkedEntryId = entry.id
                    }
                }
            }
            do {
                var thinkLvl = sessionId.flatMap { ProviderConfigStore.shared.inferenceConfig(for: $0)?.thinkingLevel } ?? .off
                if let entry = resolveCurrentEntry() {
                    thinkLvl = min(thinkLvl, entry.effectiveMaxThinkingLevel)
                }
                if let hit = providerProblem(forEntryId: checkedEntryId) {
                    logger.error("🔀ROUTE auto-retry: entry=\(checkedEntryId ?? "nil") \(String(describing: hit.problem)) instance=\(hit.identity.instanceId) — not sending")
                    throw LLMError.providerError(message: ProviderAvailabilityRules.message(hit.problem, identity: hit.identity))
                }
                let stream = try await currentProvider.streamAgentMessage(
                    messages: messages,
                    systemPrompt: systemPrompt,
                    tools: tools,
                    maxTokens: maxTokens,
                    thinkingLevel: thinkLvl
                )
                if attempt > 0 {
                    RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .succeeded, kind: .autoRetry)
                }
                self.autoRetryAttempt = 0
                return stream
            } catch let error as LLMError where error.isRetryable {
                lastError = error
                continue
            } catch {
                self.autoRetryAttempt = 0
                if attempt > 0 {
                    RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .failed, kind: .autoRetry)
                }
                throw error
            }
        }
        self.autoRetryAttempt = 0
        RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .failed, kind: .autoRetry)
        throw lastError!
    }


    // MARK: - Exhausted-group error

    /// The error the three exhaustion branches of `streamWithGroupFallback` throw: the "⚠️ model
    /// (instance): reason" trail plus the last model's own words, so the user sees why every candidate was
    /// passed over.
    func groupExhaustedError(fallbackTrail: [(model: String, instance: String, reason: String)],
                             finalError: Error) -> Error {
        guard !fallbackTrail.isEmpty else { return finalError }
        let trailLines = fallbackTrail.map { "⚠️ \($0.model) (\($0.instance)): \($0.reason)" }
        let finalDesc = (finalError as? LocalizedError)?.errorDescription ?? finalError.localizedDescription
        return LLMError.providerError(message: trailLines.joined(separator: "\n") + "\n" + finalDesc)
    }

    // MARK: - Group-Level Fallback

    /// Resolve the entry and open a stream.
    func streamWithGroupFallback(
        provider initialProvider: any AgentProvider,
        messages: [AgentMessage],
        baseSystemPrompt: String,
        systemPrompt initialSystemPrompt: String?,
        tools: [AgentToolDefinition],
        model: LLMModel,
        lastContextTokens: Int = 0,
        chatMessage: ChatMessage?,
        activeGroupId: inout String?,
        activeEntryId: inout String?
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        var currentProvider = initialProvider
        var currentSystemPrompt = initialSystemPrompt
        var currentEntryId = activeEntryId
        var triedEntries: Set<String> = []
        if let eid = currentEntryId { triedEntries.insert(eid) }

        do {
            let _aeid = activeEntryId; let _agid = activeGroupId
            logger.info("🔀ROUTE start: activeEntryId=\(_aeid ?? "nil") activeGroupId=\(_agid ?? "nil") provider=\(initialProvider.name)")
        }

        while true {
            if let hit = providerProblem(forEntryId: currentEntryId), let unavailableEid = currentEntryId {
                let store = ProviderConfigStore.shared
                let trailLine = (model: hit.identity.modelName, instance: hit.identity.instanceLabel,
                                 reason: ProviderAvailabilityRules.reason(hit.problem))
                let group = activeGroupId.flatMap { store.group(for: $0) }
                let candidate = group.flatMap {
                    ModelGroupRouter.nextFallback(group: $0, currentEntryId: unavailableEid, store: store)
                }
                let step = ProviderAvailabilityRules.nextStep(
                    hasGroup: group != nil,
                    candidate: candidate.flatMap { store.entry(for: $0) != nil ? $0 : nil },
                    tried: triedEntries)
                logger.error("🔀ROUTE entry=\(unavailableEid) provider \(String(describing: hit.problem)) instance=\(hit.identity.instanceId) group=\(activeGroupId ?? "nil") → \(String(describing: step))")
                switch step {
                case .failNoGroup:
                    throw LLMError.providerError(message: ProviderAvailabilityRules.message(hit.problem, identity: hit.identity))
                case .failExhausted:
                    fallbackReasons.append(trailLine)
                    if let group {
                        let skipped = ModelGroupRouter.unavailableMembers(group: group, store: store)
                            .filter { !($0.model == trailLine.model && $0.instance == trailLine.instance) }
                        fallbackReasons.append(contentsOf: skipped)
                    }
                    throw groupExhaustedError(
                        fallbackTrail: fallbackReasons,
                        finalError: LLMError.providerError(message: AppLocalized("No usable model is left in this model group.")))
                case .advance(let nextEntryId):
                    guard let nextEntry = store.entry(for: nextEntryId) else {
                        throw LLMError.providerError(message: ProviderAvailabilityRules.message(hit.problem, identity: hit.identity))
                    }
                    fallbackReasons.append(trailLine)
                    logger.info("🔀ROUTE provider unavailable, advancing: \(unavailableEid) → \(nextEntryId) (model=\(nextEntry.model.id) instance=\(nextEntry.providerInstanceId))")
                    triedEntries.insert(nextEntryId)
                    currentEntryId = nextEntryId
                    currentProvider = await makeAgentProvider(for: nextEntry)
                    var rebuiltPrompt = baseSystemPrompt
                    if let capFragment = nextEntry.model.capabilityPromptFragment {
                        rebuiltPrompt += "\n\n" + capFragment
                    }
                    if let behaviorFragment = nextEntry.model.agentBehaviorPromptFragment {
                        rebuiltPrompt += "\n\n" + behaviorFragment
                    }
                    currentSystemPrompt = rebuiltPrompt
                    continue
                }
            }
            do {
                logger.info("🔀ROUTE trying entry=\(currentEntryId ?? "nil") provider=\(currentProvider.name) tried=\(triedEntries)")
                let currentModel = currentEntryId.flatMap { ProviderConfigStore.shared.entry(for: $0)?.model } ?? model
                let maxTok = dynamicMaxTokens(provider: currentProvider, model: currentModel, lastContextTokens: lastContextTokens)
                var thinkLvl = sessionId.flatMap { ProviderConfigStore.shared.inferenceConfig(for: $0)?.thinkingLevel } ?? .off
                if let eid = currentEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                    thinkLvl = min(thinkLvl, entry.effectiveMaxThinkingLevel)
                }
                let stream = try await currentProvider.streamAgentMessage(
                    messages: messages,
                    systemPrompt: currentSystemPrompt,
                    tools: tools,
                    maxTokens: maxTok,
                    thinkingLevel: thinkLvl
                )
                let prevEntryId = activeEntryId
                if currentEntryId != activeEntryId, let currentEntryId,
                   let groupId = activeGroupId, let sid = sessionId {
                    logger.info("🔀ROUTE success with different entry: \(prevEntryId ?? "nil") → \(currentEntryId)")
                    activeEntryId = currentEntryId
                    if pendingModelSwitch {
                        logger.info("🔀ROUTE binding NOT updated — user switch pending, keeping their pick")
                        return stream
                    }
                    let binding = SessionModelBinding(
                        sessionId: sid,
                        primarySource: .group(groupId: groupId, resolvedEntryId: currentEntryId),
                        subModelSource: ProviderConfigStore.shared.binding(for: sid)?.subModelSource
                    )
                    ProviderConfigStore.shared.setBinding(binding, for: sid)
                    if let entry = ProviderConfigStore.shared.entry(for: currentEntryId) {
                        Task { await ChatStore.shared.updateSessionModelId(sid, modelId: entry.model.id) }
                    }
                    if let newEntry = ProviderConfigStore.shared.entry(for: currentEntryId) {
                        let maxLevel = newEntry.effectiveMaxThinkingLevel
                        if var cfg = ProviderConfigStore.shared.inferenceConfig(for: sid),
                           cfg.thinkingLevel > maxLevel {
                            cfg.thinkingLevel = maxLevel
                            ProviderConfigStore.shared.setInferenceConfig(cfg, for: sid)
                        }
                    }
                    logger.info("🔀ROUTE binding updated to entry \(currentEntryId)")
                } else {
                    logger.info("🔀ROUTE success with original entry=\(currentEntryId ?? "nil")")
                }
                return stream
            } catch let error as LLMError where error.isFallbackable {
                logger.error("🔀ROUTE entry=\(currentEntryId ?? "nil") fallbackable error: \(error.localizedDescription)")
                if let eid = currentEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                    let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                    fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: error.fallbackReason))
                }

                let gid = activeGroupId
                let eid = currentEntryId
                guard let groupId = gid,
                      let currentEid = eid,
                      let group = ProviderConfigStore.shared.group(for: groupId) else {
                    logger.error("🔀ROUTE no group context, re-throwing. groupId=\(gid ?? "nil") entryId=\(eid ?? "nil")")
                    throw error
                }

                let nextEntryId = ModelGroupRouter.nextFallback(
                    group: group, currentEntryId: currentEid, store: ProviderConfigStore.shared
                )
                logger.info("🔀ROUTE nextFallback returned: \(nextEntryId ?? "nil")")

                guard let nextEntryId,
                      !triedEntries.contains(nextEntryId),
                      let nextEntry = ProviderConfigStore.shared.entry(for: nextEntryId) else {
                    logger.error("🔀ROUTE exhausted: nextEntryId=\(nextEntryId ?? "nil") alreadyTried=\(nextEntryId.map { triedEntries.contains($0) } ?? false)")
                    let skipped = ModelGroupRouter.unavailableMembers(group: group, store: ProviderConfigStore.shared)
                    fallbackReasons.append(contentsOf: skipped)
                    throw groupExhaustedError(fallbackTrail: fallbackReasons, finalError: error)
                }

                logger.info("🔀ROUTE advancing: \(currentEid) → \(nextEntryId) (model=\(nextEntry.model.id) instance=\(nextEntry.providerInstanceId))")
                triedEntries.insert(nextEntryId)
                currentEntryId = nextEntryId
                currentProvider = await makeAgentProvider(for: nextEntry)
                var rebuiltPrompt = baseSystemPrompt
                if let capFragment = nextEntry.model.capabilityPromptFragment {
                    rebuiltPrompt += "\n\n" + capFragment
                }
                if let behaviorFragment = nextEntry.model.agentBehaviorPromptFragment {
                    rebuiltPrompt += "\n\n" + behaviorFragment
                }
                currentSystemPrompt = rebuiltPrompt
            } catch {
                let groupFallbackStrategy = activeGroupId
                    .flatMap { ProviderConfigStore.shared.group(for: $0) }?.fallbackStrategy ?? .limited
                if groupFallbackStrategy == .always {
                    logger.error("🔀ROUTE entry=\(currentEntryId ?? "nil") always-strategy, immediate fallback for: \(error.localizedDescription)")
                    if let eid = currentEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                        fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: (error as? LLMError)?.fallbackReason ?? AppLocalized("Error")))
                    }

                    let gid = activeGroupId
                    let eid = currentEntryId
                    guard let groupId = gid,
                          let currentEid = eid,
                          let group = ProviderConfigStore.shared.group(for: groupId) else {
                        logger.error("🔀ROUTE no group context (always), re-throwing. groupId=\(gid ?? "nil") entryId=\(eid ?? "nil")")
                        throw error
                    }

                    let nextEntryId = ModelGroupRouter.nextFallback(
                        group: group, currentEntryId: currentEid, store: ProviderConfigStore.shared
                    )
                    logger.info("🔀ROUTE always-strategy nextFallback returned: \(nextEntryId ?? "nil")")

                    guard let nextEntryId,
                          !triedEntries.contains(nextEntryId),
                          let nextEntry = ProviderConfigStore.shared.entry(for: nextEntryId) else {
                        logger.error("🔀ROUTE always-strategy exhausted: nextEntryId=\(nextEntryId ?? "nil") alreadyTried=\(nextEntryId.map { triedEntries.contains($0) } ?? false)")
                        let skipped = ModelGroupRouter.unavailableMembers(group: group, store: ProviderConfigStore.shared)
                        fallbackReasons.append(contentsOf: skipped)
                        throw groupExhaustedError(fallbackTrail: fallbackReasons, finalError: error)
                    }

                    logger.info("🔀ROUTE always-strategy advancing: \(currentEid) → \(nextEntryId) (model=\(nextEntry.model.id) instance=\(nextEntry.providerInstanceId))")
                    triedEntries.insert(nextEntryId)
                    currentEntryId = nextEntryId
                    currentProvider = await makeAgentProvider(for: nextEntry)
                    var rebuiltPrompt = baseSystemPrompt
                    if let capFragment = nextEntry.model.capabilityPromptFragment {
                        rebuiltPrompt += "\n\n" + capFragment
                    }
                    if let behaviorFragment = nextEntry.model.agentBehaviorPromptFragment {
                        rebuiltPrompt += "\n\n" + behaviorFragment
                    }
                    currentSystemPrompt = rebuiltPrompt
                    continue
                }

                logger.error("🔀ROUTE entry=\(currentEntryId ?? "nil") non-fallbackable error, using auto-retry: \(error.localizedDescription)")
                let hasFallbackTarget: Bool = {
                    guard let gid = activeGroupId, let eid = currentEntryId,
                          let group = ProviderConfigStore.shared.group(for: gid) else { return false }
                    return ModelGroupRouter.nextFallback(group: group, currentEntryId: eid, store: ProviderConfigStore.shared) != nil
                }()
                if (error as? LLMError)?.isServerCapacityTransient == true, hasFallbackTarget {
                    let code = (error as? LLMError)?.httpStatusCode ?? 0
                    logger.info("🔀ROUTE HTTP \(code) from the server — short retry budget \(Self.serverCapacityRetryDelays)s before falling back")
                }
                let retryModel = currentEntryId.flatMap { ProviderConfigStore.shared.entry(for: $0)?.model } ?? model
                do {
                    let stream = try await streamWithAutoRetry(
                        provider: currentProvider,
                        messages: messages,
                        systemPrompt: currentSystemPrompt,
                        tools: tools,
                        maxTokens: dynamicMaxTokens(provider: currentProvider, model: retryModel, lastContextTokens: lastContextTokens),
                        chatMessage: chatMessage,
                        delays: retryDelaysFor(error: error, hasGroup: hasFallbackTarget),
                        entryId: currentEntryId
                    )
                    let prevEntryId = activeEntryId
                    if currentEntryId != activeEntryId, let currentEntryId,
                       let groupId = activeGroupId, let sid = sessionId {
                        logger.info("🔀ROUTE auto-retry success with different entry: \(prevEntryId ?? "nil") → \(currentEntryId)")
                        activeEntryId = currentEntryId
                        if !pendingModelSwitch {
                            let binding = SessionModelBinding(
                                sessionId: sid,
                                primarySource: .group(groupId: groupId, resolvedEntryId: currentEntryId),
                                subModelSource: ProviderConfigStore.shared.binding(for: sid)?.subModelSource
                            )
                            ProviderConfigStore.shared.setBinding(binding, for: sid)
                            if let entry = ProviderConfigStore.shared.entry(for: currentEntryId) {
                                Task { await ChatStore.shared.updateSessionModelId(sid, modelId: entry.model.id) }
                            }
                        }
                    }
                    return stream
                } catch {
                    logger.error("🔀ROUTE auto-retry exhausted for entry=\(currentEntryId ?? "nil"), attempting group fallback")
                    if let eid = currentEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                        fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: AppLocalized("Retries exhausted")))
                    }

                    let gid = activeGroupId
                    let eid = currentEntryId
                    guard let groupId = gid,
                          let currentEid = eid,
                          let group = ProviderConfigStore.shared.group(for: groupId) else {
                        logger.error("🔀ROUTE no group context after retry exhaustion, re-throwing. groupId=\(gid ?? "nil") entryId=\(eid ?? "nil")")
                        throw error
                    }

                    let nextEntryId = ModelGroupRouter.nextFallback(
                        group: group, currentEntryId: currentEid, store: ProviderConfigStore.shared
                    )
                    logger.info("🔀ROUTE after retry exhaustion, nextFallback returned: \(nextEntryId ?? "nil")")

                    guard let nextEntryId,
                          !triedEntries.contains(nextEntryId),
                          let nextEntry = ProviderConfigStore.shared.entry(for: nextEntryId) else {
                        logger.error("🔀ROUTE exhausted all entries after retry: nextEntryId=\(nextEntryId ?? "nil") alreadyTried=\(nextEntryId.map { triedEntries.contains($0) } ?? false)")
                        let skipped = ModelGroupRouter.unavailableMembers(group: group, store: ProviderConfigStore.shared)
                        fallbackReasons.append(contentsOf: skipped)
                        throw groupExhaustedError(fallbackTrail: fallbackReasons, finalError: error)
                    }

                    logger.info("🔀ROUTE after retry exhaustion, advancing: \(currentEid) → \(nextEntryId) (model=\(nextEntry.model.id) instance=\(nextEntry.providerInstanceId))")
                    triedEntries.insert(nextEntryId)
                    currentEntryId = nextEntryId
                    currentProvider = await makeAgentProvider(for: nextEntry)
                    var rebuiltPrompt = baseSystemPrompt
                    if let capFragment = nextEntry.model.capabilityPromptFragment {
                        rebuiltPrompt += "\n\n" + capFragment
                    }
                    if let behaviorFragment = nextEntry.model.agentBehaviorPromptFragment {
                        rebuiltPrompt += "\n\n" + behaviorFragment
                    }
                    currentSystemPrompt = rebuiltPrompt
                }
            }
        }
    }

    // MARK: - Group Fallback Until Content

    /// Wraps `streamWithGroupFallback` + `processStreamEvents` in a loop that keeps advancing through group
    /// entries when a model returns an empty response (HTTP 200 but no content blocks).
    func streamWithGroupFallbackUntilContent(
        provider: any AgentProvider,
        messages: [AgentMessage],
        baseSystemPrompt: String,
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        model: LLMModel,
        lastContextTokens: Int,
        chatMessage: ChatMessage?,
        msgIdx: Int,
        activeGroupId: inout String?,
        activeEntryId: inout String?
    ) async throws -> StreamResult {
        var emptyResponseEntries: Set<String> = []

        var currentProvider = provider
        var currentProviderEntry = activeEntryId
        func rebuildProviderIfEntryChanged() async {
            guard activeEntryId != currentProviderEntry,
                  let eid = activeEntryId,
                  let entry = ProviderConfigStore.shared.entry(for: eid) else { return }
            currentProvider = await makeAgentProvider(for: entry)
            currentProviderEntry = eid
        }

        while true {
            await rebuildProviderIfEntryChanged()
            let fbStream = try await streamWithGroupFallback(
                provider: currentProvider,
                messages: messages,
                baseSystemPrompt: baseSystemPrompt,
                systemPrompt: systemPrompt,
                tools: tools,
                model: model,
                lastContextTokens: lastContextTokens,
                chatMessage: chatMessage,
                activeGroupId: &activeGroupId,
                activeEntryId: &activeEntryId
            )
            await rebuildProviderIfEntryChanged()
            let result = try await processStreamEvents(
                stream: fbStream,
                msgIdx: msgIdx,
                provider: currentProvider
            )

            let hasReasoning = !(result.reasoningContent ?? "").isEmpty
            let isEmpty = result.assistantText.isEmpty && result.toolEntries.isEmpty
                && !hasReasoning && !result.isStreamInterrupted
                && result.stopReason != .maxTokens

            guard isEmpty else { return result }

            let entryKey = activeEntryId ?? "unknown"
            logger.error("🔀ROUTE-CONTENT entry=\(entryKey) returned empty response, advancing")
            if let eid = activeEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
                let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
                fallbackReasons.append((model: entry.model.displayName, instance: inst, reason: AppLocalized("Empty response")))
            }

            emptyResponseEntries.insert(entryKey)

            if let gid = activeGroupId, let group = ProviderConfigStore.shared.group(for: gid) {
                let available = group.memberEntryIds.filter { !emptyResponseEntries.contains($0) }
                if available.isEmpty {
                    logger.error("🔀ROUTE-CONTENT all entries returned empty, giving up")
                    return result
                }
            } else {
                return result
            }

            await MainActor.run {
                guard msgIdx < self.messages.count else { return }
                AIChatViewModel.clearUncommittedStreamTail(self.messages[msgIdx], committedBlockCount: self.committedBlockCount)
            }

            if let gid = activeGroupId, let currentEid = activeEntryId,
               let group = ProviderConfigStore.shared.group(for: gid) {
                let nextEid = ModelGroupRouter.nextFallback(
                    group: group, currentEntryId: currentEid, store: ProviderConfigStore.shared
                )
                if let nextEid, !emptyResponseEntries.contains(nextEid) {
                    logger.info("🔀ROUTE-CONTENT manually advancing: \(currentEid) → \(nextEid)")
                    activeEntryId = nextEid
                    if let sid = sessionId, !pendingModelSwitch {
                        let binding = SessionModelBinding(
                            sessionId: sid,
                            primarySource: .group(groupId: gid, resolvedEntryId: nextEid),
                            subModelSource: ProviderConfigStore.shared.binding(for: sid)?.subModelSource
                        )
                        ProviderConfigStore.shared.setBinding(binding, for: sid)
                    }
                } else {
                    logger.error("🔀ROUTE-CONTENT no more untried entries")
                    return result
                }
            }
        }
    }

}

// MARK: - Provider still usable? [T-provider-live-check]

// BEGIN ProviderAvailabilityRules
/// Whether the provider instance behind a model entry can still be used, and what a request about to be
/// sent should do when it cannot.
enum ProviderAvailabilityRules {
    /// Who a provider object was built for, remembered when it is built.
    struct Identity: Equatable {
        let entryId: String
        let modelName: String
        let instanceId: String
        let instanceLabel: String
    }

    enum Problem: Equatable {
        /// The provider instance is no longer in the config.
        case removed
        /// The provider instance is switched off in Settings.
        case disabled
    }

    /// Only these two make a provider unusable here.
    static func problem(instanceExists: Bool, instanceEnabled: Bool) -> Problem? {
        if !instanceExists { return .removed }
        if !instanceEnabled { return .disabled }
        return nil
    }

    enum Step: Equatable {
        /// Switch to this group member and check it too.
        case advance(to: String)
        /// No group to take another member from.
        case failNoGroup
        /// A group, but no member left that is usable and not yet tried.
        case failExhausted
    }

    /// What to do about an unusable provider. `candidate` is the router's next member (already filtered to
    /// usable ones), nil when it has none.
    static func nextStep(hasGroup: Bool, candidate: String?, tried: Set<String>) -> Step {
        guard hasGroup else { return .failNoGroup }
        guard let candidate, !tried.contains(candidate) else { return .failExhausted }
        return .advance(to: candidate)
    }

    /// The short reason on a fallback trail line.
    static func reason(_ problem: Problem) -> String {
        switch problem {
        case .removed: return AppLocalized("Provider removed")
        case .disabled: return AppLocalized("Provider disabled")
        }
    }

    /// The whole error, when there is nothing to fall back to.
    static func message(_ problem: Problem, identity: Identity) -> String {
        switch problem {
        case .removed:
            return AppLocalized("The provider \(identity.instanceLabel) was removed, so \(identity.modelName) can no longer be used. Choose another model to continue.")
        case .disabled:
            return AppLocalized("The provider \(identity.instanceLabel) is disabled, so \(identity.modelName) cannot be used. Enable it in Settings or choose another model to continue.")
        }
    }
}
// END ProviderAvailabilityRules

extension AIChatViewModel {
    /// Remember who a provider object is being built for (see `Identity`).
    func noteProviderIdentity(for entry: ModelEntry) {
        let label = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        providerIdentities[entry.id] = ProviderAvailabilityRules.Identity(
            entryId: entry.id, modelName: entry.model.displayName,
            instanceId: entry.providerInstanceId, instanceLabel: label)
    }

    /// The reason the provider behind `entryId` can no longer be used, or nil when it can - or when nothing
    /// is known about it, which never blocks.
    func providerProblem(forEntryId entryId: String?) -> (problem: ProviderAvailabilityRules.Problem, identity: ProviderAvailabilityRules.Identity)? {
        guard let entryId else { return nil }
        let store = ProviderConfigStore.shared
        let known = providerIdentities[entryId] ?? store.entry(for: entryId).map { entry in
            ProviderAvailabilityRules.Identity(
                entryId: entry.id, modelName: entry.model.displayName,
                instanceId: entry.providerInstanceId,
                instanceLabel: store.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider)
        }
        guard let known else { return nil }
        let instance = store.instance(for: known.instanceId)
        guard let problem = ProviderAvailabilityRules.problem(
            instanceExists: instance != nil, instanceEnabled: instance?.isEnabled ?? false) else { return nil }
        return (problem, known)
    }
}

// MARK: - Retry log (one run) [T-retry-log-sheet]

// BEGIN RetryLogTypes
/// One retry-related event of an agent run, for the yellow retry marker in front of "<name> is
/// thinking…" and the details sheet it opens.
struct RetryLogEvent: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A countdown before re-sending a request that failed to open.
        case autoRetry
        /// The stream broke off mid-reply; the turn is re-requested.
        case streamInterrupted
        /// The model group switched to another member.
        case modelSwitch
        /// An empty reply after a tool result; re-asked once with a reminder.
        case emptyResponse
    }
    enum Outcome: Equatable {
        case pending, succeeded, failed
        /// The run ended (stopped, or failed elsewhere) before this resolved.
        case unfinished
    }

    let id = UUID()
    let time = Date()
    let kind: Kind
    var attempt: Int? = nil
    var maxAttempts: Int? = nil
    var delaySeconds: Int? = nil
    var reason: String
    var model: String
    var switchedTo: String? = nil
    var outcome: Outcome = .pending
}

/// The retry events of each conversation's current run, keyed by `AIChatViewModel.retryLogKey`.
@MainActor
final class RetryLogStore: ObservableObject {
    static let shared = RetryLogStore()
    @Published private(set) var events: [String: [RetryLogEvent]] = [:]

    func events(for key: String) -> [RetryLogEvent] { events[key] ?? [] }

    /// A retry is under way: started, and not yet recovered, failed for good or stopped.
    func isRetrying(key: String) -> Bool {
        events[key]?.contains { $0.outcome == .pending } ?? false
    }

    func beginRun(key: String) {
        if events[key] != nil { events[key] = nil }
    }

    func record(_ event: RetryLogEvent, key: String) {
        events[key, default: []].append(event)
        logger.info("[RetryLog] key=\(key.prefix(8)) +\(String(describing: event.kind)) attempt=\(event.attempt.map(String.init) ?? "-")/\(event.maxAttempts.map(String.init) ?? "-") model=\(event.model) total=\(self.events[key]?.count ?? 0)")
    }

    /// Settle the run's still-pending events - all of them, or only `kind`.
    func resolvePending(key: String, outcome: RetryLogEvent.Outcome, kind: RetryLogEvent.Kind? = nil) {
        func matches(_ e: RetryLogEvent) -> Bool { e.outcome == .pending && (kind == nil || e.kind == kind) }
        guard var list = events[key], list.contains(where: matches) else { return }
        for i in list.indices where matches(list[i]) { list[i].outcome = outcome }
        events[key] = list
    }

    /// The run is over (finished, failed, or stopped): settle and drop its log.
    func endRun(key: String) {
        guard let list = events[key] else { return }
        let pending = list.filter { $0.outcome == .pending }.count
        let summary = list.map { "\($0.kind)/\($0.outcome == .pending ? "unfinished" : String(describing: $0.outcome))" }
            .joined(separator: ",")
        logger.info("[RetryLog] key=\(key.prefix(8)) run ended: \(list.count) event(s), \(pending) unfinished [\(summary)]")
        events[key] = nil
    }
}
// END RetryLogTypes

extension AIChatViewModel {
    /// Which conversation a retry event belongs to; also handed to the footer that draws the marker.
    var retryLogKey: String { sessionId ?? "vm-\(vmInstanceId)" }

    /// "Model (Instance)", the same shape as the fallback trail lines.
    func retryLogModelLabel(entryId: String?) -> String {
        guard let eid = entryId, let entry = ProviderConfigStore.shared.entry(for: eid) else {
            return AppLocalized("Unknown model")
        }
        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        return "\(entry.model.displayName) (\(inst))"
    }

    nonisolated static func retryLogReason(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
