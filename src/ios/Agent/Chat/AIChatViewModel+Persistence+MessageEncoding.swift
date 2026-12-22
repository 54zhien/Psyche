import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Persist an AgentMessage to the database as a RawMessage.
    func buildRawMessage(_ msg: AgentMessage, tokenUsage: TokenUsage? = nil, snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:], thoughtSignatures: [String: String] = [:], reasoningContent: String? = nil, streamInterruptCount: Int = 0, toolStatuses: [String: String] = [:], modelEntryId: String? = nil, pastedParts: [String: [ContentPart]] = [:]) async -> RawMessage? {
        await ensureSession()
        guard let sessionId else { return nil }

        let parts = await Self.storedParts(for: msg, sessionId: sessionId, snapshots: snapshots,
                                           thoughtSignatures: thoughtSignatures, toolStatuses: toolStatuses,
                                           pastedParts: pastedParts)

        let storedUsage: StoredTokenUsage? = tokenUsage.map {
            StoredTokenUsage(
                inputTokens: $0.inputTokens, outputTokens: $0.outputTokens,
                cacheCreationTokens: $0.cacheCreationTokens, cacheReadTokens: $0.cacheReadTokens,
                latestContextTokens: $0.latestContextTokens,
                estimatedRequestTokens: $0.estimatedRequestTokens > 0 ? $0.estimatedRequestTokens : nil,
                estimatedFixedTokens: $0.estimatedFixedTokens > 0 ? $0.estimatedFixedTokens : nil,
                calibrationModelId: $0.estimatedRequestTokens > 0 ? $0.calibrationModelId : nil,
                estimatorVersion: $0.estimatedRequestTokens > 0 && $0.estimatorVersion > 0 ? $0.estimatorVersion : nil
            )
        }

        var raw = RawMessage(
            id: UUID().uuidString, sessionId: sessionId,
            role: msg.role == .user ? .user : .assistant,
            parts: parts, createdAt: Date(), tokenUsage: storedUsage,
            reasoningContent: reasoningContent ?? msg.reasoningContent,
            streamInterruptCount: streamInterruptCount
        )
        raw.reasoningEchoJSON = msg.reasoningEcho?.persistableJSON
        if let eid = modelEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
            raw.modelId = entry.model.id
            raw.modelDisplayName = entry.model.displayName
            raw.providerType = ProviderConfigStore.shared
                .instance(for: entry.providerInstanceId)?.providerType.rawValue
            raw.providerInstanceId = entry.providerInstanceId
        }
        return raw
    }

    /// The AgentMessage -> stored parts step of buildRawMessage, moved verbatim: what a message turns into
    /// on disk (user images saved as media through `store`, tool images as snapshot refs, pasted text as
    /// its stored parts).
    static func storedParts(for msg: AgentMessage, sessionId: String,
                            snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:],
                            thoughtSignatures: [String: String] = [:], toolStatuses: [String: String] = [:],
                            pastedParts: [String: [ContentPart]] = [:],
                            store: ChatStore = .shared) async -> [ContentPart] {
        var parts: [ContentPart] = []
        for part in msg.parts {
            switch part {
            case .text(let s):
                if let stored = pastedParts[s] {
                    parts.append(contentsOf: stored)
                } else {
                    parts.append(.text(s))
                }
            case .toolUse(let id, let name, let input, _):
                let inputJSON: String
                if let data = try? JSONSerialization.data(withJSONObject: input),
                   let str = String(data: data, encoding: .utf8) {
                    inputJSON = str
                } else {
                    inputJSON = "{}"
                }
                parts.append(.toolUse(ToolUse(
                    toolUseId: id, name: name, input: inputJSON,
                    description: input["tool_title"] as? String,
                    thoughtSignature: thoughtSignatures[id]
                )))
            case .toolResult(let id, let name, let content, let isError, let imgData, _, let pageURL, _, _):
                _ = name
                let snap = snapshots[id]?.snapshot
                let mediaRef = Self.toolResultMediaRef(imageData: imgData, snapshot: snap)
                let truncatedURL = pageURL.map { ToolResult.truncateURL($0) }
                let statusStr = toolStatuses[id] ?? (isError ? "failed" : "success")
                parts.append(.toolResult(ToolResult(
                    toolUseId: id, output: content, success: !isError, mediaRef: mediaRef, snapshot: snap, pageURL: truncatedURL, status: statusStr
                )))
            case .imageData(let data, let mimeType, let linuxPath):
                let ref = await Self.persistedUserImageRef(data: data, mimeType: mimeType, sessionId: sessionId, linuxPath: linuxPath,
                                                           store: store)
                parts.append(.mediaRef(ref))
            }
        }
        return parts
    }

    /// Phase B: Return the LLM-facing view of agentHistory.
    func lastEffectiveMessageIsToolResult() -> Bool {
        guard let last = effectiveAgentHistoryUncounted().last else { return false }
        return last.parts.contains { if case .toolResult = $0 { return true }; return false }
    }

    /// True when the history ends on a sub-agent callback that carries no follow-up instruction.
    func lastEffectiveMessageIsBareAgentCallback() -> Bool {
        guard let last = effectiveAgentHistoryUncounted().last, last.role == .user else { return false }
        var sawCallback = false
        for part in last.parts {
            switch part {
            case .text(let t):
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                guard AgentCallback.isCallbackText(trimmed) else { return false }
                sawCallback = true
            default:
                return false
            }
        }
        return sawCallback
    }

    /// Returns the effective history with a `<system-reminder>` appended to the LAST tool result's text
    /// content, nudging the model to actually produce output after a tool result.
    func historyWithEmptyToolResultReminder() -> [AgentMessage] {
        var history = effectiveAgentHistory()
        guard let lastIdx = history.indices.last else { return history }
        let reminder = "\n\n<system-reminder>The previous response was empty. A tool result was just provided and you MUST continue: respond with the next tool call(s) if more work is needed, or a final text answer for the user. Do not return an empty response.</system-reminder>"
        var parts = history[lastIdx].parts
        if let partIdx = parts.indices.last(where: {
            if case .toolResult = parts[$0] { return true }; return false
        }) {
            if case let .toolResult(id, name, content, isError, imageData, imageMimeType, pageURL, imageLinuxPath, isReadback) = parts[partIdx] {
                parts[partIdx] = .toolResult(
                    id: id, name: name, content: content + reminder, isError: isError,
                    imageData: imageData, imageMimeType: imageMimeType,
                    pageURL: pageURL, imageLinuxPath: imageLinuxPath,
                    isOffloadReadback: isReadback
                )
                history[lastIdx] = AgentMessage(
                    role: history[lastIdx].role,
                    parts: parts,
                    isInterrupted: history[lastIdx].isInterrupted,
                    reasoningContent: history[lastIdx].reasoningContent,
                    reasoningEcho: history[lastIdx].reasoningEcho,
                    dbMessageId: history[lastIdx].dbMessageId
                )
            }
        }
        return history
    }

    /// Same one-shot nudge as `historyWithEmptyToolResultReminder`, for the other tail shape that leaves
    /// the model owing a reply: a bare `<agent_callback>` completion report with no instruction after it.
    func historyWithEmptyCallbackReminder() -> [AgentMessage] {
        var history = effectiveAgentHistory()
        guard let lastIdx = history.indices.last else { return history }
        let reminder = "\n\n<system-reminder>The previous response was empty. The message above is a sub agent's completion report, delivered by the system — the user has not typed anything new. You MUST still respond: tell the user what the sub agent found and what it means for the task, call the next tool if more work is needed, or delegate the next step. Do not return an empty response.</system-reminder>"
        var parts = history[lastIdx].parts
        guard let partIdx = parts.indices.last(where: {
            if case .text = parts[$0] { return true }; return false
        }), case let .text(existing) = parts[partIdx] else { return history }
        parts[partIdx] = .text(existing + reminder)
        history[lastIdx] = AgentMessage(
            role: history[lastIdx].role,
            parts: parts,
            isInterrupted: history[lastIdx].isInterrupted,
            reasoningContent: history[lastIdx].reasoningContent,
            reasoningEcho: history[lastIdx].reasoningEcho,
            dbMessageId: history[lastIdx].dbMessageId
        )
        return history
    }

}
