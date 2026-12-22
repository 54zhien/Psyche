import Foundation
import UIKit
import UserNotifications

private let logger = AppLogger(category: "ShortcutDiag")

/// Diagnostics + persistent tracking for AppIntent- triggered runs (Shortcuts automations).
enum ShortcutRunTracker {

    // MARK: - Constants

    private static let pendingRecordsKey = "shortcutDiag.pendingRuns.v1"
    private static let notifiedRunsKey = "shortcutDiag.notifiedRuns.v1"
    private static let staleAge: TimeInterval = 24 * 60 * 60
    private static let notificationCategoryId = "SHORTCUT_KEEPALIVE_GUIDANCE"

    // MARK: - PerformEntry snapshot (concern #1)

    /// One-line structured snapshot of everything relevant at the top of an Intent's `perform()`.
    @MainActor
    static func logPerformEntry(
        intent: String,
        sessionId: String,
        eagerKeepAliveArmed: Bool,
        eagerKeepAliveSkippedReason: String?
    ) {
        let bka = BackgroundKeepAliveManager.shared
        let enhancedOn = bka.enhancedBackgroundEnabled
        let bgSpeakOn = bka.backgroundSpeakEnabled
        let effective = bka.enhancedBackgroundEffective
        let bkaActive = bka.isActive
        let activeSessionsCount = SessionActivityTracker.shared.activeSessions.count
        let notif = cachedNotificationAuthStatus()

        refreshNotificationAuthCache()

        let skippedReasonField = eagerKeepAliveSkippedReason.map { "reason=\($0)" } ?? "reason=nil"
        logger.info(
            "[ShortcutDiag] perform-entry intent=\(intent) session=\(sessionId.prefix(8)) " +
            "enhancedBackgroundEnabled=\(enhancedOn) backgroundSpeakEnabled=\(bgSpeakOn) " +
            "enhancedBackgroundEffective=\(effective) " +
            "notificationAuth=\(notif) " +
            "bkaIsActive=\(bkaActive) activeSessions.count=\(activeSessionsCount) " +
            "eagerKeepAliveArmed=\(eagerKeepAliveArmed) \(skippedReasonField)"
        )
    }

    // MARK: - Pending record (concern #3)

    /// A run that was launched by an Intent and is waiting for the agent loop to finish.
    struct PendingRecord: Codable {
        let id: String
        let intent: String
        let sessionId: String
        let startedAt: Date
        let enhancedBackgroundEnabled: Bool
        let backgroundSpeakEnabled: Bool
        let eagerKeepAliveArmed: Bool
        let eagerKeepAliveSkippedReason: String?
    }

    /// Write a pending record.
    @discardableResult
    @MainActor
    static func markPending(
        intent: String,
        sessionId: String,
        waitForResult: Bool,
        eagerKeepAliveArmed: Bool,
        eagerKeepAliveSkippedReason: String?
    ) -> String {
        guard waitForResult else {
            logger.info("[ShortcutDiag] pending SKIPPED intent=\(intent) session=\(sessionId.prefix(8)) reason=asyncMode(waitForResult=false)")
            return ""
        }
        let bka = BackgroundKeepAliveManager.shared
        let record = PendingRecord(
            id: UUID().uuidString,
            intent: intent,
            sessionId: sessionId,
            startedAt: Date(),
            enhancedBackgroundEnabled: bka.enhancedBackgroundEnabled,
            backgroundSpeakEnabled: bka.backgroundSpeakEnabled,
            eagerKeepAliveArmed: eagerKeepAliveArmed,
            eagerKeepAliveSkippedReason: eagerKeepAliveSkippedReason
        )
        var records = loadRecords()
        records[record.id] = record
        saveRecords(records)
        logger.info("[ShortcutDiag] pending MARKED id=\(record.id.prefix(8)) intent=\(intent) session=\(sessionId.prefix(8)) armed=\(eagerKeepAliveArmed)")
        return record.id
    }

    /// Clear a pending record.
    static func markCompleted(recordId: String, reason: String) {
        guard !recordId.isEmpty else { return }
        var records = loadRecords()
        guard let removed = records.removeValue(forKey: recordId) else { return }
        saveRecords(records)
        let elapsed = Date().timeIntervalSince(removed.startedAt)
        logger.info("[ShortcutDiag] pending CLEARED id=\(recordId.prefix(8)) intent=\(removed.intent) elapsed=\(String(format: "%.1f", elapsed))s reason=\(reason)")
    }

