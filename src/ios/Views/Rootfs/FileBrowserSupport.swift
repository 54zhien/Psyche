//
//  FileBrowserSupport.swift
//  PsycheApp (split from FileBrowserView.swift)
//

import Foundation
import SwiftUI
import UIKit

// MARK: - View Model

class FileBrowserViewModel: ObservableObject {
    @Published var items: [FileItem] = []
    @Published var isLoading = false
    @Published var showError = false
    @Published var errorMessage = ""
    @Published private(set) var loadFailure: String?
    @Published var pathComponents: [String] = []

    var sortKey: FileSortKey = .name
    var sortAscending: Bool = true
    var foldersFirst: Bool = true
    /// When false, entries whose name starts with `.` are hidden from the
    /// listing (Unix convention). Toggled by the Settings entry in the
    /// sort menu; persisted by the SwiftUI side via `@AppStorage`.
    var showHidden: Bool = false
    private var rawItems: [FileItem] = []
    private var loadGeneration = UUID()

    let rootPath: URL
    let rootLabel: String
    private var currentPath: URL
    private var pathHistory: [URL] = []

    var canGoBack: Bool {
        currentPath.path != rootPath.path
    }

    var currentDisplayPath: String {
        pathComponents.dropFirst().reduce(rootLabel) { join($0, $1) }
    }

    init(rootPath: URL, initialPath: URL? = nil, rootLabel: String? = nil) {
        // Use standardized (not resolvingSymlinks) to normalize trailing slashes etc.
        self.rootPath = rootPath.standardized
        self.rootLabel = rootLabel ?? rootPath.lastPathComponent
        if let initialPath = initialPath?.standardized,
           initialPath.path.hasPrefix(self.rootPath.path) {
            self.currentPath = initialPath
        } else {
            self.currentPath = self.rootPath
        }
        updatePathComponents()
        loadItems()
    }

