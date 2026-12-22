import Foundation
import os.log
import Network

private let logger = AppLogger(category: "SyncCore")

/// Why a record was marked dirty.
enum SyncDirtyReason: String {
    case localUpsert
    case localDelete
    case migrationInitialPush
    case resurrectCascade
    case retryAfterTransientFailure
    case other
}

/// Central dispatcher between application writes and the configured transports.
@MainActor
final class SyncCore {
    /// Longest an inbound batch waits for the chat list to stop moving, in total, before applying anyway.
    static let scrollPauseBudget: TimeInterval = 20

    /// Sleeps in quiet-interval steps while the chat list is being scrolled, up to `budget` seconds;
    /// returns what is left of the budget.
    static func waitWhileChatScrolls(budget: TimeInterval) async -> TimeInterval {
        var left = budget
        let step = ChatScrollActivity.quietInterval
        while left > 0, ChatScrollActivity.isMoving {
            try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            left -= step
        }
        if left < budget {
            logger.info("[SyncCore] inbound apply paused \(String(format: "%.1f", budget - left))s for chat scroll\(left <= 0 ? " — budget spent, applying" : "")")
        }
        return left
    }

    static let shared = SyncCore()
    private init() {}

    // MARK: - Configuration

    /// Transports SyncCore broadcasts to.
    private(set) var transports: [SyncTransport] = []

    /// First-seen dedup for the `[SyncSchema] unknownFields` log.
    private var loggedUnknownFieldKeys: Set<String> = []

    /// True after `start()` finishes successfully.
    private(set) var isRunning: Bool = false

    /// When startIfEnabled defers the network boot, this is the absolute time at which the deferred
    /// SyncCore.start is expected to fire.
    var bootDelayUntil: Date?

    /// Timestamps for the Sync status UI.
    private(set) var lastSendAt: Date?
    private(set) var lastFetchAt: Date?
    /// Cumulative counters for the current session.
    private(set) var totalSent: Int = 0
    private(set) var totalReceived: Int = 0

    // MARK: - Dynamic rate throttling

    /// True while the iCloud Sync sheet is the visible context - caller (SyncMigrationDetailView) flips
    /// this in .task / on dismiss.
    var userOnSyncSheet: Bool = false
    /// True while the app is in background.
    var isAppInBackground: Bool = false
    /// Current network type.
    enum NetworkClass { case wifi, cellular, other }
    private(set) var networkClass: NetworkClass = .wifi
    /// Whether the current network path can reach anything.
    private(set) var isNetworkSatisfied: Bool = true
    private var pathMonitor: NWPathMonitor?

    /// Effective chained-send delay seconds for the current context.
    var currentSendDelay: TimeInterval {
        let base: TimeInterval = 5
        let foregroundMultiplier: TimeInterval
        if isAppInBackground { foregroundMultiplier = 4.0 }
        else if userOnSyncSheet { foregroundMultiplier = 1.0 }
        else { foregroundMultiplier = 3.0 }
        let networkMultiplier: TimeInterval = networkClass == .cellular ? 2.0 : 1.0
        return base * foregroundMultiplier * networkMultiplier
    }
    /// Human-readable label for the current throttle multiplier.
    var throttleLabel: String {
        let f: String
        if isAppInBackground { f = "1/4× (bg)" }
        else if userOnSyncSheet { f = "1×" }
        else { f = "1/3×" }
        let n = networkClass == .cellular ? " · cellular ½" : ""
        return f + n
    }

    /// Sliding window of (timestamp, recordCount) successful save events for the recent-rate readout.
    private var sendEvents: [(Date, Int)] = []
    private static let rateWindow: TimeInterval = 60
    /// Average records/sec across the last `rateWindow` seconds.
    var recentRatePerSecond: Double {
        let cutoff = Date().addingTimeInterval(-Self.rateWindow)
        let recent = sendEvents.filter { $0.0 >= cutoff }
        guard !recent.isEmpty else { return 0 }
        let total = recent.reduce(0) { $0 + $1.1 }
        return Double(total) / Self.rateWindow
    }