    // MARK: - Foreground scan (concern #3 payoff)

    /// Called from PsycheApp's scenePhase → .active handler.
    @MainActor
    static func checkPendingOnForeground() async {
        var records = loadRecords()
        guard !records.isEmpty else { return }
        var notified = loadNotifiedIds()
        let now = Date()

        var stale: [PendingRecord] = []
        var orphaned: [PendingRecord] = []
        for record in records.values {
            if now.timeIntervalSince(record.startedAt) > staleAge {
                stale.append(record)
            } else {
                orphaned.append(record)
            }
        }

        for r in stale {
            records.removeValue(forKey: r.id)
            notified.remove(r.id)
            logger.info("[ShortcutDiag] pending DROPPED-STALE id=\(r.id.prefix(8)) intent=\(r.intent) age=\(String(format: "%.0f", now.timeIntervalSince(r.startedAt)))s")
        }

        for record in orphaned {
            if await sessionDidComplete(record: record) {
                logger.info(
                    "[ShortcutDiag] pending completion-verified silent clear id=\(record.id.prefix(8)) " +
                    "intent=\(record.intent) session=\(record.sessionId.prefix(8)) — session has a completed " +
                    "assistant reply after startedAt; markCompleted signal was lost, task itself was fine"
                )
                records.removeValue(forKey: record.id)
                notified.remove(record.id)
                continue
            }

            let category = classify(record)
            let alreadyNotified = notified.contains(record.id)
            logger.info(
                "[ShortcutDiag] orphaned pending id=\(record.id.prefix(8)) intent=\(record.intent) " +
                "session=\(record.sessionId.prefix(8)) age=\(String(format: "%.0f", now.timeIntervalSince(record.startedAt)))s " +
                "category=\(category) alreadyNotified=\(alreadyNotified) " +
                "enhancedBackgroundEnabled=\(record.enhancedBackgroundEnabled) " +
                "backgroundSpeakEnabled=\(record.backgroundSpeakEnabled) " +
                "eagerKeepAliveArmed=\(record.eagerKeepAliveArmed)"
            )
            if !alreadyNotified {
                postGuidanceNotification(record: record, category: category)
                notified.insert(record.id)
            }
            records.removeValue(forKey: record.id)
        }

        saveRecords(records)
        saveNotifiedIds(notified)
    }

    // MARK: - Completion verification

