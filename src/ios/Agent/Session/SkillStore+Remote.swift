//
//  SkillStore+Remote.swift
//  PsycheApp
//
//  GitHub download and fakefs metadata helpers (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

extension SkillStore {
    // MARK: - Fakefs meta.db helpers

    private static let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var fakefsMetaDBPath: String {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("alpine-rootfs/meta.db").path
    }

    private func bindPathBlob(_ stmt: OpaquePointer, index: Int32, path: String) {
        let utf8 = Array(path.utf8)
        sqlite3_bind_blob(stmt, index, utf8, Int32(utf8.count), Self.SQLITE_TRANSIENT_PTR)
    }

    func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool) {
        var fdb: OpaquePointer?
        guard sqlite3_open_v2(fakefsMetaDBPath, &fdb, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let fdb else { return }
        defer { sqlite3_close(fdb) }

        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(fdb, "SELECT inode FROM paths WHERE path = ?", -1, &checkStmt, nil) == SQLITE_OK,
              let checkStmt else { return }
        defer { sqlite3_finalize(checkStmt) }

        bindPathBlob(checkStmt, index: 1, path: linuxPath)
        if sqlite3_step(checkStmt) == SQLITE_ROW { return }

        let mode: UInt32 = isDirectory ? 0o040755 : 0o100644
        var statBytes: [UInt8] = Array(repeating: 0, count: 16)
        let leMode = mode.littleEndian
        withUnsafeBytes(of: leMode) { src in
            for i in 0..<4 { statBytes[i] = src[i] }
        }

        var insertStatStmt: OpaquePointer?
        guard sqlite3_prepare_v2(fdb, "INSERT INTO stats (stat) VALUES (?)", -1, &insertStatStmt, nil) == SQLITE_OK,
              let insertStatStmt else { return }
        defer { sqlite3_finalize(insertStatStmt) }

        sqlite3_bind_blob(insertStatStmt, 1, statBytes, Int32(statBytes.count), Self.SQLITE_TRANSIENT_PTR)
        guard sqlite3_step(insertStatStmt) == SQLITE_DONE else { return }

        var insertPathStmt: OpaquePointer?
        guard sqlite3_prepare_v2(fdb, "INSERT OR REPLACE INTO paths (path, inode) VALUES (?, last_insert_rowid())", -1, &insertPathStmt, nil) == SQLITE_OK,
              let insertPathStmt else { return }
        defer { sqlite3_finalize(insertPathStmt) }

        bindPathBlob(insertPathStmt, index: 1, path: linuxPath)
        sqlite3_step(insertPathStmt)
    }

    func ensureParentDirsInMetaDB(for linuxPath: String) {
        var current = (linuxPath as NSString).deletingLastPathComponent
        var dirs: [String] = []
        while current != "/" && !current.isEmpty {
            dirs.append(current)
            current = (current as NSString).deletingLastPathComponent
        }
        for dir in dirs.reversed() {
            ensureFakefsMetadata(for: dir, isDirectory: true)
        }
    }

    // MARK: - Helpers

    /// Derive a human-readable name from a URL path (e.g. "user/repo/path/to/SKILL.md")
    static func nameFromURL(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        // Strip "SKILL.md" leaf so the path identifies the skill location
        var parts = url.pathComponents.filter { $0 != "/" }
        if parts.last?.uppercased() == "SKILL.MD" { parts.removeLast() }
        // For GitHub URLs, drop "blob/<branch>" segment
        if url.host == "github.com", parts.count >= 4,
           parts[2] == "blob" || parts[2] == "tree" {
            parts.removeSubrange(2...3)
        }
        return parts.isEmpty ? urlString : parts.joined(separator: "/")
    }

    static func slugify(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        return name
            .lowercased()
            .components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }

    // MARK: - GitHub Directory Discovery

    struct GitHubInfo {
        let user: String
        let repo: String
        let branch: String
        /// Directory path (without SKILL.md leaf)
        let dirPath: String
    }

    /// Parse a GitHub URL into components. Returns nil for non-GitHub URLs.
    static func parseGitHubURL(_ urlString: String) -> GitHubInfo? {
        let normalized = normalizeURL(urlString)
        // Handle raw.githubusercontent.com URLs
        if normalized.contains("raw.githubusercontent.com") {
            guard let url = URL(string: normalized) else { return nil }
            let parts = url.pathComponents.filter { $0 != "/" }
            // raw URL: /user/repo/branch/path/to/SKILL.md
            guard parts.count >= 3 else { return nil }
            let user = parts[0], repo = parts[1], branch = parts[2]
            let pathParts = Array(parts[3...])
            var dirParts = pathParts
            if dirParts.last?.uppercased() == "SKILL.MD" { dirParts.removeLast() }
            return GitHubInfo(user: user, repo: repo, branch: branch, dirPath: dirParts.joined(separator: "/"))
        }

        guard let url = URL(string: normalized), url.host == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        // github.com/user/repo/blob|tree/branch/path/...
        guard parts.count >= 4 else { return nil }
        let user = parts[0], repo = parts[1], branch = parts[3]
        var pathParts = Array(parts[4...])
        if pathParts.last?.uppercased() == "SKILL.MD" { pathParts.removeLast() }
        return GitHubInfo(user: user, repo: repo, branch: branch, dirPath: pathParts.joined(separator: "/"))
    }

    /// Aggregate outcome of a sibling-file download walk.
    /// Mirrors Android `SiblingDownloadOutcome`. `reason` is non-nil when the
    /// recursion bailed before listing or when at least one file failed.
    struct SiblingDownloadOutcome {
        let filesWritten: Int
        let filesFailed: Int
        let reason: String?
        var isComplete: Bool { filesFailed == 0 && reason == nil }
    }

    /// Mutable accumulator threaded through the recursion. Records counts
    /// plus the FIRST human-readable reason so the UI can show one specific
    /// cause (e.g. "GitHub API 403 (rate limited)") rather than a generic
    /// "some files failed".
    private final class AggregateOutcome {
        var filesWritten = 0
        var filesFailed = 0
        var firstReason: String?
        func recordFailure(_ reason: String) {
            filesFailed += 1
            if firstReason == nil { firstReason = reason }
        }
        func recordReason(_ reason: String) {
            if firstReason == nil { firstReason = reason }
        }
    }

    /// Recursively download all files from the GitHub directory containing SKILL.md,
    /// including subdirectories.
    /// Uses the public GitHub Contents API: GET /repos/:owner/:repo/contents/:path?ref=:branch
    func downloadSiblingFiles(ghInfo: GitHubInfo, destDir: URL, skill: Skill) async -> SiblingDownloadOutcome {
        let logger = AppLogger(category: "SkillStore")
        logger.info("[siblings] start skill=\(skill.id) dir=\(ghInfo.dirPath) repo=\(ghInfo.user)/\(ghInfo.repo)@\(ghInfo.branch)")
        let agg = AggregateOutcome()
        await downloadGitHubDirectory(
            user: ghInfo.user, repo: ghInfo.repo, branch: ghInfo.branch,
            remotePath: ghInfo.dirPath,
            localDir: destDir, relativeTo: "",
            skill: skill, depth: 0, outcome: agg
        )
        logger.info("[siblings] done skill=\(skill.id) written=\(agg.filesWritten) failed=\(agg.filesFailed) reason=\(agg.firstReason ?? "(none)")")
        return SiblingDownloadOutcome(
            filesWritten: agg.filesWritten,
            filesFailed: agg.filesFailed,
            reason: agg.firstReason
        )
    }

    /// Recursively download a GitHub directory's contents.
    /// - Parameters:
    ///   - remotePath: The full path in the repo (e.g. "bilibili-hub" or "bilibili-hub/src")
    ///   - localDir: The skill's root directory on disk
    ///   - relativeTo: The relative subdirectory path (e.g. "" or "src/utils")
    private func downloadGitHubDirectory(
        user: String, repo: String, branch: String,
        remotePath: String, localDir: URL, relativeTo: String,
        skill: Skill, depth: Int, outcome: AggregateOutcome
    ) async {
        let logger = AppLogger(category: "SkillStore")
        if depth > 5 {
            let msg = "Max recursion depth (5) at \(remotePath) — stopping"
            logger.warning("[siblings] \(msg)")
            outcome.recordReason(msg)
            return
        }

        let encodedPath = remotePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? remotePath
        let apiURL = "https://api.github.com/repos/\(user)/\(repo)/contents/\(encodedPath)?ref=\(branch)"

        // 1-shot retry on transient failures (HTTP 403/429/5xx, network exception).
        // Mirrors the Android side; 403 is almost always anonymous rate limit.
        guard let body = await fetchContentsWithRetry(apiURL: apiURL, outcome: outcome) else { return }

        let items: [[String: Any]]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: body) as? [[String: Any]] else {
                let snippet = String(data: body, encoding: .utf8)?.prefix(160) ?? "(non-utf8)"
                let msg = "GitHub contents API returned non-array JSON for \(remotePath): \(snippet)"
                logger.warning("[siblings] \(msg)")
                outcome.recordReason(msg)
                return
            }
            items = parsed
        } catch {
            let msg = "GitHub contents API JSON decode failed for \(remotePath): \(error.localizedDescription)"
            logger.warning("[siblings] \(msg)")
            outcome.recordReason(msg)
            return
        }

        for item in items {
            guard let name = item["name"] as? String,
                  let type = item["type"] as? String else { continue }

            let relPath = relativeTo.isEmpty ? name : "\(relativeTo)/\(name)"

            if type == "dir" {
                // Recurse into subdirectory
                let subRemote = remotePath.isEmpty ? name : "\(remotePath)/\(name)"
                await downloadGitHubDirectory(
                    user: user, repo: repo, branch: branch,
                    remotePath: subRemote, localDir: localDir, relativeTo: relPath,
                    skill: skill, depth: depth + 1, outcome: outcome
                )
                continue
            }

            guard type == "file",
                  // Skip SKILL.md at root (already imported)
                  !(relativeTo.isEmpty && name.uppercased() == "SKILL.MD")
            else { continue }
            guard let downloadURL = item["download_url"] as? String, !downloadURL.isEmpty else {
                logger.warning("[siblings] missing download_url for \(relPath) — skipping")
                outcome.recordFailure("Missing download_url for \(relPath)")
                continue
            }

            guard let fileData = await fetchBytesWithRetry(downloadURL: downloadURL) else {
                let msg = "Failed to download \(relPath) from \(downloadURL)"
                logger.warning("[siblings] \(msg)")
                outcome.recordFailure(msg)
                continue
            }

            // Write to Library skill dir only if content changed or new
            let destFile = localDir.appendingPathComponent(relPath)
            try? fm.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let existingData = try? Data(contentsOf: destFile)
            if existingData != fileData {
                try? fileData.write(to: destFile)

                // Sync to rootfs only when file changed
                let rootfsDir = rootfsSkillsDir.appendingPathComponent(skill.id)
                let rootfsDest = rootfsDir.appendingPathComponent(relPath)
                try? fm.createDirectory(at: rootfsDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fileData.write(to: rootfsDest)
                logger.info("[siblings] wrote \(relPath) (\(fileData.count)B)")
            } else {
                logger.info("[siblings] kept \(relPath) (unchanged, \(fileData.count)B)")
            }
            outcome.filesWritten += 1

            // Ensure fakefs metadata for file and parent dirs
            let linuxPath = "/var/psyche/skills/\(skill.id)/\(relPath)"
            ensureParentDirsInMetaDB(for: linuxPath)
            ensureFakefsMetadata(for: linuxPath, isDirectory: false)
        }
    }

    /// Fetch a GitHub Contents-API URL, retrying once on transient failure
    /// (HTTP 403/429/5xx, URLError). Returns the response body on success or
    /// nil on permanent failure — in which case the failure reason is
    /// recorded into [outcome] so the UI can surface it.
    private func fetchContentsWithRetry(apiURL: String, outcome: AggregateOutcome) async -> Data? {
        let logger = AppLogger(category: "SkillStore")
        guard let url = URL(string: apiURL) else {
            outcome.recordReason("Invalid GitHub contents URL: \(apiURL)")
            return nil
        }
        var lastReason: String?
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let httpResp = response as? HTTPURLResponse else {
                    lastReason = "GitHub contents API non-HTTP response for \(apiURL)"
                    continue
                }
                if (200..<300).contains(httpResp.statusCode) {
                    return data
                }
                let isTransient = httpResp.statusCode == 403 || httpResp.statusCode == 429 || (500..<600).contains(httpResp.statusCode)
                let hint = httpResp.statusCode == 403 ? " (likely anonymous rate limit — wait an hour or sign in)" : ""
                lastReason = "GitHub contents API HTTP \(httpResp.statusCode)\(hint) for \(apiURL)"
                if !isTransient {
                    logger.warning("[siblings] non-retryable \(lastReason ?? "?")")
                    outcome.recordReason(lastReason!)
                    return nil
                }
            } catch {
                lastReason = "GitHub contents API \(type(of: error)): \(error.localizedDescription) for \(apiURL)"
            }
            if attempt == 0 {
                logger.warning("[siblings] retrying after transient failure: \(lastReason ?? "?")")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        logger.warning("[siblings] both attempts failed: \(lastReason ?? "?")")
        outcome.recordReason(lastReason ?? "GitHub contents API unavailable")
        return nil
    }

    /// Same retry policy as `fetchContentsWithRetry`, for raw file blobs.
    private func fetchBytesWithRetry(downloadURL: String) async -> Data? {
        let logger = AppLogger(category: "SkillStore")
        guard let url = URL(string: downloadURL) else { return nil }
        for attempt in 0..<2 {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse {
                    if (200..<300).contains(http.statusCode) { return data }
                    let isTransient = http.statusCode == 403 || http.statusCode == 429 || (500..<600).contains(http.statusCode)
                    if !isTransient {
                        logger.warning("[siblings] HTTP \(http.statusCode) non-retryable for \(downloadURL)")
                        return nil
                    }
                    logger.warning("[siblings] HTTP \(http.statusCode) on \(downloadURL) (attempt \(attempt + 1))")
                }
            } catch {
                logger.warning("[siblings] \(type(of: error)): \(error.localizedDescription) for \(downloadURL) (attempt \(attempt + 1))")
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        return nil
    }

    /// Normalize the input URL: add https:// if missing.
    private static func normalizeURL(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { return trimmed }
        return "https://\(trimmed)"
    }

    static func githubToRawURL(_ urlString: String) throws -> URL {
        let normalized = normalizeURL(urlString)
        NSLog("[SkillStore] githubToRawURL input: %@ → normalized: %@", urlString, normalized)
        if normalized.contains("raw.githubusercontent.com") {
            guard let url = URL(string: normalized) else { throw SkillError.invalidURL }
            if url.lastPathComponent != "SKILL.md" {
                return url.appendingPathComponent("SKILL.md")
            }
            return url
        }

        guard let url = URL(string: normalized),
              url.host == "github.com" else {
            throw SkillError.invalidURL
        }

        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4 else { throw SkillError.invalidURL }

        let user = parts[0]
        let repo = parts[1]
        let branch = parts[3]
        let pathParts = Array(parts[4...])
        var path = pathParts.joined(separator: "/")

        if !path.hasSuffix("SKILL.md") {
            path = path.isEmpty ? "SKILL.md" : "\(path)/SKILL.md"
        }

        let rawURLString = "https://raw.githubusercontent.com/\(user)/\(repo)/\(branch)/\(path)"
        guard let rawURL = URL(string: rawURLString) else { throw SkillError.invalidURL }
        return rawURL
    }
}
