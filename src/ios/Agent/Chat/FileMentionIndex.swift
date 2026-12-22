//
//  FileMentionIndex.swift
//  Psyche
//

import Foundation
import Combine

/// One file entry that can be inserted into the input as `@<linuxPath>`.
struct FileMentionEntry: Identifiable, Equatable, Hashable {
    enum Scope: Int, Comparable {
        case skills = 0
        case attachments
        case mount
        case shared
        case workspace
        case memory

        static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }

        var displayLabel: String {
            switch self {
            case .skills:      return "skills"
            case .attachments: return "attachments"
            case .mount:       return "mount"
            case .shared:      return "shared"
            case .workspace:   return "workspace"
            case .memory:      return "memory"
            }
        }

        /// Boost added on top of the name-match score.
        var rankBoost: Int {
            switch self {
            case .skills:      return 600
            case .attachments: return 500
            case .mount:       return 400
            case .shared:      return 300
            case .workspace:   return 200
            case .memory:      return 100
            }
        }
    }

    /// iSH-visible path (e.g. `/var/psyche/workspace/foo/bar.py`).
    let linuxPath: String
    let scope: Scope
    /// Name of the specific mount (only set for `.mount`), used for grouping.
    let mountName: String?
    /// Last modification time of the host file - used for recency sort.
    let modifiedAt: Date
    /// True for directories; the implementation still surface them (useful as context references).
    let isDirectory: Bool

    var id: String { linuxPath }

    var basename: String {
        (linuxPath as NSString).lastPathComponent
    }

    /// Path shown in the menu (strips the `/var/psyche/` prefix for density).
    var displayPath: String {
        let prefix = "/var/psyche/"
        if linuxPath.hasPrefix(prefix) {
            return String(linuxPath.dropFirst(prefix.count))
        }
        return linuxPath
    }
}

/// Central index that powers the `@` mention menu.
@MainActor
final class FileMentionIndex: ObservableObject {
    static let shared = FileMentionIndex()

    /// All known entries, progressively populated and deduped by `linuxPath`.
    @Published private(set) var entries: [FileMentionEntry] = []

    /// True while *any* scan layer is still running.
    @Published private(set) var isScanning: Bool = false

    /// Cache window - within this interval, repeated `@` triggers reuse results.
    let cacheTTL: TimeInterval = 30

    /// Depth cap applied when walking mount directories.
    private let mountScanMaxDepth = 3

    /// Total number of entries collected across *all* roots in a single scan.
    private let globalScanBudget = 5000

    /// Upper bound on results returned by `matches(for:)`.
    private let defaultMatchLimit = 100

    private let logger = AppLogger(category: "FileMentionIndex")

    private var lastScanAt: Date?
    private var lastScannedSessionId: String?
    private var scanQueue = DispatchQueue(label: "com.psyche.filementionindex", qos: .userInitiated)
    /// Monotonic token - cancels stale scans when a new one starts.
    private var currentScanToken: UUID?
    /// Entries produced by the IN-FLIGHT scan only.
    private var scanAccumulator: [FileMentionEntry] = []

    private init() {}

    // MARK: - Public API

    /// Drop the cached scan so the next `@` rebuilds the index from disk.
    func invalidateCache(reason: String) {
        lastScanAt = nil
        lastScannedSessionId = nil
        logger.info("cache invalidated (\(reason)) — next @ will rescan")
    }

    /// Trigger a scan if the cache has expired OR the session has changed.
    func refreshIfNeeded(sessionId: String?) {
        let now = Date()
        let cacheFresh = lastScanAt.map { now.timeIntervalSince($0) < cacheTTL } ?? false
        let sessionMatches = (lastScannedSessionId == sessionId)
        #if DEBUG
        print("[MentionScan] refreshIfNeeded sid=\(sessionId ?? "<nil>") lastSid=\(lastScannedSessionId ?? "<nil>") cacheFresh=\(cacheFresh) sessionMatches=\(sessionMatches) entries.count=\(entries.count)")
        #endif
        if cacheFresh && sessionMatches && !entries.isEmpty {
            #if DEBUG
            print("[MentionScan] SKIP rescan — cache fresh, same session, \(entries.count) entries kept")
            #endif
            return
        }
        forceRefresh(sessionId: sessionId, keepingEntries: true)
    }