    func loadItems() {
        isLoading = true
        loadFailure = nil
        let generation = UUID()
        loadGeneration = generation
        let directory = currentPath
        let includeHidden = showHidden

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                // Resolve symlinks so contentsOfDirectory works on bind-mounted dirs
                // (e.g. /var/psyche/attachments -> Library/PsycheChat/...)
                let resolvedPath = directory.resolvingSymlinksInPath()
                // Note: we deliberately do NOT bulk-prefetch iCloud placeholder
                // files here. A large iCloud folder could contain thousands of
                // files, and kicking off that many simultaneous downloads just
                // to display file sizes is a bandwidth/storage hazard. Files
                // are downloaded on demand when the user opens them.
                // Drop FileManager's `.skipsHiddenFiles` option: it filters by
                // the macOS hidden flag AND dotfiles together, with no
                // user-toggleable override. The "Show Hidden Files" toggle
                // owns this decision now — we pull the full directory and
                // filter dotfiles ourselves when `showHidden == false`.
                let contents = try FileManager.default.contentsOfDirectory(
                    at: resolvedPath,
                    includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                    options: []
                )

                let fileItems = contents.compactMap { url -> FileItem? in
                    if !includeHidden && url.lastPathComponent.hasPrefix(".") {
                        return nil
                    }
                    return FileItem(url: url)
                }

                DispatchQueue.main.async {
                    guard let self, self.loadGeneration == generation else { return }
                    self.rawItems = fileItems
                    self.applySort()
                    self.isLoading = false
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.loadGeneration == generation else { return }
                    self.rawItems = []
                    self.items = []
                    self.loadFailure = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    func updateSort(key: FileSortKey, ascending: Bool, foldersFirst: Bool) {
        self.sortKey = key
        self.sortAscending = ascending
        self.foldersFirst = foldersFirst
        applySort()
    }

    func applySort() {
        let key = sortKey
        let ascending = sortAscending
        let foldersFirst = self.foldersFirst
        items = rawItems.sorted { a, b in
            if foldersFirst, a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            let order: ComparisonResult
            switch key {
            case .name:
                order = a.name.localizedCaseInsensitiveCompare(b.name)
            case .modified:
                let da = a.modificationDate ?? .distantPast
                let db = b.modificationDate ?? .distantPast
                order = da == db ? a.name.localizedCaseInsensitiveCompare(b.name)
                                 : (da < db ? .orderedAscending : .orderedDescending)
            case .size:
                if a.size == b.size {
                    order = a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    order = a.size < b.size ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let ka = a.isDirectory ? "" : a.url.pathExtension.lowercased()
                let kb = b.isDirectory ? "" : b.url.pathExtension.lowercased()
                if ka == kb {
                    order = a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    order = ka.localizedCaseInsensitiveCompare(kb)
                }
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    func deleteItem(_ item: FileItem) {
        let fm = FileManager.default
        do {
            // Remove the item (or symlink) at the logical path.
            // Use the path relative to currentPath to ensure we hit the right file
            // in case the URL was resolved differently.
            let logicalURL = FileBrowserLinkSafety.entryURL(in: currentPath, named: item.name)
            let removedURL: URL
            if item.isSymlink || FileBrowserLinkSafety.isLink(at: logicalURL) {
                // The link itself may be dangling, so fileExists is unsuitable.
                // Enforce mount permissions before unlinking only this entry.
                try MountedFolderCoordinator.requireWritable(logicalURL)
                try removeLink(at: logicalURL)
                if let linux = linuxPath(for: logicalURL) {
                    RootfsManager.shared.removeFakefsPath(linux)
                    Self.signalFileProviderParent(forLinuxPath: linux)
                }
                loadItems()
                return
            } else if fm.fileExists(atPath: logicalURL.path) {
                try MountedFolderCoordinator.remove(at: logicalURL)
                removedURL = logicalURL
            } else {
                try MountedFolderCoordinator.remove(at: item.url)
                removedURL = item.url
            }
            if let linux = linuxPath(for: removedURL) {
                RootfsManager.shared.removeFakefsPath(linux)
                // If the deleted file lived under one of the FileProvider-exposed
                // trees (/var/psyche/{shared,skills,memory}/...), the Files app has
                // a cached enumeration of the parent folder that is now stale.
                // The underlying storage is a bind mount into the App Group
                // container, so the file is already gone from disk — we just need
                // to tell the FileProvider to re-enumerate the parent.
                Self.signalFileProviderParent(forLinuxPath: linux)
            }
            // iCloud Sync: if the removed file lives under a session's
            // workspace tree (Library/PsycheChat/psyche/<sid>/...), queue
            // a SessionFile cloud-delete so peers stop seeing it.
            Self.queueSessionFileCloudDelete(forRemovedURL: removedURL)
            loadItems()
        } catch {
            errorMessage = "Cannot delete \"\(item.name)\": \(error.localizedDescription)"
            showError = true
        }
    }

    private func removeLink(at url: URL) throws {
        let parent = url.deletingLastPathComponent()
        guard MountedFolderCoordinator.isUnderMount(parent) else {
            try FileBrowserLinkSafety.removeLink(at: url)
            return
        }
        // Coordinate the parent directory. The coordinator must never replace
        // the link URL with its target for the actual unlink operation.
        var coordinationError: NSError?
        var removalError: Error?
        NSFileCoordinator().coordinate(writingItemAt: parent, options: .forMerging,
                                       error: &coordinationError) { coordinatedParent in
            let entry = coordinatedParent.appendingPathComponent(url.lastPathComponent)
            do { try FileBrowserLinkSafety.removeLink(at: entry) }
            catch { removalError = error }
        }
        if let coordinationError { throw coordinationError }
        if let removalError { throw removalError }
    }

    /// Maps a Linux path under `/var/psyche/{shared,skills,memory}/...` to the
    /// parent-folder identifier used by the FileProvider extension, and asks the
    /// system to re-enumerate that folder so the Files app drops the stale entry.
    /// Linux paths outside those three trees are not exposed by the FileProvider
    /// and are skipped.
    private static let fileProviderExposedRoots: [String: NSFileProviderItemIdentifier] = [
        "/var/psyche/shared":  NSFileProviderItemIdentifier("shared"),
        "/var/psyche/skills":  NSFileProviderItemIdentifier("skills"),
        "/var/psyche/memory":  NSFileProviderItemIdentifier("memory"),
    ]

    private static func signalFileProviderParent(forLinuxPath linux: String) {
        var parentID: NSFileProviderItemIdentifier? = nil
        for (linuxRoot, rootID) in fileProviderExposedRoots {
            // Exact match: deleting the top-level folder itself signals the root.
            if linux == linuxRoot {
                parentID = .rootContainer
                break
            }
            let prefix = linuxRoot + "/"
            guard linux.hasPrefix(prefix) else { continue }
            let relative = String(linux.dropFirst(prefix.count))
            // Derive the parent directory inside the exposed tree.
            let parentRelative = (relative as NSString).deletingLastPathComponent
            if parentRelative.isEmpty {
                // File sits directly under the exposed root (e.g. shared/foo.txt)
                parentID = rootID
            } else {
                // File sits in a nested folder (e.g. shared/sub/foo.txt)
                parentID = NSFileProviderItemIdentifier("\(rootID.rawValue)/\(parentRelative)")
            }
            break
        }
        guard let targetID = parentID else { return }

        let domainIdentifier = NSFileProviderDomainIdentifier("com.psyche.app.files")
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, _ in
            guard let domain = domains.first(where: { $0.identifier == domainIdentifier }) else {
                return
            }
            NSFileProviderManager(for: domain)?.signalEnumerator(for: targetID) { _ in }
        }
    }

    /// If `removedURL` lives inside a session's per-session psyche directory
    /// (`Library/PsycheChat/psyche/<sid>/<subdir>/<rel>`), queue a SessionFile
    /// cloud-delete so peer devices stop seeing the file. Silent when the URL
    /// is outside any session tree (e.g. shared/skills/memory deletes — those
    /// are not SessionFile-scoped) or when sync isn't configured.
    private static func queueSessionFileCloudDelete(forRemovedURL removedURL: URL) {
        let baseURL = ChatStore.shared.psycheBaseURL
            .resolvingSymlinksInPath().standardized
        let removed = removedURL.resolvingSymlinksInPath().standardized
        let basePath = baseURL.path
        let removedPath = removed.path
        let prefix = basePath + "/"
        guard removedPath.hasPrefix(prefix) else { return }

        let after = String(removedPath.dropFirst(prefix.count))
        // Layout: "<sid>/<subdir>/<rest>". Need at least sid + subdir + 1
        // path component to constitute a SessionFile recordId.
        let parts = after.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return }
        let sid = String(parts[0])
        let rel = String(parts[1])
        guard !sid.isEmpty, !rel.isEmpty else { return }

        // Only the session-scoped subdirs are SessionFiles. Filter early
        // so global trees (memory/skills/shared) and stray dirs don't
        // produce phantom cloud deletes.
        let firstSlash = rel.firstIndex(of: "/")
        let subdir: String = firstSlash.map { String(rel[..<$0]) } ?? rel
        let scoped: Set<String> = ["workspace", "attachments", "browser", "offloads"]
        guard scoped.contains(subdir) else { return }

        let traceLogger = AppLogger(category: "SessionFileTracker")
        traceLogger.info("[SessionFileTracker] FileBrowser delete → cloud delete queued: sid=\(sid.prefix(8)) rel=\(rel.prefix(80))")
        Task.detached(priority: .utility) {
            await ChatStore.shared.markSessionFileForCloudDeletion(
                sessionId: sid, relPath: rel)
            // Drain any tracker entry for the same path so a stale
            // upsert event recorded just before the user-driven delete
            // doesn't race the explicit op=delete row we just queued.
            _ = await SessionFileChangeTracker.shared.drainSession(sid)
            if #available(iOS 17.0, *) {
                await MainActor.run { SyncCore.shared.scheduleSend() }
            }
        }
    }

    /// Emit an `[FPSyncTrace]` line describing a host-filesystem write/copy/move
    /// that lands inside one of the three FileProvider-exposed roots
    /// (shared/skills/memory). Stays silent for writes outside those trees so
    /// the log doesn't get noisy when the user is just browsing the rootfs.
    /// Filenames are deliberately omitted — only structural info is logged.
    static func tracePotentialFPWrite(op: String, destURL: URL, srcURL: URL? = nil) {
        let fm = FileManager.default
        let dest = destURL.resolvingSymlinksInPath().standardized.path
        let roots: [(String, URL)] = [
            ("shared", AIChatViewModel.psycheSharedPersistentDir),
            ("skills", AIChatViewModel.psycheSkillsPersistentDir),
            ("memory", AIChatViewModel.psycheMemoryPersistentDir),
        ]
        for (key, rootURL) in roots {
            let rootPath = rootURL.resolvingSymlinksInPath().standardized.path
            guard dest == rootPath || dest.hasPrefix(rootPath + "/") else { continue }
            let depth: Int = {
                if dest == rootPath { return 0 }
                let rel = String(dest.dropFirst(rootPath.count + 1))
                return rel.split(separator: "/").count
            }()
            let exists = fm.fileExists(atPath: dest)
            let size = (try? fm.attributesOfItem(atPath: dest)[.size] as? UInt64) ?? 0
            AppLogger(category: "FPSyncTrace").info("[FPSyncTrace] FileBrowser op=\(op) root=\(key) depth=\(depth) bytes=\(size) exists=\(exists)")
            return
        }
    }

    @discardableResult
    func moveItem(_ item: FileItem, to destinationDir: URL) -> Bool {
        let fm = FileManager.default
        let resolvedDest = destinationDir.resolvingSymlinksInPath()
        let destURL = resolvedDest.appendingPathComponent(item.name)
        do {
            if fm.fileExists(atPath: destURL.path) {
                errorMessage = "A file named \"\(item.name)\" already exists in the destination."
                showError = true
                return false
            }
            let srcURL = currentPath.resolvingSymlinksInPath().appendingPathComponent(item.name)
            try MountedFolderCoordinator.move(from: srcURL, to: destURL)
            if let srcLinux = linuxPath(for: srcURL) {
                RootfsManager.shared.removeFakefsPath(srcLinux)
            }
            RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: destURL)
            Self.tracePotentialFPWrite(op: "move", destURL: destURL, srcURL: srcURL)
            loadItems()
            return true
        } catch {
            errorMessage = "Cannot move \"\(item.name)\": \(error.localizedDescription)"
            showError = true
            return false
        }
    }

    @discardableResult
    func copyItem(_ item: FileItem, to destinationDir: URL) -> Bool {
        let fm = FileManager.default
        let resolvedDest = destinationDir.resolvingSymlinksInPath()
        let destURL = resolvedDest.appendingPathComponent(item.name)
        do {
            if fm.fileExists(atPath: destURL.path) {
                errorMessage = "A file named \"\(item.name)\" already exists in the destination."
                showError = true
                return false
            }
            let srcURL = currentPath.resolvingSymlinksInPath().appendingPathComponent(item.name)
            try MountedFolderCoordinator.copy(from: srcURL, to: destURL)
            RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: destURL)
            Self.tracePotentialFPWrite(op: "copy", destURL: destURL, srcURL: srcURL)
            loadItems()
            return true
        } catch {
            errorMessage = "Cannot copy \"\(item.name)\": \(error.localizedDescription)"
            showError = true
            return false
        }
    }

    func displayPath(for url: URL) -> String {
        // [T-ios-copy-abs-path-varpsyche-rooted] Primary path: reconstruct the
        // guest path from `currentPath` (the LOGICAL, un-symlink-resolved
        // directory we're browsing, e.g. `.../data/var/psyche/browser`) + the
        // item's filename, relative to `rootPath`.
        //
        // Why this is the reliable source: `loadItems()` lists
        // `currentPath.resolvingSymlinksInPath()`, so each `item.url` is already
        // symlink-RESOLVED. For a bind-mounted subdir like `/var/psyche/browser`
        // (an APFS symlink → `.../Library/PsycheChat/psyche/<sid>/browser`) the
        // resolved item URL lands OUTSIDE the rootfs `data/` tree, so BOTH the
        // resolved-prefix and raw-prefix checks below miss and the function fell
        // through to `url.lastPathComponent` — copying just the filename
        // (`0419….jpg`) instead of `/var/psyche/browser/0419….jpg`.
        // `currentPath` is never symlink-resolved (init standardizes; navigateTo
        // appends names), so `currentPath` relative to `rootPath` is always the
        // true guest directory regardless of bind mounts.
        let rawRootEarly = rootPath.standardized.path
        let curStd = currentPath.standardized.path
        if curStd == rawRootEarly || curStd.hasPrefix(rawRootEarly + "/") {
            let relDir = String(curStd.dropFirst(rawRootEarly.count))   // "" or "/var/psyche/browser"
            let full = join(rootLabel, relDir)
            return join(full, url.lastPathComponent)
        }
        // [T-ios-copy-abs-path-fullpath] Fallbacks (kept for any item URL not
        // under currentPath). `item.url` is symlink-RESOLVED; compare in the
        // resolved namespace so the prefix matches.
        let rootStd = rootPath.resolvingSymlinksInPath().standardized.path
        let urlStd = url.resolvingSymlinksInPath().standardized.path
        if urlStd.hasPrefix(rootStd) {
            return join(rootLabel, String(urlStd.dropFirst(rootStd.count)))
        }
        // [T-ios-copy-abs-path-fullpath] Bind-mounted subtrees (attachments →
        // PsycheChat container) resolve OUTSIDE the rootfs `data/` tree, so the
        // resolved prefix check above won't match them. Fall back to the
        // UN-resolved namespace: the listing keeps the logical `/var/psyche/…`
        // path on the URL before symlink resolution would diverge.
        let rawRoot = rootPath.standardized.path
        let rawURL = url.standardized.path
        if rawURL.hasPrefix(rawRoot) {
            return join(rootLabel, String(rawURL.dropFirst(rawRoot.count)))
        }
        // Last resort: at least keep the filename rather than returning an
        // empty string. This should be unreachable for files listed here.
        return url.lastPathComponent
    }

    /// [T-ios-copy-abs-path-fullpath] Join the guest `rootLabel` with a
    /// relative remainder, collapsing the slash seam so a `rootLabel` of "/"
    /// plus a rel of "/var/psyche/x" yields "/var/psyche/x" (not "//var/psyche/x")
    /// — important now that the result is copied to the clipboard as a real
    /// path, not just shown as a cosmetic breadcrumb.
    private func join(_ label: String, _ rel: String) -> String {
        if rel.isEmpty { return label }
        if label.hasSuffix("/") && rel.hasPrefix("/") {
            return label + rel.dropFirst()
        }
        if !label.hasSuffix("/") && !rel.hasPrefix("/") {
            return label + "/" + rel
        }
        return label + rel
    }

    func importFiles(_ urls: [URL]) {
        let fm = FileManager.default
        let destDir = currentPath.resolvingSymlinksInPath()
        var failCount = 0
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { failCount += 1; continue }
            defer { url.stopAccessingSecurityScopedResource() }
            let destURL = destDir.appendingPathComponent(url.lastPathComponent)
            do {
                if fm.fileExists(atPath: destURL.path) {
                    try MountedFolderCoordinator.remove(at: destURL)
                    if let destLinux = linuxPath(for: destURL) {
                        RootfsManager.shared.removeFakefsPath(destLinux)
                    }
                }
                try MountedFolderCoordinator.copy(from: url, to: destURL)
                RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: destURL)
                Self.tracePotentialFPWrite(op: "import", destURL: destURL, srcURL: url)
            } catch {
                failCount += 1
            }
        }
        if failCount > 0 {
            errorMessage = "Failed to import \(failCount) file(s)."
            showError = true
        }
        loadItems()
    }

    /// Convert a host-filesystem URL under `rootPath` to its corresponding Linux
    /// path inside the fakefs (e.g. `.../alpine-rootfs/data/root/foo` → `/root/foo`).
    /// Returns nil when the URL is not under the fakefs `data/` tree — callers
    /// should skip meta.db updates in that case (e.g. when browsing the rootfs
    /// container directory itself, or mounted iCloud folders).
    private func linuxPath(for hostURL: URL) -> String? {
        let dataPrefix = RootfsManager.shared.dataPath.standardized.path
        let std = hostURL.standardized.path
        if std == dataPrefix { return "/" }
        guard std.hasPrefix(dataPrefix + "/") else { return nil }
        return String(std.dropFirst(dataPrefix.count))
    }

    func navigateTo(_ item: FileItem) {
        guard item.isDirectory else { return }
        pathHistory.append(currentPath)
        // Use appendingPathComponent instead of item.url directly to preserve
        // the logical path within rootPath. Using item.url.standardizedFileURL
        // would resolve symlinks, breaking path prefix checks when bind-mounted
        // directories point outside the rootfs.
        currentPath = currentPath.appendingPathComponent(item.name)
        updatePathComponents()
        loadItems()
    }

    func goBack() {
        guard canGoBack else { return }
        currentPath = currentPath.deletingLastPathComponent()
        if currentPath.path.count < rootPath.path.count {
            currentPath = rootPath
        }
        pathHistory.removeAll { $0 == currentPath }
        updatePathComponents()
        loadItems()
    }

    func navigateToPathComponent(at index: Int) {
        guard pathComponents.indices.contains(index), index < pathComponents.count - 1 else { return }

        var targetPath = rootPath
        if index > 0 {
            for i in 1...index {
                if i < pathComponents.count {
                    targetPath = targetPath.appendingPathComponent(pathComponents[i])
                }
            }
        }
        currentPath = targetPath
        updatePathComponents()
        loadItems()
    }

    private func updatePathComponents() {
        let rootStd = rootPath.path
        let currentStd = currentPath.path
        let relativePath: String
        if currentStd.hasPrefix(rootStd) {
            relativePath = String(currentStd.dropFirst(rootStd.count))
        } else {
            relativePath = ""
        }
        var components = [rootLabel]
        if !relativePath.isEmpty {
            components += relativePath.split(separator: "/").map(String.init)
        }
        pathComponents = components
    }
}

