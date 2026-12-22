import Foundation

private let logger = AppLogger(category: "Backup")

/// Crash-safety marker + persistent staging for a restore in flight (docs/backup-restore-design.md
/// §8.1, review finding B4).
enum BackupRestoreJournal {

    private static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("BackupRestore", isDirectory: true)
    }

    private static var markerURL: URL {
        supportDir.appendingPathComponent("in-progress.json")
    }

    /// Snapshot directory for one restore run.
    static func stagingRoot(runId: String) -> URL {
        supportDir.appendingPathComponent("rollback-\(runId)", isDirectory: true)
    }

    /// Every rollback staging directory currently on disk.
    static func allStagingRoots() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: supportDir.path)) ?? []
        return names.filter { $0.hasPrefix("rollback") }
            .map { supportDir.appendingPathComponent($0, isDirectory: true) }
    }

    struct Marker: Codable {
        var backupId: String
        var startedAt: Date
        var categories: [String]
    }

    static func begin(backupId: String, categories: [String]) {
        do {
            try FileManager.default.createDirectory(at: supportDir,
                                                    withIntermediateDirectories: true)
            let marker = Marker(backupId: backupId, startedAt: Date(), categories: categories)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(marker).write(to: markerURL, options: .atomic)
        } catch {
            logger.warning("[Restore] couldn't write in-progress marker: \(error.localizedDescription)")
        }
    }

    /// Clear the marker and this run's snapshot after a clean finish.
    static func finish(runId: String) {
        try? FileManager.default.removeItem(at: markerURL)
        try? FileManager.default.removeItem(at: stagingRoot(runId: runId))
    }

    /// A restore that never completed, if any.
    static func interrupted() -> Marker? {
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Marker.self, from: data)
    }

    /// Called at launch.
    @discardableResult
    static func reconcileAtLaunch() -> Marker? {
        guard let marker = interrupted() else {
            let fm = FileManager.default
            var swept = 0
            for root in allStagingRoots() {
                let bytes = (try? root.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
                    .totalFileAllocatedSize ?? 0
                try? fm.removeItem(at: root)
                swept += 1
                logger.info("[Restore] swept orphaned rollback staging (\(bytes) bytes)")
            }
            if swept > 0 {
                logger.info("[Restore] swept \(swept) orphaned rollback director(ies)")
            }
            return nil
        }
        logger.error("[Restore] previous restore did NOT complete: backupId=\(marker.backupId) startedAt=\(marker.startedAt) categories=\(marker.categories.joined(separator: ","))")

        let fm = FileManager.default
        var restored = 0
        for root in allStagingRoots() {
            for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let saved = root.appendingPathComponent(name, isDirectory: true)

                if name.hasSuffix(Self.fileSnapshotSidecarSuffix) {
                    guard let livePath = try? String(contentsOf: saved, encoding: .utf8),
                          !livePath.isEmpty else { continue }
                    let payload = root.appendingPathComponent(
                        String(name.dropLast(Self.fileSnapshotSidecarSuffix.count)))
                    guard fm.fileExists(atPath: payload.path) else { continue }
                    let live = URL(fileURLWithPath: livePath)
                    if fm.fileExists(atPath: live.path) {
                        if (try? fm.replaceItemAt(live, withItemAt: payload)) != nil { restored += 1 }
                    } else if (try? fm.moveItem(at: payload, to: live)) != nil {
                        restored += 1
                    }
                    continue
                }

                guard let liveData = try? Data(contentsOf: saved.appendingPathComponent(".live-path")),
                      let livePath = String(data: liveData, encoding: .utf8), !livePath.isEmpty
                else { continue }
                let live = URL(fileURLWithPath: livePath)
                if (try? atomicReplace(directory: saved, onto: live)) != nil { restored += 1 }
            }
            try? fm.removeItem(at: root)
        }
        logger.info("[Restore] launch reconcile: restored \(restored) snapshot(s)")
        try? fm.removeItem(at: markerURL)
        return marker
    }

    /// Suffix for the sidecar that records a FILE snapshot's live target.
    static let fileSnapshotSidecarSuffix = ".live-path-of"

    /// Replace `live` with `saved` without a window where neither exists.
    static func atomicReplace(directory saved: URL, onto live: URL) throws {
        let fm = FileManager.default
        let staged = live.deletingLastPathComponent()
            .appendingPathComponent(".restore-swap-\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: saved, to: staged)
        try? fm.removeItem(at: staged.appendingPathComponent(".live-path"))
        if fm.fileExists(atPath: live.path) {
            _ = try fm.replaceItemAt(live, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: live)
        }
    }
}