    /// When CloudKit replies with `requestRateLimited` (CKError code 7, HTTP 429), this absolute time gates
    /// the next send attempt.
    private(set) var nextEarliestSendAt: Date?

    /// User-initiated pause deadline.
    private static let pauseUntilKey = "cloudSync.v2.pausedUntil"
    var pausedUntil: Date? {
        get {
            let t = UserDefaults.standard.double(forKey: Self.pauseUntilKey)
            guard t > 0 else { return nil }
            let date = Date(timeIntervalSince1970: t)
            return date > Date() ? date : nil
        }
        set {
            if let d = newValue {
                UserDefaults.standard.set(d.timeIntervalSince1970, forKey: Self.pauseUntilKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.pauseUntilKey)
            }
        }
    }
    func pause(for duration: TimeInterval) {
        pausedUntil = Date().addingTimeInterval(duration)
        logger.info("[SyncCore] paused until \(pausedUntil!) (\(Int(duration))s)")
    }
    func resume() {
        pausedUntil = nil
        logger.info("[SyncCore] resumed")
        scheduleSend(delay: 1)
    }

    /// Debounce for `scheduleSend`.
    private let defaultSendDelay: TimeInterval = 3.0

    /// Set to true while an agent loop is streaming - markDirty still records into the dirty table
    /// (crash-safe) but does not trigger a debounced send.
    private var sendDeferred: Bool = false

    // MARK: - State

    private var pendingSendTask: Task<Void, Never>?
    /// 30-min SyncDeviceV2 re-announce loop.
    private var heartbeatTask: Task<Void, Never>?
    /// The most recently started inbound apply task.
    private var inboundTail: Task<Void, Never>?
    private var inboundHandlers: [(SyncInboundBatch) -> Void] = []
    private var isSending = false

    /// recordIds the implementation just successfully pushed to a transport.
    private var recentlyPushedIds: [String: Date] = [:]
    private let echoTTL: TimeInterval = 30

    // MARK: - Lifecycle

    /// Register a transport.
    func register(_ transport: SyncTransport) {
        if let lan = transport as? LANTransport, !LANTransport.isImplemented {
            logger.warning("[SyncCore] refusing to register LANTransport (skeleton only)")
            _ = lan
            return
        }
        if transports.contains(where: { $0.name == transport.name }) {
            logger.info("[SyncCore] transport \(transport.name) already registered — skipping")
            return
        }
        transports.append(transport)
        logger.info("[SyncCore] transport registered: \(transport.name) caps=\(String(transport.capabilities.rawValue, radix: 16))")
    }

