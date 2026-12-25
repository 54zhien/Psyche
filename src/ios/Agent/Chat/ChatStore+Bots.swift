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
    private struct MainBotSeed: Codable {
        let bot: BotProfile
        let introId: String
        let soulModifiedAt: Date
    }

    private static let mainSeedKey = "psyche.bootstrap.mainBotSeed"

    private func soulModificationDate(_ id: String) -> Date? {
        try? SoulStore.fileURL(for: id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func markInitialMainBot(sessionId: String, introId: String) {
        guard let bot = getBot(BotProfile.defaultMainId), bot.activeSessionId == sessionId,
              let modified = soulModificationDate(bot.id) else { return }
        let seed = MainBotSeed(bot: bot, introId: introId, soulModifiedAt: modified)
        UserDefaults.standard.set(try? JSONEncoder().encode(seed), forKey: Self.mainSeedKey)
    }

    private func isUntouchedSeed(_ bot: BotProfile) -> Bool {
        guard bot.id == BotProfile.defaultMainId, let id = bot.activeSessionId,
              let data = UserDefaults.standard.data(forKey: Self.mainSeedKey),
              let seed = try? JSONDecoder().decode(MainBotSeed.self, from: data),
              seed.bot == bot, seed.soulModifiedAt == soulModificationDate(bot.id),
              let session = getSession(id), session.source == "bot", session.botId == bot.id,
              session.title == bot.name, !session.isArchivedBotSegment else { return false }
        let sql = "SELECT id FROM messages WHERE session_id = ? LIMIT 2"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: id)
        return sqlite3_step(stmt) == SQLITE_ROW && Self.colText(stmt, 0) == seed.introId &&
            sqlite3_step(stmt) == SQLITE_DONE
    }

    enum BotRestoreResult { case imported, updated, skipped, failed }

    // Compare and write on the store actor without a suspension between them.
    func restoreBot(_ record: BackupBotRecord) -> BotRestoreResult {
        let local = getBot(record.id)
        if let id = local?.activeSessionId, isSessionRunning(id) { return .skipped }
        let isSeed = local.map { isUntouchedSeed($0) } ?? false
        if let local, !isSeed, record.updatedAt <= local.updatedAt { return .skipped }
        let incoming = record.makeProfile(preserving: isSeed ? nil : local)
        guard upsertBot(incoming) else { return .failed }
        if isSeed {
            UserDefaults.standard.removeObject(forKey: Self.mainSeedKey)
            if let id = local?.activeSessionId, id != incoming.activeSessionId, incoming.activeSessionId != nil {
                var stmt: OpaquePointer?
                let sql = "UPDATE sessions SET is_archived_segment = 1 WHERE id = ? AND bot_id = ? AND source = 'bot'"
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, index: 1, value: id)
                    bindText(stmt, index: 2, value: record.id)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
                invalidateSessionListCache()
            }
        }
        return local == nil ? .imported : .updated
    }

    // MARK: - Bot profile reads

    /// Every Bot: Main Bot first, then pinned (newest pin first), then most
    /// recently updated. Mirrors the ordering of the `bots` index.
    func listBots() -> [BotProfile] {
        let sql = """
            SELECT id, name, flat_color, role_summary, is_main, is_private,
                   pinned_at, flat_shape,
                   model_id_override, thinking_level_override, tool_policy_json,
                   active_session_id, created_at, updated_at,
                   title, description, approval_mode, auto_approve_rules_json,
                   always_allow_json, tools_off_json,
                   playbooks_json, max_threads, flat_expression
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
            SELECT id, name, flat_color, role_summary, is_main, is_private,
                   pinned_at, flat_shape,
                   model_id_override, thinking_level_override, tool_policy_json,
                   active_session_id, created_at, updated_at,
                   title, description, approval_mode, auto_approve_rules_json,
                   always_allow_json, tools_off_json,
                   playbooks_json, max_threads, flat_expression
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

    /// A corrupt policy or unknown shape must not hide the Bot.
    /// Distinguish an empty roster from a failed read. Never use a failed
    /// fetch as permission to seed or replace the user's Main Bot.
    func isBotRosterEmpty() -> Bool? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM bots LIMIT 1", -1, &statement, nil) == SQLITE_OK else { return nil }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return false
        case SQLITE_DONE: return true
        default: return nil
        }
    }

    /// Recheck the roster on the store actor immediately before insertion,
    /// including after a concurrent restore or a second editor's save.
    func insertNewBot(_ bot: BotProfile) -> Bool {
        if bot.isMain {
            guard isBotRosterEmpty() == true else { return false }
        } else {
            guard getBot(bot.id) == nil else { return false }
        }
        return upsertBot(bot)
    }

    private func decodeBotRow(_ stmt: OpaquePointer?) -> BotProfile? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        // Same guard as listSessions / listFolders: a row with no primary key
        // cannot be opened, updated, or deleted by id.
        guard !id.isEmpty else { return nil }

        let toolPolicy: BotToolPolicy
        if let decoded = Self.decodeBotJSON(BotToolPolicy.self, from: Self.colText(stmt, 10)) {
            toolPolicy = decoded
        } else {
            logger.error("[Bots] tool_policy_json decode failed for bot \(id) — falling back to .default")
            toolPolicy = .default
        }
        let pinnedAt: Date? = sqlite3_column_type(stmt, 6) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)) : nil
        let rawApprovalMode = Self.colText(stmt, 16)
        let approvalMode: BotApprovalMode
        if let decoded = BotApprovalMode(rawValue: rawApprovalMode) {
            approvalMode = decoded
        } else {
            logger.error("[Bots] approval_mode decode failed for bot \(id) — falling back to .ask")
            approvalMode = .ask
        }
        let autoApproveRules = Self.decodeBotJSON(BotAutoApproveRules.self, from: Self.colText(stmt, 17)) ?? .default
        let alwaysAllow = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 18)) ?? []
        let toolsOff = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 19)) ?? []
        let playbooks = Self.decodeBotJSON([String].self, from: Self.colText(stmt, 20)) ?? []
        let maxThreads = sqlite3_column_type(stmt, 21) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 21)) : nil
        return BotProfile(
            id: id,
            name: Self.colText(stmt, 1),
            flatColor: Self.colTextOpt(stmt, 2),
            roleSummary: Self.colText(stmt, 3),
            isMain: sqlite3_column_int(stmt, 4) != 0,
            isPrivate: sqlite3_column_int(stmt, 5) != 0,
            pinnedAt: pinnedAt,
            flatShape: BotAvatarShape(rawValue: Self.colText(stmt, 7)) ?? .ghost,
            flatExpression: BotAvatarExpression(rawValue: Self.colText(stmt, 22)) ?? .curious,
            modelIdOverride: Self.colTextOpt(stmt, 8),
            thinkingLevelOverrideRaw: Self.colTextOpt(stmt, 9),
            toolPolicy: toolPolicy,
            activeSessionId: Self.colTextOpt(stmt, 11),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13)),
            approvalMode: approvalMode,
            autoApproveRules: autoApproveRules,
            alwaysAllow: alwaysAllow,
            toolsOff: toolsOff,
            title: Self.colText(stmt, 14),
            description: Self.colText(stmt, 15),
            playbooks: playbooks,
            maxThreads: maxThreads
        )
    }

    // MARK: - Bot profile writes

    /// Insert or replace one Bot. `created_at` is preserved on conflict: the
    /// profile's creation time is identity, not a field an update rewrites.
    @discardableResult
    func upsertBot(_ bot: BotProfile) -> Bool {
        let toolPolicyJSON = Self.encodeBotJSON(bot.toolPolicy)
            ?? "{\"shellEnabled\":true,\"browserEnabled\":true,\"memoryEnabled\":true,\"subAgentsEnabled\":true}"
        let sql = """
            INSERT INTO bots (
                id, name, flat_color, role_summary, is_main, is_private,
                pinned_at, flat_shape,
                model_id_override, thinking_level_override, tool_policy_json,
                active_session_id, created_at, updated_at,
                title, description, approval_mode, auto_approve_rules_json,
                always_allow_json, tools_off_json,
                playbooks_json, max_threads, flat_expression
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                flat_color = excluded.flat_color,
                role_summary = excluded.role_summary,
                is_main = excluded.is_main,
                is_private = excluded.is_private,
                pinned_at = excluded.pinned_at,
                flat_shape = excluded.flat_shape,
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
                playbooks_json = excluded.playbooks_json,
                max_threads = excluded.max_threads,
                flat_expression = excluded.flat_expression
            """
        var stmt: OpaquePointer?
        var succeeded = false
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: bot.id)
            bindText(stmt, index: 2, value: bot.name)
            bindOptionalText(stmt, index: 3, value: bot.flatColor)
            bindText(stmt, index: 4, value: bot.roleSummary)
            sqlite3_bind_int(stmt, 5, bot.isMain ? 1 : 0)
            sqlite3_bind_int(stmt, 6, bot.isPrivate ? 1 : 0)
            if let pinnedAt = bot.pinnedAt {
                sqlite3_bind_double(stmt, 7, pinnedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 7)
            }
            bindText(stmt, index: 8, value: bot.flatShape.rawValue)
            bindOptionalText(stmt, index: 9, value: bot.modelIdOverride)
            bindOptionalText(stmt, index: 10, value: bot.thinkingLevelOverrideRaw)
            bindText(stmt, index: 11, value: toolPolicyJSON)
            bindOptionalText(stmt, index: 12, value: bot.activeSessionId)
            sqlite3_bind_double(stmt, 13, bot.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 14, bot.updatedAt.timeIntervalSince1970)
            bindText(stmt, index: 15, value: bot.title)
            bindText(stmt, index: 16, value: bot.description)
            bindText(stmt, index: 17, value: bot.approvalMode.rawValue)
            bindText(stmt, index: 18, value: Self.encodeBotJSON(bot.autoApproveRules) ?? "{}")
            bindText(stmt, index: 19, value: Self.encodeBotJSON(bot.alwaysAllow) ?? "[]")
            bindText(stmt, index: 20, value: Self.encodeBotJSON(bot.toolsOff) ?? "[]")
            bindText(stmt, index: 21, value: Self.encodeBotJSON(bot.playbooks) ?? "[]")
            bindText(stmt, index: 23, value: bot.flatExpression.rawValue)
            if let maxThreads = bot.maxThreads {
                sqlite3_bind_int64(stmt, 22, Int64(maxThreads))
            } else {
                sqlite3_bind_null(stmt, 22)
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
    func createBotSegment(botId: String, modelId: String, title: String? = nil) -> ChatSession? {
        guard sqlite3_exec(db, "SAVEPOINT create_bot_segment", nil, nil, nil) == SQLITE_OK else { return nil }
        var committed = false
        defer {
            if !committed {
                exec("ROLLBACK TO create_bot_segment")
                exec("RELEASE create_bot_segment")
            }
        }
        guard let nextIndex = nextBotSegmentIndex(botId: botId),
              archiveOpenBotSegments(botId: botId) else { return nil }
        let newSession = createSession(
            modelId: modelId,
            title: title,
            source: "bot",
            botId: botId,
            segmentIndex: nextIndex,
            isArchivedSegment: false
        )
        guard getSession(newSession.id)?.botId == botId else { return nil }
        updateBotActiveSession(botId: botId, sessionId: newSession.id, updatedAt: newSession.updatedAt)
        guard getBot(botId)?.activeSessionId == newSession.id,
              sqlite3_exec(db, "RELEASE create_bot_segment", nil, nil, nil) == SQLITE_OK else { return nil }
        committed = true
        invalidateSessionListCache()
        return newSession
    }

    /// The session a Bot's next message should land in, creating Part 1 when
    /// the Bot has none. Repairs a dangling / archived `active_session_id`
    /// from the most recent non-archived segment before creating a new one.
    func ensureActiveSession(forBot botId: String, defaultModelId: String, title: String? = nil) -> ChatSession? {
        if let bot = getBot(botId),
           let activeId = bot.activeSessionId,
           let session = getSession(activeId), session.botId == botId, session.source == "bot",
           !session.isArchivedBotSegment {
            return session
        }
        if let open = listBotSegments(botId: botId).first(where: { $0.source == "bot" && !$0.isArchivedBotSegment }) {
            updateBotActiveSession(botId: botId, sessionId: open.id, updatedAt: open.updatedAt)
            return open
        }
        return createBotSegment(botId: botId, modelId: defaultModelId, title: title)
    }

    /// Only the sources used by the pre-Bot chat UI and its Shortcuts/Siri
    /// entry points qualify. Child, remote and other unowned sessions stay as-is.
    private static var legacyOrphanPredicate: String {
        """
        parent_session_id IS NULL AND remote_origin_device_id IS NULL
        AND (bot_id IS NULL OR bot_id = '')
        AND (source IS NULL OR source IN ('', 'legacy', 'siri', 'shortcut'))
        """
    }

    /// A failed query returns nil, so callers cannot mistake a DB error for
    /// permission to create a Main Bot. Import callers restrict this to rows
    /// actually written by that restore.
    func legacyOrphanSessionIDs(among candidates: Set<String>? = nil) -> [String]? {
        let sql = "SELECT id FROM sessions WHERE \(Self.legacyOrphanPredicate)"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        var ids: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let id = Self.colText(stmt, 0)
                if !id.isEmpty && (candidates?.contains(id) ?? true) { ids.append(id) }
            case SQLITE_DONE: return ids
            default: return nil
            }
        }
    }

    /// Find the existing Main Bot, or create one only while a qualifying
    /// legacy session still exists. The actor performs the check and insert
    /// without suspension. A partial restore may already contain other Bots.
    func ensureLegacyMainBot(_ candidate: BotProfile, sessionIDs: Set<String>) -> (bot: BotProfile, created: Bool)? {
        guard candidate.id == BotProfile.defaultMainId, candidate.isMain,
              let orphans = legacyOrphanSessionIDs(among: sessionIDs), !orphans.isEmpty else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT id FROM bots WHERE is_main = 1 OR id = ? ORDER BY is_main DESC LIMIT 1", -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: BotProfile.defaultMainId)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            guard let bot = getBot(Self.colText(stmt, 0)) else { return nil }
            return (bot, false)
        case SQLITE_DONE:
            guard upsertBot(candidate) else { return nil }
            return (candidate, true)
        default: return nil
        }
    }

    /// Preserve the existing entry point for callers while limiting adoption
    /// to verified legacy rows, optionally restricted to a restore's writes.
    @discardableResult
    func adoptOrphanSessionsIntoMainBot(mainBotId: String = BotProfile.defaultMainId,
                                       only candidates: Set<String>? = nil) -> Int {
        guard let ids = legacyOrphanSessionIDs(among: candidates) else { return 0 }
        return adoptLegacyOrphanSessions(ids, mainBotId: mainBotId)
    }

    /// Attach only the selected, still-legacy rows. The predicate is checked
    /// again at write time to preserve any ownership assigned in the meantime.
    @discardableResult
    func adoptLegacyOrphanSessions(_ ids: [String], mainBotId: String) -> Int {
        let sql = """
            UPDATE sessions
            SET bot_id = ?,
                is_archived_segment = 1,
                source = COALESCE(NULLIF(source, ''), 'legacy')
            WHERE id = ? AND \(Self.legacyOrphanPredicate)
            """
        var stmt: OpaquePointer?
        var changes: Int32 = 0
        defer { sqlite3_finalize(stmt) }
        guard getBot(mainBotId) != nil,
              sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: mainBotId)
            bindText(stmt, index: 2, value: id)
            if sqlite3_step(stmt) == SQLITE_DONE {
                let changed = sqlite3_changes(db)
                changes += changed
                if changed > 0 { markDirty(recordType: "Session", recordId: id) }
            }
        }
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
    private func nextBotSegmentIndex(botId: String) -> Int? {
        let sql = "SELECT COALESCE(MAX(segment_index), 0) FROM sessions WHERE bot_id = ? AND source = 'bot'"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: botId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let last = sqlite3_column_int64(stmt, 0)
        guard last < Int32.max else { return nil }
        return max(1, Int(last) + 1)
    }

    private func archiveOpenBotSegments(botId: String) -> Bool {
        let sql = "UPDATE sessions SET is_archived_segment = 1 WHERE bot_id = ? AND source = 'bot' AND is_archived_segment = 0"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: botId)
        return sqlite3_step(stmt) == SQLITE_DONE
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
