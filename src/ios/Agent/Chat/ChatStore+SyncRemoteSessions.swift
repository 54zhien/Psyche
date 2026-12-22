//
//  ChatStore+SyncRemoteSessions.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {
    // MARK: - Remote Session CRUD

    func upsertRemoteSession(_ session: ChatSession, deviceId: String) {
        iCloudLogger.info("[iCloud] upsertRemoteSession: id=\(session.id) title=\(session.title ?? "nil") deviceId=\(deviceId) model=\(session.modelId)")
        let sql = """
            INSERT OR REPLACE INTO remote_sessions (id, device_id, title, category, model_id, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (session.id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
            bindOptionalText(stmt, index: 3, value: session.title)
            bindOptionalText(stmt, index: 4, value: session.category)
            sqlite3_bind_text(stmt, 5, (session.modelId as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 6, session.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 7, session.updatedAt.timeIntervalSince1970)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// Merge a remote session into local sessions table (last-write-wins).
    func mergeRemoteSession(_ session: ChatSession, fromDeviceId: String, memoryEnabled: Bool = true, modelBinding: String? = nil, remotePinnedAtRaw: Date? = nil, remoteFolderId: String? = nil, remoteHasFolderField: Bool = false,
                            remoteParentSessionId: String? = nil, remoteParentToolUseId: String? = nil, remoteHasParentField: Bool = false) {
        invalidateSessionListCache()
        defer {
            if remoteHasParentField {
                let pSql = "UPDATE sessions SET parent_session_id = ?, parent_tool_use_id = ? WHERE id = ?"
                var pStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, pSql, -1, &pStmt, nil) == SQLITE_OK {
                    bindOptionalText(pStmt, index: 1, value: remoteParentSessionId)
                    bindOptionalText(pStmt, index: 2, value: remoteParentToolUseId)
                    sqlite3_bind_text(pStmt, 3, (session.id as NSString).utf8String, -1, nil)
                    sqlite3_step(pStmt)
                }
                sqlite3_finalize(pStmt)
            }
        }
        var localUpdatedAt: Double?
        var localPinnedAt: Double?
        var localFolderId: String?
        let checkSql = "SELECT updated_at, pinned_at, folder_id FROM sessions WHERE id = ?"
        var checkStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, checkSql, -1, &checkStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(checkStmt, 1, (session.id as NSString).utf8String, -1, nil)
            if sqlite3_step(checkStmt) == SQLITE_ROW {
                localUpdatedAt = sqlite3_column_double(checkStmt, 0)
                if sqlite3_column_type(checkStmt, 1) != SQLITE_NULL {
                    localPinnedAt = sqlite3_column_double(checkStmt, 1)
                }
                localFolderId = sqlite3_column_text(checkStmt, 2).map { String(cString: $0) }
            }
        }
        sqlite3_finalize(checkStmt)

        let remoteUpdated = session.updatedAt.timeIntervalSince1970

        let resolvedPinnedAt: Double? = {
            guard let rawDate = remotePinnedAtRaw else {
                return localPinnedAt
            }
            let remoteTs = rawDate.timeIntervalSince1970
            if remoteTs <= 0 {
                if let localTs = localPinnedAt {
                    return localTs
                }
                return nil
            } else {
                if let localTs = localPinnedAt {
                    return max(remoteTs, localTs)
                }
                return remoteTs
            }
        }()

        if let localTs = localUpdatedAt {
            if remoteUpdated > localTs {
                iCloudLogger.info("[iCloud] mergeRemoteSession UPDATE (remote newer): id=\(session.id) remoteTs=\(remoteUpdated) localTs=\(localTs)")
                let sql = remoteHasFolderField
                    ? "UPDATE sessions SET title = ?, category = ?, updated_at = ?, memory_enabled = ?, model_binding = ?, pinned_at = ?, folder_id = ? WHERE id = ?"
                    : "UPDATE sessions SET title = ?, category = ?, updated_at = ?, memory_enabled = ?, model_binding = ?, pinned_at = ? WHERE id = ?"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindOptionalText(stmt, index: 1, value: session.title)
                    bindOptionalText(stmt, index: 2, value: session.category)
                    sqlite3_bind_double(stmt, 3, remoteUpdated)
                    sqlite3_bind_int(stmt, 4, memoryEnabled ? 1 : 0)
                    bindOptionalText(stmt, index: 5, value: modelBinding)
                    if let pinTs = resolvedPinnedAt {
                        sqlite3_bind_double(stmt, 6, pinTs)
                    } else {
                        sqlite3_bind_null(stmt, 6)
                    }
                    if remoteHasFolderField {
                        bindOptionalText(stmt, index: 7, value: remoteFolderId)
                        sqlite3_bind_text(stmt, 8, (session.id as NSString).utf8String, -1, nil)
                    } else {
                        sqlite3_bind_text(stmt, 7, (session.id as NSString).utf8String, -1, nil)
                    }
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
                NotificationCenter.default.post(name: .sessionDidUpdate, object: session.id)
            } else {
                let delta = localTs - remoteUpdated
                iCloudLogger.info("[iCloud] mergeRemoteSession SKIP (local newer): id=\(session.id) localTs=\(localTs) remoteTs=\(remoteUpdated) delta=\(String(format: "%+.3f", delta))s from=\(fromDeviceId)")
                if remoteUpdated > localTs {
                    iCloudLogger.warning("[iCloud] mergeRemoteSession SKIP despite remote-newer: id=\(session.id) localTs=\(localTs) remoteTs=\(remoteUpdated) — should not happen")
                }
                if remoteHasFolderField, localFolderId == nil, let remoteFid = remoteFolderId {
                    let fSql = "UPDATE sessions SET folder_id = ? WHERE id = ? AND folder_id IS NULL"
                    var fStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, fSql, -1, &fStmt, nil) == SQLITE_OK {
                        sqlite3_bind_text(fStmt, 1, (remoteFid as NSString).utf8String, -1, nil)
                        sqlite3_bind_text(fStmt, 2, (session.id as NSString).utf8String, -1, nil)
                        sqlite3_step(fStmt)
                    }
                    sqlite3_finalize(fStmt)
                    iCloudLogger.info("[iCloud] mergeRemoteSession folder sub-merge: id=\(session.id.prefix(8)) -> folder \(remoteFid.prefix(8))")
                    NotificationCenter.default.post(name: .sessionDidUpdate, object: session.id)
                }
                if remotePinnedAtRaw != nil, resolvedPinnedAt != localPinnedAt {
                    let pinSql = "UPDATE sessions SET pinned_at = ? WHERE id = ?"
                    var pinStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, pinSql, -1, &pinStmt, nil) == SQLITE_OK {
                        if let pinTs = resolvedPinnedAt {
                            sqlite3_bind_double(pinStmt, 1, pinTs)
                        } else {
                            sqlite3_bind_null(pinStmt, 1)
                        }
                        sqlite3_bind_text(pinStmt, 2, (session.id as NSString).utf8String, -1, nil)
                        sqlite3_step(pinStmt)
                    }
                    sqlite3_finalize(pinStmt)
                }
            }
        } else {
            if isResurrectionOfDeleted(session.id, remoteUpdatedAt: Date(timeIntervalSince1970: remoteUpdated)) {
                iCloudLogger.info("[iCloud] mergeRemoteSession SKIP (recently deleted locally — resurrection blocked): id=\(session.id) remoteTs=\(remoteUpdated)")
                return
            }
            iCloudLogger.info("[iCloud] mergeRemoteSession INSERT: id=\(session.id) title=\(session.title ?? "nil") from=\(fromDeviceId)")
            let sql = "INSERT INTO sessions (id, title, category, model_id, created_at, updated_at, remote_origin_device_id, memory_enabled, model_binding, pinned_at, folder_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (session.id as NSString).utf8String, -1, nil)
                bindOptionalText(stmt, index: 2, value: session.title)
                bindOptionalText(stmt, index: 3, value: session.category)
                sqlite3_bind_text(stmt, 4, (session.modelId as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 5, session.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 6, remoteUpdated)
                sqlite3_bind_text(stmt, 7, (fromDeviceId as NSString).utf8String, -1, nil)
                sqlite3_bind_int(stmt, 8, memoryEnabled ? 1 : 0)
                bindOptionalText(stmt, index: 9, value: modelBinding)
                if let pinTs = resolvedPinnedAt {
                    sqlite3_bind_double(stmt, 10, pinTs)
                } else {
                    sqlite3_bind_null(stmt, 10)
                }
                bindOptionalText(stmt, index: 11, value: remoteHasFolderField ? remoteFolderId : nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            NotificationCenter.default.post(name: .sessionDidCreate, object: session.id)
        }

        let backfillSql = """
            INSERT OR IGNORE INTO messages (id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count, updated_at, part_flags)
            SELECT rm.id, rm.session_id, rm.role, rm.parts_json, rm.created_at, rm.token_usage, rm.sort_order, rm.reasoning_content, rm.stream_interrupt_count, rm.created_at, \(Self.partFlagsSQLExpr("rm.parts_json"))
            FROM remote_messages rm WHERE rm.session_id = ? AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.id = rm.id)
        """
        var bfStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, backfillSql, -1, &bfStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(bfStmt, 1, (session.id as NSString).utf8String, -1, nil)
            sqlite3_step(bfStmt)
        }
        sqlite3_finalize(bfStmt)
        let backfilled = sqlite3_changes(db)
        if backfilled > 0 {
            iCloudLogger.info("[iCloud] mergeRemoteSession backfilled \(backfilled) messages for \(session.id)")
        }
    }

    /// Delete a local session if it originated from the given device (remote deletion propagation).
    func deleteLocalSessionIfFromDevice(id: String, deviceId: String) {
        invalidateSessionListCache()
        let sql = "DELETE FROM sessions WHERE id = ? AND remote_origin_device_id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
            let deleted = sqlite3_changes(db)
            if deleted > 0 {
                iCloudLogger.info("[iCloud] deleteLocalSessionIfFromDevice: deleted session \(id) (origin: \(deviceId))")
                let delMsgSql = "DELETE FROM messages WHERE session_id = ?"
                var delMsgStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, delMsgSql, -1, &delMsgStmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(delMsgStmt, 1, (id as NSString).utf8String, -1, nil)
                    sqlite3_step(delMsgStmt)
                }
                sqlite3_finalize(delMsgStmt)
            }
        }
        sqlite3_finalize(stmt)
    }

    /// Merge a remote message into local messages table if the session exists locally.
    func mergeRemoteMessage(
        id: String, sessionId: String, role: String, partsJson: String,
        createdAt: Date, tokenUsageJson: String?, sortOrder: Int,
        reasoningContent: String?, streamInterruptCount: Int,
        updatedAt: Date? = nil,
        modelId: String? = nil, modelDisplayName: String? = nil,
        providerType: String? = nil, providerInstanceId: String? = nil
    ) {
        invalidateSessionListCache(sessionId: sessionId)
        if SessionActivityTracker.isActiveThreadSafe(sessionId) {
            iCloudLogger.info("[iCloud] mergeRemoteMessage DEFER (session running locally): id=\(id.prefix(8)) sid=\(sessionId.prefix(8))")
            return
        }

        let checkSql = "SELECT id FROM sessions WHERE id = ?"
        var checkStmt: OpaquePointer?
        var sessionExists = false
        if sqlite3_prepare_v2(db, checkSql, -1, &checkStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(checkStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sessionExists = sqlite3_step(checkStmt) == SQLITE_ROW
        }
        sqlite3_finalize(checkStmt)
        guard sessionExists else {
            iCloudLogger.info("[iCloud] mergeRemoteMessage SKIP (session row not present yet): id=\(id.prefix(8)) sid=\(sessionId.prefix(8)) — will apply on next fetch")
            return
        }

        let msgUpdatedAt = updatedAt ?? createdAt
        if isResurrectionOfDeleted(sessionId, remoteUpdatedAt: msgUpdatedAt) {
            iCloudLogger.info("[iCloud] mergeRemoteMessage SKIP (parent session recently deleted — resurrection blocked): id=\(id.prefix(8)) sid=\(sessionId.prefix(8))")
            return
        }
        if isRecentlyDeletedRecord(type: "Message", id: id, remoteUpdatedAt: msgUpdatedAt) {
            iCloudLogger.info("[iCloud] mergeRemoteMessage SKIP (message recently deleted locally — resurrection blocked): id=\(id.prefix(8)) sid=\(sessionId.prefix(8))")
            return
        }

        let effectiveUpdatedAt = (updatedAt ?? createdAt).timeIntervalSince1970

        var localUpdatedAt: Double?
        let existSql = "SELECT COALESCE(updated_at, created_at) FROM messages WHERE id = ?"
        var existStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, existSql, -1, &existStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(existStmt, 1, (id as NSString).utf8String, -1, nil)
            if sqlite3_step(existStmt) == SQLITE_ROW {
                localUpdatedAt = sqlite3_column_double(existStmt, 0)
            }
        }
        sqlite3_finalize(existStmt)

        if let localTs = localUpdatedAt {
            guard effectiveUpdatedAt > localTs else {
                let delta = localTs - effectiveUpdatedAt
                iCloudLogger.info("[iCloud] mergeRemoteMessage SKIP (local newer): id=\(id) localTs=\(localTs) remoteTs=\(effectiveUpdatedAt) delta=\(String(format: "%+.3f", delta))s")
                return
            }
            iCloudLogger.info("[iCloud] mergeRemoteMessage UPDATE (remote newer): id=\(id) remoteTs=\(effectiveUpdatedAt) localTs=\(localTs)")
            let partFlags = Self.partFlags(fromPartsJSON: partsJson)
            let updateSql = """
                UPDATE messages SET parts_json = ?, token_usage = ?, reasoning_content = ?,
                    stream_interrupt_count = ?, updated_at = ?, part_flags = ?,
                    model_id = COALESCE(?, model_id),
                    model_display_name = COALESCE(?, model_display_name),
                    provider_type = COALESCE(?, provider_type),
                    provider_instance_id = COALESCE(?, provider_instance_id)
                WHERE id = ?
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, updateSql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (partsJson as NSString).utf8String, -1, nil)
                if let tu = tokenUsageJson { sqlite3_bind_text(stmt, 2, (tu as NSString).utf8String, -1, nil) }
                else { sqlite3_bind_null(stmt, 2) }
                if let r = reasoningContent { sqlite3_bind_text(stmt, 3, (r as NSString).utf8String, -1, nil) }
                else { sqlite3_bind_null(stmt, 3) }
                sqlite3_bind_int(stmt, 4, Int32(streamInterruptCount))
                sqlite3_bind_double(stmt, 5, effectiveUpdatedAt)
                sqlite3_bind_int64(stmt, 6, Int64(partFlags))
                bindOptionalText(stmt, index: 7, value: modelId)
                bindOptionalText(stmt, index: 8, value: modelDisplayName)
                bindOptionalText(stmt, index: 9, value: providerType)
                bindOptionalText(stmt, index: 10, value: providerInstanceId)
                sqlite3_bind_text(stmt, 11, (id as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        } else {
            let createdAtTs = createdAt.timeIntervalSince1970
            let earlierSql = """
                SELECT COALESCE(MAX(sort_order), -1)
                FROM messages
                WHERE session_id = ?
                  AND (created_at < ? OR (created_at = ? AND id < ?))
            """
            var earlierStmt: OpaquePointer?
            var earlierMax: Int32 = -1
            if sqlite3_prepare_v2(db, earlierSql, -1, &earlierStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(earlierStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                sqlite3_bind_double(earlierStmt, 2, createdAtTs)
                sqlite3_bind_double(earlierStmt, 3, createdAtTs)
                sqlite3_bind_text(earlierStmt, 4, (id as NSString).utf8String, -1, nil)
                if sqlite3_step(earlierStmt) == SQLITE_ROW {
                    earlierMax = sqlite3_column_int(earlierStmt, 0)
                }
            }
            sqlite3_finalize(earlierStmt)

            let laterSql = """
                SELECT MIN(sort_order)
                FROM messages
                WHERE session_id = ?
                  AND (created_at > ? OR (created_at = ? AND id > ?))
            """
            var laterStmt: OpaquePointer?
            var hasLater = false
            var laterMin: Int32 = 0
            if sqlite3_prepare_v2(db, laterSql, -1, &laterStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(laterStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                sqlite3_bind_double(laterStmt, 2, createdAtTs)
                sqlite3_bind_double(laterStmt, 3, createdAtTs)
                sqlite3_bind_text(laterStmt, 4, (id as NSString).utf8String, -1, nil)
                if sqlite3_step(laterStmt) == SQLITE_ROW {
                    if sqlite3_column_type(laterStmt, 0) != SQLITE_NULL {
                        hasLater = true
                        laterMin = sqlite3_column_int(laterStmt, 0)
                    }
                }
            }
            sqlite3_finalize(laterStmt)

            let finalSortOrder: Int
            if !hasLater {
                finalSortOrder = Int(earlierMax) + 1
            } else if earlierMax + 1 < laterMin {
                finalSortOrder = Int(earlierMax) + 1
            } else {
                let shiftSql = "UPDATE messages SET sort_order = sort_order + 1 WHERE session_id = ? AND sort_order >= ?"
                var shiftStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, shiftSql, -1, &shiftStmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(shiftStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                    sqlite3_bind_int(shiftStmt, 2, laterMin)
                    sqlite3_step(shiftStmt)
                }
                sqlite3_finalize(shiftStmt)
                finalSortOrder = Int(laterMin)
            }

            iCloudLogger.info("[iCloud] mergeRemoteMessage INSERT: id=\(id) session=\(sessionId) sortOrder=\(finalSortOrder) (remoteHint=\(sortOrder))")
            let partFlags = Self.partFlags(fromPartsJSON: partsJson)
            let insertSql = """
                INSERT INTO messages (id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count, updated_at, part_flags, model_id, model_display_name, provider_type, provider_instance_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insertSql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (sessionId as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (role as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (partsJson as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 5, createdAt.timeIntervalSince1970)
                if let tu = tokenUsageJson { sqlite3_bind_text(stmt, 6, (tu as NSString).utf8String, -1, nil) }
                else { sqlite3_bind_null(stmt, 6) }
                sqlite3_bind_int(stmt, 7, Int32(finalSortOrder))
                if let r = reasoningContent { sqlite3_bind_text(stmt, 8, (r as NSString).utf8String, -1, nil) }
                else { sqlite3_bind_null(stmt, 8) }
                sqlite3_bind_int(stmt, 9, Int32(streamInterruptCount))
                sqlite3_bind_double(stmt, 10, effectiveUpdatedAt)
                sqlite3_bind_int64(stmt, 11, Int64(partFlags))
                bindOptionalText(stmt, index: 12, value: modelId)
                bindOptionalText(stmt, index: 13, value: modelDisplayName)
                bindOptionalText(stmt, index: 14, value: providerType)
                bindOptionalText(stmt, index: 15, value: providerInstanceId)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        recomputeStoredPreview(sessionId: sessionId)

        let sid = sessionId
        Task { @MainActor in
            ViewModelCache.shared.markStale(sessionId: sid)
        }
    }

    func deleteRemoteSession(id: String, deviceId: String) {
        for table in ["remote_messages", "remote_media"] {
            let sql = "DELETE FROM \(table) WHERE session_id = ? AND device_id = ?"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        let sql = "DELETE FROM remote_sessions WHERE id = ? AND device_id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func listRemoteSessions(deviceId: String) -> [ChatSession] {
        iCloudLogger.info("[iCloud] listRemoteSessions: querying deviceId=\(deviceId)")
        let sql = """
            SELECT id, title, category, model_id, created_at, updated_at
            FROM remote_sessions WHERE device_id = ? ORDER BY updated_at DESC
        """
        var stmt: OpaquePointer?
        var sessions: [ChatSession] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (deviceId as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                sessions.append(ChatSession(
                    id: String(cString: sqlite3_column_text(stmt, 0)),
                    title: sqlite3_column_text(stmt, 1).map { String(cString: $0) },
                    category: sqlite3_column_text(stmt, 2).map { String(cString: $0) },
                    modelId: String(cString: sqlite3_column_text(stmt, 3)),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                ))
            }
        }
        sqlite3_finalize(stmt)
        iCloudLogger.info("[iCloud] listRemoteSessions: deviceId=\(deviceId) returned \(sessions.count) sessions")
        for s in sessions {
            iCloudLogger.info("[iCloud]   session: id=\(s.id) title=\(s.title ?? "nil")")
        }
        return sessions
    }

    // MARK: - Remote Message CRUD

    func upsertRemoteMessage(
        id: String, deviceId: String, sessionId: String, role: String,
        partsJson: String, createdAt: Date, tokenUsageJson: String?,
        sortOrder: Int, reasoningContent: String?, streamInterruptCount: Int
    ) {
        let placeholderSQL = """
            INSERT OR IGNORE INTO remote_sessions (id, device_id, title, category, model_id, created_at, updated_at)
            VALUES (?, ?, NULL, NULL, 'unknown', ?, ?)
        """
        var pStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, placeholderSQL, -1, &pStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(pStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(pStmt, 2, (deviceId as NSString).utf8String, -1, nil)
            sqlite3_bind_double(pStmt, 3, createdAt.timeIntervalSince1970)
            sqlite3_bind_double(pStmt, 4, createdAt.timeIntervalSince1970)
            sqlite3_step(pStmt)
        }
        sqlite3_finalize(pStmt)

        let sql = """
            INSERT OR REPLACE INTO remote_messages
            (id, device_id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 3, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 4, (role as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 5, (partsJson as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 6, createdAt.timeIntervalSince1970)
            bindOptionalText(stmt, index: 7, value: tokenUsageJson)
            sqlite3_bind_int64(stmt, 8, Int64(sortOrder))
            bindOptionalText(stmt, index: 9, value: reasoningContent)
            sqlite3_bind_int64(stmt, 10, Int64(streamInterruptCount))
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// Delete a single message from the local messages table by its message ID.
    func deleteLocalMessage(messageId: String) {
        let previewSession = sessionIdForMessage(messageId)
        if let sid = previewSession {
            invalidateSessionListCache(sessionId: sid)
        }
        defer { previewSession.map { recomputeStoredPreview(sessionId: $0) } }
        let sql = "DELETE FROM messages WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (messageId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        let changes = Int(sqlite3_changes(db))
        sqlite3_finalize(stmt)
        if changes > 0 {
            iCloudLogger.warning("[EditSync] [iCloud] deleteLocalMessage: removed '\(messageId.prefix(8))' from local messages (inbound tombstone applied)")
        } else {
            iCloudLogger.debug("[EditSync] [iCloud] deleteLocalMessage: NO-OP '\(messageId.prefix(8))' — message not present locally (already gone or never arrived)")
        }
    }

    func deleteRemoteMessage(id: String, deviceId: String) {
        let sql = "DELETE FROM remote_messages WHERE id = ? AND device_id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func loadRemoteMessages(sessionId: String, deviceId: String) -> [RawMessage] {
        let sql = """
            SELECT id, session_id, role, parts_json, created_at, token_usage, reasoning_content, stream_interrupt_count
            FROM remote_messages WHERE session_id = ? AND device_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC
        """
        var stmt: OpaquePointer?
        var messages: [RawMessage] = []

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (deviceId as NSString).utf8String, -1, nil)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let sessionId = String(cString: sqlite3_column_text(stmt, 1))
                let roleStr = String(cString: sqlite3_column_text(stmt, 2))
                let partsJson = String(cString: sqlite3_column_text(stmt, 3))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                let tokenUsageStr = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
                let reasoningContent = sqlite3_column_text(stmt, 6).map { String(cString: $0) }
                let streamInterruptCount = Int(sqlite3_column_int(stmt, 7))

                let role = MessageRole(rawValue: roleStr) ?? .user
                let parts = (try? JSONDecoder().decode([ContentPart].self, from: Data(partsJson.utf8))) ?? []
                let tokenUsage = tokenUsageStr.flatMap { str in
                    try? JSONDecoder().decode(StoredTokenUsage.self, from: Data(str.utf8))
                }

                messages.append(RawMessage(
                    id: id, sessionId: sessionId, role: role, parts: parts,
                    createdAt: createdAt, tokenUsage: tokenUsage,
                    reasoningContent: reasoningContent,
                    streamInterruptCount: streamInterruptCount
                ))
            }
        }
        sqlite3_finalize(stmt)
        return messages
    }
}
