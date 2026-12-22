import Foundation

private let logger = AppLogger(category: "Rclone")

/// Uploads a backup package to an rclone remote as ONE file, and reads packages back.
enum RcloneTransfer {

    struct Progress {
        let bytesSent: Int64
        let totalBytes: Int64
        /// Bytes per second, or nil until there is enough of a sample to mean anything.
        var bytesPerSecond: Double?

        var fraction: Double { totalBytes > 0 ? Double(bytesSent) / Double(totalBytes) : 0 }

        /// Seconds remaining at the current rate, or nil when that cannot be estimated.
        var secondsRemaining: Double? {
            guard let rate = bytesPerSecond, rate > 0 else { return nil }
            let left = totalBytes - bytesSent
            guard left > 0 else { return 0 }
            return Double(left) / rate
        }
    }

    enum TransferError: LocalizedError {
        case unreadableSource
        case remoteRejected(String)
        case sizeMismatch(expected: Int64, actual: Int64)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .unreadableSource: return AppLocalized("Couldn't read the backup file.")
            case .remoteRejected(let m): return m
            case .sizeMismatch(let expected, let actual):
                return AppLocalized("Upload verification failed: the server has \(actual) bytes but the backup is \(expected) bytes.")
            case .cancelled: return AppLocalized("Upload cancelled.")
            }
        }
    }

    // MARK: - Upload

    /// Upload `packageURL` into `remote` as a single object, verifying the uploaded size before the final
    /// rename.
    static func upload(packageURL: URL,
                       remote: RcloneRemoteStore.Remote,
                       backupId: String = "",
                       isCancelled: @escaping () -> Bool = { false },
                       progress: ((Progress) -> Void)? = nil) throws {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: packageURL.path)[.size] as? Int64)
        else { throw TransferError.unreadableSource }

        let name = packageURL.lastPathComponent
        let fs = RcloneRemoteStore.fsSpec(for: remote)
        let partial = remote.join("\(name).partial")
        let final = remote.join(name)

        sweepAbandonedPartials(fs: fs, remote: remote, keeping: partial)

        var lastError: Error?
        for attempt in 1...2 {
            if isCancelled() { throw TransferError.cancelled }
            if attempt > 1 {
                let deadline = Date().addingTimeInterval(Self.retryBackoff)
                while Date() < deadline {
                    if isCancelled() { throw TransferError.cancelled }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
            do {
                try runUploadJob(srcDir: packageURL.deletingLastPathComponent().path,
                                 srcName: name, fs: fs, partial: partial,
                                 size: size, isCancelled: isCancelled, progress: progress)
                let uploaded = try remoteSize(fs: fs, remote: partial)
                guard uploaded == size else {
                    throw TransferError.sizeMismatch(expected: size, actual: uploaded)
                }
                _ = try RcloneBridge.rpc("operations/movefile", [
                    "srcFs": fs, "srcRemote": partial,
                    "dstFs": fs, "dstRemote": final,
                ])
                progress?(Progress(bytesSent: size, totalBytes: size))
                logger.info("[Rclone] uploaded \(name) (\(size) bytes, verified) -> \(remote.name), attempt \(attempt)")
                return
            } catch {
                lastError = error
                _ = try? RcloneBridge.rpc("operations/deletefile",
                                          ["fs": fs, "remote": partial])
                if case TransferError.cancelled = error { throw error }
                logger.warning("[Rclone] upload attempt \(attempt) to '\(remote.name)' failed: \(error.localizedDescription)")
            }
        }
        throw TransferError.remoteRejected((lastError as? TransferError)?.errorDescription
                                           ?? lastError?.localizedDescription
                                           ?? "upload failed")
    }

    /// How long to wait before re-sending a failed package.
    private static let retryBackoff: TimeInterval = 3

    /// Run ONE upload as an async rclone job, reporting progress and honouring cancellation.
    private static func runUploadJob(srcDir: String,
                                     srcName: String,
                                     fs: String,
                                     partial: String,
                                     size: Int64,
                                     isCancelled: () -> Bool,
                                     progress: ((Progress) -> Void)?) throws {
        let group = "backup-\(UUID().uuidString)"
        let started = try RcloneBridge.rpc("operations/copyfile", [
            "srcFs": srcDir, "srcRemote": srcName,
            "dstFs": fs, "dstRemote": partial,
            "_async": true,
            "_group": group,
        ])
        guard let jobid = (started["jobid"] as? NSNumber)?.intValue else {
            logger.error("[Rclone] upload copyfile did not return a jobid; falling back to blocking copy")
            _ = try RcloneBridge.rpc("operations/copyfile", [
                "srcFs": srcDir, "srcRemote": srcName,
                "dstFs": fs, "dstRemote": partial,
            ])
            return
        }

        var cancelled = false
        var lastBytes: Int64 = 0
        var lastTick = Date()
        var smoothedRate: Double?
        while true {
            Thread.sleep(forTimeInterval: 0.25)

            if !cancelled && isCancelled() {
                cancelled = true
                _ = try? RcloneBridge.rpc("job/stop", ["jobid": jobid])
            }

            let status = (try? RcloneBridge.rpc("job/status", ["jobid": jobid])) ?? [:]
            let finished = (status["finished"] as? NSNumber)?.boolValue ?? false

            if !finished {
                let stats = (try? RcloneBridge.rpc("core/stats", ["group": group])) ?? [:]
                let moved = max(0, (stats["bytes"] as? NSNumber)?.int64Value ?? 0)

                let tick = Date()
                let elapsed = tick.timeIntervalSince(lastTick)
                if let reported = (stats["speed"] as? NSNumber)?.doubleValue, reported > 0 {
                    smoothedRate = reported
                } else if elapsed > 0.05 {
                    let instant = Double(moved - lastBytes) / elapsed
                    if instant >= 0 {
                        smoothedRate = smoothedRate.map { $0 * 0.7 + instant * 0.3 } ?? instant
                    }
                }
                if elapsed > 0.05 { lastBytes = moved; lastTick = tick }

                progress?(Progress(bytesSent: min(moved, size), totalBytes: size,
                                   bytesPerSecond: smoothedRate))
                continue
            }

            if cancelled { throw TransferError.cancelled }
            let success = (status["success"] as? NSNumber)?.boolValue ?? false
            if !success {
                let msg = (status["error"] as? String) ?? "transfer failed"
                throw RcloneBridge.RPCError(status: -1, payload: msg)
            }
            return
        }
    }

    /// Delete `.partial` scratch objects left by interrupted uploads.
    private static func sweepAbandonedPartials(fs: String,
                                               remote: RcloneRemoteStore.Remote,
                                               keeping current: String) {
        let dir = remote.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let out = try? RcloneBridge.rpc("operations/list", ["fs": fs, "remote": dir]),
              let list = out["list"] as? [[String: Any]] else { return }

        var removed = 0
        var bytes: Int64 = 0
        for e in list {
            let name = e["Name"] as? String ?? ""
            guard e["IsDir"] as? Bool != true,
                  name.hasSuffix(".partial") else { continue }
            let path = remote.join(name)
            guard path != current else { continue }
            bytes += (e["Size"] as? NSNumber)?.int64Value ?? 0
            if (try? RcloneBridge.rpc("operations/deletefile",
                                      ["fs": fs, "remote": path])) != nil {
                removed += 1
            }
        }
        if removed > 0 {
            logger.info("[Rclone] swept \(removed) abandoned .partial upload(s) from '\(remote.name)', freeing \(bytes) bytes")
        }
    }

    /// Size of a remote object, or throws if it does not exist.
    private static func remoteSize(fs: String, remote: String) throws -> Int64 {
        let out = try RcloneBridge.rpc("operations/stat", ["fs": fs, "remote": remote])
        guard let item = out["item"] as? [String: Any],
              let size = (item["Size"] as? NSNumber)?.int64Value
        else { throw TransferError.remoteRejected(AppLocalized("Uploaded file not found on the server.")) }
        return size
    }

    // MARK: - Reading back

    /// A backup package on a remote.
    struct RemotePackage: Identifiable, Sendable {
        var id: String { key }
        /// Path used to fetch it, relative to the remote's fs root.
        let key: String
        let displayName: String
        let size: Int64
        let modified: Date?
    }

    /// Every `.psychebak` in `remote`'s backup directory, newest first.
    static func listPackages(remote: RcloneRemoteStore.Remote) throws -> [RemotePackage] {
        let fs = RcloneRemoteStore.fsSpec(for: remote)
        let root = try RcloneBridge.rpc("operations/list",
                                        ["fs": fs, "remote": remote.path.trimmingCharacters(
                                            in: CharacterSet(charactersIn: "/"))])
        var found: [RemotePackage] = []
        for e in (root["list"] as? [[String: Any]]) ?? [] {
            let name = e["Name"] as? String ?? ""
            let isDir = e["IsDir"] as? Bool ?? false
            guard !isDir, !name.hasPrefix("."),
                  name.hasSuffix("." + BackupFormat.fileExtension) else { continue }
            found.append(RemotePackage(
                key: remote.join(name),
                displayName: name,
                size: (e["Size"] as? NSNumber)?.int64Value ?? 0,
                modified: parseTime(e["ModTime"] as? String)))
        }
        return found.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    /// One entry when browsing a remote directory by hand.
    struct RemoteEntry: Identifiable, Sendable {
        var id: String { path }
        /// Path relative to the remote root, as rclone wants it.
        let path: String
        let name: String
        let isDirectory: Bool
        let size: Int64
        let modified: Date?

        /// The same entry expressed as a package, for handing to the download path.
        var asPackage: RemotePackage {
            RemotePackage(key: path, displayName: name, size: size, modified: modified)
        }
    }

    /// List ONE directory of a remote: its subdirectories, plus the `.psychebak` files directly inside it.
    static func listDirectory(remote: RcloneRemoteStore.Remote,
                              path: String) throws -> [RemoteEntry] {
        let fs = RcloneRemoteStore.fsSpec(for: remote)
        let cleaned = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let root = try RcloneBridge.rpc("operations/list", ["fs": fs, "remote": cleaned])
        var dirs: [RemoteEntry] = []
        var files: [RemoteEntry] = []
        for e in (root["list"] as? [[String: Any]]) ?? [] {
            let name = e["Name"] as? String ?? ""
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            let isDir = e["IsDir"] as? Bool ?? false
            let entry = RemoteEntry(
                path: cleaned.isEmpty ? name : cleaned + "/" + name,
                name: name,
                isDirectory: isDir,
                size: (e["Size"] as? NSNumber)?.int64Value ?? 0,
                modified: parseTime(e["ModTime"] as? String))
            if isDir {
                dirs.append(entry)
            } else if name.hasSuffix("." + BackupFormat.fileExtension) {
                files.append(entry)
            }
        }
        return dirs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
             + files.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    /// Fetch a package to a local file.
    static func deletePackage(_ pkg: RemotePackage,
                              from remote: RcloneRemoteStore.Remote) throws {
        let fs = RcloneRemoteStore.fsSpec(for: remote)
        _ = try RcloneBridge.rpc("operations/deletefile",
                                 ["fs": fs, "remote": pkg.key])
        logger.info("[Rclone] deleted '\(pkg.displayName)' from remote '\(remote.name)'")
    }

    static func download(_ pkg: RemotePackage,
                         from remote: RcloneRemoteStore.Remote,
                         to destination: URL,
                         isCancelled: @escaping () -> Bool = { false },
                         progress: ((Progress) -> Void)? = nil) throws {
        let fs = RcloneRemoteStore.fsSpec(for: remote)
        try? FileManager.default.removeItem(at: destination)

        let group = "restore-\(UUID().uuidString)"
        let started = try RcloneBridge.rpc("operations/copyfile", [
            "srcFs": fs, "srcRemote": pkg.key,
            "dstFs": destination.deletingLastPathComponent().path,
            "dstRemote": destination.lastPathComponent,
            "_async": true,
            "_group": group,
        ])
        guard let jobid = (started["jobid"] as? NSNumber)?.intValue else {
            logger.error("[Rclone] copyfile did not return a jobid; falling back to blocking copy")
            _ = try RcloneBridge.rpc("operations/copyfile", [
                "srcFs": fs, "srcRemote": pkg.key,
                "dstFs": destination.deletingLastPathComponent().path,
                "dstRemote": destination.lastPathComponent,
            ])
            try verifyDownload(pkg, at: destination, progress: progress)
            return
        }

        var cancelled = false
        var lastBytes: Int64 = 0
        var lastTick = Date()
        var smoothedRate: Double?
        while true {
            Thread.sleep(forTimeInterval: 0.25)

            if !cancelled && isCancelled() {
                cancelled = true
                _ = try? RcloneBridge.rpc("job/stop", ["jobid": jobid])
            }

            let status = (try? RcloneBridge.rpc("job/status", ["jobid": jobid])) ?? [:]
            let finished = (status["finished"] as? NSNumber)?.boolValue ?? false

            if !finished {
                let stats = (try? RcloneBridge.rpc("core/stats", ["group": group])) ?? [:]
                let now = (stats["bytes"] as? NSNumber)?.int64Value ?? 0
                let moved = max(0, now)

                let tick = Date()
                let elapsed = tick.timeIntervalSince(lastTick)
                if let reported = (stats["speed"] as? NSNumber)?.doubleValue, reported > 0 {
                    smoothedRate = reported
                } else if elapsed > 0.05 {
                    let instant = Double(moved - lastBytes) / elapsed
                    if instant >= 0 {
                        smoothedRate = smoothedRate.map { $0 * 0.7 + instant * 0.3 } ?? instant
                    }
                }
                if elapsed > 0.05 { lastBytes = moved; lastTick = tick }

                progress?(Progress(bytesSent: min(moved, pkg.size), totalBytes: pkg.size,
                                   bytesPerSecond: smoothedRate))
                continue
            }

            if cancelled {
                try? FileManager.default.removeItem(at: destination)
                throw TransferError.cancelled
            }
            let success = (status["success"] as? NSNumber)?.boolValue ?? false
            if !success {
                let msg = (status["error"] as? String) ?? "transfer failed"
                throw RcloneBridge.RPCError(status: -1, payload: msg)
            }
            break
        }
        if isCancelled() {
            try? FileManager.default.removeItem(at: destination)
            throw TransferError.cancelled
        }
        try verifyDownload(pkg, at: destination, progress: progress)
    }

    /// Size-check a downloaded package.
    private static func verifyDownload(_ pkg: RemotePackage, at destination: URL,
                                       progress: ((Progress) -> Void)?) throws {
        let local = (try? FileManager.default.attributesOfItem(
            atPath: destination.path)[.size] as? Int64) ?? -1
        guard local == pkg.size else {
            throw TransferError.sizeMismatch(expected: pkg.size, actual: max(local, 0))
        }
        progress?(Progress(bytesSent: pkg.size, totalBytes: pkg.size))
        logger.info("[Rclone] downloaded \(pkg.displayName) (\(pkg.size) bytes, verified)")
    }

    private static func parseTime(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}
