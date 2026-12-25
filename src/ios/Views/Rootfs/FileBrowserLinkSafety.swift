import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Removes a directory entry without following its final symbolic link.
enum FileBrowserLinkSafety {
    static func entryURL(in directory: URL, named name: String) -> URL {
        // Resolve the parent only. The final component may itself be a link.
        directory.resolvingSymlinksInPath().appendingPathComponent(name)
    }

    static func isLink(at url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func removeLink(at url: URL) throws {
        // destinationOfSymbolicLink also works for dangling links. Never fall
        // back to recursive removal if the entry changed after listing.
        _ = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
        let errorCode = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return EINVAL }
            return unlink(path) == 0 ? 0 : errno
        }
        if errorCode != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
        }
    }
}
