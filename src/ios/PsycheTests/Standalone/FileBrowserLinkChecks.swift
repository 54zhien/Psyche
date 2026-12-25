import Foundation

/// All operations are confined to a newly created temporary directory.
@main
struct FileBrowserLinkChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PsycheLinkChecks-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let target = root.appendingPathComponent("target", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let child = target.appendingPathComponent("child.txt")
        try Data("keep".utf8).write(to: child)
        let fileLink = root.appendingPathComponent("file-link")
        let dirLink = root.appendingPathComponent("dir-link")
        let dangling = root.appendingPathComponent("dangling")
        try fm.createSymbolicLink(at: fileLink, withDestinationURL: child)
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: target)
        try fm.createSymbolicLink(at: dangling, withDestinationURL: root.appendingPathComponent("missing"))

        // Sequential removal also covers the per-entry behavior of a batch.
        for link in [fileLink, dirLink, dangling] {
            precondition(FileBrowserLinkSafety.isLink(at: link))
            try FileBrowserLinkSafety.removeLink(at: link)
            precondition(!FileBrowserLinkSafety.isLink(at: link))
            precondition(fm.fileExists(atPath: target.path))
            let contents = try Data(contentsOf: child)
            precondition(contents == Data("keep".utf8))
        }

        // A stale listing must never turn an unlink into recursive deletion.
        do {
            try FileBrowserLinkSafety.removeLink(at: target)
            preconditionFailure("A directory must not be removed as a link")
        } catch {
            precondition(fm.fileExists(atPath: child.path))
        }

        // Navigating into a link edits the chosen child of the target folder.
        let folderLink = root.appendingPathComponent("folder-link")
        try fm.createSymbolicLink(at: folderLink, withDestinationURL: target)
        let entry = FileBrowserLinkSafety.entryURL(in: folderLink, named: "child.txt")
        precondition(entry.standardized == child.resolvingSymlinksInPath().standardized)
        try fm.removeItem(at: entry)
        precondition(!fm.fileExists(atPath: child.path))
        precondition(FileBrowserLinkSafety.isLink(at: folderLink))
        precondition(fm.fileExists(atPath: target.path))
        print("File browser link checks passed")
    }
}
