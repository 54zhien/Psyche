import Foundation


enum SessionTree {
    /// `roots` plus every descendant, any depth, cycle-safe. `children` returns the direct children of an
    /// id.
    static func withDescendants(_ roots: some Sequence<String>,
                                children: (String) -> [String]) -> [String] {
        var seen = Set<String>()
        var order: [String] = []
        var queue = Array(roots)
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            order.append(id)
            queue.append(contentsOf: children(id))
        }
        return order
    }

    /// Walk `parentOf` (child → parent) up to the top-level session.
    static func rootId(of id: String, parentOf: [String: String]) -> String {
        var cur = id
        var seen: Set<String> = [id]
        while let p = parentOf[cur], !p.isEmpty, seen.insert(p).inserted {
            cur = p
        }
        return cur
    }

    /// Per-session byte sizes folded onto their root parent.
    static func aggregateOntoRoots(_ sizes: [String: Int64], parentOf: [String: String]) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for (id, size) in sizes {
            out[rootId(of: id, parentOf: parentOf), default: 0] += size
        }
        return out
    }
}

enum SessionStorageCleanup {
    /// Only real session ids (UUID strings) name a per-session directory under `PsycheChat/psyche`;
    /// `shared`, `skills`, `memory` … are global buckets and must never be removed by a session delete.
    static func isSessionDirectoryName(_ name: String) -> Bool {
        UUID(uuidString: name) != nil
    }

    static func directory(for sessionId: String, psycheBase: URL) -> URL {
        psycheBase.appendingPathComponent(sessionId, isDirectory: true)
    }

    /// Remove `<psycheBase>/<sessionId>` in full (workspace, offloads, browser, attachments, …).
    @discardableResult
    static func removeSessionDirectory(_ sessionId: String, psycheBase: URL,
                                       fm: FileManager = .default) -> Bool {
        guard isSessionDirectoryName(sessionId) else { return false }
        let dir = directory(for: sessionId, psycheBase: psycheBase)
        guard fm.fileExists(atPath: dir.path) else { return false }
        do {
            try fm.removeItem(at: dir)
            return true
        } catch {
            return false
        }
    }

    // MARK: Orphaned session directories  [T-storage-orphan-cleanup]

    /// How long after its last change an orphan is left in place.
    static let orphanGracePeriod: TimeInterval = 3600

    /// What `orphanedSessionDirectories` found.
    struct OrphanScan: Equatable {
        /// Session directories with no session: removed by a clean-up.
        var removable: [String] = []
        /// Orphans left alone for now: something in them changed within the grace period.
        var recentlyChanged: [String] = []
    }

    /// The direct children of `psycheBase` that can be a session's directory: real directories (not
    /// symlinks) named by a UUID.
    static func sessionDirectoryNames(psycheBase: URL, fm: FileManager = .default) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? fm.contentsOfDirectory(at: psycheBase, includingPropertiesForKeys: keys)) ?? []
        return children.compactMap { url -> String? in
            let name = url.lastPathComponent
            guard isSessionDirectoryName(name) else { return nil }
            let v = try? url.resourceValues(forKeys: Set(keys))
            guard v?.isDirectory == true, v?.isSymbolicLink != true else { return nil }
            return name
        }.sorted()
    }

    /// Whether a name under `psycheBase` is an orphaned session directory: UUID-named, and no known session
    /// has that id.
    static func isOrphanDirectoryName(_ name: String, knownSessionIds: Set<String>) -> Bool {
        guard isSessionDirectoryName(name) else { return false }
        if knownSessionIds.contains(name) { return false }
        let upper = name.uppercased()
        return !knownSessionIds.contains { $0.uppercased() == upper }
    }

    /// Sort `names` - a listing from `sessionDirectoryNames` - into what a clean-up removes and what it
    /// leaves for now.
    static func orphanedSessionDirectories(among names: [String], psycheBase: URL,
                                           knownSessionIds: Set<String>,
                                           inUse: Set<String> = [],
                                           now: Date = Date(),
                                           grace: TimeInterval = orphanGracePeriod,
                                           fm: FileManager = .default) -> OrphanScan {
        let inUseUpper = Set(inUse.map { $0.uppercased() })
        var scan = OrphanScan()
        for name in names where isOrphanDirectoryName(name, knownSessionIds: knownSessionIds) {
            guard !inUseUpper.contains(name.uppercased()) else { continue }
            let dir = directory(for: name, psycheBase: psycheBase)
            guard fm.fileExists(atPath: dir.path) else { continue }
            guard let changed = lastChange(under: dir, fm: fm),
                  now.timeIntervalSince(changed) >= grace else {
                scan.recentlyChanged.append(name)
                continue
            }
            scan.removable.append(name)
        }
        return scan
    }

    /// The newest modification date of `dir` or anything beneath it (hidden files included, symlinks not
    /// followed). nil when it cannot be read.
    static func lastChange(under dir: URL, fm: FileManager = .default) -> Date? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        var newest = (try? dir.resourceValues(forKeys: Set(keys)))?.contentModificationDate
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: []) else { return newest }
        for case let url as URL in e {
            guard let d = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate else { continue }
            if newest == nil || d > newest! { newest = d }
        }
        return newest
    }

    struct Measurement: Equatable {
        var fileCount = 0
        var bytes: Int64 = 0
        var sampleNames: [String] = []
    }

    /// Regular files under each session directory: count, bytes, and the first few names (for the
    /// confirmation sheet).
    static func measure(_ sessionIds: some Sequence<String>, psycheBase: URL,
                        sampleLimit: Int = 3, fm: FileManager = .default) -> Measurement {
        var m = Measurement()
        for id in sessionIds {
            let dir = directory(for: id, psycheBase: psycheBase)
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in e {
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard v?.isRegularFile == true else { continue }
                m.fileCount += 1
                m.bytes += Int64(v?.fileSize ?? 0)
                if m.sampleNames.count < sampleLimit { m.sampleNames.append(url.lastPathComponent) }
            }
        }
        return m
    }
}

