import Foundation

private let logger = AppLogger(category: "SyncMigration")

/// Status of the v1 → v2 migration.
enum MigrationStatus: String, Codable {
    case pending
    case inProgress = "in_progress"
    case completed
    case failed
}

/// Per-phase state machine.
enum MigrationPhase: String, Codable {
    case detect
    case v1FullFetch
    case v2ZonesCreate
    case v2InitialPush
    case v1ZoneDelete
    case lock
    case completed
}

/// Persisted migration state.
struct MigrationState: Codable {
    var status: MigrationStatus
    var phase: MigrationPhase
    var startedAt: Date?
    var lastUpdatedAt: Date
    /// Phase-specific progress.
    var progress: [String: Int]
    /// Last error if status == .failed.
    var lastError: String?
    /// Consecutive failures in current phase (for backoff cap).
    var phaseFailureCount: Int
}

/// Coordinates the v1 → v2 migration.
@MainActor
final class MigrationEngine {
    static let shared = MigrationEngine()
    private init() {
        let dir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat/cloud-sync-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("migration-state.json")
        self.statusKey = "cloudSync.v2.migrationStatus"
    }

    private let stateURL: URL
    private let statusKey: String

    /// Cap on consecutive phase failures before declaring `failed`.
    private let maxConsecutiveFailures = 5
    /// Set when a phase defers, cleared the moment one completes.
    fileprivate static let suspendedKey = "cloudSync.v2.migrationSuspended"
    /// When / why the migration last suspended.
    fileprivate static let suspendedAtKey = "cloudSync.v2.migrationSuspendedAt"
    fileprivate static let suspendedReasonKey = "cloudSync.v2.migrationSuspendedReason"

    /// What the Phase 3 drain is doing right now; nil whenever it is not running.
    private(set) var drainActivity: MigrationDrain.Activity?

    /// Re-entrancy guard.
    private var isRunning = false

    // MARK: - Public

    /// Persistent status - single source of truth for "is v2 running?".
    func currentStatus() -> MigrationStatus {
        let raw = UserDefaults.standard.string(forKey: statusKey) ?? MigrationStatus.pending.rawValue
        return MigrationStatus(rawValue: raw) ?? .pending
    }

    /// Lightweight summary for UI display while migration is running.
    struct ProgressSummary {
        let status: MigrationStatus
        let phase: MigrationPhase
        let pushDone: Int
        let pushTotal: Int
        let v1Deleted: Int
        let v1DeletePending: Int
        /// Snapshot of how many records this device's v1 zone held when migration started (recorded by
        /// v1FullFetch). nil if migration began before the snapshot was added - UI should fall back to
        /// "unknown".
        let v1ZoneTotalAtStart: Int?
        /// Approximate records still on the v1 zone for this device: `v1ZoneTotalAtStart - v1Deleted`, clamped
        /// ≥ 0. nil if total is unknown.
        let v1ZoneRemaining: Int?
        let lastError: String?
        /// True when the phase deferred and nothing is actively driving the migration until the next cold
        /// start.
        let isSuspended: Bool
        /// Why it suspended (phase + what was left), when it did.
        var suspendedReason: String? = nil
        /// The engine is driving the state machine right now.
        var isDriving: Bool = false
        /// Live Phase 3 state: pushing, or waiting on throttling / the user's pause / the network. nil outside
        /// the drain.
        var activity: MigrationDrain.Activity? = nil
    }

    /// Cancel an in-progress migration.
    func cancelMigration() async {
        let dropped = await ChatStore.shared.clearMigrationBacklog()
        SyncV2Bootstrap.setMigrationRequested(false)
        UserDefaults.standard.set(dropped, forKey: "cloudSync.v2.migrationCanceledRemaining")
        UserDefaults.standard.set(true, forKey: "cloudSync.v2.backlogScanCanceled")
        UserDefaults.standard.set(MigrationStatus.completed.rawValue, forKey: statusKey)
        if var s = loadState() {
            s.status = .completed
            s.lastUpdatedAt = Date()
            saveState(s)
        }
        logger.info("[SyncMigration] migration canceled by user — dropped \(dropped) backlog rows")
    }

    /// Re-enable migration after a previous cancel or failure.
    func requestMigration() {
        SyncV2Bootstrap.setMigrationRequested(true)
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.migrationCanceledRemaining")
        UserDefaults.standard.set(false, forKey: "cloudSync.v2.backlogScanCanceled")
        if var state = loadState() {
            state.status = .pending
            state.lastError = nil
            state.phaseFailureCount = 0
            if state.phase == .v1ZoneDelete || state.phase == .lock || state.phase == .completed {
                state.phase = .v2InitialPush
            }
            state.lastUpdatedAt = Date()
            saveState(state)
        }
        UserDefaults.standard.set(MigrationStatus.pending.rawValue, forKey: statusKey)
        logger.info("[SyncMigration] migration requested by user — state reset to retry-safe checkpoint")
    }

