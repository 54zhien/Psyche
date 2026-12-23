import XCTest
@testable import Psyche

/// Reasoning may be required for a provider continuation. It never becomes
/// visible transcript text on reload, even for an older saved session.
final class GeminiThinkingPersistTests: XCTestCase {

    private let thoughts = "Let me work through this step by step."

    func testReasoningIsPrivateOnReload() {
        for value in [nil, "", thoughts] as [String?] {
            let raw = RawMessage(
                id: "m1", sessionId: "s1", role: .assistant,
                parts: [.text("Answer.")], createdAt: Date(),
                reasoningContent: value
            )
            let msg = raw.toChatMessage(mediaResolver: { _ in URL(fileURLWithPath: "/dev/null") })
            XCTAssertEqual(msg.blocks.map(\.content), ["Answer."])
            XCTAssertEqual(raw.reasoningContent, value)
        }
    }

    /// A user turn must never grow a thinking block, whatever the column holds.
    func testUserRoleNeverRestoresAThinkingBlock() {
        let raw = RawMessage(
            id: "m4", sessionId: "s1", role: .user,
            parts: [.text("hi")], createdAt: Date(),
            reasoningContent: thoughts
        )
        let msg = raw.toChatMessage(mediaResolver: { _ in URL(fileURLWithPath: "/dev/null") })
        XCTAssertTrue(msg.blocks.allSatisfy { if case .thinking = $0.kind { return false }; return true })
    }

    // MARK: - Cross-format conversion (regression guards)

    /// Mistral forbids `reasoning_content` outright — a history turn carrying one
    /// 422s the whole request. Gemini reasoning reaching a Mistral turn after a
    /// group fallback must therefore be dropped, not echoed.
    /// [T-mistral-reasoning-forbidden]
    func testMistralNeverEchoesReasoningContent() {
        let upstream = OpenAIProvider(apiKey: "k", model: mistralModel, customBaseURL: "https://api.mistral.ai/v1")
        // `isMistral` is a flag the instance factory sets, not something derived
        // from the URL — set it explicitly, the way the factory would.
        upstream.isMistral = true
        let provider = OpenAIAgentProvider(provider: upstream)
        var assistant = AgentMessage(role: .assistant, parts: [.text("answer")])
        assistant.reasoningContent = thoughts
        let wire = provider.flattenChatCompletionsMessages([assistant])
        for row in wire where (row["role"] as? String) == "assistant" {
            XCTAssertNil(row["reasoning_content"],
                         "Mistral must never receive reasoning_content — it 422s the request")
        }
    }

    /// The Responses-API encrypted summary is a UI string, not usable history:
    /// feeding it back makes other models in-context-learn and parrot it.
    /// It must be flattened to "" rather than echoed verbatim.
    func testEncryptedReasoningSummaryIsNotEchoedVerbatim() {
        let provider = OpenAIAgentProvider(
            provider: OpenAIProvider(apiKey: "k", model: deepseekModel, customBaseURL: "https://api.deepseek.com/v1"))
        var assistant = AgentMessage(role: .assistant, parts: [.text("answer")])
        assistant.reasoningContent = OpenAIAgentProvider.encryptedReasoningMarker + " 512 tokens (encrypted)"
        let wire = provider.flattenChatCompletionsMessages([assistant])
        for row in wire where (row["role"] as? String) == "assistant" {
            if let rc = row["reasoning_content"] as? String {
                XCTAssertEqual(rc, "", "the encrypted-summary marker must be stripped, not round-tripped")
            }
        }
    }

    /// Ordinary reasoning still round-trips for the compat providers that need
    /// it (DeepSeek V4 etc.) — the fix must not suppress the working path.
    func testOrdinaryReasoningStillRoundTripsForCompatProviders() {
        let provider = OpenAIAgentProvider(
            provider: OpenAIProvider(apiKey: "k", model: deepseekModel, customBaseURL: "https://api.deepseek.com/v1"))
        var assistant = AgentMessage(role: .assistant, parts: [.text("answer")])
        assistant.reasoningContent = thoughts
        let wire = provider.flattenChatCompletionsMessages([assistant])
        let assistantRows = wire.filter { ($0["role"] as? String) == "assistant" }
        XCTAssertFalse(assistantRows.isEmpty)
        XCTAssertEqual(assistantRows.first?["reasoning_content"] as? String, thoughts)
    }

    // MARK: - Model fixtures

    private var mistralModel: LLMModel {
        LLMModel(id: "mistral-large-latest", displayName: "Mistral Large",
                 provider: "OpenAI", supportsReasoning: false)
    }

    private var deepseekModel: LLMModel {
        LLMModel(id: "deepseek-v4-pro", displayName: "DeepSeek V4 Pro",
                 provider: "OpenAI", supportsReasoning: true,
                 interleavedReasoningField: "reasoning_content")
    }
}
