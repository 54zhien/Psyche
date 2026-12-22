import Foundation
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Background Task + Background Status Timer

extension AIChatViewModel {

    // MARK: - Current turn [T-bgnotif-current-turn]

    /// Index in `history` where the CURRENT user turn begins: just after the last user message that the
    /// user actually sent (any part that is not a tool result).
    static func currentTurnStartIndex(in history: [AgentMessage]) -> Int {
        guard let userIdx = history.lastIndex(where: { msg in
            msg.role == .user && msg.parts.contains { part in
                if case .toolResult = part { return false }
                return true
            }
        }) else { return 0 }
        return userIdx + 1
    }

    /// The scheduled task whose firing opened the current turn (see `currentTurnStartIndex`), or nil for a
    /// turn the user, a Shortcut or a sub agent started.
    static func scheduledJobIdOpeningCurrentTurn(in history: [AgentMessage]) -> String? {
        let start = currentTurnStartIndex(in: history)
        guard start > 0, start <= history.count else { return nil }
        let texts = history[start - 1].parts.compactMap { part -> String? in
            if case .text(let t) = part { return t }
            return nil
        }
        return BackgroundTaskNotificationID.scheduledJobId(inTurnTexts: texts)
    }

    // MARK: - Background Task

    func beginBackgroundProcessing() {
        guard backgroundTaskID == .invalid else { return }
        let remaining = UIApplication.shared.backgroundTimeRemaining
        let remainingStr = remaining > 99999 ? "unlimited" : String(format: "%.1fs", remaining)
        let sessions = SessionActivityTracker.shared.activeSessions.count
        logger.info("[BKA][BGTask] Beginning 'AgentLoop' remaining=\(remainingStr) sessions=\(sessions)")
        backgroundSuspended = false
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AgentLoop") { [weak self] in
            guard let self else { return }
            let expRemaining = UIApplication.shared.backgroundTimeRemaining
            let expRemainingStr = expRemaining > 99999 ? "unlimited" : String(format: "%.1fs", expRemaining)
            logger.warning("[BKA][BGTask] Expiry handler fired — id=\(self.backgroundTaskID.rawValue) remaining=\(expRemainingStr) sessions=\(SessionActivityTracker.shared.activeSessions.count) silentAudio=\(BackgroundKeepAliveManager.shared.silentAudioIsPlaying) keepAliveEffective=\(BackgroundKeepAliveManager.shared.enhancedBackgroundEffective)")
            let keepAlive = BackgroundKeepAliveManager.shared
            let expiryAction = BGTaskExpiryPolicy.decide(
                continuedTaskRunning: keepAlive.continuedTaskRunning,
                keepAliveConfigured: keepAlive.enhancedBackgroundEffective,
                silentAudioPlaying: keepAlive.silentAudioIsPlaying)
            if expiryAction == .endOnly {
                logger.info("[Background] Finite task expiring while a continued-processing task holds the app — ending it, loop keeps running")
                let expiringId = self.backgroundTaskID
                self.backgroundTaskID = .invalid
                if expiringId != .invalid {
                    UIApplication.shared.endBackgroundTask(expiringId)
                    AIChatViewModel.noteBackgroundTaskEnded()
                }
                let sid = self.sessionId
                BackgroundKeepAliveManager.shared.onContinuedTaskEndedMidRun { [weak self] in
                    guard let self, let sid, SessionActivityTracker.shared.activeSessions.contains(sid) else { return }
                    logger.info("[Background] Continued task ended mid-run — taking a fresh finite task")
                    self.beginBackgroundProcessing()
                }
                return
            }
            if expiryAction == .rearm {
                logger.info("[Background] Finite task expiring but silent-audio keep-alive is active — re-arming, NOT cancelling")
                let expiringId = self.backgroundTaskID
                self.backgroundTaskID = .invalid
                if expiringId != .invalid {
                    UIApplication.shared.endBackgroundTask(expiringId)
                    AIChatViewModel.noteBackgroundTaskEnded()
                }
                self.beginBackgroundProcessing()
                return
            }
            let audioLost = keepAlive.enhancedBackgroundEffective
            if audioLost {
                logger.warning("[Background] Task expiring and keep-alive audio is NOT playing (interrupted and not restored) — suspending agent loop instead of re-arming")
                keepAlive.reviveSilentAudioIfDead(source: "bgTaskExpiry")
            } else {
                logger.warning("[Background] Task expiring (no keep-alive) — suspending agent loop")
            }
            self.backgroundSuspended = true
            if !keepAlive.enhancedBackgroundEffective || audioLost {
                BackgroundInterruptionTracker.shared.recordInterruption()
                for msg in self.messages where msg.role == .assistant {
                    for block in msg.blocks {
                        switch block.toolStatus {
                        case .streaming, .running:
                            ContinuedRunHintStore.blockIds.remove(block.id)
                            block.wasBackgroundSuspended = true
                        default:
                            break
                        }
                    }
                }
            }
            self.stopCurrentCommand()
            // Must end the background task to avoid termination.
            // [T-bgnotif-outcome] The loop has NOT finished: it is suspended
            // (retrying, or waiting on a dead network) and resumes in the
            // foreground. Say so instead of "completed".
            self.endBackgroundProcessing(backgroundTimeExpired: true)
        }
        if backgroundTaskID != .invalid {
            AIChatViewModel.noteBackgroundTaskBegan()
        } else {
            logger.warning("[BKA][BGTask] beginBackgroundTask REFUSED (.invalid) — no OS grant held")
        }
        logger.info("[BKA][BGTask] started id=\(self.backgroundTaskID.rawValue) sessions=\(sessions) liveGrants=\(AIChatViewModel.liveBackgroundTaskCount)")
        startBackgroundStatusTimer()
    }

    /// This turn's last assistant row in `messages`.
    func currentTurnAssistantMessage() -> ChatMessage? {
        let rows = messages
        let idx = BackgroundTurnOutcome.currentTurnAssistantIndex(
            count: rows.count,
            isSentUser: { rows[$0].role == .user && !rows[$0].isQueued },
            isAssistant: { rows[$0].role == .assistant })
        return idx.map { rows[$0] }
    }

    /// Parameter backgroundTimeExpired: true only from the background-task expiration handler, which ends
    /// the grant while the loop is still suspended mid-run.
    func endBackgroundProcessing(backgroundTimeExpired: Bool = false) {
        if let sid = sessionId, !sid.isEmpty {
            let assistantTurns = agentHistory.reduce(0) { $0 + ($1.role == .assistant ? 1 : 0) }
            let hasNewCompletion = assistantTurns > lastBadgedAssistantTurnCount
            if Self.activeSessionId == sid {
                lastBadgedAssistantTurnCount = max(lastBadgedAssistantTurnCount, assistantTurns)
            } else if hasNewCompletion,
                      !AgentJobRegistry.shared.hasActiveChildren(parent: sid) {
                lastBadgedAssistantTurnCount = assistantTurns
                SessionBadgeStore.shared.pushFront(.unread, for: sid)
            } else if hasNewCompletion {
                logger.info("[Badge] unread held — \(sid.prefix(8)) still has sub agents running")
            }
        }

        guard backgroundTaskID != .invalid else { return }
        stopBackgroundStatusTimer()
        let remaining = UIApplication.shared.backgroundTimeRemaining
        let remainingStr = remaining > 99999 ? "unlimited" : String(format: "%.1fs", remaining)
        logger.info("[BKA][BGTask] Ending id=\(self.backgroundTaskID.rawValue) remaining=\(remainingStr) sessions=\(SessionActivityTracker.shared.activeSessions.count) silentAudio=\(BackgroundKeepAliveManager.shared.silentAudioIsPlaying)")

        do {
            let sid = sessionId ?? ""
            let wasBackground = BackgroundKeepAliveManager.shared.userIsAway
            let turnError = currentTurnAssistantMessage()?.error
            let outcome = BackgroundTurnOutcome.decide(
                backgroundTimeExpired: backgroundTimeExpired,
                turnError: turnError,
                errorMessage: errorMessage,
                canResume: canResume,
                userStopped: userDidCancel)
            let hasError = outcome == .failed
            logger.info("[BackgroundNotification] outcome=\(outcome) expired=\(backgroundTimeExpired) turnError=\(turnError != nil) errorMessage=\(self.errorMessage != nil) canResume=\(self.canResume) userStopped=\(self.userDidCancel)")
            let responseSummary: String = {
                if outcome == .interrupted {
                    logger.info("[BackgroundNotification] source=interrupted")
                    return AppLocalized("Task paused. Open the session to continue.")
                }
                if hasError, let err = (turnError ?? errorMessage)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
                    logger.info("[BackgroundNotification] source=turn-error")
                    return String(err.prefix(200))
                }
                let turnStart = Self.currentTurnStartIndex(in: agentHistory)
                let allAssistantTurns = agentHistory[min(turnStart, agentHistory.count)...].filter { $0.role == .assistant }
                logger.verbose("[BackgroundNotification] building responseSummary from agentHistory: totalMsgs=\(agentHistory.count) turnStart=\(turnStart) assistantTurns=\(allAssistantTurns.count) wasBackground=\(wasBackground) hasError=\(hasError)")

                func textFromTurn(_ msg: AgentMessage) -> String {
                    let raw = msg.parts.compactMap { part -> String? in
                        if case .text(let t) = part { return t }
                        return nil
                    }.joined(separator: "\n")
                    return MarkdownStripper.plainText(raw)
                }

                func hasToolUse(_ msg: AgentMessage) -> Bool {
                    msg.parts.contains { if case .toolUse = $0 { return true }; return false }
                }

                func isInternalOnly(_ msg: AgentMessage) -> Bool {
                    let raw = msg.parts.compactMap { part -> String? in
                        if case .text(let t) = part { return t }
                        return nil
                    }.joined(separator: "\n")
                    return RawMessage.isInternalBridgeText(raw)
                }

                let assistantTurns = allAssistantTurns.filter { !isInternalOnly($0) }
                if assistantTurns.count != allAssistantTurns.count {
                    logger.info("[BackgroundNotification] filtered \(allAssistantTurns.count - assistantTurns.count) internal-only turn(s) out of summary candidates")
                }

                for (idx, msg) in assistantTurns.enumerated() {
                    let hasTools = hasToolUse(msg)
                    let txt = textFromTurn(msg)
                    let preview = String(txt.prefix(20)).replacingOccurrences(of: "\n", with: "↵")
                    logger.info("[BackgroundNotification] agentTurns[\(idx)] hasToolUse=\(hasTools) textLen=\(txt.count) textPreview=\(preview.debugDescription)")
                }

                if let pure = assistantTurns.last(where: { !hasToolUse($0) }) {
                    let t = textFromTurn(pure)
                    if !t.isEmpty {
                        logger.info("[BackgroundNotification] source=pure-text-turn(agentHistory) first20=\(String(t.prefix(20)).debugDescription)")
                        return String(t.prefix(200))
                    }
                }
                if let any = assistantTurns.last(where: { !textFromTurn($0).isEmpty }) {
                    let t = textFromTurn(any)
                    logger.info("[BackgroundNotification] source=any-text-turn(agentHistory) first20=\(String(t.prefix(20)).debugDescription)")
                    return String(t.prefix(200))
                }
                if allAssistantTurns.contains(where: { isInternalOnly($0) }) {
                    logger.info("[BackgroundNotification] source=fallback-interrupted")
                    return AppLocalized("Task interrupted by a new message. Open the session to continue.")
                }
                logger.info("[BackgroundNotification] source=fallback")
                return AppLocalized("Task completed.")
            }()
            logger.info("[BackgroundNotification] responseSummary ready length=\(responseSummary.count) first20=\(String(responseSummary.prefix(20)).debugDescription) wasBackground=\(wasBackground)")
            let fallbackTitle = messages.first(where: { $0.role == .user })?.content.prefix(60).description ?? "Agent task"
            let bgTaskID = backgroundTaskID
            backgroundTaskID = .invalid
            if bgTaskID != .invalid {
                AIChatViewModel.noteBackgroundTaskEnded()
            }
            let suppressGenericNotification = suppressGeneralCompletionNotification
            let scheduledJobId = Self.scheduledJobIdOpeningCurrentTurn(in: agentHistory)
            suppressGeneralCompletionNotification = false
            if suppressGenericNotification {
                logger.info("[BackgroundNotification] suppressed — a Shortcuts intent owns this run's notification")
            }
            let keptBySchedule = !sid.isEmpty && SessionActivityTracker.shared.scheduledSessions.contains(sid)
            let otherActive = SessionActivityTracker.shared.busySessions
                .filter { $0 != sid }
            logger.info("[BKA][BGTask] otherActive=\(otherActive.count) ids=[\(otherActive.map { $0.prefix(8) }.joined(separator: ","))] keptBySchedule=\(keptBySchedule) before Task")
            Task {
                if keptBySchedule {
                    BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "scheduledRunEnded")
                } else if outcome == .interrupted {
                    if otherActive.isEmpty {
                        AgentLiveActivityManager.shared.endActivity()
                    } else {
                        BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "turnInterrupted")
                    }
                } else if otherActive.isEmpty {
                    await AgentLiveActivityManager.shared.finishActivity(
                        lastMessages: sid.isEmpty ? [:] : [sid: responseSummary]
                    )
                } else {
                    AgentLiveActivityManager.shared.markSessionCompleted(
                        sessionId: sid,
                        lastMessage: responseSummary
                    )
                }
                let sessionTitle: String
                if let session = await ChatStore.shared.getSession(sid),
                   let t = session.title, !t.isEmpty {
                    sessionTitle = t
                } else {
                    sessionTitle = fallbackTitle
                }
                if !suppressGenericNotification {
                    BackgroundKeepAliveManager.shared.postBackgroundTaskNotification(
                        sessionTitle: sessionTitle, responseSummary: responseSummary, sessionId: sid, outcome: outcome, wasBackground: wasBackground,
                        scheduledJobId: scheduledJobId
                    )
                }
                await MainActor.run {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                }
            }
        }
    }

    // MARK: - Background Status Timer

    /// Starts a periodic timer that logs tool execution status while backgrounded.
    func startBackgroundStatusTimer() {
        stopBackgroundStatusTimer()
        let timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard UIApplication.shared.applicationState != .active else { return }
            let remaining = UIApplication.shared.backgroundTimeRemaining
            guard remaining < 99999 else {
                timer.invalidate()
                self.backgroundStatusTimer = nil
                return
            }
            let remainingStr = String(format: "%.1fs", remaining)
            let status = self.backgroundToolStatusSummary()
            if remaining < 15 {
                logger.warning("[Background] ⏱ remaining: \(remainingStr) (CRITICAL <15s) | \(status)")
            } else {
                logger.info("[Background] ⏱ remaining: \(remainingStr) | \(status)")
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        backgroundStatusTimer = timer
    }

    func stopBackgroundStatusTimer() {
        backgroundStatusTimer?.invalidate()
        backgroundStatusTimer = nil
    }

    /// Builds a one-line summary of current tool execution state for background logging.
    func backgroundToolStatusSummary() -> String {
        guard let assistantMsg = messages.last, assistantMsg.role == .assistant else {
            return "no active tool"
        }

        guard let toolBlock = assistantMsg.blocks.last(where: { $0.kind != .text }) else {
            return "streaming text (\(assistantMsg.blocks.last?.content.count ?? 0) chars)"
        }

        let toolName: String
        switch toolBlock.kind {
        case .text: toolName = "text"
        case .thinking: toolName = "thinking"
        case .shellTool: toolName = "shell"
        case .fileReadTool: toolName = "file_read"
        case .fileWriteTool: toolName = "file_write"
        case .fileEditTool: toolName = "file_edit"
        case .browserTool: toolName = "browser"
        case .readImageTool: toolName = "read_image"
        case .memoryTool: toolName = "memory"
        case .delegateTool: toolName = SubAgentDefinition.toolName
        case .userAskTool: toolName = UserAskTool.name
        case .info: toolName = "info"
        }

        let desc = toolBlock.toolSummary ?? toolBlock.toolDescription
        let elapsed: String
        if let start = toolBlock.toolStartTime {
            elapsed = String(format: "%.1fs", Date().timeIntervalSince(start))
        } else {
            elapsed = "?"
        }

        let statusStr: String
        switch toolBlock.toolStatus {
        case .streaming(let bytes):
            statusStr = "streaming(\(bytes)B)"
        case .running:
            statusStr = "running"
        case .success:
            statusStr = "success"
        case .failed(let msg):
            statusStr = "failed(\(msg.prefix(50)))"
        case .cancelled:
            statusStr = "cancelled"
        case .none:
            statusStr = "pending"
        }

        let outputPreview: String
        if !toolBlock.content.isEmpty {
            let trimmed = toolBlock.content.suffix(80).replacingOccurrences(of: "\n", with: "↵")
            outputPreview = " output=\"...\(trimmed)\""
        } else {
            outputPreview = ""
        }

        var browserInfo = ""
        if case .browserTool = toolBlock.kind {
            if let bm = browserTabPool.activeManager {
                let url = bm.currentURL
                if !url.isEmpty {
                    browserInfo = " url=\(url.prefix(60))"
                }
                if bm.isLoading {
                    browserInfo += " loading=true"
                }
            }
        }

        var pidInfo = ""
        if !runningCommandPids.isEmpty {
            let pidList = runningCommandPids.sorted().map(String.init).joined(separator: ",")
            pidInfo = " pids=[\(pidList)]"
        }

        let summary = "tool=\(toolName) status=\(statusStr) elapsed=\(elapsed)\(pidInfo) desc=\"\(desc.prefix(40))\"\(outputPreview)\(browserInfo)"
        SessionActivityTracker.shared.currentToolStatus = "\(toolName): \(statusStr)"
        if let sid = self.sessionId {
            SessionActivityTracker.shared.updateToolInfo(sessionId: sid, toolName: toolName, toolStatus: desc)
        }
        return summary
    }

    /// Called from the agent loop after a tool result is collected.
    func waitIfBackgroundSuspended() async {
        if BackgroundKeepAliveManager.shared.enhancedBackgroundEffective { return }
        guard backgroundSuspended else { return }

        if UIApplication.shared.applicationState == .active {
            logger.info("[Background] App already active — resuming immediately")
            backgroundSuspended = false
            beginBackgroundProcessing()
            return
        }

        logger.info("[Background] Agent loop suspended — waiting for foreground")

        let diagStart = Date()
        logger.info("[ContinuationDiag] entering wait for backgroundSuspended at \(Self.diagTimestamp(diagStart)) session=\(self.sessionId ?? "nil") appState=\(Self.diagAppStateName())")

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.foregroundContinuation = continuation
            self.foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                logger.info("[Background] Foreground notification — resuming agent loop")
                self.backgroundSuspended = false
                self.beginBackgroundProcessing()
                if let c = self.foregroundContinuation {
                    self.foregroundContinuation = nil
                    c.resume()
                }
                if let obs = self.foregroundObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self.foregroundObserver = nil
                }
            }
            if UIApplication.shared.applicationState != .background {
                logger.warning("[Background] App left .background before observer registration — resuming immediately (missed willEnterForeground)")
                self.backgroundSuspended = false
                self.beginBackgroundProcessing()
                if let c = self.foregroundContinuation {
                    self.foregroundContinuation = nil
                    c.resume()
                }
                if let obs = self.foregroundObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self.foregroundObserver = nil
                }
            }
        }
        logger.info("[ContinuationDiag] resumed backgroundSuspended after \(Int(Date().timeIntervalSince(diagStart) * 1000))ms appState=\(Self.diagAppStateName())")
    }

    /// Pauses the agent loop when the user activates browser takeover.
    func waitIfBrowserTakeover() async {
        guard browserTakeoverActive else { return }
        logger.info("[Takeover] Agent loop pausing for browser takeover")
        let diagStart = Date()
        logger.info("[ContinuationDiag] entering wait for browserTakeover at \(Self.diagTimestamp(diagStart)) session=\(self.sessionId ?? "nil")")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.takeoverContinuation = continuation
        }
        logger.info("[ContinuationDiag] resumed browserTakeover after \(Int(Date().timeIntervalSince(diagStart) * 1000))ms")
        logger.info("[Takeover] Agent loop resumed from browser takeover")

        // Take a screenshot so the agent sees what the user did during takeover
        let screenshotInput = BrowserActionInput(
            action: .screenshot, url: nil, selector: nil, text: nil,
            coordinateX: nil, coordinateY: nil, direction: nil, amount: nil,
            script: nil, userAgent: nil, maxDepth: nil, tabId: nil
        )
        if let result = try? await browserTabPool.execute(action: screenshotInput, owner: sessionId),
           let b64 = result.base64Image,
           let data = Data(base64Encoded: b64) {
            let timestamp = Int(Date().timeIntervalSince1970)
            let msg = Self.takeoverScreenshotMessage(data, sessionId: sessionId, timestamp: timestamp)
            let idx = agentHistory.count
            agentHistory.append(msg)
            if let pid = await persistAgentMessage(msg), idx < agentHistory.count {
                agentHistory[idx].dbMessageId = pid
            }
        }
    }

    /// Waits for the user to finish a mid-action browser takeover.
    func waitForMidActionTakeover() async -> BrowserActionResult? {
        logger.info("[Takeover] Mid-action: pausing browser action for user takeover")

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                logger.info("[Takeover] Mid-action takeover timed out after 5 minutes")
                self.browserTakeoverActive = false
                if let c = self.midActionTakeoverContinuation {
                    self.midActionTakeoverContinuation = nil
                    c.resume()
                }
            }
        }
        self.takeoverTimeoutTask = timeoutTask

        let diagStart = Date()
        logger.info("[ContinuationDiag] entering wait for midActionTakeover at \(Self.diagTimestamp(diagStart)) session=\(self.sessionId ?? "nil")")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.midActionTakeoverContinuation = continuation
        }
        logger.info("[ContinuationDiag] resumed midActionTakeover after \(Int(Date().timeIntervalSince(diagStart) * 1000))ms")

        let timedOut = timeoutTask.isCancelled == false
        timeoutTask.cancel()
        self.takeoverTimeoutTask = nil

        logger.info("[Takeover] Mid-action: resumed (timedOut=\(timedOut))")

        let screenshotInput = BrowserActionInput(
            action: .screenshot, url: nil, selector: nil, text: nil,
            coordinateX: nil, coordinateY: nil, direction: nil, amount: nil,
            script: nil, userAgent: nil, maxDepth: nil, tabId: nil
        )
        if let result = try? await browserTabPool.execute(action: screenshotInput, owner: sessionId) {
            return result
        }
        return nil
    }

    /// Called when the user dismisses the browser takeover sheet.
    func resumeFromBrowserTakeover() {
        browserTakeoverActive = false
        takeoverTimeoutTask?.cancel()
        takeoverTimeoutTask = nil
        if let c = midActionTakeoverContinuation {
            midActionTakeoverContinuation = nil
            c.resume()
        }
        if let c = takeoverContinuation {
            takeoverContinuation = nil
            c.resume()
        }
    }

    func stopCurrentCommand() {
        let browserLoading = browserTabPool.hasLoadingTab
        let shellRunning = (fsSessionId ?? sessionId).map {
            ISHExecutionCoordinator.hasStoppableCommand(sessionId: $0, ownerId: sessionId)
        } ?? false
        guard !runningCommandPids.isEmpty || shellRunning || toolDelayWaitActive || browserLoading else {
            logger.info("⏹️ stopCurrentCommand — nothing to stop sid=\(self.sessionId?.prefix(8) ?? "nil")")
            return
        }
        commandCancelledByUser = true
        if browserLoading {
            let n = browserTabPool.stopAllLoading()
            logger.info("⏹️ stopCurrentCommand — stopped \(n) loading browser tab(s)")
        }
        if !runningCommandPids.isEmpty || shellRunning {
            let killed: Int
            if let sid = fsSessionId ?? sessionId {
                killed = ISHExecutionCoordinator.stopAllNonisolated(sessionId: sid, ownerId: sessionId)
            } else {
                logger.warning("⏹️ stopCurrentCommand — no sessionId on vm=\(self.vmInstanceId); nothing to scope the kill to")
                killed = 0
            }
            logger.info("⏹️ stopCurrentCommand — signalled \(killed) shell command(s) sid=\(self.sessionId?.prefix(8) ?? "nil"); abandon after \(ISHExecutionCoordinator.stopAbandonGrace)s if still running")
        }
        runningCommandPids.removeAll()
        commandStartTime = nil
    }

    func clearChat() {
        messages.removeAll()
        agentHistory.removeAll()
        toolSnapshots.removeAll()
        errorMessage = nil
        cachedLatestMarker = nil
        toolLoopDetector.reset()

        if let sessionId {
            Task { await ISHExecutionCoordinator.shared.sessionDidTerminate(sessionId: sessionId) }
            BrowserTabPool.deletePersistedData(for: sessionId)
            BrowserUseOffloadBridge.releasePool(forSession: sessionId)
            Task {
                await ChatStore.shared.deleteMessages(sessionId: sessionId)
                await ChatStore.shared.deleteCompactMarkers(sessionId: sessionId)
            }
        }
    }

}

