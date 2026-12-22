//
//  SessionFileChangeTracker.swift
//  Psyche
//

import Foundation
import OSLog

actor SessionFileChangeTracker {
    static let shared = SessionFileChangeTracker()

    private let logger = AppLogger(category: "SessionFileTracker")

    enum Op {
        case upsert
        case delete
    }

    struct Change {
        let op: Op
        let lastTouchedAt: Date
    }

    /// sessionId → relPath → Change.
    private var pending: [String: [String: Change]] = [:]

    /// Total events received (diagnostic).
    private(set) var totalRecorded: UInt64 = 0
    /// Total events ignored (path didn't parse to sessionId+rel).
    private(set) var totalIgnored: UInt64 = 0

    private init() {}

    // MARK: - Producer

    /// Called by the ISHKernel handler block on its serial queue.
    func recordBatch(
        _ events: [(sid: String, rawPath: String, op: Int, tsNs: Int64)],
        psycheBaseURL: URL
    ) {
        var accepted = 0, ignored = 0, upserts = 0, deletes = 0
        var firstSid: String? = nil
        var firstRel: String? = nil
        var firstIgnoredPath: String? = nil
        for (sid, rawPath, opCode, _) in events {
            totalRecorded &+= 1
            guard let rel = Self.resolveSessionRelative(
                rawPath: rawPath, sessionId: sid, psycheBaseURL: psycheBaseURL
            ) else {
                totalIgnored &+= 1
                ignored += 1
                if firstIgnoredPath == nil { firstIgnoredPath = rawPath }
                continue
            }
            let isDelete = (opCode == 1)
            let change = Change(
                op: isDelete ? .delete : .upsert,
                lastTouchedAt: Date()
            )
            pending[sid, default: [:]][rel] = change
            accepted += 1
            if isDelete { deletes += 1 } else { upserts += 1 }
            if firstSid == nil { firstSid = sid; firstRel = rel }
        }
        if accepted > 0 {
            let sample = "\(firstSid?.prefix(8) ?? "?"):\(firstRel ?? "?")"
            logger.info("[SessionFileTracker] batch recv: events=\(events.count) accepted=\(accepted) ignored=\(ignored) upsert=\(upserts) delete=\(deletes) sample=\(sample) pending_sessions=\(self.pending.count)")
        } else if ignored > 0 {
            logger.verbose("[SessionFileTracker] batch recv: events=\(events.count) all ignored (paths outside session subdirs) sample=\(firstIgnoredPath ?? "?")")
        }
    }

    // MARK: - Consumer

    /// Atomically read-and-clear all pending changes.
    func drainAll() -> [String: [String: Change]] {
        let snapshot = pending
        pending.removeAll(keepingCapacity: true)
        if !snapshot.isEmpty {
            let totalFiles = snapshot.values.reduce(0) { $0 + $1.count }
            logger.info("[SessionFileTracker] drainAll: sessions=\(snapshot.count) files=\(totalFiles)")
        }
        return snapshot
    }

    /// Drain entries whose host file shows real modification, AND keep entries whose mtime hasn't caught up
    /// yet (the open() was recorded but the actual write may still be in flight).
    func drainAllWithMtimeFilter(psycheBaseURL: URL) -> [String: [String: Change]] {
        guard !pending.isEmpty else { return [:] }
        var drained: [String: [String: Change]] = [:]
        var keptCount = 0
        var droppedFalsePositive = 0
        var totalUpsert = 0, totalDelete = 0
        let now = Date()

        for (sid, files) in pending {
            var sidDrained: [String: Change] = [:]
            var sidKept: [String: Change] = [:]
            for (rel, change) in files {
                if change.op == .delete {
                    sidDrained[rel] = change
                    totalDelete += 1
                    continue
                }
                let hostURL = psycheBaseURL
                    .appendingPathComponent(sid, isDirectory: true)
                    .appendingPathComponent(rel)
                let attrs = try? FileManager.default.attributesOfItem(atPath: hostURL.path)
                guard let mtime = attrs?[.modificationDate] as? Date else {
                    sidDrained[rel] = change
                    totalUpsert += 1
                    continue
                }
                if mtime >= change.lastTouchedAt.addingTimeInterval(-1.0) {
                    sidDrained[rel] = change
                    totalUpsert += 1
                } else {
                    let age = now.timeIntervalSince(change.lastTouchedAt)
                    if age > 30.0 {
                        droppedFalsePositive += 1
                    } else {
                        sidKept[rel] = change
                        keptCount += 1
                    }
                }
            }
            if !sidDrained.isEmpty { drained[sid] = sidDrained }
            if sidKept.isEmpty {
                pending.removeValue(forKey: sid)
            } else {
                pending[sid] = sidKept
            }
        }

        if !drained.isEmpty || keptCount > 0 || droppedFalsePositive > 0 {
            logger.info("[SessionFileTracker] drainAllWithMtimeFilter: drained=\(totalUpsert + totalDelete) (upsert=\(totalUpsert) delete=\(totalDelete)) kept_pending=\(keptCount) dropped_no_op=\(droppedFalsePositive)")
        }
        return drained
    }

    /// Drain only one session's pending changes.
    func drainSession(_ sessionId: String) -> [String: Change] {
        return pending.removeValue(forKey: sessionId) ?? [:]
    }

    /// Diagnostic snapshot of how many sessions / how many files are currently buffered.
    func snapshot() -> (sessionCount: Int, fileCount: Int) {
        let files = pending.values.reduce(0) { $0 + $1.count }
        return (pending.count, files)
    }

    // MARK: - Path parsing

    /// Resolve a path emitted by the iSH realfs hook into a SessionFile relative path ("<subdir>/<rel>"),
    /// or return nil to ignore.
    nonisolated static func resolveSessionRelative(
        rawPath: String, sessionId: String, psycheBaseURL: URL
    ) -> String? {
        let guestPrefix = "/var/psyche/"
        if rawPath.hasPrefix(guestPrefix) {
            let after = String(rawPath.dropFirst(guestPrefix.count))
            return validateAndReturnSubpath(after)
        }

        let hostBase = psycheBaseURL.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let candidates = [
            "/\(hostBase)/\(sessionId)/",
            "/private/\(hostBase)/\(sessionId)/",
        ]
        for cand in candidates {
            if rawPath.hasPrefix(cand) {
                let after = String(rawPath.dropFirst(cand.count))
                return validateAndReturnSubpath(after)
            }
        }
        return nil
    }

    /// Validate that "<subdir>/<rest>" is one of the session-scoped SessionFile subdirs.
    /// memory/skills/shared/mounts have their own sync mechanisms and do not produce SessionFile rows.
    private nonisolated static func validateAndReturnSubpath(_ subpath: String) -> String? {
        guard let slash = subpath.firstIndex(of: "/") else { return nil }
        let subdir = String(subpath[..<slash])
        let scoped: Set<String> = ["workspace", "attachments", "browser", "offloads"]
        guard scoped.contains(subdir) else { return nil }
        return subpath
    }
}

