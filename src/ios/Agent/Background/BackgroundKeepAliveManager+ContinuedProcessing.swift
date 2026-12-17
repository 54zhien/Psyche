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
///
/// [T-bka-continued-preferred-switch] Opt-in: the settings switch "Prefer
/// Continued Background Processing (iOS 26+)" (continuedProcessingPreferred)
/// is OFF by default.
///   - Off: the usual scheme - silent audio keeps the app alive, the standing
///     location session keeps the Live Activity rendering (see
///     LocationLAMode; without it the Lock Screen freezes ~30s after
///     backgrounding, iOS 26 and 27 alike). No continued task.
///   - On: every run started in the foreground gets a continued task, and
///     while it runs the location keep-alive stands down - the task keeps the
///     Live Activity refreshing instead, with no location indicator. Silent
///     audio is untouched (it keeps full background CPU, which the task alone
///     does not get - about a fifth in the device bench). If the task cannot
///     be submitted (a run started in the background) or ends early (system
///     expiry, Stop on its card), location comes back for the rest of the run.
///   The task shows the system's own task card with a Stop button, hence
///   opt-in.
///
/// Modes under the switch (UserDefaults bka.continuedProcessingMode, DEBUG RPC
/// debug.bka.setContinuedMode):
///   - preferred (default): as above;
///   - fallback: only for runs without the silent-audio keep-alive, and
///     location is not suppressed (the T-bka-continued-fallback scheme);
///   - off: never.
///
/// The system only accepts the request from the foreground app, so it is
/// submitted when a run starts while the app is active; a run that starts in
/// the background (a scheduled job, a relaunch) gets no continued task. The
/// task must report progress, or it is expired as stalled: a 2s timer
/// advances it and mirrors the first busy session's title / status.
extension BackgroundKeepAliveManager {
    enum ContinuedMode: String { case off, preferred, fallback }

    static let continuedModeKey = "bka.continuedProcessingMode"
    static let continuedIdPrefix = "com.imzhien.psyche.continued."

    /// The settings switch wins: off (the default) means never. When it is on,
    /// a DEBUG override (bka.continuedProcessingMode) may pick another mode;
    /// otherwise preferred. An unknown stored value (an older build's
    /// replaceLocation / always / alongside) reads as preferred.
    static var continuedMode: ContinuedMode {
        let d = UserDefaults.standard
        guard (d.object(forKey: continuedPreferredKey) as? Bool) ?? false else { return .off }
        return ContinuedMode(rawValue: d.string(forKey: continuedModeKey) ?? "") ?? .preferred
    }

    /// [T-bka-loc-pulse] How location keeps the Live Activity refreshing in
    /// the background:
    ///   - continuous (default, every iOS version): one session for the
    ///     whole background period;
    ///   - off (experiment only): none.
    /// A "pulse" mode (a session every 15s, closed at its first fix) was
    /// tried and removed: see the results below.
    ///
    /// [T-bka-location-continuous-ios27] Device results, iPhone 17 Pro,
    /// iOS 27.0.1, 2026-10-02/03, app alive in the background on silent
    /// audio and pushing every 5s (each update() returned, activityState
    /// active):
    ///   - no location: the Lock Screen stops changing ~30s after backgrounding;
    ///   - pulse: every pulse was answered from a fresh system fix in ~20ms
    ///     (11-14m accuracy despite asking for 3 km), so each session lived
    ///     ~20ms - the Lock Screen still froze;
    ///   - a brief continued-processing task at willResignActive
    ///     (T-bka-continued-kick): froze at ~10s;
    ///   - continuous: kept updating.
    /// So only a standing location session keeps the Live Activity rendering.
    /// Override: UserDefaults bka.locationLAMode / DEBUG RPC
    /// debug.bka.setLocationMode.
    enum LocationLAMode: String { case continuous, off }
    nonisolated static let locationLAModeKey = "bka.locationLAMode"

    nonisolated static var locationLAMode: LocationLAMode {
        if let raw = UserDefaults.standard.string(forKey: locationLAModeKey),
           let mode = LocationLAMode(rawValue: raw) { return mode }
        return .continuous
    }

    nonisolated static var locationKeepAliveUsed: Bool { locationLAMode != .off }

    /// [T-bka-la-after-task] Experiment, DEBUG-switchable (setProfile
    /// laRestartAfterTask): re-create the Live Activity after the continued
    /// task is up, so it is the newest system activity. off (default) /
    /// taskStart (when the task starts, ~60ms after submit) / resignActive
    /// (as the app leaves the foreground, if the task runs).
    nonisolated static let laRestartAfterTaskKey = "bka.laRestartAfterTask"
    nonisolated static var laRestartAfterTask: String {
        UserDefaults.standard.string(forKey: laRestartAfterTaskKey) ?? "off"
    }

