//
//  AIChatViewModel+Send.swift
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
    // MARK: - Send Message

    /// Parameter overrideText: the prompt to send, for callers that are not the composer (a job callback, a
    /// scheduled trigger, the CLI, a Shortcut).
    func send(overrideText: String? = nil) {
        settlePendingStop(before: "send")  // [T-stop-cleanup-before-new-turn]
        guard remoteDeviceId == nil else { return }
        let usingComposer = overrideText == nil

        turnStartedByRetry = false

        attachments.removeAll { $0.loadState != .ready }

        let text = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingAttachments = attachments
        #if DEBUG
        logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] send() text=\(text.count)ch attachments=\(pendingAttachments.count) isProcessing=\(self.isProcessing) sessionId=\(self.sessionId ?? "nil") draftId=\(self.draftId ?? "nil") inputText='\(String(self.inputText.prefix(30)))'")
        #else
        logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] send() text=\(text.count)ch attachments=\(pendingAttachments.count) isProcessing=\(self.isProcessing) sessionId=\(self.sessionId ?? "nil") draftId=\(self.draftId ?? "nil")")
        #endif
        if isRollingOverBotPart {
            if !text.isEmpty || !pendingAttachments.isEmpty {
                deferredRolloverSends.append((
                    text: text,
                    attachments: pendingAttachments,
                    fromComposer: usingComposer
                ))
                if usingComposer {
                    inputText = ""
                }
                attachments = []
                logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] send() deferred while Bot part rollover is in flight")
            } else {
                logger.warning("🔑DRAFT [vm=\(self.vmInstanceId)] send() ignored while Bot part rollover is in flight (empty)")
            }
            return
        }
        guard !text.isEmpty || !pendingAttachments.isEmpty, !isProcessing else {
            logger.warning("🔑DRAFT [vm=\(self.vmInstanceId)] send() GUARD FAILED — text.isEmpty=\(text.isEmpty) attachments.isEmpty=\(pendingAttachments.isEmpty) isProcessing=\(self.isProcessing)")
            return
        }

        resetReplyTTSEngine()
        hasClearedTTSForCurrentTurn = false

        if !text.isEmpty {
            SpeechRecognitionManager.saveInputModePreference(voiceUsedInComposition ? "voice" : "text")
        }

        if !text.isEmpty {
            Task.detached(priority: .background) {
                await TypedVocabularyBuilder.shared.buildIfNeeded()
            }
        }

        if skipCompactCheck {
            skipCompactCheck = false
        } else {
            replanTrim(site: "pre-send", allowCollapse: !contextPolicyAllowsAutoCompact())
            switch checkContextBeforeSend() {
            case .ok:
                break
            case .needsCompact:
                if !isHelper, let botId = activeBotId, sessionSource == "bot" {
                    logger.info("[Context] Near capacity on Bot main thread — rolling over to next part")
                    pendingSendText = text
                    pendingSendAttachments = pendingAttachments
                    pendingSendIsFromComposer = usingComposer
                    if usingComposer { inputText = "" }
                    attachments = []
                    rolloverBotSegmentOnExhaustedAndSend(botId: botId)
                    return
                }
                if sessionSource == "shortcut" || autoCompactEnabled || (!isHelper && activeBotId != nil) {
                    let reason = sessionSource == "shortcut"
                        ? "shortcut session"
                        : (autoCompactEnabled ? "autoCompactEnabled" : "bot infinite-chat")
                    logger.info("[Context] Near capacity — auto-compacting (\(reason))")
                    pendingSendText = text
                    pendingSendAttachments = pendingAttachments
                    pendingSendIsFromComposer = usingComposer
                    if usingComposer { inputText = "" }
                    attachments = []
                    compactAndSend()
                    return
                }
                pendingSendText = text
                pendingSendAttachments = pendingAttachments
                pendingSendIsFromComposer = usingComposer
                if usingComposer { inputText = "" }
                attachments = []
                showCompactBeforeSendPrompt = true
                logger.info("[Context] Near capacity — prompting user to compact before send")
                return
            case .exhausted:
                if sessionSource == "shortcut" {
                    logger.info("[Context] Exhausted — shortcut session cannot continue")
                    let errMsg = ChatMessage(role: .assistant, content: "", blocks: [])
                    errMsg.error = AppLocalized("Context full. Start a new session to continue.")
                    messages.append(errMsg)
                    return
                }
                if !isHelper, let botId = activeBotId, sessionSource == "bot" {
                    pendingSendText = text
                    pendingSendAttachments = pendingAttachments
                    pendingSendIsFromComposer = usingComposer
                    if usingComposer { inputText = "" }
                    attachments = []
                    logger.info("[Context] Exhausted on Bot main thread — rolling over to next part")
                    rolloverBotSegmentOnExhaustedAndSend(botId: botId)
                    return
                }
                if !isHelper, let botId = activeBotId {
                    pendingSendText = text
                    pendingSendAttachments = pendingAttachments
                    pendingSendIsFromComposer = usingComposer
                    if usingComposer { inputText = "" }
                    attachments = []
                    let hasCompactableTurns = messages.filter {
                        $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory && !$0.isQueued
                    }.count > 1
                    if hasCompactableTurns {
                        logger.info("[Context] Exhausted on Bot session — auto-compacting in-thread before send")
                        compactAndSend()
                    } else {
                        logger.info("[Context] Exhausted on Bot session with no compactable turns — rolling over to next segment")
                        rolloverBotSegmentOnExhaustedAndSend(botId: botId)
                    }
                    return
                }
                pendingSendText = text
                pendingSendAttachments = pendingAttachments
                pendingSendIsFromComposer = usingComposer
                if usingComposer { inputText = "" }
                attachments = []
                showContextExhaustedPrompt = true
                logger.info("[Context] Exhausted — prompting user to start new session or clear chat")
                return
            }
        }

        if !programmaticSilentTurn {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        autoRetryAttempt = 0
        autoRetryCountdown = 0
        canResume = false
        committedBlockCount = 0
        prevCommittedBlockCount = 0
        userDidCancel = false
        delegationResultsMuted = false

        if usingComposer { inputText = "" }

        if editingMessageIndex != nil {
            let editIdx = resolveEditedBubbleIndex()
            clearEditingState()
            if let editIdx {
                cutAtUserBubble(editIdx, keepBubble: false, site: "edit")
                let persistedKeepCount = agentHistory.count
                let hasMarker = cachedLatestMarker != nil
                logger.info("[DeleteAfter] edit path: sid=\(sessionId?.prefix(8) ?? "nil") keepCount=\(persistedKeepCount) hasMarker=\(hasMarker)")
                if let sessionId {
                    Task { await ChatStore.shared.deleteMessagesAfter(sessionId: sessionId, keepCount: persistedKeepCount) }
                }
                rebuildToolSnapshotsFromMessages()
                logger.info("✏️ send() edit applied: truncated to \(self.messages.count) messages, \(self.agentHistory.count) history entries")
            } else {
                logger.warning("[BubbleSpan] edit: edited bubble no longer found — sending as a new message")
            }
        }

        for msg in messages where msg.role == .assistant {
            for block in msg.blocks {
                if let status = block.toolStatus {
                    switch status {
                    case .streaming, .running:
                        block.toolStatus = .cancelled
                    default: break
                    }
                }
            }
        }

        let pastePlanned = planPastedCards(for: text)
        let displayText = text.isEmpty && pendingAttachments.isEmpty ? "" : text
        let userMsg = ChatMessage(role: .user, content: displayText)
        userMsg.awaitingHistoryEntry = true
        userMsg.attachments = pastePlanned.metas
        userMsg.inputAttachments = pendingAttachments
        messages.append(userMsg)

        clearAttachments()
        scrollToBottomSignal.send()

        isProcessing = true
        errorMessage = nil
        logger.info("🔄SESSION [vm=\(self.vmInstanceId)] send START session=\(self.sessionId ?? "nil")")

        ensureKernelBooted()
        beginBackgroundProcessing()

        currentTask = Task { [weak self] in
            guard let self else { return }

            await self.ensureSession()

            if let sid = self.sessionId, self.isProcessing {
                SessionActivityTracker.shared.setActive(sid, source: "vm=\(self.vmInstanceId) send/ensureSession draft→real")
            }

            let fm = FileManager.default
            let sid = self.sessionId ?? "unknown"
            let uploadsDir = Self.psycheUploadsDir(for: sid)
            try? fm.createDirectory(at: uploadsDir, withIntermediateDirectories: true)

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime]
            let now = Date()
            let nowStr = isoFormatter.string(from: now)

            var attachmentMetas: [AttachmentMeta] = []
            var userParts: [AgentContentPart] = []

            let inlineBudget = Self.kImageContextKeepCount
            var inlinedImages = 0
            var cumulativeImageBytes = 0

            logger.info("📎[SEND-ASYNC] Processing \(pendingAttachments.count) attachments, uploadsDir=\(uploadsDir.path), imageBudget=\(inlineBudget) byteBudget=\(Self.kMessageImageMaxBytes)")
            for (i, attachment) in pendingAttachments.enumerated() {
                let fileExists = fm.fileExists(atPath: attachment.cacheURL.path)
                logger.info("📎[SEND-ASYNC] attachment[\(i)] kind=\(String(describing: attachment.kind)) file=\(attachment.fileName) cacheExists=\(fileExists)")

                guard fileExists else {
                    logger.error("📎[SEND-ASYNC]   FAILED — source missing at \(attachment.cacheURL.path)")
                    continue
                }

                let attrs = try? fm.attributesOfItem(atPath: attachment.cacheURL.path)
                let fileDate: Date = (attrs?[.modificationDate] as? Date) ?? now
                let fileSize = (attrs?[.size] as? Int) ?? 0

                let safeName = Self.uniqueFileName(for: attachment.fileName, in: uploadsDir)
                let destURL = uploadsDir.appendingPathComponent(safeName)
                do {
                    try fm.copyItem(at: attachment.cacheURL, to: destURL)
                } catch {
                    logger.error("📎[SEND-ASYNC]   FAILED to copy \(attachment.cacheURL.lastPathComponent) → \(destURL.path): \(error.localizedDescription)")
                    continue
                }
                try? fm.setAttributes([.creationDate: fileDate, .modificationDate: fileDate], ofItemAtPath: destURL.path)
                let linuxPath = "/var/psyche/attachments/uploads/\(safeName)"
                let meta = AttachmentMeta(path: linuxPath, size: fileSize, modified: fileDate)
                attachmentMetas.append(meta)
                logger.info("📎[SEND-ASYNC]   saved \(safeName): \(fileSize) bytes → \(linuxPath)")

                guard attachment.kind == .image else { continue }
                guard let data = try? Data(contentsOf: attachment.cacheURL) else {
                    logger.error("📎[SEND-ASYNC]   image load failed (kept on disk) \(attachment.cacheURL.path)")
                    continue
                }

                if attachment.kind == .image {
                    if inlinedImages < inlineBudget {
                        let ext = attachment.cacheURL.pathExtension.lowercased()
                        let inline = await MainActor.run { Self.inlineAttachmentImage(data, ext: ext, route: .send) }
                        let resized = inline.resized
                        let compressed = inline.final
                        let compressedB64 = Self.estimatedBase64Length(compressed.count)
                        let stillOversize = compressedB64 > Self.kPerImageMaxBytes
                        let wouldOverflowMessage = Self.attachmentImageOverflowsMessage(cumulativeImageBytes: cumulativeImageBytes, compressedB64: compressedB64)
                        if wouldOverflowMessage {
                            let placeholder = Self.imagePlaceholderText(data: data, originalPath: linuxPath, snapshotPath: nil)
                            userParts.append(.text(placeholder))
                            logger.warning("📎[SEND-ASYNC]   image \(i) dropped to placeholder — cumulative \(cumulativeImageBytes) + this \(compressedB64) (base64 of \(compressed.count) raw) > \(Self.kMessageImageMaxBytes) message budget")
                        } else {
                            let mime = inline.mimeType
                            userParts.append(.text("[attached image: \(linuxPath)]"))
                            userParts.append(.imageData(data: compressed, mimeType: mime, linuxPath: linuxPath))
                            inlinedImages += 1
                            cumulativeImageBytes += compressedB64
                            logger.info("📎[SEND-ASYNC]   image \(inlinedImages)/\(inlineBudget) inlined: orig=\(data.count) resized=\(resized.count) final=\(compressed.count) base64=\(compressedB64) cumulative=\(cumulativeImageBytes)/\(Self.kMessageImageMaxBytes) mime=\(mime) stillOversize=\(stillOversize)")
                            if stillOversize {
                                logger.warning("📎[SEND-ASYNC]   image \(i) still over per-image budget after compression ladder — Provider may 413; sent anyway")
                            }
                        }
                    } else {
                        let placeholder = Self.imagePlaceholderText(data: data, originalPath: linuxPath, snapshotPath: nil)
                        userParts.append(.text(placeholder))
                        logger.info("📎[SEND-ASYNC]   image not inlined (count budget \(inlineBudget) exhausted), placeholder for \(linuxPath)")
                    }
                }
            }

            Self.cleanupAttachmentFiles(pendingAttachments)

            await MainActor.run {
                userMsg.attachments = attachmentMetas + pastePlanned.metas
                if !attachmentMetas.isEmpty {
                    NotificationCenter.default.post(name: .psycheUserAttachmentsMounted,
                                                    object: userMsg.id)
                }
            }

            if !attachmentMetas.isEmpty {
                var xml = "<user-attached-files>\n"
                for meta in attachmentMetas {
                    xml += "  <file path=\"\(meta.path)\" url=\"\(meta.psycheURL)\" size=\"\(meta.size)\" modified=\"\(nowStr)\" />\n"
                }
                xml += "</user-attached-files>"
                userParts.append(.text(xml))
            }

            let totalImageAttachments = pendingAttachments.filter { $0.kind == .image }.count
            if totalImageAttachments > inlinedImages {
                let omitted = totalImageAttachments - inlinedImages
                userParts.append(.text(
                    "<system-reminder>Only \(inlinedImages) of \(totalImageAttachments) images are inlined above."
                    + " The remaining \(omitted) are saved to disk — use read_image to view them."
                    + " To stay within the context image limit (\(Self.kImageContextKeepCount)),"
                    + " process images in batches: read a batch, analyze, then summarize your findings"
                    + " before reading the next batch.</system-reminder>"
                ))
            }

            var pastedStoredParts: [String: [ContentPart]] = [:]
            if !text.isEmpty {
                if let consumed = await self.consumePastedDraft(text, sessionId: sid,
                                                               plannedFileIds: pastePlanned.plan) {
                    userParts.append(.text(consumed.modelText))
                    pastedStoredParts[consumed.modelText] = consumed.storedParts
                    let extra = consumed.liveCardMetas.filter { meta in
                        !pastePlanned.metas.contains(where: { $0.path == meta.path })
                    }
                    if !extra.isEmpty {
                        await MainActor.run {
                            userMsg.attachments.append(contentsOf: extra)
                            NotificationCenter.default.post(name: .psycheUserAttachmentsMounted,
                                                            object: userMsg.id)
                        }
                    }
                } else {
                    userParts.append(.text(text))
                }
            }
            if self.abandonedPendingSendIds.remove(userMsg.id) != nil {
                logger.info("[BubbleSpan] send: bubble removed before its history entry landed — dropping the stale turn")
                return
            }
            let userMessage = AgentMessage(role: .user, parts: userParts)
            self.agentHistory.append(userMessage)
            userMsg.historyAnchorId = userMessage.anchorId
            userMsg.awaitingHistoryEntry = false

            if let persistedId = await self.persistAgentMessage(userMessage, pastedParts: pastedStoredParts),
               let i = self.agentHistory.firstIndex(where: { $0.anchorId == userMessage.anchorId }) {
                self.agentHistory[i].dbMessageId = persistedId
            }

            while self.kernelStatus == .booting {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            if case .failed(let msg) = self.kernelStatus {
                self.errorMessage = "Kernel not available: \(msg)"
                self.isProcessing = false
                self.endBackgroundProcessing()
                return
            }

            guard let slotLease = await self.acquireSessionSlot(sid) else { return }
            defer { SessionConcurrencyManager.shared.release(slotLease) }

            do {
                try await self.runAgentLoop()
            } catch is CancellationError {
                logger.info("Agent loop cancelled")
                self.finishStoppedTurn()
            } catch {
                let rawDesc = String(describing: error)
                logger.error("Agent loop error: \(rawDesc)")
                if let llmErr = error as? LLMError {
                    logger.error("Agent loop LLMError detail: \(llmErr.errorDescription ?? "nil")")
                }
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage((error as? LocalizedError)?.errorDescription ?? rawDesc)
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        last.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }
                        for block in last.blocks {
                            if case .streaming = block.toolStatus { block.toolStatus = .cancelled }
                            else if case .running = block.toolStatus { block.toolStatus = .cancelled }
                        }
                        Task { await self.persistErrorInfo(displayDesc) }
                    } else {
                        self.reportTurnFailure(displayDesc)
                    }
                }
            }
            if self.userDidCancel { self.handleUserCancelledCleanup() }

            guard !Task.isCancelled else {
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] send epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }

            await self.drainQueuedPrompts()

            if let sid = self.sessionId {
                let dbMessages = await ChatStore.shared.loadMessages(sessionId: sid)
                self.lastKnownDbSortOrder = dbMessages.last?.sortOrder ?? self.lastKnownDbSortOrder
                self.lastKnownDbCount = dbMessages.count
                self.lastKnownDbOrderHash = Self.computeOrderHash(of: dbMessages)
            }

            logger.info("🔄SESSION [vm=\(self.vmInstanceId)] send DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Retry the next agent loop iteration (continue from where the error occurred, keeping all previously
    /// completed tool blocks and conversation history).
    func retry() {
        settlePendingStop(before: "retry")  // [T-stop-cleanup-before-new-turn]
        guard !isProcessing else { return }
        guard let lastMsg = messages.last, lastMsg.role == .assistant else { return }

        turnStartedByRetry = true

        autoRetryAttempt = 0
        autoRetryCountdown = 0
        canResume = false
        userDidCancel = false
        delegationResultsMuted = false


        clearCompactStatusRows()

        if let staleDbId = agentHistory.last(where: { $0.role == .assistant && $0.dbMessageId != nil })?.dbMessageId {
            Task { await ChatStore.shared.updateMessageErrorInfo(messageId: staleDbId, errorInfo: nil) }
            logger.info("[ErrorPersist] retry() clearing persisted error_info on msg=\(staleDbId.prefix(8))")
        }

        AppLogger(category: "RetryDiag").info("[RetryDiag] retry() pre-trim committedBlockCount=\(self.committedBlockCount) blocks=\(lastMsg.blocks.count) kinds=[\(lastMsg.blocks.map { $0.kind == .text ? "t\($0.content.isEmpty ? "0" : "\($0.content.count)")" : "tool(\($0.toolStatus.map { String(describing: $0) } ?? "nil"))" }.joined(separator: ","))]")
        Self.clearUncommittedStreamTail(lastMsg, committedBlockCount: committedBlockCount)
        lastMsg.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }

        if agentHistory.last?.role == .assistant {
            agentHistory.removeLast()
        }

        var allRetryToolUseIds = Set<String>()
        for msg in agentHistory { for part in msg.parts {
            if case .toolUse(let id, _, _, _) = part { allRetryToolUseIds.insert(id) }
        }}
        for i in (0..<agentHistory.count).reversed() {
            guard agentHistory[i].role == .user else { continue }
            let cleaned = agentHistory[i].parts.filter { part in
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part { return allRetryToolUseIds.contains(id) }
                return true
            }
            if cleaned.isEmpty { agentHistory.remove(at: i) }
            else if cleaned.count < agentHistory[i].parts.count {
                agentHistory[i].parts = cleaned
            }
        }

        clearSupersededErrors(reason: "retry", keeping: lastMsg)
        let existingMsgIdx = messages.count - 1
        let existingBlockCount = lastMsg.blocks.count
        isProcessing = true
        isNearBottom = true
        forceScrollToBottom.send()

        ensureKernelBooted()
        beginBackgroundProcessing()

        currentTask = Task { [weak self] in
            guard let self else { return }

            while self.kernelStatus == .booting {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if case .failed(let msg) = self.kernelStatus {
                self.errorMessage = "Kernel not available: \(msg)"
                self.isProcessing = false
                self.endBackgroundProcessing()
                return
            }

            let retrySid = self.sessionId ?? "unknown"
            guard let slotLease = await self.acquireSessionSlot(retrySid) else { return }
            defer { SessionConcurrencyManager.shared.release(slotLease) }

            do {
                try await self.runAgentLoop(resumingAt: existingMsgIdx, committedBlocks: existingBlockCount)
            } catch is CancellationError {
                logger.info("Agent loop cancelled (retry)")
                self.finishStoppedTurn()
            } catch {
                let rawDesc = String(describing: error)
                logger.error("Agent loop error (retry): \(rawDesc)")
                if let llmErr = error as? LLMError {
                    logger.error("Agent loop LLMError detail: \(llmErr.errorDescription ?? "nil")")
                }
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage((error as? LocalizedError)?.errorDescription ?? rawDesc)
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        Task { await self.persistErrorInfo(displayDesc) }
                        last.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }
                        for block in last.blocks {
                            if case .streaming = block.toolStatus { block.toolStatus = .cancelled }
                            else if case .running = block.toolStatus { block.toolStatus = .cancelled }
                        }
                    } else {
                        self.reportTurnFailure(displayDesc)
                    }
                }
            }
            if self.userDidCancel { self.handleUserCancelledCleanup() }
            guard !Task.isCancelled else {
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] retry epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }
            await self.drainQueuedPrompts()
            logger.info("🔄SESSION [vm=\(self.vmInstanceId)] retry DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Resume an interrupted agent loop.
    func resume() {
        settlePendingStop(before: "resume")  // [T-stop-cleanup-before-new-turn]
        guard !isProcessing, canResume else { return }
        guard let lastMsg = messages.last else { return }
        if lastMsg.role != .assistant {
            guard lastMsg.role == .user else { return }
            resumeUnansweredUserTurn()
            return
        }

        turnStartedByRetry = true

        canResume = false
        userDidCancel = false
        delegationResultsMuted = false

        if committedBlockCount < lastMsg.blocks.count {
            logger.info("⏹️[StopDiag] resume() pre-trim committed=\(self.committedBlockCount) blocks=\(lastMsg.blocks.count) — preserving committed text/tools via clearUncommittedStreamTail")
            Self.clearUncommittedStreamTail(lastMsg, committedBlockCount: committedBlockCount)
        } else {
            logger.info("⏹️[StopDiag] resume() no trim (committed=\(self.committedBlockCount) >= blocks=\(lastMsg.blocks.count))")
        }

        for block in lastMsg.blocks {
            if block.toolStatus == nil, block.kind != .text {
                block.toolStatus = .cancelled
            }
        }

        if agentHistory.last?.role == .assistant {
            let continueMsg = AgentMessage(role: .user, parts: [
                .text("<system-reminder>The user stopped the previous response but now wants to continue. Pick up exactly where you left off.</system-reminder>")
            ])
            let continueIdx = agentHistory.count
            agentHistory.append(continueMsg)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let pid = await self.persistAgentMessage(continueMsg), continueIdx < self.agentHistory.count {
                    self.agentHistory[continueIdx].dbMessageId = pid
                }
            }
        }

        clearSupersededErrors(reason: "resume", keeping: lastMsg)
        let existingMsgIdx = messages.count - 1
        let existingBlockCount = lastMsg.blocks.count
        isProcessing = true

        ensureKernelBooted()
        beginBackgroundProcessing()

        currentTask = Task { [weak self] in
            guard let self else { return }

            while self.kernelStatus == .booting {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if case .failed(let msg) = self.kernelStatus {
                self.errorMessage = "Kernel not available: \(msg)"
                self.isProcessing = false
                self.endBackgroundProcessing()
                return
            }

            let resumeSid = self.sessionId ?? "unknown"
            guard let slotLease = await self.acquireSessionSlot(resumeSid) else { return }
            defer { SessionConcurrencyManager.shared.release(slotLease) }

            do {
                try await self.runAgentLoop(resumingAt: existingMsgIdx, committedBlocks: existingBlockCount)
            } catch is CancellationError {
                logger.info("Agent loop cancelled (resume)")
                self.finishStoppedTurn()
            } catch {
                let rawDesc = String(describing: error)
                logger.error("Agent loop error (resume): \(rawDesc)")
                if let llmErr = error as? LLMError {
                    logger.error("Agent loop LLMError detail: \(llmErr.errorDescription ?? "nil")")
                }
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage((error as? LocalizedError)?.errorDescription ?? rawDesc)
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        Task { await self.persistErrorInfo(displayDesc) }
                        last.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }
                        for block in last.blocks {
                            if case .streaming = block.toolStatus { block.toolStatus = .cancelled }
                            else if case .running = block.toolStatus { block.toolStatus = .cancelled }
                        }
                    } else {
                        self.reportTurnFailure(displayDesc)
                    }
                }
            }
            if self.userDidCancel { self.handleUserCancelledCleanup() }
            guard !Task.isCancelled else {
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] resume epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }
            await self.drainQueuedPrompts()
            await self.refreshDbBaselineFromStore()
            logger.info("🔄SESSION [vm=\(self.vmInstanceId)] resume DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// that never got one.
    func resumeUnansweredUserTurn(afterHiddenNudge: Bool = false) {
        settlePendingStop(before: "resumeUnansweredUserTurn")  // [T-stop-cleanup-before-new-turn]
        if !afterHiddenNudge {
            guard let lastUser = messages.last, lastUser.role == .user else { return }
        }
        logger.info("[OrphanTail] resume on unanswered user turn — requesting a fresh reply session=\(self.sessionId ?? "nil") history=\(self.agentHistory.count)")

        turnStartedByRetry = true

        canResume = false
        userDidCancel = false
        delegationResultsMuted = false
        errorMessage = nil
        committedBlockCount = 0
        isProcessing = true
        isNearBottom = true
        forceScrollToBottom.send()

        ensureKernelBooted()
        beginBackgroundProcessing()

        currentTask = Task { [weak self] in
            guard let self else { return }

            while self.kernelStatus == .booting {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if case .failed(let msg) = self.kernelStatus {
                self.errorMessage = "Kernel not available: \(msg)"
                self.isProcessing = false
                self.endBackgroundProcessing()
                return
            }

            let sid = self.sessionId ?? "unknown"
            guard let slotLease = await self.acquireSessionSlot(sid) else { return }
            defer { SessionConcurrencyManager.shared.release(slotLease) }

            do {
                try await self.runAgentLoop()
            } catch is CancellationError {
                logger.info("Agent loop cancelled (orphan-tail resume)")
                self.finishStoppedTurn()
            } catch {
                let rawDesc = String(describing: error)
                logger.error("Agent loop error (orphan-tail resume): \(rawDesc)")
                if self.turnWasStopped {   // [T-stop-queued-cancel-error]
                    self.finishStoppedTurn()
                } else {
                    let displayDesc = Self.friendlyErrorMessage((error as? LocalizedError)?.errorDescription ?? rawDesc)
                    if let last = self.messages.last(where: { $0.role == .assistant }) {
                        last.error = displayDesc
                        Task { await self.persistErrorInfo(displayDesc) }
                        last.blocks.removeAll { $0.kind == .text && $0.content.isEmpty }
                    } else {
                        self.reportTurnFailure(displayDesc)
                    }
                }
            }
            if self.userDidCancel { self.handleUserCancelledCleanup() }
            guard !Task.isCancelled else {
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] orphan-tail resume epilogue skipped (task cancelled) session=\(self.sessionId ?? "nil")")
                return
            }
            await self.drainQueuedPrompts()
            logger.info("🔄SESSION [vm=\(self.vmInstanceId)] orphan-tail resume DONE session=\(self.sessionId ?? "nil")")
            self.playCompletionHaptic()
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Retry from a specific user message: roll back UI and history to the state just after that user
    /// message was sent, then re-run the agent loop.
    static func isUserBubbleEntry(_ entry: AgentMessage) -> Bool {
        guard entry.role == .user else { return false }
        var hasVisibleText = false
        var hasSyntheticText = false
        var hasNonToolPayload = false
        for part in entry.parts {
            switch part {
            case .text(let t):
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                if trimmed.hasPrefix("<system-reminder>") || trimmed.hasPrefix("[Browser takeover]") || trimmed.hasPrefix("<bot-handoff>") {
                    hasSyntheticText = true
                } else {
                    hasVisibleText = true
                }
            case .imageData:
                hasNonToolPayload = true
            case .toolUse, .toolResult:
                continue
            }
        }
        return hasVisibleText || (hasNonToolPayload && !hasSyntheticText)
    }
}

// MARK: - One attached image -> what the model is sent [T-image-real-seams]

// BEGIN InlineAttachmentImage
/// Which user-attachment path an image is inlined on.
enum AttachmentInlineRoute {
    case send
    case queue
}

/// The bytes and MIME type an attached image is inlined with.
struct AttachmentInlineImage {
    /// After the 2000 px long-edge resize, or the original bytes when the image was already within it (or
    /// could not be decoded).
    let resized: Data
    /// What goes to the model: the compressor ladder's output on `.send`, `resized` on `.queue`.
    let final: Data
    let mimeType: String
}

extension AIChatViewModel {
    /// Resize, (send route only) compress under the per-image budget, and pick the MIME type for one
    /// attached image. `ext` is the attachment file's lowercased path extension.
    static func inlineAttachmentImage(_ data: Data, ext: String, route: AttachmentInlineRoute) -> AttachmentInlineImage {
        let resized = Self.resizedImageData(data, maxLongEdge: 2000) ?? data
        switch route {
        case .send:
            let perImageRawTarget = Self.rawBytesForBase64Budget(Self.kPerImageMaxBytes)
            let compressed = Self.compressedImageDataUnderBudget(resized, targetMaxBytes: perImageRawTarget).data
            let mime: String
            if compressed.count != data.count {
                mime = "image/jpeg"
            } else {
                switch ext {
                case "png":  mime = "image/png"
                case "gif":  mime = "image/gif"
                case "webp": mime = "image/webp"
                default:     mime = "image/jpeg"
                }
            }
            return AttachmentInlineImage(resized: resized, final: compressed, mimeType: mime)
        case .queue:
            let mime: String
            switch ext {
            case "png": mime = resized.count == data.count ? "image/png" : "image/jpeg"
            case "gif": mime = "image/gif"
            case "webp": mime = "image/webp"
            default: mime = "image/jpeg"
            }
            return AttachmentInlineImage(resized: resized, final: resized, mimeType: mime)
        }
    }

    /// Send route's per-message budget, in base64 bytes: would inlining an image of `compressedB64` push
    /// the message past `kMessageImageMaxBytes`?
    static func attachmentImageOverflowsMessage(cumulativeImageBytes: Int, compressedB64: Int) -> Bool {
        (cumulativeImageBytes + compressedB64) > Self.kMessageImageMaxBytes
    }
}
// END InlineAttachmentImage

extension AIChatViewModel {
    /// The concurrency gate every agent-loop entry (send / retry / resume / retry-from-message) passes
    /// before running.
    func acquireSessionSlot(_ sid: String) async -> SessionSlotLease? {
        let concurrency = SessionConcurrencyManager.shared
        let exempt = helperConfig != nil
        self.isSuspended = !exempt && concurrency.runningSessions.count >= concurrency.maxConcurrent
        do {
            let lease = try await concurrency.acquire(sessionId: sid, exempt: exempt)
            self.isSuspended = false
            return lease
        } catch {
            self.isSuspended = false
            self.isProcessing = false
            self.endBackgroundProcessing()
            return nil
        }
    }

    /// [WP-6C] Roll over a Bot session when context is near capacity / exhausted, seeding the next part
    /// with a deterministic summary, recent messages, and a pointer to earlier parts (DS-Bot
    /// handoff-package parity).
    private func rolloverBotSegmentOnExhaustedAndSend(botId: String) {
        let text = pendingSendText ?? ""
        let atts = pendingSendAttachments
        let fromComposer = pendingSendIsFromComposer
        pendingSendText = nil
        pendingSendAttachments = []
        pendingSendIsFromComposer = false

        let entries = botReplayEntries(from: agentHistory, previousSummary: cachedLatestMarker?.summary)
        let summary = (try? BotCompactionSummary.deterministicSummary(entries)) ?? ""
        createBotPartWithHandoff(
            botId: botId,
            entries: entries,
            summary: summary,
            sendText: text,
            attachments: atts,
            fromComposer: fromComposer,
            restoreDraftOnFailure: true
        )
    }

    /// Shared path for automatic rollover and manual `/new-part`: creates the next main segment, seeds the
    /// handoff package, navigates to it, and optionally sends the pending composer text there.
    @MainActor
    func createBotPartWithHandoff(
        botId: String,
        entries: [BotReplayEntry],
        summary: String,
        sendText: String? = nil,
        attachments atts: [InputAttachment] = [],
        fromComposer: Bool = false,
        restoreDraftOnFailure: Bool = false
    ) {
        if isRollingOverBotPart {
            if restoreDraftOnFailure {
                if fromComposer {
                    self.inputText = sendText ?? ""
                    self.attachments = atts
                }
            } else {
                self.errorMessage = "A new part is already being created. Please wait a moment."
            }
            return
        }
        isRollingOverBotPart = true
        let previousSessionId = sessionId
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRollingOverBotPart = false }
            let existing = await BotStore.shared.listSegments(for: botId)
            let mainSegments = existing.filter { $0.source == "bot" }
            let matchedPrevious = previousSessionId.flatMap { id in
                mainSegments.first { $0.id == id }
            }
            let previous = matchedPrevious
                ?? mainSegments.max { $0.effectiveSegmentIndex < $1.effectiveSegmentIndex }
            let previousIndex = previous?.effectiveSegmentIndex ?? 1
            let descriptors = mainSegments
                .filter { $0.effectiveSegmentIndex <= previousIndex }
                .sorted { $0.effectiveSegmentIndex < $1.effectiveSegmentIndex }
                .map { segment in
                    BotPartDescriptor(
                        index: segment.effectiveSegmentIndex,
                        title: segment.title ?? "",
                        sessionId: segment.id,
                        isArchived: segment.isArchivedBotSegment
                    )
                }
            let handoff = BotCompactionSummary.handoffText(
                summary: summary,
                recentEntries: entries,
                previousPartIndex: previousIndex,
                earlierParts: descriptors
            )

            guard let newSession = await BotStore.shared.startNewSegment(for: botId) else {
                if restoreDraftOnFailure {
                    self.showContextExhaustedPrompt = true
                } else {
                    self.errorMessage = "Could not start a new part. Please try again."
                }
                let deferredSends = self.deferredRolloverSends
                self.deferredRolloverSends.removeAll()
                var restoredTexts: [String] = []
                var restoredAttachments: [InputAttachment] = []
                let originalText = (sendText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !originalText.isEmpty {
                    restoredTexts.append(originalText)
                }
                restoredAttachments.append(contentsOf: atts)
                for deferred in deferredSends {
                    let deferredText = deferred.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !deferredText.isEmpty {
                        restoredTexts.append(deferredText)
                    }
                    restoredAttachments.append(contentsOf: deferred.attachments)
                }
                let existingText = self.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !existingText.isEmpty {
                    restoredTexts.append(existingText)
                }
                restoredAttachments.append(contentsOf: self.attachments)
                if !restoredTexts.isEmpty {
                    self.inputText = restoredTexts.joined(separator: "\n")
                }
                if !restoredAttachments.isEmpty {
                    self.attachments = restoredAttachments
                }
                return
            }

            let (newVM, isNew) = ViewModelCache.shared.getOrCreate(for: newSession.id)
            if isNew {
                await newVM.loadSession()
            }
            await newVM.seedBotHandoff(handoff, newPartIndex: newSession.effectiveSegmentIndex)

            let trimmed = (sendText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty || !atts.isEmpty {
                newVM.attachments = atts
                newVM.skipCompactCheck = true
                if fromComposer {
                    newVM.inputText = trimmed
                    newVM.send()
                } else {
                    newVM.send(overrideText: trimmed)
                }
            }

            let deferredSends = self.deferredRolloverSends
            self.deferredRolloverSends.removeAll()
            for deferred in deferredSends {
                let deferredText = deferred.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !deferredText.isEmpty || !deferred.attachments.isEmpty else { continue }
                if newVM.isProcessing {
                    newVM.attachments = deferred.attachments
                    newVM.enqueuePrompt(overrideText: deferredText)
                } else {
                    newVM.attachments = deferred.attachments
                    newVM.skipCompactCheck = true
                    if deferred.fromComposer {
                        newVM.inputText = deferredText
                        newVM.send()
                    } else {
                        newVM.send(overrideText: deferredText)
                    }
                }
            }

            self.botSegmentSwitchedSignal.send(newSession)
            NotificationCenter.default.post(
                name: .openBotSegmentSession,
                object: nil,
                userInfo: ["sessionId": newSession.id]
            )
        }
    }

    /// Seeds the new part's initial history with the handoff package.
    @MainActor
    func seedBotHandoff(_ handoff: String, newPartIndex: Int) async {
        let trimmed = handoff.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appendSystemInfo(
            "Continued as Part \(newPartIndex) with a handoff from the previous part. Earlier parts are searchable with read_own_chat.",
            icon: "arrow.down.right.and.arrow.up.left"
        )
        let handoffMessage = AgentMessage(
            role: .user,
            parts: [.text(Self.botHandoffWrappedText(trimmed))]
        )
        agentHistory.append(handoffMessage)
        if let persistedId = await persistAgentMessage(handoffMessage),
           let i = agentHistory.firstIndex(where: { $0.anchorId == handoffMessage.anchorId }) {
            agentHistory[i].dbMessageId = persistedId
        }
        let ackMessage = AgentMessage(
            role: .assistant,
            parts: [.text("\(RawMessage.botHandoffAckPrefix)\(max(1, newPartIndex - 1)).")]
        )
        agentHistory.append(ackMessage)
        if let persistedId = await persistAgentMessage(ackMessage),
           let i = agentHistory.firstIndex(where: { $0.anchorId == ackMessage.anchorId }) {
            agentHistory[i].dbMessageId = persistedId
        }
    }
}
