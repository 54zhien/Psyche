import XCTest
@testable import Psyche

final class BackupRoomArchiveTests: XCTestCase {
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