/// The Storage page's per-session numbers, kept current without walking the container again.
struct SessionStorageLedger: Equatable {
    /// One top-level session.
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String?
        var psycheSize: Int64 = 0
        var descendantIds: [String] = []
        var totalSize: Int64 { psycheSize }
    }

    /// What one re-measure changed.
    struct Change: Equatable {
        /// New minus old bytes over the re-measured directories: what the container total moves by.
        var fileDelta: Int64 = 0
        /// Old minus new bytes, never negative: what the action released.
        var freed: Int64 = 0
        /// Bytes still on disk under directories whose row was removed.
        var stranded: Int64 = 0
    }

    /// Largest first; ties by id so equal sizes keep a stable order.
    private(set) var rows: [Row] = []
    /// Bytes of each session's own directory, children listed separately.
    private(set) var directoryBytes: [String: Int64] = [:]

    init() {}

    init(rows: [Row], directoryBytes: [String: Int64]) {
        self.rows = Self.sorted(rows)
        self.directoryBytes = directoryBytes
    }

    static func sorted(_ rows: [Row]) -> [Row] {
        rows.sorted { $0.totalSize != $1.totalSize ? $0.totalSize > $1.totalSize : $0.id < $1.id }
    }

    var totalBytes: Int64 { rows.reduce(0) { $0 + $1.totalSize } }

    func row(_ id: String) -> Row? { rows.first { $0.id == id } }

    /// The directories behind `rowIds`: each row's own plus its descendants'.
    func directoryIds(of rowIds: some Sequence<String>) -> [String] {
        let wanted = Set(rowIds)
        return rows.filter { wanted.contains($0.id) }.flatMap { [$0.id] + $0.descendantIds }
    }

    /// Apply fresh sizes for the directories of `rowIds` (a directory missing from `remeasured` is gone: 0
    /// bytes).
    @discardableResult
    mutating func apply(remeasured: [String: Int64], rowIds: some Sequence<String>, removeRows: Bool) -> Change {
        let ids = Set(rowIds)
        var change = Change()
        var released: Int64 = 0
        for dir in directoryIds(of: ids) {
            let old = directoryBytes[dir] ?? 0
            let new = remeasured[dir] ?? 0
            change.fileDelta += new - old
            released += old - new
            if removeRows {
                directoryBytes[dir] = nil
                change.stranded += new
            } else {
                directoryBytes[dir] = new
            }
        }
        change.freed = max(0, released)
        if removeRows {
            rows.removeAll { ids.contains($0.id) }
        } else {
            for i in rows.indices where ids.contains(rows[i].id) {
                rows[i].psycheSize = ([rows[i].id] + rows[i].descendantIds).reduce(0) { $0 + (directoryBytes[$1] ?? 0) }
            }
            rows = Self.sorted(rows)
        }
        return change
    }
}
