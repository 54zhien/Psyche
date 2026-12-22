import Foundation

// MARK: - VoiceProviderFactory

enum VoiceProviderFactory {

    private static let logger = AppLogger(category: "VoiceFactory")

    /// Build a VoiceProvider from a configured instance, loading the API key from the Keychain.
    @MainActor
    /// Whether `make(for:)` would return a provider - WITHOUT building one.
    static func supportsVoice(for instance: ProviderInstance) -> Bool {
        if instance.id == SystemVoiceProvider.builtinProviderId { return true }

        let normalizedBase = (instance.effectiveCustomBaseURL ?? "").lowercased()

        switch instance.providerType {
        case .openAI, .openAIResponses:
            if normalizedBase.contains("xfyun") {
                let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id, caller: "VoiceFactory.probe")
                return Self.splitCompound(key).count >= 3
            }
            return true
        case .xAI, .openRouter, .gemini:
            return true
        case .anthropic:
            return normalizedBase.contains("minimax")
        case .antigravity, .kimiCode, .githubCopilot, .unsupported:
            return false
        }
    }

    static func make(for instance: ProviderInstance) -> (any VoiceProviderCapable)? {
        if instance.id == SystemVoiceProvider.builtinProviderId {
            return SystemVoiceProvider.shared
        }

        let apiKey = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id, caller: "VoiceFactory")
        let custom = instance.effectiveCustomBaseURL
        let normalizedBase = (custom ?? "").lowercased()

        switch instance.providerType {

        case .openAI, .openAIResponses:
            if normalizedBase.contains("groq.com") {
                return GroqVoiceProvider(providerId: instance.id,
                                         baseURL: custom ?? "https://api.groq.com/openai",
                                         apiKey: apiKey)
            }
            if normalizedBase.contains("dashscope") {
                return AlibabaVoiceProvider(providerId: instance.id,
                                            baseURL: custom ?? "https://dashscope.aliyuncs.com/compatible-mode",
                                            apiKey: apiKey)
            }
            if normalizedBase.contains("minimax") {
                return MiniMaxVoiceProvider(providerId: instance.id,
                                            baseURL: custom ?? "https://api.minimax.io",
                                            apiKey: apiKey)
            }
            if normalizedBase.contains("openspeech.bytedance") || normalizedBase.contains("volcano") {
                logger.debug("Doubao voice provider: base=\(normalizedBase) keyLen=\(apiKey?.count ?? -1)")
                return DoubaoVoiceProvider(providerId: instance.id, apiKey: apiKey)
            }
            if normalizedBase.contains("xfyun") {
                let p = Self.splitCompound(apiKey)
                guard p.count >= 3 else { return nil }
                return XunfeiVoiceProvider(providerId: instance.id, appId: p[0], apiKey: p[1], apiSecret: p[2])
            }
            if normalizedBase.contains("xiaomimimo") {
                return MimoVoiceProvider(providerId: instance.id,
                                         baseURL: custom ?? "https://api.xiaomimimo.com",
                                         apiKey: apiKey)
            }
            if normalizedBase.contains("elevenlabs") {
                return ElevenLabsVoiceProvider(providerId: instance.id,
                                               baseURL: custom ?? "https://api.elevenlabs.io",
                                               apiKey: apiKey)
            }
            if normalizedBase.contains("tts.speech.microsoft.com") {
                var azureBase = custom ?? "https://eastasia.tts.speech.microsoft.com"
                if azureBase.hasSuffix("/cognitiveservices") {
                    azureBase = String(azureBase.dropLast("/cognitiveservices".count))
                }
                return AzureTTSVoiceProvider(providerId: instance.id,
                                              baseURL: azureBase,
                                              apiKey: apiKey)
            }
            if normalizedBase.contains("deepgram") {
                return DeepgramVoiceProvider(providerId: instance.id,
                                             baseURL: custom ?? "https://api.deepgram.com",
                                             apiKey: apiKey)
            }
            return VoiceProvider(providerId: instance.id,
                                 baseURL: custom ?? "https://api.openai.com",
                                 apiKey: apiKey)

        case .xAI:
            return XAIVoiceProvider(providerId: instance.id,
                                    baseURL: custom ?? "https://api.x.ai",
                                    apiKey: apiKey)

        case .openRouter:
            return OpenRouterVoiceProvider(providerId: instance.id,
                                           baseURL: custom ?? "https://openrouter.ai/api",
                                           apiKey: apiKey)

        case .anthropic:
            if normalizedBase.contains("minimax") {
                return MiniMaxVoiceProvider(providerId: instance.id,
                                            baseURL: custom ?? "https://api.minimax.io",
                                            apiKey: apiKey)
            }
            return nil

        case .gemini:
            return GeminiVoiceProvider(
                providerId: instance.id,
                baseURL: custom ?? "https://generativelanguage.googleapis.com/v1beta",
                apiKey: apiKey)

        case .antigravity, .kimiCode, .githubCopilot, .unsupported:
            return nil
        }
    }

    /// The always-available offline provider.
    static func systemProvider() -> SystemVoiceProvider { .shared }

    /// Split a compound credential ("appId;key" / "appId;key;secret") that some voice vendors require but
    /// the single-field Keychain stores as one string.
    private static func splitCompound(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return value
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
