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
        holds_json, post_budget_json, pinned_at, created_at, updated_at
        """

    private static let roomMessageSelectColumns = """
        id, room_id, sender_kind, sender_id, sender_name, text,
        mentioned_bot_ids_json, pass_index, created_at
        """

    // MARK: - Room Reads

    func listRooms() -> [BotRoom] {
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
        return rawRooms.map { room in
            var hydrated = room
            hydrated.memberBotIds = membersByRoom[room.id] ?? []
            return hydrated
        }
    }

    func getRoom(_ id: String) -> BotRoom? {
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
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)

        var decoded: BotRoom?
        if sqlite3_step(stmt) == SQLITE_ROW {
            decoded = decodeRoomRow(stmt, memberBotIds: [])
        }
        sqlite3_finalize(stmt)

        guard var room = decoded else { return nil }
        room.memberBotIds = listRoomMemberIds(roomId: room.id)
        return room
    }

    // MARK: - Room Writes

    func upsertRoom(_ room: BotRoom) {
        let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder)
            ?? "{\"auto\":{}}"
        let holdsJSON = Self.encodeRoomJSON(room.holds) ?? "{}"
        let postBudgetJSON = Self.encodeRoomJSON(room.postBudget) ?? "{\"posts\":[]}"
        let sanitizedTurns = BotRoomEngine.sanitizedTurnsPerMember(room.turnsPerMember)

        exec("SAVEPOINT upsert_bot_room")

        let upsertSQL = """
            INSERT INTO bot_rooms (
                \(Self.roomSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                topic = excluded.topic,
                icon = excluded.icon,
                default_responder_json = excluded.default_responder_json,
                turns_per_member = excluded.turns_per_member,
                holds_json = excluded.holds_json,
                post_budget_json = excluded.post_budget_json,
                pinned_at = excluded.pinned_at,
                updated_at = excluded.updated_at
            """

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (room.id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (room.name as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 3, (room.topic as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 4, (room.icon as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 5, (defaultResponderJSON as NSString).utf8String, -1, nil)
            sqlite3_bind_int(stmt, 6, Int32(sanitizedTurns))
            sqlite3_bind_text(stmt, 7, (holdsJSON as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 8, (postBudgetJSON as NSString).utf8String, -1, nil)
            bindOptionalRoomDouble(stmt, index: 9, value: room.pinnedAt?.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 10, room.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 11, room.updatedAt.timeIntervalSince1970)
            if sqlite3_step(stmt) != SQLITE_DONE {
                let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                logger.error("[Rooms] upsertRoom step failed for \(room.id): \(err)")
            }
        } else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Rooms] upsertRoom prepare failed: \(err)")
        }
        sqlite3_finalize(stmt)

        // Replace member roster atomically within the same savepoint.
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM bot_room_members WHERE room_id = ?", -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, (room.id as NSString).utf8String, -1, nil)
            sqlite3_step(delStmt)
        }
        sqlite3_finalize(delStmt)

        let joinedAt = room.updatedAt.timeIntervalSince1970
        let insertMemberSQL = """
            INSERT OR IGNORE INTO bot_room_members (room_id, bot_id, sort_order, joined_at)
            VALUES (?, ?, ?, ?)
            """
        var seenMembers = Set<String>()
        var sortOrder = 0
        for botId in room.memberBotIds where seenMembers.insert(botId).inserted {
            var mStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insertMemberSQL, -1, &mStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(mStmt, 1, (room.id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(mStmt, 2, (botId as NSString).utf8String, -1, nil)
                sqlite3_bind_int(mStmt, 3, Int32(sortOrder))
                sqlite3_bind_double(mStmt, 4, joinedAt)
                sqlite3_step(mStmt)
            }
            sqlite3_finalize(mStmt)
            sortOrder += 1
        }

        exec("RELEASE upsert_bot_room")
    }

    func deleteRoom(_ id: String) {
        exec("SAVEPOINT delete_bot_room")
        for sql in [
            "DELETE FROM bot_room_messages WHERE room_id = ?",
            "DELETE FROM bot_room_members WHERE room_id = ?",
            "DELETE FROM bot_rooms WHERE id = ?",
        ] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        exec("RELEASE delete_bot_room")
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
            sqlite3_bind_text(qStmt, 1, (botId as NSString).utf8String, -1, nil)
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
            sqlite3_bind_text(delStmt, 1, (botId as NSString).utf8String, -1, nil)
            sqlite3_step(delStmt)
        }
        sqlite3_finalize(delStmt)

        for roomId in affectedRoomIds {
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
            if changed {
                room.updatedAt = Date()
                let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder) ?? "{\"auto\":{}}"
                let holdsJSON = Self.encodeRoomJSON(room.holds) ?? "{}"
                var uStmt: OpaquePointer?
                if sqlite3_prepare_v2(
                    db,
                    "UPDATE bot_rooms SET default_responder_json = ?, holds_json = ?, updated_at = ? WHERE id = ?",
                    -1, &uStmt, nil
                ) == SQLITE_OK {
                    sqlite3_bind_text(uStmt, 1, (defaultResponderJSON as NSString).utf8String, -1, nil)
                    sqlite3_bind_text(uStmt, 2, (holdsJSON as NSString).utf8String, -1, nil)
                    sqlite3_bind_double(uStmt, 3, room.updatedAt.timeIntervalSince1970)
                    sqlite3_bind_text(uStmt, 4, (room.id as NSString).utf8String, -1, nil)
                    sqlite3_step(uStmt)
                }
                sqlite3_finalize(uStmt)
            }
        }

        exec("RELEASE remove_bot_from_rooms")
    }

    // MARK: - Room Messages

    func appendRoomMessage(_ message: BotRoomMessage) {
        let mentionedJSON = Self.encodeRoomJSON(message.mentionedBotIds) ?? "[]"
        let ts = message.createdAt.timeIntervalSince1970

        exec("SAVEPOINT append_bot_room_message")

        let insertSQL = """
            INSERT OR REPLACE INTO bot_room_messages (
                \(Self.roomMessageSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (message.id as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (message.roomId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 3, (message.senderKind.rawValue as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 4, (message.senderId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 5, (message.senderName as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 6, (message.text as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 7, (mentionedJSON as NSString).utf8String, -1, nil)
            sqlite3_bind_int(stmt, 8, Int32(message.passIndex))
            sqlite3_bind_double(stmt, 9, ts)
            if sqlite3_step(stmt) != SQLITE_DONE {
                let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                logger.error("[Rooms] appendRoomMessage step failed for \(message.id): \(err)")
            }
        }
        sqlite3_finalize(stmt)

        var touchStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "UPDATE bot_rooms SET updated_at = MAX(updated_at, ?) WHERE id = ?",
            -1, &touchStmt, nil
        ) == SQLITE_OK {
            sqlite3_bind_double(touchStmt, 1, ts)
            sqlite3_bind_text(touchStmt, 2, (message.roomId as NSString).utf8String, -1, nil)
            sqlite3_step(touchStmt)
        }
        sqlite3_finalize(touchStmt)

        exec("RELEASE append_bot_room_message")
    }

    /// Returns oldest-first of the newest `limit` messages in `roomId`.
    func listRoomMessages(roomId: String, limit: Int = 100) -> [BotRoomMessage] {
        let clampedLimit = max(1, limit)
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
        sqlite3_bind_text(stmt, 1, (roomId as NSString).utf8String, -1, nil)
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
        sqlite3_bind_text(stmt, 1, (roomId as NSString).utf8String, -1, nil)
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
        let sessionId = "room-\(roomId)-\(botId)"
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
            sqlite3_bind_text(stmt, 1, (session.id as NSString).utf8String, -1, nil)
            bindOptionalText(stmt, index: 2, value: session.title)
            sqlite3_bind_text(stmt, 3, (session.modelId as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
            bindOptionalText(stmt, index: 6, value: "room")
            sqlite3_bind_int(stmt, 7, globalMemoryEnabled ? 1 : 0)
            sqlite3_bind_text(stmt, 8, (botId as NSString).utf8String, -1, nil)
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
        sqlite3_bind_text(stmt, 1, (roomId as NSString).utf8String, -1, nil)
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

        return BotRoom(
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

        return BotRoomMessage(
            id: id,
            roomId: Self.colText(stmt, 1),
            senderKind: senderKind,
            senderId: Self.colText(stmt, 3),
            senderName: Self.colText(stmt, 4),
            text: Self.colText(stmt, 5),
            mentionedBotIds: mentionedBotIds,
            passIndex: Int(sqlite3_column_int64(stmt, 7)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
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
