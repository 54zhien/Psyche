import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Provider Factory

extension AIChatViewModel {

    // MARK: - Provider Factory

    /// Construct an AgentProvider from a ModelEntry by looking up its ProviderInstance and credential.
    func makeAgentProvider(for entry: ModelEntry) async -> AgentProvider {
        let box = openCodeSessionBox
        noteProviderIdentity(for: entry)  // [T-provider-live-check]
        let provider = await Self.makeAgentProvider(
            for: entry,
            resolveSessionId: { box.value }
        )
        applyPendingThoughtSignatures(to: provider)
        return provider
    }

    /// Hand the session's persisted signatures to a newly built provider.
    func applyPendingThoughtSignatures(to provider: AgentProvider) {
        guard !pendingThoughtSignatures.isEmpty else { return }
        if let gemini = provider as? GeminiAgentProvider {
            gemini.restoreToolCallMetadata(pendingThoughtSignatures)
        } else if let antigravity = provider as? AntigravityAgentProvider {
            antigravity.restoreToolCallMetadata(pendingThoughtSignatures)
        }
    }

    /// Static variant - used by sub-task call sites (title generation, etc.) that do not have a viewmodel
    /// context.
    static func makeAgentProvider(for entry: ModelEntry, sessionId: String?) async -> AgentProvider {
        await makeAgentProvider(for: entry, resolveSessionId: { sessionId })
    }

