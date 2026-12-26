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

@MainActor
extension BackgroundKeepAliveManager {
    // MARK: - Live Activity Updates

    /// Shared method to push a Live Activity update. Called from:
    /// - updateTimer (foreground, every 2-10s)
    /// - location callbacks (background with location tracking)
    /// - audioUpdateTimer (background with silent audio, no location)
    /// [T-ios-live-activity-audio-toggle] Entry point for audio-driven Live
    /// Activity changes. Unlike `updateLiveActivityIfNeeded` (gated on `isActive`,
    /// which is only true while an Agent task runs), this always forwards to the
    /// manager so a pure-audio playback — with zero Agent sessions — can start,
    /// refresh, or end its own Live Activity. When an Agent task is also running,
    /// the manager updates that single existing activity in place (never a 2nd one).
    func audioPlaybackStateChanged(source: String) {
        let v = VoiceOutputState.shared
        logger.info("[LiveActivity][audio] BKA forward src=\(source) reading=\(v.isReadingAloud) paused=\(v.speechPaused) isActive=\(self.isActive)")
        AgentLiveActivityManager.shared.audioStateChanged(source: source)
    }

    func updateLiveActivityIfNeeded(source: String = "?") {
        guard isActive else {
            let cnt = SessionActivityTracker.shared.liveActivitySessions.count
            if cnt > 0 {
                logger.info("[LiveActivity][update] SKIP src=\(source) isActive=false tracker=\(cnt) session(s)")
            }
            return
        }
        let sessions = SessionActivityTracker.shared.liveActivitySessions
        let count = sessions.count
        let idList = sessions.map { $0.prefix(8) }.joined(separator: ",")
        let appState: String = {
            switch UIApplication.shared.applicationState {
            case .active: return "fg"
            case .inactive: return "inactive"
            case .background: return "bg"
            @unknown default: return "?"
            }
        }()
        let silentAudio = silentAudioIsPlaying
        let bgRemaining = UIApplication.shared.backgroundTimeRemaining
        let remainStr = bgRemaining > 99999 ? "unlimited" : String(format: "%.0fs", bgRemaining)
        logger.info("[LiveActivity][update] src=\(source) sessions=\(count) ids=[\(idList)] appState=\(appState) silentAudio=\(silentAudio) bgRemaining=\(remainStr)")
        AgentLiveActivityManager.shared.updateActivity(sessions: buildSessionSnapshots())
    }

    /// [T-ios-live-activity-audio-toggle] Public accessor so the Live Activity
    /// manager's audio-only start/update path can rebuild the current session
    /// snapshots (empty when only audio is active).
    func buildLiveSessionSnapshots() -> [LiveSessionSnapshot] {
        buildSessionSnapshots()
    }

    func buildSessionSnapshots() -> [LiveSessionSnapshot] {
        guard #available(iOS 16.2, *) else { return [] }
        let tracker = SessionActivityTracker.shared
        // Keep the most recently working Bot at the front. A newly started
        // turn has no tool events yet and still takes precedence immediately.
        func owner(_ sid: String) -> String? {
            tracker.liveBotID(sid) ?? BotStore.shared.bots.first { $0.activeSessionId == sid }?.id
        }
        let running = tracker.activeSessions.sorted { lhs, rhs in
            let left = max(tracker.liveTaskStart(lhs) ?? .distantPast,
                           tracker.sessionToolInfo[lhs]?.lastActivity ?? .distantPast)
            let right = max(tracker.liveTaskStart(rhs) ?? .distantPast,
                            tracker.sessionToolInfo[rhs]?.lastActivity ?? .distantPast)
            return left == right ? lhs < rhs : left > right
        }.map { sid in
            let info = tracker.sessionToolInfo[sid]
            let title = info?.title ?? tracker.knownTitles[sid] ?? ""
            let start = tracker.liveTaskStart(sid)
            let current = (info?.lastActivity ?? .distantPast) >= (start ?? .distantPast)
            let toolName = current ? (info?.toolName ?? "") : ""
            let toolStatus = current ? (info?.toolStatus ?? "") : ""
            let icon = AgentLiveActivityManager.sfSymbol(forTool: toolName)
            let displayName = AgentLiveActivityManager.displayName(forTool: toolName)
            let statusText: String
            if toolName == "text" && (toolStatus == "streaming" || toolStatus.isEmpty) {
                statusText = AppLocalized("Responding")
            } else if toolName.isEmpty {
                statusText = AppLocalized("Working...")
            } else if toolStatus.isEmpty || RawMessage.isInternalBridgeText(toolStatus) {
                statusText = displayName
            } else {
                statusText = "\(displayName) · \(toolStatus)"
            }
            return LiveSessionSnapshot(
                sessionId: sid,
                title: title.isEmpty || RawMessage.isInternalBridgeText(title) ? AppLocalized("Agent Task") : title,
                toolIcon: icon,
                toolStatus: statusText,
                loopIteration: current ? (info?.loopIteration ?? 0) : 0,
                startedAt: start,
                botID: owner(sid)
            )
        }
        // [T-live-activity-scheduled] Plus a card per conversation waiting for
        // its next scheduled run, built from the chat pill's own data.
        let waiting = ScheduledBannerModel.liveActivityWaitCards(
            for: tracker.scheduledSessions.subtracting(tracker.activeSessions).sorted(),
            titles: tracker.knownTitles
        ).map { snapshot in
            var waiting = snapshot
            waiting.botID = owner(snapshot.sessionId)
            return waiting
        }
        return running + waiting
    }

    /// [T-la-refresh-5s] How often the Live Activity is refreshed by the
    /// foreground / background-audio timers (and, when a continued-processing
    /// task holds the app, in the background too). 5s, down from 10s: it
    /// matches the location tick and AgentLiveActivityManager's background
    /// rate limit (5s), so the card's status keeps up with tool changes.
    var updateInterval: TimeInterval {
        return 5.0
    }

    /// Foreground RunLoop timer — works while app is active.
    func startUpdateTimer() {
        stopUpdateTimer()
        let interval = updateInterval
        logger.info("[BackgroundKeepAlive] Starting update timer (interval=\(interval)s)")
        updateTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateLiveActivityIfNeeded(source: "fgTimer")
            }
        }
        RunLoop.current.add(updateTimer!, forMode: .common)
    }

    func stopUpdateTimer() {
        updateTimer?.invalidate()
        updateTimer = nil
    }

    // MARK: - Background Audio Update Timer

    func startAudioUpdateTimer() {
        stopAudioUpdateTimer()
        stopUpdateTimer()
        let interval = updateInterval
        logger.info("[BackgroundKeepAlive] Starting audio update timer (interval=\(interval)s) — fgTimer suspended")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                // [T-bka-audio-dead-watchdog] First: is the audio that keeps
                // this timer (and the process) alive still playing?
                self?.reviveSilentAudioIfDead(source: "watchdog")
                self?.updateLiveActivityIfNeeded(source: "bgAudioTimer")
            }
        }
        timer.resume()
        audioUpdateTimer = timer
    }

    func stopAudioUpdateTimer() {
        guard audioUpdateTimer != nil else { return }
        audioUpdateTimer?.cancel()
        audioUpdateTimer = nil
        if isActive {
            startUpdateTimer()
            logger.info("[BackgroundKeepAlive] audioUpdateTimer stopped — fgTimer resumed")
        }
    }
}
