//
//  MountedFolderCoordinator.swift
//  Psyche
//

import Foundation

private let coordLog = AppLogger(category: "MountedFolderCoordinator")

enum MountedFolderCoordinator {
    /// iCloud download wait timeout for placeholder files.
    private static let downloadTimeout: TimeInterval = 8

    // MARK: - Mount detection

    /// Returns true if `url` resolves to a location under any active mount.
    static func isUnderMount(_ url: URL) -> Bool {
        mountRoot(for: url) != nil
    }

    /// Returns true if `url` is under any active mount that was probed as read-only at add time.
    static func isUnderReadOnlyMount(_ url: URL) -> Bool {
        let entries = mountSnapshot()
        let candidates = comparablePaths(for: url)
        for entry in entries where entry.readOnly {
            if candidates.contains(where: { pathIsAtOrUnder($0, root: entry.path) }) {
                return true
            }
        }
        return false
    }

    /// Candidate path spellings for `url` to compare against mount roots.
    private static func comparablePaths(for url: URL) -> [String] {
        let standardized = url.standardized.path
        guard !Thread.isMainThread else { return [standardized] }
        let resolved = url.resolvingSymlinksInPath().standardized.path
        return resolved == standardized ? [standardized] : [standardized, resolved]
    }

    /// True if `path` is the mount root itself or lives beneath it, with the prefix test aligned to a
    /// directory boundary.
    private static func pathIsAtOrUnder(_ path: String, root: String) -> Bool {
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    /// Fetch the mount snapshot, hopping to the main actor only when needed.
    private static func mountSnapshot() -> [(path: String, readOnly: Bool)] {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { Self.readOnlyMountSnapshot() }
        }
        var snapshot: [(path: String, readOnly: Bool)] = []
        DispatchQueue.main.sync { snapshot = Self.readOnlyMountSnapshot() }
        return snapshot
    }

    /// Returns true if `linuxPath` (a `/var/psyche/mounts/<name>/...` path from the iSH namespace) is under
    /// a mount entry that is effectively read-only.
    static func isLinuxPathUnderReadOnlyMount(_ linuxPath: String) -> Bool {
        let prefix = AIChatViewModel.psycheMountsLinuxDir + "/"
        guard linuxPath.hasPrefix(prefix) else { return false }
        let rest = linuxPath.dropFirst(prefix.count)
        let name = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map(String.init) ?? String(rest)
        guard !name.isEmpty else { return false }

        let entries: [MountedFolderEntry]
        if Thread.isMainThread {
            entries = MainActor.assumeIsolated { MountedFoldersManager.shared.entries }
        } else {
            var snapshot: [MountedFolderEntry] = []
            DispatchQueue.main.sync { snapshot = MountedFoldersManager.shared.entries }
            entries = snapshot
        }
        guard let entry = entries.first(where: { $0.name == name }) else { return false }
        return !entry.effectiveWritable
    }

    @MainActor
    private static func readOnlyMountSnapshot() -> [(path: String, readOnly: Bool)] {
        let manager = MountedFoldersManager.shared
        return manager.entries.compactMap { entry in
            guard let path = manager.canonicalPath(for: entry.id) else { return nil }
            return (path: path, readOnly: !entry.effectiveWritable)
        }
    }

    /// Returns the resolved host root URL of the mount containing `url`, or nil.
    static func mountRoot(for url: URL) -> URL? {
        let candidates = comparablePaths(for: url)

        let roots: [(url: URL, path: String)]
        if Thread.isMainThread {
            roots = MainActor.assumeIsolated { Self.activeMountRoots() }
        } else {
            var snapshot: [(url: URL, path: String)] = []
            DispatchQueue.main.sync { snapshot = Self.activeMountRoots() }
            roots = snapshot
        }

        for root in roots {
            if candidates.contains(where: { pathIsAtOrUnder($0, root: root.path) }) {
                return root.url
            }
        }
        return nil
    }

    @MainActor
    private static func activeMountRoots() -> [(url: URL, path: String)] {
        let manager = MountedFoldersManager.shared
        return manager.entries.compactMap { entry in
            guard let url = manager.resolvedURL(for: entry.id),
                  let path = manager.canonicalPath(for: entry.id) else { return nil }
            return (url: url, path: path)
        }
    }

    // MARK: - iCloud download

    /// Intentionally a no-op.
    static func prefetchIfNeeded(at directory: URL) {
    }

