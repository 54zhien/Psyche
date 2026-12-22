import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

private let logger = AppLogger(category: "BackgroundKeepAlive")

// MARK: - Continued processing (iOS 26+) [T-bka-continued-processing]

/// iOS 26's BGContinuedProcessingTask as the FALLBACK keep-alive.
extension BackgroundKeepAliveManager {
    enum ContinuedMode: String { case off, preferred, fallback }

    static let continuedModeKey = "bka.continuedProcessingMode"
    static let continuedIdPrefix = "com.imzhien.psyche.continued."

    /// The settings switch wins: off (the default) means never.
    static var continuedMode: ContinuedMode {
        let d = UserDefaults.standard
        guard (d.object(forKey: continuedPreferredKey) as? Bool) ?? false else { return .off }
        return ContinuedMode(rawValue: d.string(forKey: continuedModeKey) ?? "") ?? .preferred
    }

    /// How location keeps the Live Activity refreshing in the background.
    enum LocationLAMode: String { case continuous, off }
    nonisolated static let locationLAModeKey = "bka.locationLAMode"

    nonisolated static var locationLAMode: LocationLAMode {
        if let raw = UserDefaults.standard.string(forKey: locationLAModeKey),
           let mode = LocationLAMode(rawValue: raw) { return mode }
        return .continuous
    }

    nonisolated static var locationKeepAliveUsed: Bool { locationLAMode != .off }

    /// Experiment, DEBUG-switchable (setProfile laRestartAfterTask): re-create the Live Activity after the
    /// continued task is up, so it is the newest system activity.
    nonisolated static let laRestartAfterTaskKey = "bka.laRestartAfterTask"
    nonisolated static var laRestartAfterTask: String {
        UserDefaults.standard.string(forKey: laRestartAfterTaskKey) ?? "off"
    }

    /// Whether this run should have a continued task: always in preferred mode, only without the
    /// silent-audio keep-alive in fallback mode.
    var continuedWanted: Bool {
        switch Self.continuedMode {
        case .off: return false
        case .preferred: return true
        case .fallback: return !enhancedBackgroundEffective
        }
    }

    /// While the task runs in preferred mode, it - not location - keeps the Live Activity refreshing, so
    /// both location legs stand down.
    var continuedReplacesLocation: Bool {
        continuedTask != nil && Self.continuedMode == .preferred
    }

    /// What the system's task card shows.
    private func continuedCardText() -> (title: String, subtitle: String) {
        let tracker = SessionActivityTracker.shared
        let n = max(1, tracker.busySessions.count)
        let title = AppLocalized("Psyche is Processing…")
        if liveActivityPrivacyMode {
            let subtitle = n == 1
                ? AppLocalized("1 session running, please don't stop")
                : String(format: AppLocalized("%lld sessions running, please don't stop"), n)
            return (title, subtitle)
        }
        let latest = tracker.sessionToolInfo
            .filter { tracker.activeSessions.contains($0.key) }
            .max { $0.value.lastActivity < $1.value.lastActivity }?.value
        let status = ContinuedCardStatus.text(toolName: latest?.toolName ?? "",
                                              toolStatus: latest?.toolStatus ?? "",
                                              localize: { AppLocalized(String.LocalizationValue($0)) })
        return (title, ContinuedCardStatus.subtitle(status: status, sessionCount: n, localize: { AppLocalized(String.LocalizationValue($0)) }))
    }

    var continuedTaskRunning: Bool { continuedTask != nil }

    /// What is holding the app in the background right now, for the crash heartbeat: with it, a kill after
    /// the keep-alive audio was lost is classified as that instead of "cause undetermined".
    var keepAliveHeartbeat: [String: Any] {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        var d: [String: Any] = [
            "configured": enhancedBackgroundEffective,
            "audioPlaying": silentAudioIsPlaying,
            "continued": continuedTaskRunning,
            "bgRemaining": remaining > 99_999 ? -1 : Int(remaining),
        ]
        if let at = lastAudioInterruptionAt {
            d["audioInterruption"] = lastAudioInterruption
            d["audioInterruptionAgoS"] = Int(Date().timeIntervalSince(at))
        }
        return d
    }

    /// Run `body` once if the continued task ends while the run is still going.
    func onContinuedTaskEndedMidRun(_ body: @escaping () -> Void) {
        continuedEndCallbacks.append(body)
    }

