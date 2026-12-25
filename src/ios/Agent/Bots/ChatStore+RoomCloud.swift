import Foundation
import SQLite3

extension ChatStore {
    struct RoomCloudCheckpoint {
        let version: String
        let revision: Int64
        let verifiedAt: Double
        let filePolicy: String
    }

    func roomCloudCheckpoint(_ id: String, account: String) -> RoomCloudCheckpoint? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT last_version, local_revision, verified_at, file_policy FROM bot_room_cloud_accounts WHERE account_id = ? AND room_id = ?"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: account)
        bindText(stmt, index: 2, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return RoomCloudCheckpoint(version: Self.colText(stmt, 0),
                                   revision: sqlite3_column_int64(stmt, 1),
                                   verifiedAt: sqlite3_column_double(stmt, 2),
                                   filePolicy: Self.colText(stmt, 3))
    }

    func roomSyncRevision(_ id: String) -> Int64 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT revision FROM bot_room_sync_revisions WHERE room_id = ?",
                                 -1, &stmt, nil) == SQLITE_OK else { return -1 }
        bindText(stmt, index: 1, value: id)
        let result = sqlite3_step(stmt)
        if result == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
        return result == SQLITE_DONE ? 0 : -1
    }

    func migrateLegacyRoomCheckpoints(account: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            INSERT OR IGNORE INTO bot_room_cloud_accounts
                (account_id, room_id, last_version, local_revision, verified_at, file_policy)
            SELECT ?, room_id, last_version, -1, 0, '' FROM bot_room_cloud_state
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: account)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func markRoomSynced(_ id: String, account: String, version: String, revision: Int64, filePolicy: String) {
        guard getRoom(id) != nil else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            INSERT OR REPLACE INTO bot_room_cloud_accounts
            (account_id, room_id, last_version, local_revision, verified_at, file_policy) VALUES (?, ?, ?, ?, ?, ?)
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bindText(stmt, index: 1, value: account)
        bindText(stmt, index: 2, value: id)
        bindText(stmt, index: 3, value: version)
        sqlite3_bind_int64(stmt, 4, revision)
        sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
        bindText(stmt, index: 6, value: filePolicy)
        sqlite3_step(stmt)
    }

    func deletedRoomIDs() -> Set<String> {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        guard sqlite3_prepare_v2(db, "SELECT room_id FROM bot_room_deletions", -1, &stmt, nil) == SQLITE_OK else { return ids }
        while sqlite3_step(stmt) == SQLITE_ROW { ids.insert(Self.colText(stmt, 0)) }
        return ids
    }

    func applyCloudDeletion(_ id: String, expected: RoomSyncDocument) throws {
        guard try roomDocument(id) == expected, roomDeliveries(roomId: id).isEmpty, deleteRoom(id)
        else { throw RoomSyncDocument.Conflict.changedLocally }
    }

    private func roomEditTime(_ room: BotRoom) -> Double {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "SELECT edited_at FROM bot_room_edits WHERE room_id = ?", -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: room.id)
            if sqlite3_step(stmt) == SQLITE_ROW { return sqlite3_column_double(stmt, 0) }
        }
        return room.createdAt.timeIntervalSince1970
    }

    func roomDocument(_ id: String) throws -> RoomSyncDocument? {
        guard let (room, messages) = roomArchive(roomId: id) else { return nil }
        let profiles = room.memberBotIds.compactMap { getBot($0) }
        let doc = RoomSyncDocument(room: room, profiles: profiles, messages: messages, editedAt: roomEditTime(room))
        try doc.validate(for: id)
        return doc
    }

    /// Check the snapshot again on the database actor after all network and file I/O.
    /// An intervening local edit must be merged on the next attempt, never overwritten.
    func receiveRoomDocument(_ incoming: RoomSyncDocument, replacing prior: RoomSyncDocument?) throws {
        let id = incoming.room.id
        try incoming.validate(for: id)
        guard try roomDocument(id) == prior, !deletedRoomIDs().contains(id) else {
            throw RoomSyncDocument.Conflict.changedLocally
        }
        let ok = roomTransaction {
            for member in incoming.members {
                if let local = getBot(member.id) {
                    guard !local.isPrivate else { return false }
                } else if !upsertBot(member.profile) { return false }
            }
            var updated = incoming.room
            let local = getRoom(id)
            updated.activities = local?.activities ?? []
            updated.workingDirectory = local?.workingDirectory
            updated.folder = local?.folder
            updated.pointed = local?.pointed
            updated.postBudget = local?.postBudget ?? .empty
            guard upsertRoom(updated), stampRoomEdit(id, at: incoming.editedAt) else { return false }
            let known = Set(prior?.messages.map(\.id) ?? [])
            for line in incoming.messages where !known.contains(line.id) {
                guard insertRoomHistory(line) else { return false }
            }
            return true
        }
        if !ok { throw RoomSyncDocument.Conflict.invalidMember }
    }
}
