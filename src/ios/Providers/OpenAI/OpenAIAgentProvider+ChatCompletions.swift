import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIAgent")

extension OpenAIAgentProvider {
    // MARK: - Chat Completions (API Key mode)

    func streamChatCompletions(
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        thinkingLevel: ThinkingLevel = .off
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        let openAIMessages = flattenChatCompletionsMessages(messages, thinkingLevel: thinkingLevel)
        let openAITools = convertToolsChatCompletions(tools)

        var allMessages = openAIMessages
        var toolsPayload = openAITools

        // DashScope Qwen cache control: inject cache_control breakpoints on
        // system prompt (content-block array), last tool, and last 2 user messages.
        let useDashScopeCache = provider.isDashScope && model.id.lowercased().contains("qwen")
        if useDashScopeCache {
            Self.injectDashScopeCacheControl(messages: &allMessages, tools: &toolsPayload)
        }

        if let sys = systemPrompt, !sys.isEmpty {
            if useDashScopeCache {
                // Content-block array format so we can attach cache_control
                allMessages.insert([
                    "role": "system",
                    "content": [
                        ["type": "text", "text": sys, "cache_control": ["type": "ephemeral"]],
                    ],
                ], at: 0)
            } else {
                allMessages.insert(["role": "system", "content": sys], at: 0)
            }
        }

        var body: [String: Any] = [
            "model": model.id,
            "messages": allMessages,
            "stream": true,
        ]
        // [T-codex-prompt-cache-headers] Same stable per-conversation key the
        // Responses path sends. OpenAI's prompt-caching guide states that on
        // GPT-5.6+ you *must* set `prompt_cache_key` to get the more reliable
        // prefix matching, and this path had no key at all — so any GPT-5.x
        // model reached over an OpenAI-compatible chat-completions endpoint
        // was matching on the weaker heuristic.
        //
        // [T-ios-prompt-cache-key-400] Gated as of this fix. The original
        // version sent the key UNCONDITIONALLY on the assumption that vendors
        // which don't recognise it would ignore it as a harmless extra key.
        // That assumption is false: strict-schema third-party gateways reject
        // unknown request fields outright with
        // `400 UNKNOWN_FIELD: 未知请求字段：prompt_cache_key`, which fails the
        // whole request rather than degrading to an uncached one. Only the
        // official OpenAI endpoint gets the key on this path.
        if Self.shouldSendPromptCacheKey(for: provider) {
            body["prompt_cache_key"] = Self.derivePromptCacheKey(from: messages)
        }
        if provider.useOpenRouterCompat {
            body["max_tokens"] = maxTokens
        } else {
            body["max_completion_tokens"] = maxTokens
            body["stream_options"] = ["include_usage": true]
        }
        // [GH#191] Opt this request into Anthropic prompt caching. OpenRouter
        // passes the field through to Anthropic but never injects it for us, so
        // without it Claude requests cache nothing at all. Top-level "automatic"
        // form: the breakpoint advances to the last cacheable block on its own as
        // the conversation grows, which is what an agent loop wants — the
        // per-block form would need us to manage a 4-breakpoint budget by hand.
        // Gated on host + `anthropic/` prefix, so no other model's body changes.
        if provider.needsOpenRouterAnthropicCacheControl {
            body["cache_control"] = ["type": "ephemeral"]
        }
        if !toolsPayload.isEmpty {
            body["tools"] = toolsPayload
        }
        // Inject provider-specific thinking parameters.
        // Some families (Qwen3, DeepSeek V4, etc.) think by default server-side —
        // when the user toggles thinking off, we MUST explicitly disable, otherwise
        // the server runs in thinking mode and later rejects our tool-call history
        // for missing `reasoning_content` (observed as DeepSeek 400 on
        // deepseek-v4-flash with the toggle off).
        // Always inject for these families and OpenRouter; other models only
        // when thinking is enabled.
        // `supportsReasoning == nil` (catalog unknown — e.g. DeepSeek V4 fetched
        // from /v1/models) is treated as "allowed"; the UI lets the user toggle
        // in this case, so honor their choice and send the params.
        if model.supportsReasoning ?? true {
            // Mistral rejects `reasoning: {effort: ...}` with 422. Don't
            // inject thinking params at all on this endpoint.
            //
            // [T-thinking-off-explicit] Previously the OFF case only injected
            // for the families that need an explicit disable (OpenRouter /
            // Qwen / DeepSeek-V4) and OMITTED the field everywhere else —
            // letting each vendor apply its own default reasoning tier. Now
            // injectThinkingParams is always consulted (it owns the per-family
            // rules, including which families must keep omitting) and receives
            // the provider-appropriate off value: official OpenAI understands
            // "none"; custom-base vendors get "minimal" (Ark's smallest tier,
            // also a valid OpenAI value, so relays serving gpt models work too).
            // [T-thinking-rules-phase1] The Mistral prohibition is now a RULE inside the
            // resolver (`mistral-official` → .omitEverything) rather than an `if` wrapped
            // around this call. Same outcome — zero thinking keys for Mistral — but the
            // reason is now visible in the trace instead of being invisible at the call
            // site, and it can no longer be lost when a second injection path is added
            // (which is exactly how the Responses API path ended up ungated, 37bab14c).
            let offEffort = Self.explicitOffEffort(for: provider, model: model, level: thinkingLevel)
            Self.injectThinkingParams(into: &body, model: model, level: thinkingLevel, isOpenRouter: provider.useOpenRouterCompat, maxTokens: maxTokens, offEffort: offEffort, unifiedReasoningEffort: provider.usesUnifiedReasoningEffort, isMistral: provider.isMistral, isXAI: provider.isXAI, isDashScope: provider.isDashScope, isCerebras: provider.isCerebras, providerInstanceId: provider.providerInstanceId)
        }

        // [T-xai-priority-processing] xAI Priority Processing, agent Chat
        // Completions path. This is the one that matters in practice: xAI is an
        // OpenAI-compatible Chat Completions provider, so normal Grok chat flows
        // through here rather than the Responses builders.
        if provider.sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        // [T-model-custom-params] Same placement as the legacy chat builder:
        // per-model temperature / top_p / extra body overrides apply to the
        // main agent path too (they were only wired into the non-agent path).
        provider.applyModelOverrides(to: &body)

        let (lineStream, _) = try await provider.streamRaw(body: body, isResponsesAPI: false)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var emittedTextStart = false
                var hasToolCalls = false
                // Track parallel tool calls by index: [index: (id, name, accumulatedJSON)]
                var toolCallAccum: [Int: (id: String, name: String, json: String, occurrence: Int)] = [:]
                var startsByID: [String: Int] = [:]
                // Accumulate reasoning_content from thinking models (Kimi, DeepSeek, QwQ, etc.)
                var reasoningContent = ""
                // True once we've seen ANY reasoning field on the wire — even an empty
                // string. DeepSeek V4 emits `reasoning_content: ""` legitimately and we
                // round-trip that empty value back as history rather than fabricating
                // placeholder text the model would learn to imitate.
                var sawReasoningFieldEver = false
                // [T-openai-done-overwrite] GH#263. Set once a finish_reason chunk
                // has yielded `.done`. OpenRouter (and OpenAI) always follow it
                // with `data: [DONE]`, and the [DONE] branch used to yield a
                // SECOND `.done(.endTurn)` — which the consumer let win, so a
                // truncated reply (`length` → .maxTokens) or a content-filter
                // block (.refusal) was reported as "Model returned an empty
                // response". The first terminal reason is the real one.
                var emittedDone = false
                // [T-openrouter-reasoning-details] Count of opaque
                // `reasoning.encrypted` items seen, for the finish log line.
                var encryptedReasoningChunks = 0
                // [T-ios-think-prefix-live-stream] Parser for content-embedded
                // <think> prefixes (MiniMax M-series, Qwen, …): streams the
                // reasoning live and trims the post-</think> body.
                var thinkParser = ThinkPrefixStreamParser()

                // Diagnostic state: capture the first few raw SSE lines and a
                // count of chunks parsed so we can attribute "empty response"
                // failures to the actual on-wire shape (e.g. servers that
                // ship JSON without the `data: ` SSE prefix, send `\r\n`
                // separators we drop, or emit a single blob then close). The
                // capture is replayed only when the stream closes without
                // having yielded any visible content, so the happy path
                // stays quiet.
                var diagFirstLines: [String] = []
                var diagLineCount = 0
                var diagDataLineCount = 0
                var diagYieldedAnyContent = false
                let diagCaptureLimit = 8
                // [T-agent-model-identity] Chunk-level `model`, reported once.
                var reportedModel: String? = nil

                // Emit a (thinking, visible) pair from the think parser:
                // thinking accumulates for end-of-turn persistence and streams
                // live as .thinkingDelta (same gating as the reasoning_content
                // field path); visible opens the text block on first output.
                func emitParsed(_ out: (thinking: String, visible: String)) {
                    if !out.thinking.isEmpty {
                        reasoningContent += out.thinking
                        if thinkingLevel.isEnabled {
                            continuation.yield(.thinkingDelta(out.thinking))
                        } else {
                            // [T-sse-idle-timeout] Hidden <think> text is still output.
                            continuation.yield(.streamActivity)
                        }
                    }
                    if !out.visible.isEmpty {
                        if !emittedTextStart {
                            continuation.yield(.contentBlockStart(.text))
                            emittedTextStart = true
                        }
                        continuation.yield(.textDelta(out.visible))
                        diagYieldedAnyContent = true
                    }
                }

                do {
                    for try await line in lineStream {
                        diagLineCount += 1
                        if diagFirstLines.count < diagCaptureLimit {
                            diagFirstLines.append(line.count > 240 ? String(line.prefix(240)) + "…" : line)
                        }
                        guard let payload = Self.ssePayload(from: line) else { continue }
                        diagDataLineCount += 1
                        if payload == "[DONE]" {
                            // Flush the think parser's tail (cross-chunk tag
                            // fragment / withheld trailing whitespace).
                            emitParsed(thinkParser.finishTurn())
                            if sawReasoningFieldEver || !reasoningContent.isEmpty {
                                continuation.yield(.reasoningContent(reasoningContent))
                            }
                            // A proxy that sends no finish_reason still needs
                            // [DONE] to end the turn.
                            if !emittedDone {
                                let reason: AgentStopReason = hasToolCalls ? .toolUse : .endTurn
                                continuation.yield(.done(stopReason: reason))
                                emittedDone = true
                            }
                            break
                        }

                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        // Check for error in SSE stream (OpenRouter / proxy providers)
                        if let error = event["error"] as? [String: Any] {
                            let message = error["message"] as? String ?? "Unknown streaming error"
                            let code = error["code"] as? Int
                            logger.error("SSE stream error: \(message)")
                            throw LLMError.providerError(message: "[\(code ?? -1)] \(message)")
                        }

                        // [T-agent-model-identity] Every chunk carries the served
                        // model id; yield the first non-empty one.
                        if reportedModel == nil, let m = event["model"] as? String, !m.isEmpty {
                            reportedModel = m
                            continuation.yield(.responseModel(m))
                        }

                        // Usage
                        if let usage = event["usage"] as? [String: Any] {
                            let details = usage["prompt_tokens_details"] as? [String: Any]
                            // DeepSeek reports cache hits at `usage.prompt_cache_hit_tokens`
                            // instead of the OpenAI-native `prompt_tokens_details.cached_tokens`.
                            let cacheRead = (details?["cached_tokens"] as? Int)
                                ?? (usage["prompt_cache_hit_tokens"] as? Int)
                            let promptTokens = usage["prompt_tokens"] as? Int ?? 0
                            // `prompt_tokens` is the FULL input (cached + fresh); subtract the
                            // cached portion so `inputTokens` is fresh-only — matching
                            // OpenAIProvider.parseChatCompletionsUsage(). Without this,
                            // latestContextTokens = inputTokens + cacheReadTokens double-counts
                            // the cached tokens, inflating "Input (incl. cache)" by ~2x.
                            let freshInput = (cacheRead.map { promptTokens - $0 }).flatMap { $0 >= 0 ? $0 : nil } ?? promptTokens
                            let u = LLMUsage(
                                inputTokens: freshInput,
                                outputTokens: usage["completion_tokens"] as? Int ?? 0,
                                cacheCreationInputTokens: details?["cache_creation_input_tokens"] as? Int,
                                cacheReadInputTokens: cacheRead
                            )
                            continuation.yield(.usage(u))
                        }

                        guard let choices = event["choices"] as? [[String: Any]],
                              let choice = choices.first else { continue }

                        let finishReason = choice["finish_reason"] as? String
                        let delta = choice["delta"] as? [String: Any] ?? [:]

                        // Reasoning content from thinking models via dedicated fields.
                        // Preserve empty strings — DeepSeek V4 emits them legitimately
                        // and round-tripping the empty value avoids fabricating placeholder
                        // text that the model would otherwise learn to imitate.
                        var sawReasoningField = false
                        if let rc = delta["reasoning_content"] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if thinkingLevel.isEnabled, !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
                        if let rc = delta["reasoning"] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if thinkingLevel.isEnabled, !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
                        // [T-copilot-reasoning-fields] GitHub Copilot streams its
                        // reasoning as `delta.reasoning_text`:
                        //
                        //     "delta":{"content":null,"role":"assistant",
                        //              "reasoning_text":" this is a standard mod"}
                        //
                        // This branch knew only the two names above, so every such
                        // delta was parsed as nothing — 274 of them on one observed
                        // Android turn, ending with reasoningLen=0. The model really
                        // did reason and the user saw a blank Thinking block.
                        //
                        // The name is not new to this file: the Responses API branch
                        // has handled `response.reasoning_text.delta` all along. Only
                        // the chat-completions branch had never seen it, which is the
                        // path Copilot takes (it sets no forceResponsesAPI).
                        if let rc = delta["reasoning_text"] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if thinkingLevel.isEnabled, !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
                        // [T-openrouter-reasoning-details] GH#263. OpenRouter also
                        // (and for some models ONLY) streams reasoning as a
                        // structured array:
                        //
                        //   "reasoning_details":[{"type":"reasoning.text","text":"…"},
                        //                        {"type":"reasoning.summary","summary":"…"},
                        //                        {"type":"reasoning.encrypted","data":"…"}]
                        //
                        // None of the string reads above see it, so a model that
                        // spent its whole budget reasoning this way ended with
                        // text empty AND reasoning empty — "empty response".
                        //
                        // When the same chunk already carried non-empty string
                        // reasoning, OpenRouter is sending the SAME text twice
                        // (string + details); reading both would double it.
                        let chunkHadStringReasoning = ["reasoning_content", "reasoning", "reasoning_text"]
                            .contains { ((delta[$0] as? String) ?? "").isEmpty == false }
                        if !chunkHadStringReasoning,
                           let details = delta["reasoning_details"] as? [[String: Any]] {
                            for item in details {
                                let text: String?
                                switch item["type"] as? String {
                                case "reasoning.text": text = item["text"] as? String
                                case "reasoning.summary": text = item["summary"] as? String
                                case "reasoning.encrypted":
                                    // Opaque: nothing to show, but the model did reason.
                                    sawReasoningField = true
                                    encryptedReasoningChunks += 1
                                    text = nil
                                default: text = nil
                                }
                                guard let rc = text else { continue }
                                sawReasoningField = true
                                reasoningContent += rc
                                if thinkingLevel.isEnabled, !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                            }
                        }
                        // Also check model-specific interleaved field (e.g. "reasoning_details")
                        if thinkingLevel.isEnabled,
                           let field = self.model.interleavedReasoningField,
                           field != "reasoning_content",
                           // [T-copilot-reasoning-fields] `reasoning` and
                           // `reasoning_text` are consumed above; without these
                           // a model configured with either as its interleaved
                           // field would have every delta counted twice.
                           field != "reasoning",
                           field != "reasoning_text",
                           let rc = delta[field] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
                        if sawReasoningField { sawReasoningFieldEver = true }
                        // [T-sse-idle-timeout] With thinking off none of the
                        // reasoning reads above yields anything, so the agent
                        // loop saw silence while the model was reasoning.
                        if !thinkingLevel.isEnabled,
                           Self.deltaCarriesReasoning(delta, interleavedField: self.model.interleavedReasoningField) {
                            continuation.yield(.streamActivity)
                        }

                        // Text delta — route through the think-prefix parser so
                        // models that embed reasoning in content (MiniMax
                        // M-series, Qwen, DeepSeek via OpenRouter, etc.) stream
                        // their thinking live and get a trimmed body.
                        if let text = delta["content"] as? String, !text.isEmpty {
                            emitParsed(thinkParser.consume(text))
                        }

                        // Tool call deltas
                        if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                            // Resolve a still-undecided short buffer (e.g. text
                            // shorter than "<think>") to visible body NOW —
                            // otherwise the ViewModel's pre-tool flush would
                            // commit a truncated snapshot and the trailing
                            // chars wouldn't reach the UI until finish_reason
                            // (seconds later, after the full tool_call
                            // arguments have streamed in).
                            emitParsed(thinkParser.resolveAtToolBoundary())
                            for tc in toolCalls {
                                guard let index = tc["index"] as? Int else { continue }
                                let fn = tc["function"] as? [String: Any] ?? [:]

                                // Guard against empty id/name: DeepSeek V4 Flash sends
                                // id:"" name:"" on every arguments delta chunk (unlike
                                // OpenAI, which omits them after the first chunk). Since
                                // `"" as? String` binds successfully, an unguarded check
                                // would treat each delta as a NEW tool call and overwrite
                                // the valid accumulator entry with empty values.
                                if let id = tc["id"] as? String, !id.isEmpty,
                                   let name = fn["name"] as? String, !name.isEmpty {
                                    // New tool call start
                                    emittedTextStart = false
                                    hasToolCalls = true
                                    let occurrence = (startsByID[id] ?? 0) + 1
                                    startsByID[id] = occurrence
                                    toolCallAccum[index] = (id: id, name: name, json: "", occurrence: occurrence)
                                    continuation.yield(.contentBlockStart(.toolUse(id: id, name: name)))
                                    diagYieldedAnyContent = true
                                }

                                if let argDelta = fn["arguments"] as? String {
                                    toolCallAccum[index]?.json.append(argDelta)
                                    if let entry = toolCallAccum[index] {
                                        continuation.yield(.toolInputDelta(id: entry.id, name: entry.name,
                                                                           fragment: argDelta, occurrence: entry.occurrence))
                                    }
                                }
                            }
                        }

                        // Finish reason
                        // [T-intern-s2-empty-finish-reason] Some providers
                        // (e.g. intern-s2-preview) send `"finish_reason": ""` on
                        // EVERY streaming chunk instead of OpenAI's `null`/omitted.
                        // An empty string still binds via `if let`, so without the
                        // `!isEmpty` guard the very first chunk would flush the
                        // tool call before its arguments finished accumulating —
                        // emitting an empty-args ({}) tool call and orphaning the
                        // real argument deltas in later chunks.
                        if let fr = finishReason, !fr.isEmpty {
                            // Flush the think parser's tail (idempotent — the
                            // [DONE] handler may flush again harmlessly).
                            emitParsed(thinkParser.finishTurn())
                            logger.info("SSE finish_reason=\(fr) hasToolCalls=\(hasToolCalls) emittedTextStart=\(emittedTextStart) reasoningLen=\(reasoningContent.count) encryptedReasoningChunks=\(encryptedReasoningChunks)")
                            // Emit completed tool calls
                            for (_, entry) in toolCallAccum.sorted(by: { $0.key < $1.key }) {
                                let args = Self.parseJsonToDict(entry.json)
                                if args.isEmpty {
                                    Self.diagEmptyToolArgs(rawJson: entry.json, toolName: entry.name, toolId: entry.id, model: self.model.id, source: "chatCompletions.finishReason")
                                }
                                continuation.yield(.toolCallComplete(
                                    id: entry.id, name: entry.name, args: args, metadata: nil
                                ))
                            }
                            toolCallAccum.removeAll()

                            // Emit accumulated reasoning content from thinking models.
                            // Also emit when the field appeared on the wire as an empty
                            // string (DeepSeek V4) so the assistant turn round-trips an
                            // empty `reasoning_content` instead of nil → placeholder.
                            if sawReasoningFieldEver || !reasoningContent.isEmpty {
                                continuation.yield(.reasoningContent(reasoningContent))
                            }

                            let reason: AgentStopReason
                            switch fr {
                            case "tool_calls": reason = .toolUse
                            case "length": reason = .maxTokens
                            case "content_filter":
                                logger.warning("[OpenAIStream] finish_reason=content_filter — OpenAI safety system blocked this response")
                                reason = .refusal
                            default: reason = hasToolCalls ? .toolUse : .endTurn
                            }
                            if !emittedDone {
                                continuation.yield(.done(stopReason: reason))
                                emittedDone = true
                            }
                        }
                    }
                    // Empty-stream diagnostic. The "no content, no stop reason"
                    // detector higher up will throw transientError on this
                    // outcome; before that fires, dump what actually came over
                    // the wire so a third-party provider that ships raw JSON,
                    // unusual delimiters, or a one-shot blob can be triaged
                    // from logs without re-running the request.
                    if !diagYieldedAnyContent && !sawReasoningFieldEver {
                        let preview = diagFirstLines.joined(separator: " | ")
                        logger.warning("[OpenAIStream] empty stream diagnostic — totalLines=\(diagLineCount) dataLines=\(diagDataLineCount) firstLines=\(preview)")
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
