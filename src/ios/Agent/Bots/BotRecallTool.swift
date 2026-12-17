import Foundation

/// Lightweight record of a tool call attached to an assistant message.
/// Mirrors the fields OpenBot's recall tool reads from its conversation messages.
struct BotRecallToolCall: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let arguments: String

    init(id: String, name: String, arguments: String = "") {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// One conversation message as far as recall is concerned. A tool result is a
/// message with `role == "tool"`, a `toolCallId`, and optionally a `toolName`.
struct BotRecallMessage: Codable, Equatable, Sendable {
    let role: String
    let content: String
    let toolCalls: [BotRecallToolCall]
    let toolCallId: String?
    let toolName: String?

    init(
        role: String,
        content: String = "",
        toolCalls: [BotRecallToolCall] = [],
        toolCallId: String? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.toolName = toolName
    }

    static func user(_ content: String) -> BotRecallMessage {
        BotRecallMessage(role: "user", content: content)
    }

    static func assistant(content: String = "", toolCalls: [BotRecallToolCall] = []) -> BotRecallMessage {
        BotRecallMessage(role: "assistant", content: content, toolCalls: toolCalls)
    }

    static func tool(callId: String, name: String? = nil, content: String) -> BotRecallMessage {
        BotRecallMessage(role: "tool", content: content, toolCallId: callId, toolName: name)
    }
}

/// Flattened earlier tool result harvested from a conversation.
struct BotRecallRecord: Equatable, Sendable {
    let callId: String
    let toolName: String
    let arguments: String
    let text: String
    let messageIndex: Int
}

/// A ranked search hit over earlier tool results.
struct BotRecallMatch: Equatable, Sendable {
    let callId: String
    let toolName: String
    let score: Int
    let snippet: String
    let text: String
    let messageIndex: Int
}

struct BotRecallParameterDefinition: Codable, Equatable, Sendable {
    let name: String
    let type: String
    let description: String
    let required: Bool

    init(name: String, type: String = "string", description: String, required: Bool = false) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }
}

/// Tool metadata for coordinator registration alongside the other bot tools.
struct BotRecallToolDefinition: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: [BotRecallParameterDefinition]

    var requiredParameterNames: [String] {
        parameters.filter(\.required).map(\.name)
    }

    /// JSON Schema object (`{"type":"object","properties":...}`) for adapters
    /// that register tools with a schema dictionary instead of typed metadata.
    var parameterSchema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = [
                "type": parameter.type,
                "description": parameter.description
            ]
        }
        return [
            "type": "object",
            "properties": properties,
            "additionalProperties": false
        ]
    }
}

/// Pure recall implementation matching OpenBot's `recall_earlier_results`
/// contract: lookup by `call_id` returns the whole earlier result (cut at
/// 20,000 characters); lookup by `words` requires every token to appear in
/// the tool name, arguments or result text, newest first, at most three hits.
enum BotRecallTool {
    static let name = "recall_earlier_results"
    static let maxCharacters = 20_000
    static let maxMatches = 3
    static let cutSuffix = "\n\n[Cut here: what was recalled ran past 20,000 characters.]"
    static let emptyQueryMessage = "Give the call_id a cleared result names, or a few words to look for."

    static let description =
        "Look up an earlier tool result from this conversation by its call_id, or search earlier tool results for a few words. Only the detail you ask for comes back, not the whole result. Read-only and needs no approval."

    static let definition = BotRecallToolDefinition(
        name: name,
        description: description,
        parameters: [
            BotRecallParameterDefinition(
                name: "call_id",
                description: "The call_id printed beside a tool call in this conversation. Use when you know which tool result you need."
            ),
            BotRecallParameterDefinition(
                name: "words",
                description: "A few words to look for in earlier tool results. All of them must appear. Use when you don't know the call_id."
            )
        ]
    )

    // MARK: - Tokenizing