// MARK: - Browser takeover screenshot [T-image-real-seams]

// BEGIN TakeoverScreenshotMessage
extension AIChatViewModel {
    /// The user message injected after a browser takeover.
    static func takeoverScreenshotMessage(_ data: Data, sessionId: String?, timestamp: Int) -> AgentMessage {
        let screenshotFilename = "takeover_\(timestamp).jpg"
        let sid = sessionId ?? "unknown"
        let persistDir = Self.psycheBrowserPersistentDir(for: sid)
        try? FileManager.default.createDirectory(at: persistDir, withIntermediateDirectories: true)
        let persistPath = persistDir.appendingPathComponent(screenshotFilename)
        try? data.write(to: persistPath)
        let linuxPath = "\(Self.psycheBrowserLinuxDir)/\(screenshotFilename)"

        let takeoverNote = "<system-reminder>[Browser takeover] The user manually operated the browser. Here is a screenshot of the current browser state after their interaction.</system-reminder>"
        let gated = ModelImageGate.prepare(data, maxBytes: Self.rawBytesForBase64Budget(Self.kPerImageMaxBytes))
        return AgentMessage(role: .user, parts: [
            .text(takeoverNote),
            .imageData(data: gated.data ?? data, mimeType: gated.mimeType ?? "image/jpeg", linuxPath: linuxPath)
        ])
    }
}
// END TakeoverScreenshotMessage

