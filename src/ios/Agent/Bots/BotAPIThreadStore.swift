//
//  BotAPIThreadStore.swift
//  Psyche
//

import Foundation

/// Persisted lifecycle state of one Bot API thread.
enum BotAPIThreadStoreState: Equatable, Sendable {
    case working
    case needsApproval
    case completed(reply: String)

    var isActive: Bool {
        switch self {
        case .working, .needsApproval:
            return true
        case .completed:
            return false
        }
    }
}

/// One persisted Bot API thread record. `threadId` is the `ChatSession.id`.
struct BotAPIThreadRecord: Codable, Equatable, Sendable {
    let botId: String
    let threadId: String
    var state: BotAPIThreadStoreState
    var updatedAt: Date
    var createdAt: Date
    var lastActivityAt: Date?

    init(
        botId: String,
        threadId: String,
        state: BotAPIThreadStoreState,
        updatedAt: Date,
        createdAt: Date,
        lastActivityAt: Date? = nil
    ) {
        self.botId = botId
        self.threadId = threadId
        self.state = state
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
    }

    private enum CodingKeys: String, CodingKey {
        case botId
        case threadId
        case status
        case reply
        case updatedAt
        case createdAt
        case lastActivityAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.botId = try container.decode(String.self, forKey: .botId)
        self.threadId = try container.decode(String.self, forKey: .threadId)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "working":
            self.state = .working
        case "needsApproval":
            self.state = .needsApproval
        case "completed":
            let reply = try container.decodeIfPresent(String.self, forKey: .reply) ?? ""
            self.state = .completed(reply: reply)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .status,
                in: container,
                debugDescription: "Unknown Bot API thread status: \(status)"
            )
        }
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? self.updatedAt
        self.lastActivityAt = try container.decodeIfPresent(Date.self, forKey: .lastActivityAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(botId, forKey: .botId)
        try container.encode(threadId, forKey: .threadId)
        switch state {
        case .working:
            try container.encode("working", forKey: .status)
        case .needsApproval:
            try container.encode("needsApproval", forKey: .status)
        case .completed(let reply):
            try container.encode("completed", forKey: .status)
            try container.encode(reply, forKey: .reply)
        }
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(lastActivityAt, forKey: .lastActivityAt)
    }
}

private struct BotAPIThreadStoreFile: Codable {
    var version: Int
    var records: [BotAPIThreadRecord]
}

/// Decodes one record without failing the whole file when a single entry is malformed or carries an
/// unknown status value.
private struct LossyThreadRecord: Decodable {
    let value: BotAPIThreadRecord?

    init(from decoder: Decoder) throws {
        value = try? BotAPIThreadRecord(from: decoder)
    }
}

private struct LossyThreadStoreFile: Decodable {
    var version: Int?
    var records: [LossyThreadRecord]?
}

/// Foundation JSON-backed store for Bot API thread states.
final class BotAPIThreadStore: @unchecked Sendable {
    static let fileName = "threads.json"
    static let maxTrackedThreads = 100
    static let activeTTL: TimeInterval = 60 * 60
    static let completedTTL: TimeInterval = 24 * 60 * 60

    let fileURL: URL
    let directory: URL

    private struct Key: Hashable {
        let botId: String
        let threadId: String
    }

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var records: [Key: BotAPIThreadRecord] = [:]
    /// Set when a corrupt file exists and could not be backed up.
    private var loadFailure = false

    /// Default on-disk location: `ApplicationSupport/Psyche/bots/api/threads.json`, falling back to
    /// `Documents/Psyche/bots/api/threads.json`, then the temporary directory.
    static func defaultFileURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("api", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    /// Parameters.
    init(
        fileURL: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let resolvedURL = fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        self.directory = resolvedURL.deletingLastPathComponent()
        self.now = now
        if fileURL == nil {
            try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        }
        self.load()
    }

    // MARK: - Load / save

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        loadLocked()
    }

