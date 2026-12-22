import Foundation

private let logger = AppLogger(category: "Backup")

/// A cancellation signal that survives the hop into a detached task.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }

    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }
}

/// The mounted folders a finished backup is delivered into (docs/backup-restore-design.md §6.2 path 2).
@MainActor
enum BackupDestinations {

    private static let defaultsKey = "backup.destinations.mountIds"

    /// Ids of the mounted folders selected as backup destinations.
    static var selectedIds: [UUID] {
        get {
            let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
            let known = Set(MountedFoldersManager.shared.entries.map(\.id))
            return raw.compactMap(UUID.init(uuidString:)).filter(known.contains)
        }
        set {
            UserDefaults.standard.set(newValue.map(\.uuidString), forKey: defaultsKey)
        }
    }

    static func isSelected(_ id: UUID) -> Bool { selectedIds.contains(id) }

    static func toggle(_ id: UUID, on: Bool) {
        var ids = selectedIds
        ids.removeAll { $0 == id }
        if on { ids.append(id) }
        selectedIds = ids
    }

    /// Register a folder the user picked in the Files browser as a destination, and select it.
    @discardableResult
    static func addDestination(pickedURL: URL) throws -> MountedFolderEntry {
        let entry = try MountedFoldersManager.shared.add(
            pickedURL: pickedURL,
            customName: suggestedName(for: pickedURL),
            userAllowWrite: true)
        register(entry.id)
        toggle(entry.id, on: true)
        logger.info("[Backup] destination added: '\(entry.name)'")
        return entry
    }

    /// A mount name derived from the folder, de-duplicated against existing mounts - `add` rejects a name
    /// that is already taken.
    private static func suggestedName(for url: URL) -> String {
        let raw = url.lastPathComponent
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-")
        let base = raw.isEmpty ? "backup" : raw
        guard !MountedFoldersManager.shared.isNameAvailable(base) else { return base }
        for n in 2...99 {
            let candidate = "\(base)-\(n)"
            if MountedFoldersManager.shared.isNameAvailable(candidate) { return candidate }
        }
        return "\(base)-\(UUID().uuidString.prefix(4))"
    }

    /// Ids of mounts the user explicitly added HERE as backup destinations.
    private static let registeredKey = "backup.destinations.registeredIds"

    static var registeredIds: [UUID] {
        get {
            let raw = UserDefaults.standard.stringArray(forKey: registeredKey) ?? []
            let known = Set(MountedFoldersManager.shared.entries.map(\.id))
            return raw.compactMap(UUID.init(uuidString:)).filter(known.contains)
        }
        set {
            UserDefaults.standard.set(newValue.map(\.uuidString), forKey: registeredKey)
        }
    }

    private static func register(_ id: UUID) {
        var ids = registeredIds
        guard !ids.contains(id) else { return }
        ids.append(id)
        registeredIds = ids
    }

    /// Forget a destination: it stops being offered here and is deselected.
    static func forget(_ id: UUID) {
        registeredIds = registeredIds.filter { $0 != id }
        toggle(id, on: false)
    }

    /// Destinations to show: only what was added here, and only while it is still writable.
    static var eligibleFolders: [MountedFolderEntry] {
        let registered = Set(registeredIds)
        return MountedFoldersManager.shared.entries
            .filter { registered.contains($0.id) && $0.effectiveWritable }
    }

    /// Selected destinations, in the order the user's mounts are listed.
    static var selectedFolders: [MountedFolderEntry] {
        let ids = Set(selectedIds).intersection(registeredIds)
        return MountedFoldersManager.shared.entries.filter { ids.contains($0.id) }
    }

    /// Outcome of delivering one package to one destination.
    struct DeliveryResult: Identifiable {
        let id: UUID
        let folderName: String
        let destination: URL?
        let error: String?
        /// Backend tag (`smb`, `webdav`, …) and the remote folder, carried through so the history row can show
        /// WHERE the package landed.
        var kind: String? = nil
        var remotePath: String? = nil
        var succeeded: Bool { destination != nil }
    }

