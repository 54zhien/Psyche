import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - Responses API Message Conversion

    func convertMessagesResponsesAPI(_ messages: [AgentMessage]) -> [[String: Any]] {
        var result: [[String: Any]] = []

        var pendingImageCarriers: [[String: Any]] = []
        func flushImageCarriers() {
            guard !pendingImageCarriers.isEmpty else { return }
            result.append(contentsOf: pendingImageCarriers)
            pendingImageCarriers.removeAll()
        }

        for msg in messages {
            /// turn already put a reasoning item on the wire.
            var emittedReasoningForTurn = false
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
                        var content: [[String: Any]] = [
                            ["type": "input_image", "image_url": "data:\(mimeType);base64,\(base64)"],
                        ]
                        if let note = VisionGroupResolver.visionImagePathNote(linuxPath: linuxPath) {
                            content.append(["type": "input_text", "text": note])
                        }
                        result.append([
                            "role": msg.role == .user ? "user" : "assistant",
                            "content": content,
                        ])
                    }
                }
            }
            flushImageCarriers()
        }
        flushImageCarriers()
        return Self.sanitizeResponsesToolPairing(result, logger: logger)
    }

    /// Last gate before a Responses request goes out: every `function_call_output` must have a
    /// `function_call` with the same `call_id` EARLIER in the array, and vice versa.
    static func sanitizeResponsesToolPairing(_ items: [[String: Any]],
                                             logger: AppLogger) -> [[String: Any]] {
        func callId(_ item: [String: Any], _ type: String) -> String? {
            guard (item["type"] as? String) == type else { return nil }
            return item["call_id"] as? String
        }

        var callIds: Set<String> = []
        var answeredIds: Set<String> = []
        var duplicateOutputs = 0
        for item in items {
            if let id = callId(item, "function_call") { callIds.insert(id) }
            if let id = callId(item, "function_call_output") {
                if !answeredIds.insert(id).inserted { duplicateOutputs += 1 }
            }
        }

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
