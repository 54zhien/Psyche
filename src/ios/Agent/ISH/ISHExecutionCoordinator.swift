import Foundation
import SQLite3
import os.log

private let logger = AppLogger(category: "ISHCoordinator")

/// Result of a coordinated shell command execution.
struct ISHCommandResult {
    let output: String
    let exitCode: Int
}

/// Errors specific to the execution coordinator.
enum ISHCoordinatorError: Error, LocalizedError {
    case kernelNotBooted
    case noSession

    var errorDescription: String? {
        switch self {
        case .kernelNotBooted: return "iSH kernel is not booted"
        case .noSession: return "No session ID provided"
        }
    }
}

/// Global coordinator for iSH shell execution.
actor ISHExecutionCoordinator {
    static let shared = ISHExecutionCoordinator()

    /// Every `killProcessGroup` runs here, never on the main thread.
    static let killQueue = DispatchQueue(label: "com.psyche.ish.killpg", qos: .userInitiated)

    /// Cap on the partial output a timed-out command may hand back.
    static let kMaxPartialOutputChars = 256_000

    // MARK: - State

    /// Tracks the most recently mounted session - kept for backward compat with consumers that still rely
    /// on `mountedSessionIdSnapshot`.
    private(set) var mountedSessionId: String? {
        didSet {
            Self.mountedSidLock.lock()
            Self.mountedSidStorage = mountedSessionId
            Self.mountedSidLock.unlock()
        }
    }

    /// Per-session ordered queue of in-flight execute() PIDs.
    private struct InflightExec {
        let id: UUID
        /// The session that ISSUED the command.
        let ownerId: String?
        var pid: Int32 = 0
        let startTime: Date
        var preempted: Bool = false
        var waiterContinuation: CheckedContinuation<Void, Error>?
    }
    private var perSessionInflight: [String: [InflightExec]] = [:]

    /// Set of sessions for which the static (memory/skills/shared/external) mount layer has been
    /// initialized.
    private var staticMountsInitialized: Set<String> = []

    /// Maps linux mount paths (e.g. "/var/psyche/memory") to their host persistent URLs.
    private var mountedPaths: [String: URL] = [:]

    // MARK: - Constants

    private let preemptTimeout: TimeInterval = 600 // 10 minutes

    // MARK: - Public API

    /// Execute a shell command within a session's mount context.
    func execute(
        sessionId: String,
        command: String,
        timeout: TimeInterval?,
        ownerId: String? = nil,
        lineCallback: @escaping (String) -> Void,
        pidCallback: @escaping (Int32) -> Void
    ) async throws -> ISHCommandResult {
        guard ISHKernel.shared.isBooted else {
            throw ISHCoordinatorError.kernelNotBooted
        }

        let myId = UUID()
        let head = InflightExec(id: myId, ownerId: ownerId, startTime: Date())
        perSessionInflight[sessionId, default: []].append(head)
        syncInflightPidSnapshot()

        try Task.checkCancellation()

        mountedSessionId = sessionId
        ensureStaticMountsInitialized(for: sessionId)

        let fsContext = PsycheFsRouter.shared.context(for: sessionId)

        defer {
            if var queue = perSessionInflight[sessionId],
               let idx = queue.firstIndex(where: { $0.id == myId }) {
                queue.remove(at: idx)
                perSessionInflight[sessionId] = queue.isEmpty ? nil : queue
                syncInflightPidSnapshot()
            }
        }

        return try await runCommand(
            sessionId: sessionId,
            myId: myId,
            ownerId: ownerId,
            fsContext: fsContext,
            command: command,
            timeout: timeout,
            lineCallback: lineCallback,
            pidCallback: pidCallback
        )
    }

    /// Called from loadSession() for UI readiness.
    func mountForSession(_ sessionId: String) {
        let booted = ISHKernel.shared.isBooted
        let snapCount = Self.getExternalMountSnapshot().count
        logger.info("MOUNT-DIAG mountForSession-entry sid=\(sessionId) booted=\(booted) externalSnapshotCount=\(snapCount) staticInit=\(self.staticMountsInitialized.count)")
        guard booted else {
            logger.warning("MOUNT mountForSession(\(sessionId)) skipped — kernel not booted")
            mountedSessionId = nil
            return
        }
        _ = PsycheFsRouter.shared.context(for: sessionId)
        ensureStaticMountsInitialized(for: sessionId)
        mountedSessionId = sessionId
    }

    /// Ensure the static mount layer (memory/skills/shared + external folders) is in place.
    func ensureMounted(for sessionId: String) {
        guard ISHKernel.shared.isBooted else {
            logger.warning("MOUNT ensureMounted(\(sessionId)) skipped — kernel not booted")
            return
        }
        ensureStaticMountsInitialized(for: sessionId)
        if mountedSessionId == nil { mountedSessionId = sessionId }
    }

    private func ensureStaticMountsInitialized(for sessionId: String) {
        if !staticMountsInitialized.isEmpty { return }
        performMount(sessionId)
        staticMountsInitialized.insert(sessionId)
    }

    #if DEBUG
    /// DEBUG-only snapshot of the current mount table, for diagnostic logging from call sites that need to
    /// print mount state.
    func debugMountSnapshot() -> (sessionId: String?, paths: [String: URL]) {
        return (mountedSessionId, mountedPaths)
    }
    #endif

    /// Resolve a Linux path under /var/psyche/ to its current host URL.
    func hostURL(for linuxPath: String, sessionId: String? = nil) -> URL? {
        if let sid = sessionId ?? mountedSessionId,
           let url = PsycheFsRouter.shared.hostURL(forGuest: linuxPath, sid: sid) {
            return url
        }
        for (prefix, hostBase) in mountedPaths {
            if linuxPath == prefix {
                return hostBase
            }
            if linuxPath.hasPrefix(prefix + "/") {
                let sub = String(linuxPath.dropFirst(prefix.count + 1))
                return hostBase.appendingPathComponent(sub)
            }
        }
        return nil
    }

    /// Kill all currently-running commands across every session.
    func stopCurrentCommand() {
        for (sid, queue) in perSessionInflight {
            for entry in queue where entry.pid > 0 {
                let pid = entry.pid
                Self.killQueue.async {
                    logger.info("Coordinator stopping command pid=\(pid) sid=\(sid)")
                    ISHShellExecutor.killProcessGroup(pid)
                }
            }
        }
    }

    /// Kill any in-flight command(s) for the given session only.
    func stopCurrentCommand(sessionId: String) {
        guard let queue = perSessionInflight[sessionId] else { return }
        for entry in queue where entry.pid > 0 {
            let pid = entry.pid
            Self.killQueue.async {
                logger.info("Coordinator stopping command pid=\(pid) sid=\(sessionId)")
                ISHShellExecutor.killProcessGroup(pid)
            }
        }
    }

    /// Drop in-flight state when a session is deleted/cleared.
    func sessionDidTerminate(sessionId: String) {
        perSessionInflight[sessionId] = nil
        syncInflightPidSnapshot()
        staticMountsInitialized.remove(sessionId)
        if mountedSessionId == sessionId { mountedSessionId = nil }
    }

    // MARK: - Private

    /// Kill the head command in `sessionId`'s queue if it has exceeded the preempt timeout AND has at least
    /// one waiter queued behind it.
    @discardableResult
    private func preemptIfNeeded(sessionId: String) -> Bool {
        guard let queue = perSessionInflight[sessionId],
              queue.count >= 2,
              let head = queue.first,
              head.pid > 0,
              Date().timeIntervalSince(head.startTime) >= preemptTimeout
        else { return false }
        logger.warning("Preempting command (pid \(head.pid), sid \(sessionId)) — exceeded \(self.preemptTimeout)s with \(queue.count - 1) waiter(s)")
        ISHShellExecutor.killProcess(head.pid, withSignal: 15)
        return true
    }

    /// Remove a cancelled waiter from its session queue.
    private func cancelInflightWaiter(sessionId: String, id: UUID) {
        guard var queue = perSessionInflight[sessionId],
              let idx = queue.firstIndex(where: { $0.id == id })
        else { return }
        let entry = queue.remove(at: idx)
        perSessionInflight[sessionId] = queue.isEmpty ? nil : queue
        syncInflightPidSnapshot()
        entry.waiterContinuation?.resume(throwing: CancellationError())
    }

    /// Bridge ISHShellExecutor's callback API to async/await.
    private func runCommand(
        sessionId: String,
        myId: UUID,
        ownerId: String?,
        fsContext: UInt64,
        command: String,
        timeout: TimeInterval?,
        lineCallback: @escaping (String) -> Void,
        pidCallback: @escaping (Int32) -> Void
    ) async throws -> ISHCommandResult {
        let effectiveTimeout = timeout ?? 300

        let customEnv = EnvVarStore.allAsDict()

        let scriptContent = "cd /root\n({ exec 0</dev/null; } 2>/dev/null || true; \(command)\n)\n"
        let stdinData = scriptContent.data(using: .utf8)

        return try await withCheckedThrowingContinuation { continuation in
            let resumeLock = NSLock()
            var resumed = false
            /// True for exactly one caller - the one that owns the resume.
            func claimResume() -> Bool {
                resumeLock.lock()
                defer { resumeLock.unlock() }
                if resumed { return false }
                resumed = true
                return true
            }
            var timeoutWork: DispatchWorkItem?

            let partialLock = NSLock()
            var partialLines: [String] = []
            /// Index of the oldest line still kept.
            var partialHead = 0
            /// Total characters mirrored, tracked separately so the cap can be enforced without re-measuring the
            /// whole array on every line.
            var partialChars = 0
            /// True once the cap dropped at least one line.
            var partialTruncated = false

            func recordPartial(_ line: String) {
                partialLock.lock()
                defer { partialLock.unlock() }
                partialLines.append(line)
                partialChars += line.count + 1
                while partialChars > Self.kMaxPartialOutputChars,
                      partialLines.count - partialHead > 1 {
                    partialChars -= partialLines[partialHead].count + 1
                    partialHead += 1
                    partialTruncated = true
                }
                if partialHead > 4096, partialHead * 2 > partialLines.count {
                    partialLines.removeFirst(partialHead)
                    partialHead = 0
                }
            }

            /// Snapshot of the newest output the command printed before it was killed.
            func partialSnapshot() -> (text: String, truncated: Bool) {
                partialLock.lock()
                defer { partialLock.unlock() }
                return (partialLines[partialHead...].joined(separator: "\n"), partialTruncated)
            }

            let pid = ISHShellExecutor.executeExecutable(
                "/bin/sh",
                arguments: nil,
                environment: customEnv,
                stdinData: stdinData,
                fsContext: fsContext,
                lineCallback: { line, _ in
                recordPartial(line)
                lineCallback(line)
            }, completion: { [weak self] result in
                guard claimResume() else { return }
                timeoutWork?.cancel()
                Self.unregisterAbandon(myId)

                Task { await self?.recordInflightPid(sessionId: sessionId, id: myId, pid: 0) }

                var output = result.output
                let errOutput = result.errorOutput
                if !errOutput.isEmpty {
                    output += (output.isEmpty ? "" : "\n") + errOutput
                }

                if result.exitCode != 0 && !output.contains("exit code") {
                    output += "\n(exit code: \(result.exitCode))"
                }

                if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output = "(command completed with no output)"
                }

                logger.info("Command completed. Exit code: \(result.exitCode), output: \(output.count) chars")
                continuation.resume(returning: ISHCommandResult(output: output, exitCode: Int(result.exitCode)))
            })

            if pid < 0 {
                guard claimResume() else { return }
                let errorMsg: String
                switch ISHShellExecutorError(rawValue: Int(pid)) {
                case .processCreationFailed:
                    errorMsg = "Failed to create process"
                case .execFailed:
                    errorMsg = "Failed to execute command"
                case .timeout:
                    errorMsg = "Command timed out"
                case .cancelled:
                    errorMsg = "Command cancelled"
                default:
                    errorMsg = "Execution error (code: \(pid))"
                }
                logger.error("ISHShellExecutor failed: \(errorMsg)")
                continuation.resume(returning: ISHCommandResult(output: "Error: \(errorMsg)", exitCode: -1))
                return
            }

            Task { await self.recordInflightPid(sessionId: sessionId, id: myId, pid: pid) }
            pidCallback(pid)

            /// Hand back what the command printed, then why the transcript stops.
            func outputEndingWith(_ notice: String, emptyNotice: String) -> String {
                let snapshot = partialSnapshot()
                if snapshot.text.isEmpty { return emptyNotice }
                let kept = snapshot.truncated
                    ? "[Earlier output beyond the last \(Self.kMaxPartialOutputChars) chars was dropped]\n\n" + snapshot.text
                    : snapshot.text
                return kept + "\n\n" + notice
            }

            func abandon() {
                guard claimResume() else { return }
                timeoutWork?.cancel()
                Self.unregisterAbandon(myId)
                Task { await self.recordInflightPid(sessionId: sessionId, id: myId, pid: 0) }
                pidCallback(0)
                let notice = "[Stopped by user. The command did not exit within \(Int(Self.stopAbandonGrace))s of the stop signal - it is probably blocked in file I/O (for example an iCloud folder waiting to sync) - so Psyche stopped waiting for it.]"
                let output = outputEndingWith(notice, emptyNotice: notice)
                logger.warning("[ShellStop] abandoned pid=\(pid) sid=\(sessionId.prefix(8)) — no exit \(Self.stopAbandonGrace)s after stop")
                continuation.resume(returning: ISHCommandResult(output: output, exitCode: -1))
                Self.killQueue.async {
                    ISHShellExecutor.killProcessGroup(pid)
                    ISHShellExecutor.finalizeTimedOutPid(pid)
                }
            }
            Self.registerAbandon(myId, sessionId: sessionId, ownerId: ownerId, abandon)

            // Timeout safety net
            let work = DispatchWorkItem { [weak self] in
                guard claimResume() else { return }
                Self.unregisterAbandon(myId)
                Task { await self?.recordInflightPid(sessionId: sessionId, id: myId, pid: 0) }
                pidCallback(0)
                let notice = "[Command timed out after \(Int(effectiveTimeout))s"
                let timedOutput = outputEndingWith(
                    notice + " — above is partial output captured before the timeout]",
                    emptyNotice: notice + " with no output captured]")
                logger.warning("Command timed out after \(effectiveTimeout)s — killing process group pid=\(pid), preserving \(timedOutput.count) chars of output")
                continuation.resume(returning: ISHCommandResult(output: timedOutput, exitCode: -1))
                Self.killQueue.async {
                    ISHShellExecutor.killProcessGroup(pid)
                    ISHShellExecutor.finalizeTimedOutPid(pid)
                }
            }
            timeoutWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + effectiveTimeout,
                execute: work
            )
        }
    }

    private func recordInflightPid(sessionId: String, id: UUID, pid: Int32) {
        guard var queue = perSessionInflight[sessionId],
              let idx = queue.firstIndex(where: { $0.id == id })
        else { return }
        queue[idx].pid = pid
        perSessionInflight[sessionId] = queue
        syncInflightPidSnapshot()
    }

    // MARK: - Mount Logic

    /// Bind-mount a session's psyche directories into iSH-visible /var/psyche/.
    private func performMount(_ sid: String) {
        let mountStart = CFAbsoluteTimeGetCurrent()
        let fm = FileManager.default

        logger.info("MOUNT START for session \(sid)")

        let extSnap = Self.getExternalMountSnapshot()
        let booted = ISHKernel.shared.isBooted
        logger.info("MOUNT-DIAG performMount-entry sid=\(sid) booted=\(booted) snapshotCount=\(extSnap.count) staticInit=\(self.staticMountsInitialized.count)")

        ensureParentDirsInMetaDB(for: "\(AIChatViewModel.psycheLinuxBaseDir)/placeholder")
        ensureFakefsMetadata(for: AIChatViewModel.psycheLinuxBaseDir, isDirectory: true)

        let subdirs: [(persistDir: URL, linuxDir: String)] = [
            (AIChatViewModel.psycheMemoryPersistentDir, AIChatViewModel.psycheMemoryLinuxDir),
            (AIChatViewModel.psycheSkillsPersistentDir, AIChatViewModel.psycheSkillsLinuxDir),
            (AIChatViewModel.psycheSharedPersistentDir, AIChatViewModel.psycheSharedLinuxDir),
            (AIChatViewModel.psycheMcpServersPersistentDir, AIChatViewModel.psycheMcpServersLinuxDir),
        ]

        for (idx, (persistDir, linuxDir)) in subdirs.enumerated() {
            logger.info("MOUNT [\(idx)] === Mounting subdir ===")
            logger.info("MOUNT [\(idx)] linuxDir        = \"\(linuxDir)\"")
            logger.info("MOUNT [\(idx)] linuxDir.count  = \(linuxDir.count)")
            logger.info("MOUNT [\(idx)] linuxDir bytes  = \(Array(linuxDir.utf8).map { String(format: "%02x", $0) }.joined(separator: " "))")
            logger.info("MOUNT [\(idx)] persistDir      = \"\(persistDir.path)\"")
            logger.info("MOUNT [\(idx)] persistDir.count= \(persistDir.path.count)")

            try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)

            if let hostDir = resolveHostPath(linuxDir) {
                logger.info("MOUNT [\(idx)] resolved hostDir = \"\(hostDir.path)\"")
                var lstatBuf = stat()
                let lstatOk = lstat(hostDir.path, &lstatBuf) == 0

                if lstatOk && (lstatBuf.st_mode & S_IFMT) == S_IFLNK {
                    let resolvedDest = hostDir.resolvingSymlinksInPath().standardized.path
                    let expectedDest = persistDir.resolvingSymlinksInPath().standardized.path
                    if resolvedDest != expectedDest {
                        logger.info("MOUNT [\(idx)] removing stale symlink (resolved to \(resolvedDest), expected \(expectedDest))")
                        unlink(hostDir.path)
                    } else {
                        logger.info("MOUNT [\(idx)] symlink already correct, skipping removal")
                    }
                } else if lstatOk {
                    let isDir = (lstatBuf.st_mode & S_IFMT) == S_IFDIR
                    if isDir {
                        logger.info("MOUNT [\(idx)] migrating real dir to persistDir")
                        if let enumerator = fm.enumerator(at: hostDir, includingPropertiesForKeys: nil, options: []) {
                            while let srcURL = enumerator.nextObject() as? URL {
                                let rel = srcURL.path.replacingOccurrences(of: hostDir.path, with: "")
                                let dstURL = persistDir.appendingPathComponent(rel)
                                if !fm.fileExists(atPath: dstURL.path) {
                                    try? fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                                    try? fm.copyItem(at: srcURL, to: dstURL)
                                }
                            }
                        }
                    }
                    let dataVarPsyche = RootfsManager.shared.dataPath.appendingPathComponent("var/psyche").path
                    guard hostDir.path.hasPrefix(dataVarPsyche) else {
                        logger.error("MOUNT [\(idx)] SAFETY: refusing removeItem outside var/psyche: \(hostDir.path)")
                        break
                    }
                    let kind = isDir ? "dir" : "file"
                    logger.info("MOUNT [\(idx)] removing real \(kind) at \(hostDir.path)")
                    do {
                        try fm.removeItem(at: hostDir)
                    } catch {
                        logger.error("MOUNT [\(idx)] removeItem failed: \(error.localizedDescription)")
                    }
                }
            }

            let persistContents = (try? fm.contentsOfDirectory(atPath: persistDir.path)) ?? []
            logger.info("MOUNT [\(idx)] persistDir has \(persistContents.count) items: \(persistContents.joined(separator: ", "))")

            logger.info("MOUNT [\(idx)] calling bindMountPath(\"\(linuxDir)\", toHostPath: \"\(persistDir.path)\")")
            let err = ISHKernel.shared.bindMountPath(linuxDir, toHostPath: persistDir.path)
            if err < 0 {
                logger.error("MOUNT [\(idx)] bind mount FAILED: \(linuxDir) -> \(persistDir.path) err=\(err)")
            } else {
                logger.info("MOUNT [\(idx)] bind mount OK: \(linuxDir) -> \(persistDir.path)")
                mountedPaths[linuxDir] = persistDir

                if let hostDir = resolveHostPath(linuxDir) {
                    var lstatBuf2 = stat()
                    if lstat(hostDir.path, &lstatBuf2) == 0 && (lstatBuf2.st_mode & S_IFMT) == S_IFLNK {
                        let symlinkTarget = try? fm.destinationOfSymbolicLink(atPath: hostDir.path)
                        logger.info("MOUNT [\(idx)] symlink at \(hostDir.path) -> \(symlinkTarget ?? "nil")")
                    } else {
                        logger.info("MOUNT [\(idx)] hostDir \(hostDir.path) is NOT a symlink (or doesn't exist)")
                    }
                    let hostContents = (try? fm.contentsOfDirectory(atPath: hostDir.path)) ?? []
                    logger.info("MOUNT [\(idx)] hostDir after mount has \(hostContents.count) items: \(hostContents.joined(separator: ", "))")
                }

                let metaStart = CFAbsoluteTimeGetCurrent()
                let registered = registerFakefsMetadataRecursively(for: persistDir, linuxPrefix: linuxDir)
                let metaMs = (CFAbsoluteTimeGetCurrent() - metaStart) * 1000
                logger.info("MOUNT [\(idx)] registered \(registered) meta.db entries (batch) in \(String(format: "%.1f", metaMs))ms")
            }
        }

        mountExternalFoldersLocked()

        let elapsed = (CFAbsoluteTimeGetCurrent() - mountStart) * 1000
        logger.info("MOUNT bind-mounted \(subdirs.count) dirs for session \(sid) in \(String(format: "%.1f", elapsed))ms")
    }

    /// One entry in an external-folder mount snapshot.
    struct ExternalMountSpec: Sendable {
        let linuxDir: String
        let hostPath: String
        /// When true, iSH will expose this mount as a read-only directory (mode 0555), so shell writes fail
        /// with EACCES.
        let readOnly: Bool
    }

    /// Thread-safe shared snapshot of external-folder mounts.
    private static let externalMountLock = NSLock()
    nonisolated(unsafe) private static var externalMountSnapshotStorage: [ExternalMountSpec] = []

    /// Lock-protected mirror of `mountedSessionId`, kept in sync by the actor's `didSet` observer.
    private static let mountedSidLock = NSLock()
    nonisolated(unsafe) private static var mountedSidStorage: String?

    /// Lock-protected mirror of the live PIDs in `perSessionInflight`, so STOP can kill them without
    /// entering this actor.
    private static let inflightPidLock = NSLock()
    private struct OwnedPid { let pid: Int32; let ownerId: String? }
    nonisolated(unsafe) private static var inflightPidStorage: [String: [OwnedPid]] = [:]

    /// Mirror the actor's in-flight table into the lock-protected snapshot.
    private func syncInflightPidSnapshot() {
        var snap: [String: [OwnedPid]] = [:]
        for (sid, queue) in perSessionInflight {
            let pids = queue.filter { $0.pid > 0 }.map { OwnedPid(pid: $0.pid, ownerId: $0.ownerId) }
            if !pids.isEmpty { snap[sid] = pids }
        }
        Self.inflightPidLock.lock()
        Self.inflightPidStorage = snap
        Self.inflightPidLock.unlock()
    }

    // MARK: - [T-shell-stop-abandon] Abandon handles

    /// How long Stop waits for a killed command to exit before it gives the tool its result anyway.
    static let stopAbandonGrace: TimeInterval = 3

    private struct AbandonEntry {
        let sessionId: String
        let ownerId: String?
        let abandon: () -> Void
    }
    private static let abandonLock = NSLock()
    nonisolated(unsafe) private static var abandonHandlers: [UUID: AbandonEntry] = [:]

    nonisolated private static func registerAbandon(_ id: UUID, sessionId: String, ownerId: String?,
                                                    _ abandon: @escaping () -> Void) {
        abandonLock.lock()
        abandonHandlers[id] = AbandonEntry(sessionId: sessionId, ownerId: ownerId, abandon: abandon)
        abandonLock.unlock()
    }

    nonisolated private static func unregisterAbandon(_ id: UUID) {
        abandonLock.lock()
        abandonHandlers.removeValue(forKey: id)
        abandonLock.unlock()
    }

    /// The running commands Stop may target: `sessionId` is the workspace key commands are filed under,
    /// `ownerId` the session that issued them (same rule as the kill: an entry without an owner belongs to
    /// the key).
    nonisolated private static func abandonEntries(sessionId: String?, ownerId: String?) -> [AbandonEntry] {
        abandonLock.lock()
        defer { abandonLock.unlock() }
        return abandonHandlers.values.filter { e in
            (sessionId == nil || e.sessionId == sessionId)
                && (ownerId == nil || (e.ownerId ?? e.sessionId) == ownerId)
        }
    }

    /// Whether Stop has anything to stop for this session, independent of the view model's single pid slot
    /// (which concurrent tools overwrite and the first Stop clears, leaving a second tap with nothing to
    /// act on).
    nonisolated static func hasStoppableCommand(sessionId: String, ownerId: String?) -> Bool {
        !abandonEntries(sessionId: sessionId, ownerId: ownerId).isEmpty
    }

    /// Kill every in-flight command, or just one session's, WITHOUT entering the actor.
    @discardableResult
    nonisolated static func stopAllNonisolated(sessionId: String? = nil, ownerId: String? = nil) -> Int {
        inflightPidLock.lock()
        let snapshot = inflightPidStorage
        inflightPidLock.unlock()

        var targets: [(sid: String, pid: Int32)] = []
        for (sid, entries) in snapshot where sessionId == nil || sid == sessionId {
            for entry in entries where entry.pid > 0 {
                if let ownerId, (entry.ownerId ?? sid) != ownerId { continue }
                targets.append((sid, entry.pid))
            }
        }

        for (sid, pid) in targets {
            Self.killQueue.async {
                logger.info("Coordinator stopping command pid=\(pid) sid=\(sid) (nonisolated)")
                ISHShellExecutor.killProcessGroup(pid)
            }
        }
        let pending = abandonEntries(sessionId: sessionId, ownerId: ownerId)
        if !pending.isEmpty {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + stopAbandonGrace) {
                for entry in pending { entry.abandon() }
            }
        }
        return max(targets.count, pending.count)
    }

    /// Read the current mount owner without an actor hop.
    nonisolated static var mountedSessionIdSnapshot: String? {
        mountedSidLock.lock()
        defer { mountedSidLock.unlock() }
        return mountedSidStorage
    }

    /// The chat that issued an offloaded CLI command, from the fs_context its task group was stamped with
    /// (`noff_current_fs_context()` on the handler's guest thread).
    nonisolated static func callerSessionId(fsContext: UInt64) -> (sid: String?, source: String) {
        if let sid = PsycheFsRouter.shared.sid(for: fsContext) { return (sid, "fs_context") }
        return (mountedSessionIdSnapshot, fsContext == 0 ? "mounted (no fs_context)" : "mounted (unknown fs_context)")
    }

    static func setExternalMountSnapshot(_ snapshot: [ExternalMountSpec]) {
        externalMountLock.lock()
        externalMountSnapshotStorage = snapshot
        externalMountLock.unlock()
    }

    private static func getExternalMountSnapshot() -> [ExternalMountSpec] {
        externalMountLock.lock()
        defer { externalMountLock.unlock() }
        return externalMountSnapshotStorage
    }

    /// Tracks the set of external-folder linux paths currently bind-mounted so the implementation can
    /// unbind stale ones when the user renames or removes a mount.
    private var externalMountLinuxPaths: Set<String> = []

    /// Apply the current shared snapshot to the kernel bind-mount table.
    func applyExternalMountSnapshot() {
        let snapshot = Self.getExternalMountSnapshot()
        let booted = ISHKernel.shared.isBooted
        logger.info("MOUNT-DIAG apply-entry snapshotCount=\(snapshot.count) booted=\(booted) staticInit=\(self.staticMountsInitialized.count) currentLinuxPaths=\(self.externalMountLinuxPaths.sorted())")
        for (i, e) in snapshot.enumerated() {
            logger.info("MOUNT-DIAG apply-entry [\(i)] \(e.linuxDir) -> \(e.hostPath) (ro=\(e.readOnly))")
        }
        guard booted else {
            logger.info("MOUNT external: kernel not booted, will apply snapshot on next performMount")
            return
        }
        mountExternalFoldersLocked()
    }

    /// Internal: actually perform the external-folder bind mounts.
    private func mountExternalFoldersLocked() {
        let snapshot = Self.getExternalMountSnapshot()
        logger.info("MOUNT external: applying snapshot with \(snapshot.count) entries")
        let desiredPaths = Set(snapshot.map(\.linuxDir))

        for stale in externalMountLinuxPaths.subtracting(desiredPaths) {
            let err = ISHKernel.shared.bindUnmountPath(stale)
            if err < 0 {
                logger.warning("MOUNT external: bindUnmountPath(\(stale)) err=\(err)")
            } else {
                logger.info("MOUNT external: unbound stale \(stale)")
            }
            mountedPaths.removeValue(forKey: stale)
        }
        externalMountLinuxPaths = desiredPaths

        guard !snapshot.isEmpty else { return }

        ensureParentDirsInMetaDB(for: "\(AIChatViewModel.psycheMountsLinuxDir)/placeholder")
        ensureFakefsMetadata(for: AIChatViewModel.psycheMountsLinuxDir, isDirectory: true)

        for (idx, entry) in snapshot.enumerated() {
            logger.info("MOUNT external [\(idx)] \(entry.linuxDir) -> \(entry.hostPath) (ro=\(entry.readOnly))")

            var hostStat = stat()
            let statRC = stat(entry.hostPath, &hostStat)
            if statRC == 0 {
                let isDir = (hostStat.st_mode & S_IFMT) == S_IFDIR
                logger.info("MOUNT-DIAG host-pre-check [\(idx)] OK isDir=\(isDir) mode=0o\(String(hostStat.st_mode & 0o777, radix: 8)) size=\(hostStat.st_size)")
            } else {
                let errStr = String(cString: strerror(errno))
                logger.error("MOUNT-DIAG host-pre-check [\(idx)] stat() FAILED errno=\(errno) (\(errStr)) — host path unreachable from app sandbox; bind will likely still 'succeed' but reads will fail")
            }

            let bindStart = CFAbsoluteTimeGetCurrent()
            let err = ISHKernel.shared.bindMountPath(
                entry.linuxDir,
                toHostPath: entry.hostPath,
                readOnly: entry.readOnly
            )
            let bindMs = (CFAbsoluteTimeGetCurrent() - bindStart) * 1000
            if err < 0 {
                logger.error("MOUNT external [\(idx)] bind mount FAILED err=\(err) bindMs=\(String(format: "%.1f", bindMs))")
                continue
            }
            logger.info("MOUNT-DIAG bind [\(idx)] OK err=\(err) bindMs=\(String(format: "%.1f", bindMs))")
            mountedPaths[entry.linuxDir] = URL(fileURLWithPath: entry.hostPath)

            ensureFakefsMetadata(for: entry.linuxDir, isDirectory: true)

            if let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: entry.hostPath), includingPropertiesForKeys: nil) {
                let names = urls.prefix(3).map { $0.lastPathComponent }
                logger.info("MOUNT-DIAG host-post-check [\(idx)] readable, \(urls.count) entries — sample: \(names)")
            } else {
                logger.error("MOUNT-DIAG host-post-check [\(idx)] contentsOfDirectory FAILED — host scope likely not held; iSH `ls` will return empty")
            }
        }

        logger.info("MOUNT external: bind-mounted \(snapshot.count) external folder(s)")
    }

    // MARK: - Fakefs Metadata (inline copies for coordinator use)

    private func resolveHostPath(_ linuxPath: String) -> URL? {
        guard linuxPath.hasPrefix("/"), !linuxPath.contains("..") else { return nil }
        let relative = String(linuxPath.dropFirst())
        if relative.isEmpty {
            return RootfsManager.shared.dataPath
        }
        return RootfsManager.shared.dataPath.appendingPathComponent(relative)
    }

    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bindPathBlob(_ stmt: OpaquePointer, index: Int32, path: String) {
        let utf8 = Array(path.utf8)
        sqlite3_bind_blob(stmt, index, utf8, Int32(utf8.count), Self.SQLITE_TRANSIENT)
    }

    private func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool) {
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

    private func ensureParentDirsInMetaDB(for linuxPath: String) {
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

    // MARK: - Batch Fakefs Metadata

    /// Register `hostDir` itself and everything under it (recursively, hidden files skipped) in meta.db as
    /// `linuxPrefix[/relative]`, in one batched transaction.
    @discardableResult
    func registerFakefsMetadataRecursively(for hostDir: URL, linuxPrefix: String) -> Int {
        let fm = FileManager.default
        var metaEntries: [(path: String, isDirectory: Bool)] = [(linuxPrefix, true)]
        if let enumerator = fm.enumerator(at: hostDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            while let itemURL = enumerator.nextObject() as? URL {
                let relativePath = itemURL.path.dropFirst(hostDir.path.count + 1)
                let linuxFilePath = "\(linuxPrefix)/\(relativePath)"
                let isDir = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                metaEntries.append((linuxFilePath, isDir))
            }
        }
        batchEnsureFakefsMetadata(metaEntries)
        return metaEntries.count
    }

    /// Register multiple paths in meta.db within a single SQLite connection and transaction.
    private func batchEnsureFakefsMetadata(_ entries: [(path: String, isDirectory: Bool)]) {
        guard !entries.isEmpty else { return }

        let metaDBPath = RootfsManager.shared.rootfsPath.appendingPathComponent("meta.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(metaDBPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let db else { return }
        defer { sqlite3_close(db) }

        var checkStmt: OpaquePointer?
        var insertStatStmt: OpaquePointer?
        var insertPathStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, "SELECT inode FROM paths WHERE path = ?", -1, &checkStmt, nil) == SQLITE_OK,
              let checkStmt else { return }
        defer { sqlite3_finalize(checkStmt) }

        guard sqlite3_prepare_v2(db, "INSERT INTO stats (stat) VALUES (?)", -1, &insertStatStmt, nil) == SQLITE_OK,
              let insertStatStmt else { return }
        defer { sqlite3_finalize(insertStatStmt) }

        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO paths (path, inode) VALUES (?, last_insert_rowid())", -1, &insertPathStmt, nil) == SQLITE_OK,
              let insertPathStmt else { return }
        defer { sqlite3_finalize(insertPathStmt) }

        func makeStatBlob(mode: UInt32) -> [UInt8] {
            var bytes: [UInt8] = Array(repeating: 0, count: 16)
            let le = mode.littleEndian
            withUnsafeBytes(of: le) { src in
                for i in 0..<4 { bytes[i] = src[i] }
            }
            return bytes
        }
        let dirStatBlob = makeStatBlob(mode: 0o040755)
        let fileStatBlob = makeStatBlob(mode: 0o100644)

        sqlite3_exec(db, "BEGIN TRANSACTION", nil, nil, nil)

        var inserted = 0
        for (path, isDir) in entries {
            sqlite3_reset(checkStmt)
            sqlite3_clear_bindings(checkStmt)
            bindPathBlob(checkStmt, index: 1, path: path)
            if sqlite3_step(checkStmt) == SQLITE_ROW { continue }

            let statBlob = isDir ? dirStatBlob : fileStatBlob
            sqlite3_reset(insertStatStmt)
            sqlite3_clear_bindings(insertStatStmt)
            sqlite3_bind_blob(insertStatStmt, 1, statBlob, Int32(statBlob.count), Self.SQLITE_TRANSIENT)
            guard sqlite3_step(insertStatStmt) == SQLITE_DONE else { continue }

            sqlite3_reset(insertPathStmt)
            sqlite3_clear_bindings(insertPathStmt)
            bindPathBlob(insertPathStmt, index: 1, path: path)
            if sqlite3_step(insertPathStmt) == SQLITE_DONE {
                inserted += 1
            }
        }

        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        logger.info("MOUNT batchEnsureFakefsMetadata: \(entries.count) checked, \(inserted) inserted")
    }
}
