import Foundation

private let resolverLogger = AppLogger(category: "WebAppResolver")

/// Translates a `(scope, scopeContext, relativeHtmlPath)` triple into the host file URL of the HTML and
/// a base directory the WebView should be granted read-access to.
enum WebAppPathResolver {
    struct Resolved {
        let htmlURL: URL
        /// The directory passed to `loadFileURL(_:allowingReadAccessTo:)`.
        let readAccessRoot: URL
    }

    enum ResolveError: Error, CustomStringConvertible {
        case missingContext
        case unknownMount
        case sourceMissing
        case escapesScope

        var description: String {
            switch self {
            case .missingContext: return "WebApp shortcut is missing scope context (sessionId or mountId)."
            case .unknownMount:   return "Mount no longer exists or hasn't been authorized in this run."
            case .sourceMissing:  return "Source HTML file is missing — the file may have been moved or deleted."
            case .escapesScope:   return "WebApp shortcut path escapes its scope and was rejected."
            }
        }
    }

    /// Resolve a shortcut to a host URL pair.
    @MainActor
    static func resolve(_ shortcut: WebAppShortcut) throws -> Resolved {
        let base: URL
        switch shortcut.pathScope {
        case .sessionAttachment:
            guard let sid = shortcut.scopeContext else { throw ResolveError.missingContext }
            base = AIChatViewModel.psycheAttachmentsPersistentDir(for: sid)
        case .sessionWorkspace:
            guard let sid = shortcut.scopeContext else { throw ResolveError.missingContext }
            base = AIChatViewModel.psycheWorkspacePersistentDir(for: sid)
        case .shared:
            base = AIChatViewModel.psycheSharedPersistentDir
        case .mount:
            guard let raw = shortcut.scopeContext, let mountId = UUID(uuidString: raw) else {
                throw ResolveError.missingContext
            }
            guard let mountRoot = MountedFoldersManager.shared.resolvedURL(for: mountId) else {
                throw ResolveError.unknownMount
            }
            base = mountRoot
        }

        let trimmed = shortcut.htmlPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let candidate = base.appendingPathComponent(trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let scopeRoot = base.standardizedFileURL.resolvingSymlinksInPath()

        if !candidate.path.hasPrefix(scopeRoot.path + "/") && candidate.path != scopeRoot.path {
            resolverLogger.warning("resolve: path escapes scope; candidate=\(candidate.path) scopeRoot=\(scopeRoot.path)")
            throw ResolveError.escapesScope
        }

        if !FileManager.default.fileExists(atPath: candidate.path) {
            throw ResolveError.sourceMissing
        }

        let readAccessRoot: URL
        switch shortcut.pathScope {
        case .sessionAttachment, .sessionWorkspace:
            readAccessRoot = base.deletingLastPathComponent()
                .standardizedFileURL
                .resolvingSymlinksInPath()
        case .shared, .mount:
            readAccessRoot = scopeRoot
        }

        guard candidate.path == readAccessRoot.path
                || candidate.path.hasPrefix(readAccessRoot.path + "/") else {
            resolverLogger.warning("resolve: html not under readAccessRoot; html=\(candidate.path) root=\(readAccessRoot.path)")
            throw ResolveError.escapesScope
        }

        return Resolved(htmlURL: candidate, readAccessRoot: readAccessRoot)
    }
}