// MARK: - File Item Model

struct FileItem: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let isDirectory: Bool
    let isSymlink: Bool
    let isUnavailableLink: Bool
    let size: Int64
    let modificationDate: Date?
    /// Lowercased extension of the symlink *target* (or of `url` itself when
    /// not a link). Precomputed in `init?` so `iconName` — evaluated in `body`
    /// for every visible row — never has to resolve the link again.
    let resolvedPathExtension: String

    init?(url: URL) {
        self.url = url
        self.name = url.lastPathComponent

        // Single combined resourceValues call covers both symlink detection and
        // file metadata in one syscall per entry. For directories with 10k+
        // items, halving the per-entry work noticeably speeds up listing.
        let allKeys: Set<URLResourceKey> = [
            .isSymbolicLinkKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        let values = try? url.resourceValues(forKeys: allKeys)
        let isLink = values?.isSymbolicLink ?? FileBrowserLinkSafety.isLink(at: url)
        self.isSymlink = isLink

        if isLink {
            // For symlinks, `.isDirectoryKey`/`.fileSizeKey` from the link URL
            // refer to the link itself. Follow the link to get real target info.
            let resolved = url.resolvingSymlinksInPath()
            let targetValues = try? resolved.resourceValues(forKeys: [
                .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
            ])
            self.isUnavailableLink = targetValues?.isDirectory == nil
            self.isDirectory = targetValues?.isDirectory ?? false
            self.size = Int64(targetValues?.fileSize ?? 0)
            self.modificationDate = targetValues?.contentModificationDate
            // Capture the target's extension now, while we're already off the
            // main thread and have the resolved URL in hand. `iconName` is read
            // from `body` for every visible row; re-resolving the symlink there
            // meant a `getattrlist(2)` per row per body pass, which blocks the
            // main thread when the link points into a slow or unreachable
            // mounted volume.
            self.resolvedPathExtension = resolved.pathExtension.lowercased()
        } else {
            guard let values else { return nil }
            self.isUnavailableLink = false
            self.isDirectory = values.isDirectory ?? false
            self.size = Int64(values.fileSize ?? 0)
            self.modificationDate = values.contentModificationDate
            self.resolvedPathExtension = url.pathExtension.lowercased()
        }
    }

    var iconName: String {
        if isDirectory {
            return "folder.fill"
        }

        let ext = resolvedPathExtension
        switch ext {
        case "txt", "md", "json", "xml", "yaml", "yml":
            return "doc.text"
        case "sh", "bash", "zsh":
            return "terminal"
        case "py":
            return "chevron.left.forwardslash.chevron.right"
        case "js", "ts", "swift", "c", "cpp", "h", "m":
            return "curlybraces"
        case "png", "jpg", "jpeg", "gif", "bmp", "svg":
            return "photo"
        case "mp3", "wav", "aac", "flac":
            return "music.note"
        case "mp4", "mov", "avi", "mkv":
            return "film"
        case "zip", "tar", "gz", "bz2", "xz":
            return "doc.zipper"
        case "pdf":
            return "doc.richtext"
        default:
            return "doc"
        }
    }

    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var formattedDate: String {
        guard let date = modificationDate else { return "" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return Self.timeFormatter.string(from: date)
        } else if calendar.isDateInYesterday(date) {
            return "Yesterday"
        } else if let daysAgo = calendar.dateComponents([.day], from: date, to: Date()).day, daysAgo < 7 {
            return Self.weekdayFormatter.string(from: date)
        } else {
            return Self.shortDateFormatter.string(from: date)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()
}

// MARK: - File Import Picker

struct FileImportPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - Directory Picker

struct DirectoryPickerView: View {
    let rootPath: URL
    let rootLabel: String
    let excludedURL: URL
    let title: String
    let onSelect: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentDir: URL
    @State private var items: [FileItem] = []
    @State private var pathComponents: [String] = []
    @State private var isLoading = false
    @State private var loadFailure: String?
    @State private var isInsideSource = false
    /// Monotonic id for the in-flight `loadDirectories` task, so a slow
    /// enumeration that finishes after the user has already navigated
    /// elsewhere doesn't overwrite the newer listing.
    @State private var loadToken: UInt64 = 0

    init(rootPath: URL, rootLabel: String, initialPath: URL? = nil, excludedURL: URL, title: String, onSelect: @escaping (URL) -> Void) {
        self.rootPath = rootPath
        self.rootLabel = rootLabel
        self.excludedURL = excludedURL
        self.title = title
        self.onSelect = onSelect
        let start: URL
        if let initialPath, initialPath.path.hasPrefix(rootPath.path) {
            start = initialPath
        } else {
            start = rootPath
        }
        _currentDir = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isLoading && items.isEmpty {
                ProgressView("Loading...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadFailure {
                FileBrowserLoadError(message: loadFailure, retry: loadDirectories)
            } else if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                    Text("Empty folder")
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { item in
                        FileItemRow(item: item, onTap: {
                            currentDir = currentDir.appendingPathComponent(item.name)
                            loadDirectories()
                        }, onExport: {})
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(PsycheColors.bgCanvas)
                .disabled(isLoading)
                .allowsHitTesting(!isLoading)
                .accessibilityHidden(isLoading)
                .overlay { if isLoading { FileBrowserPendingIndicator() } }
            }
        }
        .background(PsycheColors.bgCanvas)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                FileBrowserBreadcrumb(
                    components: pathComponents,
                    onNavigate: { navigateTo(index: $0) },
                    onBack: { navigateTo(index: pathComponents.count - 2) }
                )
                if isInsideSource && !isLoading {
                    Text("Choose a folder outside the source folder.")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.statusWarningText)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Select") {
                    onSelect(currentDir)
                }
                .disabled(isLoading || loadFailure != nil || isInsideSource)
            }
        }
        .onAppear { loadDirectories() }
        .onDisappear { loadToken &+= 1 }
    }

    /// Enumerate `currentDir`'s subdirectories on a background queue.
    ///
    /// Every call here is a filesystem touch — `resolvingSymlinksInPath()`,
    /// `contentsOfDirectory`, and `FileItem.init?`'s per-child
    /// `resourceValues(forKeys:)` — and `currentDir` can be inside a mounted
    /// external folder backed by a network share or another app's
    /// FileProvider. On such a volume each of those is a synchronous XPC
    /// round-trip to the provider, so running this loop inline from
    /// `.onAppear` (as it used to) blocked the main thread for as long as the
    /// volume took to answer, tripping the 10s scene-update watchdog. Hop off
    /// the main actor and publish results back when done.
    private func loadDirectories() {
        updatePathComponents()
        let dir = currentDir
        let excluded = excludedURL
        isLoading = true
        loadFailure = nil
        loadToken &+= 1
        let token = loadToken
        Task.detached(priority: .userInitiated) {
            let resolved = dir.resolvingSymlinksInPath()
            let fm = FileManager.default
            let contents: [URL]
            do {
                contents = try fm.contentsOfDirectory(
                    at: resolved,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    guard token == loadToken else { return }
                    items = []
                    loadFailure = message
                    isLoading = false
                }
                return
            }
            // Resolve the exclusion once, not once per child.
            let excludedPath = excluded.resolvingSymlinksInPath().path
            let loaded = contents.compactMap { url -> FileItem? in
                let item = FileItem(url: url)
                guard let item, item.isDirectory else { return nil }
                // Exclude the source item's directory to prevent moving into itself
                if url.resolvingSymlinksInPath().path == excludedPath { return nil }
                return item
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            await MainActor.run {
                // Drop results from a superseded load (user navigated again
                // while a slow volume was still enumerating).
                guard token == loadToken else { return }
                items = loaded
                isInsideSource = resolved.path == excludedPath || resolved.path.hasPrefix(excludedPath + "/")
                isLoading = false
            }
        }
    }

    func navigateTo(index: Int) {
        guard pathComponents.indices.contains(index), index < pathComponents.count - 1 else { return }
        var target = rootPath
        if index > 0 {
            for i in 1...index where i < pathComponents.count {
                target = target.appendingPathComponent(pathComponents[i])
            }
        }
        currentDir = target
        loadDirectories()
    }

    private func updatePathComponents() {
        let rootStd = rootPath.path
        let currentStd = currentDir.path
        var components = [rootLabel]
        if currentStd.hasPrefix(rootStd) {
            let rel = String(currentStd.dropFirst(rootStd.count))
            if !rel.isEmpty {
                components += rel.split(separator: "/").map(String.init)
            }
        }
        pathComponents = components
    }
}