    /// Unconditional refresh - re-scans all layers.
    func forceRefresh(sessionId: String?, keepingEntries: Bool = false) {
        let token = UUID()
        currentScanToken = token
        let sessionChanged = (lastScannedSessionId != sessionId)
        lastScannedSessionId = sessionId
        lastScanAt = Date()
        if !keepingEntries || sessionChanged { entries = [] }
        scanAccumulator = []
        isScanning = true

        logger.info("scan start token=\(token.uuidString.prefix(8)) sid=\(sessionId ?? "nil")")

        let sessionRoots = Self.sessionRoots(sessionId: sessionId)
        let sharedRoots = Self.sharedRoots()
        let mountRoots = Self.mountRoots()
        #if DEBUG
        print("[MentionScan] scan start token=\(token.uuidString.prefix(8)) sid=\(sessionId ?? "nil") sessionRoots=\(sessionRoots.count) sharedRoots=\(sharedRoots.count) mountRoots=\(mountRoots.count) budget=\(globalScanBudget)")
        for r in sessionRoots {
            let exists = FileManager.default.fileExists(atPath: r.hostURL.path)
            print("[MentionScan]   sessionRoot scope=\(r.scope) linuxPrefix=\(r.linuxPrefix) host=\(r.hostURL.path) exists=\(exists)")
        }
        for r in sharedRoots {
            let exists = FileManager.default.fileExists(atPath: r.hostURL.path)
            let topLevelCount = (try? FileManager.default.contentsOfDirectory(atPath: r.hostURL.path))?.count ?? -1
            print("[MentionScan]   sharedRoot scope=\(r.scope) linuxPrefix=\(r.linuxPrefix) host=\(r.hostURL.path) exists=\(exists) topLevel=\(topLevelCount)")
        }
        for r in mountRoots {
            let exists = FileManager.default.fileExists(atPath: r.hostURL.path)
            print("[MentionScan]   mountRoot name=\(r.mountName ?? "?") linuxPrefix=\(r.linuxPrefix) host=\(r.hostURL.path) exists=\(exists)")
        }
        #endif

        scanQueue.async { [weak self] in
            guard let self else { return }
            var remaining = self.globalScanBudget

            let sessionResults = Self.scanRoots(sessionRoots, maxDepth: Int.max, remaining: &remaining)
            #if DEBUG
            print("[MentionScan] layer=session yielded=\(sessionResults.count) remaining=\(remaining)")
            #endif
            self.publish(token: token, newEntries: sessionResults, layer: "session", done: false)

            let sharedResults = Self.scanRoots(sharedRoots, maxDepth: Int.max, remaining: &remaining)
            #if DEBUG
            let skillEntries = sharedResults.filter { $0.scope == .skills }
            print("[MentionScan] layer=shared yielded=\(sharedResults.count) (skills=\(skillEntries.count)) remaining=\(remaining)")
            for e in skillEntries.prefix(20) {
                print("[MentionScan]   skills: \(e.linuxPath) isDir=\(e.isDirectory)")
            }
            #endif
            self.publish(token: token, newEntries: sharedResults, layer: "shared", done: mountRoots.isEmpty)

            if mountRoots.isEmpty { return }
            for (idx, mount) in mountRoots.enumerated() {
                var mountResults: [FileMentionEntry] = []
                let mountRootMtime = (try? mount.hostURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                mountResults.append(FileMentionEntry(
                    linuxPath: mount.linuxPrefix,
                    scope: .mount,
                    mountName: mount.mountName,
                    modifiedAt: mountRootMtime,
                    isDirectory: true
                ))
                if remaining > 0 {
                    let children = Self.scanRoots([mount], maxDepth: 3, remaining: &remaining)
                    mountResults.append(contentsOf: children)
                }
                let isLast = idx == mountRoots.count - 1
                self.publish(token: token, newEntries: mountResults, layer: "mount[\(mount.mountName ?? "?")]", done: isLast)
                if remaining <= 0 && !isLast {
                    for rest in mountRoots.dropFirst(idx + 1) {
                        let rootEntry = FileMentionEntry(
                            linuxPath: rest.linuxPrefix,
                            scope: .mount,
                            mountName: rest.mountName,
                            modifiedAt: .distantPast,
                            isDirectory: true
                        )
                        self.publish(token: token, newEntries: [rootEntry], layer: "mount-root[\(rest.mountName ?? "?")]", done: rest.mountName == mountRoots.last?.mountName)
                    }
                    break
                }
            }
        }
    }

    /// Return ranked matches for `query`.
    func matches(for query: String, limit: Int? = nil) -> [FileMentionEntry] {
        let cap = limit ?? defaultMatchLimit
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            let result = Array(entries.prefix(cap))
            #if DEBUG
            print("[MentionScan] matches(empty) → \(result.count)/\(entries.count)")
            #endif
            return result
        }


        struct Scored { let entry: FileMentionEntry; let score: Int }
        var scored: [Scored] = []
        scored.reserveCapacity(min(entries.count, 512))

        let now = Date()
        let recencyDayCap: TimeInterval = 56 * 86_400

        for e in entries {
            let base = e.basename.lowercased()
            let path = e.linuxPath.lowercased()
            let stem = (e.basename as NSString).deletingPathExtension.lowercased()

            let nameScore: Int
            if base == q {
                nameScore = 10_000
            } else if !stem.isEmpty && stem == q {
                nameScore = 9_000
            } else if base.hasPrefix(q) {
                nameScore = 7_000                                     // prefix match
            } else if Self.basenameWordBoundaryContains(base: base, query: q) {
                nameScore = 6_000
            } else if base.contains(q) {
                nameScore = 4_000
            } else if Self.anyPathComponentMatches(path: path, query: q) {
                nameScore = 2_000
            } else if path.contains(q) {
                nameScore = 1_000
            } else {
                continue
            }

            let scopeScore = e.scope.rankBoost

            let topLevelBonus = (e.isDirectory && Self.isTopLevelScopeRoot(e)) ? 50 : 0

            let age = max(0, now.timeIntervalSince(e.modifiedAt))
            let recencyBonus = max(0, Int(80 * (1 - min(1, age / recencyDayCap))))

            let total = nameScore + scopeScore + topLevelBonus + recencyBonus
            scored.append(Scored(entry: e, score: total))
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.entry.scope != b.entry.scope { return a.entry.scope < b.entry.scope }
            if a.entry.modifiedAt != b.entry.modifiedAt { return a.entry.modifiedAt > b.entry.modifiedAt }
            return a.entry.linuxPath.count < b.entry.linuxPath.count
        }

        let result = scored.prefix(cap).map(\.entry)
        #if DEBUG
        print("[MentionScan] matches(\"\(q)\") → \(result.count)/\(entries.count) (scored=\(scored.count))")
        for e in result.prefix(10) {
            print("[MentionScan]   match: \(e.linuxPath) scope=\(e.scope) isDir=\(e.isDirectory)")
        }
        for e in result {
            if !e.linuxPath.lowercased().contains(q) {
                print("[MentionScan] ⚠️ NON-MATCHING entry leaked into result: q=\"\(q)\" path=\(e.linuxPath)")
            }
        }
        #endif
        return result
    }