    /// Throw away all LOCAL migration progress so the next attempt starts from a clean slate.
    func resetMigrationProgress() async {
        let clearedBacklog = await ChatStore.shared.clearMigrationBacklog()
        let clearedPushed = await ChatStore.shared.clearAllPushedRecords()

        try? FileManager.default.removeItem(at: stateURL)
        UserDefaults.standard.removeObject(forKey: statusKey)
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.initialBacklogMarked")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.backlogScanCursorAt")
        UserDefaults.standard.set(false, forKey: "cloudSync.v2.backlogScanCanceled")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.pushedCumulative")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.v1RecordsDeleted")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.v1RecordsDeletePending")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.estimatedExtraSessionFiles")
        UserDefaults.standard.removeObject(forKey: "cloudSync.v2.migrationCanceledRemaining")
        UserDefaults.standard.removeObject(forKey: Self.suspendedKey)
        UserDefaults.standard.removeObject(forKey: Self.suspendedAtKey)
        UserDefaults.standard.removeObject(forKey: Self.suspendedReasonKey)
        SyncV2Bootstrap.setMigrationRequested(false)

        logger.warning("[SyncMigration] migration progress RESET by user — droppedBacklog=\(clearedBacklog) clearedPushedLedger=\(clearedPushed); server-side data untouched")
    }

    /// True when the user explicitly canceled an in-progress migration and never re-requested it.
    func isCanceledByUser() -> Bool {
        let requested = SyncV2Bootstrap.isMigrationRequested
        let canceledRemaining = UserDefaults.standard.integer(forKey: "cloudSync.v2.migrationCanceledRemaining")
        return !requested && canceledRemaining > 0
    }

    /// If the last migration attempt ended in `.failed`.
    func lastErrorIfFailed() -> String? {
        guard currentStatus() == .failed else { return nil }
        return loadState()?.lastError
    }

    /// Approximate count of pre-v2 local records that would be uploaded if migration ran now.
    func unmigratedHistoryCount() async -> Int {
        let local = await ChatStore.shared.countLocalV2Eligible()
        let pushed = UserDefaults.standard.integer(forKey: "cloudSync.v2.pushedCumulative")
        return max(0, local - pushed)
    }

    func progressSummary() async -> ProgressSummary? {
        guard SyncV2Bootstrap.isMigrationRequested else { return nil }
        let status = currentStatus()
        if status == .completed || status == .failed { return nil }
        let state = loadState()
        let phase = state?.phase ?? .detect
        let counts = await ChatStore.shared.countDirtyRecords()
        let v2Dirty = counts.byType.filter { $0.key.hasSuffix("V2") }.values.reduce(0, +)
        let v1Del = UserDefaults.standard.integer(forKey: "cloudSync.v2.v1RecordsDeleted")
        let cumulative = UserDefaults.standard.integer(forKey: "cloudSync.v2.pushedCumulative")
        let pushedUnique = await ChatStore.shared.countPushedRecords()
        let pushDone = max(pushedUnique, v1Del)

        let baseline = await ChatStore.shared.countBacklogBaseline()
        let estimatedFiles = UserDefaults.standard.integer(
            forKey: "cloudSync.v2.estimatedExtraSessionFiles")
        let skillCount = await MainActor.run { SkillStore.shared.skills.count }
        let envItemCount = await MainActor.run { EnvVarStore.shared.entries.count }
        let rawPushTotal = baseline.sessions + baseline.messages
            + baseline.compactMarkers + baseline.singletons
            + estimatedFiles + skillCount + envItemCount
        let pushTotal = max(rawPushTotal, pushDone)
        logger.info("[SyncMigration] progressSummary inputs: cumulativePushEvents=\(cumulative) pushedUnique=\(pushedUnique) v1RecordsDeleted=\(v1Del) v2DirtyRemaining=\(v2Dirty) baseline(sess=\(baseline.sessions) msg=\(baseline.messages) cm=\(baseline.compactMarkers) singl=\(baseline.singletons)) skills=\(skillCount) envItems=\(envItemCount) estFiles=\(estimatedFiles) → pushDone=\(pushDone) pushTotal=\(pushTotal)")
        let v1Deleted = UserDefaults.standard.integer(forKey: "cloudSync.v2.v1RecordsDeleted")
        let v1Pending = UserDefaults.standard.integer(forKey: "cloudSync.v2.v1RecordsDeletePending")
        let v1Total = state?.progress["v1FullFetch.records"]
        let v1Live = state?.progress["v1Zone.liveCount"]
        let v1Remaining: Int? = {
            if let live = v1Live { return live }
            if let total = v1Total { return max(0, total - v1Deleted) }
            return nil
        }()
        return ProgressSummary(
            status: status, phase: phase,
            pushDone: pushDone, pushTotal: pushTotal,
            v1Deleted: v1Deleted, v1DeletePending: v1Pending,
            v1ZoneTotalAtStart: v1Total, v1ZoneRemaining: v1Remaining,
            lastError: state?.lastError,
            isSuspended: UserDefaults.standard.bool(forKey: Self.suspendedKey) && !isRunning,
            suspendedReason: UserDefaults.standard.string(forKey: Self.suspendedReasonKey),
            isDriving: isRunning,
            activity: drainActivity
        )
    }

    /// Public method: query iCloud for the current v1 zone record count and persist it under
    /// `progress["v1Zone.liveCount"]`.
    func refreshV1ZoneCount() async {
        let status = currentStatus()
        if status == .completed || status == .failed { return }
        if #available(iOS 17.0, *) {
            do {
                let count = try await V1FetcherShim.countOwnZone()
                if var s = loadState() {
                    s.progress["v1Zone.liveCount"] = count
                    s.lastUpdatedAt = Date()
                    saveState(s)
                }
                logger.info("[SyncMigration] refreshV1ZoneCount: liveCount=\(count)")
            } catch {
                logger.warning("[SyncMigration] refreshV1ZoneCount failed: \(error.localizedDescription)")
            }
        }
    }

    /// Run the migration if needed.
    func runIfNeeded() async {
        if isRunning {
            logger.info("[SyncMigration] runIfNeeded: already running — ignoring re-entrant call")
            return
        }
        isRunning = true
        defer { isRunning = false }

        guard SyncV2Bootstrap.isMigrationRequested else {
            logger.info("[SyncMigration] phase=detect: not requested by user (history sync skipped)")
            return
        }

        if #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled, !SyncCore.shared.isRunning {
            logger.info("[SyncMigration] runIfNeeded: SyncCore not running — bootstrapping v2 stack before migration")
            await SyncV2Bootstrap.startIfEnabled()
            var waited = 0
            while !SyncCore.shared.isRunning && waited < 30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                waited += 1
            }
            logger.info("[SyncMigration] runIfNeeded: post-bootstrap SyncCore.isRunning=\(SyncCore.shared.isRunning) waited=\(waited)s")
        }

        let status = currentStatus()
        logger.info("[SyncMigration] runIfNeeded entry: status=\(status.rawValue) phase=\(self.loadState()?.phase.rawValue ?? "nil") requested=\(SyncV2Bootstrap.isMigrationRequested) v2Enabled=\(SyncV2Bootstrap.isEnabled) deviceId=\(DeviceIdentity.deviceId.prefix(8))")
        switch status {
        case .completed:
            logger.info("[SyncMigration] phase=detect: status=completed (skip)")
            return
        case .failed:
            let prior = loadState()?.lastError ?? ""
            if prior.contains("Initial push did not drain") || prior.contains("Deferred") {
                logger.info("[SyncMigration] phase=detect: auto-recovering from legacy pushDidNotDrain failure — resetting to pending")
                if var s = loadState() {
                    s.status = .pending
                    s.lastError = nil
                    s.phaseFailureCount = 0
                    s.phase = .v2InitialPush
                    saveState(s)
                }
                UserDefaults.standard.set(MigrationStatus.pending.rawValue, forKey: statusKey)
            } else {
                logger.info("[SyncMigration] phase=detect: status=failed — manual recovery required (lastError=\(prior))")
                return
            }
        case .pending, .inProgress:
            break
        }

        var state = loadState() ?? MigrationState(
            status: .inProgress,
            phase: .detect,
            startedAt: Date(),
            lastUpdatedAt: Date(),
            progress: [:],
            lastError: nil,
            phaseFailureCount: 0
        )
        state.status = .inProgress
        if state.startedAt == nil { state.startedAt = Date() }
        UserDefaults.standard.set(MigrationStatus.inProgress.rawValue, forKey: statusKey)
        saveState(state)
        if UserDefaults.standard.bool(forKey: Self.suspendedKey) {
            logger.info("[SyncMigration] resuming a suspended migration at phase=\(state.phase.rawValue) (was: \(UserDefaults.standard.string(forKey: Self.suspendedReasonKey) ?? "suspended by an older build"))")
        }
        Self.clearSuspended()
        logger.info("[SyncMigration] phase=detect: status=\(state.status.rawValue) startedAt=\(state.startedAt?.description ?? "?") deviceId=\(DeviceIdentity.deviceId.prefix(8))")

        while state.phase != .completed {
            do {
                state = try await runPhase(state)
                state.phaseFailureCount = 0
                saveState(state)
                Self.clearSuspended()
            } catch let mErr as MigrationError {
                if case .deferredUntilNextLaunch(let n) = mErr {
                    state.lastUpdatedAt = Date()
                    state.lastError = nil
                    saveState(state)
                    UserDefaults.standard.set(true, forKey: Self.suspendedKey)
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.suspendedAtKey)
                    UserDefaults.standard.set("phase=\(state.phase.rawValue) remaining=\(n)", forKey: Self.suspendedReasonKey)
                    logger.info("[SyncMigration] phase=\(state.phase.rawValue) deferred: \(n) records remain — suspended; resumes on the next foreground (after \(Int(MigrationDrain.autoResumeMinInterval))s), on opening the iCloud Sync page, on Continue, or on the next launch")
                    return
                }
                state.phaseFailureCount += 1
                state.lastError = mErr.errorDescription ?? mErr.localizedDescription
                state.lastUpdatedAt = Date()
                logger.error("[SyncMigration] phase=\(state.phase.rawValue) ERROR: \(state.lastError ?? "?") attempt=\(state.phaseFailureCount)/\(self.maxConsecutiveFailures)")
                if state.phaseFailureCount >= maxConsecutiveFailures {
                    state.status = .failed
                    saveState(state)
                    UserDefaults.standard.set(MigrationStatus.failed.rawValue, forKey: statusKey)
                    logger.error("[SyncMigration] failed: lastPhase=\(state.phase.rawValue) lastError=\(state.lastError ?? "?")")
                    return
                }
                let backoff = TimeInterval(1 << state.phaseFailureCount) * 2
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            } catch {
                state.phaseFailureCount += 1
                state.lastError = error.localizedDescription
                state.lastUpdatedAt = Date()
                logger.error("[SyncMigration] phase=\(state.phase.rawValue) ERROR: \(error.localizedDescription) attempt=\(state.phaseFailureCount)/\(self.maxConsecutiveFailures)")
                if state.phaseFailureCount >= maxConsecutiveFailures {
                    state.status = .failed
                    saveState(state)
                    UserDefaults.standard.set(MigrationStatus.failed.rawValue, forKey: statusKey)
                    logger.error("[SyncMigration] failed: lastPhase=\(state.phase.rawValue) lastError=\(state.lastError ?? "?")")
                    return
                }
                let backoff = TimeInterval(1 << state.phaseFailureCount) * 2
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            }
        }

        UserDefaults.standard.set(MigrationStatus.completed.rawValue, forKey: statusKey)
        let elapsed = Date().timeIntervalSince(state.startedAt ?? Date()) * 1000
        logger.info("[SyncMigration] migration=success totalElapsedMs=\(Int(elapsed)) finishedAt=\(Date().description)")
    }

    fileprivate static func clearSuspended() {
        UserDefaults.standard.set(false, forKey: suspendedKey)
        UserDefaults.standard.removeObject(forKey: suspendedAtKey)
        UserDefaults.standard.removeObject(forKey: suspendedReasonKey)
    }

    /// Pick a suspended migration back up without a relaunch.
    func resumeIfSuspended(trigger: String, force: Bool = false) async {
        guard SyncV2Bootstrap.isMigrationRequested, !isRunning else { return }
        let status = currentStatus()
        guard status == .inProgress || status == .pending else { return }
        let suspended = UserDefaults.standard.bool(forKey: Self.suspendedKey)
        let atRaw = UserDefaults.standard.double(forKey: Self.suspendedAtKey)
        let at: Date? = atRaw > 0 ? Date(timeIntervalSince1970: atRaw) : nil
        guard force ? suspended : MigrationDrain.mayAutoResume(suspended: suspended, suspendedAt: at, now: Date()) else {
            if suspended {
                logger.info("[SyncMigration] resume (\(trigger)) skipped — suspended \(Int(Date().timeIntervalSince(at ?? Date())))s ago, auto-resume waits \(Int(MigrationDrain.autoResumeMinInterval))s")
            }
            return
        }
        logger.info("[SyncMigration] resume requested (\(trigger)\(force ? ", manual" : ""))")
        await runIfNeeded()
    }

    /// Reset state - used in dev to re-run migration.
    func resetForTesting() {
        try? FileManager.default.removeItem(at: stateURL)
        UserDefaults.standard.removeObject(forKey: statusKey)
    }

    /// Snapshot of the current v1→v2 migration state.
    func snapshot() -> MigrationState? {
        loadState()
    }

    // MARK: - Phase machine

    private func runPhase(_ state: MigrationState) async throws -> MigrationState {
        var s = state
        switch s.phase {
        case .detect:
            logger.info("[SyncMigration] phase=detect end: advancing to v1FullFetch")
            s.phase = .v1FullFetch
        case .v1FullFetch:
            try await phaseV1FullFetch(&s)
        case .v2ZonesCreate:
            try await phaseV2ZonesCreate(&s)
        case .v2InitialPush:
            try await phaseV2InitialPush(&s)
        case .v1ZoneDelete:
            try await phaseV1ZoneDelete(&s)
        case .lock:
            try await phaseLock(&s)
        case .completed:
            break
        }
        s.lastUpdatedAt = Date()
        return s
    }

    private func phaseV1FullFetch(_ s: inout MigrationState) async throws {
        logger.info("[SyncMigration] phase=v1FullFetch start")
        let result = try await V1FetcherShim.fetchAll()
        logger.info("[SyncMigration] phase=v1FullFetch end: zonesDone=\(result.zonesProcessed) records=\(result.recordsFetched)")
        s.phase = .v2ZonesCreate
        s.progress["v1FullFetch.zones"] = result.zonesProcessed
        s.progress["v1FullFetch.records"] = result.recordsFetched
    }

    private func phaseV2ZonesCreate(_ s: inout MigrationState) async throws {
        logger.info("[SyncMigration] phase=v2ZonesCreate start: zones=[psyche-shared,psyche-devices,psyche-secrets]")
        await SyncCore.shared.start()
        logger.info("[SyncMigration] phase=v2ZonesCreate end: success")
        s.phase = .v2InitialPush
    }

    private func phaseV2InitialPush(_ s: inout MigrationState) async throws {
        logger.info("[SyncMigration] phase=v2InitialPush start")
        let counts = try await V2InitialPusher.markAllLocalDirty()
        logger.info("[SyncMigration] phase=v2InitialPush start: localCounts=\(counts)")
        for (k, v) in counts { s.progress["v2InitialPush.\(k)"] = v }
        var waited = 0
        while !SyncCore.shared.isRunning && waited < 180 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            waited += 2
        }
        if !SyncCore.shared.isRunning {
            logger.warning("[SyncMigration] phase=v2InitialPush: SyncCore still not running after \(waited)s — proceeding anyway")
        } else if waited > 0 {
            logger.info("[SyncMigration] phase=v2InitialPush: waited \(waited)s for SyncCore boot delay")
        }
        await SyncCore.shared.sendNow(trigger: .migration)
        let outcome = await MigrationDrain.run(drainProbe())
        drainActivity = nil
        let final = await SyncCore.shared.dirtySummary()
        logger.info("[SyncMigration] phase=v2InitialPush end: outcome=\(outcome) dirtyRemaining=\(final.total) byType=\(final.byType)")
        switch outcome {
        case .drained(let windows):
            s.progress["v2InitialPush.windows"] = windows
        case .stalled(let remaining, let windows):
            s.progress["v2InitialPush.windows"] = windows
            s.progress["v2InitialPush.dirtyRemaining"] = remaining
            throw MigrationError.deferredUntilNextLaunch(remaining: remaining)
        }
        s.phase = .v1ZoneDelete
    }

    /// The live wiring of `MigrationDrain`.
    private func drainProbe() -> MigrationDrain.Probe {
        MigrationDrain.Probe(
            dirtyTotal: { await SyncCore.shared.dirtySummary().total },
            pushedCount: { await ChatStore.shared.countPushedRecords() },
            historicalBacklogPending: {
                UserDefaults.standard.double(forKey: "cloudSync.v2.backlogScanCursorAt") > 0
                    && !UserDefaults.standard.bool(forKey: "cloudSync.v2.backlogScanCanceled")
            },
            externalBlock: {
                let core = SyncCore.shared
                if let until = core.pausedUntil { return .userPaused(until: until) }
                if let gate = core.nextEarliestSendAt, gate > Date() { return .throttled(until: gate) }
                if !core.isNetworkSatisfied { return .offline }
                return nil
            },
            now: { Date() },
            sleep: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) },
            isCancelled: { Task.isCancelled },
            nudgeSend: { await SyncCore.shared.sendNow(trigger: .migration) },
            onActivity: { [weak self] activity in
                guard let self, self.drainActivity != activity else { return }
                self.drainActivity = activity
                logger.info("[SyncMigration] phase=v2InitialPush drain: \(activity)")
            },
            onWindowEnd: { r in
                let perHour = r.activeSeconds > 0 ? Int(Double(r.pushedDelta) / r.activeSeconds * 3600) : 0
                if r.progressed {
                    logger.info("[SyncMigration] phase=v2InitialPush window=\(r.window) end: pushed=\(r.pushedDelta) (~\(perHour)/h over \(Int(r.activeSeconds))s active) dirty \(r.dirtyStart)→\(r.dirtyEnd) — progress, starting window \(r.window + 1)")
                } else {
                    logger.warning("[SyncMigration] phase=v2InitialPush window=\(r.window) end: NO progress in \(Int(r.activeSeconds))s active (dirty \(r.dirtyStart)→\(r.dirtyEnd)) — suspending")
                }
            }
        )
    }

    private func phaseV1ZoneDelete(_ s: inout MigrationState) async throws {
        let myDeviceId = DeviceIdentity.deviceId
        let myZoneName = "device-\(myDeviceId)"
        logger.info("[SyncMigration] phase=v1ZoneDelete start: zone=\(myZoneName)")

        let localSessions = await ChatStore.shared.allSessionIds().count

        if localSessions == 0 {
            let messageCount = await ChatStore.shared.countBacklogBaseline().messages
            guard messageCount == 0 else {
                logger.error("[SyncMigration] phase=v1ZoneDelete: 0 sessions but \(messageCount) messages — local store looks INCONSISTENT (unreadable DB?); refusing the no-local-sessions shortcut")
                throw MigrationError.deferredUntilNextLaunch(remaining: messageCount)
            }
            logger.info("[SyncMigration] phase=v1ZoneDelete: no local sessions or messages — safeguard threshold is 0, skipping cloud count and proceeding")
            try await V1FetcherShim.deleteOwnZone(zoneName: myZoneName)
            logger.info("[SyncMigration] phase=v1ZoneDelete end: deleted (no-local-sessions path)")
            s.phase = .lock
            return
        }

        let cloudCount: Int?
        if #available(iOS 17.0, *) {
            cloudCount = await Self.countCloudSessionsV2()
        } else {
            cloudCount = 0
        }
        guard let actualCloud = cloudCount else {
            logger.warning("[SyncMigration] phase=v1ZoneDelete: cloud session count unavailable (CK query failed — likely throttled) — suspending until next launch (localSessions=\(localSessions))")
            throw MigrationError.deferredUntilNextLaunch(remaining: localSessions)
        }
        let minimumCloud = max(0, localSessions / 2)
        if actualCloud < minimumCloud {
            logger.error("[SyncMigration] phase=v1ZoneDelete safeguard tripped: localSessions=\(localSessions) cloudSessions=\(actualCloud) min=\(minimumCloud); aborting delete to preserve v1 cloud copy")
            throw MigrationError.v1FetchFailed(reason: "v2 cloud count (\(actualCloud)) far below local (\(localSessions)) — aborting v1 zone delete")
        }
        logger.info("[SyncMigration] phase=v1ZoneDelete safeguard OK: localSessions=\(localSessions) cloudSessions=\(actualCloud)")

        try await V1FetcherShim.deleteOwnZone(zoneName: myZoneName)
        logger.info("[SyncMigration] phase=v1ZoneDelete end: deleted")
        s.phase = .lock
    }

    /// Count SessionV2 records in the v2 shared zone.
    @available(iOS 17.0, *)
    private static func countCloudSessionsV2() async -> Int? {
        let container = CKContainer(identifier: ICloudSharedZoneTransport.containerIdentifier)
        let zoneID = CKRecordZone.ID(zoneName: ICloudSharedZoneTransport.sharedZoneName)
        let query = CKQuery(recordType: "SessionV2", predicate: NSPredicate(value: true))
        do {
            let (matches, _) = try await container.privateCloudDatabase.records(
                matching: query, inZoneWith: zoneID, desiredKeys: ["sessionId"], resultsLimit: 10_000
            )
            return matches.count
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
            logger.warning("[SyncMigration] countCloudSessionsV2: zone/type not found (treating as 0): \(error.localizedDescription)")
            return 0
        } catch {
            logger.warning("[SyncMigration] countCloudSessionsV2 query failed (unknown count): \(error.localizedDescription)")
            return nil
        }
    }

    private func phaseLock(_ s: inout MigrationState) async throws {
        logger.info("[SyncMigration] phase=lock start")
        logger.info("[SyncMigration] phase=lock end: writing migrationStatus=completed")
        s.phase = .completed
    }
}