    /// Whether this run should have a continued task: always in preferred
    /// mode, only without the silent-audio keep-alive in fallback mode.
    var continuedWanted: Bool {
        switch Self.continuedMode {
        case .off: return false
        case .preferred: return true
        case .fallback: return !enhancedBackgroundEffective
        }
    }

    /// While the task runs in preferred mode, it - not location - keeps the
    /// Live Activity refreshing, so both location legs stand down.
    var continuedReplacesLocation: Bool {
        continuedTask != nil && Self.continuedMode == .preferred
    }

    /// [T-bka-continued-card-copy] What the system's task card shows.
    /// [T-bka-continued-card-status] Title stays fixed; the subtitle now says
    /// what the most recently active session is doing, like the Live Activity:
    /// "Thinking deeply…", "Replying…", or the tool and its title ("Shell ·
    /// Build the project"), prefixed with the session count when more than one
    /// runs. Task Status Privacy keeps the old content-free text (session count
    /// and "please don't stop"), as it redacts the Live Activity. Refreshed with
    /// every progress tick (2s), so it follows the run.
    private func continuedCardText() -> (title: String, subtitle: String) {
        let tracker = SessionActivityTracker.shared
        let n = max(1, tracker.busySessions.count)
        let title = AppLocalized("Psyche is Processing…")
        if liveActivityPrivacyMode {
            // Kept short: the card truncates long subtitles (seen on device).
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

    /// [T-crash-keepalive-heartbeat] What is holding the app in the background
    /// right now, for the crash heartbeat: with it, a kill after the keep-alive
    /// audio was lost is classified as that instead of "cause undetermined".
    var keepAliveHeartbeat: [String: Any] {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        var d: [String: Any] = [
            "configured": enhancedBackgroundEffective,
            "audioPlaying": silentAudioIsPlaying,
            "continued": continuedTaskRunning,
            // -1 = unlimited (foreground, or a background mode is holding the app)
            "bgRemaining": remaining > 99_999 ? -1 : Int(remaining),
        ]
        if let at = lastAudioInterruptionAt {
            d["audioInterruption"] = lastAudioInterruption
            d["audioInterruptionAgoS"] = Int(Date().timeIntervalSince(at))
        }
        return d
    }

    /// Run `body` once if the continued task ends while the run is still
    /// going. AIChatViewModel ends its expiring UIKit background task while
    /// the continued task holds the app (see its expiry handler); this lets
    /// it take a fresh one when the hold goes away, so the usual expiry path
    /// (re-arm under silent audio, or suspend and resume in the foreground)
    /// applies again instead of the app being frozen mid-call. Dropped
    /// without running when the run ends.
    func onContinuedTaskEndedMidRun(_ body: @escaping () -> Void) {
        continuedEndCallbacks.append(body)
    }

    func evaluateContinuedProcessing(caller: String) {
        guard #available(iOS 26.0, *) else { return }
        // An iPad app on a Mac is never suspended in the background.
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp { return }
        let mode = Self.continuedMode
        guard continuedBusy, continuedWanted else {
            finishContinuedTask(success: true, reason: "\(caller) mode=\(mode.rawValue) busy=\(continuedBusy) wanted=\(continuedWanted)")
            return
        }
        guard continuedTask == nil, continuedPendingId == nil, !continuedUnavailableThisRun else { return }
        guard UIApplication.shared.applicationState == .active else {
            // [T-bka-continued-retry-foreground] Not `continuedUnavailableThisRun`:
            // that gave up for the whole run, so a run that (re)started in the
            // background never got a task even after the user opened the app
            // (2026-10-09: none from 17:23 to the kill at 18:01, across three
            // foreground visits).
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
        // A fresh identifier per request: registering one identifier twice
        // kills the app (BGTaskScheduler).
        let id = Self.continuedIdPrefix + UUID().uuidString.prefix(8)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            // Logged here, on the handler's own thread: a hop to the main actor
            // first would lose the line if the process is suspended right after.
            task.expirationHandler = {
                NSLog("[BackgroundKeepAlive] [WARN] [BKA][Continued] expirationHandler fired id=%@", id)
                Task { @MainActor [weak self] in self?.continuedTaskExpired(id: id) }
            }
            let hold = DispatchSemaphore(value: 0)
            Task { @MainActor [weak self] in self?.continuedTaskStarted(task, id: id, hold: hold) }
            // Keep the launch handler running until the task is completed
            // (Apple's examples do the work inside the handler).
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
        // Preferred mode: location stands down while the task runs.
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
    }

    @available(iOS 26.0, *)
    func tickContinuedProgress() {
        guard let task = continuedTask as? BGContinuedProcessingTask else { return }
        let p = task.progress
        // Unknown length: keep moving, never reaching the end.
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
        // Also what the card's Stop button produces: the API does not tell the
        // two apart. No new request this run.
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
        // Location takes over again if the run goes on (no-op once it ended).
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
        if continuedBusy { callbacks.forEach { $0() } }
    }
}
