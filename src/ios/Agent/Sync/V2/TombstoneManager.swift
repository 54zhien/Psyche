import Foundation

private let logger = AppLogger(category: "SyncConflict")

/// Inbound-deletion gateway for SessionV2 records.
@MainActor
final class TombstoneManager {
    static let shared = TombstoneManager()
    private init() {}

    /// Apply a remote SessionV2 deletion: hard-delete this device's copy.
    @discardableResult
    func applyRemoteSessionDeletion(sessionId: String) async -> Bool {
        let exists = await ChatStore.shared.sessionExists(id: sessionId)
        guard exists else { return false }
        await ChatStore.shared.deleteSessionLocalOnly(sessionId)
        logger.info("[SyncConflict] hard delete applied: type=SessionV2 id=\(sessionId.prefix(8)) source=remoteDeletion")
        return true
    }

    /// Compatibility shim - old callers asked "is this session tombstoned?".
    func isTombstoned(sessionId: String) async -> Bool {
        return false
    }

    /// Diagnostic for debug RPC: list any rows that still carry a legacy tombstone timestamp on disk.
    func allTombstonedSessionIds() async -> [String] {
        await ChatStore.shared.tombstonedSessionIds()
    }

    /// Reconciliation after a full fetch: sessions present locally but absent from the cloud are stale
    /// local copies → hard-delete them.
    func reconcileAfterFullFetch(localSessionIds: Set<String>, cloudSessionIds: Set<String>) async {
        let localOnly = localSessionIds.subtracting(cloudSessionIds)
        guard !localOnly.isEmpty else { return }
        logger.info("[SyncConflict] reconcileAfterFullFetch: \(localOnly.count) local-only session(s), hard-deleting")
        for sid in localOnly {
            _ = await applyRemoteSessionDeletion(sessionId: sid)
        }
    }
}
