import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - Responses API (OAuth/Codex mode)

    func streamResponsesAPI(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel = .off
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let inputMessages = convertMessagesResponsesAPI(messages)
        let responsesTools = convertToolsResponsesAPI(tools)

        let isCodexOAuth = !provider.forceResponsesAPI && provider.isOAuth && provider.customBaseURL == nil

        var body: [String: Any] = [
            "model": model.id,
            "stream": true,
            "store": false,
            "parallel_tool_calls": true,
            "input": inputMessages,
        ]
        // Stable per-conversation key so the Responses API can hit prompt cache
        // across turns. Codex CLI sets this to its conversation_id; we don't have
        // one at this layer, so we derive a stable hash from the first user
        // message's text, which is prepended every turn of the same chat.
        // Required for custom/third-party endpoints (e.g. sub2api) that do not
        // synthesize a fallback key server-side — see Wei-Shaw/sub2api#1134.
        //
        // [T-ios-prompt-cache-key-400] Now gated. Unlike the chat path this one
        // deliberately KEEPS the key for `forceResponsesAPI` relays: that flag
        // is an explicit "this base speaks the Responses API" opt-in, sub2api is
        // the documented reason the field was added here, and those relays need
        // it because they synthesize no server-side fallback. What is excluded
        // is the un-opted-in custom base — the case that produced the 400.
        if Self.shouldSendPromptCacheKey(for: provider) {
            body["prompt_cache_key"] = Self.derivePromptCacheKey(from: messages)
        }
        // Thinking level → Responses API `reasoning.effort`.
        // Applies to every Responses flavor (Codex OAuth + forceResponsesAPI +
        // custom-base). Previously only Codex honored the user's level, so
        // Responses-API provider types silently ignored thinking settings.
        var reasoningRequested = false
        // [T-ios-mistral-reasoning-422] Mistral rejects the reasoning request
        // parameter outright (`422 extra_forbidden body.reasoning`, Psyche#87),
        // and its ChatCompletionRequest-era guard only ever covered the Chat
        // Completions path (the `if !provider.isMistral` around
        // injectThinkingParams). This builder is a SECOND, independent injection
        // site: a Mistral instance with useResponsesAPI enabled reached it
        // ungated and put `reasoning` back on the wire. Suppress the whole block
        // — for Mistral the answer to "should any thinking field be sent" is
        // NEVER, on every request path.
        if provider.isMistral {
            // No reasoning key, and reasoningRequested stays false so the
            // encrypted-reasoning include below is skipped too.
        } else if thinkingLevel.isEnabled, let effort = Self.reasoningEffort(for: model, level: thinkingLevel) {
            // `summary: "auto"` opts in to streaming the human-readable
            // reasoning summary (delivered as `response.reasoning_summary_text.delta`
            // SSE events). Without it the Responses API only returns
            // `encrypted_content`, so the UI has nothing to show except a
            // token count. Safe to send to every Responses-flavor endpoint:
            // OpenAI ignores unknown variants and falls back to "auto"-equiv.
            body["reasoning"] = ["effort": effort, "summary": "auto"]
            reasoningRequested = true
        } else if isCodexOAuth {
            // Codex requires a `reasoning` object on every request — fall back
            // to "low" when the user has thinking off.
            body["reasoning"] = ["effort": "low", "summary": "auto"]
            reasoningRequested = true
        } else if model.supportsReasoning ?? false,
                  let offEffort = Self.explicitOffEffort(for: provider, model: model, level: thinkingLevel) {
            // [T-thinking-off-explicit] Thinking OFF on a reasoning-capable
            // model: send the explicit off tier instead of omitting the
            // `reasoning` key — omission lets the vendor default kick in.
            // Same ALLOWLIST as the Chat path (official OpenAI → "none",
            // Volcano Ark → "minimal"); vendors with undocumented off
            // semantics keep the historical omission. No summary/include:
            // nothing should stream back.
            body["reasoning"] = ["effort": offEffort]
        }
        // Request the encrypted reasoning payload whenever reasoning is
        // requested. The `encrypted_content` is opaque + model-specific; we
        // capture it on each turn and echo back to the SAME model id on
        // subsequent requests (see ReasoningEcho + convertMessagesResponsesAPI
        // for the model-id-gated round-trip). Applies to every Responses-API
        // model that supports reasoning — Codex OAuth, gpt-5.x, o-series,
        // and any future model the server recognizes. Not model-name-gated.
        if reasoningRequested {
            body["include"] = ["reasoning.encrypted_content"]
        }
        // [T-responses-max-output-tokens] The function always RECEIVED
        // maxTokens (dynamicMaxTokens result: model override + context-window
        // aware) but never wrote it into the body — so Responses-API vendors
        // fell back to their own tiny defaults (Ark 4096, some relays 1000)
        // and long outputs were truncated. Official field name for the
        // Responses API is max_output_tokens (NOT max_completion_tokens).
        // Codex OAuth is EXCLUDED: its body shape is part of the codex_cli
        // client fingerprint (same discipline as the extra-body skip in
        // OpenAIProvider) and the ChatGPT backend applies its own generous
        // output limit — the truncation complaint only concerns third-party
        // Responses vendors.
        if maxTokens > 0, !isCodexOAuth {
            body["max_output_tokens"] = maxTokens
        }
        if let sys = systemPrompt, !sys.isEmpty {
            body["instructions"] = sys
        }
        if !responsesTools.isEmpty {
            body["tools"] = responsesTools
            body["tool_choice"] = "auto"
        }
        // [T-codex-fast-mode] Fast Mode toggle ("..." menu). This is the CHAT
        // agent-loop body builder — the injection in
        // OpenAIProvider.buildResponsesAPIRequest covers only the offload /
        // non-agent paths, which is why the first device trace showed Codex
        // requests without the field. Wire value: codex_cli_rs sends
        // service_tier="priority" for its Fast mode. Broadened
        // from Codex-OAuth-only to every Responses-API flavor (this
        // function IS the Responses path — incl. forceResponsesAPI relays
        // like sub2api, which pass service_tier through) gated on a
        // gpt-family model id, mirroring the official fast catalog.
        // [T-codex-speed-tier] Value follows the chosen tier; Ultrafast only
        // for a whitelisted model, Fast otherwise (SpeedTierSettings).
        if let tier = SpeedTierSettings.responsesServiceTier(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            body["service_tier"] = tier
        }
        // [T-ultrafast-unsupported-log] Say so when Ultrafast was chosen but is
        // not what this model / account supports.
        if let note = SpeedTierSettings.ultrafastUnsupportedNote(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            logger.info("[SpeedTier] \(note)")
        }
        // [T-xai-priority-processing] xAI Priority Processing, agent Responses
        // path. Reads the same global Fast Mode toggle as the block above; the
        // two are mutually exclusive in practice (that one requires a gpt-family
        // model id, this one an xAI host) and would write the identical value
        // anyway, so they cannot conflict.
        if provider.sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        // [T-model-custom-params] Same rule and placement as the legacy
        // Responses builder: per-model overrides apply unless this is Codex
        // OAuth, whose fixed request shape rejects extra sampling fields.
        if !isCodexOAuth { provider.applyModelOverrides(to: &body) }
        // [T-codex-speed-tier] What was asked for, logged next to the tier the
        // response echoes in response.completed.
        let requestedServiceTier = body["service_tier"] as? String

        let (lineStream, _) = try await provider.streamRaw(body: body, isResponsesAPI: true)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var emittedTextStart = false
                var hasToolCalls = false
                // [T-ios-responses-empty-args] Function calls being assembled
                // from their stream events; see ResponsesFunctionCallAssembler.
                var functionCalls = ResponsesFunctionCallAssembler()
                func logFunctionCallNotes() {
                    for note in functionCalls.takeNotes() { logger.warning("[RespArgs] \(note)") }
                }
                func yieldFunctionCall(_ call: ResponsesFunctionCallAssembler.Completed, source: String) {
                    let combinedId = Self.combineResponsesAPIIds(callId: call.callId, fcId: call.itemId)
                    if !call.announced {
                        emittedTextStart = false
                        hasToolCalls = true
                        continuation.yield(.contentBlockStart(.toolUse(id: combinedId, name: call.name)))
                    }
                    let args = Self.parseJsonToDict(call.json)
                    if args.isEmpty {
                        Self.diagEmptyToolArgs(rawJson: call.json, toolName: call.name, toolId: combinedId, model: self.model.id, source: source)
                    }
                    continuation.yield(.toolCallComplete(
                        id: combinedId, name: call.name, args: args, metadata: nil
                    ))
                }

                // Per-item streamed summary text. Keyed by reasoning item id.
                // OpenAI Responses API can emit multiple reasoning items in a
                // single response (think → tool → think → tool …). Each item is
                // its own thinking block on the UI side; merging them into one
                // accumulator was the source of the "block 2 overwrites block 1"
                // and stale-prefix bugs.
                var reasoningTextPerItem: [String: String] = [:]
                // Insertion order so we can stitch items back together for the
                // legacy aggregated `reasoningContent` carry-back below.
                var reasoningItemOrder: [String] = []
                // Id of the most recently `output_item.added`-announced reasoning
                // item — deltas reference items by `item_id` on the event payload,
                // but a defensive fallback in case the field is absent.
                var currentReasoningItemId: String? = nil

                do {
                    for try await line in lineStream {
                        guard let payload = Self.ssePayload(from: line) else { continue }
                        if payload == "[DONE]" { break }

                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        let type = event["type"] as? String ?? ""

                        switch type {
                        // Reasoning text deltas (Responses API)
                        case "response.reasoning_text.delta",
                             "response.reasoning_summary_text.delta":
                            if let delta = event["delta"] as? String, !delta.isEmpty {
                                let itemId = (event["item_id"] as? String) ?? currentReasoningItemId
                                if let itemId {
                                    if reasoningTextPerItem[itemId] == nil {
                                        reasoningTextPerItem[itemId] = ""
                                        if !reasoningItemOrder.contains(itemId) {
                                            reasoningItemOrder.append(itemId)
                                        }
                                    }
                                    reasoningTextPerItem[itemId, default: ""] += delta
                                }
                                if thinkingLevel.isEnabled {
                                    continuation.yield(.thinkingDelta(delta))
                                }
                            }

                        case "response.output_text.delta":
                            if !emittedTextStart {
                                continuation.yield(.contentBlockStart(.text))
                                emittedTextStart = true
                            }
                            if let delta = event["delta"] as? String {
                                continuation.yield(.textDelta(delta))
                            }

                        case "response.function_call_arguments.delta":
                            if let delta = event["delta"] as? String,
                               let progress = functionCalls.delta(
                                itemId: event["item_id"] as? String,
                                outputIndex: event["output_index"] as? Int, delta: delta) {
                                let id = Self.combineResponsesAPIIds(callId: progress.callId, fcId: progress.itemId)
                                continuation.yield(.toolInputDelta(id: id, name: progress.name, fragment: delta))
                            }
                            logFunctionCallNotes()

                        case "response.function_call_arguments.done":
                            functionCalls.argumentsDone(
                                itemId: event["item_id"] as? String,
                                outputIndex: event["output_index"] as? Int,
                                arguments: event["arguments"] as? String)
                            logFunctionCallNotes()

                        case "response.output_item.done":
                            if let item = event["item"] as? [String: Any],
                               let itemType = item["type"] as? String,
                               itemType == "reasoning" {
                                // Encrypted-only reasoning items (no streamed
                                // summary deltas) are NOT rendered in the UI
                                // — server emits these for short / trivial
                                // reasoning where it skipped summary generation.
                                // A "Reasoning (encrypted)" placeholder gave
                                // no actionable info to the user. The
                                // encrypted_content is still captured into
                                // ReasoningEcho at response.completed and
                                // round-tripped to the same model on next
                                // turn — UI hiding is decoupled from chain-
                                // of-thought continuity. Matches Codex CLI
                                // behavior.
                                let itemId = item["id"] as? String ?? ""
                                if currentReasoningItemId == itemId {
                                    currentReasoningItemId = nil
                                }
                            } else if let item = event["item"] as? [String: Any],
                               let itemType = item["type"] as? String,
                               itemType == "function_call",
                               let itemId = item["id"] as? String {
                                if let call = functionCalls.itemDone(
                                    itemId: itemId, callId: item["call_id"] as? String,
                                    name: item["name"] as? String, arguments: item["arguments"] as? String) {
                                    yieldFunctionCall(call, source: "responsesAPI.outputItemDone")
                                }
                                logFunctionCallNotes()
                            }

                        case "response.output_item.added":
                            if let item = event["item"] as? [String: Any],
                               let itemType = item["type"] as? String,
                               itemType == "reasoning" {
                                let itemId = item["id"] as? String ?? ""
                                currentReasoningItemId = itemId
                                if !itemId.isEmpty {
                                    reasoningTextPerItem[itemId] = ""
                                    if !reasoningItemOrder.contains(itemId) {
                                        reasoningItemOrder.append(itemId)
                                    }
                                }
                                logger.info("Reasoning item detected (id: \(itemId.isEmpty ? "?" : itemId))")
                            } else if let item = event["item"] as? [String: Any],
                               let itemType = item["type"] as? String,
                               itemType == "function_call",
                               let itemId = item["id"] as? String,
                               let callId = item["call_id"] as? String,
                               let name = item["name"] as? String {
                                emittedTextStart = false
                                hasToolCalls = true
                                let combinedId = Self.combineResponsesAPIIds(callId: callId, fcId: itemId)
                                functionCalls.added(itemId: itemId, callId: callId, name: name,
                                                    outputIndex: event["output_index"] as? Int)
                                continuation.yield(.contentBlockStart(.toolUse(id: combinedId, name: name)))
                            }

                        case "error":
                            // [T-responses-terminal-events] The Responses API can
                            // report a failure as a top-level `error` SSE event on
                            // an HTTP 200 stream (e.g. rate_limit_exceeded /
                            // server_error / invalid_request_error). Treat it like
                            // response.failed instead of falling through `default`
                            // and ending the stream as a dropped connection.
                            let err = event["error"] as? [String: Any]
                            let code = (event["code"] as? String)
                                ?? (err?["code"] as? String)
                                ?? "unknown"
                            let message = (event["message"] as? String)
                                ?? (err?["message"] as? String)
                                ?? "stream error with no detail"
                            logger.error("responses stream error event — code: \(code), message: \(message)")
                            if code == "server_error" || code == "rate_limit_exceeded" {
                                throw LLMError.transientError(message: "[\(code)] \(message)")
                            }
                            throw LLMError.providerError(message: "[\(code)] \(message)")

                        case "response.failed":
                            // [T-responses-terminal-events] Explicit terminal
                            // handling instead of the generic fallthrough: pull
                            // the structured error off the response object so
                            // the thrown LLMError carries the real reason (and
                            // so retry/fallback classification can act on it).
                            // Official shape: response.status == "failed",
                            // response.error = {code, message}.
                            let response = event["response"] as? [String: Any]
                            let err = response?["error"] as? [String: Any]
                            let code = (err?["code"] as? String) ?? "unknown"
                            let message = (err?["message"] as? String) ?? "response.failed with no error detail"
                            logger.error("response.failed — code: \(code), message: \(message)")
                            if code == "server_error" || code == "rate_limit_exceeded" {
                                // Transient family: retry on the same model
                                // rather than falling back through the group.
                                throw LLMError.transientError(message: "[\(code)] \(message)")
                            }
                            throw LLMError.providerError(message: "[\(code)] \(message)")

                        case "response.incomplete":
                            // [T-responses-terminal-events] The server ended
                            // the response early; incomplete_details.reason is
                            // "max_output_tokens" or "content_filter". Partial
                            // output has already been streamed — surface WHY it
                            // stopped instead of silently ending the stream.
                            let response = event["response"] as? [String: Any]
                            let reason = ((response?["incomplete_details"] as? [String: Any])?["reason"] as? String) ?? "unknown"
                            logger.error("response.incomplete — reason: \(reason)")
                            throw LLMError.providerError(
                                message: "Response ended incomplete (reason: \(reason))"
                                    + (reason == "max_output_tokens"
                                       ? " — output hit max_output_tokens; raise the model's Max Output Tokens or shorten the request."
                                       : ""))

                        case "response.created":
                            // [T-agent-model-identity] The served model, named by
                            // the API as soon as the response object exists.
                            if let m = (event["response"] as? [String: Any])?["model"] as? String, !m.isEmpty {
                                continuation.yield(.responseModel(m))
                            }

                        case "response.completed":
                            let response = event["response"] as? [String: Any]
                            if let m = response?["model"] as? String, !m.isEmpty {
                                continuation.yield(.responseModel(m))
                            }
                            let apiStatus = response?["status"] as? String
                            let apiStopReason = response?["stop_reason"] as? String
                                ?? (response?["incomplete_details"] as? [String: Any])?["reason"] as? String

                            // Check for reasoning items in output and log reasoning token usage
                            let outputItems = (response?["output"] as? [[String: Any]]) ?? []
                            let reasoningItems = outputItems.filter { ($0["type"] as? String) == "reasoning" }
                            let usage = response?["usage"] as? [String: Any]
                            let reasoningTokens = (usage?["output_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0

                            // [T-codex-fast-mode] Server-side receipt: the
                            // response object echoes the EFFECTIVE tier —
                            // "priority" here is the definitive proof Fast
                            // Mode was honored (vs merely requested); the
                            // server silently downgrades to default when the
                            // account/model isn't eligible.
                            let effectiveTier = response?["service_tier"] as? String
                            logger.info("response.completed — status: \(apiStatus ?? "nil"), stop_reason: \(apiStopReason ?? "nil"), service_tier: \(effectiveTier ?? "nil"), hasToolCalls: \(hasToolCalls), reasoningItems: \(reasoningItems.count), reasoningTokens: \(reasoningTokens)")
                            // [T-codex-ultrafast-echo] Logged side by side, with
                            // no verdict: under ChatGPT auth the echoed tier is
                            // not a reliable record of what ran (see SpeedTier).
                            if let requestedServiceTier {
                                logger.info("[SpeedTier] requested service_tier=\(requestedServiceTier); server echoed service_tier=\(effectiveTier ?? "nil") (not verifiable for ChatGPT auth)")
                            }

                            // Aggregate per-item streamed summary text into a
                            // single `reasoningContent` field on the assistant
                            // message. This carries:
                            //   - real summary text (preserved verbatim, no marker)
                            //   - per-item encrypted placeholders (with marker)
                            // through the existing chat-completions converter so
                            // cross-family switches (gpt-5.x → deepseek) strip
                            // appropriately. The UI's thinking blocks are NOT
                            // updated from this string — they were already filled
                            // incrementally by `.thinkingDelta` events at the
                            // correct stream positions.
                            let allText = reasoningItemOrder
                                .compactMap { reasoningTextPerItem[$0] }
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n\n")
                            if !allText.isEmpty {
                                continuation.yield(.reasoningContent(allText))
                            }
                            // No text — leave reasoningContent nil. The
                            // chat-completions converter's
                            // `injectReasoningPlaceholder` branch handles
                            // cross-family carry-back with an empty string.
                            // No UI block was created so nothing to fill.

                            // Capture native reasoning items (id + encrypted_content
                            // + summary[]) for in-memory multi-turn replay. These
                            // are echoed back to the SAME upstream only — a hop to a
                            // different relay degrades to an id-only item in
                            // convertMessagesResponsesAPI rather than replaying a
                            // blob that endpoint cannot decrypt.
                            // See ReasoningEcho for the isolation contract.
                            if !reasoningItems.isEmpty {
                                let captured: [ReasoningEcho.Item] = reasoningItems.compactMap { item in
                                    guard let id = item["id"] as? String else { return nil }
                                    let encrypted = item["encrypted_content"] as? String
                                    let summary: [String] = ((item["summary"] as? [[String: Any]]) ?? []).compactMap { part in
                                        part["text"] as? String
                                    }
                                    // [T-responses-keep-id-only-echo] An item with
                                    // neither encrypted content nor summary text used
                                    // to be dropped here as "nothing useful to echo".
                                    // That was backwards: what it carries is the
                                    // server-minted `id`, and a real id is the ONLY
                                    // thing that may legally appear as `reasoning.id`
                                    // in a later request. Dropping it emptied the echo,
                                    // which sent the turn down the placeholder path —
                                    // the path that used to fabricate an id and 404.
                                    //
                                    // Measured on the live endpoint (store:false):
                                    // replaying a real id with no `encrypted_content`
                                    // returns 200, so keeping these is safe as well as
                                    // useful. Reasoning summaries are off by default,
                                    // and relays commonly strip `encrypted_content`,
                                    // so this is a frequent shape, not a rare one.
                                    return .openaiReasoning(id: id, encryptedContent: encrypted, summary: summary)
                                }
                                if !captured.isEmpty {
                                    let echo = ReasoningEcho(
                                        providerKind: Self.responsesAPIProviderKind,
                                        modelId: self.model.id,
                                        // [T-responses-reasoning-inherit issue #368]
                                        // Stamp the minting upstream so a fallback
                                        // hop between two entries on the SAME relay
                                        // can still replay this.
                                        upstreamIdentity: self.reasoningUpstreamIdentity,
                                        items: captured
                                    )
                                    continuation.yield(.reasoningEcho(echo))
                                }
                            }
                            // Usage
                            if let usage {
                                let inputDetails = usage["input_tokens_details"] as? [String: Any]
                                let cacheRead = inputDetails?["cached_tokens"] as? Int
                                // `input_tokens` is the FULL input and ALREADY INCLUDES the
                                // cached portion, so subtract it to keep `inputTokens`
                                // fresh-only — the convention every other consumer assumes
                                // (UsageStatsView's hit rate divides by
                                // input + cacheRead + cacheCreate, and latestContextTokens
                                // sums the same way). This parser used to pass `input_tokens`
                                // through raw, double-counting the cached tokens: measured on
                                // device at 9817 input / 7680 cached, the UI showed 43.9%
                                // when the true rate was 78.2%, and latestContextTokens read
                                // 17497 for a context that was really 9817.
                                // Matches OpenAIProvider.parseResponsesAPIUsageDict and
                                // parseChatCompletionsUsage, which both already subtract.
                                let totalInput = usage["input_tokens"] as? Int ?? 0
                                let freshInput = (cacheRead.map { totalInput - $0 }).flatMap { $0 >= 0 ? $0 : nil } ?? totalInput
                                let u = LLMUsage(
                                    inputTokens: freshInput,
                                    outputTokens: usage["output_tokens"] as? Int ?? 0,
                                    cacheCreationInputTokens: nil,
                                    cacheReadInputTokens: cacheRead
                                )
                                continuation.yield(.usage(u))
                            }
                            // [T-ios-responses-empty-args] Calls whose
                            // output_item.done never arrived, completed from
                            // the response's own output items.
                            var outputArguments: [String: String] = [:]
                            for item in outputItems where (item["type"] as? String) == "function_call" {
                                if let id = item["id"] as? String, let a = item["arguments"] as? String {
                                    outputArguments[id] = a
                                }
                            }
                            for call in functionCalls.flush(outputArguments: outputArguments) {
                                yieldFunctionCall(call, source: "responsesAPI.completedFlush")
                            }
                            logFunctionCallNotes()

                            // Use the API's actual stop reason to decide loop continuation.
                            // Codex models may emit text + function_calls in the same response;
                            // relying on hasToolCalls alone could miss edge cases.
                            let reason: AgentStopReason
                            if hasToolCalls {
                                reason = .toolUse
                            } else if apiStatus == "incomplete" && apiStopReason == "content_filter" {
                                logger.warning("[OpenAIStream] response.completed status=incomplete reason=content_filter — OpenAI safety system blocked this response")
                                reason = .refusal
                            } else if apiStatus == "incomplete" {
                                reason = .maxTokens
                            } else {
                                reason = .endTurn
                            }
                            continuation.yield(.done(stopReason: reason))

                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: self.provider.mapError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
