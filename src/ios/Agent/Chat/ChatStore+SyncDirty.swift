//
//  ChatStore+SyncDirty.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

// MARK: - Sync Support

private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {

    // MARK: - Sync Dirty Tracking

    /// Mark a record as needing sync to iCloud.
    func markDirty(recordType: String, recordId: String, operation: String = "upsert", priority: Int = 0) {
        guard !syncZoneName.isEmpty else {
            iCloudLogger.info("[iCloudTrace] markDirty SKIP type=\(recordType) id=\(recordId.prefix(20)) op=\(operation) reason=zoneEmpty(syncNotInitialized)")
            return
        }
        guard UploadPolicy.allowsRecordType(recordType) else {
            iCloudLogger.info("[iCloudTrace] markDirty SKIP type=\(recordType) id=\(recordId.prefix(20)) op=\(operation) reason=uploadPolicyDisabled(user-toggled-off-in-Settings)")
            return
        }
        if operation == "delete",
           ["Skill", "EnvVarItem", "CompactMarker", "MCPServerItem", "Folder",
            "ProviderInstanceV3", "ProviderModelEntryV3", "ProviderModelGroupV3",
            "ProviderThinkingRuleV3", "SubAgentV3", "Message"].contains(recordType) {
            recordDeletedRecordTombstone(type: recordType, id: recordId)
        }
        if priority == 0 {
            iCloudLogger.debug("[iCloudTrace] markDirty type=\(recordType) id=\(recordId.prefix(20)) op=\(operation)")
        }
        let zoneName = syncZoneName
        let now = Date().timeIntervalSince1970
        let sql = """
            INSERT OR REPLACE INTO sync_dirty_records (record_type, record_id, zone_name, operation, priority, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
        """
        let v2Type = Self.v2RecordType(forV1: recordType)
        let v2Enabled = UserDefaults.standard.bool(forKey: "cloudSync.v2.enabled")
        let migStatus = UserDefaults.standard.string(forKey: "cloudSync.v2.migrationStatus") ?? "pending"
        let v1Paused = v2Enabled && migStatus != "failed"
        let writeV1Row = !(v1Paused && v2Type != recordType)
        var stmt: OpaquePointer?
        var prepareRC: Int32 = 0
        var stepRC: Int32 = -999
        var changesAfter: Int32 = -1
        if writeV1Row {
            prepareRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            if prepareRC == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (recordType as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (recordId as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (zoneName as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (operation as NSString).utf8String, -1, nil)
                sqlite3_bind_int(stmt, 5, Int32(priority))
                sqlite3_bind_double(stmt, 6, now)
                stepRC = sqlite3_step(stmt)
                changesAfter = Int32(sqlite3_changes(db))
            }
            sqlite3_finalize(stmt)
        }
        if recordType.hasPrefix("Memory") || recordType == "SoulV2" {
            let errMsg = String(cString: sqlite3_errmsg(db))
            iCloudLogger.info("[iCloudTrace] markDirty SQL type=\(recordType) id=\(recordId.prefix(20)) prepareRC=\(prepareRC) stepRC=\(stepRC) changes=\(changesAfter) errmsg=\(errMsg) v1RowWritten=\(writeV1Row)")
        }
        if v2Type != recordType {
            var v2Stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &v2Stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(v2Stmt, 1, (v2Type as NSString).utf8String, -1, nil)
                sqlite3_bind_text(v2Stmt, 2, (recordId as NSString).utf8String, -1, nil)
                sqlite3_bind_text(v2Stmt, 3, (zoneName as NSString).utf8String, -1, nil)
                sqlite3_bind_text(v2Stmt, 4, (operation as NSString).utf8String, -1, nil)
                sqlite3_bind_int(v2Stmt, 5, Int32(priority))
                sqlite3_bind_double(v2Stmt, 6, now)
                sqlite3_step(v2Stmt)
            }
            sqlite3_finalize(v2Stmt)

        }
        if !syncSendDeferred {
            if #available(iOS 17.0, *) {
                Task { @MainActor in
                    if SyncV2Bootstrap.isEnabled {
                        SyncCore.shared.scheduleSend()
                    } else {
                        CloudSyncEngine.shared.scheduleSend()
                    }
                }
            }
        }
    }

    /// Map a v1 record type name to its v2 counterpart for dual-writing.
    private static func v2RecordType(forV1 v1Type: String) -> String {
        switch v1Type {
        case "Session":         return "SessionV2"
        case "Message":         return "MessageV2"
        case "CompactMarker":   return "CompactMarkerV2"
        case "SessionFile":     return "SessionFileV2"
        case "Skill":           return "SkillV2"
        case "ProviderConfig":  return "ProviderConfigV2"
        case "EnvVar":          return "EnvVarV2"
        case "SyncDevice":      return "SyncDeviceV2"
        case "Soul":            return "SoulV2"
        case "Folder":          return "FolderV2"
        default:                return v1Type
        }
    }

    /// Force-mark everything locally syncable as dirty for a full re-upload to iCloud.
    func markAllLocalForReupload(force: Bool = false) {
        guard !syncZoneName.isEmpty else { return }
        let initialDoneKey = "cloudSync.v2.initialBacklogMarked"
        let alreadyDone = UserDefaults.standard.bool(forKey: initialDoneKey)
        if !force && alreadyDone {
            let counts = countDirtyRecords()
            iCloudLogger.info("[iCloud] markAllLocalForReupload skipped (initial backlog already marked, dirty=\(counts.total)). Pass force=true to re-mark.")
            kickHistoricalBacklogScan(force: false)
            return
        }
        let backlogPriority = 1


        let recentLimit = 100
        let recentSessSql = """
            SELECT s.id FROM sessions s
            WHERE EXISTS (SELECT 1 FROM messages m WHERE m.session_id = s.id)
            ORDER BY s.updated_at DESC
            LIMIT \(recentLimit)
            """
        var recentIds: [String] = []
        var rsStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, recentSessSql, -1, &rsStmt, nil) == SQLITE_OK {
            while sqlite3_step(rsStmt) == SQLITE_ROW {
                recentIds.append(String(cString: sqlite3_column_text(rsStmt, 0)))
            }
        }
        sqlite3_finalize(rsStmt)
        for sid in recentIds {
            stageSessionAndChildrenForReupload(sessionId: sid, priority: backlogPriority)
        }
        iCloudLogger.info("[iCloud] markAllLocalForReupload Phase A: staged \(recentIds.count) recent sessions + singletons (priority=\(backlogPriority))")
        if let oldestRecent = recentIds.last,
           let oldestUpdatedAt = sessionUpdatedAt(id: oldestRecent) {
            UserDefaults.standard.set(oldestUpdatedAt.timeIntervalSince1970,
                                      forKey: "cloudSync.v2.backlogScanCursorAt")
        } else {
            UserDefaults.standard.set(Date().timeIntervalSince1970,
                                      forKey: "cloudSync.v2.backlogScanCursorAt")
        }
        UserDefaults.standard.set(true, forKey: initialDoneKey)

        kickHistoricalBacklogScan(force: true)
    }

    /// Look up `sessions.updated_at` for a single session.
    private func sessionUpdatedAt(id: String) -> Date? {
        let sql = "SELECT updated_at FROM sessions WHERE id = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    /// Stage one session + all its messages/markers/files dirty.
    @discardableResult
    private func stageSessionAndChildrenForReupload(sessionId: String, priority: Int) -> Int {
        markDirty(recordType: "Session", recordId: sessionId, priority: priority)
        let msgSql = "SELECT id FROM messages WHERE session_id = ?"
        var msgStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, msgSql, -1, &msgStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(msgStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(msgStmt) == SQLITE_ROW {
                markDirty(recordType: "Message",
                          recordId: String(cString: sqlite3_column_text(msgStmt, 0)),
                          priority: priority)
            }
        }
        sqlite3_finalize(msgStmt)
        let cmSql = "SELECT id FROM compact_markers WHERE session_id = ?"
        var cmStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, cmSql, -1, &cmStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(cmStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(cmStmt) == SQLITE_ROW {
                markDirty(recordType: "CompactMarker",
                          recordId: String(cString: sqlite3_column_text(cmStmt, 0)),
                          priority: priority)
            }
        }
        sqlite3_finalize(cmStmt)
        let fileCount = scanAndMarkSessionFiles(sessionId: sessionId, priority: priority)
        if fileCount > 0 {
            let key = "cloudSync.v2.estimatedExtraSessionFiles"
            let prev = UserDefaults.standard.integer(forKey: key)
            UserDefaults.standard.set(prev + fileCount, forKey: key)
        }
        return fileCount
    }

    /// Baseline record count for the migration progress UI's denominator.
    func countBacklogBaseline() -> (sessions: Int, messages: Int, compactMarkers: Int, singletons: Int) {
        var sessions = 0, messages = 0, markers = 0
        var stmt: OpaquePointer?
        let sessSql = "SELECT COUNT(*) FROM sessions s WHERE EXISTS (SELECT 1 FROM messages m WHERE m.session_id = s.id)"
        if sqlite3_prepare_v2(db, sessSql, -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            sessions = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        stmt = nil
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM messages", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            messages = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        stmt = nil
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM compact_markers", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            markers = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        return (sessions: sessions, messages: messages, compactMarkers: markers, singletons: 2)
    }

    /// Phase B: paginated background scan of older sessions.
    nonisolated(unsafe) private static var historicalScanInFlight = false
    private func kickHistoricalBacklogScan(force: Bool) {
        if !force && Self.historicalScanInFlight { return }
        Self.historicalScanInFlight = true
        Task { [weak self] in
            await self?.runHistoricalBacklogScan()
            await MainActor.run { Self.historicalScanInFlight = false }
        }
    }

    private func runHistoricalBacklogScan() async {
        let cursorKey = "cloudSync.v2.backlogScanCursorAt"
        let cancelKey = "cloudSync.v2.backlogScanCanceled"
        let windowSize = 100
        let backlogPriority = 1
        var totalStaged = 0
        var passes = 0
        while !Task.isCancelled {
            if UserDefaults.standard.bool(forKey: cancelKey) {
                iCloudLogger.info("[iCloud] historicalBacklogScan: cancel flag set, stopping. totalStaged=\(totalStaged) passes=\(passes)")
                return
            }
            let cursor = UserDefaults.standard.double(forKey: cursorKey)
            guard cursor > 0 else {
                iCloudLogger.info("[iCloud] historicalBacklogScan: cursor=0 (drained), totalStaged=\(totalStaged) passes=\(passes)")
                return
            }
            let sql = """
                SELECT id, updated_at FROM sessions
                WHERE updated_at < ?
                  AND EXISTS (SELECT 1 FROM messages m WHERE m.session_id = sessions.id)
                ORDER BY updated_at DESC
                LIMIT \(windowSize)
                """
            var batch: [(id: String, updatedAt: Double)] = []
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, cursor)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let sid = String(cString: sqlite3_column_text(stmt, 0))
                    let updatedAt = sqlite3_column_double(stmt, 1)
                    batch.append((sid, updatedAt))
                }
            }
            sqlite3_finalize(stmt)
            if batch.isEmpty {
                iCloudLogger.info("[iCloud] historicalBacklogScan: window empty, finished. totalStaged=\(totalStaged) passes=\(passes)")
                UserDefaults.standard.set(0.0, forKey: cursorKey)
                return
            }
            for (sid, _) in batch {
                stageSessionAndChildrenForReupload(sessionId: sid, priority: backlogPriority)
                totalStaged += 1
            }
            if let oldest = batch.last?.updatedAt {
                UserDefaults.standard.set(oldest, forKey: cursorKey)
            }
            passes += 1
            iCloudLogger.info("[iCloud] historicalBacklogScan: pass=\(passes) staged=\(batch.count) cumulative=\(totalStaged) cursorNext=\(batch.last?.updatedAt ?? 0)")

            let drainThreshold = 5_000
            let drainDeadline = Date().addingTimeInterval(30 * 60)
            while Date() < drainDeadline, !Task.isCancelled {
                let dirty = countDirtyRecords()
                if dirty.total < drainThreshold { break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Force-mark a session and all its messages/compact markers as dirty for iCloud sync.
    func forceMarkSessionDirty(sessionId: String) {
        markDirty(recordType: "Session", recordId: sessionId)
        let msgSql = "SELECT id FROM messages WHERE session_id = ?"
        var msgStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, msgSql, -1, &msgStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(msgStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(msgStmt) == SQLITE_ROW {
                let msgId = String(cString: sqlite3_column_text(msgStmt, 0))
                markDirty(recordType: "Message", recordId: msgId)
            }
        }
        sqlite3_finalize(msgStmt)
        let cmSql = "SELECT id FROM compact_markers WHERE session_id = ?"
        var cmStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, cmSql, -1, &cmStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(cmStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(cmStmt) == SQLITE_ROW {
                let cmId = String(cString: sqlite3_column_text(cmStmt, 0))
                markDirty(recordType: "CompactMarker", recordId: cmId)
            }
        }
        sqlite3_finalize(cmStmt)
        scanAndMarkSessionFiles(sessionId: sessionId)
    }

    /// Backfill: merge all remote_sessions and remote_messages into local tables.
    func backfillRemoteToLocal() {
        iCloudLogger.info("[iCloud] backfillRemoteToLocal: starting")
        let sCount = execCount("""
            INSERT OR IGNORE INTO sessions (id, title, category, model_id, created_at, updated_at, remote_origin_device_id)
            SELECT rs.id, rs.title, rs.category, rs.model_id, rs.created_at, rs.updated_at, rs.device_id
            FROM remote_sessions rs
            WHERE NOT EXISTS (SELECT 1 FROM sessions s WHERE s.id = rs.id)
        """)
        iCloudLogger.info("[iCloud] backfillRemoteToLocal: inserted \(sCount) sessions")

        let mCount = execCount("""
            INSERT OR IGNORE INTO messages (id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count, updated_at, part_flags)
            SELECT rm.id, rm.session_id, rm.role, rm.parts_json, rm.created_at, rm.token_usage, rm.sort_order, rm.reasoning_content, rm.stream_interrupt_count, rm.created_at, \(Self.partFlagsSQLExpr("rm.parts_json"))
            FROM remote_messages rm
            WHERE EXISTS (SELECT 1 FROM sessions s WHERE s.id = rm.session_id)
              AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id = rm.id)
        """)
        iCloudLogger.info("[iCloud] backfillRemoteToLocal: inserted \(mCount) messages")

        iCloudLogger.info("[iCloud] backfillRemoteToLocal: done")
    }

    /// Execute SQL and return number of changes.
    private func execCount(_ sql: String) -> Int {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            return Int(sqlite3_changes(db))
        }
        sqlite3_finalize(stmt)
        return 0
    }

    /// Mark a session as successfully synced to iCloud.
    func markSessionSynced(id: String) {
        let sql = "UPDATE sessions SET last_synced_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, (id as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    struct DirtyRecord {
        let recordType: String
        let recordId: String
        let zoneName: String
        let operation: String
    }

    /// Record types belonging to the V2 sync surface.
    fileprivate static let v2SyncRecordTypes: [String] = [
        "SessionV2", "MessageV2", "CompactMarkerV2", "SessionFileV2",
        "FolderV2",
        "SkillV2", "ProviderConfigV2", "EnvVarV2", "EnvVarItem",
        "EnvVarStateItem",  // [T-envvar-disable]
        "SyncDeviceV2", "SoulV2",
        "MemoryGlobalV2", "MemoryDailyV2",
        "ProviderInstanceV3", "ProviderModelEntryV3", "ProviderModelGroupV3",
        "ProviderThinkingRuleV3",
        "SubAgentV3",
        "MCPServerItem",
    ]

    /// Pre-built SQL IN-list fragment for `v2SyncRecordTypes`.
    fileprivate static let v2SyncRecordTypesSQL: String =
        v2SyncRecordTypes.map { "'\($0)'" }.joined(separator: ",")

    /// Load dirty records for sync. `v2Only=true` filters to record types the v2 SyncCore knows how to
    /// build (suffix `V2`).
    func dumpAllDirtyTypes() -> [(type: String, count: Int)] {
        var result: [(type: String, count: Int)] = []
        var stmt: OpaquePointer?
        let sql = "SELECT record_type, COUNT(*) FROM sync_dirty_records GROUP BY record_type"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let t = String(cString: sqlite3_column_text(stmt, 0))
                let c = Int(sqlite3_column_int(stmt, 1))
                result.append((t, c))
            }
        }
        sqlite3_finalize(stmt)
        return result
    }

    func loadDirtyRecords(v2Only: Bool = false) -> [DirtyRecord] {
        let whereClause = v2Only ? "WHERE record_type IN (\(Self.v2SyncRecordTypesSQL))" : ""
        let sql = """
            SELECT record_type, record_id, zone_name, operation FROM sync_dirty_records
            \(whereClause)
            ORDER BY priority ASC,
                CASE record_type
                    WHEN 'Session' THEN 0
                    WHEN 'SessionV2' THEN 0
                    WHEN 'Message' THEN 1
                    WHEN 'MessageV2' THEN 1
                    ELSE 2
                END,
                created_at ASC
            LIMIT 100
        """
        var stmt: OpaquePointer?
        var records: [DirtyRecord] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                records.append(DirtyRecord(
                    recordType: String(cString: sqlite3_column_text(stmt, 0)),
                    recordId: String(cString: sqlite3_column_text(stmt, 1)),
                    zoneName: String(cString: sqlite3_column_text(stmt, 2)),
                    operation: String(cString: sqlite3_column_text(stmt, 3))
                ))
            }
        }
        sqlite3_finalize(stmt)
        return records
    }

    /// V2-only dirty counts split by priority. priority=0 → user writes, priority=1 → migration backlog.
    func countDirtyV2ByPriority() -> (newCount: Int, migrationCount: Int) {
        let sql = "SELECT priority, COUNT(*) FROM sync_dirty_records WHERE record_type IN (\(Self.v2SyncRecordTypesSQL)) GROUP BY priority"
        var stmt: OpaquePointer?
        var newCount = 0, migrationCount = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let p = Int(sqlite3_column_int(stmt, 0))
                let c = Int(sqlite3_column_int(stmt, 1))
                if p == 0 { newCount = c } else { migrationCount += c }
            }
        }
        sqlite3_finalize(stmt)
        return (newCount, migrationCount)
    }

    func countDirtyRecords() -> (total: Int, byType: [String: Int]) {
        let sql = "SELECT record_type, COUNT(*) FROM sync_dirty_records GROUP BY record_type"
        var stmt: OpaquePointer?
        var byType: [String: Int] = [:]
        var total = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let type = String(cString: sqlite3_column_text(stmt, 0))
                let count = Int(sqlite3_column_int(stmt, 1))
                byType[type] = count
                total += count
            }
        }
        sqlite3_finalize(stmt)
        return (total, byType)
    }

    /// Mark every record belonging to a session - Session itself, all its Messages, CompactMarkers, and
    /// SessionFiles - as dirty so they will be re-pushed to iCloud on the next send pass.
    @discardableResult
    func forceSyncSession(_ sessionId: String) -> Int {
        guard !syncZoneName.isEmpty else { return 0 }
        var count = 0
        markDirty(recordType: "Session", recordId: sessionId)
        count += 1
        var mStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM messages WHERE session_id = ?", -1, &mStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(mStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(mStmt) == SQLITE_ROW {
                markDirty(recordType: "Message", recordId: String(cString: sqlite3_column_text(mStmt, 0)))
                count += 1
            }
        }
        sqlite3_finalize(mStmt)
        var cStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM compact_markers WHERE session_id = ?", -1, &cStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(cStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(cStmt) == SQLITE_ROW {
                markDirty(recordType: "CompactMarker", recordId: String(cString: sqlite3_column_text(cStmt, 0)))
                count += 1
            }
        }
        sqlite3_finalize(cStmt)
        let fileCount = scanAndMarkSessionFiles(sessionId: sessionId, priority: 0)
        count += fileCount
        iCloudLogger.info("[iCloud] forceSyncSession(\(sessionId.prefix(8))) marked \(count) records dirty")
        return count
    }

    /// Outcome of a Force Pull attempt.
    enum ForcePullOutcome {
        /// Cloud returned ≥1 record; local was wiped and replaced. localDeleted counts messages+markers that
        /// existed locally before the swap.
        case applied(pulledFromCloud: Int, localDeleted: Int)
        /// Cloud returned 0 records or threw - local rows are preserved untouched.
        case cloudEmpty
        /// Underlying transport threw an error.
        case failed(String)
    }

    /// Reconcile a session against cloud truth.
    func forcePullSession(sessionId: String) async -> ForcePullOutcome {
        invalidateSessionListCache(sessionId: sessionId)
        iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) START — pulling cloud first, local untouched")

        let pullResult: ([PortableRecord], Error?)
        if #available(iOS 17.0, *) {
            pullResult = await SyncCore.shared.fetchSessionPortables(sessionId: sessionId)
        } else {
            iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) iOS < 17 — pull unavailable")
            return .failed(AppLocalized("Force Pull requires iOS 17 or newer."))
        }
        let portables = pullResult.0
        if let err = pullResult.1 {
            iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) transport err: \(err.localizedDescription) — keeping local intact")
            return .failed(err.localizedDescription)
        }
        if portables.isEmpty {
            iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) cloud returned 0 records — keeping local intact")
            return .cloudEmpty
        }
        iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) cloud returned \(portables.count) records — committing swap")

        var messageIds: [String] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM messages WHERE session_id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                messageIds.append(String(cString: sqlite3_column_text(stmt, 0)))
            }
        }
        sqlite3_finalize(stmt)
        var markerIds: [String] = []
        var mStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM compact_markers WHERE session_id = ?", -1, &mStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(mStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(mStmt) == SQLITE_ROW {
                markerIds.append(String(cString: sqlite3_column_text(mStmt, 0)))
            }
        }
        sqlite3_finalize(mStmt)

        var locallyDeleted = 0
        var dStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM messages WHERE session_id = ?", -1, &dStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(dStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_step(dStmt)
            locallyDeleted += Int(sqlite3_changes(db))
        }
        sqlite3_finalize(dStmt)
        var dmStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM compact_markers WHERE session_id = ?", -1, &dmStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(dmStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_step(dmStmt)
            locallyDeleted += Int(sqlite3_changes(db))
        }
        sqlite3_finalize(dmStmt)

        for id in messageIds {
            clearDirtyRecord(recordName: "MessageV2:\(id)")
            clearDirtyRecord(recordName: "Message:\(id)")
        }
        for id in markerIds {
            clearDirtyRecord(recordName: "CompactMarkerV2:\(id)")
            clearDirtyRecord(recordName: "CompactMarker:\(id)")
        }
        clearDirtyRecord(recordName: "SessionV2:\(sessionId)")
        clearDirtyRecord(recordName: "Session:\(sessionId)")

        var pushedClearStmt: OpaquePointer?
        let clearPushedSQL = "DELETE FROM sync_pushed_records WHERE record_name = ?"
        if sqlite3_prepare_v2(db, clearPushedSQL, -1, &pushedClearStmt, nil) == SQLITE_OK {
            func clearPushed(_ name: String) {
                sqlite3_bind_text(pushedClearStmt, 1, (name as NSString).utf8String, -1, nil)
                sqlite3_step(pushedClearStmt)
                sqlite3_reset(pushedClearStmt)
            }
            for id in messageIds {
                clearPushed("MessageV2:\(id)")
                clearPushed("Message:\(id)")
            }
            for id in markerIds {
                clearPushed("CompactMarkerV2:\(id)")
                clearPushed("CompactMarker:\(id)")
            }
            clearPushed("SessionV2:\(sessionId)")
            clearPushed("Session:\(sessionId)")
        }
        sqlite3_finalize(pushedClearStmt)

        iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) local cleared: messages=\(messageIds.count) markers=\(markerIds.count) deletedRows=\(locallyDeleted)")

        await SyncCore.shared.applyPortables(portables, transportName: "ForcePull")
        iCloudLogger.warning("[ForcePull] sid=\(sessionId.prefix(8)) DONE pulled=\(portables.count) localDeleted=\(locallyDeleted)")
        return .applied(pulledFromCloud: portables.count, localDeleted: locallyDeleted)
    }

    /// Drop all priority=1 dirty rows (migration backlog).
    @discardableResult
    func clearMigrationBacklog() -> Int {
        let sql = "DELETE FROM sync_dirty_records WHERE priority = 1"
        var stmt: OpaquePointer?
        var deleted = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_step(stmt)
            deleted = Int(sqlite3_changes(db))
        }
        sqlite3_finalize(stmt)
        iCloudLogger.info("[iCloud] clearMigrationBacklog: dropped \(deleted) priority=1 rows")
        return deleted
    }

    /// Count V2 records that exist locally but have not yet been pushed to v2's shared zone (i.e. would be
    /// backfilled if migration ran).
    func countLocalV2Eligible() -> Int {
        let sessions = queryInt64("SELECT COUNT(*) FROM sessions")
        let messages = queryInt64("SELECT COUNT(*) FROM messages")
        let markers = queryInt64("SELECT COUNT(*) FROM compact_markers")
        return Int(sessions + messages + markers)
    }

    /// Clear a dirty row after the transport acknowledged it.
    func clearDirtyRecord(recordName: String, ifOperation: String? = nil) {
        let parts = recordName.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return }
        let recordType = String(parts[0])
        let recordId = String(parts[1])
        let sql = ifOperation == nil
            ? "DELETE FROM sync_dirty_records WHERE record_type = ? AND record_id = ?"
            : "DELETE FROM sync_dirty_records WHERE record_type = ? AND record_id = ? AND operation = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (recordType as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (recordId as NSString).utf8String, -1, nil)
            if let op = ifOperation {
                sqlite3_bind_text(stmt, 3, (op as NSString).utf8String, -1, nil)
            }
            sqlite3_step(stmt)
            if let op = ifOperation, sqlite3_changes(db) == 0 {
                iCloudLogger.info("[iCloudTrace] clearDirty KEPT \(recordType):\(recordId.prefix(8)) — operation changed while in flight (sent=\(op))")
            }
        }
        sqlite3_finalize(stmt)
    }

    /// Record one or more record names as confirmed saved on iCloud.
    func markRecordsPushed(_ recordNames: [String]) {
        guard !recordNames.isEmpty else { return }
        exec("BEGIN TRANSACTION")
        let sql = "INSERT OR IGNORE INTO sync_pushed_records (record_name) VALUES (?)"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            for name in recordNames {
                sqlite3_bind_text(stmt, 1, (name as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
                sqlite3_reset(stmt)
            }
        }
        sqlite3_finalize(stmt)
        exec("COMMIT")
    }

    /// Wipe the pushed-record ledger so a migration restarted from scratch re-counts (and re-pushes)
    /// everything.
    @discardableResult
    func clearAllPushedRecords() -> Int {
        let before = countPushedRecords()
        exec("DELETE FROM sync_pushed_records")
        iCloudLogger.info("[iCloud] clearAllPushedRecords: removed \(before) rows")
        return before
    }

    /// Distinct count of recordNames in `sync_pushed_records`.
    func countPushedRecords() -> Int {
        var count = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sync_pushed_records", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)
        return count
    }

    private static let syncSkipDirNames: Set<String> = [
        "__pycache__", ".git", ".svn", ".hg",
        "node_modules", ".tox", ".venv", "venv",
        ".build", ".eggs",
        ".mypy_cache", ".pytest_cache", ".ruff_cache",
        "__pypackages__", ".gradle", ".idea",
    ]

    /// Scan workspace/offloads/attachments dirs for a session and markDirty for each file.
    @discardableResult
    func scanAndMarkSessionFiles(sessionId: String, priority: Int = 0) -> Int {
        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let sessionDir = library.appendingPathComponent("PsycheChat/psyche/\(sessionId)")
        guard fm.fileExists(atPath: sessionDir.path) else { return 0 }
        let sessionDirStd = sessionDir.standardizedFileURL.path

        let subdirs = ["workspace", "offloads", "attachments", "browser"]
        var count = 0
        var subdirCounts: [String: Int] = [:]
        var totalBytes: Int = 0
        var skippedOversize = 0
        var skippedDisabled = 0
        var skippedJunkDir = 0
        for subdir in subdirs {
            let dirURL = sessionDir.appendingPathComponent(subdir)
            guard let enumerator = fm.enumerator(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            var subdirCount = 0
            for case let fileURL as URL in enumerator {
                let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                if isDir {
                    if Self.syncSkipDirNames.contains(fileURL.lastPathComponent) {
                        enumerator.skipDescendants()
                        skippedJunkDir += 1
                    }
                    continue
                }
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let maxSize = UploadPolicy.maxFileSizeBytes
                if fileSize > maxSize { skippedOversize += 1; continue }
                let fileStd = fileURL.standardizedFileURL.path
                let prefix = sessionDirStd + "/"
                let relativePath = fileStd.hasPrefix(prefix) ? String(fileStd.dropFirst(prefix.count)) : fileURL.lastPathComponent
                markDirty(recordType: "SessionFile", recordId: "\(sessionId):\(relativePath)", priority: priority)
                count += 1
                subdirCount += 1
                totalBytes += fileSize
            }
            if subdirCount > 0 { subdirCounts[subdir] = subdirCount }
        }
        if count > 0 || skippedOversize > 0 || skippedJunkDir > 0 {
            let breakdown = subdirCounts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            iCloudLogger.info("[iCloud] ⏱ scanAndMarkSessionFiles[\(sessionId.prefix(8))]: \(count) files (\(totalBytes / 1024)KB) cap=\(UploadPolicy.maxFileSizeBytes / 1024)KB skippedOversize=\(skippedOversize) skippedJunkDirs=\(skippedJunkDir) [\(breakdown)]")
        }
        _ = skippedDisabled
        return count
    }
}
