//
//  MountedFoldersManager.swift
//  Psyche
//

import Foundation
import FileProvider

private let mountLog = AppLogger(category: "MountedFolders")

/// A single user-mounted external folder.
struct MountedFolderEntry: Codable, Identifiable, Equatable {
    /// Stable identifier (used as the key in persistence).
    let id: UUID
    /// User-chosen name; becomes the folder name under /var/psyche/mounts/<name>.
    var name: String
    /// Original folder name at pick time (for display only).
    let sourceDisplayName: String
    /// Security-scoped bookmark data.
    var bookmark: Data
    /// When the user added this mount (for display / sorting).
    let createdAt: Date

    /// Whether the source folder is actually writable by this app at the OS level.
    var isWritable: Bool = true

    /// User intent: does the user *want* Psyche (shell + AI + Browse Files) to be allowed to modify this
    /// folder?
    var userAllowWrite: Bool = true

    /// Effective writable flag - both must be true to allow writes.
    var effectiveWritable: Bool {
        isWritable && userAllowWrite
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, sourceDisplayName, bookmark, createdAt, isWritable, userAllowWrite
    }

    init(
        id: UUID,
        name: String,
        sourceDisplayName: String,
        bookmark: Data,
        createdAt: Date,
        isWritable: Bool,
        userAllowWrite: Bool
    ) {
        self.id = id
        self.name = name
        self.sourceDisplayName = sourceDisplayName
        self.bookmark = bookmark
        self.createdAt = createdAt
        self.isWritable = isWritable
        self.userAllowWrite = userAllowWrite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.sourceDisplayName = try c.decode(String.self, forKey: .sourceDisplayName)
        self.bookmark = try c.decode(Data.self, forKey: .bookmark)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.isWritable = try c.decodeIfPresent(Bool.self, forKey: .isWritable) ?? true
        self.userAllowWrite = try c.decodeIfPresent(Bool.self, forKey: .userAllowWrite) ?? true
    }

    /// Returns true if `name` is a valid mount directory name (no /, not empty, not . or ..).
    static func isValidMountName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }
        if trimmed == "." || trimmed == ".." { return false }
        if trimmed.contains("/") || trimmed.contains("\0") { return false }
        return true
    }
}

/// Result of activating a single mount on app launch.
enum MountActivationState: Equatable {
    case active(resolvedURL: URL)
    case stale
    case permissionDenied
    case failed(String)
    /// Bookmark resolved and security scope acquired, but the host path's contents are not materialized
    /// locally - the third-party FileProvider.
    case contentsUnavailable

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Singleton that owns mount metadata + active security scopes.
@MainActor
final class MountedFoldersManager {
    static let shared = MountedFoldersManager()

    /// In-memory snapshot of persisted entries.
    private(set) var entries: [MountedFolderEntry] = []

    /// Resolved URL for each active mount (key = entry.id).
    private var activeURLs: [UUID: URL] = [:]

    /// Symlink-resolved, standardized host path for each active mount (key = entry.id), computed **once**
    /// off the main thread when the mount activates.
    private var canonicalMountPaths: [UUID: String] = [:]

    /// State per mount, published so UI can reflect reauth needs.
    private(set) var activationStates: [UUID: MountActivationState] = [:]

    private init() {
        migrateStoreFileIfNeeded()
        load()
    }

    // MARK: - Persistence

    /// Mounts metadata lives in the App Group's private PsycheConfig subdir so it does not leak into iOS
    /// Files' "On My iPhone → Psyche" view.
    private static var storeURL: URL {
        return AIChatViewModel.psycheConfigRoot.appendingPathComponent("mounted-folders.json")
    }

    /// Old pre-migration path - kept as a fallback source so existing mounts aren't lost after upgrading.
    private static var legacyStoreURL: URL {
        AIChatViewModel.psycheAppGroupRoot.appendingPathComponent("mounted-folders.json")
    }

