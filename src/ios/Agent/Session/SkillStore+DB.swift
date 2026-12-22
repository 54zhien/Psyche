//
//  SkillStore+DB.swift
//  PsycheApp
//
//  SQLite storage for SkillStore (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

// MARK: - Database

extension SkillStore {
    func openDatabase() {
        let dir = (dbPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if sqlite3_open(dbPath, &db) != SQLITE_OK {
            print("[SkillStore] Failed to open skills.db")
        } else {
            sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA synchronous=NORMAL", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA busy_timeout=5000", nil, nil, nil)
        }
    }

    func createTables() {
        let sql = """
        CREATE TABLE IF NOT EXISTS skills (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            description TEXT NOT NULL DEFAULT '',
            version TEXT NOT NULL DEFAULT '1.0.0',
            import_source TEXT NOT NULL DEFAULT 'file',
            is_enabled INTEGER NOT NULL DEFAULT 1,
            installed_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS session_skill_overrides (
            session_id TEXT NOT NULL,
            skill_id TEXT NOT NULL,
            is_enabled INTEGER NOT NULL,
            PRIMARY KEY (session_id, skill_id)
        );
        """
        sqlite3_exec(db, sql, nil, nil, nil)
        migrateAddUseCount()
    }

    /// Add use_count column if it doesn't exist (migration).
    private func migrateAddUseCount() {
        let sql = "ALTER TABLE skills ADD COLUMN use_count REAL NOT NULL DEFAULT 0"
        sqlite3_exec(db, sql, nil, nil, nil) // silently fails if column already exists
    }

    // MARK: - DB Operations

    static let SQLITE_TRANSIENT_DB = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func dbInsertSkill(id: String, name: String, description: String, version: String,
                               importSource: SkillImportSource, isEnabled: Bool,
                               installedAt: Date, updatedAt: Date) {
        // Use INSERT … ON CONFLICT to preserve use_count (local-only, not synced).
        let sql = """
        INSERT INTO skills (id, name, description, version, import_source, is_enabled, installed_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            description = excluded.description,
            version = excluded.version,
            import_source = excluded.import_source,
            is_enabled = excluded.is_enabled,
            updated_at = excluded.updated_at
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 2, (name as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 3, (description as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 4, (version as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 5, (importSource.dbValue as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_int(stmt, 6, isEnabled ? 1 : 0)
        sqlite3_bind_double(stmt, 7, installedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 8, updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func dbUpdateSkillMeta(id: String, name: String, description: String, version: String, updatedAt: Date) {
        let sql = "UPDATE skills SET name = ?, description = ?, version = ?, updated_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (name as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 2, (description as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 3, (version as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_double(stmt, 4, updatedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 5, (id as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt)
    }

    /// Bump only the updatedAt timestamp (in-memory + DB) without changing other metadata.
    /// Called by CloudSyncEngine when filesystem files are newer than the DB timestamp.
    func bumpUpdatedAt(skillId: String, to date: Date) {
        if let idx = skills.firstIndex(where: { $0.id == skillId }) {
            skills[idx].updatedAt = date
            let sql = "UPDATE skills SET updated_at = ? WHERE id = ?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
            sqlite3_step(stmt)
        }
    }

    func dbSetEnabled(skillId: String, enabled: Bool) {
        let sql = "UPDATE skills SET is_enabled = ? WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, enabled ? 1 : 0)
        sqlite3_bind_text(stmt, 2, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt)
    }

    func dbDeleteSkill(id: String) {
        let sql = "DELETE FROM skills WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt)

        // Also clean session overrides
        let sql2 = "DELETE FROM session_skill_overrides WHERE skill_id = ?"
        var stmt2: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt2) }
        sqlite3_bind_text(stmt2, 1, (id as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt2)
    }

    func dbSetSessionOverride(sessionId: String, skillId: String, enabled: Bool) {
        let sql = "INSERT OR REPLACE INTO session_skill_overrides (session_id, skill_id, is_enabled) VALUES (?, ?, ?)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 2, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_int(stmt, 3, enabled ? 1 : 0)
        sqlite3_step(stmt)
    }

    func dbDeleteSessionOverride(sessionId: String, skillId: String) {
        let sql = "DELETE FROM session_skill_overrides WHERE session_id = ? AND skill_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 2, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt)
    }

    func dbSessionOverride(sessionId: String, skillId: String) -> Bool? {
        let sql = "SELECT is_enabled FROM session_skill_overrides WHERE session_id = ? AND skill_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_bind_text(stmt, 2, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(stmt, 0) != 0
    }
}
