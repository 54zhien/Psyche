//
//  ChatStore+Tombstones.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {
    // MARK: - Recent-delete tombstones (resurrection guard)

    /// Record that `sessionId` was just deleted locally, so an inbound merge arriving before the cloud
    /// delete tombstone lands will not re-insert it.
    func recordDeletedSessionTombstone(_ sessionId: String, at: Date = Date()) {
        let sql = "INSERT OR REPLACE INTO deleted_session_tombstones (session_id, deleted_at) VALUES (?, ?)"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
        sqlite3_bind_double(stmt, 2, at.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    /// The timestamp `sessionId` was locally deleted, or nil if it has no recent-delete tombstone.
    func deletedSessionTombstone(_ sessionId: String) -> Date? {
        let sql = "SELECT deleted_at FROM deleted_session_tombstones WHERE session_id = ? LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    /// True when `sessionId` has a recent-delete tombstone at least as new as `remoteUpdatedAt` - i.e. the
    /// inbound record is the just-deleted one coming back, not a genuine newer re-create.
    func isResurrectionOfDeleted(_ sessionId: String, remoteUpdatedAt: Date) -> Bool {
        guard let deletedAt = deletedSessionTombstone(sessionId) else { return false }
        return remoteUpdatedAt.timeIntervalSince1970 <= deletedAt.timeIntervalSince1970 + 5
    }


    /// Record that record `id` of `type` was just deleted locally.
    func recordDeletedRecordTombstone(type: String, id: String, at: Date = Date()) {
        let sql = "INSERT OR REPLACE INTO deleted_record_tombstones (record_type, record_id, deleted_at) VALUES (?, ?, ?)"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, (type as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (id as NSString).utf8String, -1, nil)
        sqlite3_bind_double(stmt, 3, at.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    /// The timestamp record `id` of `type` was locally deleted, or nil.
    private func deletedRecordTombstone(type: String, id: String) -> Date? {
        let sql = "SELECT deleted_at FROM deleted_record_tombstones WHERE record_type = ? AND record_id = ? LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, (type as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (id as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    /// True when the inbound record is the just-deleted one coming back (its remote timestamp is not newer
    /// than the local deletion, +5s skew slack) rather than a genuine newer re-create.
    func isRecentlyDeletedRecord(type: String, id: String, remoteUpdatedAt: Date) -> Bool {
        guard let deletedAt = deletedRecordTombstone(type: type, id: id) else { return false }
        return remoteUpdatedAt.timeIntervalSince1970 <= deletedAt.timeIntervalSince1970 + 5
    }

    /// Set or clear the v2 soft-delete tombstone on a session row.
    func setSessionTombstone(sessionId: String, at: Date?) {
        invalidateSessionListCache(sessionId: sessionId)
        let sql = "UPDATE sessions SET remote_tombstoned_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        if let date = at {
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        sqlite3_bind_text(stmt, 2, (sessionId as NSString).utf8String, -1, nil)
        _ = sqlite3_step(stmt)
    }

    /// Returns the tombstone timestamp (or nil if not tombstoned / row missing).
    func sessionTombstone(sessionId: String) -> Date? {
        let sql = "SELECT remote_tombstoned_at FROM sessions WHERE id = ? LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        if sqlite3_column_type(stmt, 0) == SQLITE_NULL { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    /// All currently-tombstoned session ids - diagnostic.
    func tombstonedSessionIds() -> [String] {
        let sql = "SELECT id FROM sessions WHERE remote_tombstoned_at IS NOT NULL"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return ids }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cstr = sqlite3_column_text(stmt, 0) {
                ids.append(String(cString: cstr))
            }
        }
        return ids
    }

    /// Cascade-mark every record in a session's tree dirty (Session + Messages + CompactMarkers) for v2
    /// push, and clear the tombstone.
    @discardableResult
    func resurrectSessionTreeIfTombstoned(sessionId: String) -> Bool {
        guard sessionTombstone(sessionId: sessionId) != nil else { return false }
        markDirtyRowOnly(recordType: "SessionV2", recordId: sessionId)
        let msgSql = "SELECT id FROM messages WHERE session_id = ?"
        var stmt: OpaquePointer?
        var msgCount = 0
        if sqlite3_prepare_v2(db, msgSql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cstr = sqlite3_column_text(stmt, 0) {
                    let mid = String(cString: cstr)
                    markDirtyRowOnly(recordType: "MessageV2", recordId: mid)
                    msgCount += 1
                }
            }
        }
        sqlite3_finalize(stmt)
        let markers = compactMarkers(sessionId: sessionId)
        for m in markers {
            markDirtyRowOnly(recordType: "CompactMarkerV2", recordId: m.id)
        }
        let fileCount = scanAndMarkSessionFilesForResurrect(sessionId: sessionId)
        setSessionTombstone(sessionId: sessionId, at: nil)
        iCloudLogger.info("[SyncConflict] resurrect cascade auto: sessionId=\(sessionId.prefix(8)) Session=1 Messages=\(msgCount) CompactMarkers=\(markers.count) SessionFiles=\(fileCount)")
        return true
    }

    /// Resurrect-time SessionFile scanner.
    private func scanAndMarkSessionFilesForResurrect(sessionId: String) -> Int {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let sessionDir = library.appendingPathComponent("PsycheChat/psyche/\(sessionId)")
        guard let enumerator = FileManager.default.enumerator(
            at: sessionDir, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            guard let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile, isFile else { continue }
            let relativePath = url.path.replacingOccurrences(of: sessionDir.path + "/", with: "")
            let recordId = "\(sessionId):\(relativePath)"
            markDirtyRowOnly(recordType: "SessionFileV2", recordId: recordId)
            count += 1
        }
        return count
    }

    /// Internal helper: write a v2 dirty row directly without scheduling a send (the caller's outer
    /// markDirty already triggered it).
    private func markDirtyRowOnly(recordType: String, recordId: String) {
        guard !syncZoneName.isEmpty else { return }
        let zoneName = syncZoneName
        let sql = """
            INSERT OR REPLACE INTO sync_dirty_records (record_type, record_id, zone_name, operation)
            VALUES (?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, (recordType as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (recordId as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 3, (zoneName as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 4, ("upsert" as NSString).utf8String, -1, nil)
        _ = sqlite3_step(stmt)
    }

    /// Resolve the parent sessionId for a v1/v2 record being marked dirty, when it falls under a
    /// session-scoped record type.
    private func parentSessionId(forV1 recordType: String, recordId: String) -> String? {
        switch recordType {
        case "Session":
            return recordId
        case "Message":
            return messageSessionId(id: recordId)
        case "CompactMarker":
            return compactMarkerSessionId(id: recordId)
        case "SessionFile":
            let parts = recordId.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return String(parts[0])
        default:
            return nil
        }
    }

    /// SessionId of the parent for a CompactMarker id.
    private func compactMarkerSessionId(id: String) -> String? {
        let sql = "SELECT session_id FROM compact_markers WHERE id = ? LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cstr = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: cstr)
    }

    /// Returns every locally-stored session id (for §3.6.0 scenario E fullFetch reconciliation).
    func allSessionIds() -> [String] {
        let sql = "SELECT id FROM sessions"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return ids }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cstr = sqlite3_column_text(stmt, 0) {
                ids.append(String(cString: cstr))
            }
        }
        return ids
    }
}
