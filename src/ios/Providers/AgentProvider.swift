import Foundation

// MARK: - Cross-Provider Helpers

/// Sanitize a tool-use ID so it is valid for all providers.
func sanitizeToolId(_ id: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
    return String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("-") })
}

// MARK: - Canonical Tool Definitions

/// Canonical tool definition used by the agent loop - provider-agnostic.
struct AgentToolDefinition {
    let name: String
    let description: String
    let parameters: [String: AgentToolParam]
    let required: [String]
    /// Explicit property generation order.
    let propertyOrdering: [String]?

    init(name: String, description: String, parameters: [String: AgentToolParam], required: [String], propertyOrdering: [String]? = nil) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.required = required
        self.propertyOrdering = propertyOrdering
    }
}

struct AgentToolParam {
    let type: AgentParamType
    let description: String
    let enumValues: [String]?
    /// Nested schema for a structured (array) parameter - the three scalar types cannot express
    /// `user_ask.questions` (an array of question objects, each with an array of option objects).
    let schema: AgentSchemaNode?

    init(type: AgentParamType, description: String, enumValues: [String]? = nil, schema: AgentSchemaNode? = nil) {
        self.type = type
        self.description = description
        self.enumValues = enumValues
        self.schema = schema
    }
}

enum AgentParamType: String {
    case string
    case integer
    case boolean
    /// Requires `AgentToolParam.schema`.
    case array
}

/// A provider-neutral JSON Schema subset: scalars, arrays and objects (objects only as array items -
/// the Anthropic SDK's Property type has no `properties`).
indirect enum AgentSchemaNode {
    case string(description: String?, enumValues: [String]? = nil)
    case integer(description: String?)
    case boolean(description: String?)
    case array(description: String?, items: AgentSchemaNode, minItems: Int? = nil, maxItems: Int? = nil)
    case object(description: String?, properties: [(name: String, node: AgentSchemaNode)], required: [String])

    /// Standard JSON Schema. `uppercaseTypes` + `bounds: false` = the Gemini dialect (STRING/ARRAY/OBJECT,
    /// enums folded into the description).
    func jsonSchema(uppercaseTypes: Bool = false, bounds: Bool = true) -> [String: Any] {
        func t(_ s: String) -> String { uppercaseTypes ? s.uppercased() : s }
        var o: [String: Any] = [:]
        switch self {
        case .string(let d, let e):
            o["type"] = t("string")
            if let e, !e.isEmpty, uppercaseTypes {
                o["description"] = "\(d ?? "") (values: \(e.joined(separator: ", ")))"
            } else {
                if let d { o["description"] = d }
                if let e { o["enum"] = e }
            }
        case .integer(let d):
            o["type"] = t("integer")
            if let d { o["description"] = d }
        case .boolean(let d):
            o["type"] = t("boolean")
            if let d { o["description"] = d }
        case .array(let d, let items, let minItems, let maxItems):
            o["type"] = t("array")
            if let d { o["description"] = d }
            o["items"] = items.jsonSchema(uppercaseTypes: uppercaseTypes, bounds: bounds)
            if bounds, let minItems { o["minItems"] = minItems }
            if bounds, let maxItems { o["maxItems"] = maxItems }
        case .object(let d, let props, let required):
            o["type"] = t("object")
            if let d { o["description"] = d }
            var p: [String: Any] = [:]
            for (name, node) in props { p[name] = node.jsonSchema(uppercaseTypes: uppercaseTypes, bounds: bounds) }
            o["properties"] = p
            if !required.isEmpty { o["required"] = required }
        }
        return o
    }

    /// All descriptions / names / enum values, for the context-size estimate.
    var estimationText: String {
        switch self {
        case .string(let d, let e): return [d ?? "", (e ?? []).joined(separator: " ")].joined(separator: " ")
        case .integer(let d), .boolean(let d): return d ?? ""
        case .array(let d, let items, _, _): return (d ?? "") + " " + items.estimationText
        case .object(let d, let props, _):
            return (d ?? "") + " " + props.map { $0.name + " " + $0.node.estimationText }.joined(separator: " ")
        }
    }
}

// MARK: - Agent Messages