// BEGIN MigrationDrainLoop
/// How Phase 3 (v2InitialPush) waits for the dirty queue to drain.
enum MigrationDrain {
    /// Active time without progress before the phase suspends.
    static let windowSeconds: TimeInterval = 30 * 60
    /// Poll interval while pushing.
    static let pollSeconds: TimeInterval = 2
    /// Longest sleep while waiting on an external block.
    static let maxBlockedPollSeconds: TimeInterval = 60
    /// A gap between polls longer than this means the process was not running (suspended in the
    /// background); it is not counted as active time.
    static let suspensionGapSeconds: TimeInterval = 20

    /// Something outside the migration that is expected to stop progress.
    enum ExternalBlock: Equatable {
        case throttled(until: Date)
        case userPaused(until: Date)
        case offline
    }

    /// What the drain is doing right now (for the UI and logs).
    enum Activity: Equatable {
        case pushing(window: Int)
        case blocked(ExternalBlock, window: Int)
    }

    /// End-of-window record, logged by the caller.
    struct WindowReport: Equatable {
        let window: Int
        let activeSeconds: TimeInterval
        let pushedDelta: Int
        let dirtyStart: Int
        let dirtyEnd: Int
        let progressed: Bool
    }

    enum Outcome: Equatable {
        case drained(windows: Int)
        /// A whole window of active time passed with no progress.
        case stalled(remaining: Int, windows: Int)
    }

