//
//  AIChatViewModel+PromptQueue.swift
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
    /// Resume queue processing after the user stopped the current task.
    func resumeQueueAfterCancel() {
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else {
                logger.info("📨[DRAIN] queue-resume superseded by another Stop during the settle wait — handing over")
                return
            }
            self.handleUserCancelledCleanup()
            self.userDidCancel = false
            self.canResume = false
            self.isProcessing = true
            self.beginBackgroundProcessing()
            logger.info("📨[DRAIN] Resuming queue in new task — \(self.promptQueue.count) prompt(s)")
            await self.drainQueuedPrompts()

            guard !Task.isCancelled else {
                logger.info("📨[DRAIN] queue-resume epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }

            if let sid = self.sessionId {
                let dbMessages = await ChatStore.shared.loadMessages(sessionId: sid)
                self.lastKnownDbSortOrder = dbMessages.last?.sortOrder ?? self.lastKnownDbSortOrder
                self.lastKnownDbCount = dbMessages.count
                self.lastKnownDbOrderHash = Self.computeOrderHash(of: dbMessages)
            }
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Start a drain when NO loop is running.
    func startDrainIfIdle(reason: String) {
        guard remoteDeviceId == nil else { return }
        guard !isProcessing, !isDrainingQueue, !isCompacting, !postCompactDrainPending else {
            logger.info("📨[DRAIN] startDrainIfIdle(\(reason)) skipped — isProcessing=\(self.isProcessing) draining=\(self.isDrainingQueue) compacting=\(self.isCompacting) postCompactPending=\(self.postCompactDrainPending)")
            return
        }
        guard !promptQueue.isEmpty else { return }
        logger.info("📨[DRAIN] startDrainIfIdle(\(reason)) — \(self.promptQueue.count) prompt(s), no loop running")
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.settlePendingStop(before: "startDrainIfIdle")
            self.userDidCancel = false
            self.canResume = false
            let batch = self.promptQueue
            self.programmaticSilentTurn = !batch.isEmpty && batch.allSatisfy { self.silentQueuedPromptIds.contains($0.id) }
            self.silentQueuedPromptIds.subtract(batch.map(\.id))
            self.isProcessing = true
            self.beginBackgroundProcessing()
            await self.drainQueuedPrompts()
            guard !Task.isCancelled else {
                logger.info("📨[DRAIN] idle-drain epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }
            if let sid = self.sessionId {
                let dbMessages = await ChatStore.shared.loadMessages(sessionId: sid)
                self.lastKnownDbSortOrder = dbMessages.last?.sortOrder ?? self.lastKnownDbSortOrder
                self.lastKnownDbCount = dbMessages.count
                self.lastKnownDbOrderHash = Self.computeOrderHash(of: dbMessages)
            }
            logger.info("📨[DRAIN] idle-drain DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Drain any queued prompts after an agent loop finishes.
    func drainQueuedPrompts() async {
        guard !self.isDrainingQueue else {
            logger.info("📨[DRAIN] Already draining in another task — skipping duplicate drain")
            self.drainRequestedWhileBusy = true
            return
        }
        self.isDrainingQueue = true
        defer {
            self.isDrainingQueue = false
            if self.drainRequestedWhileBusy {
                self.drainRequestedWhileBusy = false
                if !self.promptQueue.isEmpty {
                    self.startDrainIfIdle(reason: "drain-handover")
                }
            }
        }
        await drainQueuedPromptsInner()
    }

    /// The actual drain loop.
    private func drainQueuedPromptsInner() async {
        while !self.userDidCancel && !self.promptQueue.isEmpty {
            guard !Task.isCancelled else {
                logger.info("📨[DRAIN] Task cancelled — leaving \(self.promptQueue.count) prompt(s) in queue")
                break
            }
            guard let take = self.planQueueTake(at: .turnEnd) else { break }
            let queued = self.removeQueueTake(take)
            guard !queued.isEmpty else { continue }
            let drainReminder = self.scheduledReminder(for: take, delivered: queued, at: .turnEnd)
            if take.scheduledJobId != nil { self.toolLoopDetector.exemptNextCallForScheduledFire() }
            logger.info("📨[DRAIN] Draining \(queued.count) queued prompt(s) (scheduled=\(take.scheduledJobId?.prefix(8) ?? "-") coalesced=\(take.coalesced.count))")
            self.delegationResultsMuted = false

            let queuedIds = Set(queued.map(\.id))
            for msg in self.messages where msg.isQueued {
                if let pid = msg.queuedPromptId, queuedIds.contains(pid) {
                    msg.isQueued = false
                    NotificationCenter.default.post(name: .psycheUserAttachmentsMounted, object: msg.id)
                }
            }
            self.scrollToBottomSignal.send()

            let sid = self.sessionId ?? "unknown"
            let uploadsDir = Self.psycheUploadsDir(for: sid)
            let isoFmt = ISO8601DateFormatter()
            isoFmt.formatOptions = [.withInternetDateTime]
            let nowStr = isoFmt.string(from: Date())
            try? FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)

            var combinedParts: [AgentContentPart] = []
            var drainPastedParts: [String: [ContentPart]] = [:]
            for prompt in queued {
                if !prompt.attachments.isEmpty {
                    let (attParts, attMetas) = self.processAttachments(prompt.attachments, uploadsDir: uploadsDir, nowStr: nowStr)
                    combinedParts.append(contentsOf: attParts)
                    Self.cleanupAttachmentFiles(prompt.attachments)
                    if let chatMsg = self.messages.first(where: { $0.queuedPromptId == prompt.id }) {
                        chatMsg.attachments = attMetas
                        chatMsg.inputAttachments = []
                        NotificationCenter.default.post(name: .psycheUserAttachmentsMounted, object: chatMsg.id)
                    }
                }
                if !prompt.text.isEmpty {
                    if let consumed = await self.consumePastedDraft(prompt.text, sessionId: sid,
                                                                   plannedFileIds: prompt.pastePlan) {
                        combinedParts.append(.text(consumed.modelText))
                        drainPastedParts[consumed.modelText] = consumed.storedParts
                        if let chatMsg = self.messages.first(where: { $0.queuedPromptId == prompt.id }) {
                            let extra = consumed.liveCardMetas.filter { meta in
                                !chatMsg.attachments.contains(where: { $0.path == meta.path })
                            }
                            if !extra.isEmpty {
                                chatMsg.attachments.append(contentsOf: extra)
                                NotificationCenter.default.post(name: .psycheUserAttachmentsMounted,
                                                                object: chatMsg.id)
                            }
                        }
                    } else {
                        combinedParts.append(.text(prompt.text))
                    }
                }
            }

            if let drainReminder { combinedParts.append(.text(drainReminder)) }
            let queueAgentMsg = AgentMessage(role: .user, parts: combinedParts)
            let qIdx = self.agentHistory.count
            self.agentHistory.append(queueAgentMsg)
            // [T-edit-anchor-link] Every drained bubble links to the one entry.
            for msg in self.messages where msg.queuedPromptId.map(queuedIds.contains) == true {
                msg.historyAnchorId = queueAgentMsg.anchorId
            }
            if let pid = await self.persistAgentMessage(queueAgentMsg, pastedParts: drainPastedParts), qIdx < self.agentHistory.count {
                self.agentHistory[qIdx].dbMessageId = pid
            }

            do {
                try await self.runAgentLoop()
            } catch is CancellationError {
                logger.info("Agent loop (queued-drain) cancelled")
                self.finishStoppedTurn()
                break
            } catch {
                let rawDesc = String(describing: error)
                logger.error("Agent loop (queued-drain) error: \(rawDesc)")
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage((error as? LocalizedError)?.errorDescription ?? rawDesc)
                    let lastRoleStr = self.messages.last.map { "\($0.role)" } ?? "nil"
                    let lastBlocks = self.messages.last?.blocks.count ?? -1
                    let lastErr = self.messages.last?.error ?? "nil"
                    let tail3 = self.messages.suffix(3).map { "\($0.role)(\($0.blocks.count)blk err=\($0.error ?? "nil"))" }.joined(separator: " > ")
                    AppLogger(category: "StreamError").error("[StreamError] catch displayDesc=\"\(displayDesc.prefix(120))\" msgCount=\(self.messages.count) lastRole=\(lastRoleStr) lastBlocks=\(lastBlocks) lastErr=\(lastErr) tail=\(tail3)")
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        Task { await self.persistErrorInfo(displayDesc) }
                        AppLogger(category: "StreamError").error("[StreamError] → bubble path (set last.error)")
                    } else {
                        self.reportTurnFailure(displayDesc)
                        AppLogger(category: "StreamError").error("[StreamError] → banner path (carrier row + vm.errorMessage set)")
                    }
                }
                break
            }
        }

        // Yield once to let any last-moment enqueuePrompt() calls execute
        await Task.yield()
        if !Task.isCancelled && !self.userDidCancel && !self.promptQueue.isEmpty {
            logger.info("📨[DRAIN] Late arrivals after yield: \(self.promptQueue.count)")
            await drainQueuedPromptsInner()
        }
    }

    /// Drain any prompts the user queued mid-run and append them as ONE standalone user turn, then start a
    /// fresh assistant message so the next loop iteration produces a dedicated response.
    enum QueueInjection: Equatable {
        case none
        /// The user's follow-up(s) (or anything else that is not a scheduled fire).
        case prompts
        /// One scheduled job's fire (plus any coalesced older fires).
        case scheduledFire
    }

    func injectQueuedPromptsAsNewTurn(
        msgIdx: inout Int,
        committedBlockCount: inout Int,
        turnUsage: TokenUsage,
        at point: QueueDeliveryPoint
    ) async -> QueueInjection {
        guard let take = planQueueTake(at: point) else { return .none }
        let queued = removeQueueTake(take)
        guard !queued.isEmpty else { return .none }
        let reminder = scheduledReminder(for: take, delivered: queued, at: point)
        let queuedIds = Set(queued.map(\.id))
        for msg in messages where msg.isQueued {
            if let pid = msg.queuedPromptId, queuedIds.contains(pid) {
                msg.isQueued = false
                NotificationCenter.default.post(name: .psycheUserAttachmentsMounted, object: msg.id)
            }
        }

        let qSid = sessionId ?? "unknown"
        let qUploadsDir = Self.psycheUploadsDir(for: qSid)
        let qIsoFormatter = ISO8601DateFormatter()
        qIsoFormatter.formatOptions = [.withInternetDateTime]
        let qNowStr = qIsoFormatter.string(from: Date())
        try? FileManager.default.createDirectory(at: qUploadsDir, withIntermediateDirectories: true)

        var qCombinedParts: [AgentContentPart] = []
        var qPastedParts: [String: [ContentPart]] = [:]
        for prompt in queued {
            if !prompt.attachments.isEmpty {
                let (attParts, attMetas) = processAttachments(prompt.attachments, uploadsDir: qUploadsDir, nowStr: qNowStr)
                qCombinedParts.append(contentsOf: attParts)
                Self.cleanupAttachmentFiles(prompt.attachments)
                if let chatMsg = messages.first(where: { $0.queuedPromptId == prompt.id }) {
                    chatMsg.attachments = attMetas
                    chatMsg.inputAttachments = []
                    NotificationCenter.default.post(name: .psycheUserAttachmentsMounted, object: chatMsg.id)
                }
            }
            if !prompt.text.isEmpty {
                if let consumed = await consumePastedDraft(prompt.text, sessionId: qSid,
                                                           plannedFileIds: prompt.pastePlan) {
                    qCombinedParts.append(.text(consumed.modelText))
                    qPastedParts[consumed.modelText] = consumed.storedParts
                    if let chatMsg = messages.first(where: { $0.queuedPromptId == prompt.id }) {
                        let extra = consumed.liveCardMetas.filter { meta in
                            !chatMsg.attachments.contains(where: { $0.path == meta.path })
                        }
                        if !extra.isEmpty {
                            chatMsg.attachments.append(contentsOf: extra)
                            NotificationCenter.default.post(name: .psycheUserAttachmentsMounted,
                                                            object: chatMsg.id)
                        }
                    }
                } else {
                    qCombinedParts.append(.text(prompt.text))
                }
            }
        }

        guard !qCombinedParts.isEmpty else {
            logger.warning("injectQueuedPromptsAsNewTurn: \(queued.count) queued prompt(s) produced no content, skipping")
            return .none
        }
        if let reminder { qCombinedParts.append(.text(reminder)) }

        if agentHistory.last?.role == .user, take.scheduledJobId == nil {
            qCombinedParts.append(.text(RawMessage.queuedInterruptReminderText))
        }

        let queueMsg = AgentMessage(role: .user, parts: qCombinedParts)
        let queueIdx = agentHistory.count
        agentHistory.append(queueMsg)
        // [T-edit-anchor-link] Every injected bubble links to the one entry.
        for msg in messages where msg.queuedPromptId.map(queuedIds.contains) == true {
            msg.historyAnchorId = queueMsg.anchorId
        }
        if let pid = await persistAgentMessage(queueMsg, snapshots: [:], pastedParts: qPastedParts), queueIdx < agentHistory.count {
            agentHistory[queueIdx].dbMessageId = pid
        }
        if msgIdx < messages.count {
            for i in messages[msgIdx].blocks.indices {
                if case .text = messages[msgIdx].blocks[i].kind, !messages[msgIdx].blocks[i].content.isEmpty {
                    messages[msgIdx].blocks[i].cachedMarkdown = MarkdownContent(prepareMarkdownForRender(messages[msgIdx].blocks[i].content))
                    cacheAttributedString(for: messages[msgIdx].blocks[i])
                }
            }
            messages[msgIdx].isAwaitingModelResponse = false
            messages[msgIdx].usage = turnUsage
            publishContextUsage()
            messages[msgIdx].completedAt = Date()
        }
        delegationResultsMuted = false
        // Start a new assistant message so the next response appears below the queued user message
        messages.append(ChatMessage(role: .assistant, content: "", blocks: []))
        msgIdx = messages.count - 1
        committedBlockCount = 0
        self.committedBlockCount = 0
        self.prevCommittedBlockCount = 0   // [T-double-stop-empty-bubble] fresh bubble
        scrollToBottomSignal.send()
        logger.info("Injected \(queued.count) queued prompt(s) as new turn after tool loop, new msgIdx=\(msgIdx) point=\(point) scheduled=\(take.scheduledJobId?.prefix(8) ?? "-")")
        if take.scheduledJobId != nil { toolLoopDetector.exemptNextCallForScheduledFire() }
        return take.scheduledJobId != nil ? .scheduledFire : .prompts
    }
}
