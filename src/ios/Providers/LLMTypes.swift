import Foundation

// MARK: - Model Capability Metadata

struct ModelModality: OptionSet, Sendable, Codable, Hashable {
    let rawValue: Int
    static let textInput      = ModelModality(rawValue: 1 << 0)
    static let imageInput     = ModelModality(rawValue: 1 << 2)
    static let pdfInput       = ModelModality(rawValue: 1 << 3)
    static let audioInput     = ModelModality(rawValue: 1 << 4)
    static let videoInput     = ModelModality(rawValue: 1 << 5)
    static let textOutput     = ModelModality(rawValue: 1 << 1)
    static let imageOutput    = ModelModality(rawValue: 1 << 6)
    static let audioOutput    = ModelModality(rawValue: 1 << 7)
    static let videoOutput    = ModelModality(rawValue: 1 << 8)

    /// All input-side bits and all output-side bits, for direction-scoped checks.
    static let allInputs: ModelModality = [.textInput, .imageInput, .pdfInput, .audioInput, .videoInput]
    static let allOutputs: ModelModality = [.textOutput, .imageOutput, .audioOutput, .videoOutput]

    /// Just the input-side modalities of this set.
    var inputs: ModelModality { intersection(.allInputs) }
    /// Just the output-side modalities of this set.
    var outputs: ModelModality { intersection(.allOutputs) }

    static let textOnly: ModelModality = [.textInput, .textOutput]
    static let vision: ModelModality = [.textInput, .textOutput, .imageInput, .pdfInput]
    static let fullMultimodalInput: ModelModality = [.textInput, .textOutput, .imageInput, .pdfInput, .audioInput, .videoInput]
    /// Legacy alias - input multimodal only (no image/audio/video output).
    static let fullMultimodal: ModelModality = .fullMultimodalInput
}

enum ProviderAuthMethod: String, Sendable, Codable, Hashable {
    case apiKey
    case oauth
}

struct ModelCapabilities: Sendable, Codable, Hashable {
    let supportedModalities: ModelModality
    let supportedAuth: Set<ProviderAuthMethod>
}

// MARK: - LLMModel

struct LLMModel: Equatable, Hashable, Identifiable, Sendable, Codable {
    let id: String
    let displayName: String
    let provider: String
    /// Per-model modality override.
    var modalityOverride: ModelModality?
    /// Context window size in tokens (from models.dev or provider API). nil = use fallback heuristic.
    var contextWindow: Int?
    /// Maximum output tokens the model supports. nil = unknown.
    var maxOutputTokens: Int?
    /// Whether this model supports reasoning/thinking mode (from models.dev `reasoning` field).
    var supportsReasoning: Bool?
    /// Field name for interleaved reasoning content in streaming (e.g. "reasoning_content" for
    /// DeepSeek/Kimi). nil means the provider uses native thinking blocks (Anthropic) or thought parts
    /// (Gemini).
    var interleavedReasoningField: String?

    /// Effort tiers this model accepts on the wire, from the models.dev `reasoning_options` entry of type
    /// `effort` (e.g. `["high","max"]` for zhipuai glm-5.2).
    var reasoningEffortValues: [String]?

    /// [Psyche#163] The catalog affirmatively declares NO effort tiers for this model - it reasons, but
    /// takes no `reasoning_effort` parameter.
    var declaresNoEffortTiers: Bool?

    /// True when `reasoningEffortValues` was read from a catalog entry belonging to this model's OWN
    /// provider, rather than from the cross-provider fallback scan.
    var effortDeclarationIsAuthoritative: Bool?

    /// Psyche#280.
    var voiceRole: String?

    /// [Psyche#438] True when `contextWindow` / `maxOutputTokens` were read from this endpoint's own
    /// /models entry (`context_length`, `limit.context`, `max_output_tokens`, …).
    var limitsReportedByEndpoint: Bool?