    static func tokens(in query: String) -> [String] {
        query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    // MARK: - Records

    /// Earlier tool results, excluding recall's own results so the tool never
    /// feeds itself back to the model.
    static func records(from messages: [BotRecallMessage]) -> [BotRecallRecord] {
        var callsById: [String: BotRecallToolCall] = [:]
        for message in messages {
            for call in message.toolCalls {
                callsById[call.id] = call
            }
        }

        var records: [BotRecallRecord] = []
        for (index, message) in messages.enumerated() {
            guard message.role == "tool",
                  let callId = message.toolCallId,
                  !callId.isEmpty else {
                continue
            }
            let call = callsById[callId]
            let name = call?.name ?? message.toolName ?? ""
            if name == self.name || message.toolName == self.name {
                continue
            }
            records.append(
                BotRecallRecord(
                    callId: callId,
                    toolName: name,
                    arguments: call?.arguments ?? "",
                    text: message.content,
                    messageIndex: index
                )
            )
        }
        return records
    }

    // MARK: - Search

    static func matches(records: [BotRecallRecord], words query: String, limit: Int = maxMatches) -> [BotRecallMatch] {
        let tokens = BotRecallTool.tokens(in: query)
        guard !tokens.isEmpty else { return [] }
        let cap = max(0, limit)
        guard cap > 0 else { return [] }

        var results: [BotRecallMatch] = []
        for record in records.reversed() {
            let displayName = record.toolName.isEmpty ? "a tool" : record.toolName
            let haystack = "\(displayName)\n\(record.arguments)\n\(record.text)".lowercased()
            guard tokens.allSatisfy({ haystack.contains($0) }) else { continue }

            var score = 0
            for token in tokens {
                score += max(0, haystack.components(separatedBy: token).count - 1)
            }
            let snippetSource = record.text.isEmpty ? record.arguments : record.text
            let snippet = makeSnippet(in: snippetSource, tokens: tokens)
            results.append(
                BotRecallMatch(
                    callId: record.callId,
                    toolName: record.toolName,
                    score: score,
                    snippet: snippet,
                    text: record.text,
                    messageIndex: record.messageIndex
                )
            )
            if results.count >= cap { break }
        }
        // Ties keep the newest-first discovery order; only strictly higher
        // scores move ahead.
        return results.enumerated().sorted { lhs, rhs in
            if lhs.element.score != rhs.element.score {
                return lhs.element.score > rhs.element.score
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func makeSnippet(in text: String, tokens: [String], radius: Int = 120) -> String {
        guard !text.isEmpty else { return "" }
        var firstHit: Range<String.Index>?
        for token in tokens {
            guard let range = text.range(of: token, options: [.caseInsensitive]) else { continue }
            if let current = firstHit {
                if range.lowerBound < current.lowerBound { firstHit = range }
            } else {
                firstHit = range
            }
        }
        guard let hit = firstHit else {
            let collapsed = collapsedWhitespace(text)
            if collapsed.count <= radius * 2 { return collapsed }
            return String(collapsed.prefix(radius * 2)) + "..."
        }

        let start = text.index(hit.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(hit.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = collapsedWhitespace(String(text[start..<end]))
        if start > text.startIndex { snippet = "..." + snippet }
        if end < text.endIndex { snippet += "..." }
        return snippet
    }

    private static func collapsedWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Lookup

    static func displayName(for toolName: String) -> String {
        toolName.isEmpty ? "a tool" : toolName
    }

    static func format(callId: String, toolName: String, text: String) -> String {
        "Result of \(displayName(for: toolName)) (call_id \"\(callId)\"):\n\(text)"
    }

    static func format(_ record: BotRecallRecord) -> String {
        format(callId: record.callId, toolName: record.toolName, text: record.text)
    }

    static func cut(_ text: String) -> String {
        guard text.utf16.count > maxCharacters else { return text }
        let prefix = String(decoding: text.utf16.prefix(maxCharacters), as: UTF16.self)
        return prefix + cutSuffix
    }

    /// Full earlier result for one call_id, or an error sentence naming the id.
    static func recall(messages: [BotRecallMessage], callId: String) -> String {
        let query = callId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return emptyQueryMessage }
        let records = records(from: messages)
        guard let record = records.first(where: { $0.callId == query }) else {
            return "No earlier result in this conversation has call_id \"\(query)\"."
        }
        return cut(format(record))
    }

    /// Up to three matching earlier results, newest first, joined and cut at
    /// 20,000 characters.
    static func recall(messages: [BotRecallMessage], words: String) -> String {
        let tokens = BotRecallTool.tokens(in: words)
        guard !tokens.isEmpty else { return emptyQueryMessage }
        let records = records(from: messages)
        let matches = self.matches(records: records, words: words, limit: maxMatches)
        guard !matches.isEmpty else {
            return "No earlier result in this conversation contains all of: \(tokens.joined(separator: " "))."
        }
        let blocks = matches.map { match in
            format(callId: match.callId, toolName: match.toolName, text: match.text)
        }
        return cut(blocks.joined(separator: "\n\n"))
    }

    static func recall(messages: [BotRecallMessage], arguments: [String: Any]) -> String {
        if let callId = arguments["call_id"] as? String,
           !callId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return recall(messages: messages, callId: callId)
        }
        if let words = arguments["words"] as? String,
           !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return recall(messages: messages, words: words)
        }
        return emptyQueryMessage
    }

    static func recall(messages: [BotRecallMessage], argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let arguments = object as? [String: Any] else {
            return emptyQueryMessage
        }
        return recall(messages: messages, arguments: arguments)
    }
}

/// Coordinator-facing handler. The provider closure lets the caller hand over
/// the live conversation whenever the model invokes the tool.
struct BotRecallToolHandler: Sendable {
    typealias MessagesProvider = @Sendable () -> [BotRecallMessage]

    private let provider: MessagesProvider

    init(messages: [BotRecallMessage]) {
        self.provider = { messages }
    }

    init(provider: @escaping MessagesProvider) {
        self.provider = provider
    }

    func handle(callId: String? = nil, words: String? = nil) -> String {
        let messages = provider()
        if let callId, !callId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return BotRecallTool.recall(messages: messages, callId: callId)
        }
        if let words, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return BotRecallTool.recall(messages: messages, words: words)
        }
        return BotRecallTool.emptyQueryMessage
    }

    func handle(arguments: [String: Any]) -> String {
        BotRecallTool.recall(messages: provider(), arguments: arguments)
    }

    func handle(argumentsJSON: String) -> String {
        BotRecallTool.recall(messages: provider(), argumentsJSON: argumentsJSON)
    }
}
