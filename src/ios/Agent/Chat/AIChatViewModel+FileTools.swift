import Foundation
import SQLite3
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - File Tool Execution

extension AIChatViewModel {

    // MARK: - File Tool Execution

    struct FileToolResult {
        let output: String
        let success: Bool
    }

    /// payload is an offload placeholder rather than real content.
    static func offloadPlaceholderRefusal(
        field: String, value: String, path: String
    ) -> FileToolResult? {
        guard Self.isOffloadedStub(value) else { return nil }
        let prefix = offloadedStubPrefix
        logger.warning("[FileTools] REFUSED offload-placeholder write field=\(field) path=\(path)")
        return FileToolResult(
            output: """
            Error: `\(field)` is an offload placeholder ("\(prefix) …"), not real content — \
            the original text was moved out of context to free tokens and only this reference \
            remains in the conversation. Nothing was written to \(path); the file is unchanged. \
            Use file_read on the path named inside the placeholder to recover the real content, \
            then re-issue this write with it.
            """,
            success: false
        )
    }

    /// Snapshot all files under /var/psyche/ with their modification dates.
    func snapshotPsycheFiles() -> [String: Date] {
        let fm = FileManager.default
        guard let hostBase = resolveHostPath(Self.psycheLinuxBaseDir) else { return [:] }
        guard fm.fileExists(atPath: hostBase.path) else { return [:] }
        let resolvedBase = hostBase.resolvingSymlinksInPath().path

        var fileURLs: [URL] = []
        autoreleasepool {
            guard let enumerator = fm.enumerator(at: hostBase,
                                                 includingPropertiesForKeys: [.contentModificationDateKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            while let obj = enumerator.nextObject() {
                guard let fileURL = obj as? URL else { continue }
                fileURLs.append(fileURL)
            }
        }

        var result: [String: Date] = [:]
        result.reserveCapacity(fileURLs.count)
        for fileURL in fileURLs {
            autoreleasepool {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir) else { return }
                if isDir.boolValue { return }

                let resolvedFile = fileURL.resolvingSymlinksInPath().path
                let relativePath = resolvedFile.replacingOccurrences(of: resolvedBase, with: "")
                let linuxPath = Self.psycheLinuxBaseDir + relativePath
                let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                result[linuxPath] = modDate
            }
        }
        return result
    }

    /// Resolve a psyche:// URL string to a host filesystem URL.
    private func resolvePsycheURL(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString), url.scheme == "psyche",
              let host = url.host else { return nil }
        let base: URL
        let botBinding = fsSessionId.flatMap { PsycheFsRouter.shared.botBinding(for: $0) }
        if let binding = botBinding {
            switch host {
            case "workspace":
                base = BotDirectoryLayout.workspaceDir(for: binding.botId)
            case "memory":
                base = BotDirectoryLayout.memoryDir(for: binding.botId)
            case "browser":
                base = BotDirectoryLayout.browserDir(for: binding.botId)
            case "shared":
                base = binding.isPrivate
                    ? BotDirectoryLayout.privateSharedDir(for: binding.botId)
                    : Self.psycheSharedPersistentDir
            case "skills":
                base = Self.psycheSkillsPersistentDir
            case "mcp-servers":
                base = Self.psycheMcpServersPersistentDir
            default:
                guard let sid = fsSessionId else { return nil }
                base = Self.psychePersistentBase
                    .appendingPathComponent(sid, isDirectory: true)
                    .appendingPathComponent(host, isDirectory: true)
            }
        } else {
            switch host {
            case "memory": base = Self.psycheMemoryPersistentDir
            case "skills": base = Self.psycheSkillsPersistentDir
            case "shared": base = Self.psycheSharedPersistentDir
            case "mcp-servers": base = Self.psycheMcpServersPersistentDir
            default:
                guard let sid = fsSessionId else { return nil }
                base = Self.psychePersistentBase
                    .appendingPathComponent(sid, isDirectory: true)
                    .appendingPathComponent(host, isDirectory: true)
            }
        }
        let subPaths = PsycheURLPathDecoding.subPathCandidates(for: url)
        let candidates = subPaths.map { base.appendingPathComponent($0) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
            ?? candidates.first
    }

    /// Convert a Linux path under /var/psyche/ to a psyche:// URL, or nil if not under /var/psyche/.
    func linuxPathToPsycheURL(_ path: String) -> String? {
        let prefix = "/var/psyche/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = String(path.dropFirst(prefix.count))
        guard let slashIdx = rest.firstIndex(of: "/") else { return nil }
        let namespace = String(rest[rest.startIndex..<slashIdx])
        let filename = String(rest[rest.index(after: slashIdx)...])
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        return "psyche://\(namespace)/\(encoded)"
    }

    /// Resolve a Linux path for direct file reads (read_image, file_read, file_write).
    func resolvePathForDirectRead(_ linuxPath: String) async -> URL? {
        if linuxPath.hasPrefix("/var/psyche/") || linuxPath == "/var/psyche" {
            if let resolved = await ISHExecutionCoordinator.shared.hostURL(for: linuxPath, sessionId: fsSessionId) {
                let exists = FileManager.default.fileExists(atPath: resolved.path)
                logger.notice("📂[RESOLVE] \(linuxPath) → \(resolved.path) exists=\(exists) sid=\(self.sessionId ?? "nil")")
                if exists { return resolved }
                logger.notice("📂[RESOLVE] stale mount entry, trying fallbacks…")
            }
            if let psycheURL = linuxPathToPsycheURL(linuxPath),
               let resolved = resolvePsycheURL(psycheURL) {
                let exists = FileManager.default.fileExists(atPath: resolved.path)
                logger.notice("📂[RESOLVE-sessionFallback] \(linuxPath) → \(resolved.path) exists=\(exists) sid=\(self.sessionId ?? "nil")")
                return resolved
            }
        }
        let fallback = resolveHostPath(linuxPath)
        let exists = fallback.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        logger.notice("📂[RESOLVE-hostPath] \(linuxPath) → hostPath=\(fallback?.path ?? "nil") exists=\(exists)")
        return fallback
    }

    /// Resolve a psyche:// URL or /var/psyche/ Linux path for direct reads.
    func resolvePsychePath(_ pathOrURL: String) async -> URL? {
        if pathOrURL.hasPrefix("psyche://") {
            guard let url = URL(string: pathOrURL), let host = url.host else { return nil }
            let subPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
            let linuxPath = "/var/psyche/\(host)" + (subPath.isEmpty ? "" : "/\(subPath)")
            return await resolvePathForDirectRead(linuxPath)
        }
        return await resolvePathForDirectRead(pathOrURL)
    }

    /// Resolve a Linux path (e.g. /tmp/test.py) to the host URL under data/.
    func resolveHostPath(_ linuxPath: String) -> URL? {
        guard linuxPath.hasPrefix("/"), !linuxPath.contains("..") else { return nil }
        let relative = String(linuxPath.dropFirst())
        if relative.isEmpty {
            return RootfsManager.shared.dataPath
        }
        return RootfsManager.shared.dataPath.appendingPathComponent(relative)
    }

    /// Ensure a path exists in meta.db so iSH can see it.
    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Bind a Linux path as a blob to a prepared statement parameter.
    private func bindPathBlob(_ stmt: OpaquePointer, index: Int32, path: String) {
        let utf8 = Array(path.utf8)
        sqlite3_bind_blob(stmt, index, utf8, Int32(utf8.count), Self.SQLITE_TRANSIENT)
    }

    /// Creates entries in both `stats` and `paths` tables if missing.
    func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool) {
        let metaDBPath = RootfsManager.shared.rootfsPath.appendingPathComponent("meta.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(metaDBPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let db else { return }
        defer { sqlite3_close(db) }

        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT inode FROM paths WHERE path = ?", -1, &checkStmt, nil) == SQLITE_OK,
              let checkStmt else { return }
        defer { sqlite3_finalize(checkStmt) }

        bindPathBlob(checkStmt, index: 1, path: linuxPath)

        if sqlite3_step(checkStmt) == SQLITE_ROW {
            return
        }

        let mode: UInt32 = isDirectory ? 0o040755 : 0o100644
        var statBytes: [UInt8] = Array(repeating: 0, count: 16)
        let leMode = mode.littleEndian
        withUnsafeBytes(of: leMode) { src in
            for i in 0..<4 { statBytes[i] = src[i] }
        }

        var insertStatStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO stats (stat) VALUES (?)", -1, &insertStatStmt, nil) == SQLITE_OK,
              let insertStatStmt else { return }
        defer { sqlite3_finalize(insertStatStmt) }

        sqlite3_bind_blob(insertStatStmt, 1, statBytes, Int32(statBytes.count), Self.SQLITE_TRANSIENT)
        guard sqlite3_step(insertStatStmt) == SQLITE_DONE else { return }

        var insertPathStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO paths (path, inode) VALUES (?, last_insert_rowid())", -1, &insertPathStmt, nil) == SQLITE_OK,
              let insertPathStmt else { return }
        defer { sqlite3_finalize(insertPathStmt) }

        bindPathBlob(insertPathStmt, index: 1, path: linuxPath)
        sqlite3_step(insertPathStmt)
    }

    /// Ensure all ancestor directories of a path exist in meta.db.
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

    /// Execute a file_read tool call via direct FileManager access.
    func executeFileRead(from json: String) async throws -> FileToolResult {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = dict["path"] as? String else {
            return FileToolResult(output: "Error: Missing required 'path' parameter", success: false)
        }

        guard let hostURL = await resolvePathForDirectRead(path) else {
            return FileToolResult(output: "Error: Invalid path: \(path)", success: false)
        }

        let offset = max(1, (dict["offset"] as? Int) ?? 1)
        let maxLines = dict["lines"] as? Int
        let kMaxFileReadChars = 80_000
        let requested = (dict["max_length"] as? Int) ?? Self.kMaxToolResultChars
        let maxLength = min(requested, kMaxFileReadChars)
        let direction = (dict["direction"] as? String)?.lowercased() ?? "head"

        guard FileManager.default.fileExists(atPath: hostURL.path) else {
            return FileToolResult(output: "Error: No such file: \(path)", success: false)
        }

        let fileData: Data
        do {
            fileData = try await FileToolIO.run("Reading \(path)", url: hostURL) { try FileToolIO.readData(hostURL, cancellation: $0) }
        } catch let ioError as FileToolIO.IOError {
            AppLogger(category: "FileTool").warning("[FileTool] read failed path=\(path): \(ioError)")
            return FileToolResult(output: "Error reading \(path): \(ioError)", success: false)
        } catch {
            return FileToolResult(output: "Error reading \(path): \(error.localizedDescription)", success: false)
        }


        let sampleSize = min(fileData.count, 512)
        let sample = fileData.prefix(sampleSize)
        if sample.contains(0) {
            let hexPreview = fileData.prefix(64).map { String(format: "%02x", $0) }.joined(separator: " ")
            return FileToolResult(
                output: "[\(path) | \(fileData.count) bytes | binary file]\nHex preview: \(hexPreview)",
                success: true
            )
        }

        guard let fullText = String(data: fileData, encoding: .utf8) else {
            return FileToolResult(output: "Error: \(path) is not valid UTF-8 text", success: false)
        }

        let allLines = fullText.components(separatedBy: "\n")
        let totalLines = allLines.count

        let selectedLines: ArraySlice<String>
        let displayStart: Int
        let displayEnd: Int

        if direction == "tail" {
            let lineLimit = maxLines ?? allLines.count
            let sliced = allLines.suffix(lineLimit)
            selectedLines = sliced
            displayStart = allLines.count - sliced.count + 1
            displayEnd = allLines.count
        } else {
            let startIdx = min(offset - 1, allLines.count)
            let lineLimit = maxLines ?? (allLines.count - startIdx)
            let endIdx = min(startIdx + lineLimit, allLines.count)
            selectedLines = allLines[startIdx..<endIdx]
            displayStart = startIdx + 1
            displayEnd = endIdx
        }
        var content = selectedLines.joined(separator: "\n")

        var wasTruncated = false
        var effectiveStart = displayStart
        var effectiveEnd = displayEnd
        var nextOffset: Int?
        if content.count > maxLength {
            wasTruncated = true
            if direction == "tail" {
                content = String(content.suffix(maxLength))
                if let firstNewline = content.firstIndex(of: "\n"),
                   content.distance(from: content.startIndex, to: firstNewline) < content.count - 1 {
                    content = String(content[content.index(after: firstNewline)...])
                }
                effectiveStart = displayEnd - content.components(separatedBy: "\n").count + 1
            } else {
                content = String(content.prefix(maxLength))
                if let lastNewline = content.lastIndex(of: "\n") {
                    content = String(content[content.startIndex..<lastNewline])
                }
                effectiveEnd = displayStart + content.components(separatedBy: "\n").count - 1
                if effectiveEnd < totalLines { nextOffset = effectiveEnd + 1 }
            }
        }

        let rangeInfo = "showing lines \(effectiveStart)-\(effectiveEnd) of \(totalLines)"
        var header = "[\(path) | \(fileData.count) bytes | \(totalLines) lines | \(rangeInfo)"
        if wasTruncated {
            header += " | truncated at \(maxLength) chars"
            if let nextOffset {
                header += ", next_offset=\(nextOffset)"
            } else {
                header += ", retry with a smaller lines value"
            }
        }
        header += "]"

        var output = "\(header)\n\(content)"
        if let psycheURL = linuxPathToPsycheURL(path) {
            output += "\npsyche_url: \(psycheURL)"
        }
        return FileToolResult(output: output, success: true)
    }

    /// Execute a file_write tool call via direct FileManager + meta.db update.
    func executeFileWrite(from json: String) async throws -> FileToolResult {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = dict["path"] as? String,
              let content = dict["content"] as? String else {
            return FileToolResult(output: "Error: Missing required 'path' and/or 'content' parameters", success: false)
        }

        #if DEBUG
        print("[FileWrite] ▶ START path=\(path) sessionId=\(self.sessionId ?? "<nil>") contentBytes=\(content.utf8.count)")
        #endif

        if let offloadRefusal = Self.offloadPlaceholderRefusal(
            field: "content", value: content, path: path
        ) {
            return offloadRefusal
        }

        if MountedFolderCoordinator.isLinuxPathUnderReadOnlyMount(path) {
            return FileToolResult(
                output: "Error: \(path) is inside a read-only mounted folder and cannot be modified. Toggle writability in Settings → Mount External Folders if this is a mistake.",
                success: false
            )
        }

        if path.hasPrefix("/var/psyche/mounts/"), let sid = self.sessionId {
            #if DEBUG
            let beforeSnap = await ISHExecutionCoordinator.shared.debugMountSnapshot()
            print("[FileWrite] ensureMounted BEFORE sid=\(sid) mountedSid=\(beforeSnap.sessionId ?? "<nil>") mountedPaths.count=\(beforeSnap.paths.count) keys=\(Array(beforeSnap.paths.keys))")
            #endif
            await ISHExecutionCoordinator.shared.ensureMounted(for: sid)
            #if DEBUG
            let afterSnap = await ISHExecutionCoordinator.shared.debugMountSnapshot()
            print("[FileWrite] ensureMounted AFTER sid=\(sid) mountedSid=\(afterSnap.sessionId ?? "<nil>") mountedPaths.count=\(afterSnap.paths.count) keys=\(Array(afterSnap.paths.keys))")
            for (k, v) in afterSnap.paths {
                print("[FileWrite]   mount[\(k)] -> \(v.path)")
            }
            #endif
        } else {
            #if DEBUG
            if path.hasPrefix("/var/psyche/mounts/") {
                print("[FileWrite] ensureMounted SKIPPED path=\(path) — sessionId is nil")
            }
            #endif
        }

        let hostURL: URL?
        if path.hasPrefix("/var/psyche/mounts/") {
            let mountURL = await ISHExecutionCoordinator.shared.hostURL(for: path)
            #if DEBUG
            print("[FileWrite] hostURL(for:\(path)) → \(mountURL?.path ?? "<nil>")")
            #endif
            if let mountURL {
                hostURL = mountURL
                logger.notice("📂[RESOLVE-write] \(path) → \(mountURL.path) (mount table, unconditional for writes)")
                #if DEBUG
                print("[FileWrite] using MOUNT-TABLE URL: \(mountURL.path)")
                #endif
            } else {
                hostURL = await resolvePathForDirectRead(path)
                #if DEBUG
                print("[FileWrite] mount table miss, resolvePathForDirectRead → \(hostURL?.path ?? "<nil>")")
                #endif
            }
        } else {
            hostURL = await resolvePathForDirectRead(path)
            #if DEBUG
            print("[FileWrite] non-mounts path, resolvePathForDirectRead → \(hostURL?.path ?? "<nil>")")
            #endif
        }

        guard let hostURL else {
            #if DEBUG
            print("[FileWrite] ✗ ABORT hostURL is nil for path=\(path)")
            #endif
            return FileToolResult(output: "Error: Invalid path: \(path)", success: false)
        }
        #if DEBUG
        print("[FileWrite] FINAL hostURL=\(hostURL.path)")
        #endif

        if MountedFolderCoordinator.isUnderReadOnlyMount(hostURL) {
            return FileToolResult(
                output: "Error: \(path) is inside a read-only mounted folder and cannot be modified. Toggle writability in Settings → Mount External Folders if this is a mistake.",
                success: false
            )
        }

        let appendMode = (dict["append"] as? Bool) ?? false
        let createDirs = (dict["create_dirs"] as? Bool) ?? false

        guard let contentData = content.data(using: .utf8) else {
            return FileToolResult(output: "Error: Content is not valid UTF-8", success: false)
        }

        if path.hasPrefix("/var/psyche/mounts/") {
            let resolvedPath = hostURL.standardizedFileURL.path
            let fakefsMountsPrefix = RootfsManager.shared.dataPath
                .appendingPathComponent("var/psyche/mounts").standardizedFileURL.path
            let sessionFallbackPrefix = Self.psychePersistentBase
                .standardizedFileURL.path
            #if DEBUG
            print("[FileWrite] defenseCheck resolved=\(resolvedPath)")
            print("[FileWrite] defenseCheck fakefsMountsPrefix=\(fakefsMountsPrefix)")
            print("[FileWrite] defenseCheck sessionFallbackPrefix=\(sessionFallbackPrefix)")
            print("[FileWrite] defenseCheck hitFakefs=\(resolvedPath.hasPrefix(fakefsMountsPrefix)) hitSessionFallback=\(resolvedPath.hasPrefix(sessionFallbackPrefix))")
            #endif
            if resolvedPath.hasPrefix(fakefsMountsPrefix)
                || resolvedPath.hasPrefix(sessionFallbackPrefix) {
                #if DEBUG
                print("[FileWrite] ✗ DEFENSE REJECT path=\(path) resolved=\(resolvedPath)")
                #endif
                return FileToolResult(
                    output: "Error: mount for \(path) is not active — the file would be written to an internal location invisible to both iSH and the real folder. Ensure the folder is mounted in Settings → Mount External Folders, then retry.",
                    success: false
                )
            }
        }

        do {
            try await FileToolIO.run("Writing \(path)", writes: true, url: hostURL) {
                try FileToolIO.writeData(contentData, to: hostURL, append: appendMode,
                                         createDirs: createDirs, cancellation: $0)
            }
            #if DEBUG
            print("[FileWrite] \(appendMode ? "APPENDED" : "WROTE") \(contentData.count) bytes to \(hostURL.path)")
            #endif
        } catch let ioError as FileToolIO.IOError {
            AppLogger(category: "FileTool").warning("[FileTool] write failed path=\(path): \(ioError)")
            return FileToolResult(output: "Error writing \(path): \(ioError)", success: false)
        } catch {
            #if DEBUG
            print("[FileWrite] ✗ WRITE ERROR path=\(path) url=\(hostURL.path) err=\(error.localizedDescription)")
            #endif
            return FileToolResult(output: "Error writing \(path): \(error.localizedDescription)", success: false)
        }

        if createDirs {
            let parentLinux = (path as NSString).deletingLastPathComponent
            ensureParentDirsInMetaDB(for: parentLinux)
        }
        ensureFakefsMetadata(for: path, isDirectory: false)

        let bytesWritten = contentData.count
        let action = appendMode ? "Appended" : "Wrote"
        var result = "\(action) to \(path) (\(bytesWritten) bytes)"
        if let psycheURL = linuxPathToPsycheURL(path) {
            result += "\npsyche_url: \(psycheURL)"
        }
        return FileToolResult(output: result, success: true)
    }

    func executeFileEdit(from json: String) async throws -> FileToolResult {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = dict["path"] as? String,
              let oldString = dict["old_string"] as? String,
              let newString = dict["new_string"] as? String else {
            return FileToolResult(output: "Error: Missing required parameters (path, old_string, new_string)", success: false)
        }

        if let offloadRefusal = Self.offloadPlaceholderRefusal(
            field: "new_string", value: newString, path: path
        ) {
            return offloadRefusal
        }

        if MountedFolderCoordinator.isLinuxPathUnderReadOnlyMount(path) {
            return FileToolResult(
                output: "Error: \(path) is inside a read-only mounted folder and cannot be modified. Toggle writability in Settings → Mount External Folders if this is a mistake.",
                success: false
            )
        }

        guard let hostURL = await resolvePathForDirectRead(path) else {
            return FileToolResult(output: "Error: Invalid path: \(path)", success: false)
        }

        if MountedFolderCoordinator.isUnderReadOnlyMount(hostURL) {
            return FileToolResult(
                output: "Error: \(path) is inside a read-only mounted folder and cannot be modified. Toggle writability in Settings → Mount External Folders if this is a mistake.",
                success: false
            )
        }

        guard FileManager.default.fileExists(atPath: hostURL.path) else {
            return FileToolResult(output: "Error: File does not exist: \(path). Use file_write to create new files.", success: false)
        }

        guard !oldString.isEmpty else {
            return FileToolResult(output: "Error: old_string must not be empty. Use file_write to create or overwrite files.", success: false)
        }

        let replaceAll = (dict["replace_all"] as? Bool) ?? false

        let outcome: FileToolIO.EditOutcome
        do {
            outcome = try await FileToolIO.run("Editing \(path)", writes: true, url: hostURL) {
                try FileToolIO.editFile(hostURL, path: path, oldString: oldString, newString: newString,
                                        replaceAll: replaceAll, cancellation: $0)
            }
        } catch let ioError as FileToolIO.IOError {
            AppLogger(category: "FileTool").warning("[FileTool] edit failed path=\(path): \(ioError)")
            return FileToolResult(output: "Error editing \(path): \(ioError)", success: false)
        } catch {
            return FileToolResult(output: "Error editing \(path): \(error.localizedDescription)", success: false)
        }
        guard case let .edited(replacementCount, bytes, fuzzyNote) = outcome else {
            if case let .failed(message) = outcome {
                return FileToolResult(output: message, success: false)
            }
            return FileToolResult(output: "Error editing \(path)", success: false)
        }

        ensureFakefsMetadata(for: path, isDirectory: false)

        let replacements = replacementCount == 1 ? "1 replacement" : "\(replacementCount) replacements"
        var result = "Edited \(path) (\(replacements), \(bytes) bytes)"
        if let note = fuzzyNote {
            result += " — \(note)"
        }
        if let psycheURL = linuxPathToPsycheURL(path) {
            result += "\npsyche_url: \(psycheURL)"
        }
        return FileToolResult(output: result, success: true)
    }

}
