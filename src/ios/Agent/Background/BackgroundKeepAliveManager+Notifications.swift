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

    /// Update the app-icon badge: the live count of running agent sessions plus the notifications posted
    /// while the user was away (see `AppBadge.total`).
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


    static let unseenBadgeKey = "appBadgeUnseenNotificationCount"

    /// Notifications posted while the user was away, not yet seen.
    var unseenBadgeCount: Int {
        get { UserDefaults.standard.integer(forKey: Self.unseenBadgeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.unseenBadgeKey) }
    }

    /// Count one more notification the user has not seen.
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
    func clearUnseenBadge() {
        if unseenBadgeCount != 0 {
            logger.info("[Badge] user returned -> clearing unseen=\(unseenBadgeCount)")
        }
        unseenBadgeCount = 0
        refreshActiveTaskBadge()
    }

    // MARK: - User Attention (Mac frontmost)

    /// Whether the user is not looking at Psyche - the gate for "tell them when it is done" notifications
    /// and the badge.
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
        if frontmost { clearUnseenBadge() }
    }

    // MARK: - Background Task Notifications

    /// Notification category for background task completion.
    static let bgTaskCategoryId = "BACKGROUND_TASK"

    /// Post a local notification when a background task completes. - Parameters.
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

    /// scheduledJobId: The scheduled task whose firing opened this run, if any: its runs update one
    /// notification in place. - outcome: how the turn really ended; an interrupted turn gets ⏸, never ✅.
    func postBackgroundTaskNotification(sessionTitle: String, responseSummary: String, sessionId: String, outcome: BackgroundTurnOutcome = .completed, wasBackground: Bool? = nil, scheduledJobId: String? = nil) {
        guard backgroundNotificationsEnabled else { return }
        let isBackground = wasBackground ?? userIsAway
        guard isBackground else { return }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        let category = UNNotificationCategory(
            identifier: Self.bgTaskCategoryId,
            actions: [],
            intentIdentifiers: []
        )
        NotificationCategoryCenter.shared.register([category])

        let content = UNMutableNotificationContent()
        if liveActivityPrivacyMode {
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
        let identifier = BackgroundTaskNotificationID.make(sessionId: sessionId, scheduledJobId: scheduledJobId, now: Date())
        logger.info("[BackgroundNotification] posting notification title=\(content.title.debugDescription) bodyLength=\(content.body.count) sessionId=\(sessionId) id=\(identifier)")

        guard scheduledJobId != nil else {
            deliverBackgroundTaskNotification(content, identifier: identifier, isNewEntry: true, center: center)
            return
        }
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
            trigger: nil
        )
        center.add(request) { error in
            if let error {
                logger.error("[BackgroundNotification] Failed to post: \(error.localizedDescription)")
            }
        }
    }
}
