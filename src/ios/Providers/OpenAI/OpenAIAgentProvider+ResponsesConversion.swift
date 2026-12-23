import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - Responses API Message Conversion

    // Internal rather than private ONLY so ToolResultImageWireTests can pin the
    // tool-result image contract directly. See [T-openai-tool-result-image].
    func convertMessagesResponsesAPI(_ messages: [AgentMessage]) -> [[String: Any]] {
        var result: [[String: Any]] = []

        // [T-openai-tool-result-image] Tool-result images are carried by a
        // synthetic role:"user" input_image item, because function_call_output
        // items cannot hold pixels. Those carriers must NOT be emitted inline,
        // immediately after the output they belong to: with PARALLEL tool calls
        // (three results, an image on the second) that splits the run of
        // function_call_output items —
        //   output(call_01), output(call_02), user(input_image), output(call_03)
        // — and a strict Responses-compatible relay rejects the split run the
        // same way DeepSeek rejects it on Chat Completions ("No tool output
        // found for tool call call_…", Android 030d059cb). Chat Completions only
        // survives the identical inline emission because
        // `sanitizeToolCallAdjacency` runs afterwards and pulls every tool reply
        // back next to its tool_calls; the Responses path has no such pass.
        //
        // So carriers are BUFFERED while a run of function_call_output items is
        // being emitted and flushed once the run closes — at the first non-output
        // item, at the end of the message, and at the end of the conversion.
        // Buffer order is emission order, so two images among three results
        // still arrive in tool-result order. With a single tool result (or none)
        // the flush happens immediately after the one output, i.e. the wire bytes
        // are unchanged from the inline form.
        var pendingImageCarriers: [[String: Any]] = []
        func flushImageCarriers() {
            guard !pendingImageCarriers.isEmpty else { return }
            result.append(contentsOf: pendingImageCarriers)
            pendingImageCarriers.removeAll()
        }

        for msg in messages {
            /// [T-responses-reasoning-inherit issue #368] Whether this assistant
            /// turn already put a reasoning item on the wire. Drives the
            /// placeholder below, which only fires for a turn that carries tool
            /// calls and has nothing to replay.
            var emittedReasoningForTurn = false
            // Replay native reasoning items at the head of this assistant turn.
            // Order matters: Responses API rejects reasoning items that appear
            // after function_call items belonging to the same turn. Cross-model
            // and cross-family payloads are stripped — encrypted_content is
            // model-specific and meaningless (often 400-inducing) elsewhere.
            if msg.role == .assistant,
               let echo = msg.reasoningEcho,
               echo.providerKind == Self.responsesAPIProviderKind {
                // [T-responses-reasoning-inherit issue #368] Replay the blob only
                // to the upstream that minted it; otherwise keep the item but drop
                // the payload. Dropping the whole HEAD was the bug: the turn's
                // `function_call` items are emitted regardless, and a validating
                // relay answers
                //   400 The `reasoning_text` in the thinking mode must be passed
                //       back to the API.
                // when it sees a function_call with no reasoning ahead of it.
                //
                // `upstreamIdentity == nil` is history from before this field
                // existed: fall back to the old model-id test so behaviour is
                // unchanged for it rather than newly permissive.
                let sameUpstream: Bool = {
                    if let recorded = echo.upstreamIdentity {
                        return recorded == self.reasoningUpstreamIdentity
                    }
                    return echo.modelId == self.model.id
                }()
                for item in echo.items {
                    if case .openaiReasoning(let id, let encrypted, let summary) = item {
                        // `summary` is a required field on input reasoning items
                        // even when empty (server returns
                        //   400 Missing required parameter: 'input[N].summary'
                        // otherwise). Always emit an array — populated when we
                        // captured summary text, empty otherwise.
                        var entry: [String: Any] = [
                            "type": "reasoning",
                            "id": id,
                            "summary": summary.map { ["type": "summary_text", "text": $0] },
                        ]
                        if sameUpstream, let encrypted, !encrypted.isEmpty {
                            entry["encrypted_content"] = encrypted
                        }
                        flushImageCarriers()
                        result.append(entry)
                        emittedReasoningForTurn = true
                    }
                }
            }

            // [T-responses-reasoning-fallback issue #368,
            //  T-responses-no-synthetic-item-id] Placeholder head for a
            // tool-calling assistant turn we have no reasoning for at all.
            //
            // The echo does not always survive (see ReasoningEcho): a turn can
            // reach here with `reasoningEcho == nil` while its `function_call`
            // items survive, and a relay that validates passback answers
            //   400 The `reasoning_text` in the thinking mode must be passed
            //       back to the API.
            // to a `function_call` with no reasoning ahead of it.
            //
            // CRITICAL — this item carries NO `id`. It used to synthesize one
            // (`rs_syn_<call_id>`), which made every request from an affected
            // session fail with
            //   404 Item with id 'rs_syn_…' not found. Items are not persisted
            //       when `store` is set to false.
            // because `rs_…` is not a local label: it is a SERVER-OWNED resource
            // key, and we send `store: false`, so an id the server never minted
            // can only be a dangling reference. (`function_call.id` tolerates the
            // same trick — `fc_syn_` below — only because it is a per-request
            // label whose real pairing key is `call_id`.)
            //
            // Measured against the live endpoint (gpt-5.6-sol, store:false),
            // replaying this exact history shape:
            //   • synthetic `rs_syn_…` id      → 404   (the reported failure)
            //   • well-formed but foreign id   → 404   (so no id is "safe")
            //   • NO id, `summary: []`         → 200   ← what we send
            //   • no reasoning item at all     → 200
            // An id-less item asserts "here is reasoning submitted with this
            // request", not "look up this stored item", which is exactly true
            // and is what keeps both the strict relay and the official endpoint
            // happy without either side having to be identified.
            //
            // `summary` stays required even with no id (omitting it measured
            // 400 Missing required parameter: 'input[N].summary'), and
            // `encrypted_content` is still never fabricated — there is nothing
            // to decrypt and a made-up blob is what a strict endpoint rejects.
            if msg.role == .assistant, !emittedReasoningForTurn,
               msg.parts.contains(where: { if case .toolUse = $0 { return true }; return false }) {
                flushImageCarriers()
                result.append([
                    "type": "reasoning",
                    "summary": [] as [[String: Any]],
                ])
                logger.info("emitted id-less reasoning head for tool turn (no echo available)")
            }
            for part in msg.parts {
                switch part {
                case .text(let text):
                    let role = msg.role == .user ? "user" : "assistant"
                    flushImageCarriers()
                    result.append(["role": role, "content": text])

                case .toolUse(let id, let name, let input, _):
                    let argsStr = (try? JSONSerialization.data(withJSONObject: input)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    let (callId, fcId) = Self.splitResponsesAPIIds(id)
                    let safeCallId = Self.capResponsesId(callId)
                    var entry: [String: Any] = [
                        "type": "function_call",
                        "call_id": safeCallId,
                        "name": name,
                        "arguments": argsStr,
                    ]
                    // Responses API requires `function_call.id` to begin with
                    // `fc_`. gpt-5.5 enforces the prefix strictly and returns
                    // 400 Invalid 'input[N].id': 'item_xxx'. Expected an ID
                    // that begins with 'fc' when given anything else. History
                    // may carry non-`fc_` item ids from model switches, proxy /
                    // Responses-compatible forward layers, or earlier turns;
                    // the `call_id` itself remains valid because it is how
                    // `function_call_output` links back. Sanitize: reuse the
                    // captured fcId only when it has the `fc_` prefix,
                    // otherwise synthesize a deterministic `fc_syn_` id from
                    // the call_id so the API accepts the replay.
                    let safeFcId = fcId.map { Self.capResponsesId($0) }
                    if let safeFcId, safeFcId.hasPrefix("fc_") {
                        entry["id"] = safeFcId
                    } else {
                        if let safeFcId {
                            logger.info("sanitizing non-fc_ function_call id in replay: '\(safeFcId.prefix(40))' → fc_syn_…")
                        }
                        entry["id"] = "fc_syn_\(safeCallId.suffix(24))"
                    }
                    flushImageCarriers()
                    result.append(entry)

                case .toolResult(let id, _, let content, _, let imageData, let imageMime, _, _, _):
                    let (callId, _) = Self.splitResponsesAPIIds(id)
                    result.append([
                        "type": "function_call_output",
                        "call_id": Self.capResponsesId(callId),
                        "output": content,
                    ])
                    // Same trick as Chat Completions: Responses API's
                    // function_call_output items don't carry images either,
                    // so attach any tool-emitted image as a synthetic
                    // role:"user" item with input_image. Gated on vision
                    // support so we don't poison text-only o-mini variants.
                    // [T-openai-tool-result-image]
                    //
                    // BUFFERED rather than appended here: see
                    // `pendingImageCarriers` at the top of this function —
                    // emitting it inline would split the function_call_output run
                    // whenever several tool calls ran in parallel.
                    if let data = imageData,
                       model.capabilities.supportedModalities.contains(.imageInput) {
                        let mime = imageMime ?? "image/jpeg"
                        let base64 = data.base64EncodedString()
                        pendingImageCarriers.append([
                            "role": "user",
                            "content": [
                                ["type": "input_image", "image_url": "data:\(mime);base64,\(base64)"],
                            ],
                        ])
                    }

                case .imageData(let data, let mimeType, let linuxPath):
                    flushImageCarriers()
                    if model.capabilities.supportedModalities.contains(.imageInput) {
                        let base64 = data.base64EncodedString()
                        // [T-ios-image-path-metadata] Pixels plus the path they
                        // came from, in ONE item so the note cannot be read as a
                        // separate image. Responses uses input_text/input_image
                        // rather than text/image_url.
                        var content: [[String: Any]] = [
                            ["type": "input_image", "image_url": "data:\(mimeType);base64,\(base64)"],
                        ]
                        if let note = VisionModelResolver.visionImagePathNote(linuxPath: linuxPath) {
                            content.append(["type": "input_text", "text": note])
                        }
                        result.append([
                            "role": msg.role == .user ? "user" : "assistant",
                            "content": content,
                        ])
                    }
                }
            }
            // The run closes at the message boundary too: a tool-result message
            // whose LAST part carried the image has nothing following it inside
            // the loop, and the next message starts a new turn.
            flushImageCarriers()
        }
        // Belt and braces — a trailing tool-result message is the common case, so
        // its carriers are flushed by the loop above; this covers any future
        // early-exit path that skips it.
        flushImageCarriers()
        return Self.sanitizeResponsesToolPairing(result, logger: logger)
    }

    /// [T-responses-orphan-tool-output] Last gate before a Responses request
    /// goes out: every `function_call_output` must have a `function_call` with
    /// the same `call_id` EARLIER in the array, and vice versa.
    ///
    /// Field report (2026-09): the upstream answered
    ///     No tool call found for function call output with call_id call_… .
    ///     (invalid_request_error)
    /// and, because the request array is rebuilt deterministically, it repeated
    /// on every retry and every fallback model until the session was cleared.
    ///
    /// Chat Completions has had `sanitizeToolCallAdjacency` for exactly this
    /// since forever; the Responses builder had NO pairing pass at all — a gap
    /// this file's own comment noted ("the Responses path has no such pass")
    /// without closing it. `function_call_output` was emitted unconditionally,
    /// so every upstream mechanism that can strand a tool result reached the
    /// wire unchecked.
    ///
    /// `AIChatViewModel.dropOrphanedToolParts` repairs the history one layer up
    /// and catches most of this, but it cannot be the only defence:
    ///
    ///   * it compares `AgentMessage` ids, while the wire ids are those ids
    ///     split on "|" and capped — a different equality (now aligned, see
    ///     [T-responses-tool-id-normalize], but the layers can drift again);
    ///   * several orphan sources bypass it entirely — `ChatStore.pruneOldMessages`
    ///     deletes rows with no pairing awareness, and iCloud merges message
    ///     records one at a time, so an assistant row can be skipped while its
    ///     tool-result sibling lands.
    ///
    /// Repair mirrors the Chat Completions pass:
    ///   * orphaned `function_call_output` → DROP. Its call is gone and nothing
    ///     can reconstruct it.
    ///   * orphaned `function_call` → synthesize an error output rather than
    ///     deleting the call, which would silently discard the assistant's own
    ///     turn. The trailing run is EXEMPT: a request ending on a
    ///     `function_call` is exactly what the API expects mid-round, and
    ///     fabricating a failure there would tell the model a tool it is about
    ///     to run has already failed.
    ///
    /// Ordering is preserved. This deliberately does NOT re-splice items the
    /// way the Chat Completions pass does: the Responses builder already emits
    /// reasoning → function_call → function_call_output in the required order,
    /// and the buffered image carriers ([T-openai-tool-result-image]) depend on
    /// the output run staying contiguous. Moving items here would break that
    /// invariant to fix a problem this path does not have.
    static func sanitizeResponsesToolPairing(_ items: [[String: Any]],
                                             logger: AppLogger) -> [[String: Any]] {
        func callId(_ item: [String: Any], _ type: String) -> String? {
            guard (item["type"] as? String) == type else { return nil }
            return item["call_id"] as? String
        }

        var callIds: Set<String> = []
        var answeredIds: Set<String> = []
        // [T-responses-dedupe-tool-output] A call_id answered more than once
        // (a duplicate tool-result row left by a retry / resume / sync merge)
        // is sent with every copy, which the API can reject as a whole. Keep
        // the FIRST output, like the Chat Completions sanitizer does.
        var duplicateOutputs = 0
        for item in items {
            if let id = callId(item, "function_call") { callIds.insert(id) }
            if let id = callId(item, "function_call_output") {
                if !answeredIds.insert(id).inserted { duplicateOutputs += 1 }
            }
        }

        // Trailing calls are legitimately unanswered — the loop is between
        // "model asked" and "results appended". Walk back over the final run of
        // function_call items (plus the reasoning head that precedes them) and
        // exempt those ids.
        var trailingCallIds: Set<String> = []
        for item in items.reversed() {
            let type = item["type"] as? String
            if type == "function_call" {
                if let id = item["call_id"] as? String { trailingCallIds.insert(id) }
                continue
            }
            if type == "reasoning" { continue }
            break
        }

        let orphanedOutputs = answeredIds.subtracting(callIds)
        let unansweredCalls = callIds.subtracting(answeredIds).subtracting(trailingCallIds)
        guard !orphanedOutputs.isEmpty || !unansweredCalls.isEmpty || duplicateOutputs > 0 else { return items }

        logger.warning("[sanitize-responses] orphan tool items in OUTGOING request — repairing. duplicateOutputs=\(duplicateOutputs) orphanedOutputs=\(orphanedOutputs.count) [\(orphanedOutputs.sorted().prefix(3).joined(separator: ","))] unansweredCalls=\(unansweredCalls.count) [\(unansweredCalls.sorted().prefix(3).joined(separator: ","))] itemCount=\(items.count)")

        var out: [[String: Any]] = []
        out.reserveCapacity(items.count)
        // Placeholders are emitted once the RUN of function_call items closes,
        // never inline after the individual call. With parallel tool calls the
        // API expects
        //     function_call ×N, function_call_output ×N
        // and splitting that with an output in the middle is the same wire
        // defect [T-openai-tool-result-image] buffers image carriers to avoid.
        var pendingPlaceholders: [[String: Any]] = []
        func flushPlaceholders() {
            guard !pendingPlaceholders.isEmpty else { return }
            out.append(contentsOf: pendingPlaceholders)
            pendingPlaceholders.removeAll()
        }

        var emittedOutputIds: Set<String> = []
        for item in items {
            if let id = callId(item, "function_call_output"), orphanedOutputs.contains(id) {
                continue
            }
            if let id = callId(item, "function_call_output"), !emittedOutputIds.insert(id).inserted {
                logger.warning("[sanitize-responses] dropping duplicate function_call_output call_id=\(id)")
                continue
            }
            // A real output for this turn closes the call run just as well as a
            // placeholder does, so the placeholders must land BEFORE it to keep
            // every output for the turn in one contiguous block.
            if (item["type"] as? String) != "function_call" { flushPlaceholders() }
            out.append(item)
            if let id = callId(item, "function_call"), unansweredCalls.contains(id) {
                let name = (item["name"] as? String) ?? "unknown"
                logger.warning("[sanitize-responses] injecting placeholder output for orphan function_call id=\(id) name=\(name)")
                pendingPlaceholders.append([
                    "type": "function_call_output",
                    "call_id": id,
                    "output": "Tool execution result is unavailable (history was truncated or interrupted).",
                ])
            }
        }
        flushPlaceholders()
        return out
    }
}