    /// Word-boundary substring match for the basename.
    private static func basenameWordBoundaryContains(base: String, query: String) -> Bool {
        guard !query.isEmpty, !base.isEmpty else { return false }
        let separators: Set<Character> = ["_", "-", " ", ".", "/"]
        var i = base.startIndex
        while i < base.endIndex {
            if base[i...].hasPrefix(query) {
                return true
            }
            guard let sep = base[i...].firstIndex(where: { separators.contains($0) }) else {
                return false
            }
            i = base.index(after: sep)
        }
        return false
    }

    // MARK: - Root discovery (main actor)

    /// Session-scoped roots.
    private static func sessionRoots(sessionId: String?) -> [ScanRoot] {
        guard let sid = sessionId, !sid.isEmpty else { return [] }
        return [
            ScanRoot(
                scope: .workspace,
                hostURL: AIChatViewModel.psycheWorkspacePersistentDir(for: sid),
                linuxPrefix: AIChatViewModel.psycheWorkspaceLinuxDir,
                mountName: nil
            ),
            ScanRoot(
                scope: .attachments,
                hostURL: AIChatViewModel.psycheAttachmentsPersistentDir(for: sid),
                linuxPrefix: AIChatViewModel.psycheAttachmentsLinuxDir,
                mountName: nil
            ),
        ]
    }

    private static func sharedRoots() -> [ScanRoot] {
        [
            ScanRoot(
                scope: .shared,
                hostURL: AIChatViewModel.psycheSharedPersistentDir,
                linuxPrefix: AIChatViewModel.psycheSharedLinuxDir,
                mountName: nil
            ),
            ScanRoot(
                scope: .skills,
                hostURL: AIChatViewModel.psycheSkillsPersistentDir,
                linuxPrefix: AIChatViewModel.psycheSkillsLinuxDir,
                mountName: nil
            ),
            ScanRoot(
                scope: .memory,
                hostURL: AIChatViewModel.psycheMemoryPersistentDir,
                linuxPrefix: AIChatViewModel.psycheMemoryLinuxDir,
                mountName: nil
            ),
        ]
    }

    private static func mountRoots() -> [ScanRoot] {
        let mgr = MountedFoldersManager.shared
        return mgr.entries.compactMap { entry -> ScanRoot? in
            guard let url = mgr.resolvedURL(for: entry.id) else { return nil }
            let linuxPrefix = "\(AIChatViewModel.psycheMountsLinuxDir)/\(entry.name)"
            return ScanRoot(scope: .mount, hostURL: url, linuxPrefix: linuxPrefix, mountName: entry.name)
        }
    }

    // MARK: - Background scanning