    /// Move `mounted-folders.json` out of providerRoot into PsycheConfig the first time this runs after the
    /// fix.
    private func migrateStoreFileIfNeeded() {
        let fm = FileManager.default
        let legacy = Self.legacyStoreURL
        let current = Self.storeURL
        guard fm.fileExists(atPath: legacy.path) else { return }
        if fm.fileExists(atPath: current.path) {
            try? fm.removeItem(at: legacy)
            mountLog.info("migrateStoreFile: removed stale legacy copy at \(legacy.path)")
            return
        }
        do {
            try fm.moveItem(at: legacy, to: current)
            mountLog.info("migrateStoreFile: moved \(legacy.lastPathComponent) to PsycheConfig/")
        } catch {
            do {
                try fm.copyItem(at: legacy, to: current)
                try fm.removeItem(at: legacy)
                mountLog.info("migrateStoreFile: copied \(legacy.lastPathComponent) to PsycheConfig/ (move failed, copy+delete succeeded)")
            } catch {
                mountLog.warning("migrateStoreFile failed: \(error.localizedDescription)")
            }
        }
    }

    private func load() {
        let url = Self.storeURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            entries = try JSONDecoder().decode([MountedFolderEntry].self, from: data)
        } catch {
            mountLog.warning("load failed: \(error.localizedDescription)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: Self.storeURL, options: .atomic)
        } catch {
            mountLog.error("save failed: \(error.localizedDescription)")
        }
        FileMentionIndex.shared.invalidateCache(reason: "mounted folders changed")
    }

    // MARK: - CRUD

    /// Hard cap on the number of concurrent external mounts.
    static let maxMountCount = 10

    /// Returns true if `name` is unique among current entries (excluding `excludingId`).
    func isNameAvailable(_ name: String, excludingId: UUID? = nil) -> Bool {
        !entries.contains { $0.name == name && $0.id != excludingId }
    }

    enum AddError: Error, LocalizedError {
        case invalidName
        case nameTaken
        case scopeDenied
        case bookmarkFailed(String)
        case limitReached(Int)

        var errorDescription: String? {
            switch self {
            case .invalidName: return AppLocalized("Mount name is invalid.")
            case .nameTaken: return AppLocalized("A mount with this name already exists.")
            case .scopeDenied: return AppLocalized("Could not access the selected folder.")
            case .bookmarkFailed(let msg): return msg
            case .limitReached(let max):
                return String(
                    format: AppLocalized("Mount limit reached (%d). Remove an existing mount before adding a new one."),
                    max
                )
            }
        }
    }

    /// Add a new mount from a freshly-picked document picker URL.
    @discardableResult
    func add(pickedURL: URL, customName: String, userAllowWrite: Bool) throws -> MountedFolderEntry {
        let name = customName.trimmingCharacters(in: .whitespaces)
        guard MountedFolderEntry.isValidMountName(name) else { throw AddError.invalidName }
        guard isNameAvailable(name) else { throw AddError.nameTaken }
        guard entries.count < Self.maxMountCount else {
            throw AddError.limitReached(Self.maxMountCount)
        }

        let startedHere = pickedURL.startAccessingSecurityScopedResource()
        defer { if startedHere { pickedURL.stopAccessingSecurityScopedResource() } }

        let bookmark: Data
        do {
            bookmark = try pickedURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw AddError.bookmarkFailed(error.localizedDescription)
        }

        let writable = Self.probeWritable(at: pickedURL)

        let entry = MountedFolderEntry(
            id: UUID(),
            name: name,
            sourceDisplayName: Self.humanReadableSourceName(for: pickedURL),
            bookmark: bookmark,
            createdAt: Date(),
            isWritable: writable,
            userAllowWrite: userAllowWrite
        )
        entries.append(entry)
        save()

        activate(entry: entry)
        AIChatViewModel.refreshMountedFolderSymlinks()
        pushExternalMountSnapshot()
        mountLog.info("added mount '\(entry.name)' -> \(pickedURL.lastPathComponent)")
        return entry
    }

