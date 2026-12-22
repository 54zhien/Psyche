import Foundation

/// How a given endpoint expects the thinking/reasoning control to appear on the wire.
enum ThinkingWireFormat: Equatable {

    /// Send nothing at all.
    case omitEverything

    /// Root-level `reasoning_effort: "<tier>"` (OpenAI Chat Completions shape).
    case reasoningEffort(offValue: String?)

    /// Nested `reasoning: {effort: "<tier>"}` (OpenAI Responses / OpenRouter shape).
    case reasoningEffortNested(offValue: String?)

    /// DeepSeek V4's OpenAI-format shape: the switch and the tier are ROOT SIBLINGS -
    /// `{"thinking":{"type":"enabled"}, "reasoning_effort":"high"}`.
    case deepSeekSibling

    /// Qwen/DashScope: `enable_thinking` + `thinking_budget` sent at BOTH the root and inside `extra_body`
    /// (DashScope reads extra_body; vLLM/SGLang accept top-level).
    case qwenDual

    /// Bare root-level `enable_thinking` - no `extra_body` envelope and no `thinking_budget`.
    case qwenRootOnly

    // MARK: - Declared but not yet routed here (Phase 2)

    /// Anthropic `thinking:{type:…, budget_tokens:N}`.
    case anthropicThinking(style: AnthropicThinkingStyle)

    /// Gemini `generationConfig.thinkingConfig.thinkingBudget` numeric budget.
    case geminiBudget(floor: Int, canDisable: Bool)

    /// Gemini 3.x `thinkingLevel` string rather than a numeric budget.
    case geminiThinkingLevel

    /// Plain root boolean switch with no tiers, e.g. `{"thinking": true}`.
    case booleanToggle(path: String)

    /// Nested boolean under `extra_body`, e.g. `extra_body.thinking.enabled`.
    case extraBodyToggle(path: String)

    /// ESCAPE HATCH - reserved, deliberately inert in Phase 1.
    case customPath(path: String, values: [ThinkingLevel: String], offValue: String?)
}

/// Anthropic's thinking control changed shape across model generations.
enum AnthropicThinkingStyle: Equatable {
    /// Claude 4.6+ - `thinking:{type:"adaptive"}`; the older budget form is ignored.
    case adaptive
    /// Pre-4.6 - `thinking:{type:"enabled", budget_tokens:N}`.
    case budgetTokens
}