    func evaluateContinuedProcessing(caller: String) {
        guard #available(iOS 26.0, *) else { return }
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp { return }
        let mode = Self.continuedMode
        guard continuedBusy, continuedWanted else {
            finishContinuedTask(success: true, reason: "\(caller) mode=\(mode.rawValue) busy=\(continuedBusy) wanted=\(continuedWanted)")
            return
        }
        guard continuedTask == nil, continuedPendingId == nil, !continuedUnavailableThisRun else { return }
        guard UIApplication.shared.applicationState == .active else {
            if !continuedAwaitingForeground {
                logger.info("[BKA][Continued] not submitted (caller=\(caller)) - app not in the foreground; will ask again when it is")
            }
            continuedAwaitingForeground = true
            return
        }
        continuedAwaitingForeground = false
        submitContinuedTask(caller: caller)
    }

    @available(iOS 26.0, *)
    func submitContinuedTask(caller: String) {
        let id = Self.continuedIdPrefix + UUID().uuidString.prefix(8)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            task.expirationHandler = {
                NSLog("[BackgroundKeepAlive] [WARN] [BKA][Continued] expirationHandler fired id=%@", id)
                Task { @MainActor [weak self] in self?.continuedTaskExpired(id: id) }
            }
            let hold = DispatchSemaphore(value: 0)
            Task { @MainActor [weak self] in self?.continuedTaskStarted(task, id: id, hold: hold) }
            hold.wait()
            NSLog("[BackgroundKeepAlive] [INFO] [BKA][Continued] launch handler returned id=%@", id)
        }
        guard registered else {
            logger.warning("[BKA][Continued] register FAILED id=\(id) - is \(Self.continuedIdPrefix)* in BGTaskSchedulerPermittedIdentifiers?")
            continuedUnavailableThisRun = true
            return
        }
        let card = continuedCardText()
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: card.title, subtitle: card.subtitle)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            continuedPendingId = id
            logger.info("[BKA][Continued] submitted id=\(id) caller=\(caller) mode=\(Self.continuedMode.rawValue)")
        } catch {
            let ns = error as NSError
            logger.warning("[BKA][Continued] submit FAILED id=\(id): \(ns.domain) \(ns.code) \(ns.localizedDescription) - legacy keep-alive covers this run")
            continuedUnavailableThisRun = true
        }
    }

    @available(iOS 26.0, *)
    func continuedTaskStarted(_ task: BGContinuedProcessingTask, id: String, hold: DispatchSemaphore) {
        guard continuedPendingId == id, continuedBusy else {
            logger.info("[BKA][Continued] task \(id) started after its run ended - completing at once")
            task.setTaskCompleted(success: true)
            hold.signal()
            return
        }
        continuedPendingId = nil
        continuedTask = task
        continuedHandlerHold = hold
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = 0
        logger.info("[BKA][Continued] task STARTED id=\(id) appState=\(UIApplication.shared.applicationState.rawValue)")
        if Self.laRestartAfterTask == "taskStart" {
            AgentLiveActivityManager.shared.restartForIslandPriority(reason: "continuedTaskStarted")
        }
        continuedProgressTimer?.invalidate()
        continuedProgressTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tickContinuedProgress() }
        }
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
    }

    @available(iOS 26.0, *)
    func tickContinuedProgress() {
        guard let task = continuedTask as? BGContinuedProcessingTask else { return }
        let p = task.progress
        if p.totalUnitCount - p.completedUnitCount < 10 { p.totalUnitCount += 100 }
        p.completedUnitCount += 1
        let card = continuedCardText()
        task.updateTitle(card.title, subtitle: card.subtitle)
        if UIApplication.shared.applicationState != .active {
            continuedLastBackgroundTick = Date()
            BackgroundInterruptionTracker.shared.recordContinuedFallback()
        }
        if p.completedUnitCount % 5 == 0 {
            logger.info("[BKA][Continued] tick \(p.completedUnitCount)/\(p.totalUnitCount) appState=\(UIApplication.shared.applicationState.rawValue) bgRemaining=\(Int(min(UIApplication.shared.backgroundTimeRemaining, 99999)))")
        }
    }

    func continuedTaskExpired(id: String) {
        logger.warning("[BKA][Continued] task EXPIRED id=\(id) (system expiry or Stop on the card)")
        continuedUnavailableThisRun = true
        finishContinuedTask(success: false, reason: "expired")
    }

    func finishContinuedTask(success: Bool, reason: String) {
        continuedProgressTimer?.invalidate()
        continuedProgressTimer = nil
        continuedPendingId = nil
        let callbacks = continuedEndCallbacks
        continuedEndCallbacks = []
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask else { return }
        continuedTask = nil
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: success)
        continuedHandlerHold?.signal()
        continuedHandlerHold = nil
        logger.info("[BKA][Continued] task COMPLETED success=\(success) reason=\(reason) busy=\(continuedBusy) endCallbacks=\(callbacks.count)")
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
        if continuedBusy { callbacks.forEach { $0() } }
    }
}
