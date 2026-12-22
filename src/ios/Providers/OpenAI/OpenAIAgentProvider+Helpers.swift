import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - Helpers

    /// Extract the JSON payload from an SSE `data:` line.
    static func ssePayload(from line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let after = line.dropFirst(5)
        if after.first == " " {
            return String(after.dropFirst())
        }
        return String(after)
    }

    static func parseJsonToDict(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// [ToolArgsProbe] Diagnose empty-args problem.
    static func diagEmptyToolArgs(rawJson: String, toolName: String, toolId: String, model: String, source: String) {
        let utf8Bytes = rawJson.utf8.count
        let trimmedEmpty = rawJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isLiteralEmptyObj = rawJson.trimmingCharacters(in: .whitespacesAndNewlines) == "{}"
        let parseOk = (try? JSONSerialization.jsonObject(with: Data(rawJson.utf8), options: [])) != nil
        let hexPreview = rawJson.utf8.prefix(80).map { String(format: "%02x", $0) }.joined()
        AppLogger(category: "ToolArgsProbe").warning("[ToolArgsProbe] EMPTY ARGS source=\(source) model=\(model) tool=\(toolName) id=\(toolId) bytes=\(utf8Bytes) trimmedEmpty=\(trimmedEmpty ? 1 : 0) literalEmptyObj=\(isLiteralEmptyObj ? 1 : 0) parseOk=\(parseOk ? 1 : 0) hex80=\(hexPreview) raw=<<<\(rawJson)>>>")
    }

    // MARK: - Responses API Dual ID Helpers

    /// Maximum tool call ID lengths enforced by OpenAI's APIs.
    static let maxChatCompletionsIdLength = 40
    static let maxResponsesAPIIdLength = 64

    /// Combine call_id and fc_id (item id) into a single string for transport through the agent loop.
    static func combineResponsesAPIIds(callId: String, fcId: String) -> String {
        "\(callId)|\(fcId)"
    }

    /// Split a combined ID back into (call_id, fc_id).
    static func splitResponsesAPIIds(_ combined: String) -> (callId: String, fcId: String?) {
        if let pipe = combined.firstIndex(of: "|") {
            let callId = String(combined[combined.startIndex..<pipe])
            let fcId = String(combined[combined.index(after: pipe)...])
            return (callId, fcId)
        }
        return (combined, nil)
    }

    /// Cap a tool ID to the Chat Completions limit (40 chars).
    static func capChatId(_ id: String) -> String {
        id.count <= maxChatCompletionsIdLength ? id : String(id.prefix(maxChatCompletionsIdLength))
    }

    /// Cap a tool ID to the Responses API limit (64 chars).
    static func capResponsesId(_ id: String) -> String {
        id.count <= maxResponsesAPIIdLength ? id : String(id.prefix(maxResponsesAPIIdLength))
    }
}
