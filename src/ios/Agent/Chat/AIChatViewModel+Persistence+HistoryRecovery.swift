import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Lightweight interrupted-loop tail check.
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
            if SessionActivityTracker.shared.isActive(sessionId) {
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail looks interrupted but tracker says active, skipping canResume=true")
            } else if UserAskCenter.shared.hasPendingAsk(inSession: sessionId) {
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail is a pending user_ask, no Resume")
            } else if !canResume {
                isRedetectingInterruptedTail = true
                defer { isRedetectingInterruptedTail = false }
                canResume = true
                if let lastAssistant = messages.last, lastAssistant.role == .assistant {
                    self.committedBlockCount = lastAssistant.blocks.count
                }
                logger.info("[SessionLoad] \(sessionId.prefix(8)) — detected interrupted agent loop, canResume=true, committedBlocks=\(self.committedBlockCount)")
            }
        } else if canResume {
            canResume = false
            logger.info("[SessionLoad] \(sessionId.prefix(8)) — tail NOT interrupted, clearing stale canResume")
        }
    }

    /// Recover original file content for a file_write tool from persisted ToolUse input.
    static func recoverFileWriteContent(for toolUseId: String, in messages: [RawMessage]) -> String? {
        for msg in messages {
            for part in msg.parts {
                if case .toolUse(let tu) = part, tu.toolUseId == toolUseId, tu.name == "file_write" {
                    guard let data = tu.input.data(using: .utf8),
                          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let content = dict["content"] as? String else { return nil }
                    return content
                }
            }
        }
        return nil
    }

    /// Apply tool results from a tool-result RawMessage onto an assistant ChatMessage's tool blocks.
    static func applyToolResults(from raw: RawMessage, to assistant: ChatMessage, mediaResolver: (MediaRef) -> URL) {
        let toolResults: [ToolResult] = raw.parts.compactMap {
            if case .toolResult(let tr) = $0 { return tr }
            return nil
        }

        var resultIdx = 0
        for block in assistant.blocks {
            guard resultIdx < toolResults.count else { break }

            let isToolBlock: Bool
            switch block.kind {
            case .shellTool, .fileReadTool, .fileWriteTool, .fileEditTool, .browserTool, .readImageTool, .memoryTool, .delegateTool, .userAskTool:
                isToolBlock = true
            default:
                isToolBlock = false
            }
            guard isToolBlock else { continue }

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

            if let dur = tr.snapshot?.duration {
                block.toolDuration = dur
            }
        }
    }

}
