import XCTest
@testable import Psyche

final class BackupRoomArchiveTests: XCTestCase {
    func testRoomHistoryRoundTripPreservesIdentityAndAttachmentMetadata() async throws {
        let room = BotRoom(id: "room-1", name: "Room", memberBotIds: ["bot-a", "bot-b"])
        let attachment = BotRoomAttachment(id: "attachment-1", kind: .file, fileName: "file.txt",
                                           mimeType: "text/plain", relativePath: "room-1/file.txt",
                                           fileSize: 5)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let message = BotRoomMessage(id: "message-1", roomId: room.id, senderKind: .bot,
                                     senderId: "bot-a", senderName: "A", text: "Hello",
                                     mentionedBotIds: ["bot-b"], createdAt: timestamp,
                                     attachments: [attachment])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedRoom = try decoder.decode(BotRoom.self, from: encoder.encode(room))
        let decodedMessage = try decoder.decode(BotRoomMessage.self, from: encoder.encode(message))
        XCTAssertEqual(decodedRoom.id, room.id)
        XCTAssertEqual(decodedRoom.memberBotIds, room.memberBotIds)
        XCTAssertEqual(decodedMessage.id, message.id)
        XCTAssertEqual(decodedMessage.senderId, message.senderId)
        XCTAssertEqual(decodedMessage.mentionedBotIds, message.mentionedBotIds)
        XCTAssertEqual(decodedMessage.attachments, [attachment])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = BackupJSONLWriter(directory: dir, baseName: "room_messages", preciseDates: true)
        try writer.write(BackupRecordEnvelope(t: "RoomMessageV1", d: message))
        try writer.close()
        let history = await BackupImporter().readJSONL(dir, base: "room_messages",
                                                        as: BotRoomMessage.self, preciseDates: true)
        XCTAssertEqual(history.first?.createdAt, timestamp)
    }

    func testAttachmentPathsStayWithinTheirOwnRoom() throws {
        let good = BotRoomAttachment(kind: .file, fileName: "file.txt", mimeType: "text/plain",
                                     relativePath: "room-1/abc_file.txt", fileSize: 5)
        XCTAssertEqual(BackupRoomArchive.attachmentPath(roomId: "room-1", attachment: good),
                       "rooms/room-1/abc_file.txt")
        for path in ["other/abc_file.txt", "room-1/../secret", "room-1/..", "/room-1/file", "room-1/a\\b"] {
            var bad = good
            bad.relativePath = path
            XCTAssertNil(BackupRoomArchive.attachmentPath(roomId: "room-1", attachment: bad), path)
        }
        XCTAssertNil(BackupRoomArchive.attachmentPath(roomId: "../room", attachment: good))
    }

    func testDigestValidationRejectsPathsAndMalformedHashes() {
        XCTAssertTrue(BackupRoomArchive.isDigest(String(repeating: "a", count: 64)))
        XCTAssertFalse(BackupRoomArchive.isDigest("../" + String(repeating: "a", count: 61)))
        XCTAssertFalse(BackupRoomArchive.isDigest(String(repeating: "g", count: 64)))
    }
}
