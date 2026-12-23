import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Provider Factory

extension AIChatViewModel {

    // MARK: - Provider Factory

    func makeAgentProvider(for entry: ModelEntry) async -> AgentProvider {
        // [T-opencode-dedicated-channel] This instance path is the only one
        // that has a conversation to name, and it hands the factory a LIVE
        // resolver rather than today's value.
        //
        // A provider outlives the draft→session promotion: a new chat builds
        // its provider while `sessionId` is still nil, and the real UUID only
        // appears once `ensureSession()` persists the row. Passing `sessionId`
        // by value captured that nil, so the FIRST turn of every new
        // conversation reached OpenCode Go with no `x-opencode-session` — a
        // hard 400 — and later turns reached it with one. Reading it at
        // request-build time instead means the promotion is picked up with no
        // provider rebuild and no patch-the-provider step at the promotion
        // site (which is how Android solves the same problem).
        //
        // `@Sendable` + MainActor hop: the closure runs on the request-building
        // path, while `sessionId` is MainActor state. `assumeIsolated` is not
        // safe here (the builder is not guaranteed to be on main), so the value
        // is mirrored into a lock-guarded box that the VM keeps current.
        let box = openCodeSessionBox
        noteProviderIdentity(for: entry)  // [T-provider-live-check]
        let provider = await Self.makeAgentProvider(
            for: entry,
            resolveSessionId: { box.value },
            extendedCacheTTL: enhancedCacheEnabled
        )
        applyPendingThoughtSignatures(to: provider)
        return provider
    }

    /// Hand the session's persisted signatures to a newly built provider.
    /// Deliberately does NOT clear `pendingThoughtSignatures`: it is the
    /// session's durable record (rebuilt from the DB by `loadSession`), and the
    /// next provider this session builds needs exactly the same map. Clearing
    /// it after the first use is what left every later provider blind.
    func applyPendingThoughtSignatures(to provider: AgentProvider) {
        guard !pendingThoughtSignatures.isEmpty else { return }
        if let gemini = provider as? GeminiAgentProvider {
            gemini.restoreToolCallMetadata(pendingThoughtSignatures)
        } else if let antigravity = provider as? AntigravityAgentProvider {
            antigravity.restoreToolCallMetadata(pendingThoughtSignatures)
        }
    }

    /// Static variant — used by sub-task call sites (title generation, etc.)
    /// that don't have a viewmodel context. Same lookup logic as the instance
    /// method, since the resolution depends only on global state
    /// (ProviderConfigStore + LLMProviderFactory).
    /// - Parameter sessionId: the conversation this provider will serve, or nil
    ///   when there is none (title generation, Vision resolution, voice
    ///   correction, quick test). Only used by the OpenCode channel; nil simply
    ///   omits the header.
    ///
    ///   A fixed value is captured once. Anything attached to a LIVE
    ///   conversation should use the `resolveSessionId:` form instead, so a
    ///   draft's promotion to a real session is picked up — see
    ///   [T-opencode-dedicated-channel].
    ///
    ///   [T-opencode-every-entry] No default: a call that belongs to no
    ///   conversation passes `OpenCodeChannel.oneOffSessionId()` explicitly. The
    ///   old `= nil` default let voice correction, folder suggestion and Vision
    ///   send no id at all — a hard 400 on an OpenCode Go instance.
    static func makeAgentProvider(for entry: ModelEntry, sessionId: String?) async -> AgentProvider {
        await makeAgentProvider(for: entry, resolveSessionId: { sessionId })
    }