    /// Ensure a single ubiquitous item is fully downloaded.
    static func ensureDownloaded(_ url: URL) throws {
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isUbiquitousItem == true else { return }
        if values.ubiquitousItemDownloadingStatus == .current { return }

        try FileManager.default.startDownloadingUbiquitousItem(at: url)

        if Thread.isMainThread {
            return
        }

        let deadline = Date().addingTimeInterval(downloadTimeout)
        while Date() < deadline {
            let v = try url.resourceValues(forKeys: keys)
            if v.ubiquitousItemDownloadingStatus == .current { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw NSError(
            domain: "MountedFolderCoordinator",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: AppLocalized("Timed out downloading file from iCloud.")]
        )
    }

    // MARK: - Read-only enforcement

    /// Error thrown when a write operation is attempted on a read-only mount.
    struct ReadOnlyMountError: LocalizedError {
        let url: URL
        var errorDescription: String? {
            String(
                format: AppLocalized("This location is inside a read-only mounted folder and cannot be modified: %@"),
                url.lastPathComponent
            )
        }
    }

    /// Throws `ReadOnlyMountError` if the URL lives under a read-only mount.
    static func requireWritable(_ url: URL) throws {
        if isUnderReadOnlyMount(url) {
            throw ReadOnlyMountError(url: url)
        }
    }

    // MARK: - Coordinated file operations

    /// Delete an item, using NSFileCoordinator if the path is inside a mount.
    static func remove(at url: URL) throws {
        try requireWritable(url)
        if isUnderMount(url) {
            var coordError: NSError?
            var innerError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url,
                                           options: .forDeleting,
                                           error: &coordError) { target in
                do { try FileManager.default.removeItem(at: target) }
                catch { innerError = error }
            }
            if let coordError { throw coordError }
            if let innerError { throw innerError }
            return
        }
        try FileManager.default.removeItem(at: url)
    }

    /// Move an item, coordinating both src and dst when either is under a mount.
    static func move(from src: URL, to dst: URL) throws {
        try requireWritable(src)
        try requireWritable(dst)
        let srcMounted = isUnderMount(src)
        let dstMounted = isUnderMount(dst)
        if !srcMounted && !dstMounted {
            try FileManager.default.moveItem(at: src, to: dst)
            return
        }
        var coordError: NSError?
        var innerError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            writingItemAt: src, options: .forMoving,
            writingItemAt: dst, options: .forReplacing,
            error: &coordError
        ) { srcNew, dstNew in
            do { try FileManager.default.moveItem(at: srcNew, to: dstNew) }
            catch { innerError = error }
        }
        if let coordError { throw coordError }
        if let innerError { throw innerError }
    }

    /// Copy an item, coordinating both src and dst when either is under a mount.
    static func copy(from src: URL, to dst: URL) throws {
        try requireWritable(dst)
        let srcMounted = isUnderMount(src)
        let dstMounted = isUnderMount(dst)
        if !srcMounted && !dstMounted {
            try FileManager.default.copyItem(at: src, to: dst)
            return
        }
        if srcMounted { try ensureDownloaded(src) }

        var coordError: NSError?
        var innerError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: src, options: [.withoutChanges],
            writingItemAt: dst, options: .forReplacing,
            error: &coordError
        ) { srcNew, dstNew in
            do { try FileManager.default.copyItem(at: srcNew, to: dstNew) }
            catch { innerError = error }
        }
        if let coordError { throw coordError }
        if let innerError { throw innerError }
    }

    /// Write `data` to `url`, coordinating if the target is under a mount.
    static func write(_ data: Data, to url: URL) throws {
        try requireWritable(url)
        if isUnderMount(url) {
            var coordError: NSError?
            var innerError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url,
                                           options: .forReplacing,
                                           error: &coordError) { target in
                do { try data.write(to: target, options: .atomic) }
                catch { innerError = error }
            }
            if let coordError { throw coordError }
            if let innerError { throw innerError }
            return
        }
        try data.write(to: url, options: .atomic)
    }

    /// Read `Data` from `url`, ensuring iCloud download + coordinating if under a mount.
    static func read(at url: URL) throws -> Data {
        if isUnderMount(url) {
            try ensureDownloaded(url)
            var coordError: NSError?
            var innerError: Error?
            var out = Data()
            NSFileCoordinator().coordinate(readingItemAt: url,
                                           options: [.withoutChanges],
                                           error: &coordError) { target in
                do { out = try Data(contentsOf: target) }
                catch { innerError = error }
            }
            if let coordError { throw coordError }
            if let innerError { throw innerError }
            return out
        }
        return try Data(contentsOf: url)
    }
}
