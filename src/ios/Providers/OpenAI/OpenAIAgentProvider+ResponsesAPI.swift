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
        if Self.shouldSendPromptCacheKey(for: provider) {
            body["prompt_cache_key"] = Self.derivePromptCacheKey(from: messages)
        }
        var reasoningRequested = false
        if provider.isMistral {
        } else if thinkingLevel.isEnabled, let effort = Self.reasoningEffort(for: model, level: thinkingLevel) {
            body["reasoning"] = ["effort": effort, "summary": "auto"]
            reasoningRequested = true
        } else if isCodexOAuth {
            body["reasoning"] = ["effort": "low", "summary": "auto"]
            reasoningRequested = true
        } else if model.supportsReasoning ?? false,
                  let offEffort = Self.explicitOffEffort(for: provider, model: model, level: thinkingLevel) {
            body["reasoning"] = ["effort": offEffort]
        }
        if reasoningRequested {
            body["include"] = ["reasoning.encrypted_content"]
        }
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
        if let tier = SpeedTierSettings.responsesServiceTier(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            body["service_tier"] = tier
        }
        if let note = SpeedTierSettings.ultrafastUnsupportedNote(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            logger.info("[SpeedTier] \(note)")
        }
        if provider.sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        if !isCodexOAuth { provider.applyModelOverrides(to: &body) }
        let requestedServiceTier = body["service_tier"] as? String

        let (lineStream, _) = try await provider.streamRaw(body: body, isResponsesAPI: true)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var emittedTextStart = false
                var hasToolCalls = false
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

                var reasoningTextPerItem: [String: String] = [:]
                var reasoningItemOrder: [String] = []
                var currentReasoningItemId: String? = nil

                do {
                    for try await line in lineStream {
                        guard let payload = Self.ssePayload(from: line) else { continue }
                        if payload == "[DONE]" { break }

                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        let type = event["type"] as? String ?? ""

                        switch type {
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
                                continuation.yield(.toolInputDelta(name: progress.name, accumulated: progress.accumulated))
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
                            let response = event["response"] as? [String: Any]
                            let err = response?["error"] as? [String: Any]
                            let code = (err?["code"] as? String) ?? "unknown"
                            let message = (err?["message"] as? String) ?? "response.failed with no error detail"
                            logger.error("response.failed — code: \(code), message: \(message)")
                            if code == "server_error" || code == "rate_limit_exceeded" {
                                throw LLMError.transientError(message: "[\(code)] \(message)")
                            }
                            throw LLMError.providerError(message: "[\(code)] \(message)")

                        case "response.incomplete":
                            let response = event["response"] as? [String: Any]
                            let reason = ((response?["incomplete_details"] as? [String: Any])?["reason"] as? String) ?? "unknown"
                            logger.error("response.incomplete — reason: \(reason)")
                            throw LLMError.providerError(
                                message: "Response ended incomplete (reason: \(reason))"
                                    + (reason == "max_output_tokens"
                                       ? " — output hit max_output_tokens; raise the model's Max Output Tokens or shorten the request."
                                       : ""))

                        case "response.created":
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

                            let outputItems = (response?["output"] as? [[String: Any]]) ?? []
                            let reasoningItems = outputItems.filter { ($0["type"] as? String) == "reasoning" }
                            let usage = response?["usage"] as? [String: Any]
                            let reasoningTokens = (usage?["output_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0

                            let effectiveTier = response?["service_tier"] as? String
                            logger.info("response.completed — status: \(apiStatus ?? "nil"), stop_reason: \(apiStopReason ?? "nil"), service_tier: \(effectiveTier ?? "nil"), hasToolCalls: \(hasToolCalls), reasoningItems: \(reasoningItems.count), reasoningTokens: \(reasoningTokens)")
                            if let requestedServiceTier {
                                logger.info("[SpeedTier] requested service_tier=\(requestedServiceTier); server echoed service_tier=\(effectiveTier ?? "nil") (not verifiable for ChatGPT auth)")
                            }

                            let allText = reasoningItemOrder
                                .compactMap { reasoningTextPerItem[$0] }
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n\n")
                            if !allText.isEmpty {
                                continuation.yield(.reasoningContent(allText))
                            }

                            if !reasoningItems.isEmpty {
                                let captured: [ReasoningEcho.Item] = reasoningItems.compactMap { item in
                                    guard let id = item["id"] as? String else { return nil }
                                    let encrypted = item["encrypted_content"] as? String
                                    let summary: [String] = ((item["summary"] as? [[String: Any]]) ?? []).compactMap { part in
                                        part["text"] as? String
                                    }
                                    return .openaiReasoning(id: id, encryptedContent: encrypted, summary: summary)
                                }
                                if !captured.isEmpty {
                                    let echo = ReasoningEcho(
                                        providerKind: Self.responsesAPIProviderKind,
                                        modelId: self.model.id,
                                        upstreamIdentity: self.reasoningUpstreamIdentity,
                                        items: captured
                                    )
                                    continuation.yield(.reasoningEcho(echo))
                                }
                            }
                            if let usage {
                                let inputDetails = usage["input_tokens_details"] as? [String: Any]
                                let cacheRead = inputDetails?["cached_tokens"] as? Int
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
