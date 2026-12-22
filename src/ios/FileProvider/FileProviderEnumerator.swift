import FileProvider
import os.log

/// Enumerates the contents of a directory in the shared folder.
final class FileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerItemIdentifier: NSFileProviderItemIdentifier
    private let recursive: Bool
    private static let log = OSLog(subsystem: "com.psyche.app.FileProvider", category: "Enumerator")

    init(containerItemIdentifier: NSFileProviderItemIdentifier, recursive: Bool = false) {
        self.containerItemIdentifier = containerItemIdentifier
        self.recursive = recursive
        super.init()
    }

    func invalidate() {}

    // MARK: - Full enumeration (initial sync)

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let items = listItems()
        os_log("enumerateItems container=%{public}@ recursive=%d count=%d",
               log: Self.log, type: .info,
               containerItemIdentifier.rawValue, recursive ? 1 : 0, items.count)
        FPSyncTraceLog.log("enumerateItems id=\(containerItemIdentifier.rawValue) recursive=\(recursive) count=\(items.count)")
        observer.didEnumerate(items)
        observer.finishEnumerating(upTo: nil)
    }

    // MARK: - Change enumeration (incremental updates)

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let currentAnchor = buildSyncAnchor()
        let items = listItems()
        os_log("enumerateChanges container=%{public}@ anchorMatch=%d itemCount=%d",
               log: Self.log, type: .info,
               containerItemIdentifier.rawValue,
               syncAnchor == currentAnchor ? 1 : 0,
               items.count)
        FPSyncTraceLog.log("enumerateChanges id=\(containerItemIdentifier.rawValue) anchorOld=\(Self.hex(syncAnchor.rawValue)) anchorNew=\(Self.hex(currentAnchor.rawValue)) match=\(syncAnchor == currentAnchor) count=\(items.count)")

        if syncAnchor == currentAnchor {
            observer.finishEnumeratingChanges(upTo: currentAnchor, moreComing: false)
            return
        }

        observer.didUpdate(items)
        observer.finishEnumeratingChanges(upTo: currentAnchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(buildSyncAnchor())
    }

    /// Hex-encode an 8-byte anchor for human-readable log lines.
    private static func hex(_ data: Data) -> String {
        if data.count == 8 {
            return data.map { String(format: "%02x", $0) }.joined()
        }
        return "len=\(data.count)"
    }

    // MARK: - Helpers

    /// True if `name` looks like a FileProvider framework-reserved identifier.
    private static func isReservedIdentifier(_ name: String) -> Bool {
        return name.hasPrefix("NSFileProvider") && name.hasSuffix("Identifier")
    }

    /// Names of metadata files/dirs that historically lived under providerRoot and must never be exposed to
    /// iOS Files.
    private static let metadataBlacklist: Set<String> = [
        "mounted-folders.json",
        "logs",
    ]

    /// True if `name` is either a dotfile, reserved FP identifier, or a known metadata filename that must
    /// not appear in iOS Files.
    private static func isHiddenMetadata(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        if isReservedIdentifier(name) { return true }
        if metadataBlacklist.contains(name) { return true }
        return false
    }

    private func directoryURL() -> URL {
        if containerItemIdentifier == .rootContainer {
            return FileProviderExtension.providerRoot
        }
        return FileProviderExtension.providerRoot
            .appendingPathComponent(containerItemIdentifier.rawValue)
    }

    private func listItems() -> [FileProviderItem] {
        if containerItemIdentifier == .trashContainer {
            return []
        }

        let dirURL = directoryURL()
        let fm = FileManager.default
        if containerItemIdentifier == .rootContainer {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        if recursive {
            return listItemsRecursively(at: dirURL, parentIdentifier: containerItemIdentifier)
        }

        guard var contents = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        contents = contents.filter { !Self.isHiddenMetadata($0.lastPathComponent) }

        if containerItemIdentifier == .rootContainer {
            let visible = SharedFolderVisibility.visibleFolderNames
            contents = contents.filter { url in
                let name = url.lastPathComponent
                if SharedFolderVisibility.allFolderNames.contains(name) {
                    return visible.contains(name)
                }
                return true
            }
        }

        return contents.map { url in
            FileProviderItem(url: url, parentIdentifier: containerItemIdentifier)
        }
    }

    /// Recursively list all items under a directory for the working set.
    private func listItemsRecursively(at dirURL: URL, parentIdentifier: NSFileProviderItemIdentifier) -> [FileProviderItem] {
        let fm = FileManager.default
        guard var contents = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        contents = contents.filter { !Self.isHiddenMetadata($0.lastPathComponent) }

        let rootURL = FileProviderExtension.providerRoot
        if dirURL.standardized.path == rootURL.standardized.path {
            let visible = SharedFolderVisibility.visibleFolderNames
            contents = contents.filter { url in
                let name = url.lastPathComponent
                if SharedFolderVisibility.allFolderNames.contains(name) {
                    return visible.contains(name)
                }
                return true
            }
        }

        let root = rootURL.path
        var items: [FileProviderItem] = []
        for url in contents {
            let item = FileProviderItem(url: url, parentIdentifier: parentIdentifier)
            items.append(item)

            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let relative = url.path.replacingOccurrences(of: root, with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let childParentID = relative.isEmpty
                    ? NSFileProviderItemIdentifier.rootContainer
                    : NSFileProviderItemIdentifier(relative)
                items.append(contentsOf: listItemsRecursively(at: url, parentIdentifier: childParentID))
            }
        }
        return items
    }

    /// Build a compact, deterministic sync anchor from directory contents.
    private func buildSyncAnchor() -> NSFileProviderSyncAnchor {
        let items = listItems()

        var hash: UInt64 = UInt64(items.count)

        for name in SharedFolderVisibility.allFolderNames {
            let isVisible = SharedFolderVisibility.visibleFolderNames.contains(name)
            hash = hash &* 31 &+ (isVisible ? 1 : 0)
            for byte in name.utf8 {
                hash = hash &* 31 &+ UInt64(byte)
            }
        }

        for item in items {
            let mtime = item.contentModificationDate ?? Date.distantPast
            hash = hash &+ UInt64(bitPattern: Int64(mtime.timeIntervalSince1970 * 1000))
            for byte in item.itemIdentifier.rawValue.utf8 {
                hash = hash &* 31 &+ UInt64(byte)
            }
        }
        var hashBytes = hash
        return NSFileProviderSyncAnchor(Data(bytes: &hashBytes, count: 8))
    }

}