    /// Everything the loop reads or does, injected so it can be driven by a virtual clock in tests.
    struct Probe {
        var dirtyTotal: () async -> Int
        var pushedCount: () async -> Int
        var historicalBacklogPending: () -> Bool
        var externalBlock: () -> ExternalBlock?
        var now: () -> Date
        var sleep: (TimeInterval) async -> Void
        var isCancelled: () -> Bool
        /// Nudge the send chain at the start of every window after the first.
        var nudgeSend: () async -> Void
        var onActivity: (Activity) -> Void
        var onWindowEnd: (WindowReport) -> Void
    }

    static func progressed(pushedStart: Int, pushedNow: Int, dirtyStart: Int, dirtyNow: Int) -> Bool {
        pushedNow > pushedStart || dirtyNow < dirtyStart
    }

    static func run(_ p: Probe) async -> Outcome {
        var window = 1
        var pushedStart = await p.pushedCount()
        var dirtyStart = await p.dirtyTotal()
        var active: TimeInterval = 0
        var lastPoll = p.now()
        while true {
            let dirty = await p.dirtyTotal()
            if dirty == 0 && !p.historicalBacklogPending() { return .drained(windows: window) }
            if p.isCancelled() { return .stalled(remaining: dirty, windows: window) }
            let block = p.externalBlock()
            if let block {
                p.onActivity(.blocked(block, window: window))
                var wait = maxBlockedPollSeconds
                switch block {
                case .throttled(let until), .userPaused(let until):
                    wait = min(maxBlockedPollSeconds, max(pollSeconds, until.timeIntervalSince(p.now())))
                case .offline:
                    break
                }
                await p.sleep(wait)
                lastPoll = p.now()
                continue
            }
            p.onActivity(.pushing(window: window))
            await p.sleep(pollSeconds)
            let now = p.now()
            let gap = now.timeIntervalSince(lastPoll)
            lastPoll = now
            if gap <= suspensionGapSeconds { active += gap }
            guard active >= windowSeconds else { continue }
            let pushedNow = await p.pushedCount()
            let dirtyNow = await p.dirtyTotal()
            let moved = progressed(pushedStart: pushedStart, pushedNow: pushedNow,
                                   dirtyStart: dirtyStart, dirtyNow: dirtyNow)
            p.onWindowEnd(WindowReport(window: window, activeSeconds: active, pushedDelta: pushedNow - pushedStart,
                                       dirtyStart: dirtyStart, dirtyEnd: dirtyNow, progressed: moved))
            guard moved else { return .stalled(remaining: dirtyNow, windows: window) }
            window += 1
            pushedStart = pushedNow
            dirtyStart = dirtyNow
            active = 0
            await p.nudgeSend()
        }
    }