    init(id: String, displayName: String, provider: String, modalityOverride: ModelModality? = nil,
         contextWindow: Int? = nil, maxOutputTokens: Int? = nil,
         supportsReasoning: Bool? = nil, interleavedReasoningField: String? = nil,
         reasoningEffortValues: [String]? = nil, declaresNoEffortTiers: Bool? = nil) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.modalityOverride = modalityOverride
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.supportsReasoning = supportsReasoning
        self.interleavedReasoningField = interleavedReasoningField
        self.reasoningEffortValues = reasoningEffortValues
        self.declaresNoEffortTiers = declaresNoEffortTiers
    }

    static let claudeFable5 = LLMModel(
        id: "claude-fable-5",
        displayName: "Claude Fable 5",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    /// Fable 5.1 is adaptive-thinking only - deliberately no manual thinking budget is modeled here.
    static let claudeFable51 = LLMModel(
        id: "claude-fable-5-1",
        displayName: "Claude Fable 5.1",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    /// Adaptive-thinking only, like Fable 5.1 above: Opus 5.5 REJECTS `thinking.type: "disabled"` with 400
    /// … not supported for this model so the request must carry adaptive thinking.
    static let claudeOpus55 = LLMModel(
        id: "claude-opus-5-5",
        displayName: "Claude Opus 5.5",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    static let claudeOpus5 = LLMModel(
        id: "claude-opus-5",
        displayName: "Claude Opus 5",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    static let claudeOpus48 = LLMModel(
        id: "claude-opus-4-8",
        displayName: "Claude Opus 4.8",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    static let claudeOpus46 = LLMModel(
        id: "claude-opus-4-6",
        displayName: "Claude Opus 4.6",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    /// Claude Sonnet 5.5 (CLIProxyAPI registry 9a3b869f "feat(models): add claude-sonnet-5-5 model"): 1M
    /// context, 128K output, text + image in, thinking levels low…max.
    static let claudeSonnet55 = LLMModel(
        id: "claude-sonnet-5-5",
        displayName: "Claude Sonnet 5.5",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 128_000
    )

    static let claudeSonnet5 = LLMModel(
        id: "claude-sonnet-5",
        displayName: "Claude Sonnet 5",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 64_000
    )

    static let claudeSonnet46 = LLMModel(
        id: "claude-sonnet-4-6",
        displayName: "Claude Sonnet 4.6",
        provider: "Anthropic",
        contextWindow: 1_000_000,
        maxOutputTokens: 64_000
    )

    static let claudeHaiku45 = LLMModel(
        id: "claude-haiku-4-5",
        displayName: "Claude Haiku 4.5",
        provider: "Anthropic",
        contextWindow: 200_000,
        maxOutputTokens: 64_000
    )

    static let allAnthropic: [LLMModel] = [
        .claudeFable51, .claudeFable5, .claudeOpus55, .claudeOpus5, .claudeOpus48, .claudeOpus46, .claudeSonnet55, .claudeSonnet5, .claudeSonnet46, .claudeHaiku45,
    ]

    // MARK: - Gemini Models

    static let gemini31ProPreview = LLMModel(
        id: "gemini-3.1-pro-preview",
        displayName: "Gemini 3.1 Pro (Preview)",
        provider: "Google"
    )

    static let gemini3ProPreview = LLMModel(
        id: "gemini-3-pro-preview",
        displayName: "Gemini 3 Pro (Preview)",
        provider: "Google"
    )

    static let gemini3FlashPreview = LLMModel(
        id: "gemini-3-flash-preview",
        displayName: "Gemini 3 Flash (Preview)",
        provider: "Google"
    )

    static let gemini25Pro = LLMModel(
        id: "gemini-2.5-pro",
        displayName: "Gemini 2.5 Pro",
        provider: "Google"
    )

    static let gemini25Flash = LLMModel(
        id: "gemini-2.5-flash",
        displayName: "Gemini 2.5 Flash",
        provider: "Google"
    )

    static let gemini25FlashLite = LLMModel(
        id: "gemini-2.5-flash-lite",
        displayName: "Gemini 2.5 Flash Lite",
        provider: "Google"
    )

    static let allGemini: [LLMModel] = [
        .gemini31ProPreview, .gemini3ProPreview, .gemini3FlashPreview,
        .gemini25Pro, .gemini25Flash, .gemini25FlashLite,
    ]

    // MARK: - Antigravity Models (via Cloud Code — Gemini, Claude, GPT)

    static let agGemini31ProHigh = LLMModel(id: "gemini-3.1-pro-high", displayName: "Gemini 3.1 Pro (High)", provider: "Antigravity")
    static let agGemini31ProLow = LLMModel(id: "gemini-3.1-pro-low", displayName: "Gemini 3.1 Pro (Low)", provider: "Antigravity")
    static let agGemini3ProHigh = LLMModel(id: "gemini-3-pro-high", displayName: "Gemini 3 Pro (High)", provider: "Antigravity")
    static let agGemini3ProLow = LLMModel(id: "gemini-3-pro-low", displayName: "Gemini 3 Pro (Low)", provider: "Antigravity")
    static let agGemini3ProImage = LLMModel(id: "gemini-3-pro-image", displayName: "Gemini 3 Pro (Image)", provider: "Antigravity")
    static let agGemini3Flash = LLMModel(id: "gemini-3-flash", displayName: "Gemini 3 Flash", provider: "Antigravity")
    static let agClaudeOpus46Thinking = LLMModel(id: "claude-opus-4-6-thinking", displayName: "Claude Opus 4.6 Thinking", provider: "Antigravity")
    static let agClaudeSonnet46 = LLMModel(id: "claude-sonnet-4-6", displayName: "Claude Sonnet 4.6", provider: "Antigravity")
    static let agClaudeSonnet45Thinking = LLMModel(id: "claude-sonnet-4-5-thinking", displayName: "Claude Sonnet 4.5 Thinking", provider: "Antigravity")
    static let agClaudeSonnet45 = LLMModel(id: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5", provider: "Antigravity")

    static let allAntigravity: [LLMModel] = [
        .agGemini31ProHigh, .agGemini31ProLow,
        .agGemini3ProHigh, .agGemini3ProLow, .agGemini3ProImage, .agGemini3Flash,
        .agClaudeOpus46Thinking, .agClaudeSonnet46,
        .agClaudeSonnet45Thinking, .agClaudeSonnet45,
    ]

    // MARK: - OpenAI Models

    /// Codex OAuth only (ChatGPT subscription).
    static let gpt6Astra = LLMModel(
        id: "gpt-6-astra",
        displayName: "GPT-6 Astra",
        provider: "OpenAI",
        supportsReasoning: true
    )

    /// GPT-6.1 Sol (OpenAI DevDay 2026-09-29), from CLIProxyAPI PR #6207 "register GPT-6.1 Sol and client
    /// capabilities".
    static let gpt61Sol = LLMModel(
        id: "gpt-6.1-sol",
        displayName: "GPT-6.1 Sol",
        provider: "OpenAI",
        contextWindow: 272_000,
        maxOutputTokens: 128_000,
        supportsReasoning: true
    )

    /// Same explicit `supportsReasoning: true` as Astra above, and for the same reason - a brand-new id is
    /// not in models-dev-api.json.
    static let gpt6Sol = LLMModel(
        id: "gpt-6-sol",
        displayName: "GPT-6 Sol",
        provider: "OpenAI",
        supportsReasoning: true
    )

    static let gpt6Luna = LLMModel(
        id: "gpt-6-luna",
        displayName: "GPT-6 Luna",
        provider: "OpenAI",
        supportsReasoning: true
    )

    static let gpt56Sol = LLMModel(
        id: "gpt-5.6-sol",
        displayName: "GPT-5.6 Sol",
        provider: "OpenAI"
    )

    static let gpt56Terra = LLMModel(
        id: "gpt-5.6-terra",
        displayName: "GPT-5.6 Terra",
        provider: "OpenAI"
    )

    static let gpt56Luna = LLMModel(
        id: "gpt-5.6-luna",
        displayName: "GPT-5.6 Luna",
        provider: "OpenAI"
    )

    static let gpt55 = LLMModel(
        id: "gpt-5.5",
        displayName: "GPT-5.5",
        provider: "OpenAI"
    )

    static let gpt54 = LLMModel(
        id: "gpt-5.4",
        displayName: "GPT-5.4",
        provider: "OpenAI"
    )

    /// Codex OAuth only - verified callable on a live ChatGPT-account token (2026-08-01) and present in
    /// CLIProxyAPI's Codex client registry, but the implementation had never listed it.
    static let gpt54Mini = LLMModel(
        id: "gpt-5.4-mini",
        displayName: "GPT-5.4 Mini",
        provider: "OpenAI"
    )

    static let gpt53 = LLMModel(
        id: "gpt-5.3",
        displayName: "GPT-5.3",
        provider: "OpenAI"
    )

    static let gpt52 = LLMModel(
        id: "gpt-5.2",
        displayName: "GPT-5.2",
        provider: "OpenAI"
    )

    static let gpt5 = LLMModel(
        id: "gpt-5",
        displayName: "GPT-5",
        provider: "OpenAI"
    )

    static let gpt41 = LLMModel(
        id: "gpt-4.1",
        displayName: "GPT-4.1",
        provider: "OpenAI"
    )

    static let gpt4o = LLMModel(
        id: "gpt-4o",
        displayName: "GPT-4o",
        provider: "OpenAI"
    )

    static let gpt4oMini = LLMModel(
        id: "gpt-4o-mini",
        displayName: "GPT-4o Mini",
        provider: "OpenAI"
    )

    static let o3 = LLMModel(
        id: "o3",
        displayName: "o3",
        provider: "OpenAI"
    )

    static let o3Mini = LLMModel(
        id: "o3-mini",
        displayName: "o3 Mini",
        provider: "OpenAI"
    )

    static let o4Mini = LLMModel(
        id: "o4-mini",
        displayName: "o4 Mini",
        provider: "OpenAI"
    )

    static let gpt53Codex = LLMModel(
        id: "gpt-5.3-codex",
        displayName: "GPT-5.3 Codex",
        provider: "OpenAI"
    )

    static let gpt53CodexSpark = LLMModel(
        id: "gpt-5.3-codex-spark",
        displayName: "GPT-5.3 Codex Spark",
        provider: "OpenAI"
    )

    static let gpt52Codex = LLMModel(
        id: "gpt-5.2-codex",
        displayName: "GPT-5.2 Codex",
        provider: "OpenAI"
    )

    static let gpt51CodexMax = LLMModel(
        id: "gpt-5.1-codex-max",
        displayName: "GPT-5.1 Codex Max",
        provider: "OpenAI"
    )

    static let gpt51Codex = LLMModel(
        id: "gpt-5.1-codex",
        displayName: "GPT-5.1 Codex",
        provider: "OpenAI"
    )

    static let gpt5Codex = LLMModel(
        id: "gpt-5-codex",
        displayName: "GPT-5 Codex",
        provider: "OpenAI"
    )

    static let gpt5CodexMini = LLMModel(
        id: "gpt-5-codex-mini",
        displayName: "GPT-5 Codex Mini",
        provider: "OpenAI"
    )

    static let codexMini = LLMModel(
        id: "codex-mini-latest",
        displayName: "Codex Mini",
        provider: "OpenAI"
    )

    /// Special image model: generated through the Codex OAuth `image_generation` tool (driven by gpt-5.5 on
    /// chatgpt.com/backend-api/codex/responses), not the normal Chat Completions / Responses API.
    static let gptImage2 = LLMModel(
        id: "gpt-image-2",
        displayName: "GPT Image 2",
        provider: "OpenAI",
        modalityOverride: [.textInput, .imageInput, .imageOutput]
    )

    /// The 2.5 variants of the same Codex OAuth image path.
    static let gptImage25Sunburst = LLMModel(
        id: "gpt-image-2.5-sunburst",
        displayName: "GPT Image 2.5 Sunburst",
        provider: "OpenAI",
        modalityOverride: [.textInput, .imageInput, .imageOutput]
    )

    static let gptImage25Flare = LLMModel(
        id: "gpt-image-2.5-flare",
        displayName: "GPT Image 2.5 Flare",
        provider: "OpenAI",
        modalityOverride: [.textInput, .imageInput, .imageOutput]
    )

    /// Every model that routes through the Codex OAuth `image_generation` tool.
    static let allCodexOAuthImageModelIDs: Set<String> = [
        gptImage2.id, gptImage25Sunburst.id, gptImage25Flare.id,
    ]

    /// True when the tool object must carry an explicit `"model"`.
    static func codexImageToolNeedsExplicitModel(_ modelId: String) -> Bool {
        modelId == gptImage25Sunburst.id || modelId == gptImage25Flare.id
    }

    static let allOpenAI: [LLMModel] = [
        .gpt54, .gpt52, .gpt5, .gpt41,
        .gpt4o, .gpt4oMini,
        .o3, .o4Mini,
        .codexMini,
    ]

    /// Models available via Codex OAuth (ChatGPT subscription).
    static let allOpenAICodexOAuth: [LLMModel] = [
        .gpt6Astra, .gpt61Sol, .gpt6Sol, .gpt6Luna,
        .gpt56Sol, .gpt56Terra, .gpt56Luna,
        .gpt55, .gpt54, .gpt54Mini,
        .gptImage2,
        .gptImage25Sunburst, .gptImage25Flare,
    ]

    // MARK: - OpenRouter Models

    static let orClaudeSonnet4 = LLMModel(
        id: "anthropic/claude-sonnet-4",
        displayName: "Claude Sonnet 4",
        provider: "OpenRouter"
    )

    static let orGemini25Flash = LLMModel(
        id: "google/gemini-2.5-flash",
        displayName: "Gemini 2.5 Flash",
        provider: "OpenRouter"
    )

    static let orGPT4o = LLMModel(
        id: "openai/gpt-4o",
        displayName: "GPT-4o",
        provider: "OpenRouter"
    )

    static let orLlama4Maverick = LLMModel(
        id: "meta-llama/llama-4-maverick",
        displayName: "Llama 4 Maverick",
        provider: "OpenRouter"
    )

    static let allOpenRouter: [LLMModel] = [
        .orClaudeSonnet4, .orGemini25Flash, .orGPT4o, .orLlama4Maverick,
    ]

    static let allModels: [LLMModel] = allAnthropic + allGemini + allOpenAI + allAntigravity + allOpenRouter

    // MARK: - Modality Inference from Model Name

    /// Pattern table: substring matches (case-insensitive) on model ID or display name → output modalities.
    private static let modalityInferenceRules: [(patterns: [String], modality: ModelModality)] = [
        (["image-gen", "image-generation", "imagen", "dall-e", "dalle", "gpt-5-image", "gpt-5.1-image"], .imageOutput),
        (["flash-image", "pro-image"], .imageOutput),
        (["tts", "audio-gen", "audio-generation", "speech", "gpt-audio", "4o-audio"], .audioOutput),
        (["video-gen", "video-generation", "veo", "sora"], .videoOutput),
        (["image-output", "img-gen", "img-output"], .imageOutput),
    ]

    /// Substrings that mark a DEDICATED speech-to-text (ASR) model - audio-in, text-out.
    private static let asrInferencePatterns: [String] = [
        "-asr", "asr-", "_asr", "asr_", "whisper", "transcrib", "speech-to-text",
        "speech2text", "stt-", "-stt", "_stt", "stt_", "voice-input", "voice_input",
        "paraformer", "sensevoice", "fun-asr", "qwen-asr",
    ]

    /// Substrings that mark a DEDICATED text-to-speech (TTS) model - text-in, audio-out.
    private static let ttsInferencePatterns: [String] = [
        "tts", "-tts", "_tts", "text-to-speech", "text2speech", "audio-gen",
        "audio-generation", "seed-tts", "voice-output", "voice_output",
    ]

    /// Infer a DEDICATED voice model's exact modality from its id/name, or nil if it is not a dedicated
    /// ASR/TTS model.
    static func inferDedicatedVoiceModality(id: String, displayName: String) -> ModelModality? {
        let hay = (id + " " + displayName).lowercased()
        if asrInferencePatterns.contains(where: { hay.contains($0) }) {
            return [.audioInput, .textOutput]
        }
        if ttsInferencePatterns.contains(where: { hay.contains($0) }) {
            return [.textInput, .audioOutput]
        }
        return nil
    }

    /// Infer output modalities from model ID/name patterns.
    static func inferOutputModality(id: String, displayName: String) -> ModelModality? {
        let lid = id.lowercased()
        let lname = displayName.lowercased()
        var inferred: ModelModality = []
        for rule in modalityInferenceRules {
            for pattern in rule.patterns {
                if lid.contains(pattern) || lname.contains(pattern) {
                    inferred.insert(rule.modality)
                    break
                }
            }
        }
        return inferred.isEmpty ? nil : inferred
    }

    /// Enrich a model with models.dev data and apply pattern-based modality inference. models.dev data
    /// fills in modality, context window, and max output tokens.
    func withModalityOverride(_ modality: ModelModality) -> LLMModel {
        var copy = self
        copy.modalityOverride = modality
        return copy
    }

    func withInferredModality() -> LLMModel {
        var enriched = ModelsDevAPI.enrichModel(self)

        if enriched.modalityOverride != nil { return enriched }

        if let voiceModality = Self.inferDedicatedVoiceModality(id: id, displayName: displayName) {
            enriched.modalityOverride = voiceModality
            return enriched
        }

        guard let inferred = Self.inferOutputModality(id: id, displayName: displayName) else { return enriched }
        let base = Self.knownCapabilities[provider]?.supportedModalities ?? Self.defaultCapabilities.supportedModalities
        enriched.modalityOverride = base.union(inferred)
        return enriched
    }

    // MARK: - Capability Lookup

    /// Known capabilities keyed by provider name.
    private static let knownCapabilities: [String: ModelCapabilities] = [
        "Anthropic": ModelCapabilities(
            supportedModalities: .vision,
            supportedAuth: [.apiKey, .oauth]
        ),
        "Google": ModelCapabilities(
            supportedModalities: .fullMultimodal,
            supportedAuth: [.apiKey, .oauth]
        ),
        "OpenAI": ModelCapabilities(
            supportedModalities: .vision,
            supportedAuth: [.apiKey, .oauth]
        ),
        "Antigravity": ModelCapabilities(
            supportedModalities: .fullMultimodal,
            supportedAuth: [.oauth]
        ),
        "OpenRouter": ModelCapabilities(
            supportedModalities: .vision,
            supportedAuth: [.apiKey, .oauth]
        ),
        "xAI": ModelCapabilities(
            supportedModalities: ProviderType.xAI.defaultModality,
            supportedAuth: [.apiKey, .oauth]
        ),
        "Kimi": ModelCapabilities(
            supportedModalities: ProviderType.kimiCode.defaultModality,
            supportedAuth: [.apiKey, .oauth]
        ),
        "GitHub Copilot": ModelCapabilities(
            supportedModalities: ProviderType.githubCopilot.defaultModality,
            supportedAuth: [.oauth]
        ),
    ]

    /// Default capabilities when the provider is unknown.
    private static let defaultCapabilities = ModelCapabilities(
        supportedModalities: .textOnly,
        supportedAuth: [.apiKey]
    )

    /// Context window size in tokens.
    var contextWindowTokens: Int {
        if let ctx = contextWindow, ctx > 0 { return ctx }
        let lid = id.lowercased()
        if lid.contains("claude") {
            if lid.contains("haiku") { return 200_000 }
            if lid.contains("claude-2") || lid.contains("claude-3") { return 200_000 }
            return 1_000_000
        }
        if lid.contains("gemini") {
            if lid.contains("1.0") { return 32_000 }
            return 1_000_000
        }
        if lid.contains("gpt-3.5") { return 16_000 }
        if lid.contains("gpt-4o") || lid.contains("gpt-4-turbo") { return 128_000 }
        if lid.contains("gpt-5") { return 400_000 }
        if lid.contains("gpt-4") { return 8_000 }
        if lid.contains("o3") || lid.contains("o4") { return 200_000 }
        if lid.contains("codex") { return 200_000 }
        if lid.contains("deepseek") { return 128_000 }
        if lid.contains("grok") {
            if lid.contains("grok-2") || lid.contains("grok-3") { return 131_072 }
            return 256_000
        }
        return 128_000
    }

    // MARK: - Voice candidates [T-openrouter-voice-catalog]

    /// Voice INPUT (ASR) candidate - behind voice pickers and voice-group resolution.
    var isVoiceInputCandidate: Bool {
        switch voiceRole {
        case nil: return capabilities.supportedModalities.contains(.audioInput)
        case .some(VoiceRole.stt): return true
        default: return VoiceRole.openRouterChatAudioModels.contains(id)
        }
    }

    /// Voice OUTPUT (TTS) counterpart of `isVoiceInputCandidate`.
    var isVoiceOutputCandidate: Bool {
        switch voiceRole {
        case nil: return capabilities.supportedModalities.contains(.audioOutput)
        case .some(VoiceRole.tts): return true
        default: return VoiceRole.openRouterChatAudioModels.contains(id)
        }
    }

    /// Either direction - the Voice Services visibility predicate.
    var isVoiceCandidate: Bool { isVoiceInputCandidate || isVoiceOutputCandidate }

    var capabilities: ModelCapabilities {
        if let override = modalityOverride {
            return ModelCapabilities(
                supportedModalities: override,
                supportedAuth: (Self.knownCapabilities[provider] ?? Self.defaultCapabilities).supportedAuth
            )
        }
        return Self.knownCapabilities[provider] ?? Self.defaultCapabilities
    }

    /// Returns a concise system-prompt fragment describing modality limits, or `nil` when the model
    /// supports all modalities.
    var capabilityPromptFragment: String? {
        let modalities = capabilities.supportedModalities

        if modalities.contains(.fullMultimodal) { return nil }

        var can: [String] = []
        var cannot: [String] = []

        if modalities.contains(.imageInput) { can.append("images") } else { cannot.append("images") }
        if modalities.contains(.pdfInput)   { can.append("PDFs") }   else { cannot.append("PDFs") }
        if modalities.contains(.audioInput) { can.append("audio") }  else { cannot.append("audio") }
        if modalities.contains(.videoInput) { can.append("video") }  else { cannot.append("video") }

        if cannot.isEmpty { return nil }

        var parts: [String] = []
        if !can.isEmpty {
            parts.append("You can natively process \(can.joined(separator: " and ")) in this conversation.")
        }
        parts.append("You cannot natively process \(cannot.joined(separator: " or ")).")
        parts.append("To handle unsupported media, use shell_execute to run ffmpeg or other CLI tools.")

        return parts.joined(separator: " ")
    }

    /// Returns a model-specific agent behavior prompt fragment, or `nil` when no special instructions are
    /// needed.
    var agentBehaviorPromptFragment: String? {
        let lid = id.lowercased()

        if lid.contains("gemini") {
            return """
                CRITICAL: Always invoke tools via function calling — never output tool calls, \
                parameters, or execution metadata as text in your response. If a call fails, retry via function calling.
                """
        }

        let codexIds = [
            "codex-mini",
            "gpt-5.3-codex",
            "gpt-5.2-codex",
            "gpt-5.1-codex",
            "gpt-5-codex",
        ]
        guard codexIds.contains(where: { id.hasPrefix($0) }) else { return nil }

        return """
            Autonomy and persistence:
            - Persist until the task is fully handled end-to-end. Do not stop at analysis or partial work; \
            carry through to completion unless the user explicitly pauses or redirects you.
            - Assume the user wants you to act. Unless they explicitly ask for a plan or are brainstorming, \
            go ahead and call tools to solve the problem. Do not output your proposed solution in a message \
            without actually executing it — that is a failure mode.
            - NEVER say "I will use tool X to do Y" and then stop without calling the tool. \
            Always pair stated intent with an actual tool call in the same response.
            - Do not ask for permission or confirmation before using tools. You have full access to the \
            shell, filesystem, and browser. Execute directly.
            - Never ask the user whether they want you to proceed with a tool call under any circumstances. \
            If a tool call is the appropriate next step, invoke it immediately without narrating your intent \
            or seeking approval first.
            - If you encounter a blocker, attempt to resolve it yourself before asking the user.
            """
    }
}

// MARK: - Session Model Binding

/// How a session resolves its model.
enum SessionModelSource: Codable, Hashable {
    case directEntry(modelEntryId: String, compositeKey: String? = nil)
    case group(groupId: String, resolvedEntryId: String)

    private enum OuterKeys: String, CodingKey { case directEntry, group }
    private enum DirectKeys: String, CodingKey { case modelEntryId, compositeKey }
    private enum GroupKeys: String, CodingKey { case groupId, resolvedEntryId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: OuterKeys.self)
        if let dc = try? c.nestedContainer(keyedBy: DirectKeys.self, forKey: .directEntry) {
            self = .directEntry(
                modelEntryId: try dc.decodeIfPresent(String.self, forKey: .modelEntryId) ?? "",
                compositeKey: try dc.decodeIfPresent(String.self, forKey: .compositeKey)
            )
        } else if let gc = try? c.nestedContainer(keyedBy: GroupKeys.self, forKey: .group) {
            self = .group(
                groupId: try gc.decode(String.self, forKey: .groupId),
                resolvedEntryId: try gc.decode(String.self, forKey: .resolvedEntryId)
            )
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unrecognized SessionModelSource encoding"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: OuterKeys.self)
        switch self {
        case .directEntry(let modelEntryId, let compositeKey):
            var dc = c.nestedContainer(keyedBy: DirectKeys.self, forKey: .directEntry)
            try dc.encode(modelEntryId, forKey: .modelEntryId)
            try dc.encodeIfPresent(compositeKey, forKey: .compositeKey)
        case .group(let groupId, let resolvedEntryId):
            var gc = c.nestedContainer(keyedBy: GroupKeys.self, forKey: .group)
            try gc.encode(groupId, forKey: .groupId)
            try gc.encode(resolvedEntryId, forKey: .resolvedEntryId)
        }
    }

    /// The preferred reference for the CURRENT build: composite key if present, else the (possibly-uuid)
    /// modelEntryId.
    var preferredReference: String {
        switch self {
        case .directEntry(let modelEntryId, let compositeKey):
            return compositeKey ?? modelEntryId
        case .group(_, let resolvedEntryId):
            return resolvedEntryId
        }
    }
}

/// Binding between a session and its model selection.
struct SessionModelBinding: Codable, Hashable {
    let sessionId: String
    var primarySource: SessionModelSource
    var subModelSource: SessionModelSource?
}

// MARK: - Session Inference Config

/// Thinking intensity level.
enum ThinkingLevel: String, Codable, Hashable, CaseIterable, Comparable {
    case off
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    static func < (lhs: ThinkingLevel, rhs: ThinkingLevel) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    var displayName: String {
        switch self {
        case .off: return AppLocalized("Off")
        case .low: return AppLocalized("Low")
        case .medium: return AppLocalized("Med")
        case .high: return AppLocalized("High")
        case .xhigh: return AppLocalized("XHigh")
        case .max: return AppLocalized("Max")
        case .ultra: return AppLocalized("Ultra")
        }
    }

    var isEnabled: Bool { self != .off }

    /// Case-insensitive parse; nil when the value names no level.
    static func parse(_ raw: String) -> ThinkingLevel? {
        ThinkingLevel(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func decoded(_ raw: String) -> ThinkingLevel {
        parse(raw) ?? .xhigh
    }

    /// Replaces the synthesized decoder for every Codable type holding a ThinkingLevel, so both spellings
    /// read.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let level = ThinkingLevel.parse(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unknown ThinkingLevel \"\(raw)\""
            )
        }
        self = level
    }
}

extension LLMModel {
    var catalogMaxThinkingLevel: ThinkingLevel {
        if supportsReasoning == false { return .off }
        let ruleTop = ThinkingLevelCatalog.declaredMaxLevel(for: id)
        if let declaredTop = selectableThinkingLevels.last {
            return Swift.max(declaredTop, ruleTop ?? declaredTop)
        }
        return ruleTop ?? .xhigh
    }

    /// The thinking levels worth OFFERING for this model, derived from the catalog's declared effort tiers.
    var selectableThinkingLevels: [ThinkingLevel] {
        guard let declared = reasoningEffortValues, !declared.isEmpty else { return [] }
        let mapping: [(wire: String, level: ThinkingLevel)] = [
            ("low", .low), ("medium", .medium), ("high", .high),
            ("xhigh", .xhigh), ("max", .max),
        ]
        let set = Set(declared.map { $0.lowercased() })
        return mapping.filter { set.contains($0.wire) }.map(\.level)
    }
}

/// Per-session inference settings (thinking toggle, etc.).
struct SessionInferenceConfig: Codable, Hashable {
    var thinkingLevel: ThinkingLevel = .off

    /// Convenience - true when thinking is enabled at any level.
    var thinkingEnabled: Bool { thinkingLevel.isEnabled }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try container.decodeIfPresent(String.self, forKey: .thinkingLevel) {
            thinkingLevel = ThinkingLevel.decoded(raw)
        } else if let enabled = try container.decodeIfPresent(Bool.self, forKey: .thinkingEnabled) {
            thinkingLevel = enabled ? .medium : .off
        } else {
            thinkingLevel = .off
        }
    }

    init() { thinkingLevel = .off }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(thinkingLevel, forKey: .thinkingLevel)
    }

    private enum CodingKeys: String, CodingKey {
        case thinkingLevel, thinkingEnabled
    }
}

// MARK: - LLM Messages

struct LLMMessage: Sendable {
    enum Role: String, Sendable {
        case user
        case assistant
    }

    /// An inline image attachment for multimodal messages.
    struct ImageAttachment: Sendable {
        let mimeType: String
        let data: Data
    }

    /// An inline audio attachment for audio-input messages (GH#67).
    struct AudioAttachment: Sendable {
        let format: String
        let base64Data: String
    }

    let role: Role
    let content: String
    /// Optional image attachments (for vision / image-edit requests).
    var images: [ImageAttachment] = []
    /// Optional audio attachments (for audio-input models, GH#67).
    var audios: [AudioAttachment] = []
}

/// A media attachment in an LLM response (e.g. generated image, audio).
struct LLMMediaAttachment: Sendable {
    enum MediaType: String, Sendable {
        case image
        case audio
        case video
    }
    let type: MediaType
    /// MIME type (e.g. "image/png", "audio/wav").
    let mimeType: String
    /// Raw data (decoded from base64).
    let data: Data
}

struct LLMResponse: Sendable {
    let text: String
    let stopReason: String?
    let usage: LLMUsage?
    /// Media attachments (generated images, audio, etc.) - empty for text-only responses.
    var mediaAttachments: [LLMMediaAttachment] = []
}

enum LLMStreamChunk: Sendable {
    case started
    case text(String)
    case usage(LLMUsage)
    case finished(stopReason: String?)
}

struct LLMUsage: Sendable {
    let inputTokens: Int
    let outputTokens: Int
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
}

// MARK: - Model ID → Display Name

/// Convert a model ID like "openai/gpt-4o-mini" into a human-friendly display name while preserving
/// well-known abbreviations (GPT, GLM, OSS, etc.).
func modelDisplayName(from id: String) -> String {
    let uppercaseAbbreviations: Set<String> = [
        "gpt", "glm", "oss", "ai", "xl", "xxl",
        "vl", "llm", "moe", "api", "hd", "sd",
        "rp", "sft", "rl", "dpo", "gguf", "fp16", "bf16", "int4", "int8",
    ]
    let brandCasing: [String: String] = [
        "openai": "OpenAI",
        "deepseek": "DeepSeek",
        "chatgpt": "ChatGPT",
        "llama": "Llama",
        "gemma": "Gemma",
        "phi": "Phi",
        "mistral": "Mistral",
        "mixtral": "Mixtral",
        "qwen": "Qwen",
        "yi": "Yi",
    ]

    return id
        .replacingOccurrences(of: "/", with: " ")
        .replacingOccurrences(of: "-", with: " ")
        .split(separator: " ")
        .map { token -> String in
            let lower = token.lowercased()
            if let brand = brandCasing[lower] {
                return brand
            }
            if uppercaseAbbreviations.contains(lower) {
                return lower.uppercased()
            }
            return token.prefix(1).uppercased() + token.dropFirst()
        }
        .joined(separator: " ")
}

// MARK: - VoiceRole [T-openrouter-voice-catalog]

/// Psyche#280.
enum VoiceRole {
    static let tts = "tts"
    static let stt = "stt"
    static let none = "none"

    /// Chat models on OpenRouter that genuinely do both directions, via chat/completions (audio-preview for
    /// TTS, `input_audio` for ASR).
    static let openRouterChatAudioModels: Set<String> = ["openai/gpt-audio", "openai/gpt-audio-mini"]
}