    /// Deliver `packageURL` to every selected destination.
    static func deliver(packageURL: URL, backupId: String = "") async -> [DeliveryResult] {
        let folders = selectedFolders
        guard !folders.isEmpty || !RcloneRemoteStore.enabledRemotes.isEmpty else { return [] }

        let manager = MountedFoldersManager.shared
        let targets: [(id: UUID, name: String, root: URL?)] = folders.map {
            ($0.id, $0.name, manager.resolvedURL(for: $0.id))
        }

        let mountCancelFlag = CancellationFlag()
        let mountResults = await withTaskCancellationHandler {
            await Task.detached(priority: .utility) { () -> [DeliveryResult] in
            var results: [DeliveryResult] = []
            for target in targets {
                if mountCancelFlag.isCancelled {
                    logger.info("[Backup] delivery cancelled before folder '\(target.name)'")
                    break
                }
                guard let root = target.root else {
                    results.append(.init(id: target.id, folderName: target.name,
                                         destination: nil,
                                         error: AppLocalized("This folder isn't available right now.")))
                    continue
                }
                do {
                    let dest = try BackupDelivery.copyToMountedFolder(packageURL, into: root)
                    logger.info("[Backup] delivered to '\(target.name)': \(dest.lastPathComponent)")
                    results.append(.init(id: target.id, folderName: target.name,
                                         destination: dest, error: nil))
                } catch {
                    logger.error("[Backup] delivery to '\(target.name)' failed: \(error.localizedDescription)")
                    results.append(.init(id: target.id, folderName: target.name,
                                         destination: nil, error: error.localizedDescription))
                }
            }
            return results
            }.value
        } onCancel: {
            mountCancelFlag.cancel()
        }

        let remoteResults = await deliverToRemotes(packageURL: packageURL,
                                                   backupId: backupId)
        return mountResults + remoteResults
    }

    /// Upload to every configured rclone remote, chunked and resumable.
    private static func deliverToRemotes(packageURL: URL,
                                         backupId: String) async -> [DeliveryResult] {
        let remotes = RcloneRemoteStore.enabledRemotes
        guard !remotes.isEmpty else { return [] }
        await RcloneRemoteStore.syncToRcloneAndWait()

        let cancelFlag = CancellationFlag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) { () -> [DeliveryResult] in
            var out: [DeliveryResult] = []
            for r in remotes {
                if cancelFlag.isCancelled {
                    logger.info("[Backup] upload cancelled before remote '\(r.name)'")
                    break
                }
                do {
                    try RcloneTransfer.upload(packageURL: packageURL,
                                              remote: r, backupId: backupId,
                                              isCancelled: { cancelFlag.isCancelled },
                                              progress: { p in
                        Task { @MainActor in
                            BackupTransferStatus.shared.update(name: r.name,
                                                               bytesSent: p.bytesSent)
                        }
                    })
                    logger.info("[Backup] uploaded to remote '\(r.name)'")
                    await MainActor.run {
                        BackupTransferStatus.shared.finish(name: r.name, error: nil)
                    }
                    out.append(.init(id: UUID(), folderName: r.name,
                                     destination: URL(fileURLWithPath: "\(r.name):\(r.path)"),
                                     error: nil,
                                     kind: r.backend, remotePath: r.path))
                } catch {
                    logger.error("[Backup] upload to '\(r.name)' failed: \(error.localizedDescription)")
                    await MainActor.run {
                        BackupTransferStatus.shared.finish(name: r.name,
                                                           error: error.localizedDescription)
                    }
                    out.append(.init(id: UUID(), folderName: r.name,
                                     destination: nil, error: error.localizedDescription,
                                     kind: r.backend, remotePath: r.path))
                }
            }
            return out
            }.value
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    // MARK: - Reading packages back

    /// A `.psychebak` found inside a mounted destination.
    struct FoundPackage: Identifiable {
        var id: URL { url }
        let url: URL
        let folderName: String
        let size: Int64
        let modified: Date
    }

    /// List the packages sitting in the selected destinations, newest first.
    static func listPackages(folderId: UUID? = nil) -> [FoundPackage] {
        var found: [FoundPackage] = []
        let fm = FileManager.default

        let folders = folderId.map { id in selectedFolders.filter { $0.id == id } }
            ?? selectedFolders
        for folder in folders {
            guard let root = MountedFoldersManager.shared.resolvedURL(for: folder.id) else {
                logger.info("[Backup] destination '\(folder.name)' is not currently available")
                continue
            }
            let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            for name in names where name.hasSuffix("." + BackupFormat.fileExtension) {
                let url = root.appendingPathComponent(name)
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                found.append(.init(
                    url: url,
                    folderName: folder.name,
                    size: (attrs?[.size] as? Int64) ?? 0,
                    modified: (attrs?[.modificationDate] as? Date) ?? .distantPast))
            }
        }
        return found.sorted { $0.modified > $1.modified }
    }
}
