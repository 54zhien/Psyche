//
//  ChatStore+BackupRestore.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")

// MARK: - Backup Restore (docs/backup-restore-design.md §8)

/// Restore-side writes for the backup importer (docs/backup-restore-design.md §8.3).
extension ChatStore {

    enum RestoreOutcome {
        case inserted
        case updated
        /// Local copy is newer - Merge mode keeps it (§8.2).
        case skippedLocalNewer
        /// Parent session missing, so the row would dangle.
        case skippedNoParent
    }

    // MARK: - Sessions

    /// Upsert a session as locally-authored data.
    func restoreSession(_ session: ChatSession,
                        memoryEnabled: Bool,
                        modelBinding: String?) -> RestoreOutcome {
        invalidateSessionListCache()

        let incoming = session.updatedAt.timeIntervalSince1970
        var localUpdatedAt: Double?
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at FROM sessions WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (session.id as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW {
                localUpdatedAt = sqlite3_column_double(stmt, 0)
            }
        }
        sqlite3_finalize(stmt)

        if let local = localUpdatedAt {
            guard incoming > local else { return .skippedLocalNewer }
            let sql = """
                UPDATE sessions SET title = ?, category = ?, model_id = ?, updated_at = ?,
                                    memory_enabled = ?, model_binding = ?, pinned_at = ?, folder_id = ?,
                                    parent_session_id = ?, parent_tool_use_id = ?, source = ?,
                                    bot_id = ?, segment_index = ?, is_archived_segment = ?
                WHERE id = ?
                """
            var up: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &up, nil) == SQLITE_OK {
                bindText(up, 1, session.title)
                bindText(up, 2, session.category)
                sqlite3_bind_text(up, 3, (session.modelId as NSString).utf8String, -1, nil)
                sqlite3_bind_double(up, 4, incoming)
                sqlite3_bind_int(up, 5, memoryEnabled ? 1 : 0)
                bindText(up, 6, modelBinding)
                if let p = session.pinnedAt { sqlite3_bind_double(up, 7, p.timeIntervalSince1970) }
                else { sqlite3_bind_null(up, 7) }
                bindText(up, 8, session.folderId)
                bindText(up, 9, session.parentSessionId)
                bindText(up, 10, session.parentToolUseId)
                bindText(up, 11, session.source)
                bindText(up, 12, session.botId)
                sqlite3_bind_int(up, 13, Int32(max(1, session.segmentIndex ?? 1)))
                sqlite3_bind_int(up, 14, (session.isArchivedSegment ?? false) ? 1 : 0)
                sqlite3_bind_text(up, 15, (session.id as NSString).utf8String, -1, nil)
                sqlite3_step(up)
            }
            sqlite3_finalize(up)
            return .updated
        }

