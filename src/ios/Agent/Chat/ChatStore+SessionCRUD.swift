//
//  ChatStore+SessionCRUD.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let memDiagLogger = AppLogger(category: "MemDiag")

extension ChatStore {
    // MARK: - Session CRUD

    @discardableResult
    func createSession(modelId: String, title: String? = nil, source: String? = nil,
                       parentSessionId: String? = nil, parentToolUseId: String? = nil,
                       botId: String? = nil, segmentIndex: Int = 1,
                       isArchivedSegment: Bool = false) -> ChatSession {
        invalidateSessionListCache()
        let now = Date()
        var session = ChatSession(
            id: UUID().uuidString,
            title: title,
            category: nil,
            modelId: modelId,
            createdAt: now,
            updatedAt: now,
            source: source
        )
        session.parentSessionId = parentSessionId
        session.parentToolUseId = parentToolUseId
        session.botId = botId
        session.segmentIndex = botId != nil ? segmentIndex : nil
        session.isArchivedSegment = botId != nil ? isArchivedSegment : nil

        let globalMemoryEnabled = (UserDefaults.standard.object(forKey: "memory.global.enabled") as? Bool) ?? true

        let rawObj = UserDefaults.standard.object(forKey: "memory.global.enabled")
        memDiagLogger.info("[MemDiag] createSession sid=\(session.id.prefix(8)) rawDefaults=\(String(describing: rawObj)) resolved=\(globalMemoryEnabled) → bind memory_enabled=\(globalMemoryEnabled ? 1 : 0)")

        let sql = "INSERT INTO sessions (id, title, model_id, created_at, updated_at, source, memory_enabled, parent_session_id, parent_tool_use_id, bot_id, segment_index, is_archived_segment) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (session.id as NSString).utf8String, -1, nil)
            bindOptionalText(stmt, index: 2, value: session.title)
            sqlite3_bind_text(stmt, 3, (session.modelId as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
            bindOptionalText(stmt, index: 6, value: source)
            sqlite3_bind_int(stmt, 7, globalMemoryEnabled ? 1 : 0)
            bindOptionalText(stmt, index: 8, value: parentSessionId)
            bindOptionalText(stmt, index: 9, value: parentToolUseId)
            bindOptionalText(stmt, index: 10, value: botId)
            sqlite3_bind_int(stmt, 11, Int32(max(1, segmentIndex)))
            sqlite3_bind_int(stmt, 12, isArchivedSegment ? 1 : 0)
            let rc = sqlite3_step(stmt)
            memDiagLogger.info("[MemDiag] createSession INSERT step rc=\(rc) (101=DONE) sid=\(session.id.prefix(8))")
        } else {
            memDiagLogger.error("[MemDiag] createSession prepare FAILED sid=\(session.id.prefix(8))")
        }
        sqlite3_finalize(stmt)

        return session
    }

    // MARK: - part_flags (message preview bitmask)

    /// Bit positions in `messages.part_flags`.
    static let partFlagHasText: Int = 1
    static let partFlagHasToolUse: Int = 2

    /// Compute the part_flags bitmask from a decoded `[ContentPart]` (Swift write paths).
    static func partFlags(for parts: [ContentPart]) -> Int {
        var flags = 0
        for part in parts {
            switch part {
            case .text(let s):
                _ = s
                flags |= partFlagHasText
            case .toolUse:
                flags |= partFlagHasToolUse
            case .mediaRef, .toolResult:
                break
            }
        }
        return flags
    }

    /// Compute part_flags from a raw parts_json string (iCloud merge/backfill paths only have the JSON, not
    /// a decoded array).
    static func partFlags(fromPartsJSON json: String) -> Int {
        var flags = 0
        if json.contains("\"type\":\"text\"") { flags |= partFlagHasText }
        if json.contains("\"type\":\"toolUse\"") { flags |= partFlagHasToolUse }
        return flags
    }

    /// SQL expression that computes part_flags for a row in a pure-SQL INSERT…SELECT (the two
    /// remote-backfill paths). `col` is the qualified parts_json column reference (e.g. "rm.parts_json").
    static func partFlagsSQLExpr(_ col: String) -> String {
        "((CASE WHEN \(col) LIKE '%\"type\":\"text\"%' THEN \(partFlagHasText) ELSE 0 END) "
        + "| (CASE WHEN \(col) LIKE '%\"type\":\"toolUse\"%' THEN \(partFlagHasToolUse) ELSE 0 END))"
    }

    /// Total session count via a bare `COUNT(*)` - ~1ms even on a 100k-message DB, versus
    /// `listSessions().count` which runs 4 un-indexable `parts_json LIKE '%…%'` subqueries per session
    /// (~0.5s cold on a large DB).
    func sessionCount() -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sessions", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }
}
