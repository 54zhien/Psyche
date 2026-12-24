// Standalone harness for the production SQLite room extensions. The fixture
// supplies only unrelated app boundaries (sessions, logging and Bot profiles).
import Foundation
import SQLite3

struct AppLogger {
    let category: String
    func error(_ text: String) { print(text) }
}

struct ChatSession {
    let id: String
    var title: String?
    var category: String?
    var modelId: String
    var createdAt: Date
    var updatedAt: Date
    var source: String?
    var botId: String?
    var segmentIndex: Int?
    var isArchivedSegment: Bool?
}

final class ChatStore {
    var db: OpaquePointer?
    init(schema: String) {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        exec(schema)
        exec("INSERT INTO bots(id,name,tool_policy_json,created_at,updated_at) VALUES('a','Peer','{}',0,0),('b','Peer','{}',0,0)")
    }
    deinit { sqlite3_close(db) }
    func exec(_ sql: String) {
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }
    static func colText(_ s: OpaquePointer?, _ index: Int32) -> String { colTextOpt(s, index) ?? "" }
    static func colTextOpt(_ s: OpaquePointer?, _ index: Int32) -> String? {
        sqlite3_column_text(s, index).map { String(cString: $0) }
    }
    func bindText(_ s: OpaquePointer?, index: Int32, value: String) {
        _ = value.withCString { sqlite3_bind_text(s, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    }
    func bindOptionalText(_ s: OpaquePointer?, index: Int32, value: String?) {
        if let value { bindText(s, index: index, value: value) } else { sqlite3_bind_null(s, index) }
    }
    func getBot(_ id: String) -> BotProfile? {
        ["a","b"].contains(id) ? BotProfile(id: id, name: "Peer") : nil
    }
    func allSessionIds() -> [String] { [] }
    func getSession(_ id: String) -> ChatSession? { nil }
    func deleteSession(_ id: String) { fatalError("unexpected session") }
    func invalidateSessionListCache() {}
}

@main
enum RoomStoreChecks {
    static func main() throws {
        let schema = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let store = ChatStore(schema: schema)
        let room = BotRoom(name: "Research", memberBotIds: ["b", "a"])
        precondition(store.upsertRoom(room))
        let m = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "Compare")
        store.exec("CREATE TEMP TRIGGER reject BEFORE INSERT ON bot_room_deliveries BEGIN SELECT RAISE(ABORT, 'test'); END")
        precondition(!store.commitRoomPost(m, in: room, targets: ["a","b"]))
        precondition(store.listRoomMessages(roomId: room.id).isEmpty)
        store.exec("DROP TRIGGER reject")
        precondition(store.commitRoomPost(m, in: room, targets: ["a","b"]))
        precondition(!store.appendRoomMessage(m))
        precondition(store.claimRoomDelivery(messageId: m.id, botId: "a"))
        store.recoverRoomDeliveries()
        let pending = store.roomDeliveries()
        precondition(pending.first { $0.botId == "b" }?.state == .unstarted)
        let interrupted = pending.first { $0.botId == "a" }!
        precondition(interrupted.state == .interrupted)
        precondition(store.retryRoomDelivery(interrupted)?.id == m.id)
        precondition(store.retryRoomDelivery(interrupted) == nil)
        store.finishRoomDelivery(messageId: m.id, botId: "a", failure: "timeout")
        precondition(store.getRoom(room.id)?.deliveries.contains { $0.state == .failed } == true)
        var changed = room
        changed.memberBotIds = ["a"]
        precondition(store.upsertRoom(changed))
        precondition(!store.updateLiveRoom(room))
        precondition(!store.canRunRoomTurn(roomId: room.id, botId: "b"))
        precondition(!store.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .bot, senderId: "b", senderName: "Peer", text: "late")))
        precondition(store.roomDeliveries().count == 1)
        for index in 1...200 {
            let line = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user",
                senderName: "U", text: "\(index)", createdAt: m.createdAt)
            precondition(store.appendRoomMessage(line))
        }
        precondition(store.listRoomMessages(roomId: room.id, limit: 200).first?.text == "1")
        precondition(store.roomHistoryPage(roomId: room.id, containing: m.id)?.first?.id == m.id)
        let archive = store.roomArchive(roomId: room.id)!
        let restored = ChatStore(schema: schema)
        precondition(restored.restoreRoom(archive.room, messages: archive.messages))
        precondition(restored.restoreRoom(archive.room, messages: archive.messages))
        precondition(restored.listRoomMessages(roomId: room.id, limit: 500).count == 201)
        precondition(restored.roomDeliveries().isEmpty)
        store.exec("CREATE TEMP TRIGGER keep BEFORE DELETE ON bot_rooms BEGIN SELECT RAISE(ABORT,'test'); END")
        precondition(!store.deleteRoom(room.id))
        precondition(store.listRoomMessages(roomId: room.id, limit: 500).count == 201)
        store.exec("DROP TRIGGER keep")
        precondition(store.deleteRoom(room.id))
        precondition(!store.upsertRoom(room))
        precondition(!store.appendRoomMessage(m))
        precondition(store.roomDeliveries().isEmpty)
        print("Room SQLite, delivery recovery, search pagination and restore checks passed.")
    }
}
