import Foundation

private let logger = AppLogger(category: "Backup")

/// Walks a directory tree into the package: content into the blob store, structure into
/// `files.index.jsonl`.
struct BackupFileTreeExporter {
    let blobStore: BackupBlobStore
    let fileIndex: BackupFileIndexWriter

    /// Snapshot cut-off (review S7 / snapshot task).
    var snapshotAt: Date = .distantFuture

    struct Result {
        var filesIncluded = 0
        var filesSkipped = 0
        var bytesIncluded: Int64 = 0
        var directories = 0
        /// [review S9] Subset of `filesSkipped` that was excluded because it lives in iCloud and is not on this
        /// device.
        var filesNotDownloaded = 0
        /// Files excluded because they were modified after the snapshot cut-off.
        var filesAfterSnapshot = 0
    }

    /// True for anything that is itself a backup artifact - a delivered `.psychebak` package, or the
    /// directory they are delivered into.
    private func isBackupArtifact(relativePath rel: String) -> Bool {
        if rel.hasSuffix("." + BackupFormat.fileExtension) { return true }
        let first = rel.split(separator: "/").first.map(String.init)
        return first == BackupDelivery.backupsDirectoryName
    }

    /// [review S9] Outcome of trying to materialise an iCloud/FileProvider placeholder before packaging it.
    enum DownloadOutcome {
        /// Local file, or already downloaded - package it normally.
        case ready
        /// Still a placeholder.
        case notDownloaded(size: Int64)
    }

    /// Ensure a file's real bytes are present locally, or report that they are not.
    private func ensureLocallyAvailable(_ url: URL) -> DownloadOutcome {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey,
                                         .ubiquitousItemDownloadingStatusKey,
                                         .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isUbiquitousItem == true else {
            return .ready
        }
        if values.ubiquitousItemDownloadingStatus == .current { return .ready }

        let logicalSize = values.fileSize.map(Int64.init) ?? 0

        do {
            try MountedFolderCoordinator.ensureDownloaded(url)
        } catch {
            logger.warning("[Backup] iCloud download failed/timed out for \(url.lastPathComponent): \(error.localizedDescription)")
            return .notDownloaded(size: logicalSize)
        }

        let after = try? url.resourceValues(forKeys: keys)
        if after?.ubiquitousItemDownloadingStatus == .current { return .ready }
        return .notDownloaded(size: after?.fileSize.map(Int64.init) ?? logicalSize)
    }

    /// Export everything under `root`.
    @discardableResult
    func export(root: URL,
                logicalPrefix: String,
                category: BackupCategory,
                sessionId: String? = nil) throws -> Result {
        var result = Result()
        let fm = FileManager.default

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return result
        }

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return result }

        var scanned = 0

        for case let url as URL in enumerator {
            scanned += 1
            if scanned % 32 == 0 { try Task.checkCancellation() }

            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            let rel = url.path.hasPrefix(root.path + "/")
                ? String(url.path.dropFirst(root.path.count + 1))
                : url.lastPathComponent
            let logicalPath = "\(logicalPrefix)/\(rel)"

            if isBackupArtifact(relativePath: rel) {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                logger.info("[Backup] skipping backup artifact inside \(category.rawValue): \(rel)")
                continue
            }

            if values?.isDirectory == true {
                fileIndex.write(.directory(path: logicalPath, category: category))
                result.directories += 1
                continue
            }
            guard values?.isRegularFile == true else { continue }

            if snapshotAt != .distantFuture,
               let mtime = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                   .contentModificationDate,
               mtime > snapshotAt {
                result.filesAfterSnapshot += 1
                continue
            }

            if case .notDownloaded(let logicalSize) = ensureLocallyAvailable(url) {
                logger.warning("[Backup] skip (not downloaded from iCloud) \(logicalPath) logicalSize=\(logicalSize)")
                fileIndex.write(.notDownloaded(path: logicalPath, size: logicalSize,
                                               category: category))
                result.filesSkipped += 1
                result.filesNotDownloaded += 1
                continue
            }

            BackupMemoryGovernor.shared.throttleIfNeeded(context: "fileTree \(category.rawValue)")
            autoreleasepool { () -> Void in
            do {
                let outcome = try blobStore.addFile(at: url, logicalPath: logicalPath,
                                                    sessionId: sessionId)
                switch outcome {
                case .stored(let sha, let size), .duplicate(let sha, let size):
                    fileIndex.write(.file(path: logicalPath, size: size,
                                          sha256: sha, category: category))
                    result.filesIncluded += 1
                    result.bytesIncluded += size
                case .skippedTooLarge(let size):
                    fileIndex.write(.sizeSkipped(path: logicalPath, size: size,
                                                 category: category))
                    result.filesSkipped += 1
                }
            } catch {
                logger.warning("[Backup] unreadable file \(logicalPath): \(error.localizedDescription)")
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
                fileIndex.write(BackupFileIndexEntry(
                    path: logicalPath, size: size, sha256: nil,
                    category: category.rawValue, skipped: "unreadable", isDirectory: nil))
                result.filesSkipped += 1
            }
            }
        }
        return result
    }
}

/// Buffered writer for `files.index.jsonl`.
final class BackupFileIndexWriter {
    private let url: URL
    private var handle: FileHandle?
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private(set) var count = 0

    init(url: URL) {
        self.url = url
    }

    func write(_ entry: BackupFileIndexEntry) {
        do {
            if handle == nil {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                handle = try FileHandle(forWritingTo: url)
                try handle?.seekToEnd()
            }
            var line = try encoder.encode(entry)
            line.append(0x0A)
            try handle?.write(contentsOf: line)
            count += 1
        } catch {
            logger.error("[Backup] files.index write failed for \(entry.path): \(error.localizedDescription)")
        }
    }

    func close() {
        try? handle?.close()
        handle = nil
    }
}
