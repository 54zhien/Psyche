//
//  ChatStore+SessionDeletion.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")
private let memDiagLogger = AppLogger(category: "MemDiag")
private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {
    func getMemoryEnabled(sessionId: String) -> Bool {
        let sql = "SELECT memory_enabled FROM sessions WHERE id = ?"
        var stmt: OpaquePointer?
        var rowFound = false
        var enabled = true
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW {
                enabled = sqlite3_column_int(stmt, 0) != 0
                rowFound = true
            }
        }
        sqlite3_finalize(stmt)
        let rawObj = UserDefaults.standard.object(forKey: "memory.global.enabled")
        if rowFound {
            memDiagLogger.info("[MemDiag] getMemoryEnabled sid=\(sessionId.prefix(8)) rowFound=true storedRow=\(enabled) (returning storedRow) globalRaw=\(String(describing: rawObj))")
            return enabled
        }
        if let stored = UserDefaults.standard.object(forKey: "memory.global.enabled") as? Bool {
            memDiagLogger.info("[MemDiag] getMemoryEnabled sid=\(sessionId.prefix(8)) rowFound=false → global=\(stored)")
            return stored
        }
        memDiagLogger.info("[MemDiag] getMemoryEnabled sid=\(sessionId.prefix(8)) rowFound=false global unset → true")
        return true
    }

    func setMemoryEnabled(sessionId: String, enabled: Bool) {
        let sql = "UPDATE sessions SET memory_enabled = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, enabled ? 1 : 0)
            sqlite3_bind_text(stmt, 2, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func deleteSession(_ id: String) {
        invalidateSessionListCache()
        for childId in childSessionIds(of: id) {
            deleteSession(childId)
        }
        markSessionForCloudDeletion(id)

        deleteSessionLocalRowsOnly(id)

        recordDeletedSessionTombstone(id)
    }

    /// Hard-delete a session and its children locally without queuing any cloud delete rows.
    func deleteSessionLocalOnly(_ id: String) {
        for childId in childSessionIds(of: id) {
            deleteSessionLocalOnly(childId)
        }
        deleteSessionLocalRowsOnly(id)
    }

    /// Ids of the hidden child sessions of `parentId`. `ids` plus every descendant child session, any
    /// depth.
    func sessionIdsWithDescendants(_ ids: some Sequence<String>) -> [String] {
        SessionTree.withDescendants(ids) { self.childSessionIds(of: $0) }
    }

    /// Single-integer query for the sweep's diagnostics.
    private func scalarCount(_ sql: String, bind: String? = nil) -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        if let bind { sqlite3_bind_text(stmt, 1, (bind as NSString).utf8String, -1, nil) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    /// Delete child sessions whose parent is gone.
    @discardableResult
    func sweepZombieChildSessions(olderThan cutoff: TimeInterval = 30 * 24 * 60 * 60) -> Int {
        let startedAt = Date()
        let deadline = startedAt.timeIntervalSince1970 - cutoff
        let totalChildren = scalarCount("SELECT COUNT(*) FROM sessions WHERE parent_session_id IS NOT NULL AND parent_session_id != ''")

        let sql = """
            SELECT c.id, c.parent_session_id, c.updated_at
            FROM sessions c
            WHERE c.parent_session_id IS NOT NULL AND c.parent_session_id != ''
              AND c.updated_at < ?
              AND NOT EXISTS (SELECT 1 FROM sessions p WHERE p.id = c.parent_session_id)
            """
        var stmt: OpaquePointer?
        var candidates: [(child: String, parent: String, updatedAt: Double)] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_double(stmt, 1, deadline)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let cid = Self.colText(stmt, 0), pid = Self.colText(stmt, 1)
                let upd = sqlite3_column_double(stmt, 2)
                if !cid.isEmpty, !pid.isEmpty { candidates.append((cid, pid, upd)) }
            }
        }
        sqlite3_finalize(stmt)
        guard !candidates.isEmpty else { return 0 }
        logger.warning("[ZombieSweep] \(candidates.count) candidate(s) of \(totalChildren) child session(s), cutoff \(Int(cutoff / 86400))d")

        var deleted = 0
        var spared = 0
        for (child, parent, updatedAt) in candidates {
            guard !sessionExists(id: parent) else {
                spared += 1
                logger.warning("[ZombieSweep] SPARED child=\(child.prefix(8)) — parent \(parent.prefix(8)) reappeared between query and delete")
                continue
            }
            let msgCount = scalarCount("SELECT COUNT(*) FROM messages WHERE session_id = ?", bind: child)
            let ageDays = Int(startedAt.timeIntervalSince1970 - updatedAt) / 86400
            let descendants = childSessionIds(of: child).count
            logger.warning("[ZombieSweep] DELETE child=\(child.prefix(8)) parent=\(parent.prefix(8)) age=\(ageDays)d msgs=\(msgCount) descendants=\(descendants)")
            deleteSession(child)
            deleted += 1
        }
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        logger.warning("[ZombieSweep] done — deleted=\(deleted) spared=\(spared) of \(candidates.count) candidate(s) in \(ms)ms")
        return deleted
    }

    /// child id → parent id for every child session.
    func sessionParentMap() -> [String: String] {
        let sql = "SELECT id, parent_session_id FROM sessions WHERE parent_session_id IS NOT NULL AND parent_session_id != ''"
        var stmt: OpaquePointer?
        var out: [String: String] = [:]
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let cid = Self.colText(stmt, 0), pid = Self.colText(stmt, 1)
                if !cid.isEmpty, !pid.isEmpty { out[cid] = pid }
            }
        }
        sqlite3_finalize(stmt)
        return out
    }

    func childSessionIds(of parentId: String) -> [String] {
        let sql = "SELECT id FROM sessions WHERE parent_session_id = ?"
        var stmt: OpaquePointer?
        var ids: [String] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (parentId as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let cid = Self.colText(stmt, 0)
                if !cid.isEmpty { ids.append(cid) }
            }
        }
        sqlite3_finalize(stmt)
        return ids
    }

    /// True if a session row exists locally.
    func sessionExists(id: String) -> Bool {
        let sql = "SELECT 1 FROM sessions WHERE id = ? LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func deleteSessionLocalRowsOnly(_ id: String) {
        invalidateSessionListCache()
        Task { @MainActor in
            AgentJobRegistry.shared.dropQueuedDelegations(parent: id, reason: "sessionDeleted")
            AgentJobRegistry.shared.cancelAll(parent: id, reason: "sessionDeleted")
            AgentJobRegistry.shared.cancelAll(session: id, reason: "sessionDeleted")
            AgentJobRegistry.shared.cancelScheduled(createdBy: id, reason: "sessionDeleted", silent: true)
        }
        deleteMessages(sessionId: id)
        deleteCompactMarkers(sessionId: id)
        deleteSessionMedia(id)
        SessionStorageCleanup.removeSessionDirectory(id, psycheBase: psycheBaseURL)
        BrowserTabPool.deletePersistedData(for: id)

        let sql = "DELETE FROM sessions WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        if #available(iOS 17.0, *) {
            Task { @MainActor in CloudSyncEngine.shared.removeSessionCache(id) }
        }
        Task { @MainActor in SessionBadgeStore.shared.clearAll(for: id) }
        Task { @MainActor in
            SessionActivityTracker.shared.setInactive(id, source: "sessionDeleted")
            AgentLiveActivityManager.shared.handleSessionDeleted(id)
        }
    }

    /// Mark a session and all its child records (messages, compact markers) as pending iCloud deletion.
    private func markSessionForCloudDeletion(_ sessionId: String) {
        guard !syncZoneName.isEmpty else { return }
        markDirty(recordType: "Session", recordId: sessionId, operation: "delete")
        let msgSql = "SELECT id FROM messages WHERE session_id = ?"
        var msgStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, msgSql, -1, &msgStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(msgStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(msgStmt) == SQLITE_ROW {
                let msgId = String(cString: sqlite3_column_text(msgStmt, 0))
                markDirty(recordType: "Message", recordId: msgId, operation: "delete")
            }
        }
        sqlite3_finalize(msgStmt)
        let cmSql = "SELECT id FROM compact_markers WHERE session_id = ?"
        var cmStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, cmSql, -1, &cmStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(cmStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(cmStmt) == SQLITE_ROW {
                let cmId = String(cString: sqlite3_column_text(cmStmt, 0))
                markDirty(recordType: "CompactMarker", recordId: cmId, operation: "delete")
            }
        }
        sqlite3_finalize(cmStmt)
        let sessionDir = psycheBaseURL.appendingPathComponent(sessionId, isDirectory: true)
        var fileDeleteCount = 0
        if let enumerator = FileManager.default.enumerator(
            at: sessionDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                guard let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile,
                      isFile else { continue }
                let rel = url.path.replacingOccurrences(of: sessionDir.path + "/", with: "")
                markDirty(recordType: "SessionFile", recordId: "\(sessionId):\(rel)", operation: "delete")
                fileDeleteCount += 1
            }
        }
        iCloudLogger.info("[iCloud] deleteSession \(sessionId.prefix(8)) → cloud delete queued: \(fileDeleteCount) SessionFile records (in addition to Session/Message/CompactMarker tombstones)")
    }

    /// Public entry: queue a SessionFile cloud delete for one file under a session's workspace.
    func markSessionFileForCloudDeletion(sessionId: String, relPath: String) {
        guard !syncZoneName.isEmpty, !sessionId.isEmpty, !relPath.isEmpty else { return }
        markDirty(recordType: "SessionFile",
                  recordId: "\(sessionId):\(relPath)",
                  operation: "delete")
    }
}
