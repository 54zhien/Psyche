#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

extension DebugJSONRPC {
    // MARK: - File System Handlers

    func resolveHostPath(_ path: String) -> URL {
        let stripped = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if stripped.isEmpty {
            return RootfsManager.shared.dataPath
        }
        if stripped.hasPrefix("Library/") {
            let fm = FileManager.default
            let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
            let relative = String(stripped.dropFirst("Library/".count))
            return relative.isEmpty ? library : library.appendingPathComponent(relative)
        }
        if stripped.hasPrefix("Documents/") {
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
            let relative = String(stripped.dropFirst("Documents/".count))
            return relative.isEmpty ? docs : docs.appendingPathComponent(relative)
        }
        if stripped.hasPrefix("AppGroup/") {
            let fm = FileManager.default
            if let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.imzhien.psyche") {
                let relative = String(stripped.dropFirst("AppGroup/".count))
                return relative.isEmpty ? container : container.appendingPathComponent(relative)
            }
        }
        return RootfsManager.shared.dataPath.appendingPathComponent(stripped)
    }

    func guardPathTraversal(_ path: String) throws {
        let components = (path as NSString).pathComponents
        if components.contains("..") {
            throw RPCError(code: -32602, message: "Invalid path: '..' components not allowed")
        }
    }

    func handleLS(params: [String: Any]) throws -> Any {
        let path = params["path"] as? String ?? "/"
        try guardPathTraversal(path)

        let recursive = params["recursive"] as? Bool ?? false
        let maxDepth = params["maxDepth"] as? Int ?? 3

        let url = resolveHostPath(path)
        let fm = FileManager.default

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw RPCError(code: -32602, message: "Not a directory: \(path)")
        }

        if recursive {
            return try listRecursive(url: url, fm: fm, depth: 0, maxDepth: maxDepth, basePath: path)
        }

        guard let contents = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]) else {
            throw RPCError(code: -32000, message: "Cannot read directory: \(path)")
        }

        let iso = ISO8601DateFormatter()
        return contents.map { entry -> [String: Any] in
            entryDict(url: entry, fm: fm, iso: iso)
        }
    }

    func listRecursive(url: URL, fm: FileManager, depth: Int, maxDepth: Int, basePath: String) throws -> [[String: Any]] {
        guard let contents = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]) else {
            return []
        }
        let iso = ISO8601DateFormatter()
        var result: [[String: Any]] = []
        for entry in contents {
            var dict = entryDict(url: entry, fm: fm, iso: iso)
            if dict["type"] as? String == "directory" && depth < maxDepth {
                let children = try listRecursive(url: entry, fm: fm, depth: depth + 1, maxDepth: maxDepth, basePath: basePath)
                dict["children"] = children
            }
            result.append(dict)
        }
        return result
    }

    func entryDict(url: URL, fm: FileManager, iso: ISO8601DateFormatter) -> [String: Any] {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey])
        let isSymlink = values?.isSymbolicLink ?? false
        let isDirectory = values?.isDirectory ?? false
        let type: String = isSymlink ? "symlink" : (isDirectory ? "directory" : "file")
        var dict: [String: Any] = [
            "name": url.lastPathComponent,
            "type": type,
        ]
        if let size = values?.fileSize {
            dict["size"] = size
        }
        if let mod = values?.contentModificationDate {
            dict["modified"] = iso.string(from: mod)
        }
        return dict
    }

    func handleReadFile(params: [String: Any]) throws -> Any {
        guard let path = params["path"] as? String, !path.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'path' is required")
        }
        try guardPathTraversal(path)

        let forceBase64 = params["base64"] as? Bool ?? false
        let offset = params["offset"] as? Int
        let limit = params["limit"] as? Int
        let maxSize = 524_288_000

        let url = resolveHostPath(path)
        let fm = FileManager.default

        guard fm.fileExists(atPath: url.path) else {
            throw RPCError(code: -32602, message: "File not found: \(path)")
        }

        let attrs = try fm.attributesOfItem(atPath: url.path)
        let fileSize = attrs[.size] as? Int ?? 0

        if offset == nil && limit == nil && fileSize > maxSize {
            throw RPCError(code: -32000, message: "File too large (\(fileSize) bytes). Use offset/limit for partial reads.")
        }

        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { fileHandle.closeFile() }

        if let off = offset {
            fileHandle.seek(toFileOffset: UInt64(off))
        }

        let readLimit = limit ?? min(fileSize, maxSize)
        let data = fileHandle.readData(ofLength: readLimit)

        var result: [String: Any] = ["size": fileSize]

        if forceBase64 {
            result["content"] = data.base64EncodedString()
            result["encoding"] = "base64"
        } else if let text = String(data: data, encoding: .utf8), text.utf8.count == data.count {
            result["content"] = text
            result["encoding"] = "utf8"
        } else {
            result["content"] = data.base64EncodedString()
            result["encoding"] = "base64"
        }

        return result
    }

    // MARK: - File write (with fakefs meta.db registration)

    /// Write a file into the app sandbox, then optionally register it in the fakefs meta.db so the iSH
    /// guest can see it.
    func handleWriteFile(params: [String: Any]) throws -> Any {
        guard let path = params["path"] as? String, !path.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'path' is required")
        }
        guard let content = params["content"] as? String else {
            throw RPCError(code: -32602, message: "Invalid params: 'content' is required")
        }
        try guardPathTraversal(path)

        let encoding = (params["encoding"] as? String) ?? "utf8"
        let overwrite = params["overwrite"] as? Bool ?? true
        let registerInGuest = params["registerInGuest"] as? Bool ?? true
        let mode: UInt16 = {
            if let m = params["mode"] as? Int, m > 0 { return UInt16(m & 0xFFFF) }
            if let s = params["mode"] as? String, !s.isEmpty {
                let trimmed = s.hasPrefix("0o") ? String(s.dropFirst(2))
                              : (s.hasPrefix("0") && s.count > 1 ? String(s.dropFirst()) : s)
                if let parsed = UInt16(trimmed, radix: 8) { return parsed }
            }
            return 0o644
        }()

        let data: Data
        switch encoding {
        case "utf8":
            guard let d = content.data(using: .utf8) else {
                throw RPCError(code: -32602, message: "Invalid utf8 content")
            }
            data = d
        case "base64":
            guard let d = Data(base64Encoded: content) else {
                throw RPCError(code: -32602, message: "Invalid base64 content")
            }
            data = d
        default:
            throw RPCError(code: -32602, message: "Invalid encoding: \(encoding). Use 'utf8' or 'base64'.")
        }

        let url = resolveHostPath(path)
        let fm = FileManager.default

        if !overwrite && fm.fileExists(atPath: url.path) {
            throw RPCError(code: -32000, message: "File exists and overwrite=false: \(path)")
        }

        let parentDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)

        let rootfsDataPath = RootfsManager.shared.dataPath.path
        var linuxPath: String? = nil
        if url.path.hasPrefix(rootfsDataPath) {
            let suffix = String(url.path.dropFirst(rootfsDataPath.count))
            linuxPath = suffix.hasPrefix("/") ? suffix : "/" + suffix
        }

        var registered = false
        if registerInGuest, let guestPath = linuxPath {
            let fakefsMode: UInt32 = 0o100000 | UInt32(mode)
            RootfsManager.shared.ensureParentDirsInMetaDB(for: guestPath)
            RootfsManager.shared.ensureFakefsMetadata(for: guestPath, isDirectory: false, mode: fakefsMode)
            registered = true
        }

        return [
            "ok": true,
            "path": path,
            "hostPath": url.path,
            "linuxPath": linuxPath ?? NSNull(),
            "size": data.count,
            "registeredInGuest": registered,
        ] as [String: Any]
    }

    // MARK: - Shell execute (synchronous, returns stdout/stderr)

    /// Run a shell command inside the iSH guest.
    func handleShellExecute(params: [String: Any]) async throws -> Any {
        guard let command = params["command"] as? String, !command.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'command' is required")
        }
        let rawTimeout = (params["timeout"] as? NSNumber)?.doubleValue ?? 60
        let timeout = max(1, min(600, rawTimeout))
        let stdinScript = params["stdinScript"] as? Bool ?? false
        let env = params["env"] as? [String: String]
        let sessionId = params["sessionId"] as? String
        let fsContext: UInt64 = sessionId.map { PsycheFsRouter.shared.context(for: $0) } ?? 0

        let (result, didTimeout): (ISHShellExecutionResult?, Bool) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                if stdinScript {
                    let ctx = ISHShellExecutionContextBox()
                    let data = command.data(using: .utf8) ?? Data()
                    let pid = ISHShellExecutor.executeExecutable(
                        "/bin/sh",
                        arguments: nil,
                        environment: env,
                        stdinData: data,
                        fsContext: fsContext,
                        lineCallback: nil,
                        completion: { res in
                            ctx.result = res
                            ctx.sem.signal()
                        }
                    )
                    if pid < 0 {
                        continuation.resume(returning: (nil, false))
                        return
                    }
                    let waitResult = ctx.sem.wait(timeout: .now() + timeout)
                    if waitResult == .timedOut {
                        ISHShellExecutor.killProcess(pid, withSignal: 9)
                        ISHShellExecutor.finalizeTimedOutPid(pid)
                        continuation.resume(returning: (ctx.result, true))
                        return
                    }
                    continuation.resume(returning: (ctx.result, false))
                } else {
                    let res = ISHShellExecutor.executeCommandSync(
                        command,
                        timeout: timeout,
                        lineCallback: nil
                    )
                    continuation.resume(returning: (res, res.error == .timeout))
                }
            }
        }

        guard let result else {
            return [
                "exitCode": -1,
                "pid": 0,
                "error": "processCreationFailed",
                "stdout": "",
                "stderr": "",
                "duration": 0,
                "timedOut": false,
            ] as [String: Any]
        }

        let errorName: String
        if didTimeout {
            errorName = "timeout"
        } else {
            switch result.error {
            case .none: errorName = "none"
            case .processCreationFailed: errorName = "processCreationFailed"
            case .execFailed: errorName = "execFailed"
            case .timeout: errorName = "timeout"
            case .cancelled: errorName = "cancelled"
            @unknown default: errorName = "unknown"
            }
        }

        let stdoutCapped = Self.capRPCOutput(result.output)
        let stderrCapped = Self.capRPCOutput(result.errorOutput)
        var resp: [String: Any] = [
            "exitCode": Int(result.exitCode),
            "pid": Int(result.pid),
            "error": errorName,
            "stdout": stdoutCapped.text,
            "stderr": stderrCapped.text,
            "duration": result.duration,
            "timedOut": didTimeout || result.error == .timeout,
        ]
        if stdoutCapped.truncated { resp["stdoutTruncatedFrom"] = stdoutCapped.originalCount }
        if stderrCapped.truncated { resp["stderrTruncatedFrom"] = stderrCapped.originalCount }
        return resp
    }

    /// Truncate an RPC output string to a serialization-safe size (UTF-16 unit cap ≈ 4 MB of UTF-8 for
    /// ASCII-ish shell output).
    static func capRPCOutput(_ s: String, limit: Int = 4_000_000) -> (text: String, truncated: Bool, originalCount: Int) {
        let count = s.utf16.count
        guard count > limit else { return (s, false, count) }
        let head = String(s.prefix(limit))
        return (head + "\n…[truncated \(count - limit) of \(count) UTF-16 units by debug server]", true, count)
    }

    /// Holds state for the stdin-script path's async-to-sync bridge.
    final class ISHShellExecutionContextBox {
        let sem = DispatchSemaphore(value: 0)
        var result: ISHShellExecutionResult?
    }

    /// Cluster-commit effectiveness, read live during a workload.
    @MainActor
    static func loadTestLimits() -> [String: Any] {
        [
            "sessions": SessionConcurrencyManager.shared.maxConcurrent,
            "childJobs": AgentJobRegistry.maxChildJobsPerParent,
            "queuedDelegations": AgentJobRegistry.maxQueuedDelegationsPerParent,
            "tools": AIChatViewModel.maxConcurrentTools,
            "scope": [
                "sessions": "global, per session; sub agent runs are exempt",
                "childJobs": "per parent conversation",
                "queuedDelegations": "per parent conversation",
                "tools": "per turn",
            ],
            "shipping": [
                "sessions": ConcurrencyLimits.shippingSessionSlots,
                "childJobs": ConcurrencyLimits.shippingChildJobsPerParent,
                "queuedDelegations": ConcurrencyLimits.shippingQueuedDelegationsPerParent,
                "tools": ConcurrencyLimits.shippingToolsPerTurn,
            ],
            "overridden": [
                "sessions": LoadTestLimits.sessionSlots as Any,
                "childJobs": LoadTestLimits.childJobs as Any,
                "queuedDelegations": LoadTestLimits.queuedDelegations as Any,
                "tools": LoadTestLimits.toolsPerTurn as Any,
            ],
        ]
    }

    /// One resource snapshot for the load test: jetsam footprint, distance to the jetsam line, threads, iSH
    /// guest processes / memory, thermal state, battery, and the concurrency state.
    @MainActor
    static func loadTestSample() -> [String: Any] {
        let vm = ResourceSampler.vmInfo()
        var guestProcs: Int32 = -1
        var guestAnon: Int64 = 0
        if ISHKernel.shared.isBooted { ISHKernel.shared.getGuestProcessCount(&guestProcs, anonBytes: &guestAnon) }
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let scm = SessionConcurrencyManager.shared
        return [
            "t": Date().timeIntervalSince1970,
            "footprintMB": Double(vm.footprint) / 1_048_576,
            "virtualMB": Double(vm.virtual) / 1_048_576,
            "availMB": Double(os_proc_available_memory()) / 1_048_576,
            "threads": ResourceSampler.threadCount(),
            "guestProcs": Int(guestProcs),
            "guestAnonMB": Double(guestAnon) / 1_048_576,
            "thermal": thermal,
            "battery": Double(device.batteryLevel),
            "batteryState": device.batteryState.rawValue,
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "appState": UIApplication.shared.applicationState.rawValue,
            "runningSessions": scm.runningSessions.count,
            "suspendedSessions": scm.suspendedSessions.count,
            "runningChildJobs": AgentJobRegistry.shared.runningChildJobCount,
            "childJobsByParent": Dictionary(grouping: AgentJobRegistry.shared.jobs.values.filter {
                $0.target.isChildOfCurrent && $0.state == .running
            }, by: { $0.target.parentSessionId ?? "-" }).mapValues(\.count),
            "queuedByParent": Dictionary(grouping: AgentJobRegistry.shared.queuedDelegations,
                                         by: \.parentSessionId).mapValues(\.count),
            "childStartReservations": AgentJobRegistry.shared.childStartReservations.count,
            "limits": loadTestLimits(),
        ]
    }

    func handleISHMemStats() -> Any {
        var calls: UInt64 = 0, full: UInt64 = 0, single: UInt64 = 0
        var whyMapped: UInt64 = 0, whyFlags: UInt64 = 0
        var whyNoCluster: UInt64 = 0, whyEnomem: UInt64 = 0
        var pagesCommitted: UInt64 = 0
        ish_cluster_stats(&calls, &full, &single, &whyMapped, &whyFlags,
                          &whyNoCluster, &whyEnomem, &pagesCommitted)

        var anonMmaps: UInt64 = 0, anonPages: UInt64 = 0
        ish_anon_mmap_stats(&anonMmaps, &anonPages)

        let hostPage = UInt64(getpagesize())
        let guestPage: UInt64 = 4096
        let guestBytes = anonPages * guestPage
        let hostBytes = anonMmaps > 0
            ? (anonPages &* guestPage &+ (anonMmaps &* (hostPage &- 1)))
            : 0

        var footprintMB: Double = 0
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            footprintMB = Double(info.phys_footprint) / (1024 * 1024)
        }

        let decided = full &+ single
        return [
            "clusterCalls": calls,
            "clusterFull": full,
            "clusterSingle": single,
            "clusterHitRatePct": decided > 0 ? Double(full) * 100.0 / Double(decided) : 0,
            "missWhyNeighbourMapped": whyMapped,
            "missWhySameFlagsRefused": whyFlags,
            "missWhyHostPageEqualsGuest": whyNoCluster,
            "missWhyClusterMmapFailed": whyEnomem,
            "clusterPagesCommitted": pagesCommitted,
            "avgPagesPerClusterCall": decided > 0 ? Double(pagesCommitted) / Double(decided) : 0,
            "anonMmapCalls": anonMmaps,
            "anonPagesMapped": anonPages,
            "anonGuestMB": Double(guestBytes) / (1024 * 1024),
            "anonHostMBUpperBound": Double(hostBytes) / (1024 * 1024),
            "avgPagesPerAnonMmap": anonMmaps > 0 ? Double(anonPages) / Double(anonMmaps) : 0,
            "hostPageSize": hostPage,
            "appFootprintMB": footprintMB,
        ]
    }

    func handleAppInfo(params: [String: Any] = [:]) -> Any {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dataPath = RootfsManager.shared.dataPath
        let bundlePath = Bundle.main.bundlePath
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!

        let executableURL = Bundle.main.executableURL
        let buildDate: String
        if let url = executableURL,
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           let mod = attrs[.modificationDate] as? Date {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime]
            buildDate = fmt.string(from: mod)
        } else {
            buildDate = "unknown"
        }

        var result: [String: Any] = [
            "documentsPath": docs.path,
            "libraryPath": library.path,
            "dataPath": dataPath.path,
            "rootfsPath": docs.appendingPathComponent("alpine-rootfs").path,
            "bundlePath": bundlePath,
            "shellLeakGuard": ISHShellExecutor.leakGuardStatus(),
            "buildDate": buildDate,
        ]

        if (params["includeDiskUsage"] as? Bool) == true {
            func dirSize(_ url: URL) -> Int64 {
                guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
                var total: Int64 = 0
                for case let fileURL as URL in enumerator {
                    if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
                return total
            }
            result["diskUsage"] = [
                "documents": dirSize(docs),
                "rootfsData": dirSize(dataPath),
                "bundle": dirSize(URL(fileURLWithPath: bundlePath)),
            ]
        }
        return result
    }

}
#endif
