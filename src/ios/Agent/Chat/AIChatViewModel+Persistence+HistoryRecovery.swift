import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// [T-ios-paused-badge-desync] Lightweight interrupted-loop tail check.
    /// Called from both `loadSession()` (full reload) and the SKIP-LOAD branch
    /// (cached VM re-enter) so the detail page's canResume/banner always
    /// matches the list's .paused badge.
    func recheckCanResumeFromHistory() {
        guard let sessionId, !isProcessing, let lastEntry = agentHistory.last else { return }
        let isInterrupted: Bool
        if lastEntry.role == .user {
            let allToolResults = !lastEntry.parts.isEmpty && lastEntry.parts.allSatisfy {
                if case .toolResult = $0 { return true }; return false
            }
            let isContinueMessage = lastEntry.parts.count == 1 && {
                if case .text(let t) = lastEntry.parts.first,
                   t.contains("The user stopped the previous response") {
                    return true
                }
                return false
            }()
            // [T-ios-orphan-user-tail GH#262/#263] Third interrupted shape: a
            // plain-text user turn with NO reply after it at all.
            //
            // How it is produced: `send()` persists the user turn BEFORE the
            // request goes out (AIChatViewModel ~2645). If the process dies
            // between that write and the reply landing — iOS reclaiming a
            // backgrounded app is the reported case, `BG task grants: 0` — the
            // assistant side never reaches the store. And it cannot be
            // reconstructed later, because ChatStore.appendMessages drops any
            // assistant row with no echoable content (the ~2633 filter that
            // exists to avoid `400 content or tool_calls must be set`). The
            // same filter also swallows persistErrorInfo's empty-parts carrier
            // row, so an early network failure lands here too.
            //
            // The result is a tail that looks finished but never got a reply,
            // and — before this case existed — reported canResume=false: no
            // PAUSED badge, no Resume, and `retry()` bailing at its own
            // "last must be assistant" guard. The session had NO recovery
            // affordance at all and the user could only start a new chat.
            //
            // Deliberately the LAST clause: the two shapes above describe a
            // turn that was mid-flight, this one describes a turn that never
            // started. Ordering keeps their (more specific) logging and
            // semantics intact.
            //
            // False-positive safety — this must never fire on a turn that is
            // simply still waiting. Four independent gates already hold:
            //   1. `!isProcessing` (this function's guard) — send() sets it
            //      true at ~2424, BEFORE persisting the user row at ~2645, and
            //      only clears it in the task epilogue, so the entire in-flight
            //      window is excluded in-process.
            //   2. `SessionActivityTracker.isActive` (checked below) — covers a
            //      second VM observing a session another VM is driving.
            //   3. This function only runs from loadSession() / the SKIP-LOAD
            //      re-enter — never mid-stream.
            //   4. The list cell re-checks `!vm.isProcessing && !trackerActive`
            //      before drawing the banner (CollectionViewMessageListV3 ~1462).
            // A cold start after a kill satisfies all four precisely because
            // the process that was processing no longer exists.
            let isUnansweredUserTurn = !allToolResults && !isContinueMessage
            isInterrupted = allToolResults || isContinueMessage || isUnansweredUserTurn
        } else if lastEntry.role == .assistant {
            let hasToolUse = lastEntry.parts.contains {
                if case .toolUse = $0 { return true }; return false
            }
            isInterrupted = hasToolUse
        } else {
            isInterrupted = false
        }
        if isInterrupted {
            // [T-ios-session-status-mismatch] Cross-check the tracker before
            // declaring "interrupted" — a live loop's DB tail looks identical
            // to a stopped one.
            if SessionActivityTracker.shared.isActive(sessionId) {
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail looks interrupted but tracker says active, skipping canResume=true")
            } else if UserAskCenter.shared.hasPendingAsk(inSession: sessionId) {
                // [T-user-ask] The tail is a user_ask waiting for its answer
                // (restored after a kill): the card resumes the run when it is
                // answered — a Resume button would only race it.
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail is a pending user_ask, no Resume")
            } else if !canResume {
                // [T-ios-group-pause-badge-restamp] This is a RE-DETECTION of an
                // interruption that already happened (possibly days ago) — the
                // persisted tail still looks unfinished. It is not a new entry
                // into the paused state, so the badge must keep its original
                // entry timestamp; otherwise merely opening or cold-start
                // scanning an old chat resets the group card's 24h freshness
                // window and a long-stale pause flags its group forever.
                isRedetectingInterruptedTail = true
                defer { isRedetectingInterruptedTail = false }
                canResume = true
                if let lastAssistant = messages.last, lastAssistant.role == .assistant {
                    self.committedBlockCount = lastAssistant.blocks.count
                }
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — detected interrupted agent loop, canResume=true, committedBlocks=\(self.committedBlockCount)")
            }
        } else if canResume {
            // Tail no longer looks interrupted (e.g. a normal turn completed
            // while the VM was cached) — clear canResume so the badge drops.
            canResume = false
            logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail NOT interrupted, clearing stale canResume")
        }
    }

    /// Old file_write records contain the file in the call's input. Only
    /// the first 200 lines are shown, even for multi-megabyte files.
    static func fileWritePreview(input: String) -> String? {
        guard let dict = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any],
              let content = dict["content"] as? String, !content.isEmpty else { return nil }
        let bytes = content.utf8
        var lines = 0
        for index in bytes.indices where bytes[index] == 0x0A {
            lines += 1
            if lines == 200 { return String(decoding: bytes[..<index], as: UTF8.self) }
        }
        return content
    }

    /// Apply tool results from a tool-result RawMessage onto an assistant ChatMessage's tool blocks.
    /// The merge loop only appends blocks. Earlier, terminal calls cannot
    /// consume another result, so the next row can resume at the cursor.
    static func applyToolResults(
        from raw: RawMessage, to assistant: ChatMessage,
        mediaResolver: (MediaRef) -> URL, startingAt start: Int
    ) -> Int {
        let toolResults: [ToolResult] = raw.parts.compactMap {
            if case .toolResult(let tr) = $0 { return tr }
            return nil
        }

        // Find unapplied tool blocks (those still showing placeholder content)
        var resultIdx = 0
        var cursor = start
        while resultIdx < toolResults.count && cursor < assistant.blocks.count {
            let block = assistant.blocks[cursor]
            cursor += 1

            let isToolBlock: Bool
            switch block.kind {
            case .shellTool, .fileReadTool, .fileWriteTool, .fileEditTool, .browserTool, .readImageTool, .memoryTool, .delegateTool, .userAskTool:
                isToolBlock = true
            default:
                isToolBlock = false
            }
            guard isToolBlock else { continue }

            // A tool block "needs update" when its status is still a non-terminal
            // seed (running / streaming) set by toChatMessage for a tool_use whose
            // tool_result hasn't been applied yet. Terminal statuses (.success,
            // .failed, .cancelled) mean the block was already finalized by an
            // earlier apply pass and must not be overwritten.
            let needsUpdate: Bool = {
                guard let status = block.toolStatus else { return false }
                switch status {
                case .running, .streaming: return true
                case .success, .failed, .cancelled: return false
                }
            }()
            guard needsUpdate else { continue }

            let tr = toolResults[resultIdx]
            resultIdx += 1
            // [T-tool-title-reminder] The one-time title note is for the model;
            // never show it on the card.
            let visibleOutput = ToolTitleReminder.stripForDisplay(tr.output)

            switch block.kind {
            case .shellTool(let cmd):
                block.content = visibleOutput
            case .browserTool, .readImageTool:
                block.content = visibleOutput
                if let ref = tr.mediaRef {
                    block.imageFilePath = mediaResolver(ref).path
                }
            default:
                block.content = visibleOutput
            }
            // Prefer the explicit persisted status (distinguishes cancelled from failed);
            // fall back to the success bool for rows written before the status field existed.
            switch tr.status {
            case "cancelled":
                block.toolStatus = .cancelled
            case "failed":
                block.toolStatus = .failed(message: tr.output.components(separatedBy: "\n").first ?? "Failed")
            case "success":
                block.toolStatus = .success
            default:
                block.toolStatus = tr.success
                    ? .success
                    : .failed(message: tr.output.components(separatedBy: "\n").first ?? "Failed")
            }

            // [T-tool-duration-restore] Restore the capsule's execution time from
            // the persisted snapshot. The live path stores it on the block
            // (AIChatViewModel+ConcurrentTools), and ToolSnapshot.duration is
            // persisted (ChatStore), but reload never copied it back — so the
            // capsule's "耗时" vanished after a session reload. Seed it here, on
            // the same finalize pass that sets status, so it survives reload.
            if let dur = tr.snapshot?.duration {
                block.toolDuration = dur
            }
        }
        return cursor
    }

}