// MARK: - ISHKernel installation

/// Install the iSH fakefs change handler that pumps events into the tracker actor.
func installSessionFileChangeTracker(kernel: ISHKernel) {
    let installLogger = AppLogger(category: "SessionFileTracker")
    installLogger.info("[SessionFileTracker] installing fakefs change handler — iSH realfs writes/unlinks/renames under /var/psyche/{workspace,attachments,browser,offloads} (or the equivalent host APFS path) will be queued for iCloud SessionFile sync")
    let psycheBaseURL = ChatStore.shared.psycheBaseURL
    kernel.installFakefsChangeHandler { events in
        guard !events.isEmpty else { return }
        let fallbackSid = ISHExecutionCoordinator.mountedSessionIdSnapshot
        var tuples: [(sid: String, rawPath: String, op: Int, tsNs: Int64)] = []
        tuples.reserveCapacity(events.count)
        for event in events {
            let resolvedSid: String?
            if event.fsContext != 0 {
                resolvedSid = PsycheFsRouter.shared.sid(for: event.fsContext) ?? fallbackSid
            } else {
                resolvedSid = fallbackSid
            }
            guard let sid = resolvedSid else { continue }
            tuples.append((sid, event.linuxPath, Int(event.op), event.timestampNs))
        }
        if !tuples.isEmpty {
            Task.detached(priority: .utility) {
                await SessionFileChangeTracker.shared.recordBatch(tuples, psycheBaseURL: psycheBaseURL)
            }
        }

        if FakefsSkillPathCheck.batchTouchesSkills(events: events, psycheBaseURL: psycheBaseURL) {
            Task { @MainActor in SkillFilesystemNotifier.shared.notifyChanged() }
        }
    }
}

