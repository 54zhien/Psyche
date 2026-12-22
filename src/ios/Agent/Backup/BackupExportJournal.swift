import Foundation

private let logger = AppLogger(category: "Backup")

/// Persistent staging + progress record for an export in flight, so a backup interrupted by suspension,
/// jetsam or a crash can be resumed instead of restarting from zero.
enum BackupExportJournal {

    private static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BackupExport", isDirectory: true)
    }

    private static var markerURL: URL {
        supportDir.appendingPathComponent("in-progress.json")
    }

    /// Staging directory for an export run.
    static func stagingRoot(backupId: String) -> URL {
        supportDir.appendingPathComponent("psychebak-\(backupId)", isDirectory: true)
    }

    /// What an interrupted export was doing, so it can be picked up again.
    struct Marker: Codable {
        var backupId: String
        var startedAt: Date
        /// The ORIGINAL cut-off.
        var snapshotAt: Date
        var categories: [String]
        var includeCredentials: Bool
        var maxFileBytes: Int64?
        /// Whether the interrupted run was producing an encrypted package.
        var encrypted: Bool
    }

    static func begin(_ marker: Marker) {
        do {
            try FileManager.default.createDirectory(at: supportDir,
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(marker).write(to: markerURL, options: .atomic)
        } catch {
            logger.warning("[Backup] couldn't write export marker: \(error.localizedDescription)")
        }
    }

    /// The export that never finished, if any.
    static func interrupted() -> Marker? {
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Marker.self, from: data)
    }

    /// Clear the marker and the staging tree after a clean finish.
    static func finish(backupId: String) {
        try? FileManager.default.removeItem(at: markerURL)
        try? FileManager.default.removeItem(at: stagingRoot(backupId: backupId))
    }

    // MARK: - Per-category completion

    private static func doneMarker(in staging: URL, category: BackupCategory) -> URL {
        staging.appendingPathComponent("\(category.rawValue).done")
    }

    /// Record that a category finished, along with the stats needed to rebuild the manifest without
    /// re-exporting it.
    static func markDone(_ category: BackupCategory, stat: BackupManifest.CategoryStat,
                         in staging: URL) {
        do {
            let encoder = JSONEncoder()
            try encoder.encode(stat).write(to: doneMarker(in: staging, category: category),
                                           options: .atomic)
        } catch {
            logger.warning("[Backup] couldn't mark \(category.rawValue) done: \(error.localizedDescription)")
        }
    }

    /// Stats for a category already completed in a previous attempt, if any.
    static func completedStat(_ category: BackupCategory,
                              in staging: URL) -> BackupManifest.CategoryStat? {
        guard let data = try? Data(contentsOf: doneMarker(in: staging, category: category))
        else { return nil }
        return try? JSONDecoder().decode(BackupManifest.CategoryStat.self, from: data)
    }

    /// Delete the per-category completion markers.
    static func clearDoneMarkers(in staging: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: staging.path)) ?? []
        where name.hasSuffix(".done") {
            try? fm.removeItem(at: staging.appendingPathComponent(name))
        }
    }

    /// Throw away the in-flight run's marker and staging.
    static func abandonInProgress() {
        guard let marker = interrupted() else { return }
        finish(backupId: marker.backupId)
    }

    // MARK: - Housekeeping

    /// [review I6] Delete abandoned staging trees and stale `tmp/` working directories at launch.
    static func sweepAbandoned() {
        let fm = FileManager.default
        let keep = interrupted().map { "psychebak-\($0.backupId)" }

        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: supportDir.path)) ?? [] {
            guard name.hasPrefix("psychebak-"), name != keep else { continue }
            try? fm.removeItem(at: supportDir.appendingPathComponent(name))
            removed += 1
        }

        let tmp = fm.temporaryDirectory
        let prefixes = ["psychebak-", "backup-", "restore-", "server-restore-"]
        let packageSuffix = "." + BackupFormat.fileExtension
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
        where prefixes.contains(where: name.hasPrefix) || name.hasSuffix(packageSuffix) {
            let url = tmp.appendingPathComponent(name)
            let bytes = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
                .totalFileAllocatedSize ?? 0
            try? fm.removeItem(at: url)
            removed += 1
            logger.info("[Backup] swept leftover \(name) (\(bytes) bytes)")
        }

        if removed > 0 {
            logger.info("[Backup] swept \(removed) abandoned staging director(ies)")
        }
    }
}
