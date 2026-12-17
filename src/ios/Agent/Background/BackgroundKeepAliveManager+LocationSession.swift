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
    // MARK: - Background Location Arming (delay before keep-alive)

    /// [T-ios-bg-location-arm-delay] Start the delay timer that arms background
    /// location keep-alive `backgroundLocationArmDelay` seconds after the app
    /// backgrounds. If the app returns to foreground first, `disarmBackgroundLocation`
    /// cancels this and nothing ever spins up. Idempotent: a no-op if a timer is
    /// already pending or location is already armed.
    func scheduleBackgroundLocationArming() {
        guard appIsInBackground, Self.locationKeepAliveUsed else { return }
        guard !backgroundLocationArmed, backgroundLocationArmTimer == nil else { return }
        let delay = Self.backgroundLocationArmDelay
        logger.info("[BKA][LocationArm] scheduling location keep-alive in \(Int(delay))s")
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backgroundLocationArmTimer = nil
                // Re-check we're still backgrounded — a fg blip may have fired
                // after the timer was created but the disarm beat us here.
                guard self.appIsInBackground else {
                    logger.info("[BKA][LocationArm] arm fired but no longer backgrounded — skip")
                    return
                }
                self.backgroundLocationArmed = true
                logger.info("[BKA][LocationArm] armed — starting location keep-alive now")
                self.evaluateLocationUpdates()
                self.evaluateBackgroundActivitySession()
            }
        }
        backgroundLocationArmTimer = timer
        RunLoop.current.add(timer, forMode: .common)
    }

    /// Cancel a pending arm timer and disarm immediately (foreground return).
    func disarmBackgroundLocation() {
        backgroundLocationArmTimer?.invalidate()
        backgroundLocationArmTimer = nil
        if backgroundLocationArmed {
            logger.info("[BKA][LocationArm] disarmed (foreground)")
        }
        backgroundLocationArmed = false
    }

    /// [T-ios-bgactivitysession-leak] Unified location-state cleanup run on every
    /// foreground return. Order matters:
    ///   1. disarm + stop the 5s requestLocation timer (foreground never needs it),
    ///   2. evaluate the iOS17 session — now disarmed, this tears OUR session down,
    ///   3. retract any ORPHANED session (a leak from a prior crash/force-kill that
    ///      our handle can't reach) so a stale indicator never survives a relaunch,
    ///   4. re-sync the Live Activity to the current session set.
    /// This is the single place that guarantees: back in the foreground ⇒ no
    /// location indicator, regardless of how the app last died.
    func cleanupLocationStateOnForeground() {
        disarmBackgroundLocation()
        // Stop the legacy requestLocation timer immediately (foreground).
        locationTimer?.invalidate()
        locationTimer = nil
        locationUpdating = false
        if locationManager.allowsBackgroundLocationUpdates {
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
        }
        // Tear down our own iOS17 session (disarmed ⇒ shouldRun is false).
        evaluateBackgroundActivitySession()
        // Retract any orphaned session our handle can't reach.
        retractOrphanedLocationSession(caller: "foreground")
        // Keep the Live Activity consistent with the live session set.
        updateLiveActivityIfNeeded(source: "foregroundCleanup")
    }

    // MARK: - Location Updates

    func evaluateLocationUpdates() {
        let shouldUpdate = isActive
            && Self.locationLAMode == .continuous
            && !continuedReplacesLocation
            && locationTrackingEnabled
            && appIsInBackground
            && backgroundLocationArmed
            && (locationAuthStatus == .authorizedAlways || locationAuthStatus == .authorizedWhenInUse)
            && liveUpdatesTask == nil

        if shouldUpdate && !locationUpdating {
            logger.info("[BackgroundKeepAlive] Starting location updates (5s interval)")
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = false
            locationUpdating = true
            // Request location immediately, then every 5 seconds
            locationManager.requestLocation()
            locationTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.locationManager.requestLocation()
                }
            }
            RunLoop.current.add(locationTimer!, forMode: .common)
        } else if !shouldUpdate && locationUpdating {
            logger.info("[BackgroundKeepAlive] Stopping location updates")
            locationTimer?.invalidate()
            locationTimer = nil
            locationUpdating = false
        }
    }

    // MARK: - Background Activity Session (iOS 17+)

    func evaluateBackgroundActivitySession() {
        let hasPermission = locationAuthStatus == .authorizedAlways || locationAuthStatus == .authorizedWhenInUse
        // `isActive` is false the moment no agent task is running (see
        // reevaluate). So as soon as the last task finishes, shouldRun flips to
        // false and the session below is torn down immediately — we never keep
        // the location stream (or its system indicator) alive past the work.
        //
        // [T-ios-bg-location-arm-delay] Also gated on appIsInBackground +
        // backgroundLocationArmed: the CLBackgroundActivitySession (and its
        // system location indicator) only starts 15s AFTER backgrounding, never
        // in the foreground. This gives a grace window so brief background blips
        // don't flash the indicator, and keeps the foreground free of location.
        let mode = Self.locationLAMode
        let shouldRun = isActive && mode != .off && !continuedReplacesLocation && enhancedBackgroundEnabled && hasPermission
            && appIsInBackground && backgroundLocationArmed

        // Singleton by construction: this manager is a `.shared` instance and
        // `liveUpdatesTask`/`bgActivitySession` are single-valued, so N
        // concurrent background sessions still drive exactly ONE global
        // CLBackgroundActivitySession + one liveUpdates stream — never one per
        // chat session. The `liveUpdatesTask == nil` guard makes start idempotent.
        if shouldRun && liveUpdatesTask == nil {
            startBackgroundActivitySession()
        } else if !shouldRun {
            // Tear down whenever we shouldn't be running — even if liveUpdatesTask
            // is already nil — so a session orphaned by a prior force-kill (task
            // nil, but the system indicator still pinned) gets explicitly
            // invalidated rather than lingering.
            stopBackgroundActivitySession()
        }
    }

    func startBackgroundActivitySession() {
        guard liveUpdatesTask == nil else { return }

        if #available(iOS 17.0, *) {
            let session = CLBackgroundActivitySession()
            bgActivitySession = session
            logger.info("[BKA][LocationLA] CLBackgroundActivitySession created sinceBg=\(Self.ago(self.backgroundEnteredAt))s")
            // [T-bka-session-single-invalidate] Never read `session.diagnostics`
            // here. When that stream ends (the task iterating it is cancelled)
            // CoreLocation's Swift overlay invalidates the session by itself,
            // and stopBackgroundActivitySession() then invalidates it a second
            // time. Two invalidates in quick succession race inside CoreLocation
            // and crash on its queue (objc_msgSend from
            // _dispatch_call_block_and_release). The same status flags arrive
            // with every live update and are logged by updateFlags(_:).

            liveUpdatesTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let updates = CLLocationUpdate.liveUpdates(.otherNavigation)
                    for try await update in updates {
                        guard !Task.isCancelled else { break }
                        let now = Date()
                        let elapsed = now.timeIntervalSince(self.lastLocationLAUpdate)
                        guard elapsed >= Self.locationLAMinInterval else { continue }
                        self.lastLocationLAUpdate = now
                        let lat = update.location.map { Self.maskCoordinate($0.coordinate.latitude) } ?? "?"
                        let lon = update.location.map { Self.maskCoordinate($0.coordinate.longitude) } ?? "?"
                        logger.info("[BKA][LocationLA] tick (\(lat),\(lon)) \(Self.updateFlags(update)) sinceBg=\(Self.ago(self.backgroundEnteredAt))s — pushing LA update")
                        self.updateLiveActivityIfNeeded(source: "locationLA")
                    }
                } catch {
                    if !Task.isCancelled {
                        logger.error("[BKA][LocationLA] liveUpdates stream error: \(error.localizedDescription)")
                    }
                }
                logger.info("[BKA][LocationLA] stream ended")
                self.liveUpdatesTask = nil
            }
            logger.info("[BKA][LocationLA] liveUpdates stream started")
        }
    }

    // MARK: - Location diagnostics ([T-bka-loc-pulse])

    /// Seconds since `date`, one decimal, or "-" when nil (log helper).
    static func ago(_ date: Date?) -> String {
        guard let date else { return "-" }
        return String(format: "%.1f", Date().timeIntervalSince(date))
    }

    /// The status flags an update carries (iOS 18+), for the tick log.
    @available(iOS 17.0, *)
    static func updateFlags(_ u: CLLocationUpdate) -> String {
        var f = ["hasLocation=\(u.location != nil)"]
        if #available(iOS 18.0, *) {
            if u.insufficientlyInUse { f.append("insufficientlyInUse") }
            if u.locationUnavailable { f.append("locationUnavailable") }
            if u.accuracyLimited { f.append("accuracyLimited") }
            if u.stationary { f.append("stationary") }
            if u.authorizationDenied { f.append("authorizationDenied") }
            if u.authorizationDeniedGlobally { f.append("authorizationDeniedGlobally") }
            if u.authorizationRestricted { f.append("authorizationRestricted") }
            if u.serviceSessionRequired { f.append("serviceSessionRequired") }
            if u.authorizationRequestInProgress { f.append("authorizationRequestInProgress") }
        }
        return f.joined(separator: " ")
    }

    /// One-line location/lifecycle state for the Live Activity push log, so a
    /// push can be matched to what the location side was doing at that moment.
    var liveActivityPushDiag: String {
        let app: String = {
            switch UIApplication.shared.applicationState {
            case .active: return "fg"
            case .inactive: return "inactive"
            case .background: return "bg"
            @unknown default: return "?"
            }
        }()
        let loc = liveUpdatesTask != nil ? "continuous" : "off"
        return "app=\(app) sinceBg=\(appIsInBackground ? Self.ago(backgroundEnteredAt) : "-")s locMode=\(Self.locationLAMode.rawValue) loc=\(loc) silentAudio=\(silentAudioActive) continued=\(continuedTask != nil)"
    }

    func stopBackgroundActivitySession() {
        let hadSomething = liveUpdatesTask != nil || bgActivitySession != nil
        liveUpdatesTask?.cancel()
        liveUpdatesTask = nil
        if #available(iOS 17.0, *) {
            // The one and only invalidate this session ever gets
            // ([T-bka-session-single-invalidate]).
            (bgActivitySession as? CLBackgroundActivitySession)?.invalidate()
        }
        bgActivitySession = nil
        if hadSomething {
            logger.info("[BKA][LocationLA] stopped")
        }
    }

    /// Retract a CLBackgroundActivitySession orphaned by a prior force-kill /
    /// crash, clearing the pinned system location indicator.
    ///
    /// [T-ios-bgactivitysession-leak] When a previous process died without
    /// invalidating its session, iOS keeps the location indicator pinned and
    /// relaunches us on tap. That leaked session belongs to the dead process, so
    /// our `bgActivitySession` is nil and `stopBackgroundActivitySession()`
    /// can't reach it. The only reliable retraction is to create a fresh session
    /// and immediately invalidate it: that hands iOS a live handle for *this*
    /// process which we then explicitly end, clearing the "app is using
    /// background location" status (and its indicator).
    ///
    /// `caller` is logged so we can tell which path (cold start / foreground)
    /// actually cleared a leak. Safe to call whenever WE are not currently
    /// running our own session — guarded on `liveUpdatesTask == nil &&
    /// bgActivitySession == nil` so it never tears down a live, owned session.
    /// Note: it intentionally does NOT skip when a task is active — a leaked
    /// session must be retracted even mid-task; if keep-alive should genuinely
    /// run, the subsequent `evaluateBackgroundActivitySession()` recreates a
    /// fresh, owned session.
    func retractOrphanedLocationSession(caller: String) {
        guard #available(iOS 17.0, *) else { return }
        guard liveUpdatesTask == nil, bgActivitySession == nil else { return }
        if Self.debugAutoRetractDisabled {
            logger.info("[BKA][RetractExp] automatic retract SKIPPED (caller=\(caller)) - experiment switch on")
            return
        }
        let probe = CLBackgroundActivitySession()
        probe.invalidate()
        logger.info("[BKA][LocationLA] retracted orphaned CLBackgroundActivitySession (caller=\(caller))")
    }

    // MARK: - Orphan-retract experiment ([T-bka-orphan-retract-exp], DEBUG)

    /// DEBUG only: when set, every automatic orphan retract (AppDelegate
    /// launch probe, setup, foreground) is skipped, so a session leaked by a
    /// killed process survives into the next one and a retract strategy can be
    /// tried on it in isolation. Always false in Release.
    static let debugAutoRetractDisabledKey = "debug.bka.autoRetractDisabled"
    nonisolated static var debugAutoRetractDisabled: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: debugAutoRetractDisabledKey)
        #else
        return false
        #endif
    }

    #if DEBUG
    /// Run one retract strategy on a leaked session and log each step with
    /// its time, so the status bar can be checked against the log:
    ///   - probe:       new CLBackgroundActivitySession, invalidate at once (what ships)
    ///   - delayed1/5:  the same after 1s / 5s
    ///   - liveUpdates: new session + CLLocationUpdate.liveUpdates; after the
    ///                  first update (15s cap) stop the stream and invalidate
    func debugRetractExperiment(strategy: String) async -> [String: Any] {
        guard #available(iOS 17.0, *) else { return ["ok": false, "error": "iOS 17+ only"] }
        let t0 = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        let tag = "[BKA][RetractExp] strategy=\(strategy)"
        logger.info("\(tag) BEGIN ownSession=\(self.bgActivitySession != nil) ownStream=\(self.liveUpdatesTask != nil) appState=\(UIApplication.shared.applicationState.rawValue)")
        var steps: [String] = []
        func step(_ s: String) { steps.append("\(ms())ms \(s)"); logger.info("\(tag) +\(ms())ms \(s)") }
        switch strategy {
        case "probe", "delayed1", "delayed5":
            let delay: UInt64 = strategy == "delayed1" ? 1 : strategy == "delayed5" ? 5 : 0
            if delay > 0 {
                step("waiting \(delay)s")
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
            let probe = CLBackgroundActivitySession()
            step("session created")
            probe.invalidate()
            step("session invalidated")
        case "liveUpdates":
            let session = CLBackgroundActivitySession()
            step("session created")
            let first = await withTaskGroup(of: String.self) { group -> String in
                group.addTask {
                    do {
                        for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                            return update.location == nil ? "update without location" : "update with location"
                        }
                        return "stream ended without an update"
                    } catch {
                        return "stream error \(error.localizedDescription)"
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    return "no update within 15s"
                }
                let r = await group.next() ?? "nothing"
                group.cancelAll()
                return r
            }
            step("liveUpdates: \(first); stream stopped")
            session.invalidate()
            step("session invalidated")
        default:
            return ["ok": false, "error": "strategy must be probe / delayed1 / delayed5 / liveUpdates"]
        }
        logger.info("\(tag) END")
        return ["ok": true, "strategy": strategy, "steps": steps]
    }
    #endif

}
