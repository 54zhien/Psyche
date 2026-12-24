//
//  ChatStore+Rooms.swift
//  Psyche - Multi-Bot group room SQLite persistence (Agent/Bots)
//
//  SQLite CRUD & queries for `bot_rooms`, `bot_room_members`, and
//  `bot_room_messages` (extension on `ChatStore` living inside the
//  synchronized `Agent/Bots/` group).
//

import Foundation
import SQLite3
import os.log

private let logger = AppLogger(category: "ChatStore")

extension ChatStore {
    private static let roomSelectColumns = """
        id, name, topic, icon, default_responder_json, turns_per_member,
        holds_json, post_budget_json, pinned_at, created_at, updated_at,
        room_settings_json
        """

    /// Adds the nullable advanced-settings column to pre-existing databases.
    /// Old rows keep NULL and decode with model defaults.
    private func ensureRoomSettingsColumn() {
        var infoStmt: OpaquePointer?
        var hasColumn = false
        if sqlite3_prepare_v2(db, "PRAGMA table_info(bot_rooms)", -1, &infoStmt, nil) == SQLITE_OK {
            while sqlite3_step(infoStmt) == SQLITE_ROW {
                if Self.colText(infoStmt, 1) == "room_settings_json" {
                    hasColumn = true
                    break
                }
            }
        }
        sqlite3_finalize(infoStmt)
        guard !hasColumn else { return }
        let alter = "ALTER TABLE bot_rooms ADD COLUMN room_settings_json TEXT"
        if sqlite3_exec(db, alter, nil, nil, nil) != SQLITE_OK {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Rooms] room_settings_json migration failed: \(err)")
        }
    }

    private static let roomMessageSelectColumns = """
        id, room_id, sender_kind, sender_id, sender_name, text,
        mentioned_bot_ids_json, pass_index, created_at, attachments_json
        """

    /// Adds the attachments column to pre-existing databases. Old rows keep the
    /// `'[]'` default and decode with an empty attachment list.
    private func ensureRoomMessageAttachmentsColumn() {
        var infoStmt: OpaquePointer?
        var hasColumn = false
        if sqlite3_prepare_v2(db, "PRAGMA table_info(bot_room_messages)", -1, &infoStmt, nil) == SQLITE_OK {
            while sqlite3_step(infoStmt) == SQLITE_ROW {
                if Self.colText(infoStmt, 1) == "attachments_json" {
                    hasColumn = true
                    break
                }
            }
        }
        sqlite3_finalize(infoStmt)
        guard !hasColumn else { return }
        let alter = "ALTER TABLE bot_room_messages ADD COLUMN attachments_json TEXT NOT NULL DEFAULT '[]'"
        if sqlite3_exec(db, alter, nil, nil, nil) != SQLITE_OK {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Rooms] attachments_json migration failed: \(err)")
        }
    }

    // MARK: - Room Reads

    func listRooms() -> [BotRoom] {
        ensureRoomSettingsColumn()
        let sql = """
            SELECT \(Self.roomSelectColumns)
            FROM bot_rooms
            ORDER BY (pinned_at IS NOT NULL) DESC, pinned_at DESC, updated_at DESC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Rooms] listRooms prepare failed: \(err)")
            sqlite3_finalize(stmt)
            return []
        }

        var rawRooms: [BotRoom] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let room = decodeRoomRow(stmt, memberBotIds: []) {
                rawRooms.append(room)
            }
        }
        sqlite3_finalize(stmt)

        guard !rawRooms.isEmpty else { return [] }
        let membersByRoom = allRoomMembersByRoomId()
        let work = Dictionary(grouping: roomDeliveries(), by: \.roomId)
        return rawRooms.map { room in
            var hydrated = room
            hydrated.deliveries = work[room.id] ?? []
            hydrated.memberBotIds = membersByRoom[room.id] ?? []
            return hydrated
        }
    }

    func getRoom(_ id: String) -> BotRoom? {
        ensureRoomSettingsColumn()
        let sql = """
            SELECT \(Self.roomSelectColumns)
            FROM bot_rooms
            WHERE id = ?
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return nil
        }
        bindText(stmt, index: 1, value: id)

        var decoded: BotRoom?
        if sqlite3_step(stmt) == SQLITE_ROW {
            decoded = decodeRoomRow(stmt, memberBotIds: [])
        }
        sqlite3_finalize(stmt)

        guard var room = decoded else { return nil }
        room.deliveries = roomDeliveries(roomId: id)
        room.memberBotIds = listRoomMemberIds(roomId: room.id)
        return room
    }

    // MARK: - Room Writes

    /// The room and its complete roster are one write. Recheck membership
    /// inside the transaction because a Bot can become private or disappear
    /// while a picker or a background turn still holds its previous profile.
    @discardableResult
    func upsertRoom(_ room: BotRoom) -> Bool {
        guard let db, !room.memberBotIds.isEmpty,
              let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder),
              let holdsJSON = Self.encodeRoomJSON(room.holds),
              let postBudgetJSON = Self.encodeRoomJSON(room.postBudget),
              let settingsJSON = Self.encodeRoomJSON(BotRoomSettingsPayload(room: room)) else { return false }
        ensureRoomSettingsColumn()
        let sanitizedTurns = BotRoomEngine.sanitizedTurnsPerMember(room.turnsPerMember)

        guard sqlite3_exec(db, "SAVEPOINT upsert_bot_room", nil, nil, nil) == SQLITE_OK else {
            logger.error("[Rooms] Could not start room write: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        var stmt: OpaquePointer?
        var delete: OpaquePointer?
        var member: OpaquePointer?
        var committed = false
        var memberUnavailable = false
        defer {
            // Finalization can clear SQLite's diagnostic for the failed step.
            let error = committed ? nil : String(cString: sqlite3_errmsg(db))
            sqlite3_finalize(member)
            sqlite3_finalize(delete)
            sqlite3_finalize(stmt)
            if let error {
                sqlite3_exec(db, "ROLLBACK TO upsert_bot_room", nil, nil, nil)
                sqlite3_exec(db, "RELEASE upsert_bot_room", nil, nil, nil)
                let reason = memberUnavailable ? "member is missing or private" : error
                logger.error("[Rooms] Could not save room or roster \(room.id): \(reason)")
            }
        }

        let upsertSQL = """
            INSERT INTO bot_rooms (
                \(Self.roomSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                topic = excluded.topic,
                icon = excluded.icon,
                default_responder_json = excluded.default_responder_json,
                turns_per_member = excluded.turns_per_member,
                holds_json = excluded.holds_json,
                post_budget_json = excluded.post_budget_json,
                pinned_at = excluded.pinned_at,
                updated_at = excluded.updated_at,
                room_settings_json = excluded.room_settings_json
            """

        guard sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: room.id)
        bindText(stmt, index: 2, value: room.name)
        bindText(stmt, index: 3, value: room.topic)
        bindText(stmt, index: 4, value: room.icon)
        bindText(stmt, index: 5, value: defaultResponderJSON)
        sqlite3_bind_int(stmt, 6, Int32(sanitizedTurns))
        bindText(stmt, index: 7, value: holdsJSON)
        bindText(stmt, index: 8, value: postBudgetJSON)
        bindOptionalRoomDouble(stmt, index: 9, value: room.pinnedAt?.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 10, room.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 11, room.updatedAt.timeIntervalSince1970)
        bindText(stmt, index: 12, value: settingsJSON)
        guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return false }

        let clearSQL = "DELETE FROM bot_room_members WHERE room_id = ?"
        guard sqlite3_prepare_v2(db, clearSQL, -1, &delete, nil) == SQLITE_OK else { return false }
        bindText(delete, index: 1, value: room.id)
        guard sqlite3_step(delete) == SQLITE_DONE else { return false }

        let insertMemberSQL = """
            INSERT INTO bot_room_members (room_id, bot_id, sort_order, joined_at)
            SELECT ?1, id, ?3, ?4 FROM bots WHERE id = ?2 AND is_private = 0
            """
        guard sqlite3_prepare_v2(db, insertMemberSQL, -1, &member, nil) == SQLITE_OK else { return false }
        bindText(member, index: 1, value: room.id)
        sqlite3_bind_double(member, 4, room.updatedAt.timeIntervalSince1970)
        for (index, botId) in room.memberBotIds.enumerated() {
            bindText(member, index: 2, value: botId)
            sqlite3_bind_int64(member, 3, Int64(index))
            guard sqlite3_step(member) == SQLITE_DONE else { return false }
            guard sqlite3_changes(db) == 1 else {
                memberUnavailable = true
                return false
            }
            guard sqlite3_reset(member) == SQLITE_OK else { return false }
        }
        guard roomWrite("""
            DELETE FROM bot_room_deliveries WHERE room_id = ?1 AND bot_id NOT IN
                (SELECT bot_id FROM bot_room_members WHERE room_id = ?1)
            """, [room.id]) else { return false }
        committed = sqlite3_exec(db, "RELEASE upsert_bot_room", nil, nil, nil) == SQLITE_OK
        return committed
    }

    @discardableResult
    func deleteRoom(_ id: String) -> Bool {
        guard getRoom(id) != nil else { return false }
        let workers = allSessionIds().filter { sid in
            guard sid.hasPrefix("room-\(id)-"), let session = getSession(sid),
                  session.source == "room", let bot = session.botId else { return false }
            return BotRoom.roomId(sessionId: sid, botId: bot) == id
        }
        guard roomTransaction({
            roomWrite("DELETE FROM bot_room_messages WHERE room_id = ?", [id])
                && roomWrite("DELETE FROM bot_room_members WHERE room_id = ?", [id])
                && roomWrite("DELETE FROM bot_rooms WHERE id = ?", [id], changed: true)
        }) else { return false }
        // File cleanup is irreversible. Only run the session deletion funnel after commit.
        for sid in workers where !sid.contains("/") && !sid.contains("\\") {
            deleteSession(sid)
        }
        BotRoomAttachmentStorage.removeRoomDirectory(forRoomId: id)
        return true
    }

    /// Evicts `botId` from every room's member roster, holds, and default
    /// responder pointer (called when a Bot is deleted or marked Private).
    func removeBotFromAllRooms(_ botId: String) {
        exec("SAVEPOINT remove_bot_from_rooms")

        var affectedRoomIds: [String] = []
        var qStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT room_id FROM bot_room_members WHERE bot_id = ?",
            -1, &qStmt, nil
        ) == SQLITE_OK {
            bindText(qStmt, index: 1, value: botId)
            while sqlite3_step(qStmt) == SQLITE_ROW {
                let rid = Self.colText(qStmt, 0)
                if !rid.isEmpty { affectedRoomIds.append(rid) }
            }
        }
        sqlite3_finalize(qStmt)

        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "DELETE FROM bot_room_members WHERE bot_id = ?",
            -1, &delStmt, nil
        ) == SQLITE_OK {
            bindText(delStmt, index: 1, value: botId)
            sqlite3_step(delStmt)
        }
        sqlite3_finalize(delStmt)

        for roomId in affectedRoomIds {
            stampRoomEdit(roomId)
            guard var room = getRoom(roomId) else { continue }
            var changed = false
            if room.holds.removeValue(forKey: botId) != nil {
                changed = true
            }
            switch room.defaultResponder {
            case .member(let id) where id == botId,
                 .auto(let id?) where id == botId:
                room.defaultResponder = .auto(fallbackBotId: nil)
                changed = true
            default:
                break
            }
            if room.steerAddressee == botId {
                room.steerAddressee = nil
                changed = true
            }
            if room.turnLevel != nil || room.turnBudget != nil {
                room.turnLevel = nil
                room.turnBudget = nil
                changed = true
            }
            if room.threadClosedByBotId == botId {
                room.threadClosedByBotId = nil
                room.threadClosedByName = nil
                changed = true
            }
            if var pointed = room.pointed, pointed.blocks.removeValue(forKey: botId) != nil {
                room.pointed = pointed.isEmpty ? nil : pointed
                changed = true
            }
            if changed {
                room.updatedAt = Date()
                let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder) ?? "{\"auto\":{}}"
                let holdsJSON = Self.encodeRoomJSON(room.holds) ?? "{}"
                let settingsJSON = Self.encodeRoomJSON(BotRoomSettingsPayload(room: room)) ?? "{}"
                var uStmt: OpaquePointer?
                if sqlite3_prepare_v2(
                    db,
                    "UPDATE bot_rooms SET default_responder_json = ?, holds_json = ?, room_settings_json = ?, updated_at = ? WHERE id = ?",
                    -1, &uStmt, nil
                ) == SQLITE_OK {
                    bindText(uStmt, index: 1, value: defaultResponderJSON)
                    bindText(uStmt, index: 2, value: holdsJSON)
                    bindText(uStmt, index: 3, value: settingsJSON)
                    sqlite3_bind_double(uStmt, 4, room.updatedAt.timeIntervalSince1970)
                    bindText(uStmt, index: 5, value: room.id)
                    sqlite3_step(uStmt)
                }
                sqlite3_finalize(uStmt)
            }
        }

        _ = roomWrite("DELETE FROM bot_room_deliveries WHERE bot_id = ?", [botId])
        exec("RELEASE remove_bot_from_rooms")
    }

    // MARK: - Room Messages

    @discardableResult
    func appendRoomMessage(_ message: BotRoomMessage, pending: [String] = [],
                           allowMainPost: Bool = false) -> Bool {
        guard !Task.isCancelled, let room = getRoom(message.roomId) else { return false }
        if message.senderKind == .bot {
            guard let bot = getBot(message.senderId), !bot.isPrivate,
                  room.memberBotIds.contains(bot.id) || (allowMainPost && bot.isMain) else { return false }
        }
        let targets = Set(pending)
        guard targets.isSubset(of: room.memberBotIds) else { return false }
        return roomTransaction {
            guard insertRoomHistory(message) else { return false }
            for botId in targets {
                guard let bot = getBot(botId), !bot.isPrivate, room.holds[botId] == nil,
                      roomWrite("""
                        INSERT INTO bot_room_deliveries (message_id,bot_id,room_id,state,created_at)
                        VALUES (?,?,?,'queued',?)
                        """, [message.id, botId, room.id, String(message.createdAt.timeIntervalSince1970)])
                else { return false }
            }
            return true
        }
    }

    /// Counts references without loading message text or opening attachment files.
    func roomBackupInventory() -> (rooms: Int, attachments: Int)? {
        ensureRoomMessageAttachmentsColumn()
        let sql = """
            SELECT (SELECT count(*) FROM bot_rooms),
                   coalesce(sum(json_array_length(m.attachments_json)), 0)
            FROM bot_room_messages m JOIN bot_rooms r ON r.id = m.room_id
            WHERE m.attachments_json != '[]'
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (Int(sqlite3_column_int64(stmt, 0)), Int(sqlite3_column_int64(stmt, 1)))
    }

    func insertRoomHistory(_ message: BotRoomMessage) -> Bool {
        ensureRoomMessageAttachmentsColumn()
        guard !message.id.isEmpty, let mentionedJSON = Self.encodeRoomJSON(message.mentionedBotIds),
              let attachmentsJSON = Self.encodeRoomJSON(message.attachments) else { return false }
        let ts = message.createdAt.timeIntervalSince1970

        let insertSQL = """
            INSERT INTO bot_room_messages (
                \(Self.roomMessageSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
        do {
            bindText(stmt, index: 1, value: message.id)
            bindText(stmt, index: 2, value: message.roomId)
            bindText(stmt, index: 3, value: message.senderKind.rawValue)
            bindText(stmt, index: 4, value: message.senderId)
            bindText(stmt, index: 5, value: message.senderName)
            bindText(stmt, index: 6, value: message.text)
            bindText(stmt, index: 7, value: mentionedJSON)
            sqlite3_bind_int64(stmt, 8, Int64(message.passIndex))
            sqlite3_bind_double(stmt, 9, ts)
            bindText(stmt, index: 10, value: attachmentsJSON)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        }
        return roomWrite("UPDATE bot_rooms SET updated_at = MAX(updated_at, CAST(? AS REAL)) WHERE id = ?",
                         [String(ts), message.roomId], changed: true)
    }

    func roomTrigger(roomId: String, messageId: String) -> BotRoomMessage? {
        let sql = "SELECT \(Self.roomMessageSelectColumns) FROM bot_room_messages WHERE room_id = ? AND id = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: roomId)
        bindText(stmt, index: 2, value: messageId)
        return sqlite3_step(stmt) == SQLITE_ROW ? decodeRoomMessageRow(stmt) : nil
    }

    func latestRoomPreviews() -> [String: String] {
        let sql = """
            SELECT r.id, m.sender_name, m.text
            FROM bot_rooms AS r
            JOIN bot_room_messages AS m ON m.rowid = (
                SELECT last.rowid FROM bot_room_messages AS last
                WHERE last.room_id = r.id
                ORDER BY last.created_at DESC, last.rowid DESC LIMIT 1
            )
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let text = Self.colText(statement, 2).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let sender = Self.colText(statement, 1)
            let preview = String(text.prefix(256))
            result[Self.colText(statement, 0)] = sender.isEmpty ? preview : "\(sender): \(preview)"
        }
        return result
    }

    /// Returns oldest-first of the newest `limit` messages in `roomId`.
    func listRoomMessages(roomId: String, limit: Int = 100) -> [BotRoomMessage] {
        ensureRoomMessageAttachmentsColumn()
        let clampedLimit = min(Int(Int32.max), max(1, limit))
        let sql = """
            SELECT \(Self.roomMessageSelectColumns)
            FROM (
                SELECT \(Self.roomMessageSelectColumns), rowid AS _rid
                FROM bot_room_messages
                WHERE room_id = ?
                ORDER BY created_at DESC, _rid DESC
                LIMIT ?
            )
            ORDER BY created_at ASC, _rid ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: roomId)
        sqlite3_bind_int(stmt, 2, Int32(clampedLimit))

        var messages: [BotRoomMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let msg = decodeRoomMessageRow(stmt) {
                messages.append(msg)
            }
        }
        return messages
    }

    func lastHumanMessageTimestamp(roomId: String) -> TimeInterval? {
        let sql = """
            SELECT created_at
            FROM bot_room_messages
            WHERE room_id = ? AND sender_kind = 'person'
            ORDER BY created_at DESC, rowid DESC
            LIMIT 1
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: roomId)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(stmt, 0)
    }

    // MARK: - Room Execution Session

    /// Ensures a dedicated per-(room, bot) execution session (`source = "room"`)
    /// so each Bot keeps its own continuous context inside `roomId` without
    /// colliding with other room members or overwriting its Main thread.
    @discardableResult
    func ensureBotRoomSession(
        botId: String,
        roomId: String,
        roomName: String,
        modelId: String
    ) -> ChatSession {
        let sessionId = BotRoom.sessionId(roomId: roomId, botId: botId)
        if let existing = getSession(sessionId) {
            return existing
        }

        invalidateSessionListCache()
        let now = Date()
        let title = roomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Room"
            : "Room: \(roomName)"
        var session = ChatSession(
            id: sessionId,
            title: title,
            category: nil,
            modelId: modelId,
            createdAt: now,
            updatedAt: now,
            source: "room"
        )
        session.botId = botId
        session.segmentIndex = 1
        session.isArchivedSegment = false

        let globalMemoryEnabled = (UserDefaults.standard.object(forKey: "memory.global.enabled") as? Bool) ?? true
        let sql = """
            INSERT OR IGNORE INTO sessions (
                id, title, model_id, created_at, updated_at, source,
                memory_enabled, parent_session_id, parent_tool_use_id,
                bot_id, segment_index, is_archived_segment
            ) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, 1, 0)
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: session.id)
            bindOptionalText(stmt, index: 2, value: session.title)
            bindText(stmt, index: 3, value: session.modelId)
            sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
            bindOptionalText(stmt, index: 6, value: "room")
            sqlite3_bind_int(stmt, 7, globalMemoryEnabled ? 1 : 0)
            bindText(stmt, index: 8, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        return getSession(sessionId) ?? session
    }

    // MARK: - Private Helpers

    private func allRoomMembersByRoomId() -> [String: [String]] {
        let sql = "SELECT room_id, bot_id FROM bot_room_members ORDER BY sort_order ASC, joined_at ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return [:]
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [String]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let roomId = Self.colText(stmt, 0)
            let botId = Self.colText(stmt, 1)
            guard !roomId.isEmpty, !botId.isEmpty else { continue }
            map[roomId, default: []].append(botId)
        }
        return map
    }

    private func listRoomMemberIds(roomId: String) -> [String] {
        let sql = "SELECT bot_id FROM bot_room_members WHERE room_id = ? ORDER BY sort_order ASC, joined_at ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: roomId)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = Self.colText(stmt, 0)
            if !id.isEmpty { ids.append(id) }
        }
        return ids
    }

    private func decodeRoomRow(_ stmt: OpaquePointer?, memberBotIds: [String]) -> BotRoom? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        guard !id.isEmpty else { return nil }

        let defaultResponder = Self.decodeRoomJSON(
            BotRoomDefaultResponder.self,
            from: Self.colText(stmt, 4)
        ) ?? .auto(fallbackBotId: nil)
        let turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(Int(sqlite3_column_int64(stmt, 5)))
        let holds = Self.decodeRoomJSON(
            [String: BotRoomHold].self,
            from: Self.colText(stmt, 6)
        ) ?? [:]
        let postBudget = Self.decodeRoomJSON(
            BotRoomPostBudget.self,
            from: Self.colText(stmt, 7)
        ) ?? .empty
        let pinnedAt: Date? = sqlite3_column_type(stmt, 8) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
            : nil
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))

        var room = BotRoom(
            id: id,
            name: Self.colText(stmt, 1),
            topic: Self.colText(stmt, 2),
            icon: Self.colText(stmt, 3),
            memberBotIds: memberBotIds,
            defaultResponder: defaultResponder,
            turnsPerMember: turnsPerMember,
            holds: holds,
            postBudget: postBudget,
            pinnedAt: pinnedAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        let settingsJSON = Self.colText(stmt, 11)
        if !settingsJSON.isEmpty,
           let payload = Self.decodeRoomJSON(BotRoomSettingsPayload.self, from: settingsJSON) {
            payload.applying(to: &room)
        }
        return room
    }

    private func decodeRoomMessageRow(_ stmt: OpaquePointer?) -> BotRoomMessage? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        guard !id.isEmpty else { return nil }
        let senderKind = BotRoomMessageSenderKind(rawValue: Self.colText(stmt, 2)) ?? .system
        let mentionedBotIds = Self.decodeRoomJSON(
            [String].self,
            from: Self.colText(stmt, 6)
        ) ?? []
        let attachments = Self.decodeRoomJSON(
            [BotRoomAttachment].self,
            from: Self.colText(stmt, 9)
        ) ?? []

        return BotRoomMessage(
            id: id,
            roomId: Self.colText(stmt, 1),
            senderKind: senderKind,
            senderId: Self.colText(stmt, 3),
            senderName: Self.colText(stmt, 4),
            text: Self.colText(stmt, 5),
            mentionedBotIds: mentionedBotIds,
            passIndex: Int(sqlite3_column_int64(stmt, 7)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
            attachments: attachments
        )
    }

    private func bindOptionalRoomDouble(_ stmt: OpaquePointer?, index: Int32, value: TimeInterval?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func decodeRoomJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeRoomJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