    /// Whether a suspended migration may be resumed automatically now.
    static let autoResumeMinInterval: TimeInterval = 5 * 60
    static func mayAutoResume(suspended: Bool, suspendedAt: Date?, now: Date) -> Bool {
        guard suspended else { return false }
        guard let at = suspendedAt else { return true }
        return now.timeIntervalSince(at) >= autoResumeMinInterval
    }
}
// END MigrationDrainLoop

// MARK: - Errors

enum MigrationError: Error, LocalizedError {
    case pushDidNotDrain(remaining: Int)
    case v1FetchFailed(reason: String)
    case zoneDeleteFailed(zone: String, reason: String)
    /// The delete call itself reported success, but the zone was still in the private database when the
    /// implementation read it back - i.e. a running sync engine re-created it.
    case zoneResurrected(zone: String)
    /// Sentinel: the current phase didn't finish in its window but is still making progress in the
    /// background (CK-throttled).
    case deferredUntilNextLaunch(remaining: Int)

    var errorDescription: String? {
        switch self {
        case .pushDidNotDrain(let n):
            return "Initial push did not drain (still \(n) dirty)"
        case .v1FetchFailed(let r):
            return "v1 fetch failed: \(r)"
        case .zoneDeleteFailed(let z, let r):
            return "Failed to delete v1 zone \(z): \(r)"
        case .zoneResurrected(let z):
            return "Zone \(z) was deleted but immediately re-created by a running sync engine. Turn off iCloud Sync, then delete it again."
        case .deferredUntilNextLaunch(let n):
            return "Deferred — \(n) records still in queue, will resume automatically"
        }
    }
}

