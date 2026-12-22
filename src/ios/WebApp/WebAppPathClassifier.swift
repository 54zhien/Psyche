import Foundation

private let classifierLogger = AppLogger(category: "WebAppClassifier")

/// Reverses `WebAppPathResolver`: given a host file URL, classifies it back into `(scope, scopeContext,
/// htmlPath)` so the "Add to Home Screen" flow can persist a stable WebAppShortcut row.
@MainActor
enum WebAppPathClassifier {
    struct Classified {
        let scope: WebAppPathScope
        let scopeContext: String?
        /// Path component appended to the scope base.
        let htmlPath: String
    }

    static func classify(hostURL: URL) -> Classified? {
        let target = hostURL.standardizedFileURL.path

        let psycheBase = AIChatViewModel.psychePersistentBase.standardizedFileURL.path
        if target.hasPrefix(psycheBase + "/") {
            let rel = String(target.dropFirst(psycheBase.count + 1))
            let parts = rel.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count >= 3 {
                let sid = String(parts[0])
                let sub = String(parts[1])
                let rest = String(parts[2])
                switch sub {
                case "attachments":
                    return Classified(scope: .sessionAttachment, scopeContext: sid, htmlPath: rest)
                case "workspace":
                    return Classified(scope: .sessionWorkspace, scopeContext: sid, htmlPath: rest)
                default:
                    classifierLogger.info("classify: psyche subdir not supported sub=\(sub) rel=\(rel)")
                    return nil
                }
            }
            return nil
        }

        let sharedBase = AIChatViewModel.psycheSharedPersistentDir.standardizedFileURL.path
        if target.hasPrefix(sharedBase + "/") {
            let rel = String(target.dropFirst(sharedBase.count + 1))
            return Classified(scope: .shared, scopeContext: nil, htmlPath: rel)
        }

        let manager = MountedFoldersManager.shared
        for entry in manager.entries {
            guard let root = manager.resolvedURL(for: entry.id) else { continue }
            let rootPath = root.standardizedFileURL.path
            if target.hasPrefix(rootPath + "/") {
                let rel = String(target.dropFirst(rootPath.count + 1))
                return Classified(scope: .mount,
                                  scopeContext: entry.id.uuidString,
                                  htmlPath: rel)
            }
            if target == rootPath {
                return nil
            }
        }

        classifierLogger.info("classify: target not in any known scope: \(target)")
        return nil
    }
}
