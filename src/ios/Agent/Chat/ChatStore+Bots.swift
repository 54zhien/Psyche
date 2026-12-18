//
//  ChatStore+Bots.swift
//  Psyche - bot persistence (Agent/Chat)
//
//  ChatStore, first-class Bots: profile CRUD (list / get / upsert / pin /
//  touch / delete), active-session wiring, and the continuous segment
//  sessions a Bot's /new-part creates.
//
//  Map of the ChatStore files: ChatStore.swift.
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")

extension ChatStore {
    // MARK: - Bot profile reads

    /// Every Bot: Main Bot first, then pinned (newest pin first), then most
    /// recently updated. Mirrors the ordering of the `bots` index.
    func listBots() -> [BotProfile] {
        let sql = """
            SELECT id, name, icon, accent_hex, role_summary, is_main, is_private,
                   pinned_at, execution_target_json, model_group_id,
                   model_id_override, thinking_level_override, tool_policy_json,
                   active_session_id, created_at, updated_at,
                   title, description, approval_mode, auto_approve_rules_json,
                   always_allow_json, tools_off_json, paused_at,
                   playbooks_json, max_threads
            FROM bots
            ORDER BY is_main DESC, (pinned_at IS NOT NULL) DESC, pinned_at DESC, updated_at DESC
            """
        var stmt: OpaquePointer?
        var bots: [BotProfile] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bot = decodeBotRow(stmt) { bots.append(bot) }
            }
        } else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Bots] listBots prepare failed: \(err)")
        }
        sqlite3_finalize(stmt)
        return bots
    }

    /// One Bot by id, or nil when the row is missing / has no usable id.
    func getBot(_ id: String) -> BotProfile? {
        let sql = """
            SELECT id, name, icon, accent_hex, role_summary, is_main, is_private,
                   pinned_at, execution_target_json, model_group_id,
                   model_id_override, thinking_level_override, tool_policy_json,
                   active_session_id, created_at, updated_at,
                   title, description, approval_mode, auto_approve_rules_json,
                   always_allow_json, tools_off_json, paused_at,
                   playbooks_json, max_threads
            FROM bots WHERE id = ?
            """
        var stmt: OpaquePointer?
        var bot: BotProfile?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: id)
            if sqlite3_step(stmt) == SQLITE_ROW {
                bot = decodeBotRow(stmt)
            }
        }
        sqlite3_finalize(stmt)
        return bot
    }

    /// Decode one row of the 16-column SELECT above. JSON columns degrade to
    /// their documented defaults (`.localIOS` / `.default`) instead of
    /// dropping the whole Bot — a corrupt policy blob must not hide the row.
    private func decodeBotRow(_ stmt: OpaquePointer?) -> BotProfile? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        // Same guard as listSessions / listFolders: a row with no primary key
        // cannot be opened, updated, or deleted by id.
        guard !id.isEmpty else { return nil }

        let executionTarget: BotExecutionTarget
        if let decoded = Self.decodeBotJSON(BotExecutionTarget.self, from: Self.colText(stmt, 8)) {
            executionTarget = decoded
        } else {
            logger.error("[Bots] execution_target_json decode failed for bot \(id) — falling back to .localIOS")
            executionTarget = .localIOS
        }
        let toolPolicy: BotToolPolicy
        if let decoded = Self.decodeBotJSON(BotToolPolicy.self, from: Self.colText(stmt, 12)) {
            toolPolicy = decoded
        } else {
            logger.error("[Bots] tool_policy_json decode failed for bot \(id) — falling back to .default")
            toolPolicy = .default
        }

        let pinnedAt: Date? = sqlite3_column_type(stmt, 7) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)) : nil
        let pausedAt: Date? = sqlite3_column_type(stmt, 22) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 22)) : nil
        let rawApprovalMode = Self.colText(stmt, 18)
        let approvalMode: BotApprovalMode
        if let decoded = BotApprovalMode(rawValue: rawApprovalMode) {
            approvalMode = decoded
        } else {
            logger.error("[Bots] approval_mode decode failed for bot \(id) — falling back to .ask")
            approvalMode = .ask
        }
        let autoApproveRules = Self.decodeBotJSON(BotAutoApproveRules.self, from: Self.colText(stmt, 19)) ?? .default
        let alwaysAllow = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 20)) ?? []
        let toolsOff = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 21)) ?? []
        let playbooks = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 23)) ?? []
        let maxThreads = sqlite3_column_type(stmt, 24) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 24)) : nil

        return BotProfile(
            id: id,
            name: Self.colText(stmt, 1),
            icon: Self.colText(stmt, 2),
            accentHex: Self.colTextOpt(stmt, 3),
            roleSummary: Self.colText(stmt, 4),
            isMain: sqlite3_column_int(stmt, 5) != 0,
            isPrivate: sqlite3_column_int(stmt, 6) != 0,
            pinnedAt: pinnedAt,
            executionTarget: executionTarget,
            modelGroupId: Self.colTextOpt(stmt, 9),
            modelIdOverride: Self.colTextOpt(stmt, 10),
            thinkingLevelOverrideRaw: Self.colTextOpt(stmt, 11),
            toolPolicy: toolPolicy,
            activeSessionId: Self.colTextOpt(stmt, 13),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15)),
            approvalMode: approvalMode,
            autoApproveRules: autoApproveRules,
            alwaysAllow: alwaysAllow,
            toolsOff: toolsOff,
            pausedAt: pausedAt,
            title: Self.colText(stmt, 16),
            description: Self.colText(stmt, 17),
            playbooks: playbooks,
            maxThreads: maxThreads
        )
    }

    // MARK: - Bot profile writes

    /// Insert or replace one Bot. `created_at` is preserved on conflict: the
    /// profile's creation time is identity, not a field an update rewrites.
    @discardableResult
    func upsertBot(_ bot: BotProfile) -> Bool {
        let executionTargetJSON = Self.encodeBotJSON(bot.executionTarget)
            ?? "{\"kind\":\"localIOS\"}"
        let toolPolicyJSON = Self.encodeBotJSON(bot.toolPolicy)
            ?? "{\"shellEnabled\":true,\"browserEnabled\":true,\"memoryEnabled\":true,\"subAgentsEnabled\":true}"
        let sql = """
            INSERT INTO bots (
                id, name, icon, accent_hex, role_summary, is_main, is_private,
                pinned_at, execution_target_json, model_group_id,
                model_id_override, thinking_level_override, tool_policy_json,
                active_session_id, created_at, updated_at,
                title, description, approval_mode, auto_approve_rules_json,
                always_allow_json, tools_off_json, paused_at,
                playbooks_json, max_threads
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                icon = excluded.icon,
                accent_hex = excluded.accent_hex,
                role_summary = excluded.role_summary,
                is_main = excluded.is_main,
                is_private = excluded.is_private,
                pinned_at = excluded.pinned_at,
                execution_target_json = excluded.execution_target_json,
                model_group_id = excluded.model_group_id,
                model_id_override = excluded.model_id_override,
                thinking_level_override = excluded.thinking_level_override,
                tool_policy_json = excluded.tool_policy_json,
                active_session_id = excluded.active_session_id,
                updated_at = excluded.updated_at,
                title = excluded.title,
                description = excluded.description,
                approval_mode = excluded.approval_mode,
                auto_approve_rules_json = excluded.auto_approve_rules_json,
                always_allow_json = excluded.always_allow_json,
                tools_off_json = excluded.tools_off_json,
                paused_at = excluded.paused_at,
                playbooks_json = excluded.playbooks_json,
                max_threads = excluded.max_threads
            """
        var stmt: OpaquePointer?
        var succeeded = false
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: bot.id)
            bindText(stmt, index: 2, value: bot.name)
            bindText(stmt, index: 3, value: bot.icon)
            bindOptionalText(stmt, index: 4, value: bot.accentHex)
            bindText(stmt, index: 5, value: bot.roleSummary)
            sqlite3_bind_int(stmt, 6, bot.isMain ? 1 : 0)
            sqlite3_bind_int(stmt, 7, bot.isPrivate ? 1 : 0)
            if let pinnedAt = bot.pinnedAt {
                sqlite3_bind_double(stmt, 8, pinnedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            bindText(stmt, index: 9, value: executionTargetJSON)
            bindOptionalText(stmt, index: 10, value: bot.modelGroupId)
            bindOptionalText(stmt, index: 11, value: bot.modelIdOverride)
            bindOptionalText(stmt, index: 12, value: bot.thinkingLevelOverrideRaw)
            bindText(stmt, index: 13, value: toolPolicyJSON)
            bindOptionalText(stmt, index: 14, value: bot.activeSessionId)
            sqlite3_bind_double(stmt, 15, bot.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 16, bot.updatedAt.timeIntervalSince1970)
            bindText(stmt, index: 17, value: bot.title)
            bindText(stmt, index: 18, value: bot.description)
            bindText(stmt, index: 19, value: bot.approvalMode.rawValue)
            bindText(stmt, index: 20, value: Self.encodeBotJSON(bot.autoApproveRules) ?? "{}")
            bindText(stmt, index: 21, value: Self.encodeBotJSON(bot.alwaysAllow) ?? "[]")
            bindText(stmt, index: 22, value: Self.encodeBotJSON(bot.toolsOff) ?? "[]")
            if let pausedAt = bot.pausedAt {
                sqlite3_bind_double(stmt, 23, pausedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 23)
            }
            bindText(stmt, index: 24, value: Self.encodeBotJSON(bot.playbooks) ?? "[]")
            if let maxThreads = bot.maxThreads {
                sqlite3_bind_int64(stmt, 25, Int64(maxThreads))
            } else {
                sqlite3_bind_null(stmt, 25)
            }
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE {
                succeeded = true
            } else {
                let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                logger.error("[Bots] upsertBot step failed (rc=\(rc)): \(err)")
            }
        } else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Bots] upsertBot prepare failed: \(err)")
        }
        sqlite3_finalize(stmt)
        return succeeded
    }

    /// Point a Bot at its current live segment. Does not touch the session
    /// list cache: the pointer is Bot metadata, not a `sessions` row.
    func updateBotActiveSession(botId: String, sessionId: String?, updatedAt: Date = Date()) {
        let sql = "UPDATE bots SET active_session_id = ?, updated_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindOptionalText(stmt, index: 1, value: sessionId)
            sqlite3_bind_double(stmt, 2, updatedAt.timeIntervalSince1970)
            bindText(stmt, index: 3, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func touchBot(_ botId: String, at date: Date = Date()) {
        let sql = "UPDATE bots SET updated_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            bindText(stmt, index: 2, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func setBotPinned(_ botId: String, pinnedAt: Date?) {
        let sql = "UPDATE bots SET pinned_at = ?, updated_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            if let pinnedAt {
                sqlite3_bind_double(stmt, 1, pinnedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            bindText(stmt, index: 3, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// Delete a Bot. The Main Bot (by stable id OR by the stored `is_main`
    /// flag) is never deletable. `deleteSessions` decides whether its segment
    /// sessions go with it or are merely unbound from the Bot.
    func deleteBot(_ botId: String, deleteSessions: Bool) {
        guard botId != BotProfile.defaultMainId else { return }
        guard !botIsMain(botId) else { return }

        exec("SAVEPOINT delete_bot")
        if deleteSessions {
            // Full funnel per session: child cascade, cloud tombstone, local
            // rows, recent-delete guard — same as deleting from the sidebar.
            for sessionId in botSessionIds(botId) {
                deleteSession(sessionId)
            }
        } else {
            let sql = "UPDATE sessions SET bot_id = NULL, is_archived_segment = 0 WHERE bot_id = ?"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, index: 1, value: botId)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            // FULL: the rows' bot/archive fields all changed at once.
            invalidateSessionListCache()
        }

        let sql = "DELETE FROM bots WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        exec("RELEASE delete_bot")
    }

    // MARK: - Bot segments

    /// All segments of a Bot, newest segment first. Reads `sessions` directly
    /// (preview_text is the last-message proxy) instead of the sidebar's
    /// 4-subquery list SQL — this is a per-Bot small query, not a main list.
    func listBotSegments(botId: String) -> [ChatSession] {
        let sql = """
            SELECT s.id, s.title, s.model_id, s.created_at, s.updated_at, s.category, s.source,
                   s.pinned_at, s.folder_id, s.preview_text, s.segment_index,
                   s.is_archived_segment
            FROM sessions s
            WHERE s.bot_id = ?
            ORDER BY s.segment_index DESC, s.updated_at DESC
            """
        var stmt: OpaquePointer?
        var segments: [ChatSession] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: botId)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = Self.colText(stmt, 0)
                guard !id.isEmpty else { continue }
                let pinnedAt: Date? = sqlite3_column_type(stmt, 7) != SQLITE_NULL
                    ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)) : nil
                // preview_text's empty-string sentinel (computed, nothing
                // displayable) surfaces as nil, exactly like the sidebar.
                let storedPreview = Self.colTextOpt(stmt, 9)
                let lastMessage = (storedPreview?.isEmpty ?? true) ? nil : storedPreview

                var row = ChatSession(
                    id: id,
                    title: Self.colTextOpt(stmt, 1),
                    category: Self.colTextOpt(stmt, 5),
                    modelId: Self.colText(stmt, 2),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    lastMessage: lastMessage,
                    source: Self.colTextOpt(stmt, 6),
                    pinnedAt: pinnedAt,
                    folderId: Self.colTextOpt(stmt, 8)
                )
                row.botId = botId
                row.segmentIndex = max(1, Int(sqlite3_column_int64(stmt, 10)))
                row.isArchivedSegment = sqlite3_column_int(stmt, 11) != 0
                segments.append(row)
            }
        }
        sqlite3_finalize(stmt)
        return segments
    }

    /// Create the next continuous segment (Part N) for a Bot: archive every
    /// open segment, allocate `MAX(segment_index) + 1`, insert the session,
    /// and re-point the Bot's active session at it. One savepoint so a Bot
    /// never ends up with zero open segments because a later step failed.
    @discardableResult
    func createBotSegment(botId: String, modelId: String, title: String? = nil) -> ChatSession {
        exec("SAVEPOINT create_bot_segment")
        let nextIndex = nextBotSegmentIndex(botId: botId)
        archiveOpenBotSegments(botId: botId)
        let newSession = createSession(
            modelId: modelId,
            title: title,
            source: "bot",
            botId: botId,
            segmentIndex: nextIndex,
            isArchivedSegment: false
        )
        updateBotActiveSession(botId: botId, sessionId: newSession.id, updatedAt: newSession.updatedAt)
        // FULL: the archive UPDATE above changed rows the sidebar may show.
        invalidateSessionListCache()
        exec("RELEASE create_bot_segment")
        return newSession
    }

    /// Create a parallel open side thread under `botId` without archiving any
    /// existing thread or overwriting `bots.active_session_id` (Main stays put).
    @discardableResult
    func createBotSideThread(
        botId: String,
        modelId: String,
        title: String? = nil,
        openedByBot: Bool = false
    ) -> ChatSession {
        let nextIndex = nextBotSegmentIndex(botId: botId)
        let newSession = createSession(
            modelId: modelId,
            title: title,
            source: openedByBot ? "bot-self-thread" : "bot-side",
            botId: botId,
            segmentIndex: nextIndex,
            isArchivedSegment: false
        )
        touchBot(botId, at: newSession.updatedAt)
        return newSession
    }

    /// All threads (Main + Side Threads) belonging to `botId`.
    func listBotThreads(botId: String, includeArchived: Bool = true) -> [ChatSession] {
        let all = listBotSegments(botId: botId)
        return includeArchived ? all : all.filter { !$0.isArchivedBotSegment }
    }

    /// Archive a side thread under `botId`. Refuses to archive the Bot's
    /// resolved Main thread (`BotThreadGuard.closeThreadDenial`).
    @discardableResult
    func archiveBotThread(sessionId: String, botId: String) -> Bool {
        let segments = listBotSegments(botId: botId)
        guard segments.contains(where: { $0.id == sessionId }) else { return false }

        let candidates = segments.map { s in
            BotThreadCandidate(
                threadId: s.id,
                createdAt: s.createdAt.timeIntervalSince1970,
                archivedAt: s.isArchivedBotSegment ? s.updatedAt.timeIntervalSince1970 : nil,
                routineRunId: (s.source == "scheduled" || s.source == "room") ? s.id : nil,
                askedAt: s.lastMessage != nil ? s.updatedAt.timeIntervalSince1970 : nil,
                openedByBot: s.source == "bot-self-thread"
            )
        }
        let mainId = BotMainThread.mainThread(candidates, chosenId: getBot(botId)?.activeSessionId)
        if BotThreadGuard.closeThreadDenial(targetThreadId: sessionId, mainThreadId: mainId) != nil {
            return false
        }

        let sql = "UPDATE sessions SET is_archived_segment = 1 WHERE id = ? AND bot_id = ?"
        var stmt: OpaquePointer?
        var changed = false
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: sessionId)
            bindText(stmt, index: 2, value: botId)
            if sqlite3_step(stmt) == SQLITE_DONE {
                changed = sqlite3_changes(db) > 0
            }
        }
        sqlite3_finalize(stmt)
        if changed {
            invalidateSessionListCache()
            touchBot(botId)
        }
        return changed
    }

    /// The session a Bot's next message should land in, creating Part 1 when
    /// the Bot has none. Repairs a dangling / archived `active_session_id`
    /// from the most recent non-archived segment before creating a new one.
    func ensureActiveSession(forBot botId: String, defaultModelId: String, title: String? = nil) -> ChatSession {
        if let bot = getBot(botId),
           let activeId = bot.activeSessionId,
           let session = getSession(activeId),
           !session.isArchivedBotSegment {
            return session
        }
        if let open = listBotSegments(botId: botId).first(where: { !$0.isArchivedBotSegment }) {
            updateBotActiveSession(botId: botId, sessionId: open.id, updatedAt: open.updatedAt)
            return open
        }
        return createBotSegment(botId: botId, modelId: defaultModelId, title: title)
    }

    /// Adopt any legacy non-child sessions (`bot_id IS NULL OR bot_id = ''`) into
    /// the Main Bot's archive so zero orphan sessions exist while preserving all
    /// user conversation history.
    @discardableResult
    func adoptOrphanSessionsIntoMainBot(mainBotId: String = BotProfile.defaultMainId) -> Int {
        let sql = """
            UPDATE sessions
            SET bot_id = ?,
                is_archived_segment = 1,
                source = COALESCE(NULLIF(source, ''), 'bot-side')
            WHERE parent_session_id IS NULL
              AND (bot_id IS NULL OR bot_id = '')
            """
        var stmt: OpaquePointer?
        var changes: Int32 = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: mainBotId)
            if sqlite3_step(stmt) == SQLITE_DONE {
                changes = sqlite3_changes(db)
            }
        }
        sqlite3_finalize(stmt)
        if changes > 0 {
            invalidateSessionListCache()
        }
        return Int(changes)
    }

    // MARK: - Bot private helpers

    private func botIsMain(_ botId: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT is_main FROM bots WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        bindText(stmt, index: 1, value: botId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
        return sqlite3_column_int(stmt, 0) != 0
    }

    private func botSessionIds(_ botId: String) -> [String] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        guard sqlite3_prepare_v2(db, "SELECT id FROM sessions WHERE bot_id = ?", -1, &stmt, nil) == SQLITE_OK else {
            return ids
        }
        bindText(stmt, index: 1, value: botId)
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = Self.colText(stmt, 0)
            if !id.isEmpty { ids.append(id) }
        }
        return ids
    }

    /// `MAX(segment_index) + 1`, floored at 1 so a Bot with no segments (or a
    /// legacy row with a NULL/0 index) starts at Part 1.
    private func nextBotSegmentIndex(botId: String) -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(
            db,
            "SELECT COALESCE(MAX(segment_index), 0) FROM sessions WHERE bot_id = ?",
            -1, &stmt, nil
        ) == SQLITE_OK else { return 1 }
        bindText(stmt, index: 1, value: botId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 1 }
        return max(1, Int(sqlite3_column_int64(stmt, 0)) + 1)
    }

    private func archiveOpenBotSegments(botId: String) {
        let sql = "UPDATE sessions SET is_archived_segment = 1 WHERE bot_id = ? AND is_archived_segment = 0"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// JSON codecs for the two Bot value columns. Kept generic and local so
    /// `BotModels.swift` stays Foundation-only and the store never needs to
    /// know the value shapes.
    private static func decodeBotJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeBotJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
