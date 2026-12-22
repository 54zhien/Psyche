//
//  AIChatViewModel+TurnCompletion.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    func playCompletionHaptic() {
        guard !programmaticSilentTurn else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// Surface a turn failure that has no assistant bubble to attach to, in a form that SURVIVES leaving
    /// the session.
    func reportTurnFailure(_ displayDesc: String) {
        errorMessage = displayDesc
        let carrier = ChatMessage(role: .assistant, content: "", blocks: [])
        carrier.error = displayDesc
        messages.append(carrier)
        Task { await self.persistErrorInfo(displayDesc) }
    }

    /// Drop error banners that a newly starting turn has superseded, in memory and in the DB.
    func clearSupersededErrors(reason: String, keeping keep: ChatMessage? = nil) {
        var erroredRows: [ObjectIdentifier: Bool] = [:]
        for msg in messages where msg.error != nil {
            erroredRows[ObjectIdentifier(msg)] = true
            msg.error = nil
            msg.streamInterruptCount = 0
        }
        let clearedCount = erroredRows.count
        var removedCarriers = 0
        messages.removeAll { msg in
            guard erroredRows[ObjectIdentifier(msg)] == true else { return false }
            guard msg !== keep else { return false }
            let isEmptyCarrier = msg.role == .assistant
                && msg.blocks.isEmpty
                && msg.content.isEmpty
                && msg.usage == nil
            if isEmptyCarrier { removedCarriers += 1 }
            return isEmptyCarrier
        }
        errorMessage = nil
        guard clearedCount > 0 || removedCarriers > 0 else { return }
        logger.info("[StaleError] \(reason): cleared \(clearedCount) row error(s), removed \(removedCarriers) empty carrier row(s)")
        Task { await self.persistErrorInfo(nil) }
    }

    /// The epilogue of a turn that ended because it was cancelled.
    func settlePendingStop(before site: String) {
        guard userDidCancel else { return }
        logger.info("⏹️ settlePendingStop(\(site)): previous Stop not cleaned up yet — cleaning before the new turn")
        handleUserCancelledCleanup()
    }

    func finishStoppedTurn() {
        if !userDidCancel && Task.isCancelled {
            logger.info("⏹️ finishStoppedTurn: superseded turn ended after Stop — cleanup already done, live rows left alone")
            return
        }
        handleUserCancelledCleanup()
    }

    /// Handle post-cancellation cleanup on the assistant message.
    func handleUserCancelledCleanup() {
        let blockCount = (messages.last?.role == .assistant) ? messages.last!.blocks.count : -1
        let hasContent = (messages.last?.role == .assistant) ? messages.last!.blocks.contains(where: { !$0.content.isEmpty }) : false
        let lastRole = messages.last.map { $0.role == .assistant ? "assistant" : "user" } ?? "nil"
        let historyLastRole = agentHistory.last?.role.rawValue ?? "nil"
        logger.info("⏹️ handleUserCancelledCleanup userDidCancel=\(self.userDidCancel) lastRole=\(lastRole) blocks=\(blockCount) hasContent=\(hasContent) canResume=\(self.canResume) historyLast=\(historyLastRole)")
        dumpCandidateState("cleanup-ENTER")
        if userDidCancel {
            userDidCancel = false
            guard let candidateIdx = messages.lastIndex(where: { $0.role == .assistant }) else { return }
            let last = messages[candidateIdx]

            let lastHistoryIsToolResult = agentHistory.last?.role == .user
                && agentHistory.last?.parts.contains(where: { if case .toolResult = $0 { return true }; return false }) == true
            logger.info("⏹️[StopDiag] branch-decision lastHistoryIsToolResult=\(lastHistoryIsToolResult) → \(lastHistoryIsToolResult ? "Case 1 (tool cancel)" : "Case 2 (text/param cancel)")")
            if lastHistoryIsToolResult {
                for block in last.blocks {
                    if let status = block.toolStatus {
                        switch status {
                        case .streaming, .running:
                            block.toolStatus = .cancelled
                        default: break
                        }
                    }
                }

                let toolCancelStart = min(committedBlockCount, last.blocks.count)
                logger.info("⏹️[StopDiag] Case1 flush-scan range=[\(toolCancelStart)..<\(last.blocks.count)] (committed=\(self.committedBlockCount))")
                if toolCancelStart < last.blocks.count {
                    var tailTextParts: [AgentContentPart] = []
                    for i in toolCancelStart..<last.blocks.count {
                        let block = last.blocks[i]
                        if case .text = block.kind, !block.content.isEmpty {
                            tailTextParts.append(.text(block.content))
                            logger.info("⏹️[StopDiag]   Case1 flush-include block[\(i)] len=\(block.content.count)")
                        } else {
                            logger.info("⏹️[StopDiag]   Case1 flush-skip block[\(i)] (not non-empty text)")
                        }
                    }
                    if !tailTextParts.isEmpty {
                        tailTextParts.append(.text("<system-reminder>The user stopped this response. Content may be incomplete.</system-reminder>"))
                        let assistantMsg = AgentMessage(role: .assistant, parts: tailTextParts)
                        let asstIdx = agentHistory.count
                        agentHistory.append(assistantMsg)
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if let pid = await self.persistAgentMessage(assistantMsg), asstIdx < self.agentHistory.count {
                                self.agentHistory[asstIdx].dbMessageId = pid
                            }
                        }
                        self.prevCommittedBlockCount = self.committedBlockCount
                        self.committedBlockCount = last.blocks.count
                        logger.info("⏹️ Case 1: flushed \(tailTextParts.count) post-tool text part(s) to agentHistory before stopping")
                    }
                }

                canResume = true
                logger.info("⏹️ Case 1 (tool cancel): preserved \(last.blocks.count) blocks, canResume=true")
                dumpCandidateState("cleanup-EXIT-case1")
                return
            }

            let hasNonEmptyText = last.blocks.contains { block in
                if case .text = block.kind, !block.content.isEmpty { return true }
                return false
            }
            let hasAnyToolUse = last.blocks.contains { $0.toolStatus != nil }
            if !hasNonEmptyText, !hasAnyToolUse, prevCommittedBlockCount == 0 {
                logger.info("⏹️[StopDiag] Case0 REMOVING thinking-only placeholder at idx=\(candidateIdx) blocks=\(last.blocks.count) (no text, no tool_use, prevCommitted=0)")
                messages.remove(at: candidateIdx)
                dumpCandidateState("cleanup-EXIT-case0")
                return
            }

            last.blocks.removeAll { block in
                if case .streaming = block.toolStatus { return true }
                return false
            }

            for block in last.blocks {
                if case .running = block.toolStatus {
                    block.toolStatus = .cancelled
                }
            }

            let hasVisibleContent = last.blocks.contains(where: { !$0.content.isEmpty })

            logger.info("⏹️[StopDiag] Case2 hasVisibleContent=\(hasVisibleContent) prevCommitted=\(self.prevCommittedBlockCount) committed=\(self.committedBlockCount) blocks=\(last.blocks.count)")
            if hasVisibleContent {
                var textParts: [AgentContentPart] = []
                let safeStart = min(prevCommittedBlockCount, last.blocks.count)
                for i in safeStart..<last.blocks.count {
                    let block = last.blocks[i]
                    if case .text = block.kind, !block.content.isEmpty {
                        textParts.append(.text(block.content))
                    }
                }

                let histLastIsAsst = agentHistory.last?.role == .assistant
                logger.info("⏹️[StopDiag] Case2 collect textParts=\(textParts.count) safeStart=\(safeStart) histLastIsAsst=\(histLastIsAsst) → \(!textParts.isEmpty && !histLastIsAsst ? "WILL COMMIT" : "SKIP commit")")
                if !textParts.isEmpty, agentHistory.last?.role != .assistant {
                    textParts.append(.text("<system-reminder>The user stopped this response. Content may be incomplete.</system-reminder>"))
                    let assistantMsg = AgentMessage(role: .assistant, parts: textParts)
                    let asstIdx = agentHistory.count
                    agentHistory.append(assistantMsg)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let pid = await self.persistAgentMessage(assistantMsg), asstIdx < self.agentHistory.count {
                            self.agentHistory[asstIdx].dbMessageId = pid
                        }
                    }
                    logger.info("⏹️ Case 2: committed partial text (\(textParts.count) parts) with truncation marker to agentHistory")
                }

                self.prevCommittedBlockCount = self.committedBlockCount
                self.committedBlockCount = last.blocks.count

                canResume = true
                logger.info("⏹️ Case 2 (text cancel): preserved \(last.blocks.count) blocks, canResume=true")
            } else if prevCommittedBlockCount > 0 {
                logger.info("⏹️[StopDiag] Case2-branchB no-visible-content, prevCommitted=\(self.prevCommittedBlockCount)>0 → trim blocks[\(self.prevCommittedBlockCount)...], drop trailing asst history if present")
                if prevCommittedBlockCount < last.blocks.count {
                    last.blocks.removeSubrange(prevCommittedBlockCount...)
                }
                committedBlockCount = prevCommittedBlockCount
                if agentHistory.last?.role == .assistant {
                    agentHistory.removeLast()
                }
                canResume = true
                logger.info("⏹️ No visible content but prior iterations exist — canResume=true")
            } else {
                logger.warning("⏹️[StopDiag] Case2-branchC REMOVING empty candidate message at idx=\(candidateIdx) (no visible content, prevCommitted=0)")
                messages.remove(at: candidateIdx)
                if agentHistory.last?.role == .assistant {
                    agentHistory.removeLast()
                }
                logger.info("⏹️ Removed empty assistant message")
            }
            dumpCandidateState("cleanup-EXIT")
        } else {
            // Non-user cancellation (e.g. concurrency gate) — just remove empty message
            if let last = messages.last, last.role == .assistant,
               !last.blocks.contains(where: { !$0.content.isEmpty }) {
                messages.removeLast()
            }
        }
    }
}