/// Helper sitting outside the actor so it can be called from the non-isolated
/// installFakefsChangeHandler block.
fileprivate enum FakefsSkillPathCheck {
    static func batchTouchesSkills(events: [ISHFakefsChangeEvent], psycheBaseURL: URL) -> Bool {
        let guestPrefix = "/var/psyche/skills"
        let hostPrefix = psycheBaseURL.standardizedFileURL.path + "/skills"
        for evt in events {
            let p = evt.linuxPath
            if p.hasPrefix(guestPrefix) { return true }
            if p.hasPrefix(hostPrefix) { return true }
            if hostPrefix.hasPrefix("/var/")
                && p.hasPrefix("/private" + hostPrefix) { return true }
        }
        return false
    }
}

/// Marks "skills directory changed; rescan owed" and drains the flag at known-idle moments instead of
/// on a fixed debounce timer.
@MainActor
final class SkillFilesystemNotifier {
    static let shared = SkillFilesystemNotifier()
    private init() {}

    /// True when at least one fakefs event touching /var/psyche/skills/ has landed since the last
    /// successful drain.
    private var pendingRescan: Bool = false
    /// Wall-clock time of the most recent notify, kept so logging can report how long a rescan has been
    /// queued.
    private var lastNotifyAt: Date?
    /// Fallback timer Task - only used if neither AI-turn-end nor scenePhase drains arrive within 60s.
    private var fallbackTask: Task<Void, Never>?
    private let fallbackInterval: TimeInterval = 60

    /// Hook entry.
    nonisolated func notifyChanged() {
        Task { @MainActor in self.markDirty() }
    }

    private func markDirty() {
        if !pendingRescan {
            AppLogger(category: "SkillSync").info("[SkillSync] fakefs notifier → pendingRescan=true (waiting for idle drain)")
        }
        pendingRescan = true
        lastNotifyAt = Date()
        fallbackTask?.cancel()
        fallbackTask = Task { @MainActor [weak self] in
            let nanos = UInt64((self?.fallbackInterval ?? 60) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            if Task.isCancelled { return }
            self?.drainIfDirty(reason: "fallback timer")
        }
    }

    /// Called from idle moments - AI turn done, scenePhase change, foreground reload, etc.
    func drainIfDirty(reason: String) {
        guard pendingRescan else { return }
        pendingRescan = false
        fallbackTask?.cancel()
        let queuedFor = lastNotifyAt.map { Int(Date().timeIntervalSince($0)) } ?? -1
        AppLogger(category: "SkillSync").info("[SkillSync] drain triggered (reason=\(reason), queued for \(queuedFor)s)")
        SkillStore.shared.rescanAndMarkChangedSkillsDirty()
    }

    /// Same as drainIfDirty but exposed as a nonisolated thunk for callers that cannot await MainActor
    /// inline.
    nonisolated func drainIfDirtyAsync(reason: String) {
        Task { @MainActor in self.drainIfDirty(reason: reason) }
    }
}