        let sql = """
            INSERT INTO sessions (id, title, category, model_id, created_at, updated_at,
                                  memory_enabled, model_binding, pinned_at, folder_id,
                                  parent_session_id, parent_tool_use_id, source,
                                  bot_id, segment_index, is_archived_segment)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        var ins: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &ins, nil) == SQLITE_OK {
            sqlite3_bind_text(ins, 1, (session.id as NSString).utf8String, -1, nil)
            bindText(ins, 2, session.title)
            bindText(ins, 3, session.category)
            sqlite3_bind_text(ins, 4, (session.modelId as NSString).utf8String, -1, nil)
            sqlite3_bind_double(ins, 5, session.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(ins, 6, incoming)
            sqlite3_bind_int(ins, 7, memoryEnabled ? 1 : 0)
            bindText(ins, 8, modelBinding)
            if let p = session.pinnedAt { sqlite3_bind_double(ins, 9, p.timeIntervalSince1970) }
            else { sqlite3_bind_null(ins, 9) }
            bindText(ins, 10, session.folderId)
            bindText(ins, 11, session.parentSessionId)
            bindText(ins, 12, session.parentToolUseId)
            bindText(ins, 13, session.source)
            bindText(ins, 14, session.botId)
            sqlite3_bind_int(ins, 15, Int32(max(1, session.segmentIndex ?? 1)))
            sqlite3_bind_int(ins, 16, (session.isArchivedSegment ?? false) ? 1 : 0)
            sqlite3_step(ins)
        }
        sqlite3_finalize(ins)
        return .inserted
    }

    // MARK: - Messages

    /// Upsert one message, preserving its id and its ORIGINAL `sort_order`.
    func restoreMessage(id: String, sessionId: String, role: String, partsJson: String,
                        createdAt: Date, tokenUsageJson: String?, sortOrder: Int,
                        reasoningContent: String?, streamInterruptCount: Int,
                        updatedAt: Date,
                        modelId: String? = nil, modelDisplayName: String? = nil,
                        providerType: String? = nil, providerInstanceId: String? = nil) -> RestoreOutcome {
        var exists = false
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM sessions WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            exists = sqlite3_step(stmt) == SQLITE_ROW
        }
        sqlite3_finalize(stmt)
        guard exists else { return .skippedNoParent }

        var localUpdated: Double?
        var chk: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at FROM messages WHERE id = ?", -1, &chk, nil) == SQLITE_OK {
            sqlite3_bind_text(chk, 1, (id as NSString).utf8String, -1, nil)
            if sqlite3_step(chk) == SQLITE_ROW {
                localUpdated = sqlite3_column_double(chk, 0)
            }
        }
        sqlite3_finalize(chk)

        let incoming = updatedAt.timeIntervalSince1970
        if let local = localUpdated, incoming <= local { return .skippedLocalNewer }

        let sql = """
            INSERT OR REPLACE INTO messages
              (id, session_id, role, parts_json, created_at, token_usage, sort_order,
               reasoning_content, stream_interrupt_count, updated_at, part_flags,
               model_id, model_display_name, provider_type, provider_instance_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, \(Self.partFlagsSQLExpr("?4")), ?, ?, ?, ?)
            """
        var ins: OpaquePointer?
        var outcome: RestoreOutcome = localUpdated == nil ? .inserted : .updated
        if sqlite3_prepare_v2(db, sql, -1, &ins, nil) == SQLITE_OK {
            sqlite3_bind_text(ins, 1, (id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(ins, 2, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(ins, 3, (role as NSString).utf8String, -1, nil)
            sqlite3_bind_text(ins, 4, (partsJson as NSString).utf8String, -1, nil)
            sqlite3_bind_double(ins, 5, createdAt.timeIntervalSince1970)
            bindText(ins, 6, tokenUsageJson)
            sqlite3_bind_int(ins, 7, Int32(sortOrder))
            bindText(ins, 8, reasoningContent)
            sqlite3_bind_int(ins, 9, Int32(streamInterruptCount))
            sqlite3_bind_double(ins, 10, incoming)
            bindText(ins, 11, modelId)
            bindText(ins, 12, modelDisplayName)
            bindText(ins, 13, providerType)
            bindText(ins, 14, providerInstanceId)
            if sqlite3_step(ins) != SQLITE_DONE {
                logger.warning("[Restore] message insert failed id=\(id.prefix(8)): \(String(cString: sqlite3_errmsg(db)))")
                outcome = .skippedNoParent
            }
        }
        sqlite3_finalize(ins)
        return outcome
    }

    // MARK: - Compact markers

    /// Markers are immutable, so presence alone decides - no LWW needed.
    func restoreCompactMarker(_ marker: CompactMarker) -> RestoreOutcome {
        var parentExists = false
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM sessions WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (marker.sessionId as NSString).utf8String, -1, nil)
            parentExists = sqlite3_step(stmt) == SQLITE_ROW
        }
        sqlite3_finalize(stmt)
        guard parentExists else { return .skippedNoParent }

        var exists = false
        var chk: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM compact_markers WHERE id = ?", -1, &chk, nil) == SQLITE_OK {
            sqlite3_bind_text(chk, 1, (marker.id as NSString).utf8String, -1, nil)
            exists = sqlite3_step(chk) == SQLITE_ROW
        }
        sqlite3_finalize(chk)
        if exists { return .skippedLocalNewer }

        insertCompactMarker(marker)
        return .inserted
    }

    // MARK: - Tombstones

    /// Clear any local delete tombstone for `sessionId` so a restore can put the session back.
    func clearRestoreTombstone(sessionId: String) {
        for sql in ["DELETE FROM deleted_session_tombstones WHERE session_id = ?",
                    "DELETE FROM deleted_record_tombstones WHERE record_id = ?"] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    /// True when a session is mid agent-loop.
    nonisolated func isSessionRunning(_ sessionId: String) -> Bool {
        SessionActivityTracker.isActiveThreadSafe(sessionId)
    }

    // MARK: - Helpers

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, idx, (value as NSString).utf8String, -1, nil)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

}
