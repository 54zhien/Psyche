import Foundation
import SQLite3

extension ChatStore {
    /// A cursor uses the same timestamp and insertion order as the room's
    /// latest-page query. Missing cursors return nil, including deleted hits.
    func roomHistoryPage(roomId: String, containing id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .including, limit: limit)
    }

    func roomHistoryPage(roomId: String, before id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .before, limit: limit)
    }

    func roomHistoryPage(roomId: String, after id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .after, limit: limit)
    }

    private enum RoomHistoryDirection { case including, before, after }

    private func roomHistoryPage(roomId: String, cursor: String, direction: RoomHistoryDirection,
                                 limit: Int) -> [BotRoomMessage]? {
        // The existing reader also upgrades the attachments column on older databases.
        _ = listRoomMessages(roomId: roomId, limit: 1)
        var cursorStmt: OpaquePointer?
        defer { sqlite3_finalize(cursorStmt) }
        guard sqlite3_prepare_v2(db, "SELECT created_at, rowid FROM bot_room_messages WHERE room_id = ? AND id = ?", -1, &cursorStmt, nil) == SQLITE_OK else { return nil }
        bindText(cursorStmt, index: 1, value: roomId)
        bindText(cursorStmt, index: 2, value: cursor)
        guard sqlite3_step(cursorStmt) == SQLITE_ROW else { return nil }
        let date = sqlite3_column_double(cursorStmt, 0)
        let rowID = sqlite3_column_int64(cursorStmt, 1)
        let comparison: String
        switch direction {
        case .including: comparison = ">="
        case .before: comparison = "<"
        case .after: comparison = ">"
        }
        let order = direction == .before ? "DESC" : "ASC"
        let sql = """
            SELECT id, room_id, sender_kind, sender_id, sender_name, text,
                   mentioned_bot_ids_json, pass_index, created_at, attachments_json
            FROM bot_room_messages
            WHERE room_id = ? AND (created_at, rowid) \(comparison) (?, ?)
            ORDER BY created_at \(order), rowid \(order) LIMIT ?
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: roomId)
        sqlite3_bind_double(stmt, 2, date)
        sqlite3_bind_int64(stmt, 3, rowID)
        sqlite3_bind_int(stmt, 4, Int32(max(1, min(limit, 10_000))))
        func json<T: Decodable>(_ type: T.Type, _ column: Int32) -> T? {
            Self.colTextOpt(stmt, column).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
        }
        var messages: [BotRoomMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            messages.append(BotRoomMessage(
                id: Self.colText(stmt, 0), roomId: Self.colText(stmt, 1),
                senderKind: BotRoomMessageSenderKind(rawValue: Self.colText(stmt, 2)) ?? .system,
                senderId: Self.colText(stmt, 3), senderName: Self.colText(stmt, 4),
                text: Self.colText(stmt, 5), mentionedBotIds: json([String].self, 6) ?? [],
                passIndex: Int(sqlite3_column_int64(stmt, 7)),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                attachments: json([BotRoomAttachment].self, 9) ?? []
            ))
        }
        return direction == .before ? Array(messages.reversed()) : messages
    }
}
