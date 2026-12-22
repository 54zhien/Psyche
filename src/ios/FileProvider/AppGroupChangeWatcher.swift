import Foundation
import FileProvider
import UIKit

/// Watches the App Group `PsycheFileProvider/{shared,skills,memory}/` subtrees and signals the
/// FileProvider extension whenever directory contents change.
final class AppGroupChangeWatcher: @unchecked Sendable {
    static let shared = AppGroupChangeWatcher()

    private let logger = AppLogger(category: "FPWatcher")
    private let queue = DispatchQueue(label: "com.psyche.app.fpwatcher", qos: .utility)
    private let domainIdentifier = NSFileProviderDomainIdentifier("com.psyche.app.files")

    /// Hard cap on simultaneous watched directories.
    private let maxWatches = 180

    private struct Watch {
        let url: URL
        let rootKey: String
        let relativePath: String
        let source: DispatchSourceFileSystemObject
        var childNames: Set<String>
    }

    private var watches: [URL: Watch] = [:]
    private var pendingSignals: [NSFileProviderItemIdentifier: DispatchWorkItem] = [:]
    private let signalCoalesceMs = 250
    private var started = false

    private init() {}

    /// Start watching the three exposed roots.
    func start() {
        queue.sync {
            guard !started else { return }
            started = true
            startLocked()
        }
    }

