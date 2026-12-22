//
//  PsycheURLScope.swift
//  Psyche
//

import Foundation

enum PsycheURLScope {

    /// Hosts served from the app-global directories (shared by all sessions).
    static let globalHosts: Set<String> = ["skills", "memory", "shared"]

    /// True when `candidatePath` is `rootPath` itself or a descendant of it.
    static func isContained(path candidatePath: String, in rootPath: String) -> Bool {
        containedResolved(URL(fileURLWithPath: candidatePath),
                          in: URL(fileURLWithPath: rootPath)) != nil
    }

    static func isContained(_ candidate: URL, in root: URL) -> Bool {
        containedResolved(candidate, in: root) != nil
    }

    /// The one containment rule: standardize, resolve symlinks on BOTH the root and the candidate, then
    /// prefix-check.
    static func containedResolved(_ candidate: URL, in root: URL) -> URL? {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = resolvedRoot.standardizedFileURL.path
        let candidatePath = resolvedCandidate.standardizedFileURL.path
        guard !rootPath.isEmpty else { return nil }
        if candidatePath == rootPath { return resolvedCandidate }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidatePath.hasPrefix(prefix) else { return nil }
        return resolvedCandidate
    }

    /// A host segment is a single path component.
    static func isSafeHostSegment(_ host: String) -> Bool {
        !host.isEmpty && host != "." && host != ".." && !host.contains("/")
    }

    /// Build `<root>/<host>/<subPath>`, resolve symlinks, and return the resolved URL only when it stays
    /// inside `root`. `nil` for an unsafe host or an escaping subpath/link.
    static func candidate(host: String, subPath: String, under root: URL) -> URL? {
        guard isSafeHostSegment(host) else { return nil }
        let candidate = root
            .appendingPathComponent(host, isDirectory: true)
            .appendingPathComponent(subPath)
        return containedResolved(candidate, in: root)
    }

    /// Resolve `candidate` under `root` and return it only when the resolved path is still contained AND
    /// exists.
    static func resolvedExisting(_ candidate: URL,
                                 under root: URL,
                                 fileManager: FileManager = .default) -> URL? {
        guard let resolved = containedResolved(candidate, in: root) else { return nil }
        return fileManager.fileExists(atPath: resolved.path) ? resolved : nil
    }

    /// First existing candidate among the decoded spellings, scoped to `root`.
    static func firstExisting(host: String,
                              subPaths: [String],
                              under root: URL,
                              fileManager: FileManager = .default) -> URL? {
        for subPath in subPaths {
            guard let url = candidate(host: host, subPath: subPath, under: root) else {
                continue
            }
            if fileManager.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The session id owning `fileURL` when it lives under one of the per-session buckets of `base`.
    static func sessionId(containing fileURL: URL, under base: URL) -> String? {
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        let relative = filePath.dropFirst(prefix.count)
        guard let sid = relative.split(separator: "/", maxSplits: 1).first else { return nil }
        let id = String(sid)
        guard isSafeHostSegment(id) else { return nil }
        return id
    }
}
