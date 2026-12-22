import Foundation
import os.log

private let logger = AppLogger(category: "GeminiAgent")

/// AgentProvider implementation that wraps GeminiProvider for the unified agent loop.
final class GeminiAgentProvider: AgentProvider {

    let provider: GeminiProvider

    var name: String { provider.name }
    var model: LLMModel { provider.model }
    var defaultMaxTokens: Int { 16_384 }

    init(provider: GeminiProvider) {
        self.provider = provider
    }

    func streamAgentMessageClamped(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let geminiContents = convertMessages(messages)
        let geminiTools = convertTools(tools)

        let stream: AsyncThrowingStream<GeminiStreamEvent, Error>
        do {
            stream = try await provider.streamWithTools(
                contents: geminiContents,
                systemPrompt: systemPrompt,
                maxTokens: maxTokens,
                tools: geminiTools,
                thinkingLevel: thinkingLevel
            )
        } catch {
            throw provider.mapError(error)
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                var emittedTextStart = false
                var hasToolCalls = false
                var reasoningAccumulator = ""
                var emittedReasoning = false

                func flushReasoning() {
                    guard !emittedReasoning, !reasoningAccumulator.isEmpty else { return }
                    emittedReasoning = true
                    continuation.yield(.reasoningContent(reasoningAccumulator))
                }

                do {
                    for try await event in stream {
                        switch event {
                        case .textDelta(let text):
                            if !emittedTextStart {
                                continuation.yield(.contentBlockStart(.text))
                                emittedTextStart = true
                            }
                            continuation.yield(.textDelta(text))

                        case .thinkingDelta(let text):
                            reasoningAccumulator += text
                            continuation.yield(.thinkingDelta(text))

                        case .functionCall(let name, let args, let thoughtSignature):
                            emittedTextStart = false
                            hasToolCalls = true

                            let id = UUID().uuidString
                            let metadata = thoughtSignature.map { ToolCallMetadata(thoughtSignature: $0) }
                            continuation.yield(.contentBlockStart(.toolUse(id: id, name: name)))
                            continuation.yield(.toolCallComplete(id: id, name: name, args: args, metadata: metadata))

                        case .usage(let u):
                            continuation.yield(.usage(u))

                        case .responseModel(let m):
                            continuation.yield(.responseModel(m))

                        case .finishReason(let reason):
                            let mapped: AgentStopReason
                            if hasToolCalls {
                                mapped = .toolUse
                            } else {
                                mapped = switch reason {
                                case "max_tokens": .maxTokens
                                default: .endTurn
                                }
                            }
                            flushReasoning()
                            continuation.yield(.done(stopReason: mapped))

                        case .done:
                            flushReasoning()
                            continuation.yield(.done(stopReason: hasToolCalls ? .toolUse : .endTurn))
                        }
                    }
                    flushReasoning()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: self.provider.mapError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Message Conversion

    func convertMessages(_ messages: [AgentMessage]) -> [[String: Any]] {
        var toolNameMap: [String: String] = [:]
        for msg in messages {
            for part in msg.parts {
                if case .toolUse(let id, let name, _, _) = part {
                    toolNameMap[id] = name
                }
            }
        }

        let requiresSig = model.id.lowercased().contains("gemini-3")
        var unsignedToolCallIds: Set<String> = []
        if requiresSig {
            for msg in messages {
                var idsInMessage: [String] = []
                var anyUnsigned = false
                for part in msg.parts {
                    if case .toolUse(let id, _, _, _) = part {
                        idsInMessage.append(id)
                        if toolCallMetadataMap[id]?.thoughtSignature == nil { anyUnsigned = true }
                    }
                }
                if anyUnsigned { unsignedToolCallIds.formUnion(idsInMessage) }
            }
            if !unsignedToolCallIds.isEmpty {
                logger.info("[GeminiAgent] Converting \(unsignedToolCallIds.count) unsigned tool call(s) to text for Gemini 3.x compatibility")
            }
        }

        return messages.map { msg in
            let role = msg.role == .user ? "user" : "model"
            var parts: [[String: Any]] = []

            for part in msg.parts {
                switch part {
                case .text(let text):
                    if !text.isEmpty {
                        parts.append(GeminiWireFormat.textPart(text))
                    }

                case .toolUse(let id, let name, let input, _):
                    if unsignedToolCallIds.contains(id) {
                        parts.append(["text": Self.narratedToolCall(name: name, input: input)])
                    } else {
                        let sig = toolCallMetadataMap[id]?.thoughtSignature
                        parts.append(GeminiConversation.functionCallPart(
                            name: name, args: input, thoughtSignature: sig
                        ))
                    }

                case .toolResult(let id, let name, let content, _, let imageData, let imageMimeType, _, _, _):
                    let resolvedName = (!name.isEmpty ? name : toolNameMap[id]) ?? "unknown"
                    if unsignedToolCallIds.contains(id) {
                        parts.append(["text": Self.narratedToolResult(name: resolvedName, content: content)])
                        if let data = imageData {
                            let mime = imageMimeType ?? "image/jpeg"
                            parts.append(["inlineData": ["mimeType": mime, "data": data.base64EncodedString()]])
                        }
                    } else {
                        parts.append(GeminiConversation.functionResponsePart(
                            name: resolvedName,
                            response: GeminiWireFormat.functionResponseResult(content)
                        ))
                        if let data = imageData {
                            let mime = imageMimeType ?? "image/jpeg"
                            parts.append(["inlineData": ["mimeType": mime, "data": data.base64EncodedString()]])
                        }
                    }

                case .imageData(let data, let mimeType, _):
                    let base64 = data.base64EncodedString()
                    parts.append(["inlineData": ["mimeType": mimeType, "data": base64]])
                }
            }

            if parts.isEmpty {
                parts.append(["text": "(empty)"])
            }

            return ["role": role, "parts": parts]
        }
    }

    // MARK: - Tool Conversion

    private func convertTools(_ tools: [AgentToolDefinition]) -> [[String: Any]] {
        tools.map { tool in
            var properties: [String: [String: Any]] = [:]
            for (name, param) in tool.parameters {
                if let schema = param.schema {
                    var prop = schema.jsonSchema(uppercaseTypes: true, bounds: false)
                    prop["description"] = param.description
                    properties[name] = prop
                    continue
                }
                var prop: [String: Any] = [
                    "type": param.type.geminiType,
                    "description": param.description,
                ]
                if let enumValues = param.enumValues {
                    prop["description"] = "\(param.description) (values: \(enumValues.joined(separator: ", ")))"
                }
                properties[name] = prop
            }

            var params: [String: Any] = [
                "type": "OBJECT",
                "properties": properties,
                "required": tool.required,
            ]
            if let ordering = tool.propertyOrdering {
                params["propertyOrdering"] = ordering
            }
            return GeminiConversation.toolDefinition(
                name: tool.name,
                description: tool.description,
                parameters: params
            )
        }
    }

    // MARK: - Thought Signature Tracking

    /// Stores thought signatures per tool call ID so they can be echoed back.
    private var toolCallMetadataMap: [String: ToolCallMetadata] = [:]

    /// Store metadata from a tool call so it can be echoed in subsequent messages.
    func recordToolCallMetadata(id: String, metadata: ToolCallMetadata?) {
        if let metadata {
            toolCallMetadataMap[id] = metadata
        }
    }

    /// Restore thought signatures from a pre-built metadata map on session resume.
    func restoreToolCallMetadata(_ map: [String: ToolCallMetadata]) {
        toolCallMetadataMap.merge(map) { _, new in new }
    }

    // MARK: - Unsigned tool-call narration [T-gemini-unsigned-narration]

    /// How much of a downgraded tool result to inline.
    static let narratedResultLimit = 2000

    /// A Gemini 3.x request must carry a `thoughtSignature` on every `functionCall`.
    static func narratedToolCall(name: String, input: [String: Any]) -> String {
        let argsDesc: String = {
            guard JSONSerialization.isValidJSONObject(input),
                  let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else { return "{}" }
            return str
        }()
        return "Earlier in this conversation, the \(name) tool was run with arguments \(argsDesc)."
    }

    static func narratedToolResult(name: String, content: String) -> String {
        guard !content.isEmpty else {
            return "It returned no output."
        }
        if content.count <= narratedResultLimit {
            return "It returned:\n\(content)"
        }
        let head = String(content.prefix(narratedResultLimit))
        return "It returned (showing the first \(narratedResultLimit) of \(content.count) characters):\n\(head)"
    }
}

// MARK: - AgentParamType Extension

extension AgentParamType {
    var geminiType: String {
        switch self {
        case .string: return "STRING"
        case .integer: return "INTEGER"
        case .boolean: return "BOOLEAN"
        case .array: return "ARRAY"
        }
    }
}