/// A single content part in agent messages - provider-agnostic.
enum AgentContentPart: @unchecked Sendable {
    case text(String)
    /// `isOffloadedArgument` - [T-offload-stub-system-reminder issue #374].
    case toolUse(id: String, name: String, input: [String: Any], isOffloadedArgument: Bool = false)
    /// `imageLinuxPath` - iSH-visible linux path the image bytes were persisted to (e.g.
    /// `/var/psyche/browser/<sid>/screenshot_*.jpg`, `/var/psyche/attachments/uploads/*`).
    case toolResult(id: String, name: String, content: String, isError: Bool, imageData: Data? = nil, imageMimeType: String? = nil, pageURL: String? = nil, imageLinuxPath: String? = nil, isOffloadReadback: Bool = false)
    /// `linuxPath` - same semantics as above.
    case imageData(data: Data, mimeType: String, linuxPath: String? = nil)
}

/// Native reasoning payload captured from the provider response, used to preserve chain-of-thought
/// across multi-turn requests.
struct ReasoningEcho: @unchecked Sendable {
    /// Stable provider family tag; matches `OpenAIAgentProvider.responsesAPIProviderKind` etc.
    let providerKind: String
    /// Concrete model id (e.g. "gpt-5.5", "o3-mini").
    let modelId: String
    /// items (`OpenAIAgentProvider.reasoningUpstreamIdentity` - the custom base URL, or "openai-official").
    var upstreamIdentity: String? = nil
    /// Reasoning items captured in original emission order - must be re-inserted into the next request's
    /// input array in the same order (Responses API rejects out-of-order reasoning items).
    let items: [Item]

    enum Item: @unchecked Sendable {
        /// OpenAI Responses API reasoning item.
        case openaiReasoning(id: String, encryptedContent: String?, summary: [String])
    }
}

// MARK: - ReasoningEcho persistence [T-responses-echo-persist]

extension ReasoningEcho {
    /// Wire form written to `messages.reasoning_echo`.
    private struct Wire: Codable {
        struct Item: Codable {
            let id: String
            let summary: [String]
        }
        let providerKind: String
        let modelId: String
        let upstreamIdentity: String?
        let items: [Item]
    }

    /// JSON for persistence, or nil when there is nothing worth storing.
    var persistableJSON: String? {
        let wire = Wire(
            providerKind: providerKind,
            modelId: modelId,
            upstreamIdentity: upstreamIdentity,
            items: items.compactMap { item in
                if case .openaiReasoning(let id, _, let summary) = item {
                    return Wire.Item(id: id, summary: summary)
                }
                return nil
            }
        )
        guard !wire.items.isEmpty,
              let data = try? JSONEncoder().encode(wire) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Rebuild from `persistableJSON`.
    init?(persistedJSON json: String?) {
        guard let json, let data = json.data(using: .utf8),
              let wire = try? JSONDecoder().decode(Wire.self, from: data),
              !wire.items.isEmpty else { return nil }
        self.init(
            providerKind: wire.providerKind,
            modelId: wire.modelId,
            upstreamIdentity: wire.upstreamIdentity,
            items: wire.items.map { .openaiReasoning(id: $0.id, encryptedContent: nil, summary: $0.summary) }
        )
    }
}

/// A message in the agent conversation.
struct AgentMessage: @unchecked Sendable {
    enum Role: String, Sendable { case user, assistant }
    let role: Role
    var parts: [AgentContentPart]
    /// True when this assistant message was interrupted mid-stream (e.g. network drop). tool_use blocks
    /// inside may have incomplete/empty inputs (partialJson never finished).
    var isInterrupted: Bool = false
    /// Opaque reasoning content from thinking models.
    var reasoningContent: String?
    /// Native reasoning payload (Responses-API encrypted items, etc.).
    var reasoningEcho: ReasoningEcho?
    /// DB message id (RawMessage.id) once this message has been persisted.
    var dbMessageId: String? = nil
    /// In-memory identity linking a user-bubble entry to its chat bubble(s)
    /// (`ChatMessage.historyAnchorId`).
    var anchorId = UUID()
}

// MARK: - Stream Events

/// Stream events from an agent provider - unified across Anthropic/Gemini.
enum AgentStreamEvent: @unchecked Sendable {
    /// A new content block started (text or tool).
    case contentBlockStart(AgentBlockStart)
    /// Incremental text delta.
    case textDelta(String)
    /// Tool input update (for streaming JSON preview). `accumulated` is the full JSON so far, `name` is the
    /// tool name.
    case toolInputDelta(name: String, accumulated: String)
    /// Tool call completed with final parsed arguments.
    case toolCallComplete(id: String, name: String, args: [String: Any], metadata: ToolCallMetadata?)
    /// Usage stats.
    case usage(LLMUsage)
    /// The model name the API REPORTED for this response (Anthropic `message.model`, OpenAI chunk /
    /// `response.model`, Gemini `modelVersion`).
    case responseModel(String)
    /// Real-time thinking content delta for live UI display.
    case thinkingDelta(String)
    /// Accumulated reasoning content from thinking models (opaque, must be echoed back).
    case reasoningContent(String)
    /// Native reasoning payload.
    case reasoningEcho(ReasoningEcho)
    /// The server sent real model output that produced no other event - reasoning that is not being shown
    /// because the thinking level is off.
    case streamActivity
    /// Response finished.
    case done(stopReason: AgentStopReason)
}

enum AgentBlockStart: Sendable {
    case text
    case toolUse(id: String, name: String)
}

enum AgentStopReason: Sendable {
    case endTurn
    case toolUse
    case maxTokens
    /// Anthropic safety classifier declined the request (HTTP 200 + `stop_reason: "refusal"`, input tokens
    /// billed, empty `content`).
    case refusal
}

/// Provider-specific metadata attached to a tool call.
struct ToolCallMetadata: @unchecked Sendable {
    let thoughtSignature: String?
}

// MARK: - Protocol

/// Protocol for providers that support the agent loop (streaming + tool use).
protocol AgentProvider {
    var name: String { get }
    var model: LLMModel { get }
    /// Default max output tokens for this provider.
    var defaultMaxTokens: Int { get }
    /// How long the agent loop waits for the next stream event (the first one included) before calling the
    /// stream stalled.
    var responseIdleTimeout: TimeInterval { get }

