import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - DashScope Cache Control

    /// Inject `cache_control: {"type": "ephemeral"}` breakpoints for DashScope Qwen models.
    static func injectDashScopeCacheControl(
        messages: inout [[String: Any]],
        tools: inout [[String: Any]]
    ) {
        let cacheControl: [String: String] = ["type": "ephemeral"]

        if !tools.isEmpty {
            var lastTool = tools[tools.count - 1]
            if var fn = lastTool["function"] as? [String: Any] {
                fn["cache_control"] = cacheControl
                lastTool["function"] = fn
            }
            tools[tools.count - 1] = lastTool
        }

        var injected = 0
        for i in stride(from: messages.count - 1, through: 0, by: -1) {
            guard injected < 2 else { break }
            guard let role = messages[i]["role"] as? String, role == "user" else { continue }

            if let text = messages[i]["content"] as? String {
                messages[i]["content"] = [
                    ["type": "text", "text": text, "cache_control": cacheControl],
                ] as [[String: Any]]
            } else if var parts = messages[i]["content"] as? [[String: Any]], !parts.isEmpty {
                parts[parts.count - 1]["cache_control"] = cacheControl
                messages[i]["content"] = parts
            }
            injected += 1
        }
    }

    // MARK: - Chat Completions Message Conversion

    func convertMessagesChatCompletions(_ messages: [AgentMessage]) -> [[String: Any]] {
        messages.map { msg in
            let role = msg.role == .user ? "user" : "assistant"
            var result: [String: Any] = ["role": role]

            let toolResults = msg.parts.compactMap { part -> (String, String, Bool)? in
                if case .toolResult(let id, _, let content, let isError, _, _, _, _, _) = part {
                    return (id, content, isError)
                }
                return nil
            }

            if !toolResults.isEmpty {
                var toolMessages: [[String: Any]] = []
                for (id, content, _) in toolResults {
                    toolMessages.append([
                        "role": "tool",
                        "tool_call_id": Self.capChatId(id),
                        "content": content,
                    ])
                }
                return toolMessages.first ?? ["role": "tool", "content": ""]
            }

            let toolUses = msg.parts.compactMap { part -> (String, String, [String: Any])? in
                if case .toolUse(let id, let name, let input, _) = part { return (id, name, input) }
                return nil
            }

            if !toolUses.isEmpty {
                var toolCalls: [[String: Any]] = []
                for (id, name, input) in toolUses {
                    let argsJSON = (try? JSONSerialization.data(withJSONObject: input)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    toolCalls.append([
                        "id": Self.capChatId(id),
                        "type": "function",
                        "function": ["name": name, "arguments": argsJSON],
                    ])
                }
                result["tool_calls"] = toolCalls

                let textParts = msg.parts.compactMap { part -> String? in
                    if case .text(let t) = part { return t }
                    return nil
                }
                if !textParts.isEmpty {
                    result["content"] = textParts.joined()
                }
            } else {
                let supportsImages = model.capabilities.supportedModalities.contains(.imageInput)
                var contentParts: [[String: Any]] = []
                for part in msg.parts {
                    switch part {
                    case .text(let text):
                        contentParts.append(["type": "text", "text": text])
                    case .imageData(let data, let mimeType, let linuxPath):
                        if supportsImages {
                            let base64 = data.base64EncodedString()
                            contentParts.append([
                                "type": "image_url",
                                "image_url": ["url": "data:\(mimeType);base64,\(base64)"],
                            ])
                            if let note = VisionGroupResolver.visionImagePathNote(linuxPath: linuxPath) {
                                contentParts.append(["type": "text", "text": note])
                            }
                        } else {
                            contentParts.append(["type": "text", "text": VisionGroupResolver.attachmentPlaceholder(linuxPath: linuxPath)])
                        }
                    default:
                        break
                    }
                }
                if contentParts.count == 1, let text = contentParts.first?["text"] as? String {
                    result["content"] = text
                } else if !contentParts.isEmpty {
                    result["content"] = contentParts
                }
            }

            return result
        }
    }

    /// Flatten messages for Chat Completions: tool results need to be separate "tool" role messages.
    func flattenChatCompletionsMessages(_ messages: [AgentMessage], thinkingLevel: ThinkingLevel = .off) -> [[String: Any]] {
        let modelAlwaysReasons = model.supportsReasoning == true
        let modelMayReason     = model.supportsReasoning ?? true
        let includeReasoning   = (thinkingLevel.isEnabled || modelAlwaysReasons) && modelMayReason
        let forbidReasoningField = provider.isMistral || provider.isCerebras
        let placeholderAllowed = includeReasoning &&
            (modelAlwaysReasons || model.interleavedReasoningField != nil)

        let supportsImages = model.capabilities.supportedModalities.contains(.imageInput)
        var result: [[String: Any]] = []
        for msg in messages {
            let toolResults = msg.parts.compactMap { part -> (id: String, name: String, content: String, isError: Bool, imageData: Data?, imageMime: String?)? in
                if case .toolResult(let id, let name, let content, let isError, let imageData, let imageMime, _, _, _) = part {
                    return (id, name, content, isError, imageData, imageMime)
                }
                return nil
            }

            if !toolResults.isEmpty {
                for tr in toolResults {
                    result.append([
                        "role": "tool",
                        "tool_call_id": Self.capChatId(tr.id),
                        "content": tr.content,
                    ])
                    // Attach the image (if any) as a synthetic user message
                    // right after the tool reply. Skipped for non-vision
                    // models so we don't 400 on text-only endpoints.
                    if let data = tr.imageData, supportsImages {
                        let mime = tr.imageMime ?? "image/jpeg"
                        let base64 = data.base64EncodedString()
                        result.append([
                            "role": "user",
                            "content": [[
                                "type": "image_url",
                                "image_url": ["url": "data:\(mime);base64,\(base64)"],
                            ]] as [[String: Any]],
                        ])
                    }
                }
                let texts = msg.parts.compactMap { part -> String? in
                    if case .text(let t) = part, !t.isEmpty { return t }
                    return nil
                }
                if texts.count == 1 {
                    result.append(["role": "user", "content": texts[0]])
                } else if !texts.isEmpty {
                    result.append(["role": "user", "content": texts.map { ["type": "text", "text": $0] }])
                }
            } else {
                if msg.role == .assistant {
                    let hasEcho = msg.parts.contains { part in
                        switch part {
                        case .text(let s): return !s.isEmpty
                        case .toolUse, .imageData: return true
                        case .toolResult: return false
                        }
                    }
                    if !hasEcho { continue }
                }
                result.append(convertSingleMessageChatCompletions(
                    msg,
                    includeReasoning: includeReasoning,
                    injectReasoningPlaceholder: placeholderAllowed,
                    forbidReasoningField: forbidReasoningField
                ))
            }
        }
        return Self.sanitizeToolCallAdjacency(Self.globallyDedupeToolCallIds(result))
    }

    /// Cross-message defense-in-depth: rename any `tool_call_id` that collides with one already seen
    /// elsewhere in this request.
    static func globallyDedupeToolCallIds(_ messages: [[String: Any]]) -> [[String: Any]] {
        var seen: [String: Int] = [:]
        var renameForPendingResults: [String: String] = [:]
        var out: [[String: Any]] = []
        out.reserveCapacity(messages.count)
        var renamedCount = 0

        func renamedId(rawId: String, n: Int) -> String {
            let suffix = "-\(n)"
            let cap = maxChatCompletionsIdLength
            let baseRoom = max(0, cap - suffix.count)
            let base = rawId.count <= baseRoom ? rawId : String(rawId.prefix(baseRoom))
            return base + suffix
        }

        for msg in messages {
            let role = msg["role"] as? String
            if role == "assistant", var toolCalls = msg["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
                var newToolCalls: [[String: Any]] = []
                newToolCalls.reserveCapacity(toolCalls.count)
                for var call in toolCalls {
                    guard let rawId = call["id"] as? String else {
                        newToolCalls.append(call)
                        continue
                    }
                    let used = seen[rawId] ?? 0
                    let renamed: String
                    if used == 0 {
                        renamed = rawId
                        seen[rawId] = 1
                    } else {
                        let n = used + 1
                        renamed = renamedId(rawId: rawId, n: n)
                        seen[rawId] = n
                        renamedCount += 1
                    }
                    renameForPendingResults[rawId] = renamed
                    call["id"] = renamed
                    newToolCalls.append(call)
                }
                toolCalls = newToolCalls
                var newMsg = msg
                newMsg["tool_calls"] = toolCalls
                out.append(newMsg)
            } else if role == "tool", let rawId = msg["tool_call_id"] as? String {
                if let renamedId = renameForPendingResults[rawId], renamedId != rawId {
                    var newMsg = msg
                    newMsg["tool_call_id"] = renamedId
                    out.append(newMsg)
                } else {
                    out.append(msg)
                }
            } else {
                out.append(msg)
            }
        }

        if renamedCount > 0 {
            logger.warning("[dedupe-tool-call-id] renamed \(renamedCount) duplicate tool_call_id(s) across messages — likely DB-loaded history or cross-provider switch")
        }
        return out
    }

    /// OpenAI Chat Completions requires every `tool_calls` entry on an assistant message to be immediately
    /// followed by a matching `role:"tool"` reply for each `tool_call_id`.
    static func sanitizeToolCallAdjacency(_ messages: [[String: Any]]) -> [[String: Any]] {
        var pendingToolReplies: [String: [String: Any]] = [:]
        var body: [[String: Any]] = []
        body.reserveCapacity(messages.count)

        for msg in messages {
            if (msg["role"] as? String) == "tool", let id = msg["tool_call_id"] as? String {
                if pendingToolReplies[id] != nil {
                    logger.warning("[sanitize] duplicate role:tool entry for id=\(id) — keeping first")
                } else {
                    pendingToolReplies[id] = msg
                }
            } else {
                body.append(msg)
            }
        }

        var out: [[String: Any]] = []
        out.reserveCapacity(messages.count)
        for msg in body {
            out.append(msg)
            guard (msg["role"] as? String) == "assistant",
                  let toolCalls = msg["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty else {
                continue
            }
            for call in toolCalls {
                guard let id = call["id"] as? String else { continue }
                if let reply = pendingToolReplies.removeValue(forKey: id) {
                    out.append(reply)
                } else {
                    let toolName = (call["function"] as? [String: Any])?["name"] as? String ?? "unknown"
                    logger.warning("[sanitize] injecting placeholder tool reply for orphan tool_call id=\(id) name=\(toolName)")
                    out.append([
                        "role": "tool",
                        "tool_call_id": id,
                        "content": "Tool execution result is unavailable (history was truncated or interrupted).",
                    ])
                }
            }
        }

        if !pendingToolReplies.isEmpty {
            logger.warning("[sanitize] dropped \(pendingToolReplies.count) orphan role:tool entr(ies) with no matching assistant.tool_calls: \(pendingToolReplies.keys.sorted().joined(separator: ","))")
        }

        return out
    }

    func convertSingleMessageChatCompletions(
        _ msg: AgentMessage,
        includeReasoning: Bool = false,
        injectReasoningPlaceholder: Bool = false,
        forbidReasoningField: Bool = false
    ) -> [String: Any] {
        let role = msg.role == .user ? "user" : "assistant"
        var result: [String: Any] = ["role": role]

        if msg.role == .assistant, !forbidReasoningField {
            if let rc = msg.reasoningContent {
                if rc.hasPrefix(Self.encryptedReasoningMarker) {
                    result["reasoning_content"] = ""
                } else {
                    result["reasoning_content"] = rc
                }
            } else if includeReasoning, injectReasoningPlaceholder {
                result["reasoning_content"] = ""
            }
        }

        let toolUses = msg.parts.compactMap { part -> (String, String, [String: Any])? in
            if case .toolUse(let id, let name, let input, _) = part { return (id, name, input) }
            return nil
        }

        if !toolUses.isEmpty {
            var toolCalls: [[String: Any]] = []
            for (id, name, input) in toolUses {
                let argsJSON = (try? JSONSerialization.data(withJSONObject: input)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                toolCalls.append([
                    "id": Self.capChatId(id),
                    "type": "function",
                    "function": ["name": name, "arguments": argsJSON],
                ])
            }
            result["tool_calls"] = toolCalls
            let textParts = msg.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }
            if !textParts.isEmpty {
                result["content"] = textParts.joined()
            }
        } else {
            let supportsImages = model.capabilities.supportedModalities.contains(.imageInput)
            var contentParts: [[String: Any]] = []
            for part in msg.parts {
                switch part {
                case .text(let text):
                    contentParts.append(["type": "text", "text": text])
                case .imageData(let data, let mimeType, let linuxPath):
                    if supportsImages {
                        let base64 = data.base64EncodedString()
                        contentParts.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(mimeType);base64,\(base64)"],
                        ])
                        if let note = VisionGroupResolver.visionImagePathNote(linuxPath: linuxPath) {
                            contentParts.append(["type": "text", "text": note])
                        }
                    } else {
                        contentParts.append(["type": "text", "text": VisionGroupResolver.attachmentPlaceholder(linuxPath: linuxPath)])
                    }
                default:
                    break
                }
            }
            if contentParts.count == 1, let text = contentParts.first?["text"] as? String {
                result["content"] = text
            } else if !contentParts.isEmpty {
                result["content"] = contentParts
            }
        }

        return result
    }
}