    /// [T-opencode-dedicated-channel] Static variant whose OpenCode session id
    /// is resolved per request rather than captured at construction.
    static func makeAgentProvider(
        for entry: ModelEntry,
        resolveSessionId: @escaping @Sendable () -> String?,
        extendedCacheTTL: Bool = false
    ) async -> AgentProvider {
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId) else {
            logger.error("No ProviderInstance found for entry \(entry.id)")
            return AnthropicAgentProvider(provider: AnthropicProvider(apiKey: "", model: entry.model))
        }
        // [T-model-custom-params] / [T-opencode-dedicated-channel] One seam for
        // every OpenAI-family branch below: the dedicated OpenCode channel,
        // then this entry's user overrides (temperature / top_p / custom
        // headers / extra body params). Defined once so the branches cannot
        // drift on which applied what.
        //
        // The channel installs a PER-REQUEST hook, so the session id is read
        // when each request is built rather than captured here.
        func wrap(_ p: OpenAIProvider) -> OpenAIProvider {
            if instance.isOpenCodeChannel {
                OpenCodeChannel.attach(to: p, resolveSessionId: resolveSessionId)
            }
            return LLMProviderFactory.applyModelOverrides(p, entry: entry)
        }
        switch instance.providerType {
        case .anthropic:
            return AnthropicAgentProvider(provider: LLMProviderFactory.makeAnthropicProvider(instance: instance, model: entry.model), extendedCacheTTL: extendedCacheTTL)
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
            // [T-copilot-no-chat-warning] No warning in the chat.
            //
            // There used to be a one-time banner here on first use. Removed: the
            // risk is already disclosed where the user can act on it — the
            // sign-in sheet's consent page must be accepted before a single
            // request goes out, and the provider row says "unofficial, use at
            // your own risk" before that. Repeating it inside the conversation
            // adds nothing the user has not already agreed to, and puts a
            // warning in the one place they cannot do anything about it.
            return OpenAIAgentProvider(
                provider: LLMProviderFactory.makeCopilotProvider(instance: instance, model: entry.model))
        case .unsupported:
            logger.error("\(instance.providerType) has no agent provider; returning placeholder")
            return AnthropicAgentProvider(provider: AnthropicProvider(apiKey: "", model: entry.model))
        }
    }

    /// Build an AnthropicAgentProvider for cache keep-alive warmup, reusing the
    /// same entry that was used in the last agent loop.
    func makeAnthropicProviderForWarmup() -> AnthropicAgentProvider? {
        guard let entry = keepAliveEntry else { return nil }
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: entry.providerInstanceId),
              instance.providerType == .anthropic else { return nil }
        return AnthropicAgentProvider(provider: LLMProviderFactory.makeAnthropicProvider(instance: instance, model: entry.model), extendedCacheTTL: enhancedCacheEnabled)
    }


    private struct ResolveCacheKey: Hashable {
        let sessionId: String
        let cachedModelId: String
        let defaultEntryId: String
        let configRevision: UInt
        let authRevision: UInt
    }
    private static var resolveCache: [ResolveCacheKey: String] = [:]
    private static var resolveGeneration: (config: UInt, auth: UInt)?
    /// Negatives (no resolvable entry) are cached too, as the sentinel below —
    /// the no-config/no-credential path is itself moderately expensive to re-walk.
    private static let resolveNilSentinel = "\u{0}nil"

    func resolveCurrentEntry() -> ModelEntry? {
        let store = ProviderConfigStore.shared
        let key = ResolveCacheKey(
            sessionId: sessionId ?? "",
            cachedModelId: activeBotProfile?.modelIdOverride ?? cachedSessionModelId,
            defaultEntryId: store.defaultPrimaryEntryId ?? "",
            configRevision: store.configRevision,
            authRevision: store.authRevision
        )
        if Self.resolveGeneration?.config != key.configRevision || Self.resolveGeneration?.auth != key.authRevision {
            Self.resolveCache.removeAll(keepingCapacity: true)
            Self.resolveGeneration = (key.configRevision, key.authRevision)
        }
        if let cachedId = Self.resolveCache[key] {
            if cachedId == Self.resolveNilSentinel { return nil }
            // The entry could have been deleted out from under a still-valid
            // epoch only via a save() (which bumps configRevision → new key),
            // so a present cache value always still resolves; but guard anyway.
            if let entry = store.entry(for: cachedId) { return entry }
        }
        let resolved = resolveCurrentEntryUncached()
        if Self.resolveCache.count >= 256 { Self.resolveCache.removeAll(keepingCapacity: true) }
        Self.resolveCache[key] = resolved?.id ?? Self.resolveNilSentinel
        return resolved
    }

    private func resolveCurrentEntryUncached() -> ModelEntry? {
        let store = ProviderConfigStore.shared
        if let sid = sessionId, let binding = store.binding(for: sid) {
            return store.availableEntry(binding.primarySource.preferredReference)
        }
        if let botEntry = store.availableEntry(activeBotProfile?.modelIdOverride) { return botEntry }
        return store.defaultPrimaryEntry
    }

    /// Resolve a sub-model entry for lightweight tasks (title gen, etc.).
    func resolveSubEntry() -> ModelEntry? {
        let store = ProviderConfigStore.shared
        if let sid = sessionId, let source = store.binding(for: sid)?.subModelSource,
           let entry = store.availableEntry(source.preferredReference) {
            return entry
        }
        return store.defaultSubEntry ?? resolveCurrentEntry()
    }

    /// [T-ios-regen-title-model-resolution #112] Title-eligibility filter,
    /// aligned with Android's T334 rules (SessionListViewModel.regenerateTitle):
    /// the model must output text (no declared modalities counts as text) and
    /// its id must not name a non-chat capability — those endpoints reject the
    /// chat/completions schema or stream nothing useful.
    static func isTitleEligible(_ entry: ModelEntry) -> Bool {
        // Declared modalities without text output = pure TTS/image/video/ASR
        // model. No override (nil) counts as a normal text chat model —
        // mirrors Android's "outs == null || outs.isEmpty() || contains(text)".
        if let modality = entry.baseModel.modalityOverride, !modality.contains(.textOutput) {
            return false
        }
        let idLower = entry.model.id.lowercased()
        let nonChat = ["tts", "voiceclone", "voicedesign", "embedding", "embed-", "whisper", "image", "video"]
        return !nonChat.contains { idLower.contains($0) }
    }

    /// Title requests use only the configured secondary and primary models.
    static func regenerateTitleCandidates(sessionId: String) -> [ModelEntry] {
        let store = ProviderConfigStore.shared
        let binding = store.binding(for: sessionId)
        let sub = store.availableEntry(binding?.subModelSource?.preferredReference) ?? store.defaultSubEntry
        let primary = store.availableEntry(binding?.primarySource.preferredReference) ?? store.defaultPrimaryEntry
        var seen = Set<String>()
        return [sub, primary].compactMap { $0 }.filter { isTitleEligible($0) && seen.insert($0.id).inserted }
    }

}
