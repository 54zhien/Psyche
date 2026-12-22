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

    /// Start the delay timer that arms background location keep-alive `backgroundLocationArmDelay` seconds
    /// after the app backgrounds.
    func scheduleBackgroundLocationArming() {
        guard appIsInBackground, Self.locationKeepAliveUsed else { return }
        guard !backgroundLocationArmed, backgroundLocationArmTimer == nil else { return }
        let delay = Self.backgroundLocationArmDelay
        logger.info("[BKA][LocationArm] scheduling location keep-alive in \(Int(delay))s")
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backgroundLocationArmTimer = nil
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

    /// Unified location-state cleanup run on every foreground return.
    func cleanupLocationStateOnForeground() {
        disarmBackgroundLocation()
        locationTimer?.invalidate()
        locationTimer = nil
        locationUpdating = false
        if locationManager.allowsBackgroundLocationUpdates {
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
        }
        evaluateBackgroundActivitySession()
        retractOrphanedLocationSession(caller: "foreground")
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
        let mode = Self.locationLAMode
        let shouldRun = isActive && mode != .off && !continuedReplacesLocation && enhancedBackgroundEnabled && hasPermission
            && appIsInBackground && backgroundLocationArmed

        if shouldRun && liveUpdatesTask == nil {
            startBackgroundActivitySession()
        } else if !shouldRun {
            stopBackgroundActivitySession()
        }
    }

    func startBackgroundActivitySession() {
        guard liveUpdatesTask == nil else { return }

        if #available(iOS 17.0, *) {
            let session = CLBackgroundActivitySession()
            bgActivitySession = session
            logger.info("[BKA][LocationLA] CLBackgroundActivitySession created sinceBg=\(Self.ago(self.backgroundEnteredAt))s")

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

    /// One-line location/lifecycle state for the Live Activity push log, so a push can be matched to what
    /// the location side was doing at that moment.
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
            (bgActivitySession as? CLBackgroundActivitySession)?.invalidate()
        }
        bgActivitySession = nil
        if hadSomething {
            logger.info("[BKA][LocationLA] stopped")
        }
    }

    /// Retract a CLBackgroundActivitySession orphaned by a prior force-kill / crash, clearing the pinned
    /// system location indicator.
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

    /// DEBUG only: when set, every automatic orphan retract (AppDelegate launch probe, setup, foreground)
    /// is skipped.
    static let debugAutoRetractDisabledKey = "debug.bka.autoRetractDisabled"
    nonisolated static var debugAutoRetractDisabled: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: debugAutoRetractDisabledKey)
        #else
        return false
        #endif
    }

    #if DEBUG
    /// Run one retract strategy on a leaked session and log each step with its time, so the status bar can
    /// be checked against the log.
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
