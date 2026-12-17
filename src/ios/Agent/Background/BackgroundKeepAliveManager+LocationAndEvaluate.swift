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
    // MARK: - Location Permission

    func requestLocationPermission() {
        locationManager.requestAlwaysAuthorization()
    }

    // MARK: - Termination

    /// Called from `applicationWillTerminate` so a clean exit tears the location
    /// session + Live Activity down. [T-ios-bgactivitysession-leak] Without this,
    /// the CLBackgroundActivitySession outlives the process and keeps the system
    /// location indicator pinned (and relaunches the app when tapped).
    /// `applicationWillTerminate` isn't guaranteed on force-kill, so the cold-start
    /// + foreground `retractOrphanedLocationSession(...)` paths are the backstop.
    func prepareForTermination() {
        logger.info("[BackgroundKeepAlive] prepareForTermination — stopping location session + Live Activity")
        // [T-ios-bg-idle-grace] Never carry a pending grace timer into termination.
        cancelIdleGrace(reason: "prepareForTermination")
        disarmBackgroundLocation()
        locationTimer?.invalidate()
        locationTimer = nil
        locationUpdating = false
        if locationManager.allowsBackgroundLocationUpdates {
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
        }
        stopBackgroundActivitySession()
        // Belt-and-suspenders: after tearing down our owned session, probe-retract
        // so the system indicator is definitively cleared even if the handle was
        // already lost.
        retractOrphanedLocationSession(caller: "terminate")
        AgentLiveActivityManager.shared.endActivity()
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.locationAuthStatus = status
            logger.info("[BackgroundKeepAlive] Authorization changed: \(status.rawValue)")
            self.evaluateLocationUpdates()
            self.evaluateBackgroundActivitySession()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let loc = locations.last {
            let lat = Self.maskCoordinate(loc.coordinate.latitude)
            let lon = Self.maskCoordinate(loc.coordinate.longitude)
            Task { @MainActor in
                logger.info("[BackgroundKeepAlive] Location update: (\(lat), \(lon)) accuracy=\(loc.horizontalAccuracy)m")
                // Piggyback Live Activity update on location callback —
                // Timer may be suspended in background, but location callbacks keep firing.
                self.updateLiveActivityIfNeeded(source: "location")
            }
        }
    }

    /// Mask a coordinate for privacy: keep first 2 and last 1 digits, replace middle with "..."
    /// e.g. 39.9042 → "39...2", 116.4074 → "11...4"
    nonisolated static func maskCoordinate(_ value: Double) -> String {
        let s = String(format: "%.4f", value)
        guard s.count > 3 else { return s }
        return "\(s.prefix(2))...\(s.suffix(1))"
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            logger.warning("[BackgroundKeepAlive] Location error: \(error.localizedDescription)")
        }
    }

    // MARK: - Evaluate State

    func reevaluate(sessions: Set<String>, enabled: Bool) {
        // [T-ios-scenephase-active-sigkill] If we're mid foreground transition
        // (between willEnterForeground and its deferred yield), defer this
        // reevaluation. It writes @Published isActive; doing so on the
        // transition tick overlaps the SwiftUI view-graph rebuild → potential
        // SIGKILL (same family as the 2026-06-19 mid-request crash).
        if pendingForegroundTransition {
            Task { @MainActor in
                await Task.yield()
                self.reevaluate(sessions: sessions, enabled: enabled)
            }
            return
        }

        // [T-bka-continued-fallback] The continued task follows the run, not
        // isActive: it is also the keep-alive when Enhanced Background is off.
        // [T-bka-la-before-task] The run state is updated here, BEFORE the
        // activate / deactivate branch, so the branch's own evaluate call sees
        // it (no stray submit at run end); the task itself is evaluated after
        // the Live Activity is requested - the user wants the Live Activity,
        // not the system task card, to hold the Dynamic Island (see also
        // AgentLiveActivityManager.relevanceScore).
        let busy = !sessions.isEmpty
        let busyChanged = busy != continuedBusy
        if busyChanged {
            continuedBusy = busy
            if busy { continuedUnavailableThisRun = false }
            if !busy { continuedAwaitingForeground = false }
        }

        let shouldBeActive = !sessions.isEmpty && enabled
        let sessionList = sessions.prefix(5).joined(separator: ",")
        // [T-ios-log-noise-reduction] INFO→DEBUG: reevaluate runs on every
        // session-set / toggle change and was ~482 lines/day even when nothing
        // transitioned. The actual state CHANGES (Activating / Deactivating
        // below) keep their INFO level, so production logs still show the
        // transitions without the per-call no-op chatter.
        logger.debug("[BackgroundKeepAlive] Reevaluate: sessions=\(sessions.count) enabled=\(enabled) isActive=\(self.isActive) shouldBeActive=\(shouldBeActive) ids=[\(sessionList)]")

        if shouldBeActive && !isActive {
            logger.info("[BackgroundKeepAlive] Activating keep-alive (sessions=\(sessions.count))")
            isActive = true
            AgentLiveActivityManager.shared.startActivity(sessions: buildSessionSnapshots())
            startUpdateTimer()
            evaluateContinuedProcessing(caller: "activate")
            evaluateLocationUpdates()
            evaluateBackgroundActivitySession()
            evaluateSilentAudio(caller: "reevaluate-activate")
        } else if !shouldBeActive && isActive {
            logger.info("[BackgroundKeepAlive] Deactivating keep-alive")
            stopUpdateTimer()
            isActive = false
            evaluateContinuedProcessing(caller: "deactivate")
            // [T-ios-live-activity-soft-finish] STOP LOCATION FIRST, fully, before
            // touching the Live Activity. The old order (end Live Activity, then
            // tear down location) let the probe-retract race surface a "ghost"
            // location arrow right as the task ended — it appeared and couldn't be
            // dismissed even though nothing was locating. Quiescing location first
            // closes that window. [T-ios-bgactivitysession-leak]
            disarmBackgroundLocation()
            evaluateLocationUpdates()
            evaluateBackgroundActivitySession()
            retractOrphanedLocationSession(caller: "deactivate")
            evaluateSilentAudio(caller: "reevaluate-deactivate")
            // THEN soft-finish the Live Activity: flip to a completed state
            // (checkmark + last message) and leave it on screen; it's dismissed
            // when the user taps it and Psyche foregrounds.
            Task { await AgentLiveActivityManager.shared.finishActivity() }
        }

        // [T-bka-la-before-task] Evaluated after the activate branch: when
        // that branch runs, it has already requested the Live Activity and
        // then submitted the task (its own evaluate call), so this is a no-op
        // there; it does the submit when no Live Activity starts (Enhanced
        // Background off) and the completion at run end.
        if busyChanged {
            evaluateContinuedProcessing(caller: busy ? "runStart" : "runEnd")
        }
    }
}