    /// Boot all registered transports.
    func start() async {
        guard !isRunning else { return }
        logger.info("[SyncCore] start STEP=enter transports=\(self.transports.count)")
        for t in transports {
            t.observe { [weak self] batch in
                Task { @MainActor [weak self] in
                    self?.processInbound(batch, from: t.name)
                }
            }
        }
        logger.info("[SyncCore] start STEP=observersHooked")
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
                guard !Task.isCancelled, self != nil, !DeviceIdentity.isProvisional else { continue }
                await ChatStore.shared.markDirty(recordType: "SyncDeviceV2", recordId: DeviceIdentity.deviceId)
                logger.info("[SyncCore] device heartbeat re-marked SyncDeviceV2 (30 min)")
            }
        }
        for t in transports {
            logger.info("[SyncCore] start STEP=startTransport begin name=\(t.name)")
            do {
                try await t.start()
                logger.info("[SyncCore] start STEP=startTransport done name=\(t.name)")
            } catch {
                logger.error("[SyncCore] transport \(t.name) start failed: \(error.localizedDescription)")
            }
        }
        isRunning = true
        logger.info("[SyncCore] start STEP=exit isRunning=true")
        startPathMonitor()
        scheduleSend(delay: 2)
    }

    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let cls: NetworkClass = path.usesInterfaceType(.cellular) ? .cellular : .wifi
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isNetworkSatisfied != satisfied {
                    self.isNetworkSatisfied = satisfied
                    logger.info("[SyncCore] network \(satisfied ? "available" : "unavailable")")
                }
                if self.networkClass != cls {
                    self.networkClass = cls
                    logger.info("[SyncCore] network class changed → \(cls)")
                }
            }
        }
        m.start(queue: DispatchQueue(label: "com.psyche.sync.pathMonitor"))
        pathMonitor = m
    }

    func stop() async {
        heartbeatTask?.cancel(); heartbeatTask = nil
        pendingSendTask?.cancel()
        pendingSendTask = nil
        for t in transports {
            await t.stop()
        }
        isRunning = false
        logger.info("[SyncCore] stopped")
    }

    // MARK: - Zone purge bracket

    /// Hold the engine still while the user deletes one of the `psyche-*` zones from the Zones inventory.
    func suspendForZonePurge() async {
        guard isRunning else { return }
        logger.info("[SyncCore] suspending for zone purge")
        await stop()
    }

    /// Restart after a zone purge. `start()` self-guards on `isRunning`, and re-creates any zone still
    /// genuinely in use.
    func resumeAfterZonePurge() async {
        guard SyncV2Bootstrap.isEnabled else { return }
        logger.info("[SyncCore] resuming after zone purge")
        await start()
    }

    // MARK: - Deferred mode

    func setSendDeferred(_ deferred: Bool) {
        let was = sendDeferred
        sendDeferred = deferred
        if was != deferred {
            logger.info("[SyncCore] sendDeferred: \(deferred)")
        }
    }

    // MARK: - markDirty

    /// Mark a single record as needing to be pushed. `model` becomes the authoritative source for the build
    /// step (the implementation extract via the type's metadata).
    func markDirty<T: Syncable>(_ model: T, reason: SyncDirtyReason = .localUpsert) async {
        let m = T.syncMetadata
        let id = m.id(of: model)
        await ChatStore.shared.markDirty(recordType: m.recordType, recordId: id)
        logger.debug("[SyncCore] markDirty: type=\(m.recordType) id=\(id.prefix(8)) reason=\(reason.rawValue)")
        if !sendDeferred {
            scheduleSend()
        }
    }

    /// Mark for delete.
    func markDeleted<T: Syncable>(_ recordType: T.Type, id: String, reason: SyncDirtyReason = .localDelete) async {
        let m = T.syncMetadata
        await ChatStore.shared.markDirty(recordType: m.recordType, recordId: id, operation: "delete")
        logger.debug("[SyncCore] markDeleted: type=\(m.recordType) id=\(id.prefix(8)) reason=\(reason.rawValue)")
        if !sendDeferred {
            scheduleSend()
        }
    }

    // MARK: - scheduleSend / sendNow

    /// Coalesce-then-send with `defaultSendDelay`.
    func scheduleSend(delay: TimeInterval? = nil) {
        let actualDelay = delay ?? defaultSendDelay
        pendingSendTask?.cancel()
        pendingSendTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(actualDelay * 1_000_000_000))
            } catch {
                return
            }
            await self?.sendNow(trigger: .scheduledDebounce)
        }
    }

    /// Immediately push everything in the dirty table, fanning out to every transport.
    func sendNow(trigger: SyncSendTrigger) async {
        guard isRunning, !transports.isEmpty else {
            logger.warning("[SyncCore] sendNow skipped — not running (isRunning=\(self.isRunning) transports=\(self.transports.count)) trigger=\(trigger.rawValue)")
            return
        }
        if let until = pausedUntil {
            let wait = until.timeIntervalSinceNow
            logger.info("[SyncCore] sendNow paused — until \(until) (\(String(format: "%.0f", wait))s remaining) trigger=\(trigger.rawValue)")
            scheduleSend(delay: max(wait + 1, 60))
            return
        }
        if let gate = nextEarliestSendAt, gate > Date() {
            let wait = gate.timeIntervalSinceNow
            logger.info("[SyncCore] sendNow deferred — throttled until \(gate) (\(String(format: "%.1f", wait))s remaining) trigger=\(trigger.rawValue)")
            scheduleSend(delay: wait + 0.5)
            return
        }
        guard !isSending else {
            logger.debug("[SyncCore] sendNow skipped — already sending")
            return
        }
        isSending = true; defer { isSending = false }

        await drainSessionFileChangesIntoDirty()

        let dirty = await ChatStore.shared.loadDirtyRecords(v2Only: true)
        guard !dirty.isEmpty else {
            logger.info("[SyncCore] sendNow: nothing dirty trigger=\(trigger.rawValue)")
            return
        }

        let registry = SyncableTypeRegistry.shared
        var batchRecords: [PortableRecord] = []
        var batchDeletes: [SyncRecordID] = []

        for row in dirty {
            guard let metadata = registry.metadata(for: row.recordType) else {
                continue
            }
            let recordId = SyncRecordID(type: row.recordType, id: row.recordId)
            if row.operation == "delete" {
                batchDeletes.append(recordId)
                _ = metadata
                if row.recordType == "Message" {
                    logger.warning("[EditSync] [SyncCore] queued delete tombstone Message id=\(row.recordId.prefix(8)) — will be sent to iCloud")
                }
                continue
            }
            if let portable = await SyncCoreHydrators.shared.buildPortable(
                recordType: row.recordType, id: row.recordId
            ) {
                batchRecords.append(portable)
            }
            else if !SyncCoreHydrators.shared.hasBuilder(recordType: row.recordType) {
                logger.warning("[SyncSchema] noBuilderForType: \(row.recordType):\(row.recordId.prefix(8)) — keeping dirty for future builder")
            } else {
                logger.info("[SyncCore] dropping stale dirty: \(row.recordType):\(row.recordId.prefix(8)) (no local row)")
                await ChatStore.shared.clearDirtyRecord(recordName: "\(row.recordType):\(row.recordId)")
            }
        }

        var sentOps: [String: String] = [:]
        for row in dirty { sentOps["\(row.recordType):\(row.recordId)"] = row.operation }

        let batch = SyncOutboundBatch(records: batchRecords, deletes: batchDeletes)
        guard !batch.records.isEmpty || !batch.deletes.isEmpty else {
            return
        }

        var typeCounts: [String: Int] = [:]
        for r in batch.records { typeCounts[r.id.type, default: 0] += 1 }
        let breakdown = typeCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        var deleteCounts: [String: Int] = [:]
        for d in batch.deletes { deleteCounts[d.type, default: 0] += 1 }
        let deleteBreakdown = deleteCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        logger.info("[SyncCore] sending batch: records=\(batch.records.count) deletes=\(batch.deletes.count) [\(breakdown)] delTypes=[\(deleteBreakdown)] trigger=\(trigger.rawValue) transports=\(self.transports.count)")
        let traceIds = batch.records.prefix(5)
            .map { "\($0.id.type):\($0.id.id.prefix(8))" }
            .joined(separator: " ")
        if !traceIds.isEmpty {
            logger.info("[iCloudTrace] outgoing batch head: \(traceIds)")
        }
        let traceDelIds = batch.deletes.prefix(5)
            .map { "\($0.type):\($0.id.prefix(8))" }
            .joined(separator: " ")
        if !traceDelIds.isEmpty {
            logger.info("[iCloudTrace] outgoing deletes head: \(traceDelIds)")
        }

        let nowStamp = Date()
        for r in batch.records {
            recentlyPushedIds[r.id.description] = nowStamp
        }
        for d in batch.deletes {
            recentlyPushedIds[d.description] = nowStamp
        }

        var retryNeeded = false
        for t in transports {
            do {
                let outcomes = try await t.send(batch, trigger: trigger)
                await applyOutcomes(outcomes, transport: t.name, sentOps: sentOps)
                if let gate = t.retryAfter, gate > Date(),
                   (nextEarliestSendAt ?? .distantPast) < gate {
                    nextEarliestSendAt = gate
                    logger.warning("[SyncCore] iCloud throttle gate set: nextEarliest=\(gate) (\(String(format: "%.1f", gate.timeIntervalSinceNow))s)")
                }
                if outcomes.contains(where: {
                    if case .transientFailure = $0 { return true }
                    if case .conflict = $0 { return true }
                    return false
                }) {
                    retryNeeded = true
                }
            } catch {
                let nse = error as NSError
                let ck = error as? CKError
                logger.error("[SyncCore] \(t.name) send threw: \(error.localizedDescription) domain=\(nse.domain) code=\(nse.code) userInfo=\(nse.userInfo)")
                if let retryAfter = ck?.retryAfterSeconds {
                    let until = Date().addingTimeInterval(retryAfter)
                    if (nextEarliestSendAt ?? .distantPast) < until {
                        nextEarliestSendAt = until
                        logger.warning("[SyncCore] iCloud throttle gate set: nextEarliest=\(until) retryAfter=\(retryAfter)s")
                    }
                }
                retryNeeded = true
            }
        }
        if retryNeeded {
            let delay: TimeInterval
            if let gate = nextEarliestSendAt, gate > Date() {
                delay = max(gate.timeIntervalSinceNow + 0.5, 10)
            } else {
                delay = 10
            }
            scheduleSend(delay: delay)
        } else {
            let after = await ChatStore.shared.countDirtyRecords()
            if after.total > 0 {
                logger.info("[SyncCore] sendNow done, dirty.total=\(after.total) remaining — chaining another send (delay=\(currentSendDelay)s, throttle=\(throttleLabel))")
                scheduleSend(delay: currentSendDelay)
            }
        }
    }

    /// Process per-record outcomes from a single transport.
    private func applyOutcomes(_ outcomes: [SyncOutcome], transport: String,
                               sentOps: [String: String] = [:]) async {
        var ok = 0, transient = 0, permanent = 0, conflict = 0
        for outcome in outcomes {
            switch outcome {
            case .success(let id):
                ok += 1
                recentlyPushedIds[id.description] = Date()
                await ChatStore.shared.clearDirtyRecord(recordName: id.description,
                                                        ifOperation: sentOps[id.description])
            case .conflict(_, let serverRecord):
                conflict += 1
                recentlyPushedIds.removeValue(forKey: serverRecord.id.description)
                processInbound(SyncInboundBatch(records: [serverRecord], deletes: [], sourceDeviceId: nil), from: transport, countAsReceived: false)
            case .transientFailure:
                transient += 1
            case .permanentFailure(let id, let reason):
                permanent += 1
                logger.error("[SyncCore] permanent failure \(id) via \(transport): \(reason)")
                await ChatStore.shared.clearDirtyRecord(recordName: id.description,
                                                        ifOperation: sentOps[id.description])
            }
        }
        logger.info("[SyncCore] \(transport) outcomes: ok=\(ok) conflict=\(conflict) transient=\(transient) permanent=\(permanent)")
        if ok > 0 || conflict > 0 {
            lastSendAt = Date()
            totalSent += ok
            let now = Date()
            if ok > 0 { sendEvents.append((now, ok)) }
            let cutoff = now.addingTimeInterval(-Self.rateWindow)
            while let first = sendEvents.first, first.0 < cutoff {
                sendEvents.removeFirst()
            }
        }
    }

    // MARK: - Inbound

    /// Apply a remote batch to local SQLite via per-type appliers registered through `SyncCoreHydrators`.
    private static let applyRank: [String: Int] = [
        "FolderV2": 0, "SessionV2": 1,
        "MessageV2": 2, "CompactMarkerV2": 2, "SessionFileV2": 2,
    ]
    static func parentsFirst(_ records: [PortableRecord]) -> [PortableRecord] {
        guard records.count > 1,
              records.contains(where: { applyRank[$0.id.type] != nil }) else { return records }
        return records.enumerated().sorted { a, b in
            let ra = applyRank[a.element.id.type] ?? 3, rb = applyRank[b.element.id.type] ?? 3
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    func processInbound(_ batch: SyncInboundBatch, from transport: String, countAsReceived: Bool = true) {
        let previous = inboundTail
        guard !batch.records.isEmpty || !batch.deletes.isEmpty else {
            guard let onApplied = batch.onApplied else { return }
            guard let previous else { onApplied(); return }
            inboundTail = Task { @MainActor in
                await previous.value
                onApplied()
            }
            return
        }
        if countAsReceived {
            lastFetchAt = Date()
            totalReceived += batch.records.count + batch.deletes.count
        }
        let registry = SyncableTypeRegistry.shared
        inboundTail = Task { @MainActor [weak self] in
            await previous?.value
            var applied = 0, skipped = 0, blocked = 0, ownEcho = 0
            let allRecords = Self.parentsFirst(batch.records)
            let allDeletes = batch.deletes
            let chunkSize = 25
            var i = 0
            let now = Date()
            if let strongSelf = self {
                let ttl = strongSelf.echoTTL
                strongSelf.recentlyPushedIds = strongSelf.recentlyPushedIds.filter { now.timeIntervalSince($0.value) < ttl }
            }
            var scrollWaitBudget = Self.scrollPauseBudget
            while i < allRecords.count {
                scrollWaitBudget = await Self.waitWhileChatScrolls(budget: scrollWaitBudget)
                let end = min(i + chunkSize, allRecords.count)
                for j in i..<end {
                    let record = allRecords[j]
                    guard let metadata = registry.metadata(for: record.id.type) else {
                        logger.info("[SyncSchema] unknownRecordType: type=\(record.id.type) source=\(transport) action=ignored")
                        skipped += 1
                        continue
                    }
                    if let minimum = record.minimumCompatibleVersion, minimum > metadata.version {
                        logger.warning("[SyncSchema] minimumCompatibleVersionBlocked: type=\(record.id.type) required=\(minimum) local=\(metadata.version)")
                        blocked += 1
                        continue
                    }
                    if let pushedAt = self?.recentlyPushedIds[record.id.description],
                       now.timeIntervalSince(pushedAt) < (self?.echoTTL ?? 30) {
                        ownEcho += 1
                        continue
                    }
                    if record.schemaVersion != metadata.version {
                        logger.info("[SyncSchema] schemaVersionMismatch: type=\(record.id.type) local=\(metadata.version) remote=\(record.schemaVersion)")
                    }
                    if !record.unknownFields.isEmpty {
                        let dedupKey = "\(record.id.type)|\(record.unknownFields.keys.sorted().joined(separator: ","))"
                        if self?.loggedUnknownFieldKeys.insert(dedupKey).inserted == true {
                            logger.debug("[SyncSchema] unknownFields (first-seen, further occurrences suppressed): type=\(record.id.type) keys=\(record.unknownFields.keys.sorted())")
                        }
                    }
                    await SyncCoreHydrators.shared.mergeRemote(record)
                    applied += 1
                }
                i = end
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if !allDeletes.isEmpty {
                scrollWaitBudget = await Self.waitWhileChatScrolls(budget: scrollWaitBudget)
            }
            for deleteId in allDeletes {
                guard registry.metadata(for: deleteId.type) != nil else {
                    skipped += 1
                    if deleteId.type == "Message" {
                        logger.warning("[EditSync] inbound delete SKIPPED — no registry metadata for type=Message id=\(deleteId.id.prefix(8))")
                    }
                    continue
                }
                if deleteId.type == "Message" {
                    logger.warning("[EditSync] applying inbound delete Message id=\(deleteId.id.prefix(8)) — calling hydrator.applyRemoteDeletion")
                }
                await SyncCoreHydrators.shared.applyRemoteDeletion(deleteId)
                applied += 1
            }
            logger.info("[SyncCore] inbound from \(transport): applied=\(applied) skipped=\(skipped) blocked=\(blocked) ownEcho=\(ownEcho)")
            if applied > 0 {
                NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
            }
            batch.onApplied?()
            _ = self
        }
    }

    // MARK: - Diagnostics

    /// Snapshot of dirty queue state (v2 path), surfaced via `debug.sync.dirtyByType`.
    func dirtySummary() async -> (total: Int, byType: [String: Int]) {
        await ChatStore.shared.countDirtyRecords()
    }

    // MARK: - Fetch (active)

    /// Trigger an incremental fetch on every transport that supports `.deltaFetch`.
    func fetchNow(trigger: SyncFetchTrigger) async {
        guard isRunning else { return }
        for t in transports where t.capabilities.contains(.deltaFetch) {
            do {
                let batch = try await t.fetchChanges(trigger: trigger)
                if !batch.records.isEmpty || !batch.deletes.isEmpty {
                    processInbound(batch, from: t.name)
                }
            } catch {
                logger.error("[SyncCore] \(t.name) fetchChanges threw: \(error.localizedDescription)")
            }
        }
    }

    /// Full-fetch every transport.
    func fullFetchAndReconcile(trigger: SyncFetchTrigger) async {
        guard isRunning else { return }
        for t in transports {
            do {
                let batch = try await t.fullFetch(trigger: trigger)
                processInbound(batch, from: t.name)
                logger.info("[SyncCore] fullFetch via \(t.name): records=\(batch.records.count) deletes=\(batch.deletes.count) (reconcile skipped — see C2 in audit)")
            } catch {
                logger.error("[SyncCore] \(t.name) fullFetch threw: \(error.localizedDescription)")
            }
        }
    }

    /// Per-session force pull - locates the iCloud transport and asks it to CKQuery the session's
    /// Session/Message/CompactMarker records.
    @available(iOS 17.0, *)
    func fetchSessionPortables(sessionId: String) async -> ([PortableRecord], Error?) {
        logger.warning("[ForcePull] SyncCore.fetchSessionPortables sid=\(sessionId.prefix(8)) isRunning=\(self.isRunning) transports=\(self.transports.count)")
        for t in transports {
            logger.warning("[ForcePull] inspecting transport name=\(t.name)")
            if let iCloud = t as? ICloudSharedZoneTransport {
                do {
                    let portables = try await iCloud.fetchSessionPortables(sessionId: sessionId)
                    logger.warning("[ForcePull] fetchSessionPortables sid=\(sessionId.prefix(8)) records=\(portables.count)")
                    return (portables, nil)
                } catch {
                    logger.error("[ForcePull] fetchSessionPortables threw: \(error.localizedDescription)")
                    return ([], error)
                }
            }
        }
        logger.warning("[ForcePull] no ICloudSharedZoneTransport found in transports list — returning empty")
        return ([], nil)
    }

    /// Apply a pre-fetched portable batch through the standard inbound path (hydrators land them in
    /// SQLite).
    func applyPortables(_ portables: [PortableRecord], transportName: String) async {
        guard !portables.isEmpty else { return }
        let chunk = 50
        var i = 0
        while i < portables.count {
            let end = min(i + chunk, portables.count)
            let slice = Array(portables[i..<end])
            await MainActor.run {
                for r in slice { self.recentlyPushedIds.removeValue(forKey: r.id.description) }
                self.processInbound(SyncInboundBatch(records: slice, deletes: [], sourceDeviceId: nil), from: transportName)
            }
            i = end
        }
    }

    // MARK: - SessionFile change tracker drain

    /// Drain pending file changes from `SessionFileChangeTracker`.
    private func drainSessionFileChangesIntoDirty() async {
        let baseURL = await ChatStore.shared.psycheBaseURL
        let snapshot = await SessionFileChangeTracker.shared.drainAllWithMtimeFilter(
            psycheBaseURL: baseURL)
        guard !snapshot.isEmpty else { return }

        var totalUpsert = 0, totalDelete = 0
        var sampleRecordId: String? = nil
        for (sid, files) in snapshot {
            for (rel, change) in files {
                let recordId = "\(sid):\(rel)"
                if sampleRecordId == nil { sampleRecordId = recordId }
                switch change.op {
                case .upsert:
                    totalUpsert += 1
                    await ChatStore.shared.markDirty(
                        recordType: "SessionFile",
                        recordId: recordId,
                        operation: "upsert",
                        priority: 0
                    )
                case .delete:
                    totalDelete += 1
                    await ChatStore.shared.markDirty(
                        recordType: "SessionFile",
                        recordId: recordId,
                        operation: "delete",
                        priority: 0
                    )
                }
            }
        }
        let totalFiles = totalUpsert + totalDelete
        let sampleStr = sampleRecordId.map { String($0.prefix(80)) } ?? "?"
        logger.info("[SyncCore] file-tracker → markDirty: sessions=\(snapshot.count) files=\(totalFiles) (upsert=\(totalUpsert) delete=\(totalDelete)) sample=\(sampleStr) — these will be pushed in this cycle")
    }
}