    /// Static variant whose OpenCode session id is resolved per request rather than captured at
    /// construction.
    static func makeAgentProvider(
        for entry: ModelEntry,
        resolveSessionId: @escaping @Sendable () -> String?
    ) async -> AgentProvider {
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId) else {
            logger.error("No ProviderInstance found for entry \(entry.id)")
            return AnthropicAgentProvider(provider: AnthropicProvider(apiKey: "", model: entry.model))
        }
        func wrap(_ p: OpenAIProvider) -> OpenAIProvider {
            if instance.isOpenCodeChannel {
                OpenCodeChannel.attach(to: p, resolveSessionId: resolveSessionId)
            }
            return LLMProviderFactory.applyModelOverrides(p, entry: entry)
        }
        switch instance.providerType {
        case .anthropic:
            return AnthropicAgentProvider(provider: LLMProviderFactory.makeAnthropicProvider(instance: instance, model: entry.model))
        case .gemini:
            return GeminiAgentProvider(provider: await LLMProviderFactory.makeGeminiProvider(instance: instance, model: entry.model))
        case .openAI:
            return OpenAIAgentProvider(provider: wrap(LLMProviderFactory.makeOpenAIProvider(instance: instance, model: entry.model)))
        case .antigravity:
            return AntigravityAgentProvider(provider: await LLMProviderFactory.makeAntigravityProvider(instance: instance, model: entry.model))
        case .openRouter:
            return OpenAIAgentProvider(provider: wrap(LLMProviderFactory.makeOpenRouterProvider(instance: instance, model: entry.model)))
        case .openAIResponses:
            return OpenAIAgentProvider(provider: wrap(LLMProviderFactory.makeOpenAIResponsesProvider(instance: instance, model: entry.model)))
        case .xAI:
            return OpenAIAgentProvider(provider: wrap(LLMProviderFactory.makeXAIProvider(instance: instance, model: entry.model)))
        case .kimiCode:
            return OpenAIAgentProvider(provider: wrap(LLMProviderFactory.makeKimiProvider(instance: instance, model: entry.model)))
        case .githubCopilot:
            return OpenAIAgentProvider(
                provider: LLMProviderFactory.makeCopilotProvider(instance: instance, model: entry.model))
        case .unsupported:
            logger.error("\(instance.providerType) has no agent provider; returning placeholder")
            return AnthropicAgentProvider(provider: AnthropicProvider(apiKey: "", model: entry.model))
        }
    }

    /// Build an AnthropicAgentProvider for cache keep-alive warmup, reusing the same entry that was used in
    /// the last agent loop.
    func makeAnthropicProviderForWarmup() -> AnthropicAgentProvider? {
        guard let entry = keepAliveEntry else { return nil }
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId),
              instance.providerType == .anthropic else { return nil }
        RequestBodyPatcher.setExtendedCacheTTL(self.enhancedCacheEnabled)
        return AnthropicAgentProvider(provider: LLMProviderFactory.makeAnthropicProvider(instance: instance, model: entry.model))
    }


    /// Resolve the current session's primary model entry from its binding, or fall back to defaults.
    private struct ResolveCacheKey: Hashable {
        let sessionId: String
        let cachedModelId: String
        let defaultGroupId: String
        let configRevision: UInt
        let authRevision: UInt
    }
    private static var resolveCache: [ResolveCacheKey: String] = [:]
    /// Negatives (no resolvable entry) are cached too, as the sentinel below - the no-config/no-credential
    /// path is itself moderately expensive to re-walk.
    private static let resolveNilSentinel = "\u{0}nil"

    func resolveCurrentEntry() -> ModelEntry? {
        let store = ProviderConfigStore.shared
        let key = ResolveCacheKey(
            sessionId: sessionId ?? "",
            cachedModelId: cachedSessionModelId,
            defaultGroupId: store.defaultPrimaryGroupId ?? "",
            configRevision: store.configRevision,
            authRevision: store.authRevision
        )
        if let cachedId = Self.resolveCache[key] {
            if cachedId == Self.resolveNilSentinel { return nil }
            if let entry = store.entry(for: cachedId) { return entry }
        }
        let resolved = resolveCurrentEntryUncached()
        Self.resolveCache[key] = resolved?.id ?? Self.resolveNilSentinel
        return resolved
    }

    private func resolveCurrentEntryUncached() -> ModelEntry? {
        let store = ProviderConfigStore.shared

        if let sid = sessionId, let binding = store.binding(for: sid) {
            switch binding.primarySource {
            case .directEntry(let entryId, _):
                if let entry = store.entry(for: entryId) {
                    logger.info("🔀RESOLVE directEntry=\(entryId) model=\(entry.model.id)")
                    return entry
                }
                logger.warning("🔀RESOLVE directEntry=\(entryId) missing, falling back to default group")
            case .group(let groupId, let resolvedEntryId):
                if let entry = store.entry(for: resolvedEntryId),
                   let inst = store.instance(for: entry.providerInstanceId),
                   inst.isEnabled, inst.hasAnyCredential, !entry.isHidden {
                    logger.info("🔀RESOLVE group=\(groupId) resolvedEntry=\(resolvedEntryId) model=\(entry.model.id)")
                    return entry
                }
                if let group = store.group(for: groupId),
                   let freshEntryId = ModelGroupRouter.resolve(group: group, sessionId: sid, store: store),
                   let entry = store.entry(for: freshEntryId) {
                    logger.warning("🔀RESOLVE group=\(groupId) resolvedEntry=\(resolvedEntryId) unavailable (deleted/disabled/hidden), re-resolved to \(freshEntryId) model=\(entry.model.id)")
                    return entry
                }
                logger.warning("🔀RESOLVE group=\(groupId) resolvedEntry=\(resolvedEntryId) unavailable and group has no available member, falling back to default group")
            }
        } else {
            logger.info("🔀RESOLVE no binding for session=\(self.sessionId ?? "nil")")
        }

        if !cachedSessionModelId.isEmpty {
            let matching = store.modelEntries.filter { $0.model.id == cachedSessionModelId && !$0.isHidden }

            if let groupId = store.defaultPrimaryGroupId,
               let group = store.group(for: groupId) {
                let groupMemberSet = Set(group.memberEntryIds)
                let inGroup = matching.filter { groupMemberSet.contains($0.id) }
                if let entry = inGroup.first(where: { e in
                    guard let inst = store.instance(for: e.providerInstanceId) else { return false }
                    return inst.isEnabled && inst.hasAnyCredential
                }) {
                    logger.info("🔀RESOLVE via cachedSessionModelId=\(self.cachedSessionModelId) → entry=\(entry.id) (defaultGroup member, credentialed)")
                    return entry
                }
                if let entry = inGroup.first {
                    logger.info("🔀RESOLVE via cachedSessionModelId=\(self.cachedSessionModelId) → entry=\(entry.id) (defaultGroup member, no-credential fallback)")
                    return entry
                }
            }

            if let entry = matching.first(where: { e in
                guard let inst = store.instance(for: e.providerInstanceId) else { return false }
                return inst.isEnabled && inst.hasAnyCredential
            }) {
                logger.info("🔀RESOLVE via cachedSessionModelId=\(self.cachedSessionModelId) → entry=\(entry.id) (credentialed, outside default group)")
                return entry
            }
            if let entry = matching.first(where: { e in
                store.instance(for: e.providerInstanceId)?.isEnabled == true
            }) {
                logger.warning("🔀RESOLVE via cachedSessionModelId=\(self.cachedSessionModelId) → entry=\(entry.id) (NO CREDENTIAL — request will likely fail)")
                return entry
            }
            if let entry = matching.first {
                logger.warning("🔀RESOLVE via cachedSessionModelId=\(self.cachedSessionModelId) → entry=\(entry.id) (instance disabled/missing)")
                return entry
            }
        }

        let resolveId = sessionId ?? "__resolve__"
        if let groupId = store.defaultPrimaryGroupId,
           let group = store.group(for: groupId),
           let entryId = ModelGroupRouter.resolve(group: group, sessionId: resolveId, store: store) {
            logger.info("🔀RESOLVE via default group=\(groupId) → entry=\(entryId)")
            return store.entry(for: entryId)
        }

        logger.warning("🔀RESOLVE no config store data, returning nil")
        return nil
    }

    /// Resolve a sub-model entry for lightweight tasks (title gen, etc.).
    func resolveSubEntry() -> ModelEntry? {
        let store = ProviderConfigStore.shared

        if let sid = sessionId, let binding = store.binding(for: sid),
           let sub = binding.subModelSource,
           let entry = Self.resolveSourceForSubTasks(sub, sessionId: sid, store: store) {
            return entry
        }

        return resolveCurrentEntry()
    }

    // MARK: - [T-ios-regen-title-model-resolution #112] Shared sub-task source resolution

    /// Resolve one SessionModelSource for sub-tasks (title generation etc.).
    static func resolveSourceForSubTasks(
        _ source: SessionModelSource,
        sessionId: String,
        store: ProviderConfigStore
    ) -> ModelEntry? {
        switch source {
        case .directEntry(let entryId, _):
            return store.entry(for: entryId)
        case .group(let groupId, let resolvedEntryId):
            if let group = store.group(for: groupId),
               let freshEntryId = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store),
               let entry = store.entry(for: freshEntryId) {
                return entry
            }
            if let entry = store.entry(for: resolvedEntryId),
               let inst = store.instance(for: entry.providerInstanceId),
               inst.isEnabled, inst.hasAnyCredential, !entry.isHidden {
                return entry
            }
            return nil
        }
    }

    /// Expand one sub-task source into its FULL within-group traversal order - the router's first pick,
    /// then repeated `nextFallback` steps until the walk wraps back to the start.
    static func expandSourceForSubTasks(
        _ source: SessionModelSource,
        sessionId: String,
        store: ProviderConfigStore
    ) -> [ModelEntry] {
        switch source {
        case .directEntry(let entryId, _):
            return store.entry(for: entryId).map { [$0] } ?? []
        case .group(let groupId, let resolvedEntryId):
            guard let group = store.group(for: groupId) else {
                return store.entry(for: resolvedEntryId).map { [$0] } ?? []
            }
            var ids: [String] = []
            if let first = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store) {
                ids.append(first)
                var current = first
                while let next = ModelGroupRouter.nextFallback(group: group, currentEntryId: current, store: store),
                      !ids.contains(next) {
                    ids.append(next)
                    current = next
                }
            } else if let entry = store.entry(for: resolvedEntryId),
                      let inst = store.instance(for: entry.providerInstanceId),
                      inst.isEnabled, inst.hasAnyCredential, !entry.isHidden {
                return [entry]
            }
            return ids.compactMap { store.entry(for: $0) }
        }
    }

    /// aligned with Android's T334 rules (SessionListViewModel.regenerateTitle).
    static func isTitleEligible(_ entry: ModelEntry) -> Bool {
        if let modality = entry.baseModel.modalityOverride, !modality.contains(.textOutput) {
            return false
        }
        let idLower = entry.model.id.lowercased()
        let nonChat = ["tts", "voiceclone", "voicedesign", "embedding", "embed-", "whisper", "image", "video"]
        return !nonChat.contains { idLower.contains($0) }
    }

    /// regenerate-title fallback loop, mirroring Android: session sub-model → session primary (binding /
    /// session.modelId / default group) → every other available title-eligible entry.
    static func regenerateTitleCandidates(sessionId: String) async -> [ModelEntry] {
        let store = ProviderConfigStore.shared

        func isAvailable(_ entry: ModelEntry) -> Bool {
            guard let inst = store.instance(for: entry.providerInstanceId) else { return false }
            return inst.isEnabled && inst.hasAnyCredential && !entry.isHidden
        }

        var ordered: [ModelEntry] = []
        var seen = Set<String>()
        func push(_ entry: ModelEntry?) {
            guard let entry, !seen.contains(entry.id),
                  isAvailable(entry), Self.isTitleEligible(entry) else { return }
            seen.insert(entry.id)
            ordered.append(entry)
        }

        let binding = store.binding(for: sessionId)

        if let sub = binding?.subModelSource {
            for entry in Self.expandSourceForSubTasks(sub, sessionId: sessionId, store: store) {
                push(entry)
            }
        }
        if let primary = binding?.primarySource {
            for entry in Self.expandSourceForSubTasks(primary, sessionId: sessionId, store: store) {
                push(entry)
            }
        }
        if ordered.isEmpty, let session = await ChatStore.shared.getSession(sessionId) {
            let mid = session.modelId
            if !mid.isEmpty {
                let matching = store.modelEntries.filter { $0.model.id == mid }
                push(matching.first(where: isAvailable))
            }
        }
        if let gid = store.defaultPrimaryGroupId {
            for entry in Self.expandSourceForSubTasks(
                .group(groupId: gid, resolvedEntryId: ""), sessionId: sessionId, store: store) {
                push(entry)
            }
        }
        for entry in store.modelEntries {
            push(entry)
        }
        return ordered
    }

}
