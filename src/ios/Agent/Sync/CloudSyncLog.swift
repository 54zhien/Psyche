import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

extension Notification.Name {
    static let cloudSyncDidFetchChanges = Notification.Name("cloudSyncDidFetchChanges")
}

// MARK: - Sync Log

/// A single sync event for display in the Sync Log viewer.
struct SyncLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let direction: Direction
    let recordType: String
    let recordName: String
    let summary: String   // human-readable: session title, file name, skill name, etc.
    let detail: String
    let deviceName: String?

    enum Direction: String {
        case sent = "sent"
        case received = "received"
        case conflict = "conflict"
        case error = "error"
    }
}

/// Observable store of recent sync events (max 1000, newest first).
/// Persisted to disk in the Logs directory alongside app logs.
@MainActor
final class SyncLogStore: ObservableObject {
    static let shared = SyncLogStore()
    @Published var entries: [SyncLogEntry] = []
    private let maxEntries = 1000
    private let fileURL: URL

    private struct PersistEntry: Codable {
        let timestamp: Date
        let direction: String
        let recordType: String
        let recordName: String
        let summary: String?
        let detail: String
        let deviceName: String?
    }

    /// [T-ios27-scene-create-watchdog] Runs inside the `dispatch_once` for
    /// `CloudSyncEngine.shared`, so anything slow here blocks every later
    /// toucher of the singleton — including the main thread if it reaches this
    /// during scene creation, which the system kills at 10 s. The body does
    /// disk I/O (state read + JSON decode, legacy cache delete), so its logging
    /// is buffered: on iOS 27 an NSLog from inside a once token can itself park
    /// on a notification round trip. See AppLogger.withDeferredLogging.
    private init() {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let logsDir = library.appendingPathComponent("Logs")
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.fileURL = logsDir.appendingPathComponent("sync-log.json")
        self.entries = Self.load(from: fileURL)
    }

    func append(_ entry: SyncLogEntry) {
        guard LoggingManager.shared.isEnabled else { return }
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        saveToDisk()
    }

    func clear() {
        entries.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Export sync log as a sanitized plain-text report for sharing.
    /// Strips sensitive data: session titles are omitted, UUIDs are truncated,
    /// message content is never included. Safe for sharing with developers.
    func exportSanitizedReport() -> String {
        var lines: [String] = []
        lines.append("=== PsycheApp iCloud Sync Diagnostic Log ===")
        lines.append("Exported: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Entries: \(entries.count)")
        lines.append("")
        lines.append("This log does not contain message content, session text,")
        lines.append("API keys, or other sensitive data. It is safe to share")
        lines.append("with developers for diagnosing iCloud sync issues.")
        lines.append(String(repeating: "=", count: 50))
        lines.append("")

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = .current

        for entry in entries.reversed() {   // oldest first for readability
            let dir = entry.direction.rawValue.uppercased().padding(toLength: 8, withPad: " ", startingAt: 0)
            let time = df.string(from: entry.timestamp)
            let type = entry.recordType

            // Sanitize: truncate record IDs, redact session titles
            let safeId = sanitizeRecordName(entry.recordName)
            let safeSummary = sanitizeSummary(entry.summary, recordType: entry.recordType)
            let device = entry.deviceName ?? "-"

            var line = "[\(time)] \(dir) \(type) \(safeId)"
            if !safeSummary.isEmpty { line += " | \(safeSummary)" }
            line += " | device=\(device)"

            // Include error/conflict details (these are CKError messages, not user data)
            if entry.direction == .error || entry.direction == .conflict {
                line += " | \(entry.detail)"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Truncate UUIDs in record names to 8-char prefix.
    private func sanitizeRecordName(_ name: String) -> String {
        // "Session:ABC12345-6789-..." → "Session:ABC12345..."
        guard let colonIdx = name.firstIndex(of: ":") else {
            return String(name.prefix(12)) + (name.count > 12 ? "..." : "")
        }
        let idPart = name[name.index(after: colonIdx)...]
        return String(name[...colonIdx]) + String(idPart.prefix(8)) + (idPart.count > 8 ? "..." : "")
    }

    /// Redact user-generated content from summaries.
    private func sanitizeSummary(_ summary: String, recordType: String) -> String {
        switch recordType {
        case "Session":
            return "(session)"            // session titles may contain private info
        case "Message":
            return "(message)"
        case "CompactMarker":
            return "(compact)"
        case "Skill":
            return summary                // skill names are not sensitive
        case "ProviderConfig", "EnvVar":
            return summary                // "provider-config" / "env-vars" — safe labels
        case "SyncDevice":
            return summary                // device names — needed for diagnosis
        default:
            if recordType.hasPrefix("Delete:") {
                return sanitizeSummary(summary, recordType: String(recordType.dropFirst("Delete:".count)))
            }
            return String(summary.prefix(20))
        }
    }

    private func saveToDisk() {
        let persisted = entries.map { PersistEntry(
            timestamp: $0.timestamp, direction: $0.direction.rawValue,
            recordType: $0.recordType, recordName: $0.recordName,
            summary: $0.summary, detail: $0.detail, deviceName: $0.deviceName
        )}
        if let data = try? JSONEncoder().encode(persisted) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func load(from url: URL) -> [SyncLogEntry] {
        guard let data = try? Data(contentsOf: url),
              let persisted = try? JSONDecoder().decode([PersistEntry].self, from: data) else { return [] }
        return persisted.compactMap { p in
            guard let dir = SyncLogEntry.Direction(rawValue: p.direction) else { return nil }
            return SyncLogEntry(
                timestamp: p.timestamp, direction: dir,
                recordType: p.recordType, recordName: p.recordName,
                summary: p.summary ?? "", detail: p.detail, deviceName: p.deviceName
            )
        }
    }
}

/// Thread-safe container for pre-built CKRecords, shared between MainActor and nonisolated delegate callbacks.
@available(iOS 17.0, *)
final class PendingRecordChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [CKRecord] = []
    private var deleteIDs: [CKRecord.ID] = []

    func append(records newRecords: [CKRecord], deleteIDs newDeleteIDs: [CKRecord.ID] = []) {
        lock.lock()
        records.append(contentsOf: newRecords)
        deleteIDs.append(contentsOf: newDeleteIDs)
        lock.unlock()
    }

    func appendRecord(_ record: CKRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }

    /// Returns the set of recordNames currently queued. Used to avoid building duplicates.
    func queuedRecordNames() -> Set<String> {
        lock.lock()
        let names = Set(records.map { $0.recordID.recordName })
        lock.unlock()
        return names
    }

    /// Take all pending changes (deduplicated) and clear the buffer. Safe to call from any isolation context.
    func takeAll() -> (records: [CKRecord], deleteIDs: [CKRecord.ID]) {
        lock.lock()
        // Deduplicate by recordID — keep the last occurrence (most recent data)
        var seen = Set<CKRecord.ID>()
        var deduped: [CKRecord] = []
        for record in records.reversed() {
            if seen.insert(record.recordID).inserted {
                deduped.append(record)
            }
        }
        let uniqueDeleteIDs = Array(Set(deleteIDs))
        records = []
        deleteIDs = []
        lock.unlock()
        return (deduped, uniqueDeleteIDs)
    }
}

