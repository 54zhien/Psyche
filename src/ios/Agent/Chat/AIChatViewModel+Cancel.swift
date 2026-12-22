//
//  AIChatViewModel+Cancel.swift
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
    /// Stop everything still aimed at the PREVIOUS model when the user switches model mid-conversation.
    @MainActor
    func cancelWorkBoundToPreviousModel(reason: String) {
        let hasLoop = currentTask != nil
        let retryLadderLive = autoRetryAttempt > 0 || autoRetryCountdown > 0
        let hadLoop = hasLoop && retryLadderLive
        let hadTitleGen = isTitleGenerating

        if hasLoop && !retryLadderLive {
            pendingModelSwitch = true
            logger.info("🔀 model switch (\(reason)): turn in flight and healthy — letting it continue; the next request will use the new model")
        }
        guard hadLoop || hadTitleGen else {
            if !hasLoop {
                logger.info("🔀 model switch (\(reason)): nothing in flight, nothing to cancel")
            }
            return
        }
        logger.info("🔀 model switch (\(reason)): cancelling work bound to the previous model — retryLadder=\(hadLoop) titleGen=\(hadTitleGen)")

        if hadLoop {
            pendingModelSwitch = false
            userDidCancel = true
            currentTask?.cancel()
            currentTask = nil
            dropPresetsOfStoppedTurn()  // [T-preset-cleared-on-stop]
            autoRetryAttempt = 0
            autoRetryCountdown = 0
            isProcessing = false
        }

        if hadTitleGen {
            titleGenEpoch &+= 1
            isTitleGenerating = false
        }

        if hadLoop {
            endBackgroundProcessing()
            if !promptQueue.isEmpty && !isCompacting {
                logger.info("🔀 model switch (\(reason)) — \(promptQueue.count) queued prompt(s) remain, restarting drain")
                resumeQueueAfterCancel()
            }
        }
    }

    /// The model-specific part of the system prompt, exactly as the agent loop appends it after
    /// `baseSystemPrompt` (capability fragment, then behaviour fragment, each preceded by a blank line).
    static func modelPromptFragments(_ model: LLMModel) -> String {
        var s = ""
        if let cap = model.capabilityPromptFragment { s += "\n\n" + cap }
        if let behavior = model.agentBehaviorPromptFragment { s += "\n\n" + behavior }
        return s
    }

    func cancel() {
        let lastBlocks = (messages.last?.role == .assistant) ? messages.last!.blocks.count : -1
        let lastRole = messages.last.map { $0.role == .assistant ? "assistant" : "user" } ?? "nil"
        logger.info("⏹️ cancel() START session=\(self.sessionId ?? "nil") isProcessing=\(self.isProcessing) lastRole=\(lastRole) lastBlocks=\(lastBlocks) currentTask=\(self.currentTask != nil)")
        dumpCandidateState("cancel-START")
        dumpQueueSnapshot("stop-BEFORE")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.dumpQueueSnapshot("stop-AFTER+500ms")
        }
        isSuspended = false
        if let sid = sessionId {
            SessionConcurrencyManager.shared.cancelWait(sessionId: sid)
            if !isHelper {
                AgentJobRegistry.shared.dropQueuedDelegations(parent: sid, reason: "user stopped the conversation")
                AgentJobRegistry.shared.cancelAll(parent: sid, reason: "user stopped the conversation", silent: true)
            }
            AgentJobRegistry.shared.cancelScheduled(createdBy: sid,
                                                    reason: "user stopped the conversation")
        }
        stopCurrentCommand()
        backgroundSuspended = false
        if let c = foregroundContinuation {
            foregroundContinuation = nil
            c.resume()
        }
        browserTakeoverActive = false
        takeoverTimeoutTask?.cancel()
        takeoverTimeoutTask = nil
        if let c = takeoverContinuation {
            takeoverContinuation = nil
            c.resume()
        }
        if let c = midActionTakeoverContinuation {
            midActionTakeoverContinuation = nil
            c.resume()
        }
        if let obs = foregroundObserver {
            NotificationCenter.default.removeObserver(obs)
            foregroundObserver = nil
        }
        cancelPendingUserAsk()
        userDidCancel = true
        currentTask?.cancel()
        currentTask = nil
        dropPresetsOfStoppedTurn()  // [T-preset-cleared-on-stop]
        autoRetryAttempt = 0
        autoRetryCountdown = 0
        if let sid = sessionId {
            logger.info("🔥 cache keep-alive: cancelling on user cancel — session=\(sid.prefix(8))")
            CacheKeepAliveManager.shared.cancelKeepAlive(sessionId: sid)
        }
        isProcessing = false
        if isCompacting {
            let origin = compactOrigin
            compactTask?.cancel()
            compactTask = nil
            compactOrigin = nil
            if origin == .beforeSend {
                for queued in promptQueue {
                    messages.removeAll { $0.queuedPromptId == queued.id }
                }
                if let last = promptQueue.last {
                    inputText = last.text
                    attachments = last.attachments
                }
                promptQueue.removeAll()
            }
        }
        endBackgroundProcessing()

        if !promptQueue.isEmpty && !isCompacting {
            logger.info("⏹️ cancel() — \(promptQueue.count) queued prompt(s) remain, restarting drain")
            resumeQueueAfterCancel()
        }
    }
}
