import Foundation
import SQLite3

extension ChatStore {
    func roomTransaction(_ body: () -> Bool) -> Bool {
        guard let db, sqlite3_exec(db, "SAVEPOINT room_change", nil, nil, nil) == SQLITE_OK else { return false }
        if body(), sqlite3_exec(db, "RELEASE room_change", nil, nil, nil) == SQLITE_OK { return true }
        sqlite3_exec(db, "ROLLBACK TO room_change", nil, nil, nil)
        sqlite3_exec(db, "RELEASE room_change", nil, nil, nil)
        return false
    }

    @discardableResult
    func roomWrite(_ sql: String, _ values: [String], changed: Bool = false) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        for (i, value) in values.enumerated() {
            bindText(stmt, index: Int32(i + 1), value: value)
        }
        return sqlite3_step(stmt) == SQLITE_DONE && (!changed || sqlite3_changes(db) == 1)
    }

    func roomDeliveries(roomId: String? = nil) -> [RoomDelivery] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT message_id, bot_id, room_id, state, note, created_at
            FROM bot_room_deliveries WHERE ?1 IS NULL OR room_id = ?1 ORDER BY created_at, rowid
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        if let roomId { bindText(stmt, index: 1, value: roomId) }
        var result: [RoomDelivery] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let state = RoomDelivery.State(rawValue: Self.colText(stmt, 3)) else { continue }
            result.append(RoomDelivery(messageId: Self.colText(stmt, 0), botId: Self.colText(stmt, 1),
                roomId: Self.colText(stmt, 2), state: state, note: Self.colText(stmt, 4),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))))
        }
        return result
    }

    // Only at process startup. A running task may already have caused side effects.
    func recoverRoomDeliveries() {
        roomWrite("""
            UPDATE bot_room_deliveries SET state = CASE state
                WHEN 'queued' THEN 'unstarted' ELSE 'interrupted' END
            WHERE state IN ('queued','running')
            """, [])
    }

    func canRunRoomTurn(roomId: String, botId: String) -> Bool {
        guard let room = getRoom(roomId), !room.threadClosed, room.holds[botId] == nil,
              room.memberBotIds.contains(botId), let bot = getBot(botId), !bot.isPrivate else { return false }
        return true
    }

    // Roster check and session creation must share a single actor turn.
    func liveRoomSession(botId: String, roomId: String, roomName: String, modelId: String) -> ChatSession? {
        guard !Task.isCancelled, canRunRoomTurn(roomId: roomId, botId: botId) else { return nil }
        let worker = ensureBotRoomSession(botId: botId, roomId: roomId, roomName: roomName, modelId: modelId)
        guard let stored = getSession(worker.id), stored.source == "room", stored.botId == botId else { return nil }
        return stored
    }

    func recordLiveRoomActivity(roomId: String, entry: BotRoomActivityEntry) -> BotRoom? {
        guard var current = getRoom(roomId), current.memberBotIds.contains(entry.botId) else { return nil }
        current.recordActivity(entry)
        return upsertRoom(current) ? current : nil
    }

    func claimRoomDelivery(messageId: String, botId: String) -> Bool {
        roomWrite("""
            UPDATE bot_room_deliveries SET state = 'running'
            WHERE message_id = ? AND bot_id = ? AND state = 'queued'
            """, [messageId, botId], changed: true)
    }

    func retryRoomDelivery(_ item: RoomDelivery) -> BotRoomMessage? {
        guard item.needsAttention, canRunRoomTurn(roomId: item.roomId, botId: item.botId),
              let message = roomTrigger(roomId: item.roomId, messageId: item.messageId),
              roomWrite("""
                UPDATE bot_room_deliveries SET state = 'queued', note = ''
                WHERE message_id = ? AND bot_id = ? AND room_id = ? AND state = ?
                """, [item.messageId, item.botId, item.roomId, item.state.rawValue], changed: true)
        else { return nil }
        return message
    }

    func finishRoomDelivery(messageId: String, botId: String, failure: String? = nil) {
        if let failure {
            roomWrite("""
                UPDATE bot_room_deliveries SET state = 'failed', note = ?
                WHERE message_id = ? AND bot_id = ? AND state IN ('running','queued')
                """, [failure, messageId, botId])
        } else {
            roomWrite("DELETE FROM bot_room_deliveries WHERE message_id = ? AND bot_id = ?", [messageId, botId])
        }
    }

    func dismissRoomDelivery(_ item: RoomDelivery) {
        guard item.needsAttention else { return }
        roomWrite("DELETE FROM bot_room_deliveries WHERE message_id = ? AND bot_id = ? AND state = ?",
                  [item.messageId, item.botId, item.state.rawValue])
    }

    func cancelRoomDeliveries(roomId: String, before: Date) {
        roomWrite("""
            DELETE FROM bot_room_deliveries WHERE room_id = ? AND created_at <= ?
                AND state IN ('queued','running')
            """, [roomId, String(before.timeIntervalSince1970)])
    }

    // Background writes may change settings, never membership or room existence.
    @discardableResult
    func updateLiveRoom(_ room: BotRoom) -> Bool {
        guard let current = getRoom(room.id), current.memberBotIds == room.memberBotIds,
              current.updatedAt <= room.updatedAt else { return false }
        return upsertRoom(room)
    }

    func saveRoomEdit(_ room: BotRoom, expectedMembers: [String], userEdit: Bool = true) -> Bool {
        guard let current = getRoom(room.id), current.memberBotIds == expectedMembers else { return false }
        return roomTransaction {
            upsertRoom(room) && (!userEdit || stampRoomEdit(room.id))
        }
    }

    @discardableResult
    func stampRoomEdit(_ id: String, at date: Double = Date().timeIntervalSince1970) -> Bool {
        roomWrite("INSERT OR REPLACE INTO bot_room_edits (room_id,edited_at) VALUES (?,?)", [id, String(date)])
    }

    func commitRoomPost(_ message: BotRoomMessage, in room: BotRoom, targets: [String],
                        allowingMain: Bool = false) -> Bool {
        roomTransaction {
            guard !Task.isCancelled, var current = getRoom(room.id), current.memberBotIds == room.memberBotIds else { return false }
            current.threadClosed = false
            current.threadClosedByBotId = nil
            current.threadClosedByName = nil
            current.threadClosedAt = nil
            current.feedSince = BotRoomFeedSincePolicy.resolvedSince(existing: current.feedSince,
                now: message.createdAt.timeIntervalSince1970)
            if message.senderKind == .person {
                current.holds = room.holds
                current.steerAddressee = room.steerAddressee
            } else {
                current.postBudget = room.postBudget
            }
            return upsertRoom(current) && appendRoomMessage(message, pending: targets, allowMainPost: allowingMain)
        }
    }

    func roomArchive(roomId: String) -> (room: BotRoom, messages: [BotRoomMessage])? {
        guard var room = getRoom(roomId) else { return nil }
        room.deliveries = []
        room.activities = []
        room.pointed = nil
        room.steerAddressee = nil
        return (room, listRoomMessages(roomId: roomId, limit: Int(Int32.max)))
    }

    /// Restore does not enqueue turns or grant membership to an existing room.
    func restoreRoom(_ room: BotRoom, messages: [BotRoomMessage], createOnly: Bool = false) -> Bool {
        var iterator = messages.makeIterator()
        return (try? restoreRoomRecords(room, createOnly: createOnly) { iterator.next() }) ?? false
    }

    /// Restore a staged history one record at a time inside the room savepoint.
    /// A read error or invalid message rolls back the room and all of its rows.
    func restoreRoom(_ room: BotRoom, historyFile: URL?) throws -> Bool {
        let reader = historyFile.map { BackupJSONLReader<BotRoomMessage>(files: [$0], preciseDates: true) }
        return try restoreRoomRecords(room, createOnly: true) {
            let message = try reader?.next()
            if message == nil, let reader, reader.unreadable > 0 {
                throw BackupImporter.ImportError.unreadablePackage("Invalid staged room history")
            }
            return message
        }
    }

    private func restoreRoomRecords(_ room: BotRoom, createOnly: Bool,
                                    next: () throws -> BotRoomMessage?) throws -> Bool {
        guard !room.id.isEmpty, !room.id.contains("/"), !room.id.contains("\\"),
              room.id != ".", room.id != "..", !room.memberBotIds.isEmpty,
              Set(room.memberBotIds).count == room.memberBotIds.count else { return false }
        var failure: Error?
        let restored = roomTransaction {
            if let existing = getRoom(room.id) {
                guard !createOnly, Set(existing.memberBotIds) == Set(room.memberBotIds) else { return false }
            } else {
                var restored = room
                restored.activities = []
                restored.deliveries = []
                restored.steerAddressee = nil
                restored.pointed = nil
                restored.postBudget = .empty
                guard roomWrite("DELETE FROM bot_room_deletions WHERE room_id = ?", [room.id]),
                      roomWrite("DELETE FROM bot_room_cloud_state WHERE room_id = ?", [room.id]),
                      roomWrite("DELETE FROM bot_room_cloud_accounts WHERE room_id = ?", [room.id]),
                      upsertRoom(restored), stampRoomEdit(room.id) else { return false }
            }
            do {
                while let message = try next() {
                    guard message.roomId == room.id, !message.id.isEmpty else { return false }
                    if let existing = roomTrigger(roomId: room.id, messageId: message.id) {
                        guard existing.senderKind == message.senderKind, existing.senderId == message.senderId,
                              existing.text == message.text, existing.attachments == message.attachments else { return false }
                    } else if !insertRoomHistory(message) { return false }
                }
            } catch {
                failure = error
                return false
            }
            return true
        }
        if let failure { throw failure }
        return restored
    }
}
