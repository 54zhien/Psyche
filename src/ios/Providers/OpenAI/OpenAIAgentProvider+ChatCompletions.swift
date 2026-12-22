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

        let useDashScopeCache = provider.isDashScope && model.id.lowercased().contains("qwen")
        if useDashScopeCache {
            Self.injectDashScopeCacheControl(messages: &allMessages, tools: &toolsPayload)
        }

        if let sys = systemPrompt, !sys.isEmpty {
            if useDashScopeCache {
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
        if Self.shouldSendPromptCacheKey(for: provider) {
            body["prompt_cache_key"] = Self.derivePromptCacheKey(from: messages)
        }
        if provider.useOpenRouterCompat {
            body["max_tokens"] = maxTokens
        } else {
            body["max_completion_tokens"] = maxTokens
            body["stream_options"] = ["include_usage": true]
        }
        if provider.needsOpenRouterAnthropicCacheControl {
            body["cache_control"] = ["type": "ephemeral"]
        }
        if !toolsPayload.isEmpty {
            body["tools"] = toolsPayload
        }
        if model.supportsReasoning ?? true {
            let offEffort = Self.explicitOffEffort(for: provider, model: model, level: thinkingLevel)
            Self.injectThinkingParams(into: &body, model: model, level: thinkingLevel, isOpenRouter: provider.useOpenRouterCompat, maxTokens: maxTokens, offEffort: offEffort, unifiedReasoningEffort: provider.usesUnifiedReasoningEffort, isMistral: provider.isMistral, isXAI: provider.isXAI, isDashScope: provider.isDashScope, isCerebras: provider.isCerebras, providerInstanceId: provider.providerInstanceId)
        }

        if provider.sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        provider.applyModelOverrides(to: &body)

        let (lineStream, _) = try await provider.streamRaw(body: body, isResponsesAPI: false)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var emittedTextStart = false
                var hasToolCalls = false
                var toolCallAccum: [Int: (id: String, name: String, json: String)] = [:]
                var reasoningContent = ""
                var sawReasoningFieldEver = false
                var emittedDone = false
                var encryptedReasoningChunks = 0
                var thinkParser = ThinkPrefixStreamParser()

                var diagFirstLines: [String] = []
                var diagLineCount = 0
                var diagDataLineCount = 0
                var diagYieldedAnyContent = false
                let diagCaptureLimit = 8
                var reportedModel: String? = nil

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
                            emitParsed(thinkParser.finishTurn())
                            if sawReasoningFieldEver || !reasoningContent.isEmpty {
                                continuation.yield(.reasoningContent(reasoningContent))
                            }
                            if !emittedDone {
                                let reason: AgentStopReason = hasToolCalls ? .toolUse : .endTurn
                                continuation.yield(.done(stopReason: reason))
                                emittedDone = true
                            }
                            break
                        }

                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        if let error = event["error"] as? [String: Any] {
                            let message = error["message"] as? String ?? "Unknown streaming error"
                            let code = error["code"] as? Int
                            logger.error("SSE stream error: \(message)")
                            throw LLMError.providerError(message: "[\(code ?? -1)] \(message)")
                        }

                        if reportedModel == nil, let m = event["model"] as? String, !m.isEmpty {
                            reportedModel = m
                            continuation.yield(.responseModel(m))
                        }

                        if let usage = event["usage"] as? [String: Any] {
                            let details = usage["prompt_tokens_details"] as? [String: Any]
                            let cacheRead = (details?["cached_tokens"] as? Int)
                                ?? (usage["prompt_cache_hit_tokens"] as? Int)
                            let promptTokens = usage["prompt_tokens"] as? Int ?? 0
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
                        if let rc = delta["reasoning_text"] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if thinkingLevel.isEnabled, !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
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
                        if thinkingLevel.isEnabled,
                           let field = self.model.interleavedReasoningField,
                           field != "reasoning_content",
                           field != "reasoning",
                           field != "reasoning_text",
                           let rc = delta[field] as? String {
                            sawReasoningField = true
                            reasoningContent += rc
                            if !rc.isEmpty { continuation.yield(.thinkingDelta(rc)) }
                        }
                        if sawReasoningField { sawReasoningFieldEver = true }
                        if !thinkingLevel.isEnabled,
                           Self.deltaCarriesReasoning(delta, interleavedField: self.model.interleavedReasoningField) {
                            continuation.yield(.streamActivity)
                        }

                        if let text = delta["content"] as? String, !text.isEmpty {
                            emitParsed(thinkParser.consume(text))
                        }

                        if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                            emitParsed(thinkParser.resolveAtToolBoundary())
                            for tc in toolCalls {
                                guard let index = tc["index"] as? Int else { continue }
                                let fn = tc["function"] as? [String: Any] ?? [:]

                                if let id = tc["id"] as? String, !id.isEmpty,
                                   let name = fn["name"] as? String, !name.isEmpty {
                                    emittedTextStart = false
                                    hasToolCalls = true
                                    toolCallAccum[index] = (id: id, name: name, json: "")
                                    continuation.yield(.contentBlockStart(.toolUse(id: id, name: name)))
                                    diagYieldedAnyContent = true
                                }

                                if let argDelta = fn["arguments"] as? String,
                                   var entry = toolCallAccum[index] {
                                    entry.json += argDelta
                                    toolCallAccum[index] = entry
                                    continuation.yield(.toolInputDelta(name: entry.name, accumulated: entry.json))
                                }
                            }
                        }

                        if let fr = finishReason, !fr.isEmpty {
                            emitParsed(thinkParser.finishTurn())
                            logger.info("SSE finish_reason=\(fr) hasToolCalls=\(hasToolCalls) emittedTextStart=\(emittedTextStart) reasoningLen=\(reasoningContent.count) encryptedReasoningChunks=\(encryptedReasoningChunks)")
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