    private struct ScanRoot {
        let scope: FileMentionEntry.Scope
        let hostURL: URL
        /// Linux-visible path prefix (e.g. `/var/psyche/workspace`).
        let linuxPrefix: String
        let mountName: String?
    }

    /// Scan a list of roots, consuming from a shared `remaining` budget.
    private static func scanRoots(_ roots: [ScanRoot], maxDepth: Int, remaining: inout Int) -> [FileMentionEntry] {
        var results: [FileMentionEntry] = []
        let fm = FileManager.default
        for root in roots {
            if remaining <= 0 { break }
            guard fm.fileExists(atPath: root.hostURL.path) else { continue }
            let basePath = root.hostURL.path
            let basePathWithSlash = basePath.hasSuffix("/") ? basePath : basePath + "/"
            let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isRegularFileKey]
            guard let enumerator = fm.enumerator(
                at: root.hostURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            while let item = enumerator.nextObject() as? URL {
                if remaining <= 0 { break }
                if maxDepth != Int.max {
                    if enumerator.level > maxDepth {
                        enumerator.skipDescendants()
                        continue
                    }
                }
                let values = try? item.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory ?? false
                if isDir, skipDirNames.contains(item.lastPathComponent) {
                    enumerator.skipDescendants()
                    continue
                }
                let mtime = values?.contentModificationDate ?? .distantPast

                let itemPath = item.path
                let rel: String
                if itemPath.hasPrefix(basePathWithSlash) {
                    rel = String(itemPath.dropFirst(basePathWithSlash.count))
                } else {
                    rel = item.lastPathComponent
                }
                guard !rel.isEmpty else { continue }
                let linuxPath = "\(root.linuxPrefix)/\(rel)"
                results.append(FileMentionEntry(
                    linuxPath: linuxPath,
                    scope: root.scope,
                    mountName: root.mountName,
                    modifiedAt: mtime,
                    isDirectory: isDir
                ))
                remaining -= 1
            }
        }
        return results
    }

    private static let skipDirNames: Set<String> = [
        ".git", ".svn", ".hg",
        "node_modules", ".venv", "venv", "__pycache__",
        ".build", ".gradle", ".idea", ".tox",
        ".mypy_cache", ".pytest_cache", ".ruff_cache",
    ]

    /// True if any `/`-delimited component of `path` contains `query` as a substring.
    private static func anyPathComponentMatches(path: String, query: String) -> Bool {
        for component in path.split(separator: "/") where component.contains(query) {
            return true
        }
        return false
    }

    /// Is this the immediate child of a scope root (e.g. `/var/psyche/skills/foo`,
    /// `/var/psyche/mounts/bar`, `/var/psyche/shared/baz`)?
    private static func isTopLevelScopeRoot(_ entry: FileMentionEntry) -> Bool {
        guard entry.isDirectory else { return false }
        let path = entry.linuxPath
        let tops = [
            "/var/psyche/skills/",
            "/var/psyche/mounts/",
            "/var/psyche/shared/",
        ]
        for top in tops where path.hasPrefix(top) {
            let rest = path.dropFirst(top.count)
            return !rest.contains("/") && !rest.isEmpty
        }
        return false
    }

    // MARK: - Merge / publish

    private func publish(token: UUID, newEntries: [FileMentionEntry], layer: String, done: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentScanToken == token else { return }

            self.scanAccumulator.append(contentsOf: newEntries)

            var seen = Set<String>()
            var merged: [FileMentionEntry] = []
            merged.reserveCapacity(self.scanAccumulator.count + self.entries.count)
            for e in self.scanAccumulator where !seen.contains(e.linuxPath) {
                seen.insert(e.linuxPath)
                merged.append(e)
            }
            let freshCount = merged.count
            if !done {
                for e in self.entries where !seen.contains(e.linuxPath) {
                    seen.insert(e.linuxPath)
                    merged.append(e)
                }
            }
            merged.sort(by: Self.defaultOrdering)
            self.entries = merged
            self.logger.info("scan layer=\(layer) fresh=\(freshCount) shown=\(merged.count) done=\(done)")
            if done {
                self.isScanning = false
                self.scanAccumulator = []
            }
        }
    }

    /// Default ordering when no query is active - scope first (session > shared > mount), directories below
    /// files within a scope, then recency.
    private static func defaultOrdering(_ a: FileMentionEntry, _ b: FileMentionEntry) -> Bool {
        if a.scope != b.scope { return a.scope < b.scope }
        let aTop = Self.isTopLevelScopeRoot(a)
        let bTop = Self.isTopLevelScopeRoot(b)
        if aTop != bTop { return aTop && !bTop }
        if a.isDirectory != b.isDirectory { return !a.isDirectory && b.isDirectory }
        return a.modifiedAt > b.modifiedAt
    }
}