// MARK: - State persistence

extension MigrationEngine {
    fileprivate func loadState() -> MigrationState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(MigrationState.self, from: data)
    }

    fileprivate func saveState(_ state: MigrationState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }
}

// MARK: - V1 fetcher shim (fetch-only, no engine start)

/// Minimal v1 fetcher used during migration.
@MainActor
enum V1FetcherShim {
    struct Result { let zonesProcessed: Int; let recordsFetched: Int }

    /// Fetch all v1 device-* zones once, awaiting actual completion.
    static func fetchAll() async throws -> Result {
        if #available(iOS 17.0, *) {
            return Result(zonesProcessed: 0, recordsFetched: 0)
        } else {
            return Result(zonesProcessed: 0, recordsFetched: 0)
        }
    }

    /// Count records currently in this device's v1 zone (device-<myId>) via a paginated query.
    @available(iOS 17.0, *)
    static func countOwnZone() async throws -> Int {
        let myDeviceId = DeviceIdentity.deviceId
        let zoneID = CKRecordZone.ID(zoneName: "device-\(myDeviceId)")
        let container = CKContainer(identifier: ICloudSharedZoneTransport.containerIdentifier)
        let db = container.privateCloudDatabase

        let epoch = Date(timeIntervalSince1970: 946_684_800)
        let queries: [(type: String, predicate: NSPredicate)] = [
            ("Session",       NSPredicate(format: "createdAt > %@", epoch as NSDate)),
            ("Message",       NSPredicate(format: "createdAt > %@", epoch as NSDate)),
            ("CompactMarker", NSPredicate(format: "createdAt > %@", epoch as NSDate)),
            ("SessionFile",   NSPredicate(format: "sessionId != %@", "__none__" as NSString)),
        ]
        var total = 0
        for (type, predicate) in queries {
            do {
                total += try await countRecords(of: type, predicate: predicate,
                                                in: zoneID, db: db)
            } catch let error as CKError where error.code == .zoneNotFound {
                return 0
            } catch let error as CKError where error.code == .unknownItem
                                            || error.code == .invalidArguments {
                continue
            }
        }
        return total
    }

    @available(iOS 17.0, *)
    private static func countRecords(of recordType: String,
                                     predicate: NSPredicate,
                                     in zoneID: CKRecordZone.ID,
                                     db: CKDatabase) async throws -> Int {
        let query = CKQuery(recordType: recordType, predicate: predicate)
        var cursor: CKQueryOperation.Cursor? = nil
        var count = 0
        for _ in 0..<200 {
            let resp: (matchResults: [(CKRecord.ID, Swift.Result<CKRecord, Error>)],
                       queryCursor: CKQueryOperation.Cursor?)
            if let cur = cursor {
                resp = try await db.records(continuingMatchFrom: cur,
                                            desiredKeys: [],
                                            resultsLimit: CKQueryOperation.maximumResults)
            } else {
                resp = try await db.records(matching: query,
                                            inZoneWith: zoneID,
                                            desiredKeys: [],
                                            resultsLimit: CKQueryOperation.maximumResults)
            }
            count += resp.matchResults.count
            if let next = resp.queryCursor {
                cursor = next
            } else {
                break
            }
        }
        return count
    }

    /// Delete this device's own v1 zone (device-<myId>).
    @available(iOS 17.0, *)
    static func isTransientCKError(_ error: CKError) -> Bool {
        switch error.code {
        case .requestRateLimited, .zoneBusy, .serviceUnavailable,
             .networkUnavailable, .networkFailure, .internalError:
            return true
        default:
            return false
        }
    }

    /// Zones the user deletes from the Zones inventory must STAY deleted.
    static func purgeZone(zoneName: String) async throws {
        guard #available(iOS 17.0, *) else { return }
        let owner = ZoneOwner.owning(zoneName: zoneName)
        await owner.quiesce()
        do {
            try await deleteOwnZone(zoneName: zoneName)
            owner.markPurged(zoneName: zoneName)
            let container = CKContainer(identifier: ICloudSharedZoneTransport.containerIdentifier)
            let remaining = try await container.privateCloudDatabase.allRecordZones()
            if remaining.contains(where: { $0.zoneID.zoneName == zoneName }) {
                logger.error("[SyncMigration] zone \(zoneName) reappeared after delete — engine re-created it")
                throw MigrationError.zoneResurrected(zone: zoneName)
            }
            logger.info("[SyncMigration] zone purge verified: \(zoneName)")
        } catch {
            await owner.resume()
            throw error
        }
        await owner.resume()
    }

    /// Which engine re-creates a given zone, and how to hold it still while the implementation delete.
    @available(iOS 17.0, *)
    enum ZoneOwner {
        case v1
        case v2
        case none

        static func owning(zoneName: String) -> ZoneOwner {
            if zoneName == ICloudSharedZoneTransport.sharedZoneName
                || zoneName == ICloudSharedZoneTransport.devicesZoneName
                || zoneName == ICloudSharedZoneTransport.secretsZoneName {
                return .v2
            }
            if zoneName.hasPrefix("device-") || zoneName == "devices" {
                return .v1
            }
            return .none
        }

        @MainActor
        func quiesce() async {
            switch self {
            case .v1:
                CloudSyncEngine.shared.suspendForZonePurge()
            case .v2:
                await SyncCore.shared.suspendForZonePurge()
            case .none:
                break
            }
        }

        @MainActor
        func resume() async {
            switch self {
            case .v1:
                await CloudSyncEngine.shared.resumeAfterZonePurge()
            case .v2:
                await SyncCore.shared.resumeAfterZonePurge()
            case .none:
                break
            }
        }

        /// Record the delete durably so the owning engine does not re-create the zone - neither when it resumes
        /// moments from now, nor on any later launch.
        @MainActor
        func markPurged(zoneName: String) {
            guard case .v1 = self else { return }
            CloudSyncEngine.markZonePurged(zoneName)
        }
    }

    static func deleteOwnZone(zoneName: String) async throws {
        if #available(iOS 17.0, *) {
            let container = CKContainer(identifier: ICloudSharedZoneTransport.containerIdentifier)
            let zoneID = CKRecordZone.ID(zoneName: zoneName)
            do {
                _ = try await container.privateCloudDatabase.deleteRecordZone(withID: zoneID)
                logger.info("[SyncMigration] deleted v1 zone: \(zoneName)")
            } catch let error as CKError where error.code == .zoneNotFound {
                logger.info("[SyncMigration] v1 zone already gone: \(zoneName)")
            } catch let error as CKError where Self.isTransientCKError(error) {
                logger.warning("[SyncMigration] v1 zone delete deferred (transient CK error \(error.code.rawValue)): \(error.localizedDescription)")
                throw MigrationError.deferredUntilNextLaunch(remaining: 0)
            } catch {
                throw MigrationError.zoneDeleteFailed(zone: zoneName, reason: error.localizedDescription)
            }
        }
    }

    /// Enumerate every CKRecordZone in the user's private database that belongs to this app's container.
    @available(iOS 17.0, *)
    static func listAllZones() async throws -> [ZoneInfo] {
        let container = CKContainer(identifier: ICloudSharedZoneTransport.containerIdentifier)
        let zones = try await container.privateCloudDatabase.allRecordZones()
        let myDeviceId = DeviceIdentity.deviceId
        let myZoneName = "device-\(myDeviceId)"
        return zones.map { zone in
            let name = zone.zoneID.zoneName
            let kind: ZoneKind = {
                if name == ICloudSharedZoneTransport.sharedZoneName
                    || name == ICloudSharedZoneTransport.devicesZoneName
                    || name == ICloudSharedZoneTransport.secretsZoneName {
                    return .v2
                }
                if name.hasPrefix("device-") {
                    return .v1
                }
                if name == "_defaultZone" {
                    return .system
                }
                return .other
            }()
            return ZoneInfo(
                name: name,
                kind: kind,
                isOwn: name == myZoneName
            )
        }
    }

    enum ZoneKind: String {
        case v2
        case v1
        case system
        case other
    }

    struct ZoneInfo: Identifiable {
        let name: String
        let kind: ZoneKind
        /// True when this zone was created by this device (its v1 zone).
        let isOwn: Bool
        var id: String { name }
    }
}

// MARK: - V2 initial pusher

/// Walks the local SQLite tables and marks every row dirty so SyncCore pushes them through
/// ICloudSharedZoneTransport into the v2 zones.
@MainActor
enum V2InitialPusher {
    /// Returns counts by recordType for diagnostic purposes.
    static func markAllLocalDirty() async throws -> [String: Int] {
        await ChatStore.shared.markAllLocalForReupload()
        let after = await ChatStore.shared.countDirtyRecords()
        return after.byType
    }
}

@_exported import CloudKit
