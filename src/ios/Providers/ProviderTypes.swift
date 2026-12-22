import Foundation

// MARK: - Provider Type

/// The LLM provider backend.
enum ProviderType: String, Codable, CaseIterable, Hashable, Sendable {
    case openAI
    case anthropic
    case gemini
    case antigravity
    case openRouter
    /// OpenAI Responses API - uses the /v1/responses endpoint format.
    case openAIResponses
    /// xAI Grok (SuperGrok / X Premium+ OAuth).
    case xAI
    /// Kimi Code / Coding Plan (Moonshot).
    case kimiCode
    /// GitHub Copilot via an UNOFFICIAL reverse-engineered integration: RFC 8628 device-code sign-in to
    /// GitHub, then a short-lived Copilot session token.
    case githubCopilot
    /// Sentinel for a provider type this app build does not recognize - e.g. a NEWER build synced an
    /// instance whose `provider_type` string is not a known case here.
    case unsupported

    /// Decode a raw provider-type string, never throwing: an unrecognized value maps to `.unsupported`
    /// (forward-compat with newer builds).
    static func decoded(_ raw: String) -> ProviderType {
        ProviderType(rawValue: raw) ?? .unsupported
    }

    var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .openAI: return "OpenAI"
        case .antigravity: return "Antigravity"
        case .openRouter: return "OpenRouter"
        case .openAIResponses: return "Responses API (v3)"
        case .xAI: return "xAI (Grok)"
        case .kimiCode: return "Kimi Code"
        case .githubCopilot: return "GitHub Copilot"
        case .unsupported: return "Unsupported"
        }
    }

    /// Whether an OAuth instance of this provider can discover its model list from the network, rather than
    /// only reporting a compiled-in catalog.
    var oauthSupportsModelDiscovery: Bool {
        switch self {
        case .anthropic, .gemini, .antigravity, .openRouter, .xAI, .kimiCode, .githubCopilot:
            return true
        case .openAI:
            // OpenAIModelsAPI.fetchModelsOAuth() is a compiled-in list.
            return false
        case .openAIResponses:
            return false
        case .unsupported:
            return false
        }
    }

    /// Built-in models for this provider type.
    var builtInModels: [LLMModel] {
        switch self {
        case .anthropic: return LLMModel.allAnthropic
        case .gemini: return LLMModel.allGemini
        case .openAI: return LLMModel.allOpenAI
        case .antigravity: return LLMModel.allAntigravity
        case .openRouter: return LLMModel.allOpenRouter
        case .openAIResponses: return LLMModel.allOpenAI
        case .xAI: return XAIModelsAPI.allModels
        case .kimiCode: return KimiModelsAPI.allModels
        case .githubCopilot: return []
        case .unsupported: return []
        }
    }

    /// Short description shown under the provider name in the Add Provider picker - what kinds of services
    /// this protocol supports, rather than a raw built-in model count.
    var pickerSubtitle: String {
        switch self {
        case .openAI, .openAIResponses:
            return AppLocalized("Works with Codex, DeepSeek, Moonshot, Groq and other compatible vendors")
        case .anthropic:
            return AppLocalized("Works with Claude and Anthropic-protocol-compatible services")
        case .gemini:
            return AppLocalized("Works with the Gemini series and Google AI Studio")
        case .openRouter:
            return AppLocalized("Aggregates GPT, Claude, Gemini, Llama and other mainstream models")
        case .xAI:
            return AppLocalized("Works with the Grok series of models")
        case .kimiCode:
            return AppLocalized("Sign in with your Kimi Code / Coding Plan subscription")
        case .githubCopilot:
            return AppLocalized("Sign in with GitHub — unofficial, use at your own risk")
        case .antigravity:
            return AppLocalized("\(builtInModels.count) built-in models")
        case .unsupported:
            return AppLocalized("\(builtInModels.count) built-in models")
        }
    }

    /// Default modality assumed for custom models added to this provider.
    var defaultModality: ModelModality {
        switch self {
        case .anthropic: return .vision
        case .gemini:    return .fullMultimodal
        case .openAI:    return .vision
        case .antigravity: return .fullMultimodal
        case .openRouter: return .vision
        case .openAIResponses: return .vision
        case .xAI: return .vision
        case .kimiCode: return .vision
        case .githubCopilot: return .vision
        case .unsupported: return .vision
        }
    }

    /// True when this build cannot actually use the provider (synced from a newer app).
    var isUnsupported: Bool { self == .unsupported }
}

// MARK: - Credential Type

/// How a provider instance authenticates.
enum ProviderCredential: String, Codable, Hashable, Sendable {
    case apiKey
    case oauth
}