// BEGIN BackgroundTurnOutcome
/// How a turn ended, for its background notification and Live Activity.
enum BackgroundTurnOutcome: Equatable, CustomStringConvertible {
    /// Reached its normal end.
    case completed
    /// Ended with an error on this turn's reply, or a turn-level error.
    case failed
    /// Did not finish and can be continued: background time ran out, it is resumable (`canResume`), or the
    /// user stopped it.
    case interrupted

    var description: String {
        switch self {
        case .completed: return "completed"
        case .failed: return "failed"
        case .interrupted: return "interrupted"
        }
    }

    /// Expiry wins over everything: the loop is still mid-run, so any error seen now may yet be retried
    /// away.
    static func decide(backgroundTimeExpired: Bool, turnError: String?, errorMessage: String?,
                       canResume: Bool, userStopped: Bool) -> BackgroundTurnOutcome {
        if backgroundTimeExpired { return .interrupted }
        if hasText(turnError) || hasText(errorMessage) { return .failed }
        if canResume || userStopped { return .interrupted }
        return .completed
    }

    /// Index of the current turn's last assistant row: the last assistant after the last row the user
    /// actually sent.
    static func currentTurnAssistantIndex(count: Int, isSentUser: (Int) -> Bool,
                                          isAssistant: (Int) -> Bool) -> Int? {
        guard count > 0 else { return nil }
        let start = (0..<count).last(where: isSentUser).map { $0 + 1 } ?? 0
        guard start < count else { return nil }
        return (start..<count).last(where: isAssistant)
    }

    private static func hasText(_ s: String?) -> Bool {
        !(s?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}
// END BackgroundTurnOutcome
