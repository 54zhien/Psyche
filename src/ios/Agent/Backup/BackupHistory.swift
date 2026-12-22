import Foundation

private let logger = AppLogger(category: "Backup")

/// A record of every backup run, kept for one month.
@MainActor
final class BackupHistory: ObservableObject {
    static let shared = BackupHistory()

    /// How long a finished run stays visible.
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    enum Status: String, Codable {
        case running
        case succeeded
        /// Finished, but something the user should know about - a destination that was unreachable, files
        /// skipped by the size cap.
        case completedWithIssues
        case failed
    }

    /// One line of the run's log.
    struct LogEntry: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        var at: Date
        var message: String
        /// Marks a line as a problem so the detail view can highlight it without re-parsing the text.
        var isProblem: Bool = false
        /// A live progress line ("120/400 conversations · about 40s left") that the NEXT progress line replaces
        /// instead of following.
        var isTransient: Bool = false

        /// See Record's decoder: a default value does not make a key optional to the synthesized Decodable, and
        /// `isTransient` was added after records already existed in the wild.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            at = try c.decode(Date.self, forKey: .at)
            message = try c.decode(String.self, forKey: .message)
            isProblem = try c.decodeIfPresent(Bool.self, forKey: .isProblem) ?? false
            isTransient = try c.decodeIfPresent(Bool.self, forKey: .isTransient) ?? false
        }

        init(id: UUID = UUID(), at: Date, message: String,
             isProblem: Bool = false, isTransient: Bool = false) {
            self.id = id
            self.at = at
            self.message = message
            self.isProblem = isProblem
            self.isTransient = isTransient
        }
    }

    /// One file left out of a package by the per-file size cap.
    struct SkippedEntry: Codable, Identifiable, Sendable {
        var id: String { path }
        /// Package-relative logical path, e.g. `chats/<sessionId>/uploads/a.mp4`.
        var path: String
        var size: Int64
        /// Resolved at export time, while the session is still to hand.
        var sessionTitle: String?

        var fileName: String { (path as NSString).lastPathComponent }
    }

    /// Cap on how many skipped entries a record keeps.
    static let maxStoredSkippedPaths = 500

    struct DestinationOutcome: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        var name: String
        var succeeded: Bool
        var detail: String?
        /// Backend tag (`smb`, `webdav`, `sftp`, `s3`, …) and the folder the package was written to, so the row
        /// can say WHERE a backup went rather than only which saved destination was picked.
        var kind: String?
        var path: String?

        enum CodingKeys: String, CodingKey {
            case id, name, succeeded, detail, kind, path
        }

        /// Hand-written so an older record - which has no `kind` / `path`, and whose `id` predates nothing -
        /// still decodes.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            succeeded = try c.decodeIfPresent(Bool.self, forKey: .succeeded) ?? false
            detail = try c.decodeIfPresent(String.self, forKey: .detail)
            kind = try c.decodeIfPresent(String.self, forKey: .kind)
            path = try c.decodeIfPresent(String.self, forKey: .path)
        }

        init(id: UUID = UUID(), name: String, succeeded: Bool,
             detail: String? = nil, kind: String? = nil, path: String? = nil) {
            self.id = id
            self.name = name
            self.succeeded = succeeded
            self.detail = detail
            self.kind = kind
            self.path = path
        }
    }

    struct Record: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        /// The exporter's own backupId, so a record can be tied to the package it produced (and to a resumed
        /// run).
        var backupId: String
        var startedAt: Date
        var finishedAt: Date?
        var status: Status
        var categories: [String]
        var encrypted: Bool
        var totalBytes: Int64
        var skippedFiles: Int
        /// What was left out, so the summary's count can be opened up.
        var skippedEntries: [SkippedEntry] = []
        var packageName: String?
        var destinations: [DestinationOutcome]
        var log: [LogEntry]
        var errorMessage: String?

        var duration: TimeInterval? {
            finishedAt.map { $0.timeIntervalSince(startedAt) }
        }

        // MARK: Decoding

        /// Hand-written so a field added later does not invalidate records written by an older build.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            backupId = try c.decodeIfPresent(String.self, forKey: .backupId) ?? ""
            startedAt = try c.decode(Date.self, forKey: .startedAt)
            finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
            status = try c.decode(Status.self, forKey: .status)
            categories = try c.decodeIfPresent([String].self, forKey: .categories) ?? []
            encrypted = try c.decodeIfPresent(Bool.self, forKey: .encrypted) ?? false
            totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
            skippedFiles = try c.decodeIfPresent(Int.self, forKey: .skippedFiles) ?? 0
            skippedEntries = try c.decodeIfPresent([SkippedEntry].self,
                                                   forKey: .skippedEntries) ?? []
            packageName = try c.decodeIfPresent(String.self, forKey: .packageName)
            destinations = try c.decodeIfPresent([DestinationOutcome].self,
                                                 forKey: .destinations) ?? []
            log = try c.decodeIfPresent([LogEntry].self, forKey: .log) ?? []
            errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        }

        init(id: UUID = UUID(), backupId: String, startedAt: Date, finishedAt: Date?,
             status: Status, categories: [String], encrypted: Bool, totalBytes: Int64,
             skippedFiles: Int, packageName: String?,
             destinations: [DestinationOutcome], log: [LogEntry],
             errorMessage: String?, skippedEntries: [SkippedEntry] = []) {
            self.id = id
            self.backupId = backupId
            self.startedAt = startedAt
            self.finishedAt = finishedAt
            self.status = status
            self.categories = categories
            self.encrypted = encrypted
            self.totalBytes = totalBytes
            self.skippedFiles = skippedFiles
            self.skippedEntries = skippedEntries
            self.packageName = packageName
            self.destinations = destinations
            self.log = log
            self.errorMessage = errorMessage
        }
    }

    @Published private(set) var records: [Record] = []

    private var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("BackupHistory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private init() {
        load()
        pruneExpired()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([Record].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(records).write(to: storeURL, options: .atomic)
        } catch {
            logger.warning("[Backup] couldn't save history: \(error.localizedDescription)")
        }
    }

    /// Drop runs older than the retention window.
    func pruneExpired() {
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let before = records.count
        records.removeAll { ($0.finishedAt ?? $0.startedAt) < cutoff }
        if records.count != before {
            logger.info("[Backup] pruned \(before - records.count) expired history record(s)")
            save()
        }
    }

    // MARK: - Recording a run

    /// Open a record for a run that is starting.
    @discardableResult
    func begin(backupId: String, categories: [String], encrypted: Bool) -> UUID {
        pruneExpired()
        let r = Record(backupId: backupId, startedAt: Date(), finishedAt: nil,
                       status: .running, categories: categories, encrypted: encrypted,
                       totalBytes: 0, skippedFiles: 0, packageName: nil,
                       destinations: [], log: [], errorMessage: nil)
        records.insert(r, at: 0)   // newest first
        save()
        return r.id
    }

    /// Record the exporter's backupId once the run has one.
    func setBackupId(_ id: UUID, _ backupId: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].backupId = backupId
        save()
    }

    func log(_ id: UUID, _ message: String,
             isProblem: Bool = false, isTransient: Bool = false) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        if records[i].log.last?.message == message { return }
        if records[i].log.last?.isTransient == true {
            records[i].log.removeLast()
        }
        records[i].log.append(LogEntry(at: Date(), message: message,
                                       isProblem: isProblem, isTransient: isTransient))
        save()
    }

    func finish(_ id: UUID, totalBytes: Int64, skippedFiles: Int,
                packageName: String?, destinations: [DestinationOutcome],
                skippedEntries: [SkippedEntry] = []) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].finishedAt = Date()
        records[i].totalBytes = totalBytes
        records[i].skippedFiles = skippedFiles
        records[i].skippedEntries = Array(
            skippedEntries.sorted { $0.size > $1.size }.prefix(Self.maxStoredSkippedPaths))
        records[i].packageName = packageName
        records[i].destinations = destinations

        let anyDestinationFailed = destinations.contains { !$0.succeeded }
        records[i].status = anyDestinationFailed ? .completedWithIssues : .succeeded
        save()
    }

    func fail(_ id: UUID, message: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].finishedAt = Date()
        records[i].status = .failed
        records[i].errorMessage = message
        records[i].log.append(LogEntry(at: Date(), message: message, isProblem: true))
        save()
    }

    /// Mark runs left `.running` by a killed process, so the list does not show a spinner forever for a
    /// backup that will never finish.
    func reconcileInterrupted() {
        var changed = false
        for i in records.indices where records[i].status == .running {
            records[i].status = .failed
            records[i].finishedAt = records[i].finishedAt ?? Date()
            records[i].errorMessage = AppLocalized("Interrupted — the app closed before this backup finished.")
            changed = true
        }
        if changed {
            logger.info("[Backup] marked interrupted run(s) as failed")
            save()
        }
    }

    func remove(_ id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }
}