    /// Toggle the user's allow-write intent for a mount.
    func setUserAllowWrite(id: UUID, to allow: Bool) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[idx].userAllowWrite != allow else { return }
        entries[idx].userAllowWrite = allow
        save()
        pushExternalMountSnapshot()
        mountLog.info("user allow-write for '\(entries[idx].name)' -> \(allow)")
    }

    /// Re-probe the writability of a mount (useful if the user changed permissions on the source folder in
    /// another app).
    func refreshWritability(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }),
              let url = activeURLs[id] else { return }
        let writable = Self.probeWritable(at: url)
        if entries[idx].isWritable != writable {
            entries[idx].isWritable = writable
            save()
            pushExternalMountSnapshot()
            mountLog.info("refreshed writability for '\(entries[idx].name)' -> \(writable ? "R/W" : "read-only")")
        }
    }

    /// Re-probe all active mounts.
    func refreshAllWritability() {
        for entry in entries {
            refreshWritability(id: entry.id)
        }
    }

    /// Rename a mount.
    func rename(id: UUID, to newName: String) throws {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard MountedFolderEntry.isValidMountName(name) else { throw AddError.invalidName }
        guard isNameAvailable(name, excludingId: id) else { throw AddError.nameTaken }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let oldName = entries[idx].name
        entries[idx].name = name
        save()
        removeMountSymlink(name: oldName)
        AIChatViewModel.refreshMountedFolderSymlinks()
        pushExternalMountSnapshot()
    }

    /// Remove a mount.
    func remove(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries[idx]

        if let url = activeURLs[id] {
            url.stopAccessingSecurityScopedResource()
        }
        activeURLs.removeValue(forKey: id)
        canonicalMountPaths.removeValue(forKey: id)
        activationStates.removeValue(forKey: id)

        removeMountSymlink(name: entry.name)

        entries.remove(at: idx)
        save()
        pushExternalMountSnapshot()
        mountLog.info("removed mount '\(entry.name)'")
    }

    // MARK: - Activation

    /// Resolve bookmarks and hold security scopes for all entries.
    func activateAll() {
        let snapshot = entries
        mountLog.info("activateAll: \(snapshot.count) entries to resolve")
        guard !snapshot.isEmpty else {
            pushExternalMountSnapshot()
            return
        }
        Task { await self.ensureActivated() }
    }

    // MARK: - [T-headless-mount-activation] Awaitable activation

    /// True once an activation pass has finished (successfully or not) in this process.
    private var didCompleteActivationPass = false

    /// In-flight activation, so concurrent callers await one pass instead of racing several resolves of the
    /// same bookmarks.
    private var activationPass: Task<Void, Never>?

    /// Resolve every configured mount and publish the snapshot, RETURNING only WHEN that IS DONE.
    func ensureActivated() async {
        if didCompleteActivationPass { return }
        if let existing = activationPass {
            await existing.value
            return
        }
        let snapshot = entries
        mountLog.info("ensureActivated: starting pass over \(snapshot.count) entries")
        let pass = Task {
            await withTaskGroup(of: Void.self) { group in
                for entry in snapshot {
                    if self.activeURLs[entry.id] != nil { continue }
                    group.addTask { await Self.resolveAndCommit(entry: entry) }
                }
                await group.waitForAll()
            }
            self.pushExternalMountSnapshot()
            self.didCompleteActivationPass = true
            self.activationPass = nil
            mountLog.info("ensureActivated: pass complete — \(self.activeURLs.count)/\(self.entries.count) active")
        }
        activationPass = pass
        await pass.value
    }

    /// `ensureActivated()` with a hard ceiling on how long the caller waits.
    func ensureActivated(timeout: TimeInterval) async {
        if didCompleteActivationPass { return }
        let started = Date()
        Task { await self.ensureActivated() }
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while !didCompleteActivationPass && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if didCompleteActivationPass {
            mountLog.info("ensureActivated(timeout:) completed in \(ms)ms")
        } else {
            mountLog.warning("ensureActivated(timeout:) gave up after \(ms)ms — agent starts without external mounts; the pass continues in the background")
        }
    }

    /// Resolve a single bookmark on a background queue (off the main thread) with a soft timeout, then hop
    /// to the main actor to commit the result.
    private static func resolveAndCommit(entry: MountedFolderEntry) async {
        let idPrefix = String(entry.id.uuidString.prefix(8))
        let started = Date()
        mountLog.info("resolveAndCommit '\(entry.name)' [\(idPrefix)] start — bookmark=\(entry.bookmark.count)B")
        let timeoutNanos: UInt64 = 5 * 1_000_000_000

        let resolveTask = Task.detached(priority: .userInitiated) { () -> (URL, Bool) in
            var stale = false
            let u = try URL(
                resolvingBookmarkData: entry.bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            return (u, stale)
        }

        let timeoutTask = Task.detached(priority: .utility) { () -> (URL, Bool)? in
            try? await Task.sleep(nanoseconds: timeoutNanos)
            return nil
        }

        let outcome: Result<(URL, Bool), Error>? = await withTaskGroup(
            of: ResolveOutcome.self
        ) { group in
            group.addTask {
                do { return .resolved(try await resolveTask.value) }
                catch { return .failed(error) }
            }
            group.addTask {
                _ = await timeoutTask.value
                return .timedOut
            }
            defer { group.cancelAll() }
            guard let first = await group.next() else { return nil }
            switch first {
            case .resolved(let v): return .success(v)
            case .failed(let e): return .failure(e)
            case .timedOut: return nil
            }
        }

        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        await MainActor.run {
            let manager = MountedFoldersManager.shared
            guard manager.entries.contains(where: { $0.id == entry.id }) else {
                mountLog.info("resolveAndCommit '\(entry.name)' [\(idPrefix)] skipped — entry removed during resolve (elapsed=\(elapsedMs)ms)")
                return
            }
            guard manager.activeURLs[entry.id] == nil else {
                mountLog.info("resolveAndCommit '\(entry.name)' [\(idPrefix)] skipped — already active (elapsed=\(elapsedMs)ms)")
                return
            }

            switch outcome {
            case .none:
                let msg = "resolve timed out after 5s (FileProvider unresponsive)"
                manager.activationStates[entry.id] = .failed(msg)
                mountLog.warning("activate '\(entry.name)' [\(idPrefix)] \(msg) (elapsed=\(elapsedMs)ms)")
            case .failure(let error):
                manager.activationStates[entry.id] = .failed(error.localizedDescription)
                mountLog.warning("activate '\(entry.name)' [\(idPrefix)] resolve failed: \(error.localizedDescription) (elapsed=\(elapsedMs)ms)")
            case .success(let (url, stale)):
                mountLog.info("resolveAndCommit '\(entry.name)' [\(idPrefix)] resolved in \(elapsedMs)ms stale=\(stale) -> \(url.path)")
                manager.commitResolved(entry: entry, url: url, stale: stale)
            }
        }
    }

    private enum ResolveOutcome {
        case resolved((URL, Bool))
        case failed(Error)
        case timedOut
    }

    /// Main-actor tail of `resolveAndCommit`: start the security scope, record state, and optionally
    /// refresh a stale bookmark.
    private func commitResolved(entry: MountedFolderEntry, url: URL, stale: Bool) {
        let idPrefix = String(entry.id.uuidString.prefix(8))
        guard url.startAccessingSecurityScopedResource() else {
            activationStates[entry.id] = .permissionDenied
            mountLog.warning("activate '\(entry.name)' [\(idPrefix)] scope denied for \(url.path) — bookmark resolved but startAccessingSecurityScopedResource() returned false")
            return
        }
        activeURLs[entry.id] = url

        if stale {
            if let refreshed = try? url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ), let idx = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[idx].bookmark = refreshed
                save()
                mountLog.info("refreshed stale bookmark for '\(entry.name)' [\(idPrefix)]")
            } else {
                activationStates[entry.id] = .stale
                mountLog.warning("activate '\(entry.name)' [\(idPrefix)] bookmark stale and refresh failed")
                return
            }
        }

        activationStates[entry.id] = .active(resolvedURL: url)
        cacheCanonicalPath(for: entry.id, url: url)
        mountLog.info("activated '\(entry.name)' [\(idPrefix)] -> \(url.path) (stale=\(stale))")

        ensureContentsMaterialized(entry: entry, url: url, idPrefix: idPrefix)
    }

    /// Probe the resolved URL with stat(); if ENOENT, attempt to materialize the evicted FileProvider
    /// placeholder (see `materialize`).
    private func ensureContentsMaterialized(entry: MountedFolderEntry, url: URL, idPrefix: String) {
        let id = entry.id
        let name = entry.name
        Task.detached(priority: .userInitiated) {
            var st = stat()
            if stat(url.path, &st) == 0 {
                return
            }
            let initialErrno = errno
            mountLog.warning("activate '\(name)' [\(idPrefix)] host path stat() failed errno=\(initialErrno) (\(String(cString: strerror(initialErrno)))) — attempting materialization")

            let materialized = await Self.materialize(url: url, idPrefix: idPrefix, deadlineNanos: 10 * 1_000_000_000)
            await MainActor.run {
                let manager = MountedFoldersManager.shared
                guard manager.entries.contains(where: { $0.id == id }) else { return }
                if materialized {
                    mountLog.info("activate '\(name)' [\(idPrefix)] materialization OK — content now reachable, pushing snapshot")
                    manager.pushExternalMountSnapshot()
                } else {
                    mountLog.warning("activate '\(name)' [\(idPrefix)] materialization timed out — marking contentsUnavailable. User needs to open Files.app to wake the provider.")
                    manager.activationStates[id] = .contentsUnavailable
                    if let dropped = manager.activeURLs.removeValue(forKey: id) {
                        dropped.stopAccessingSecurityScopedResource()
                    }
                    manager.canonicalMountPaths.removeValue(forKey: id)
                    manager.pushExternalMountSnapshot()
                }
            }
        }
    }

    /// Attempt to materialize a FileProvider-backed path that resolved to a valid URL but whose contents
    /// were evicted while the app was backgrounded.
    private static func materialize(url: URL, idPrefix: String, deadlineNanos: UInt64) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + deadlineNanos

        func reachable() -> Bool {
            var st = stat()
            return stat(url.path, &st) == 0
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var coordErr: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url,
                                               options: [.withoutChanges],
                                               error: &coordErr) { _ in }
                if let e = coordErr {
                    mountLog.warning("materialize [\(idPrefix)] NSFileCoordinator error: \(e.localizedDescription)")
                }
                cont.resume()
            }
        }
        if reachable() {
            mountLog.info("materialize [\(idPrefix)] reachable after NSFileCoordinator")
            return true
        }

        if let domain = await Self.domainForURL(url) {
            if let mgr = NSFileProviderManager(for: domain) {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    mgr.signalEnumerator(for: .rootContainer) { error in
                        if let error {
                            mountLog.warning("materialize [\(idPrefix)] signalEnumerator error: \(error.localizedDescription)")
                        } else {
                            mountLog.info("materialize [\(idPrefix)] signalEnumerator sent to domain '\(domain.displayName)'")
                        }
                        cont.resume()
                    }
                }
            } else {
                mountLog.warning("materialize [\(idPrefix)] NSFileProviderManager(for:) returned nil for domain '\(domain.displayName)'")
            }
        } else {
            mountLog.warning("materialize [\(idPrefix)] no FileProvider domain matched url — cannot signal")
        }

        while DispatchTime.now().uptimeNanoseconds < deadline {
            if reachable() {
                mountLog.info("materialize [\(idPrefix)] reachable after signal + poll")
                return true
            }
            try? await Task.sleep(nanoseconds: 250 * 1_000_000)
        }
        mountLog.warning("materialize [\(idPrefix)] gave up after \(deadlineNanos / 1_000_000_000)s")
        return false
    }

    /// Find the NSFileProviderDomain whose backing storage contains `url`.
    private static func domainForURL(_ url: URL) async -> NSFileProviderDomain? {
        let domains: [NSFileProviderDomain] = await withCheckedContinuation { cont in
            NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
                if let error {
                    mountLog.warning("domainForURL getDomains error: \(error.localizedDescription)")
                }
                cont.resume(returning: domains)
            }
        }
        let comps = Set(url.pathComponents)
        for d in domains {
            if comps.contains(d.identifier.rawValue) {
                return d
            }
        }
        for d in domains where url.path.contains(d.identifier.rawValue) {
            return d
        }
        return nil
    }

    /// Build the current external-mount snapshot, write it to the shared storage read by the iSH execution
    /// coordinator, and ask the coordinator to apply it immediately.
    func pushExternalMountSnapshot() {
        var droppedNames: [String] = []
        let snapshot: [ISHExecutionCoordinator.ExternalMountSpec] = entries.compactMap { entry in
            guard let url = activeURLs[entry.id] else {
                let state = activationStates[entry.id].map { "\($0)" } ?? "nil"
                droppedNames.append("\(entry.name)[\(String(entry.id.uuidString.prefix(8)))]:state=\(state)")
                return nil
            }
            let linuxDir = "\(AIChatViewModel.psycheMountsLinuxDir)/\(entry.name)"
            return ISHExecutionCoordinator.ExternalMountSpec(
                linuxDir: linuxDir,
                hostPath: url.path,
                readOnly: !entry.effectiveWritable
            )
        }
        if droppedNames.isEmpty {
            mountLog.info("pushExternalMountSnapshot: \(snapshot.count) active / \(entries.count) total")
        } else {
            mountLog.warning("pushExternalMountSnapshot: \(snapshot.count) active / \(entries.count) total — dropped (no activeURL): \(droppedNames.joined(separator: ", "))")
        }
        let diagSnapshot = snapshot
        Task.detached(priority: .utility) {
            for (i, s) in diagSnapshot.enumerated() {
                var st = stat()
                let rc = stat(s.hostPath, &st)
                let err = errno
                if rc == 0 {
                    mountLog.info("MOUNT-DIAG push [\(i)] \(s.linuxDir) -> \(s.hostPath) ro=\(s.readOnly) hostStat=OK mode=0o\(String(st.st_mode & 0o777, radix: 8))")
                } else {
                    let errStr = String(cString: strerror(err))
                    mountLog.warning("MOUNT-DIAG push [\(i)] \(s.linuxDir) -> \(s.hostPath) ro=\(s.readOnly) hostStat=FAILED errno=\(err) (\(errStr))")
                }
            }
        }
        ISHExecutionCoordinator.setExternalMountSnapshot(snapshot)
        Task { await ISHExecutionCoordinator.shared.applyExternalMountSnapshot() }
    }

    /// Re-activate a single entry (used on add and manual reauth).
    @discardableResult
    func activate(entry: MountedFolderEntry) -> MountActivationState {
        if let existing = activeURLs[entry.id] {
            let state = MountActivationState.active(resolvedURL: existing)
            activationStates[entry.id] = state
            return state
        }

        var stale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: entry.bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        } catch {
            let state = MountActivationState.failed(error.localizedDescription)
            activationStates[entry.id] = state
            mountLog.warning("activate '\(entry.name)' resolve failed: \(error.localizedDescription)")
            return state
        }

        guard url.startAccessingSecurityScopedResource() else {
            let state = MountActivationState.permissionDenied
            activationStates[entry.id] = state
            mountLog.warning("activate '\(entry.name)' scope denied")
            return state
        }

        activeURLs[entry.id] = url

        if stale {
            if let refreshed = try? url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ), let idx = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[idx].bookmark = refreshed
                save()
                mountLog.info("refreshed stale bookmark for '\(entry.name)'")
            } else {
                activationStates[entry.id] = .stale
                return .stale
            }
        }

        let state = MountActivationState.active(resolvedURL: url)
        activationStates[entry.id] = state
        cacheCanonicalPath(for: entry.id, url: url)
        mountLog.info("activated '\(entry.name)' -> \(url.path)")
        return state
    }

    /// Resolve `url`'s canonical path off the main thread and memoize it.
    private func cacheCanonicalPath(for id: UUID, url: URL) {
        canonicalMountPaths[id] = url.standardized.path
        Task.detached(priority: .utility) {
            let canonical = url.resolvingSymlinksInPath().standardized.path
            await MainActor.run {
                let manager = MountedFoldersManager.shared
                guard manager.activeURLs[id] != nil else { return }
                manager.canonicalMountPaths[id] = canonical
            }
        }
    }

    /// Returns the resolved host URL for a mount, if currently active.
    func resolvedURL(for id: UUID) -> URL? {
        activeURLs[id]
    }

    /// Canonical (symlink-resolved, standardized) host path for an active mount.
    func canonicalPath(for id: UUID) -> String? {
        canonicalMountPaths[id]
    }

    /// Returns the resolved host URL for a mount by name.
    func resolvedURL(forName name: String) -> URL? {
        guard let entry = entries.first(where: { $0.name == name }) else { return nil }
        return activeURLs[entry.id]
    }

    /// Returns the entry matching a fakefs symlink path.
    func entryForLinuxPath(_ linuxPath: String) -> MountedFolderEntry? {
        let prefix = AIChatViewModel.psycheMountsLinuxDir + "/"
        guard linuxPath.hasPrefix(prefix) else { return nil }
        let rest = String(linuxPath.dropFirst(prefix.count))
        let name = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? rest
        return entries.first { $0.name == name }
    }

    // MARK: - Symlink helpers

    /// Build a user-friendly source display for a picked folder URL.
    nonisolated static func humanReadableSourceName(for url: URL) -> String {
        let components = url.pathComponents
        if let idx = components.lastIndex(where: { $0.hasPrefix("iCloud~") }) {
            let containerName = components[idx]
            let appSlug = containerName.split(separator: "~").last.map(String.init) ?? containerName
            let tail = components.dropFirst(idx + 1).joined(separator: " › ")
            if tail.isEmpty {
                return appSlug
            }
            return "\(appSlug) › \(tail)"
        }
        return url.lastPathComponent
    }

    /// Probe whether the implementation can write to the given folder URL.
    nonisolated static func probeWritable(at url: URL) -> Bool {
        let probe = url.appendingPathComponent(".psyche-probe-\(UUID().uuidString)")
        var coordError: NSError?
        var succeeded = false
        NSFileCoordinator().coordinate(
            writingItemAt: probe,
            options: .forReplacing,
            error: &coordError
        ) { target in
            do {
                try Data().write(to: target, options: .atomic)
                succeeded = true
                try? FileManager.default.removeItem(at: target)
            } catch {
                succeeded = false
            }
        }
        if coordError != nil { return false }
        return succeeded
    }

    /// Remove the fakefs symlink for a mount by name.
    private func removeMountSymlink(name: String) {
        let dataPath = RootfsManager.shared.dataPath
        let linkPath = dataPath
            .appendingPathComponent("var/psyche/mounts", isDirectory: true)
            .appendingPathComponent(name)
        var lstatBuf = stat()
        if lstat(linkPath.path, &lstatBuf) == 0 {
            unlink(linkPath.path)
        }
    }
}