    /// Provider-specific streaming implementation.
    func streamAgentMessageClamped(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error>

    /// Whether a request from this provider carries the `reasoningContent` of past assistant turns back to
    /// the server.
    func echoesReasoningContent(thinkingLevel: ThinkingLevel) -> Bool
}

// BEGIN ResponseIdleTimeoutSetting
/// The per-provider "response idle timeout": the longest wait for the next piece of a streamed reply,
/// the first piece included.
enum ResponseIdleTimeoutSetting {
    static let defaultSeconds = 120
    static let minSeconds = 30
    /// No "never": a stream that really died would leave the turn waiting forever, holding a session slot
    /// and the background keep-alive.
    static let maxSeconds = 3600
    static let presets = [120, 300, 600, 1800, 3600]

    static func clamp(_ seconds: Int) -> Int { min(max(seconds, minSeconds), maxSeconds) }

    static func key(forInstanceId id: String) -> String { "provider.responseIdleTimeout.\(id)" }

    /// The effective value: the stored one, clamped, or the default.
    static func seconds(forInstanceId id: String?, defaults: UserDefaults = .standard) -> Int {
        guard let id, !id.isEmpty, let stored = defaults.object(forKey: key(forInstanceId: id)) as? Int else {
            return defaultSeconds
        }
        return clamp(stored)
    }

    /// Storing the default removes the key, so "default" stays "never set".
    static func set(_ seconds: Int?, forInstanceId id: String, defaults: UserDefaults = .standard) {
        guard let seconds, clamp(seconds) != defaultSeconds else {
            defaults.removeObject(forKey: key(forInstanceId: id))
            return
        }
        defaults.set(clamp(seconds), forKey: key(forInstanceId: id))
    }

    /// The per-request URLSession timeout a streaming request needs so the transport does not give up
    /// before the watchdog does. nil = leave the session's own 600 s alone.
    static func requestTimeout(forIdleSeconds idle: Int, sessionDefault: Int = 600) -> TimeInterval? {
        idle > sessionDefault ? TimeInterval(idle + 30) : nil
    }
}
// END ResponseIdleTimeoutSetting

extension AgentProvider {
    var responseIdleTimeout: TimeInterval { TimeInterval(ResponseIdleTimeoutSetting.defaultSeconds) }

    /// Gemini, Antigravity and the Responses API replay reasoning in their own signed / encrypted form,
    /// never as `reasoningContent` text.
    func echoesReasoningContent(thinkingLevel: ThinkingLevel) -> Bool { false }

    func streamAgentMessage(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let clamped = min(thinkingLevel, model.catalogMaxThinkingLevel)
        return try await streamAgentMessageClamped(
            messages: messages, systemPrompt: systemPrompt,
            tools: tools, maxTokens: maxTokens, thinkingLevel: clamped
        )
    }

    /// Default: thinking off.
    func streamAgentMessage(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        try await streamAgentMessage(messages: messages, systemPrompt: systemPrompt, tools: tools, maxTokens: maxTokens, thinkingLevel: .off)
    }
}

