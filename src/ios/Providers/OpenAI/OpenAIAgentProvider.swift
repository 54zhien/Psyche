import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

/// Separate category so the resolution trace can be grepped on its own - "which rule produced this
/// request" is the first question in any thinking-parameter report (design §8).
private let thinkingLogger = AppLogger(category: "Thinking")

/// AgentProvider implementation that wraps OpenAIProvider for the unified agent loop.
final class OpenAIAgentProvider: AgentProvider {

    /// Invisible (zero-width) marker prepended to the localized "Reasoning: N tokens (encrypted)"
    /// placeholder produced by the Responses-API path.
    static let encryptedReasoningMarker: String = "\u{FEFF}"

    /// Provider-family tag for `ReasoningEcho.providerKind`.
    static let responsesAPIProviderKind: String = "openai-responses"

    /// reasoning item may be replayed to.
    var reasoningUpstreamIdentity: String {
        provider.customBaseURL ?? "openai-official"
    }

    let provider: OpenAIProvider

    var name: String { provider.name }
    var model: LLMModel { provider.model }
    var defaultMaxTokens: Int { provider.usesChatCompletionsAPI ? 16_384 : 32_768 }

    /// The provider's own setting, on the Chat Completions path only.
    var responseIdleTimeout: TimeInterval {
        guard provider.usesChatCompletionsAPI else { return TimeInterval(ResponseIdleTimeoutSetting.defaultSeconds) }
        return TimeInterval(ResponseIdleTimeoutSetting.seconds(forInstanceId: provider.providerInstanceId))
    }

    // BEGIN ChatCompletionsReasoningActivity
    /// Does this chunk's `delta` carry reasoning the model actually produced?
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

    /// Chat Completions sends a captured `reasoning_content` back on every past assistant turn whatever the
    /// thinking level ("presence is the trigger"), except where the field is forbidden.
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