    /// Whether `record`'s session demonstrably finished the run this record was tracking.
    @MainActor
    private static func sessionDidComplete(record: PendingRecord) async -> Bool {
        if SessionActivityTracker.shared.activeSessions.contains(record.sessionId) {
            logger.info("[ShortcutDiag] completion-check id=\(record.id.prefix(8)) → still active, not verified")
            return false
        }

        guard !record.sessionId.isEmpty, !record.sessionId.hasPrefix("intent-eager:") else {
            logger.info("[ShortcutDiag] completion-check id=\(record.id.prefix(8)) → placeholder/empty sessionId, not verified")
            return false
        }

        let messages = await ChatStore.shared.loadMessages(sessionId: record.sessionId)
        guard !messages.isEmpty else {
            logger.info("[ShortcutDiag] completion-check id=\(record.id.prefix(8)) → no persisted messages, not verified")
            return false
        }

        let cutoff = record.startedAt.addingTimeInterval(-2)
        let repliesAfterStart = messages.filter {
            $0.role == .assistant && $0.createdAt >= cutoff
        }
        guard !repliesAfterStart.isEmpty else {
            logger.info("[ShortcutDiag] completion-check id=\(record.id.prefix(8)) → no assistant reply after startedAt, not verified")
            return false
        }

        let usableReply = repliesAfterStart.contains { msg in
            guard msg.errorInfo == nil else { return false }
            guard !msg.isInternalBridge else { return false }
            let hasText = msg.parts.contains { part in
                if case .text(let t) = part {
                    return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return false
            }
            return hasText
        }
        if !usableReply {
            logger.info("[ShortcutDiag] completion-check id=\(record.id.prefix(8)) → replies present but all errored/empty/bridge, not verified")
            return false
        }
        return true
    }

    // MARK: - Classification

    enum OrphanCategory: String {
        /// User hadn't turned on the keep-alive toggles - this is the actionable one where guidance actually
        /// helps.
        case keepAliveDisabled
        /// User HAS the toggles on but the run still didn't finish - either a legacy record from before the
        /// eager-arm fix, or a genuinely stuck run for a different reason.
        case keepAliveEnabledButStillOrphaned
    }

    private static func classify(_ record: PendingRecord) -> OrphanCategory {
        let effective = record.enhancedBackgroundEnabled && record.backgroundSpeakEnabled
        return effective ? .keepAliveEnabledButStillOrphaned : .keepAliveDisabled
    }

    // MARK: - Guidance notification

    @MainActor
    private static func postGuidanceNotification(record: PendingRecord, category: OrphanCategory) {
        let notificationsAllowed = UserDefaults.standard.object(forKey: "backgroundNotificationsEnabled") == nil
            || UserDefaults.standard.bool(forKey: "backgroundNotificationsEnabled")
        guard notificationsAllowed else {
            logger.info("[ShortcutDiag] guidance SUPPRESSED id=\(record.id.prefix(8)) reason=backgroundNotificationsEnabled=false")
            return
        }

        let title: String
        let body: String
        switch category {
        case .keepAliveDisabled:
            title = AppLocalized("Automation may not have completed")
            body = AppLocalized("The Shortcut sent to Psyche may not have finished running in the background. Turn on Background Keep-Alive in Settings so automations can complete reliably.")
        case .keepAliveEnabledButStillOrphaned:
            title = AppLocalized("Automation may not have completed")
            body = AppLocalized("A Shortcut sent to Psyche may not have finished. Open the session to check.")
        }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        let action = UNNotificationCategory(
            identifier: notificationCategoryId,
            actions: [],
            intentIdentifiers: []
        )
        NotificationCategoryCenter.shared.register([action])

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = notificationCategoryId
        content.userInfo = [
            "sessionId": record.sessionId,
            "shortcutDiagCategory": category.rawValue,
        ]
        let request = UNNotificationRequest(
            identifier: "shortcutDiag-orphan-\(record.id)",
            content: content,
            trigger: nil
        )
        center.add(request)
        logger.info("[ShortcutDiag] guidance POSTED id=\(record.id.prefix(8)) category=\(category)")
    }

    // MARK: - Notification-auth cache

    private static var _notificationAuthCache: String = UserDefaults.standard.string(forKey: "shortcutDiag.notificationAuthCache.v1") ?? "unknown"

    private static func cachedNotificationAuthStatus() -> String {
        _notificationAuthCache
    }

    private static func refreshNotificationAuthCache() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let value: String
            switch settings.authorizationStatus {
            case .notDetermined: value = "notDetermined"
            case .denied: value = "denied"
            case .authorized: value = "authorized"
            case .provisional: value = "provisional"
            case .ephemeral: value = "ephemeral"
            @unknown default: value = "unknown"
            }
            _notificationAuthCache = value
            UserDefaults.standard.set(value, forKey: "shortcutDiag.notificationAuthCache.v1")
        }
    }

    // MARK: - Storage (UserDefaults, JSON-encoded)

    private static func loadRecords() -> [String: PendingRecord] {
        guard let data = UserDefaults.standard.data(forKey: pendingRecordsKey),
              let decoded = try? JSONDecoder().decode([String: PendingRecord].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func saveRecords(_ records: [String: PendingRecord]) {
        if records.isEmpty {
            UserDefaults.standard.removeObject(forKey: pendingRecordsKey)
            return
        }
        if let encoded = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(encoded, forKey: pendingRecordsKey)
        }
    }

    private static func loadNotifiedIds() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: notifiedRunsKey) ?? [])
    }

    private static func saveNotifiedIds(_ ids: Set<String>) {
        if ids.isEmpty {
            UserDefaults.standard.removeObject(forKey: notifiedRunsKey)
        } else {
            UserDefaults.standard.set(Array(ids), forKey: notifiedRunsKey)
        }
    }
}
