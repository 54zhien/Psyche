import Foundation

private let logger = AppLogger(category: "Backup")

/// `rescue.json` - a deliberately minimal, always-PLAINTEXT index that survives to answer one question
/// when the rest of the package cannot be read: *what was this blob, and who did it belong to?
struct BackupRescueIndex: Codable {

    static let filename = "rescue.json"
    /// Second copy of the manifest, written last (§2 of the rescue task).
    static let manifestCopyFilename = "manifest.rescue.json"

    var v: Int = 1
    var snapshotAt: Date?
    var backupId: String
    var blobs: [Blob]
    var sessions: [SessionSummary]

    enum CodingKeys: String, CodingKey {
        case v
        case snapshotAt = "snapshot_at"
        case backupId = "backup_id"
        case blobs, sessions
    }

    /// One stored blob: enough to attribute `blobs/<xx>/<sha256>` to a place in the user's data, and
    /// nothing more.
    struct Blob: Codable {
        var sha256: String
        var size: Int64
        var category: String
        /// nil when the content is not session-bound (shared files, skills…).
        var sessionId: String?
        var path: String

        enum CodingKeys: String, CodingKey {
            case sha256, size, category, path
            case sessionId = "session_id"
        }
    }

    /// The smallest useful description of a conversation: enough for the user to recognise what a damaged
    /// package contained.
    struct SessionSummary: Codable {
        var id: String
        var title: String?
        var messageCount: Int

        enum CodingKeys: String, CodingKey {
            case id, title
            case messageCount = "message_count"
        }
    }

    // MARK: - Building

    /// Build the index from what the export already computed.
    static func build(backupId: String,
                      snapshotAt: Date,
                      blobIndex: [BackupBlobIndexEntry],
                      fileIndexURL: URL,
                      sessions: [SessionSummary]) -> BackupRescueIndex {
        var categoryByPath: [String: String] = [:]
        if let data = try? Data(contentsOf: fileIndexURL) {
            let decoder = JSONDecoder()
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                guard let e = try? decoder.decode(BackupFileIndexEntry.self, from: Data(line))
                else { continue }
                categoryByPath[e.path] = e.category
            }
        }

        let blobs = blobIndex.map {
            Blob(sha256: $0.sha256,
                 size: $0.size,
                 category: categoryByPath[$0.path] ?? "unknown",
                 sessionId: $0.sessionId,
                 path: $0.path)
        }

        return BackupRescueIndex(snapshotAt: snapshotAt, backupId: backupId,
                                 blobs: blobs, sessions: sessions)
    }

    /// Write the index, logging rather than throwing on failure.
    func writeIgnoringFailure(to staging: URL) {
        do {
            try write(to: staging)
        } catch {
            logger.error("[Backup] rescue index could not be written (backup is unaffected): \(error.localizedDescription)")
        }
    }

    func write(to staging: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self)
            .write(to: staging.appendingPathComponent(Self.filename), options: .atomic)
        logger.info("[Backup] rescue index written: \(blobs.count) blob(s), \(sessions.count) session(s)")
    }

    // MARK: - Reading

    /// Read the rescue index out of a package, tolerating a damaged one.
    static func read(fromPackageAt url: URL) -> BackupRescueIndex? {
        guard let data = try? BackupPackageReader.readEntry(at: url, named: filename) ?? nil
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BackupRescueIndex.self, from: data)
    }
}
