// Standalone harness for the production SQLite room extensions. The fixture
// supplies only unrelated app boundaries (sessions, logging and Bot profiles).
import Foundation
import SQLite3

func AppLocalized(_ value: String) -> String { value }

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
    func upsertBot(_ profile: BotProfile) -> Bool { fatalError("Unexpected member insertion") }
    func allSessionIds() -> [String] { [] }
    func getSession(_ id: String) -> ChatSession? { nil }
    func deleteSession(_ id: String) { fatalError("unexpected session") }
    func invalidateSessionListCache() {}
}

@main
enum RoomStoreChecks {
    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let original = Data(#"{"providers":[{"apiKey":"demo-key"}],"envVars":[{"value":"demo-token"}]}"#.utf8)
        let kdf = BackupCrypto.currentKDF(salt: BackupCrypto.makeSalt())
        let keys = try BackupCrypto.deriveKeys(passphrase: "fixture", kdf: kdf)
        let encrypted = try BackupCrypto.encryptData(original, key: keys.secretsKey, path: "secrets.json.enc")
        precondition(encrypted.range(of: Data("demo-key".utf8)) == nil)
        let member = temp.appendingPathComponent("secrets.json.enc")
        let restoredSecrets = temp.appendingPathComponent("secrets.json")
        try encrypted.write(to: member)
        try BackupCrypto.decryptFile(at: member, to: restoredSecrets, key: keys.secretsKey, path: "secrets.json.enc")
        let readBack = try Data(contentsOf: restoredSecrets)
        precondition(readBack == original)
        let scope = BackupCredentialScope(categories: [.environmentVariables], includeCredentials: true)
        precondition(scope.environment && !scope.mcp && !scope.providers)
        precondition(BackupCredentialScope.requiresPassphrase(categories: [.providers], includeCredentials: true))
        precondition(!BackupCredentialScope.requiresPassphrase(categories: Set(BackupCategory.backupable), includeCredentials: false))
        let scrubbed = try BackupCredentialScope.redactedMCP(["mcpServers": ["demo": [
            "url": "secret-endpoint", "env": ["TOKEN": "secret-token"], "headers": ["X-Key": "secret-key"],
            "args": ["secret-argument"], "futureTransportField": "secret", "enabled": true
        ]]])
        let data = try BackupCredentialScope.canonicalJSON(scrubbed)
        precondition(String(decoding: data, as: UTF8.self) == #"{"mcpServers":{"demo":{"enabled":false}}}"#)
        var file = BotRoomAttachment(kind: .file, fileName: "doc", mimeType: "text/plain", relativePath: "r/a.txt", fileSize: 1)
        precondition(BackupRoomArchive.attachmentPath(roomId: "r", attachment: file) == "rooms/r/a.txt")
        for path in ["r/../f", "other/a", "/etc", "r/.", "r/a\\b"] {
            file.relativePath = path
            precondition(BackupRoomArchive.attachmentPath(roomId: "r", attachment: file) == nil)
        }
        print("Backup credential scope, redaction and room paths passed.")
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
        let a = BotProfile(id: "a", name: "Peer", approvalMode: .full)
        let b = BotProfile(id: "b", name: "Peer", approvalMode: .full)
        let first = RoomSyncDocument(room: room, profiles: [a,b], messages: [m], editedAt: 1)
        precondition(first.members.map(\.id) == ["b", "a"])
        let later = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "New")
        let second = RoomSyncDocument(room: changed, profiles: [a], messages: [later], editedAt: 2)
        let combined = try first.merged(with: second)
        precondition(combined.room.memberBotIds == ["a"])
        precondition(combined.messages.map(\.id) == [m.id, later.id])
        precondition(combined.members.first?.profile.approvalMode == .ask)
        let peer = ChatStore(schema: schema)
        try peer.receiveRoomDocument(combined, replacing: nil)
        let snapshot = try peer.roomDocument(room.id)!
        precondition(snapshot.messages.count == 2 && snapshot.room.memberBotIds == ["a"])
        let revision = peer.roomSyncRevision(room.id)
        precondition(revision > 0)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a") == nil)
        peer.markRoomSynced(room.id, account: "account-a", version: "v1", revision: revision, filePolicy: "files-on")
        let checkpointA = peer.roomCloudCheckpoint(room.id, account: "account-a")!
        precondition(checkpointA.version == "v1" && checkpointA.revision == revision)
        precondition(checkpointA.filePolicy == "files-on" && checkpointA.verifiedAt > 0)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-b") == nil)
        peer.markRoomSynced(room.id, account: "account-b", version: "v2", revision: revision, filePolicy: "files-off")
        let checkpointB = peer.roomCloudCheckpoint(room.id, account: "account-b")!
        precondition(checkpointB.version == "v2" && checkpointB.revision == revision && checkpointB.filePolicy == "files-off")
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a")?.version == "v1")
        let offline = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "Offline")
        precondition(peer.appendRoomMessage(offline))
        precondition(peer.roomSyncRevision(room.id) > revision)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a")?.revision == revision)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-b")?.revision == revision)
        do { try peer.applyCloudDeletion(room.id, expected: snapshot); fatalError("stale deletion") }
        catch RoomSyncDocument.Conflict.changedLocally {}
        do { try peer.receiveRoomDocument(combined, replacing: snapshot); fatalError("stale merge") }
        catch RoomSyncDocument.Conflict.changedLocally {}
        precondition(peer.getRoom(room.id) != nil)
        precondition(peer.roomBackupInventory()?.rooms == 1)
        file.relativePath = room.id + "/test.txt"
        precondition(peer.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .person,
            senderId: "user", senderName: "U", text: "", attachments: [file])))
        precondition(peer.roomBackupInventory()?.attachments == 1)
        let again = try combined.merged(with: first)
        precondition(again == combined)
        let duplicate = BotRoomMessage(id: m.id, roomId: room.id, senderKind: .person,
            senderId: "user", senderName: "U", text: "different")
        let conflicting = RoomSyncDocument(room: room, profiles: [a,b], messages: [duplicate], editedAt: 1)
        do { _ = try combined.merged(with: conflicting); fatalError("conflicting IDs must fail closed") }
        catch RoomSyncDocument.Conflict.inconsistentHistory {}
        print("Room SQLite, delivery recovery, search pagination and restore checks passed.")
    }
}