    private func loadLocked() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            records = [:]
            loadFailure = false
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let file = try decoder.decode(LossyThreadStoreFile.self, from: data)
            var loaded: [Key: BotAPIThreadRecord] = [:]
            for entry in file.records ?? [] {
                guard let record = entry.value else { continue }
                guard !record.botId.isEmpty, !record.threadId.isEmpty else { continue }
                loaded[Key(botId: record.botId, threadId: record.threadId)] = record
            }
            records = loaded
            loadFailure = false
            if pruneLocked() {
                saveLocked()
            }
        } catch {
            records = [:]
            loadFailure = !backupCorruptFileLocked()
        }
    }

    /// Caller holds `lock`.
    private func backupCorruptFileLocked() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return true }
        let stamp = Int(now().timeIntervalSince1970 * 1000)
        let backupURL = directory.appendingPathComponent("threads.corrupt-\(stamp).json", isDirectory: false)
        do {
            try fm.copyItem(at: fileURL, to: backupURL)
            return true
        } catch {
            let altURL = directory.appendingPathComponent(
                "threads.corrupt-\(stamp)-\(UUID().uuidString.prefix(8)).json",
                isDirectory: false
            )
            do {
                try fm.copyItem(at: fileURL, to: altURL)
                return true
            } catch {
                return false
            }
        }
    }

    /// Caller holds `lock`.
    private func saveLocked() {
        guard !loadFailure else { return }
        let file = BotAPIThreadStoreFile(
            version: 1,
            records: records.values.sorted { $0.threadId < $1.threadId }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(file) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
        }
    }

    // MARK: - Queries

    /// Latest non-expired record for a thread, or nil when unknown/expired.
    func record(botId: String, threadId: String) -> BotAPIThreadRecord? {
        guard !botId.isEmpty, !threadId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if pruneLocked() {
            saveLocked()
        }
        return records[Key(botId: botId, threadId: threadId)]
    }

    func state(botId: String, threadId: String) -> BotAPIThreadStoreState? {
        record(botId: botId, threadId: threadId)?.state
    }

    /// All non-expired records, newest `updatedAt` first.
    func allRecords() -> [BotAPIThreadRecord] {
        lock.lock()
        defer { lock.unlock() }
        if pruneLocked() {
            saveLocked()
        }
        return records.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.threadId < rhs.threadId
        }
    }

    // MARK: - Mutations

    /// Upserts a thread's state and timestamps, enforcing TTL/capacity and writing the file atomically.
    @discardableResult
    func setState(
        botId: String,
        threadId: String,
        state: BotAPIThreadStoreState,
        at date: Date? = nil
    ) -> BotAPIThreadRecord? {
        guard !botId.isEmpty, !threadId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let timestamp = date ?? now()
        let key = Key(botId: botId, threadId: threadId)
        let existing = records[key]
        let record = BotAPIThreadRecord(
            botId: botId,
            threadId: threadId,
            state: state,
            updatedAt: timestamp,
            createdAt: existing?.createdAt ?? timestamp,
            lastActivityAt: timestamp
        )
        records[key] = record
        _ = pruneLocked()
        saveLocked()
        return record
    }

    @discardableResult
    func remove(botId: String, threadId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let removed = records.removeValue(forKey: Key(botId: botId, threadId: threadId)) != nil
        if removed {
            saveLocked()
        }
        return removed
    }

    /// Removes every record.
    @discardableResult
    func removeAll() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = records.count
        records.removeAll()
        if count > 0 {
            saveLocked()
        }
        return count
    }

    /// Removes expired records and evicts over-capacity records.
    @discardableResult
    func pruneExpired() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let before = records.count
        _ = pruneLocked()
        let removed = before - records.count
        if removed > 0 {
            saveLocked()
        }
        return removed
    }

    // MARK: - Pruning

    private func ttl(for state: BotAPIThreadStoreState) -> TimeInterval {
        switch state {
        case .working, .needsApproval:
            return Self.activeTTL
        case .completed:
            return Self.completedTTL
        }
    }

    /// Caller holds `lock`.
    @discardableResult
    private func pruneLocked() -> Bool {
        let current = now()
        let before = records.count
        for (key, record) in records {
            if current.timeIntervalSince(record.updatedAt) > ttl(for: record.state) {
                records.removeValue(forKey: key)
            }
        }
        if records.count > Self.maxTrackedThreads {
            let overflow = records.count - Self.maxTrackedThreads
            let oldest = records.sorted { lhs, rhs in
                if lhs.value.updatedAt != rhs.value.updatedAt {
                    return lhs.value.updatedAt < rhs.value.updatedAt
                }
                if lhs.value.createdAt != rhs.value.createdAt {
                    return lhs.value.createdAt < rhs.value.createdAt
                }
                return lhs.key.threadId < rhs.key.threadId
            }.prefix(overflow)
            for entry in oldest {
                records.removeValue(forKey: entry.key)
            }
        }
        return records.count != before
    }
}
