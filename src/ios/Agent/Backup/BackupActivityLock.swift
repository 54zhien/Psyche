import Foundation
import UIKit

private let logger = AppLogger(category: "Backup")

/// Keeps the app running long enough to finish (or safely abandon) a backup when the user switches away
/// mid-operation (review finding I5).
@MainActor
enum BackupBackgroundAssertion {

    /// Run `body` while holding a background-task assertion.
    static func run<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        var id = UIApplication.shared.beginBackgroundTask(withName: name) {
            logger.warning("[Backup] background assertion for \(name) expired")
        }
        if id == .invalid {
            logger.warning("[Backup] beginBackgroundTask REFUSED for \(name) — no OS grant held")
        }
        defer {
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
        return try await body()
    }
}

/// Process-wide exclusion for backup operations (review finding I3).
actor BackupActivityLock {
    static let shared = BackupActivityLock()

    enum Activity: String {
        case export
        case restore
    }

    struct Busy: LocalizedError {
        let current: Activity
        var errorDescription: String? {
            switch current {
            case .export:
                return AppLocalized("A backup is already in progress. Wait for it to finish and try again.")
            case .restore:
                return AppLocalized("A restore is already in progress. Wait for it to finish and try again.")
            }
        }
    }

    private var current: Activity?

    /// Run `body` exclusively, or throw `Busy` if something else holds the lock.
    func withLock<T>(_ activity: Activity,
                     _ body: () async throws -> T) async throws -> T {
        if let current {
            logger.warning("[Backup] refusing \(activity.rawValue): \(current.rawValue) already running")
            throw Busy(current: current)
        }
        current = activity
        defer { current = nil }
        return try await body()
    }

    var isBusy: Bool { current != nil }
}
