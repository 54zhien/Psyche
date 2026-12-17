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
    // MARK: - App Icon Badge

    /// Update the app-icon badge: the live count of running agent sessions
    /// plus the notifications posted while the user was away (see
    /// `AppBadge.total`). When the user has turned the task-notifications
    /// toggle off, running sessions are not counted — Apple HIG treats badge
    /// as a notification affordance, so it inherits that gate. Coming back
    /// to the app clears the unseen part (`clearUnseenBadge`).
    func refreshActiveTaskBadge() {
        refreshActiveTaskBadge(
            sessions: SessionActivityTracker.shared.busySessions,
            enabled: backgroundNotificationsEnabled
        )
    }

    func refreshActiveTaskBadge(sessions: Set<String>, enabled: Bool) {
        let total = AppBadge.total(runningSessions: sessions.count, notificationsEnabled: enabled,
                                   unseenNotifications: unseenBadgeCount)
        UNUserNotificationCenter.current().setBadgeCount(total) { err in
            if let err {
                logger.error("[Badge] setBadgeCount failed: \(err.localizedDescription)")
            }
        }
    }

    // [T-mac-dock-badge] The badge used to be written two ways: this refresh
    // SET it to the running count, and each notification ADDED one to whatever
    // the icon showed. The next refresh (any busy-set change) overwrote the
    // additions, so finished tasks fell off the count. On iPhone the app is
    // usually suspended right after a task ends, which hid it; on a Mac it keeps
    // running. One ledger now: the badge is always recomputed from both parts.

    static let unseenBadgeKey = "appBadgeUnseenNotificationCount"

    /// Notifications posted while the user was away, not yet seen. Persisted so
    /// a relaunch in the background does not reset the icon to the running count.
    var unseenBadgeCount: Int {
        get { UserDefaults.standard.integer(forKey: Self.unseenBadgeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.unseenBadgeKey) }
    }

    /// Count one more notification the user has not seen. Returns the new badge
    /// total for the notification's `content.badge`.
    @discardableResult
    func noteUnseenNotification() -> Int {
        unseenBadgeCount += 1
        refreshActiveTaskBadge()
        let total = AppBadge.total(runningSessions: SessionActivityTracker.shared.busySessions.count,
                                   notificationsEnabled: backgroundNotificationsEnabled,
                                   unseenNotifications: unseenBadgeCount)
        logger.info("[Badge] unseen notification -> unseen=\(unseenBadgeCount) total=\(total)")
        return total
    }

    /// The user is back in the app: what was posted while away has been seen.
    /// The running count stays.
    func clearUnseenBadge() {
        if unseenBadgeCount != 0 {
            logger.info("[Badge] user returned -> clearing unseen=\(unseenBadgeCount)")
        }
        unseenBadgeCount = 0
        refreshActiveTaskBadge()
    }

    // MARK: - User Attention (Mac frontmost)

    /// [T-mac-dock-badge] Mac only: whether Psyche is the frontmost app. See
    /// `UserAttention` for why UIKit's own state cannot answer this on a Mac.
    /// Starts true: a launch normally brings the app to the front, and the
    /// first activate/resign notification corrects it.
    var macAppIsFrontmost = true

    /// Whether the user is not looking at Psyche — the gate for "tell them when
    /// it is done" notifications and the badge.
    var userIsAway: Bool {
        UserAttention.isAway(appState: UIApplication.shared.applicationState,
                             onMac: ProcessInfo.processInfo.isiOSAppOnMac,
                             macAppIsFrontmost: macAppIsFrontmost)
    }

    func observeMacFrontmost() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        let center = NotificationCenter.default
        for (name, frontmost) in [(UserAttention.macDidBecomeActive, true), (UserAttention.macDidResignActive, false)] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.macFrontmostChanged(frontmost) }
                .store(in: &cancellables)
        }
    }

    func macFrontmostChanged(_ frontmost: Bool) {
        guard frontmost != macAppIsFrontmost else { return }
        macAppIsFrontmost = frontmost
        logger.info("[Badge] mac frontmost=\(frontmost) running=\(SessionActivityTracker.shared.busySessions.count) unseen=\(unseenBadgeCount)")
        // Coming back to the window is the Mac's "opened the app": scenePhase
        // never turns .active again there, so PsycheApp's clear does not run.
        if frontmost { clearUnseenBadge() }
    }

    // MARK: - Background Task Notifications

    /// Notification category for background task completion.
    static let bgTaskCategoryId = "BACKGROUND_TASK"

    /// Post a local notification when a background task completes.
    /// - Parameters:
    ///   - sessionTitle: Session/conversation title (shown as notification title)
    ///   - responseSummary: Truncated assistant response text (shown as notification body)
    ///   - sessionId: The session ID for tap-to-open navigation
    ///   - outcome: completed / failed / interrupted (see the method below)
    /// [T-ios-live-activity-privacy-mode] Content-free notification body:
    /// "1 task completed · 2m 15s". The duration is appended only when a start
    /// time is available (a Live Activity run was in flight); otherwise the body
    /// degrades to just the count, per spec — no extra time tracking is added.
    static func privacyNotificationBody(outcome: BackgroundTurnOutcome, startedAt: Date?) -> String {
        let base: String
        switch outcome {
        case .failed: base = AppLocalized("1 task failed")
        case .interrupted: base = AppLocalized("1 task paused")
        case .completed: base = AppLocalized("1 task completed")
        }
        guard let startedAt else { return base }
        let elapsed = Int(Date().timeIntervalSince(startedAt).rounded())
        guard elapsed > 0 else { return base }
        let formatted: String
        if elapsed >= 3600 {
            formatted = String(format: "%dh %dm", elapsed / 3600, (elapsed % 3600) / 60)
        } else if elapsed >= 60 {
            formatted = String(format: "%dm %ds", elapsed / 60, elapsed % 60)
        } else {
            formatted = String(format: "%ds", elapsed)
        }
        return "\(base) · \(formatted)"
    }

    /// - scheduledJobId: [T-sched-notif-in-place] The scheduled task whose firing
    ///   opened this run, if any: its runs update one notification in place.
    /// - outcome: [T-bgnotif-outcome] how the turn really ended; an interrupted
    ///   turn gets ⏸, never ✅.
    func postBackgroundTaskNotification(sessionTitle: String, responseSummary: String, sessionId: String, outcome: BackgroundTurnOutcome = .completed, wasBackground: Bool? = nil, scheduledJobId: String? = nil) {
        guard backgroundNotificationsEnabled else { return }
        // Use the caller-captured snapshot when available (the async Task in
        // endBackgroundProcessing may not run until the app is already active).
        // Fall back to the live check for other call sites.
        let isBackground = wasBackground ?? userIsAway
        guard isBackground else { return }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        let category = UNNotificationCategory(
            identifier: Self.bgTaskCategoryId,
            actions: [],
            intentIdentifiers: []
        )
        // [T-user-ask] Through the shared registry: a bare set() wipes other features' categories.
        NotificationCategoryCenter.shared.register([category])

        let content = UNMutableNotificationContent()
        if liveActivityPrivacyMode {
            // [T-ios-live-activity-privacy-mode] Neutral report only: no session
            // title, no reply summary. sessionId stays in userInfo below so the
            // tap-to-open jump keeps working, and the badge logic is untouched.
            switch outcome {
            case .failed: content.title = AppLocalized("❌ Task failed")
            case .interrupted: content.title = AppLocalized("⏸ Task paused")
            case .completed: content.title = AppLocalized("✅ Task completed")
            }
            content.body = Self.privacyNotificationBody(
                outcome: outcome,
                startedAt: AgentLiveActivityManager.shared.taskStartTime
            )
        } else {
            let mark: String
            switch outcome {
            case .failed: mark = "❌"
            case .interrupted: mark = "⏸"
            case .completed: mark = "✅"
            }
            content.title = "\(mark) \(sessionTitle)"
            content.body = responseSummary
        }
        content.sound = .default
        content.categoryIdentifier = Self.bgTaskCategoryId
        content.userInfo = ["sessionId": sessionId]
        // [T-sched-notif-in-place] A scheduled task's runs share one notification.
        let identifier = BackgroundTaskNotificationID.make(sessionId: sessionId, scheduledJobId: scheduledJobId, now: Date())
        logger.info("[BackgroundNotification] posting notification title=\(content.title.debugDescription) bodyLength=\(content.body.count) sessionId=\(sessionId) id=\(identifier)")

        guard scheduledJobId != nil else {
            deliverBackgroundTaskNotification(content, identifier: identifier, isNewEntry: true, center: center)
            return
        }
        // Updating the entry this task already has in Notification Center is not
        // a new notification: the badge counts it once, not once per run.
        Task { @MainActor in
            let delivered = await center.deliveredNotifications()
            let isNewEntry = !delivered.contains { $0.request.identifier == identifier }
            self.deliverBackgroundTaskNotification(content, identifier: identifier, isNewEntry: isNewEntry, center: center)
        }
    }

    func deliverBackgroundTaskNotification(_ content: UNMutableNotificationContent, identifier: String,
                                                   isNewEntry: Bool, center: UNUserNotificationCenter) {
        if isNewEntry {
            // [T-mac-dock-badge] Through the badge ledger, not "icon + 1".
            content.badge = NSNumber(value: noteUnseenNotification())
        } else {
            logger.info("[BackgroundNotification] updating the delivered notification in place id=\(identifier)")
        }

        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil // deliver immediately
        )
        center.add(request) { error in
            if let error {
                logger.error("[BackgroundNotification] Failed to post: \(error.localizedDescription)")
            }
        }
    }
}
