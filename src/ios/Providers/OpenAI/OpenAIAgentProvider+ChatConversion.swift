import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - DashScope Cache Control

    /// Inject `cache_control: {"type": "ephemeral"}` breakpoints for DashScope Qwen models.
    /// Breakpoints (up to 4 total per DashScope API):
    ///   1. system prompt — handled at call site (content-block array format)
    ///   2. tools[last]
    ///   3. messages[N-2 user] — penultimate user message
    ///   4. messages[N-1 user] — last user message
    static func injectDashScopeCacheControl(
        messages: inout [[String: Any]],
        tools: inout [[String: Any]]
    ) {
        let cacheControl: [String: String] = ["type": "ephemeral"]

        // Inject on last tool definition
        if !tools.isEmpty {
            var lastTool = tools[tools.count - 1]
            if var fn = lastTool["function"] as? [String: Any] {
                fn["cache_control"] = cacheControl
                lastTool["function"] = fn
            }
            tools[tools.count - 1] = lastTool
        }

        // Inject on last 2 user messages (scanning backwards)
        var injected = 0
        for i in stride(from: messages.count - 1, through: 0, by: -1) {
            guard injected < 2 else { break }
            guard let role = messages[i]["role"] as? String, role == "user" else { continue }

            // Convert content to array format if it's a plain string
            if let text = messages[i]["content"] as? String {
                messages[i]["content"] = [
                    ["type": "text", "text": text, "cache_control": cacheControl],
                ] as [[String: Any]]
            } else if var parts = messages[i]["content"] as? [[String: Any]], !parts.isEmpty {
                // Attach cache_control to the last content block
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

            // Check if this is a tool_result message
            let toolResults = msg.parts.compactMap { part -> (String, String, Bool)? in
                if case .toolResult(let id, _, let content, let isError, _, _, _, _, _) = part {
                    return (id, content, isError)
                }
                return nil
            }

            if !toolResults.isEmpty {
                // Tool result messages use role "tool" in Chat Completions
                var toolMessages: [[String: Any]] = []
                for (id, content, _) in toolResults {
                    toolMessages.append([
                        "role": "tool",
                        "tool_call_id": Self.capChatId(id),
                        "content": content,
                    ])
                }
                // Return first tool message; remaining will need separate entries
                // For simplicity, concatenate results into one
                // Actually for Chat Completions, each tool result is a separate message
                // We'll handle this in the flattening below
                return toolMessages.first ?? ["role": "tool", "content": ""]
            }

            // Check for tool_use parts (assistant message with function calls)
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

                // Also include any text parts
                let textParts = msg.parts.compactMap { part -> String? in
                    if case .text(let t) = part { return t }
                    return nil
                }
                if !textParts.isEmpty {
                    result["content"] = textParts.joined()
                }
            } else {
                // Pure text or mixed content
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
                            // [T-ios-image-path-metadata] Where the visible
                            // image lives, so file-level follow-ups are
                            // possible. The note says it is the SAME image
                            // shown above, not another one.
                            if let note = VisionGroupResolver.visionImagePathNote(linuxPath: linuxPath) {
                                contentParts.append(["type": "text", "text": note])
                            }
                        } else {
                            // [T-ios-vision-group-t264 #182] Points the model at
                            // read_image (with the real path) when a Vision Group
                            // is configured; unchanged wording otherwise.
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
    ///
    /// Gate for echoing captured `reasoning_content`:
    ///
    ///   echo = (thinkingLevel on  OR  model always reasons)  AND  model may reason
    ///
    /// - `thinkingLevel.isEnabled` — user intent for *this* request. When the
    ///   user has thinking off, we never echo. This is the cross-provider /
    ///   cross-session guard (commit 37b2bdd): `AgentMessage.reasoningContent`
    ///   persists in the DB and can come from a prior Claude thinking turn, a
    ///   Codex Responses turn, or DeepSeek-when-thinking-was-on. Leaking it
    ///   into a later non-reasoning request gets rejected by strict
    ///   OpenAI-compatible servers ("Extra inputs are not permitted") and by
    ///   DeepSeek when thinking is explicitly disabled.
    /// - `modelAlwaysReasons` — forced-reasoning models (OpenRouter DeepSeek
    ///   R1, Kimi K2.5, etc.) always produce reasoning and require the field
    ///   echoed even when the UI shows the toggle off.
    /// - `modelMayReason` — a veto: only clamp to `false` when we actively
    ///   know the model rejects reasoning (catalog says `false`). `nil` =
    ///   unknown stays permissive so DeepSeek V4 fetched from `/v1/models`
    ///   (no capability metadata) still works.
    func flattenChatCompletionsMessages(_ messages: [AgentMessage], thinkingLevel: ThinkingLevel = .off) -> [[String: Any]] {
        let modelAlwaysReasons = model.supportsReasoning == true
        let modelMayReason     = model.supportsReasoning ?? true
        let includeReasoning   = (thinkingLevel.isEnabled || modelAlwaysReasons) && modelMayReason
        // [T-ios-mistral-reasoning-422] Mistral message-level validation is
        // strict (AssistantMessage additionalProperties:false) — the
        // reasoning_content field may NEVER be sent there, regardless of
        // thinking level or where the history came from. Same detection the
        // thinking-param skip already uses (provider.isMistral, base URL
        // contains mistral.ai).
        // [T-ios-cerebras-reasoning-400] Cerebras (Psyche#361) has the same
        // closed assistant schema: echoing a captured reasoning_content answers
        // `400 … property 'messages.N.assistant.reasoning_content' is
        // unsupported`, so turn 1 works and turn 2 onwards always fails.
        //
        // Deliberately gated on the ENDPOINT, not on thinking level or model:
        // the injection below is intentionally independent of `includeReasoning`
        // (Mimo V2.5 400s when the field is ABSENT — see the note there), so
        // this suppression is the only correct lever, and it must stay narrow
        // enough that Mimo / DeepSeek keep receiving the field.
        let forbidReasoningField = provider.isMistral || provider.isCerebras
        // Placeholder is a subset of the echo path. Two triggers:
        //  1. forced-reasoning model with thinking enabled (legacy: tool-call turns
        //     where reasoning wasn't captured),
        //  2. model uses an interleaved reasoning field (DeepSeek V4, Kimi, GLM…)
        //     and current request includes reasoning — the server rejects history
        //     where any assistant turn lacks reasoning_content.
        // Note: OpenAI o-series satisfies (1) but its API ignores unknown
        // message-level `reasoning_content` fields, so injection is harmless there.
        let placeholderAllowed = includeReasoning &&
            (modelAlwaysReasons || model.interleavedReasoningField != nil)

        let supportsImages = model.capabilities.supportedModalities.contains(.imageInput)
        var result: [[String: Any]] = []
        for msg in messages {
            // Destructure WITH imageData so vision-capable models can see images
            // produced by read_image / browser_use. OpenAI Chat Completions
            // protocol does NOT allow image_url inside role:"tool" messages, so
            // we emit the tool result as a text-only "tool" message and then
            // append a synthetic role:"user" message carrying the image_url
            // right after it. The synthetic user is transient — it only lives
            // in the outbound HTTP body; agentHistory / ChatStore / UI still
            // see the original .toolResult(.., imageData) untouched.
            // [T-openai-tool-result-image]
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
                // [T-404-summary-after-tool-results] Text that shares a message
                // with tool results (the compaction summary after the anchor,
                // a reminder) used to be dropped here: only role:tool entries
                // were emitted. Send it as a user message after the replies -
                // sanitizeToolCallAdjacency still moves every role:tool entry
                // directly under its tool_calls, so this lands after them.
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
                // Defensive: drop assistant messages that carry no echoable
                // content (no text, no tool_use). Such rows can land in DB if a
                // stream was aborted mid-flight; sending them as-is triggers
                // `400 content or tool_calls must be set` on DeepSeek/OpenAI-compat.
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

    /// Cross-message defense-in-depth: rename any `tool_call_id` that
    /// collides with one already seen elsewhere in this request. The
    /// stream-time dedupe (9421990) handles same-turn collisions, but
    /// historical messages reloaded from the DB — or messages produced by
    /// a different provider before the user switched — bypass that pass.
    /// DeepSeek (and several OpenAI-compat gateways) reject the assembled
    /// request with `Duplicate value for tool_call_id ... in message[N]`
    /// whenever any id repeats across the full `messages` array, not just
    /// within a single assistant turn.
    ///
    /// We walk messages in order, collect every id used (in assistant
    /// `tool_calls.id` *and* in role:"tool" `tool_call_id`), and on
    /// collision rename to `{id}-{N}` with N starting at 2. Both ends of
    /// each tool_use ↔ tool_result pair are rewritten in lockstep so the
    /// adjacency invariant downstream still holds — collisions across
    /// pair-boundaries map to a fresh unique id for the *second* pair,
    /// keeping the first pair's id intact.
    ///
    /// Identity stays stable: we never drop tool_calls or tool replies,
    /// only rename ids. The model never sees these renamed ids — they're
    /// pure client→server transport tokens.
    static func globallyDedupeToolCallIds(_ messages: [[String: Any]]) -> [[String: Any]] {
        // Two-pass: first walk to build a per-id rename plan that
        // matches each role:"tool" reply to its preceding assistant
        // `tool_calls` entry. Single linear scan works because OpenAI
        // Chat Completions requires every role:"tool" to follow its
        // claiming assistant tool_calls (sanitizeToolCallAdjacency
        // already enforces this just below).
        var seen: [String: Int] = [:]                 // raw id → max suffix issued
        var renameForPendingResults: [String: String] = [:] // raw id → renamed id, queued for the next role:"tool" with that id
        var out: [[String: Any]] = []
        out.reserveCapacity(messages.count)
        var renamedCount = 0

        // Build a `{trimmedBase}-{N}` id that still fits within the Chat
        // Completions id length cap. capChatId() has already trimmed raw
        // ids to 40 chars upstream, so a naive `"\(raw)-\(n)"` could
        // overflow. Trim the base just enough to leave room for the
        // suffix.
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
                    // Queue the rename so the *next* role:"tool" entry
                    // that claims this rawId picks up the same renamed
                    // id. Stash the latest rename for each raw id so
                    // pairs across tool loop iterations stay paired.
                    renameForPendingResults[rawId] = renamed
                    call["id"] = renamed
                    newToolCalls.append(call)
                }
                toolCalls = newToolCalls
                var newMsg = msg
                newMsg["tool_calls"] = toolCalls
                out.append(newMsg)
            } else if role == "tool", let rawId = msg["tool_call_id"] as? String {
                // Pick up the most recently issued rename for this raw id
                // (the matching assistant tool_calls came before us in
                // the array thanks to sanitizeToolCallAdjacency ordering;
                // here we only get called pre-sanitize, but downstream
                // adjacency repair will still pair on the renamed id
                // because both sides are now consistent).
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

    /// OpenAI Chat Completions requires every `tool_calls` entry on an assistant
    /// message to be immediately followed by a matching `role:"tool"` reply for
    /// each `tool_call_id`. The agent layer pairs tool_use/tool_result by id but
    /// doesn't enforce ordering, so cross-provider history (Anthropic/Gemini →
    /// OpenAI-compat fallback) or queued user prompts inserted mid-turn can leave
    /// the flattened array with a tool_calls block whose tool replies appear
    /// later — DeepSeek/OpenAI reject it with 400 "insufficient tool messages
    /// following tool_calls message".
    ///
    /// Two-pass repair: (1) collect every role:tool entry by id (skipping it
    /// from the body), (2) re-emit, splicing the matching tool replies right
    /// after each assistant.tool_calls and injecting error placeholders for any
    /// still missing. Replies that no assistant turn claims are dropped.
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

        // Reasoning-content echo. Split into two independent paths so a
        // captured value always round-trips even when the *current*
        // request has thinking turned off (matches 9d957faa's stated
        // intent: "presence is the trigger"). The placeholder-injection
        // path remains gated by includeReasoning because that one synth-
        // esizes a field that didn't actually exist on the original
        // streaming turn (T-mimo-reasoning-echo-34671).
        //
        // Why this matters for Mimo V2.5: Mimo's API rejects multi-turn
        // requests with 400 "Param Incorrect" when an assistant turn
        // carries tool_calls but no reasoning_content. For users who
        // configure Mimo via the generic OpenAI-compat provider:
        //   - model.supportsReasoning == nil → modelAlwaysReasons=false
        //   - UI default thinkingLevel == .off
        //   - → includeReasoning = false
        //   - → previously the gate dropped the captured rc → 400
        //
        // [T-ios-mistral-reasoning-422] …and why the OPPOSITE holds for
        // Mistral (issue Psyche#87): Mistral's OpenAPI declares
        // AssistantMessage with `additionalProperties: false` (only
        // role/content/tool_calls/prefix) — `reasoning_content` is
        // categorically forbidden and 422s the whole request the moment a
        // history turn carries one (e.g. after switching a conversation
        // from a reasoning model to a Mistral model). Their native
        // reasoning representation is content ThinkChunks, not this field,
        // so `forbidReasoningField` suppresses BOTH echo paths entirely.
        if msg.role == .assistant, !forbidReasoningField {
            if let rc = msg.reasoningContent {
                // The Responses-API encrypted-reasoning summary ("Reasoning: N
                // tokens (encrypted)") is a UI-only string that has no value as
                // history input — Codex ignores it and non-Codex providers
                // (DeepSeek / Kimi / GLM / QwQ) will in-context-learn it and
                // start echoing it back as their own reasoning. Strip it down
                // to "" for those providers; the empty value still satisfies
                // the field-presence requirement.
                if rc.hasPrefix(Self.encryptedReasoningMarker) {
                    result["reasoning_content"] = ""
                } else {
                    // Round-trip exactly what the model emitted — including empty
                    // strings. DeepSeek V4 emits `reasoning_content: ""` for non-
                    // thinking turns and accepts the same shape on input. A real
                    // empty value is preferable to a fabricated marker, which the
                    // model would otherwise learn to imitate across turns.
                    result["reasoning_content"] = rc
                }
            } else if includeReasoning, injectReasoningPlaceholder {
                // No reasoning was captured for this turn (e.g. a prior assistant
                // turn produced before thinking was enabled, or a fallback to a
                // non-thinking model). Servers like DeepSeek V4 still require the
                // field to be present once thinking is on — send an empty string
                // rather than a synthetic marker, since fabricated text trains
                // the model to mimic that style. Gated on includeReasoning so we
                // only synthesize a field the user actually opted into.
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
                        // [T-ios-image-path-metadata] Where the visible
                        // image lives, so file-level follow-ups are
                        // possible. The note says it is the SAME image
                        // shown above, not another one.
                        if let note = VisionGroupResolver.visionImagePathNote(linuxPath: linuxPath) {
                            contentParts.append(["type": "text", "text": note])
                        }
                    } else {
                        // [T-ios-vision-group-t264 #182] See the sibling site in
                        // convertMessagesChatCompletions.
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