    private func startLocked() {
        let fm = FileManager.default
        guard fm.containerURL(forSecurityApplicationGroupIdentifier: SharedContainerStore.appGroupID) != nil else {
            logger.info("[FPWatcher] App Group container unavailable — skipping FileProvider directory watches")
            return
        }
        let roots: [(URL, String)] = [
            (AIChatViewModel.psycheSharedPersistentDir, "shared"),
            (AIChatViewModel.psycheSkillsPersistentDir, "skills"),
            (AIChatViewModel.psycheMemoryPersistentDir, "memory"),
        ]

        for (rootURL, rootKey) in roots {
            try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
            let beforeCount = watches.count
            attachRecursive(at: rootURL, rootKey: rootKey, relativePath: "")
            let attached = watches.count - beforeCount
            let topChildren = (try? fm.contentsOfDirectory(atPath: rootURL.path).count) ?? -1
            logger.info("[FPSyncTrace] root=\(rootKey) path=\(rootURL.path) watchesAttached=\(attached) topLevelChildren=\(topChildren)")
        }

        logger.info("started — watching \(self.watches.count) directories")

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func handleForeground() {
        queue.async { [weak self] in
            guard let self else { return }
            for (_, watch) in self.watches {
                self.reconcileChildren(watch: watch)
            }
            for rootKey in ["shared", "skills", "memory"] {
                self.scheduleSignal(itemID: NSFileProviderItemIdentifier(rootKey))
            }
            self.scheduleSignal(itemID: .workingSet)
        }
    }

    // MARK: - Watch lifecycle

    /// Timestamp of the last "watch cap reached" warning.
    private var lastCapLogAt: Date = .distantPast

    private func logCapReached(prunedAt url: URL) {
        guard Date().timeIntervalSince(lastCapLogAt) >= 60 else { return }
        lastCapLogAt = Date()
        logger.warning("watch cap reached (\(self.maxWatches)); pruning walk at \(url.path) — deeper directories are unwatched until something else detaches")
    }

    /// Attach a watch to `url` and recursively to all existing subdirectories.
    private func attachRecursive(at url: URL, rootKey: String, relativePath: String) {
        guard watches.count < maxWatches || watches[url] != nil else {
            logCapReached(prunedAt: url)
            return
        }
        attachWatch(at: url, rootKey: rootKey, relativePath: relativePath)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]) else { return }
        for child in entries {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let childRel = relativePath.isEmpty
                ? child.lastPathComponent
                : "\(relativePath)/\(child.lastPathComponent)"
            attachRecursive(at: child, rootKey: rootKey, relativePath: childRel)
        }
    }

    private func attachWatch(at url: URL, rootKey: String, relativePath: String) {
        guard watches[url] == nil else { return }
        guard watches.count < maxWatches else {
            logCapReached(prunedAt: url)
            return
        }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            logger.warning("open(O_EVTONLY) failed for \(url.path) errno=\(errno)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue)

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let mask = source.data
            self.handleEvent(url: url, rootKey: rootKey,
                             relativePath: relativePath, mask: mask)
        }
        source.setCancelHandler { close(fd) }
        source.resume()

        let initialChildren = listImmediateChildren(at: url)
        watches[url] = Watch(
            url: url, rootKey: rootKey, relativePath: relativePath,
            source: source, childNames: initialChildren)
    }

    private func detachWatch(at url: URL) {
        guard let watch = watches.removeValue(forKey: url) else { return }
        watch.source.cancel()
    }

    /// Detach watches for `url` and all its descendants.
    private func detachSubtree(at url: URL) {
        let prefix = url.path
        let toRemove = watches.keys.filter {
            $0.path == prefix || $0.path.hasPrefix(prefix + "/")
        }
        for key in toRemove {
            detachWatch(at: key)
        }
    }

    // MARK: - Event handling

    private func handleEvent(url: URL, rootKey: String,
                             relativePath: String,
                             mask: DispatchSource.FileSystemEvent) {
        if mask.contains(.delete) || mask.contains(.rename) {
            detachSubtree(at: url)
            scheduleSignalForParent(rootKey: rootKey, relativePath: relativePath)
            return
        }

        scheduleSignalFor(rootKey: rootKey, relativePath: relativePath)
        if let watch = watches[url] {
            reconcileChildren(watch: watch)
        }
    }

    /// Compare the watched directory's current entries to the cached child snapshot; attach watches for new
    /// subdirs, detach for removed ones.
    private func reconcileChildren(watch: Watch) {
        let current = listImmediateChildren(at: watch.url)
        let added = current.subtracting(watch.childNames)
        let removed = watch.childNames.subtracting(current)

        if !added.isEmpty || !removed.isEmpty {
            logger.info("[FPSyncTrace] reconcile rootKey=\(watch.rootKey) depth=\(watch.relativePath.isEmpty ? 0 : watch.relativePath.split(separator: "/").count) added=\(added.count) removed=\(removed.count)")
        }

        for name in added {
            let childURL = watch.url.appendingPathComponent(name)
            let isDir = (try? childURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let childRel = watch.relativePath.isEmpty
                ? name
                : "\(watch.relativePath)/\(name)"
            attachRecursive(at: childURL, rootKey: watch.rootKey, relativePath: childRel)
        }
        for name in removed {
            let childURL = watch.url.appendingPathComponent(name)
            detachSubtree(at: childURL)
        }

        if !added.isEmpty || !removed.isEmpty {
            if var stored = watches[watch.url] {
                stored.childNames = current
                watches[watch.url] = stored
            }
        }
    }

    private func listImmediateChildren(at url: URL) -> Set<String> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            atPath: url.path) else { return [] }
        return Set(entries)
    }

    // MARK: - Signal coalescing

    private func itemIdentifier(rootKey: String, relativePath: String) -> NSFileProviderItemIdentifier {
        if relativePath.isEmpty {
            return NSFileProviderItemIdentifier(rootKey)
        }
        return NSFileProviderItemIdentifier("\(rootKey)/\(relativePath)")
    }

    /// Fan-out the signal up the ancestor chain and to the working set.
    private func scheduleSignalFor(rootKey: String, relativePath: String) {
        scheduleSignal(itemID: itemIdentifier(rootKey: rootKey, relativePath: relativePath))
        var rel = relativePath
        while !rel.isEmpty {
            rel = (rel as NSString).deletingLastPathComponent
            if rel.isEmpty {
                scheduleSignal(itemID: NSFileProviderItemIdentifier(rootKey))
            } else {
                scheduleSignal(itemID: NSFileProviderItemIdentifier("\(rootKey)/\(rel)"))
            }
        }
        scheduleSignal(itemID: .workingSet)
    }

    private func scheduleSignalForParent(rootKey: String, relativePath: String) {
        let parentRel = (relativePath as NSString).deletingLastPathComponent
        scheduleSignalFor(rootKey: rootKey, relativePath: parentRel)
    }

    /// Coalesce repeated requests for the same enumerator into a single signal fired after
    /// `signalCoalesceMs`.
    private func scheduleSignal(itemID: NSFileProviderItemIdentifier) {
        pendingSignals[itemID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.deliverSignal(itemID: itemID)
        }
        pendingSignals[itemID] = work
        queue.asyncAfter(deadline: .now() + .milliseconds(signalCoalesceMs), execute: work)
    }

    private func deliverSignal(itemID: NSFileProviderItemIdentifier) {
        pendingSignals.removeValue(forKey: itemID)
        let domainID = domainIdentifier
        NSFileProviderManager.getDomainsWithCompletionHandler { [logger] domains, error in
            if let error {
                logger.warning("[FPSyncTrace] getDomains failed: \(error.localizedDescription)")
                return
            }
            guard let domain = domains.first(where: { $0.identifier == domainID }) else {
                logger.warning("[FPSyncTrace] domain \(domainID.rawValue) not registered — skipping signal id=\(itemID.rawValue)")
                return
            }
            NSFileProviderManager(for: domain)?.signalEnumerator(for: itemID) { signalErr in
                if let signalErr {
                    logger.warning("[FPSyncTrace] signalEnumerator(\(itemID.rawValue)) failed: \(signalErr.localizedDescription)")
                } else {
                    logger.debug("[FPSyncTrace] signalled id=\(itemID.rawValue)")
                }
            }
        }
    }
}
