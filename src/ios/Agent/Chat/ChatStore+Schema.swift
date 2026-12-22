//
//  ChatStore+Schema.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")
private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {
    // MARK: - Database Setup

    nonisolated func openDatabase() {
        let result = sqlite3_open(dbURL.path, &db)
        if result != SQLITE_OK {
            logger.error("Failed to open database at \(self.dbURL.path): \(result)")
        }
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA foreign_keys=ON")
    }

    nonisolated func createTables() {
        exec("""
            CREATE TABLE IF NOT EXISTS sessions (
                id          TEXT PRIMARY KEY,
                title       TEXT,
                model_id    TEXT NOT NULL,
                created_at  REAL NOT NULL,
                updated_at  REAL NOT NULL
            )
        """)

        exec("""
            CREATE TABLE IF NOT EXISTS messages (
                id          TEXT PRIMARY KEY,
                session_id  TEXT NOT NULL REFERENCES sessions(id),
                role        TEXT NOT NULL,
                parts_json  TEXT NOT NULL,
                created_at  REAL NOT NULL,
                token_usage TEXT,
                sort_order  INTEGER NOT NULL
            )
        """)

        exec("CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id, sort_order)")
        exec("CREATE INDEX IF NOT EXISTS idx_msg_sess_role_sort ON messages(session_id, role, sort_order DESC)")

        exec("CREATE INDEX IF NOT EXISTS idx_sessions_updated_at ON sessions(updated_at DESC)")

        addColumnIfMissing(table: "sessions", column: "category", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "model_binding", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "source", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "reasoning_content", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "reasoning_echo", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "stream_interrupt_count", definition: "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissing(table: "sessions", column: "memory_enabled", definition: "INTEGER NOT NULL DEFAULT 1")
        addColumnIfMissing(table: "sessions", column: "last_synced_at", definition: "REAL")
        addColumnIfMissing(table: "sessions", column: "remote_origin_device_id", definition: "TEXT")
        addColumnIfMissing(table: "sync_devices", column: "upload_types", definition: "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissing(table: "sessions", column: "pinned_at", definition: "REAL")
        addColumnIfMissing(table: "sessions", column: "folder_id", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "parent_session_id", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "parent_tool_use_id", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "bot_id", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "segment_index", definition: "INTEGER NOT NULL DEFAULT 1")
        addColumnIfMissing(table: "sessions", column: "is_archived_segment", definition: "INTEGER NOT NULL DEFAULT 0")
        exec("CREATE INDEX IF NOT EXISTS idx_sessions_bot_id ON sessions(bot_id, segment_index DESC)")
        addColumnIfMissing(table: "sessions", column: "preview_text", definition: "TEXT")
        addColumnIfMissing(table: "sessions", column: "preview_sort_order", definition: "INTEGER")
        addColumnIfMissing(table: "folders", column: "pinned_at", definition: "REAL")
        addColumnIfMissing(table: "folders", column: "description", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "updated_at", definition: "REAL")
        addColumnIfMissing(table: "messages", column: "error_info", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "part_flags", definition: "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissing(table: "sessions", column: "remote_tombstoned_at", definition: "REAL")
        addColumnIfMissing(table: "sync_dirty_records", column: "priority", definition: "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissing(table: "sync_dirty_records", column: "created_at", definition: "REAL NOT NULL DEFAULT 0")

        addColumnIfMissing(table: "messages", column: "model_id", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "model_display_name", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "provider_type", definition: "TEXT")
        addColumnIfMissing(table: "messages", column: "provider_instance_id", definition: "TEXT")


        exec("""
            CREATE TABLE IF NOT EXISTS compact_markers (
                id                      TEXT PRIMARY KEY,
                session_id              TEXT NOT NULL REFERENCES sessions(id),
                summary                 TEXT NOT NULL,
                first_kept_sort_order   INTEGER NOT NULL,
                compacted_count         INTEGER NOT NULL,
                created_at              REAL NOT NULL,
                ui_boundary_sort_order  INTEGER
            )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_compact_markers_session ON compact_markers(session_id, created_at)")
        addColumnIfMissing(table: "compact_markers", column: "ui_boundary_sort_order", definition: "INTEGER")
        addColumnIfMissing(table: "compact_markers", column: "boundary_message_id", definition: "TEXT")
        addColumnIfMissing(table: "compact_markers", column: "first_kept_message_id", definition: "TEXT")
        addColumnIfMissing(table: "compact_markers", column: "last_compacted_message_id", definition: "TEXT")
        addColumnIfMissing(table: "compact_markers", column: "version", definition: "INTEGER NOT NULL DEFAULT 1")
        exec("CREATE INDEX IF NOT EXISTS idx_compact_markers_first_kept ON compact_markers(session_id, first_kept_message_id)")


        exec("""
            CREATE TABLE IF NOT EXISTS sync_dirty_records (
                record_type TEXT NOT NULL,
                record_id   TEXT NOT NULL,
                zone_name   TEXT NOT NULL,
                operation   TEXT NOT NULL DEFAULT 'upsert',
                PRIMARY KEY (record_type, record_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS sync_pushed_records (
                record_name TEXT PRIMARY KEY
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS deleted_session_tombstones (
                session_id TEXT PRIMARY KEY,
                deleted_at REAL NOT NULL
            )
        """)
        exec("DELETE FROM deleted_session_tombstones WHERE deleted_at < \(Date().timeIntervalSince1970 - 30 * 24 * 60 * 60)")
        exec("""
            CREATE TABLE IF NOT EXISTS deleted_record_tombstones (
                record_type TEXT NOT NULL,
                record_id   TEXT NOT NULL,
                deleted_at  REAL NOT NULL,
                PRIMARY KEY (record_type, record_id)
            )
        """)
        exec("DELETE FROM deleted_record_tombstones WHERE deleted_at < \(Date().timeIntervalSince1970 - 30 * 24 * 60 * 60)")
        exec("""
            CREATE TABLE IF NOT EXISTS folders (
                id          TEXT PRIMARY KEY,
                name        TEXT NOT NULL,
                icon        TEXT,
                color       TEXT,
                origin      TEXT NOT NULL DEFAULT 'manual',
                sort_index  INTEGER NOT NULL DEFAULT 0,
                pinned_at   REAL,
                description TEXT,
                created_at  REAL NOT NULL,
                updated_at  REAL NOT NULL
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS bots (
                id                      TEXT PRIMARY KEY,
                name                    TEXT NOT NULL,
                accent_hex              TEXT,
                role_summary            TEXT NOT NULL DEFAULT '',
                is_main                 INTEGER NOT NULL DEFAULT 0,
                is_private              INTEGER NOT NULL DEFAULT 0,
                pinned_at               REAL,
                execution_target_json   TEXT NOT NULL,
                model_group_id          TEXT,
                model_id_override       TEXT,
                thinking_level_override TEXT,
                tool_policy_json        TEXT NOT NULL,
                active_session_id       TEXT,
                created_at              REAL NOT NULL,
                updated_at              REAL NOT NULL,
                title                   TEXT NOT NULL DEFAULT '',
                description             TEXT NOT NULL DEFAULT '',
                approval_mode           TEXT NOT NULL DEFAULT 'full',
                auto_approve_rules_json TEXT,
                always_allow_json       TEXT,
                tools_off_json          TEXT,
                paused_at               REAL,
                playbooks_json          TEXT,
                max_threads             INTEGER
            )
        """)
        addColumnIfMissing(table: "bots", column: "title", definition: "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissing(table: "bots", column: "description", definition: "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissing(table: "bots", column: "approval_mode", definition: "TEXT NOT NULL DEFAULT 'full'")
        addColumnIfMissing(table: "bots", column: "auto_approve_rules_json", definition: "TEXT")
        addColumnIfMissing(table: "bots", column: "always_allow_json", definition: "TEXT")
        addColumnIfMissing(table: "bots", column: "tools_off_json", definition: "TEXT")
        addColumnIfMissing(table: "bots", column: "paused_at", definition: "REAL")
        addColumnIfMissing(table: "bots", column: "playbooks_json", definition: "TEXT")
        addColumnIfMissing(table: "bots", column: "max_threads", definition: "INTEGER")
        exec("CREATE INDEX IF NOT EXISTS idx_bots_updated_at ON bots(updated_at DESC)")
        exec("""
            CREATE TABLE IF NOT EXISTS bot_handoffs (
                id                  TEXT PRIMARY KEY,
                root_id             TEXT NOT NULL,
                parent_id           TEXT,
                depth               INTEGER NOT NULL DEFAULT 0,
                origin_kind         TEXT NOT NULL DEFAULT 'person',
                origin_quote        TEXT,
                requester_bot_id    TEXT NOT NULL,
                requester_thread_id TEXT NOT NULL,
                requester_is_chief  INTEGER NOT NULL DEFAULT 0,
                assignee_bot_id     TEXT NOT NULL,
                assignee_thread_id  TEXT NOT NULL,
                destination_kind    TEXT NOT NULL DEFAULT 'work_thread',
                room_id             TEXT,
                mode                TEXT NOT NULL DEFAULT 'work',
                reply               TEXT NOT NULL DEFAULT 'resume',
                brief               TEXT NOT NULL DEFAULT '',
                done_when           TEXT,
                rework              INTEGER NOT NULL DEFAULT 0,
                fan_out             TEXT,
                status              TEXT NOT NULL DEFAULT 'queued',
                outcome             TEXT,
                outcome_detail      TEXT,
                result              TEXT NOT NULL DEFAULT '',
                question            TEXT,
                answer              TEXT,
                answered_by_bot_id  TEXT,
                executions          INTEGER NOT NULL DEFAULT 0,
                created_at          REAL NOT NULL,
                started_at          REAL,
                last_activity_at    REAL NOT NULL,
                finished_at         REAL,
                reported_at         REAL
            )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_bot_handoffs_root ON bot_handoffs(root_id, created_at)")
        exec("CREATE INDEX IF NOT EXISTS idx_bot_handoffs_parent ON bot_handoffs(parent_id, created_at)")
        exec("CREATE INDEX IF NOT EXISTS idx_bot_handoffs_assignee_thread ON bot_handoffs(assignee_thread_id, status)")
        exec("CREATE INDEX IF NOT EXISTS idx_bot_handoffs_status ON bot_handoffs(status, created_at)")
        exec("""
            CREATE TABLE IF NOT EXISTS bot_rooms (
                id                      TEXT PRIMARY KEY,
                name                    TEXT NOT NULL,
                topic                   TEXT NOT NULL DEFAULT '',
                icon                    TEXT NOT NULL DEFAULT '',
                default_responder_json  TEXT NOT NULL,
                turns_per_member        INTEGER NOT NULL DEFAULT 1,
                holds_json              TEXT NOT NULL DEFAULT '{}',
                post_budget_json        TEXT NOT NULL DEFAULT '{}',
                pinned_at               REAL,
                created_at              REAL NOT NULL,
                updated_at              REAL NOT NULL
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS bot_room_members (
                room_id     TEXT NOT NULL,
                bot_id      TEXT NOT NULL,
                sort_order  INTEGER NOT NULL DEFAULT 0,
                joined_at   REAL NOT NULL,
                PRIMARY KEY (room_id, bot_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS bot_room_messages (
                id                      TEXT PRIMARY KEY,
                room_id                 TEXT NOT NULL,
                sender_kind             TEXT NOT NULL,
                sender_id               TEXT NOT NULL,
                sender_name             TEXT NOT NULL,
                text                    TEXT NOT NULL,
                mentioned_bot_ids_json  TEXT NOT NULL DEFAULT '[]',
                pass_index              INTEGER NOT NULL DEFAULT 1,
                created_at              REAL NOT NULL,
                attachments_json        TEXT NOT NULL DEFAULT '[]'
            )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_bot_rooms_updated ON bot_rooms(pinned_at DESC, updated_at DESC)")
        exec("CREATE INDEX IF NOT EXISTS idx_bot_room_members_bot ON bot_room_members(bot_id, room_id)")
        exec("CREATE INDEX IF NOT EXISTS idx_bot_room_messages_room ON bot_room_messages(room_id, created_at ASC)")
        exec("""
            CREATE TABLE IF NOT EXISTS sync_devices (
                device_id   TEXT PRIMARY KEY,
                device_name TEXT NOT NULL,
                zone_name   TEXT NOT NULL,
                last_seen   REAL NOT NULL,
                os_version  TEXT NOT NULL DEFAULT ''
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_sessions (
                id          TEXT NOT NULL,
                device_id   TEXT NOT NULL,
                title       TEXT,
                category    TEXT,
                model_id    TEXT NOT NULL DEFAULT 'unknown',
                created_at  REAL NOT NULL,
                updated_at  REAL NOT NULL,
                model_binding TEXT,
                PRIMARY KEY (id, device_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_messages (
                id          TEXT NOT NULL,
                device_id   TEXT NOT NULL,
                session_id  TEXT NOT NULL,
                role        TEXT NOT NULL,
                parts_json  TEXT NOT NULL,
                created_at  REAL NOT NULL,
                token_usage TEXT,
                sort_order  INTEGER NOT NULL DEFAULT 0,
                reasoning_content TEXT,
                reasoning_echo TEXT,
                stream_interrupt_count INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (id, device_id)
            )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_remote_messages_session ON remote_messages(session_id, device_id, sort_order)")
        exec("""
            CREATE TABLE IF NOT EXISTS remote_media (
                id              TEXT NOT NULL,
                device_id       TEXT NOT NULL,
                session_id      TEXT NOT NULL,
                relative_path   TEXT NOT NULL,
                mime_type       TEXT,
                original_file_name TEXT,
                local_cache_path TEXT,
                PRIMARY KEY (id, device_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_skills (
                id          TEXT NOT NULL,
                device_id   TEXT NOT NULL,
                name        TEXT NOT NULL DEFAULT '',
                description TEXT NOT NULL DEFAULT '',
                version     TEXT NOT NULL DEFAULT '1.0.0',
                import_source TEXT NOT NULL DEFAULT 'file',
                is_enabled  INTEGER NOT NULL DEFAULT 1,
                installed_at REAL NOT NULL,
                updated_at  REAL NOT NULL,
                body_text   TEXT NOT NULL DEFAULT '',
                PRIMARY KEY (id, device_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_memories (
                id          TEXT NOT NULL,
                device_id   TEXT NOT NULL,
                file_name   TEXT NOT NULL DEFAULT '',
                content     TEXT NOT NULL DEFAULT '',
                updated_at  REAL NOT NULL,
                PRIMARY KEY (id, device_id)
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_provider_configs (
                device_id   TEXT NOT NULL PRIMARY KEY,
                config_json TEXT NOT NULL DEFAULT '{}',
                updated_at  REAL NOT NULL
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS remote_env_vars (
                device_id       TEXT NOT NULL PRIMARY KEY,
                env_vars_json   TEXT NOT NULL DEFAULT '[]',
                updated_at      REAL NOT NULL
            )
        """)
        exec("""
            CREATE TABLE IF NOT EXISTS webapp_shortcuts (
                id                 TEXT PRIMARY KEY,
                html_path          TEXT NOT NULL,
                path_scope         TEXT NOT NULL,
                scope_context      TEXT,
                title              TEXT NOT NULL,
                icon_ref           TEXT NOT NULL,
                icon_cache_path    TEXT,
                created_at         REAL NOT NULL,
                source_session_id  TEXT
            )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_webapp_shortcuts_created ON webapp_shortcuts(created_at DESC)")

        purgeUnusableSessionRows()
        purgeUnusableBotRows()
    }

    /// Delete session rows whose primary key is NULL or empty.
    func runDeferredMigrations() {
        backfillPartFlagsIfNeeded()
        cleanupV1ZombieDirtyRowsIfNeeded()
    }

    /// One-shot cleanup: drop legacy v1 dirty rows that have a v2 counterpart.
    private func cleanupV1ZombieDirtyRowsIfNeeded() {
        let zombieCleanupKey = "cloudSync.v2.zombieDirtyCleanupV1Done"
        guard !UserDefaults.standard.bool(forKey: zombieCleanupKey) else { return }
        let v1Types = ["Session", "Message", "CompactMarker", "SessionFile",
                       "Skill", "ProviderConfig", "EnvVar", "SyncDevice", "Soul"]
        let inList = v1Types.map { "'\($0)'" }.joined(separator: ",")
        var deletedCount: Int32 = 0
        let delSQL = "DELETE FROM sync_dirty_records WHERE record_type IN (\(inList))"
        if sqlite3_exec(db, delSQL, nil, nil, nil) == SQLITE_OK {
            deletedCount = Int32(sqlite3_changes(db))
        }
        UserDefaults.standard.set(true, forKey: zombieCleanupKey)
        iCloudLogger.info("[iCloudTrace] v1 dirty-row zombie cleanup: deleted=\(deletedCount) types=\(v1Types.joined(separator: ","))")
    }

    /// One-shot backfill of part_flags for rows written before the column existed (all default to 0).
    private func backfillPartFlagsIfNeeded() {
        let partFlagsBackfillKey = "chatStore.partFlagsBackfillV1Done"
        guard !UserDefaults.standard.bool(forKey: partFlagsBackfillKey) else { return }
        let expr = Self.partFlagsSQLExpr("parts_json")
        let backfillSQL = """
            UPDATE messages SET part_flags = \(expr)
            WHERE part_flags = 0
              AND (parts_json LIKE '%"type":"text"%' OR parts_json LIKE '%"type":"toolUse"%')
        """
        if sqlite3_exec(db, backfillSQL, nil, nil, nil) == SQLITE_OK {
            let changed = Int(sqlite3_changes(db))
            UserDefaults.standard.set(true, forKey: partFlagsBackfillKey)
            iCloudLogger.info("[part_flags] backfill done: updated \(changed) row(s)")
        } else {
            let err = String(cString: sqlite3_errmsg(db))
            iCloudLogger.error("[part_flags] backfill FAILED (will retry next launch): \(err)")
        }
    }

    nonisolated private func purgeUnusableSessionRows() {
        var stmt: OpaquePointer?
        var count = 0
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sessions WHERE id IS NULL OR id = ''", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            count = Int(sqlite3_column_int64(stmt, 0))
        }
        sqlite3_finalize(stmt)
        guard count > 0 else { return }

        logger.error("[ChatStore] purging \(count) unusable session row(s) with NULL/empty id (T-ios-listsessions-cstring-trap)")
        exec("DELETE FROM messages WHERE session_id IS NULL OR session_id = ''")
        exec("DELETE FROM sessions WHERE id IS NULL OR id = ''")
    }

    nonisolated private func purgeUnusableBotRows() {
        var stmt: OpaquePointer?
        var count = 0
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM bots WHERE id IS NULL OR id = ''", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            count = Int(sqlite3_column_int64(stmt, 0))
        }
        sqlite3_finalize(stmt)
        guard count > 0 else { return }

        logger.error("[ChatStore] purging \(count) unusable bot row(s) with NULL/empty id")
        exec("DELETE FROM bots WHERE id IS NULL OR id = ''")
    }

    nonisolated func exec(_ sql: String) {
        var errMsg: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if result != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            logger.error("SQL error: \(msg)")
            sqlite3_free(errMsg)
        }
    }

    /// Returns true if `column` exists on `table`.
    nonisolated private func columnExists(table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "PRAGMA table_info(\(table))"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cName = sqlite3_column_text(stmt, 1) {
                if String(cString: cName) == column { return true }
            }
        }
        return false
    }

    /// Idempotent `ALTER TABLE ADD COLUMN` - checks `PRAGMA table_info` first so re-runs do not emit
    /// `duplicate column name` SQL errors into the log.
    nonisolated private func addColumnIfMissing(table: String, column: String, definition: String) {
        if columnExists(table: table, column: column) { return }
        exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }
}
