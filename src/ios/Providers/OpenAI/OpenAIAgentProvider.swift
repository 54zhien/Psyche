import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

/// [T-thinking-rules-phase1] Separate category so the resolution trace can be grepped
/// on its own — "which rule produced this request" is the first question in any
/// thinking-parameter report (design §8).
private let thinkingLogger = AppLogger(category: "Thinking")

/// AgentProvider implementation that wraps OpenAIProvider for the unified agent loop.
/// Handles both Chat Completions (API key) and Responses API (OAuth/Codex) formats.
final class OpenAIAgentProvider: AgentProvider {

    /// Invisible (zero-width) marker prepended to the localized
    /// "Reasoning: N tokens (encrypted)" placeholder produced by the Responses-API
    /// path. Lets the Chat-Completions converter recognize this as a UI-only
    /// summary (not real model reasoning) regardless of the user's locale, and
    /// substitute an empty string when forwarding history to non-Codex providers
    /// like DeepSeek / Kimi — fabricated reasoning trains those models to imitate
    /// the placeholder (the same failure mode T249 hit with `[no prior reasoning]`).
    /// The marker is a U+FEFF (zero-width no-break space): invisible in all
    /// text renderers so the user-facing thinking block looks unchanged.
    static let encryptedReasoningMarker: String = "\u{FEFF}"

    /// Provider-family tag for `ReasoningEcho.providerKind`. Encrypted
    /// reasoning items are only safe to echo back inside the same family
    /// AND same model id.
    static let responsesAPIProviderKind: String = "openai-responses"

    /// [T-responses-reasoning-inherit issue #368] Identity an encrypted
    /// reasoning item may be replayed to.
    ///
    /// `providerKind` alone is a FAMILY tag, so two unrelated relays both
    /// speaking the Responses protocol share it; `model.id` alone changes on
    /// every model-group fallback hop even when the upstream is the same relay.
    /// Neither is the right question. What actually has to match is the
    /// endpoint that minted the blob, because `encrypted_content` is opaque and
    /// only that endpoint can decrypt it.
    ///
    /// So identity is the base URL (nil for official OpenAI). A fallback hop
    /// between two entries on the SAME instance now keeps its reasoning instead
    /// of silently dropping the head off a turn that still carries
    /// `function_call` items — the shape that produced the 400 in #368. A hop
    /// to a genuinely different upstream still degrades rather than replaying a
    /// foreign blob.
    var reasoningUpstreamIdentity: String {
        provider.customBaseURL ?? "openai-official"
    }

    let provider: OpenAIProvider

    var name: String { provider.name }
    var model: LLMModel { provider.model }
    var defaultMaxTokens: Int { provider.usesChatCompletionsAPI ? 16_384 : 32_768 }

    /// [T-sse-idle-timeout] The provider's own setting, on the Chat
    /// Completions path only. The Responses API / Codex path keeps the default.
    var responseIdleTimeout: TimeInterval {
        guard provider.usesChatCompletionsAPI else { return TimeInterval(ResponseIdleTimeoutSetting.defaultSeconds) }
        return TimeInterval(ResponseIdleTimeoutSetting.seconds(forInstanceId: provider.providerInstanceId))
    }

    // BEGIN ChatCompletionsReasoningActivity
    /// [T-sse-idle-timeout] Does this chunk's `delta` carry reasoning the model
    /// actually produced? Used to keep the stall watchdog fed while the
    /// thinking level is off: such reasoning is accumulated but not streamed
    /// to the UI, so without this a model that reasons for two minutes looked
    /// exactly like a dead stream.
    ///
    /// Only real output counts. An empty string, a missing field, a role-only
    /// delta and an SSE comment / keepalive line do not - a relay can send
    /// those forever after its upstream has died.
    static func deltaCarriesReasoning(_ delta: [String: Any], interleavedField: String?) -> Bool {
        var fields = ["reasoning_content", "reasoning", "reasoning_text"]
        if let f = interleavedField, !f.isEmpty, !fields.contains(f) { fields.append(f) }
        for f in fields {
            if let s = delta[f] as? String, !s.isEmpty { return true }
        }
        if let details = delta["reasoning_details"] as? [[String: Any]] {
            for item in details {
                switch item["type"] as? String {
                case "reasoning.text": if let s = item["text"] as? String, !s.isEmpty { return true }
                case "reasoning.summary": if let s = item["summary"] as? String, !s.isEmpty { return true }
                case "reasoning.encrypted": if let s = item["data"] as? String, !s.isEmpty { return true }
                default: break
                }
            }
        }
        return false
    }
    // END ChatCompletionsReasoningActivity

    init(provider: OpenAIProvider) {
        self.provider = provider
    }

    /// [T-ctx-count-reasoning] Chat Completions sends a captured
    /// `reasoning_content` back on every past assistant turn whatever the
    /// thinking level ("presence is the trigger"), except where the field is
    /// forbidden. The Responses API replays encrypted items instead.
    /// Keep in step with `forbidReasoningField` in
    /// flattenChatCompletionsMessages.
    func echoesReasoningContent(thinkingLevel: ThinkingLevel) -> Bool {
        provider.usesChatCompletionsAPI && !(provider.isMistral || provider.isCerebras)
    }

    func streamAgentMessageClamped(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        if provider.usesChatCompletionsAPI {
            return try await streamChatCompletions(messages: messages, systemPrompt: systemPrompt, tools: tools, maxTokens: maxTokens, thinkingLevel: thinkingLevel)
        } else {
            return try await streamResponsesAPI(messages: messages, systemPrompt: systemPrompt, tools: tools, maxTokens: maxTokens, thinkingLevel: thinkingLevel)
        }
    }
}
