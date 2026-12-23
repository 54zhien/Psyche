import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Persist an AgentMessage to the database as a RawMessage.
    /// Build a RawMessage from an AgentMessage without persisting it.
    /// [T-token-attribution-snapshot] `modelEntryId` identifies the entry that
    /// ACTUALLY served this turn, and must be supplied by the caller from the
    /// send loop's `activeEntryId` — the value failover reassigns when it moves
    /// to a backup model.
    ///
    /// Do NOT resolve it here from the session or from `selectedModel`: by the
    /// time a turn is persisted the session may already point somewhere else,
    /// which is the exact defect the snapshot exists to remove. nil simply
    /// leaves the row unattributed (rendered as "estimated") rather than
    /// recording a guess.
    /// [T-paste-single-split] `pastedParts` maps an expanded model text (as it
    /// appears in the AgentMessage's `.text` part) to the compact
    /// `.text`/`.mediaRef` run that `parts_json` should store instead — built
    /// by `consumePastedDraft` at the draft→message boundary and passed
    /// through by the three user-message persist sites. Persistence cannot
    /// re-derive this itself: by the time we get here the literal is gone from
    /// the text and the buffer entry is consumed.
    func buildRawMessage(_ msg: AgentMessage, tokenUsage: TokenUsage? = nil, snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:], thoughtSignatures: [String: String] = [:], reasoningContent: String? = nil, streamInterruptCount: Int = 0, toolStatuses: [String: String] = [:], modelEntryId: String? = nil, pastedParts: [String: [ContentPart]] = [:], messageID: String = UUID().uuidString, submittedAt: Date? = nil) async -> RawMessage? {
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
            id: messageID, sessionId: sessionId,
            role: msg.role == .user ? .user : .assistant,
            parts: parts, createdAt: submittedAt ?? Date(), tokenUsage: storedUsage,
            reasoningContent: reasoningContent ?? msg.reasoningContent,
            streamInterruptCount: streamInterruptCount
        )
        // [T-responses-echo-persist] Carry the native reasoning head to disk.
        // Taken off the AgentMessage itself, so every persist site gets it
        // without a new parameter. `persistableJSON` drops `encrypted_content`
        // and returns nil when there is nothing worth storing.
        raw.reasoningEchoJSON = msg.reasoningEcho?.persistableJSON
        // [T-token-attribution-snapshot] Resolved from the entry the caller
        // says served this turn — the provider TYPE is stored as its rawValue
        // so grouping never depends on a localized display string.
        if let eid = modelEntryId, let entry = ProviderConfigStore.shared.entry(for: eid) {
            raw.modelId = entry.model.id
            raw.modelDisplayName = entry.model.displayName
            raw.providerType = ProviderConfigStore.shared
                .instance(for: entry.providerInstanceId)?.providerType.rawValue
            raw.providerInstanceId = entry.providerInstanceId
        }
        return raw
    }

    /// [T-ctx-builder] The AgentMessage -> stored parts step of buildRawMessage,
    /// moved verbatim: what a message turns into on disk (user images saved as
    /// media through `store`, tool images as snapshot refs, pasted text as its
    /// stored parts). The reload half is RawMessage.toAgentMessage. No
    /// behaviour change.
    static func storedParts(for msg: AgentMessage, sessionId: String,
                            snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:],
                            thoughtSignatures: [String: String] = [:], toolStatuses: [String: String] = [:],
                            pastedParts: [String: [ContentPart]] = [:],
                            store: ChatStore = .shared) async -> [ContentPart] {
        var parts: [ContentPart] = []
        for part in msg.parts {
            switch part {
            case .text(let s):
                // [T-paste-single-split] A user text that came from a pasted
                // draft is stored as the compact `.text`/`.mediaRef` run built
                // at the split, so `parts_json` never carries the full blob and
                // the bubble never has to typeset it.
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
                _ = name // name stored only in toolUse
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
    ///
    /// If there is a cached latest compact marker, return:
    ///   [summary] + agentHistory[firstKeptIdx...]
    /// where firstKeptIdx is the position of the message whose dbMessageId
    /// matches marker.firstKeptMessageId.
    ///
    /// If the marker can't be resolved (stale / missing id), fall back to returning
    /// the full agentHistory — safer to over-inform the LLM than to under-inform.
    ///
    /// This is the single entry point all LLM context builders must go through.
    /// [T-ios-empty-after-toolresult-reminder] True when the most recent
    /// message in the effective (about-to-be-sent) history ends with a tool
    /// result — i.e. the model owes us a follow-up (new tool call or a text
    /// answer). Used to decide whether an empty server response warrants the
    /// one-shot reminder retry.
    func lastEffectiveMessageIsToolResult() -> Bool {
        guard let last = effectiveAgentHistoryUncounted().last else { return false }
        return last.parts.contains { if case .toolResult = $0 { return true }; return false }
    }

    /// [T-ios-callback-tail-empty-turn] True when the history ends on a
    /// sub-agent callback that carries no follow-up instruction.
    ///
    /// `<agent_callback kind="finished">` is delivered as a USER message
    /// (AgentCallback.swift) and auto-starts a parent turn via
    /// `AgentJobRegistry.runThen` → `submitProgrammaticPrompt`. The tail is
    /// then a completion report and nothing else — no question, no task — and
    /// GPT-5.6 Terra over Codex OAuth answers that ~70% of the time with one
    /// round of empty reasoning and a stop: no text, no tool call. The user
    /// sees the run end for no reason, and Retry re-sends the identical
    /// history, so it usually stalls again.
    ///
    /// Same "the model owes us a follow-up" situation as a dangling tool
    /// result, so it earns the same one-shot reminder — the tool-result
    /// predicate above simply never matched it, because a callback's parts are
    /// `.text`, never `.toolResult`.
    ///
    /// A callback followed by real user text is NOT this case: the user has
    /// given the model something to do, and an empty answer to that is an
    /// ordinary empty response.
    func lastEffectiveMessageIsBareAgentCallback() -> Bool {
        guard let last = effectiveAgentHistoryUncounted().last, last.role == .user else { return false }
        var sawCallback = false
        for part in last.parts {
            switch part {
            case .text(let t):
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                // Any non-callback text means the turn has a real instruction.
                guard AgentCallback.isCallbackText(trimmed) else { return false }
                sawCallback = true
            default:
                // A tool result / image / anything else is a different tail
                // shape; the tool-result path owns those.
                return false
            }
        }
        return sawCallback
    }

    /// [T-ios-empty-after-toolresult-reminder] Returns the effective history
    /// with a `<system-reminder>` appended to the LAST tool result's text
    /// content, nudging the model to actually produce output after a tool
    /// result. In-flight only — never persisted, so the DB / reload path is
    /// unchanged; the reminder exists solely on the single retry request.
    func historyWithEmptyToolResultReminder() -> [AgentMessage] {
        var history = effectiveAgentHistory()
        guard let lastIdx = history.indices.last else { return history }
        let reminder = "\n\n<system-reminder>The previous response was empty. A tool result was just provided and you MUST continue: respond with the next tool call(s) if more work is needed, or a final text answer for the user. Do not return an empty response.</system-reminder>"
        // Append to the last text-bearing tool result part; fall back to the
        // last tool result of any kind.
        var parts = history[lastIdx].parts
        if let partIdx = parts.indices.last(where: {
            if case .toolResult = parts[$0] { return true }; return false
        }) {
            if case let .toolResult(id, name, content, isError, imageData, imageMimeType, pageURL, imageLinuxPath, isReadback) = parts[partIdx] {
                parts[partIdx] = .toolResult(
                    id: id, name: name, content: content + reminder, isError: isError,
                    imageData: imageData, imageMimeType: imageMimeType,
                    // [T-offload-readback-loop] Carry the flag across the
                    // rebuild. Appending a reminder must not launder a
                    // read-back into a fresh offload candidate.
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

    /// [T-ios-callback-tail-empty-turn] Same one-shot nudge as
    /// `historyWithEmptyToolResultReminder`, for the other tail shape that
    /// leaves the model owing a reply: a bare `<agent_callback>` completion
    /// report with no instruction after it.
    ///
    /// The reminder is worded for THIS situation rather than reusing the
    /// tool-result text: "a tool result was just provided" would be a false
    /// statement here, and the useful nudge is different — the parent is meant
    /// to act on a sub-agent's result (report it, use it, or delegate the next
    /// step), not to continue its own tool chain.
    ///
    /// In-flight only, never persisted: the reminder exists solely on the
    /// single retry request, exactly like the tool-result variant.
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
