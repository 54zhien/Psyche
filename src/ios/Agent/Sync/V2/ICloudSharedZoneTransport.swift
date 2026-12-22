import Foundation
import CloudKit

private let logger = AppLogger(category: "SyncTransport")

/// CloudKit transport for v2.
@available(iOS 17.0, *)
@MainActor
final class ICloudSharedZoneTransport: NSObject, @preconcurrency SyncTransport {

    // MARK: - SyncTransport conformance

    let name = "iCloud"
    let capabilities: TransportCapabilities = [.deltaFetch, .assets, .persistence, .conflictDetect]

    var observeHandler: ((SyncInboundBatch) -> Void)?

    // MARK: - Configuration

    static let containerIdentifier = "iCloud.com.imzhien.psyche"

    /// Fixed zone names.
    nonisolated static let sharedZoneName  = "psyche-shared"
    nonisolated static let devicesZoneName = "psyche-devices"
    nonisolated static let secretsZoneName = "psyche-secrets"

    /// recordType → zone name.
    private static let zoneByRecordType: [String: String] = [
        "SessionV2":          sharedZoneName,
        "MessageV2":          sharedZoneName,
        "CompactMarkerV2":    sharedZoneName,
        "SessionFileV2":      sharedZoneName,
        "FolderV2":           sharedZoneName,
        "SkillV2":            sharedZoneName,
        "SyncDeviceV2":       devicesZoneName,
        "ProviderConfigV2":   secretsZoneName,
        "EnvVarV2":           secretsZoneName,
        "EnvVarItem":         secretsZoneName,
        "EnvVarStateItem":    secretsZoneName,
        "SoulV2":             sharedZoneName,
        "MemoryGlobalV2":     sharedZoneName,
        "MemoryDailyV2":      sharedZoneName,
        "ProviderInstanceV3":   secretsZoneName,
        "ProviderModelEntryV3": secretsZoneName,
        "ProviderModelGroupV3": secretsZoneName,
        "ProviderThinkingRuleV3": secretsZoneName,
        "SubAgentV3":           secretsZoneName,
        "MCPServerItem":        secretsZoneName,
    ]

    /// Asset threshold - payloads larger than this are written as a CKAsset; smaller ones as inline
    /// CKRecordValue strings.
    static let assetInlineThreshold = 750_000

    // MARK: - State

    private let container: CKContainer
    var syncEngine: CKSyncEngine?
    var stateSerialization: CKSyncEngine.State.Serialization?
    let stateURL: URL

    /// In-memory etag cache.
    nonisolated private static let serverRecordCacheCap = 5000
    var serverRecordCache: [CKRecord.ID: CKRecord] = [:] {
        didSet {
            guard serverRecordCache.count > Self.serverRecordCacheCap else { return }
            let evictCount = serverRecordCache.count / 5
            for key in serverRecordCache.keys.prefix(evictCount) {
                serverRecordCache.removeValue(forKey: key)
            }
        }
    }
    private var etagCacheURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat/cloud-sync-v2/etag-cache.plist")
    }
    /// Set to true whenever serverRecordCache mutates; cleared after flush.
    var etagCacheDirty: Bool = false

    /// Pending records to upload, accumulated by SyncCore's send() call and consumed by the engine's
    /// nextRecordZoneChangeBatch delegate.
    var pendingRecords: [CKRecord] = []
    var pendingDeletes: [CKRecord.ID] = []

    /// Record names for which the implementation've already attempted the `.unknownItem` etag-clear +
    /// re-create recovery once.
    var unknownItemRecreateAttempted: Set<String> = []

    /// Continuations resolving back to send()'s caller, keyed by recordName so the implementation can fan
    /// outcomes back to the SyncOutcome list.
    var pendingOutcomes: [String: SyncOutcome] = [:]
    private var sendCompletion: CheckedContinuation<[SyncOutcome], Error>?

    /// Set during fullFetch / fetchChanges so the inbound delegate can accumulate records into a single
    /// batch the caller awaits.
    var fetchAccumulator: (records: [PortableRecord], deletes: [SyncRecordID])?
    /// True while the poll tail's bare `engine.fetchChanges()` is in flight.
    var pollTailEngineFetchInFlight = false
    private var fetchCompletion: CheckedContinuation<SyncInboundBatch, Error>?

    /// V1 record IDs corresponding to V2 records that have been confirmed saved on the server.
    var pendingV1Deletions: [CKRecord.ID] = []
    static let v1DeleteBatchSize = 100
    /// Hard cap on the resident v1-deletion queue.
    static let pendingV1DeletionsCap = 500
    var v1DeletionsDroppedOverCap = 0
    /// Counters mirrored to UserDefaults for the migration progress UI.
    static let v1DeletedKey = "cloudSync.v2.v1RecordsDeleted"

    /// Runtime-only dedup set for the diagnostic "firstSeen vs repeats" split in
    /// handleSentRecordZoneChanges.
    nonisolated(unsafe) static var observedSavedRecordIDs: Set<String> = []
    /// [OwnEchoSkip transport-level] recordName → timestamp of our last successful save.
    var recentlyPushedRecordNames: [String: Date] = [:]
    let recentlyPushedTTL: TimeInterval = 30
    static let v1DeletePendingKey = "cloudSync.v2.v1RecordsDeletePending"
    /// In-flight guard so concurrent saves do not fire overlapping delete ops.
    var v1DeleteInFlight: Bool = false
    /// Consecutive failures in the v1-delete pipeline; pauses retries when it hits the cap so a chronic
    /// failure does not spam the log forever.
    var v1DeleteConsecutiveFailures: Int = 0
    static let v1DeleteFailureCap: Int = 5
    /// Recent-window fast-path fetch (CKQueryOperation) - runs in parallel with CKSyncEngine's token-driven
    /// fetch so newly-typed peer messages do not have to wait their turn behind a multi-day migration
    /// backlog.
    static let recentFetchLastKey = "cloudSync.v2.recentFetchLastAt"
    /// In-flight guard.
    private var recentFetchInFlight: Bool = false
    /// Repeating timer that re-runs fetchRecentV2 every recentFetchInterval seconds while the engine is up.
    private var recentFetchTimer: DispatchSourceTimer?
    private static let recentFetchInterval: TimeInterval = 120
    private static let recentFetchWindow: TimeInterval = 24 * 60 * 60
    /// Max 200-row pages an incremental (non-full-history) fetchRecentV2 query follows per type: 5000 rows.
    static let incrementalPageCap = 25

    private static let fullHistoryConfigTypes: Set<String> = [
        "ProviderInstanceV3", "ProviderModelEntryV3", "ProviderModelGroupV3",
        "ProviderThinkingRuleV3", "SubAgentV3",
        "ProviderConfigV2", "MCPServerItem", "EnvVarItem", "EnvVarStateItem",
        "FolderV2",
    ]
    /// Per-type "the implementation have completed at least one full-history pull AND the consumer was
    /// ready to apply it" flag.
    private static func configTypeAnchoredKey(_ type: String) -> String {
        "cloudSync.v2.configAnchored.\(type)"
    }
    /// Count fetched by the LAST clean full-history pull of an un-anchored type.
    private static func configTypeAnchorPendingCountKey(_ type: String) -> String {
        "cloudSync.v2.configAnchorPendingCount.\(type)"
    }

    /// Forget the provider types' "history fully pulled" anchors (and any pending confirmation counts) so
    /// the next fetchRecentV2 re-pulls their FULL history.
    static func resetProviderConfigAnchors() {
        let types = ["ProviderInstanceV3", "ProviderModelEntryV3",
                     "ProviderModelGroupV3", "ProviderThinkingRuleV3",
                     "SubAgentV3", "ProviderConfigV2"]
        for t in types {
            UserDefaults.standard.removeObject(forKey: configTypeAnchoredKey(t))
            UserDefaults.standard.removeObject(forKey: configTypeAnchorPendingCountKey(t))
        }
        logger.info("[iCloudTrace] provider config anchors reset — next fetchRecentV2 pulls full history for \(types.count) types")
    }
    /// Consecutive fetchRecentV2 runs that hit at least one CKQuery error.
    private var consecutiveFetchFailures: Int = 0
    /// Backoff schedule (seconds) indexed by failure count, capped at the last entry. ~2min → 5min → 10min
    /// → 20min → 30min ceiling.

    /// The 255 limit is measured in BYTES, so the check counts UTF-8 bytes rather than Swift `Characters`.
    static func isValidCKRecordName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 255 else { return false }
        if name.hasPrefix("_") { return false }
        if name.hasSuffix(":") { return false }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        return true
    }

    /// Render a possibly-dirty recordName safely for logs: caps length and escapes control / non-printable
    /// / non-ASCII bytes so the implementation can grep the offender on next repro without spraying user
    /// data into logs.
    static func escapeForLog(_ s: String) -> String {
        let capped = s.count > 64 ? String(s.prefix(64)) + "…" : s
        var out = "\""
        for scalar in capped.unicodeScalars {
            let v = scalar.value
            if v >= 0x20 && v < 0x7F && v != 0x22 && v != 0x5C {
                out.append(Character(scalar))
            } else {
                out.append(String(format: "\\u%04X", v))
            }
        }
        out.append("\"")
        return out
    }

    /// IDs the server has rejected with .unknownItem (already deleted) so the implementation do not
    /// re-queue them indefinitely.
    var v1DeleteDropped: Set<String> = []

    /// Most recent CloudKit-issued throttle deadline.
    var retryAfter: Date?

    // MARK: - Init

    override init() {
        self.container = CKContainer(identifier: Self.containerIdentifier)
        let dir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat/cloud-sync-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state-v2.bin")
        super.init()
        if let data = try? Data(contentsOf: stateURL) {
            self.stateSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }
    }

    /// Load persisted etag cache from disk so a fresh launch already knows what's on cloud.
    private func loadEtagCache() {
        Task.detached(priority: .utility) { [weak self, url = self.etagCacheURL] in
            let (loaded, poisoned, skippedCap, byType) = Self.decodeEtagCache(from: url)
            await MainActor.run {
                guard let self else { return }
                self.applyLoadedEtagCache(
                    loaded: loaded,
                    poisoned: poisoned,
                    skippedCap: skippedCap,
                    byType: byType
                )
            }
        }
    }

    /// Pure decode, runs on a background queue.
    nonisolated private static func decodeEtagCache(from url: URL)
        -> (loaded: [CKRecord.ID: CKRecord], poisoned: Int, skippedCap: Int, byType: [String: Int])
    {
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Data] else {
            return ([:], 0, 0, [:])
        }
        var loaded: [CKRecord.ID: CKRecord] = [:]
        var poisoned = 0
        var skippedCap = 0
        var byType: [String: Int] = [:]
        autoreleasepool {
            for (recordName, systemFieldsData) in dict {
                if loaded.count >= Self.serverRecordCacheCap {
                    skippedCap += 1
                    continue
                }
                guard let coder = try? NSKeyedUnarchiver(forReadingFrom: systemFieldsData) else { continue }
                coder.requiresSecureCoding = true
                if let record = CKRecord(coder: coder) {
                    coder.finishDecoding()
                    let keys = record.allKeys()
                    if keys.contains("_schemaVersion") || keys.contains("_minimumCompatibleVersion") {
                        poisoned += 1
                        continue
                    }
                    loaded[record.recordID] = record
                    let rtype = record.recordID.recordName.split(separator: ":").first.map(String.init) ?? "?"
                    byType[rtype, default: 0] += 1
                } else {
                    coder.finishDecoding()
                }
                _ = recordName
            }
        }
        return (loaded, poisoned, skippedCap, byType)
    }

    /// Merge the background-loaded etag cache into the live serverRecordCache on the main actor.
    @MainActor
    private func applyLoadedEtagCache(
        loaded: [CKRecord.ID: CKRecord],
        poisoned: Int,
        skippedCap: Int,
        byType: [String: Int]
    ) {
        var added = 0
        var skippedExisting = 0
        for (id, record) in loaded {
            if serverRecordCache[id] == nil {
                serverRecordCache[id] = record
                added += 1
            } else {
                skippedExisting += 1
            }
        }
        if added > 0 || poisoned > 0 || skippedCap > 0 {
            let breakdown = byType.sorted { $0.value > $1.value }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
            logger.info("[SyncTransport] etag cache: loaded \(added) entries (skipped \(poisoned) poisoned, \(skippedCap) over cap=\(Self.serverRecordCacheCap), skipped \(skippedExisting) already-fresh) byType=[\(breakdown)] (background)")
            if poisoned > 0 || skippedCap > 0 { etagCacheDirty = true }
        }
    }

    /// Background queue used by flushEtagCacheIfDirty so the per-record NSKeyedArchive + plist
    /// serialization (can be 5 - 10MB at scale) does not block the main thread between sends.
    nonisolated(unsafe) private static let etagFlushQueue = DispatchQueue(label: "com.psyche.sync.etagFlush", qos: .utility)
    private var etagFlushScheduled: Bool = false
    private static let etagFlushDebounce: TimeInterval = 2.0

    /// Flush dirty etag cache to disk.
    private func flushEtagCacheIfDirty() {
        guard etagCacheDirty else { return }
        guard !etagFlushScheduled else { return }
        etagFlushScheduled = true
        let snapshot = serverRecordCache
        let url = etagCacheURL
        etagCacheDirty = false
        Task.detached { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.etagFlushDebounce * 1_000_000_000))
            await MainActor.run { self?.etagFlushScheduled = false }
            Self.etagFlushQueue.async {
                var dict: [String: Data] = [:]
                for (rid, record) in snapshot {
                    let encoder = NSKeyedArchiver(requiringSecureCoding: true)
                    record.encodeSystemFields(with: encoder)
                    encoder.finishEncoding()
                    dict[rid.recordName] = encoder.encodedData
                }
                guard let plist = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) else { return }
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? plist.write(to: url, options: .atomic)
                logger.info("[SyncTransport] etag cache: flushed \(dict.count) entries (\(plist.count) bytes) [bg]")
            }
        }
    }

    func start() async throws {
        guard syncEngine == nil else { return }
        logger.info("[SyncTransport] start STEP=enter")
        loadEtagCache()
        logger.info("[SyncTransport] start STEP=etagLoadDispatched cacheCount=\(self.serverRecordCache.count) (background decode in flight)")
        let config: CKSyncEngine.Configuration
        if let s = stateSerialization {
            config = CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: s, delegate: self)
        } else {
            config = CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: nil, delegate: self)
        }
        logger.info("[SyncTransport] start STEP=configBuilt hasState=\(self.stateSerialization != nil)")
        let engine = CKSyncEngine(config)
        self.syncEngine = engine
        logger.info("[SyncTransport] start STEP=engineCreated")
        engine.state.add(pendingDatabaseChanges: [
            .saveZone(CKRecordZone(zoneID: CKRecordZone.ID(zoneName: Self.sharedZoneName))),
            .saveZone(CKRecordZone(zoneID: CKRecordZone.ID(zoneName: Self.devicesZoneName))),
            .saveZone(CKRecordZone(zoneID: CKRecordZone.ID(zoneName: Self.secretsZoneName))),
        ])
        logger.info("[SyncTransport] start STEP=zonesQueued")
        logger.info("[SyncTransport] start STEP=ensureZonesExist begin")
        await ensureZonesExist()
        logger.info("[SyncTransport] start STEP=ensureZonesExist done")
        logger.info("[SyncTransport] start STEP=initialSendChanges begin")
        do {
            try await engine.sendChanges()
            logger.info("[SyncTransport] start STEP=initialSendChanges done")
        } catch {
            let nse = error as NSError
            logger.warning("[SyncTransport] start STEP=initialSendChanges error code=\(nse.code) desc=\(error.localizedDescription)")
        }
        logger.info("[SyncTransport] start STEP=exit")
        scheduleRecentFetchTimer()
        Task { await fetchRecentV2() }
    }

    private func scheduleRecentFetchTimer() {
        recentFetchTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.psyche.sync.recentFetch", qos: .utility))
        t.schedule(deadline: .now() + Self.recentFetchInterval, repeating: Self.recentFetchInterval)
        t.setEventHandler { [weak self] in
            logger.info("[iCloudTrace] recentFetchTimer fired")
            Task { @MainActor [weak self] in
                await self?.fetchRecentV2()
            }
        }
        t.resume()
        recentFetchTimer = t
        logger.info("[iCloudTrace] recentFetchTimer scheduled interval=\(Int(Self.recentFetchInterval))s")
    }

    /// Periodic active fetch: ask CKSyncEngine to pull whatever changes the server has accumulated since
    /// our last token.
    @MainActor
    private func fetchRecentV2() async {
        logger.info("[iCloudTrace] fetchRecentV2 entering")
        guard !recentFetchInFlight else {
            logger.info("[iCloudTrace] fetchRecentV2 skip — already in flight")
            return
        }
        if let gate = retryAfter, gate > Date() {
            logger.info("[iCloudTrace] fetchRecentV2 skip — throttled until \(gate)")
            return
        }
        recentFetchInFlight = true
        defer { recentFetchInFlight = false }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            await MainActor.run {
                guard let self = self else { return }
                if self.recentFetchInFlight {
                    self.recentFetchInFlight = false
                    logger.warning("[iCloudTrace] fetchRecentV2 watchdog cleared in-flight after 90s")
                }
            }
        }
        let now = Date()
        let defaultCutoff: Date
        if let lastTs = UserDefaults.standard.object(forKey: Self.recentFetchLastKey) as? Double, lastTs > 0 {
            defaultCutoff = max(Date(timeIntervalSince1970: lastTs - 300), now.addingTimeInterval(-Self.recentFetchWindow))
        } else {
            defaultCutoff = now.addingTimeInterval(-Self.recentFetchWindow)
        }
        func cutoffFor(_ type: String) -> Date {
            if Self.fullHistoryConfigTypes.contains(type) {
                if !UserDefaults.standard.bool(forKey: Self.configTypeAnchoredKey(type)) {
                    return .distantPast
                }
                return min(defaultCutoff, now.addingTimeInterval(-7 * 24 * 3600))
            }
            return defaultCutoff
        }
        let typesAndKeys: [(String, String)] = [
            ("SessionV2", "updatedAt"),
            ("MessageV2", "createdAt"),
            ("CompactMarkerV2", "createdAt"),
            ("SessionFileV2", "updatedAt"),
            ("FolderV2", "updatedAt"),
            ("SkillV2", "updatedAt"),
            ("ProviderConfigV2", "updatedAt"),
            ("ProviderInstanceV3", "updatedAt"),
            ("ProviderModelEntryV3", "updatedAt"),
            ("ProviderModelGroupV3", "updatedAt"),
            ("ProviderThinkingRuleV3", "updatedAt"),
            ("SubAgentV3", "updatedAt"),
            ("MCPServerItem", "updatedAt"),
            ("EnvVarItem", "updatedAt"),
            ("EnvVarStateItem", "updatedAt"),  // [T-envvar-disable]
            ("SoulV2", "updatedAt"),
            ("MemoryGlobalV2", "updatedAt"),
            ("MemoryDailyV2", "updatedAt"),
        ]
        var totalFetched = 0
        var byType: [String: Int] = [:]
        var portables: [PortableRecord] = []
        var fetchHadError = false
        var typesWithError: Set<String> = []
        let registry = SyncableTypeRegistry.shared
        for (type, dateKey) in typesAndKeys {
            let zoneName = Self.zoneByRecordType[type] ?? Self.sharedZoneName
            let zoneID = CKRecordZone.ID(zoneName: zoneName)
            let cutoff = cutoffFor(type)
            logger.info("[iCloudTrace] fetchRecentV2 querying type=\(type) zone=\(zoneName) fullHistory=\(cutoff == .distantPast)")
            let predicate = NSPredicate(format: "\(dateKey) > %@", cutoff as NSDate)
            let query = CKQuery(recordType: type, predicate: predicate)
            query.sortDescriptors = [NSSortDescriptor(key: dateKey, ascending: false)]
            let db = container.privateCloudDatabase
            let paginate = (cutoff == .distantPast)
            let pageCap = paginate ? Int.max : Self.incrementalPageCap
            let outcome: Result<(rows: [(CKRecord, PortableRecord?)], truncated: Bool), Error>
            outcome = await Task.detached(priority: .utility) { [self] () -> Result<(rows: [(CKRecord, PortableRecord?)], truncated: Bool), Error> in
                do {
                    var rows: [(CKRecord, PortableRecord?)] = []
                    var result = try await db.records(
                        matching: query,
                        inZoneWith: zoneID,
                        desiredKeys: nil,
                        resultsLimit: 200
                    )
                    var pages = 1
                    while true {
                        for (_, recResult) in result.matchResults {
                            if case .success(let rec) = recResult {
                                let p = self.toPortable(rec, registry: registry)
                                rows.append((rec, p))
                            }
                        }
                        guard let cursor = result.queryCursor else { break }
                        guard pages < pageCap else { return .success((rows: rows, truncated: true)) }
                        result = try await db.records(continuingMatchFrom: cursor, desiredKeys: nil, resultsLimit: 200)
                        pages += 1
                    }
                    return .success((rows: rows, truncated: false))
                } catch {
                    return .failure(error)
                }
            }.value
            switch outcome {
            case .success(let page):
                let rows = page.rows
                if page.truncated {
                    logger.warning("[iCloudTrace] fetchRecentV2 type=\(type) hit the \(Self.incrementalPageCap)-page cap (\(rows.count) rows) — older rows in this window are left to the token fetch")
                }
                for (rec, p) in rows {
                    totalFetched += 1
                    byType[type, default: 0] += 1
                    serverRecordCache[rec.recordID] = rec
                    etagCacheDirty = true
                    if let p { portables.append(p) }
                }
                break
            case .failure(let error):
                let nse = error as NSError
                let ck = error as? CKError
                if ck?.code == .unknownItem {
                    logger.info("[iCloudTrace] fetchRecentV2 type=\(type) not in schema yet (no record of this type has ever been saved) — treating as empty")
                    continue
                }
                logger.warning("[iCloudTrace] fetchRecentV2 type=\(type) field=\(dateKey) failed: code=\(nse.code) ck=\(ck?.code.rawValue ?? -1) desc=\(error.localizedDescription)")
                fetchHadError = true
                typesWithError.insert(type)
                if let after = ck?.retryAfterSeconds {
                    let until = Date().addingTimeInterval(after)
                    if (self.retryAfter ?? .distantPast) < until {
                        self.retryAfter = until
                    }
                }
                continue
            }
        }
        let fetchStampForCursor = Date().timeIntervalSince1970
        let providerDBReady = ProviderConfigStore.shared.db != nil
        let providerGatedTypes: Set<String> = [
            "ProviderInstanceV3", "ProviderModelEntryV3", "ProviderModelGroupV3", "ProviderConfigV2",
            "ProviderThinkingRuleV3",
        ]
        for type in Self.fullHistoryConfigTypes
        where !UserDefaults.standard.bool(forKey: Self.configTypeAnchoredKey(type)) {
            if typesWithError.contains(type) {
                logger.info("[iCloudTrace] fetchRecentV2 NOT anchoring \(type) — this type's pull errored, will re-pull next run")
                continue
            }
            if providerGatedTypes.contains(type) && !providerDBReady {
                logger.info("[iCloudTrace] fetchRecentV2 NOT anchoring \(type) — provider DB not open yet, will re-pull full history next run")
                continue
            }
            let fetchedThisRun = byType[type] ?? 0
            let pendingKey = Self.configTypeAnchorPendingCountKey(type)
            if let prev = UserDefaults.standard.object(forKey: pendingKey) as? Int,
               prev == fetchedThisRun {
                UserDefaults.standard.set(true, forKey: Self.configTypeAnchoredKey(type))
                UserDefaults.standard.removeObject(forKey: pendingKey)
                logger.info("[iCloudTrace] fetchRecentV2 anchored config type \(type) (confirmed: two full-history pulls both fetched=\(fetchedThisRun))")
            } else {
                UserDefaults.standard.set(fetchedThisRun, forKey: pendingKey)
                logger.info("[iCloudTrace] fetchRecentV2 NOT anchoring \(type) yet — first clean full-history pull fetched=\(fetchedThisRun), awaiting a confirming run")
            }
        }
        let breakdown = byType.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        logger.info("[iCloudTrace] fetchRecentV2 ok total=\(totalFetched) byType=[\(breakdown)] window=\(Int(Self.recentFetchWindow))s")
        if !portables.isEmpty, let h = observeHandler {
            let commitAllowed = !fetchHadError
            let chunk = 50
            var i = 0
            while i < portables.count {
                let end = min(i + chunk, portables.count)
                let isLast = end >= portables.count
                let stamp = fetchStampForCursor
                h(SyncInboundBatch(records: Array(portables[i..<end]), deletes: [], sourceDeviceId: nil,
                                   onApplied: (isLast && commitAllowed) ? { [weak self] in self?.commitRecentFetchCursor(stamp) } : nil))
                i = end
            }
            if !commitAllowed {
                logger.info("[iCloudTrace] fetchRecentV2 cursor NOT advanced — a per-type query failed this run; will re-pull from the previous cursor")
            }
        } else if !fetchHadError {
            commitRecentFetchCursor(fetchStampForCursor)
        }
        if let engine = syncEngine {
            pollTailEngineFetchInFlight = true
            defer { pollTailEngineFetchInFlight = false }
            do {
                try await engine.fetchChanges()
                logger.info("[iCloudTrace] fetchRecentV2 token-fetch ok")
            } catch {
                let nse = error as NSError
                let ck = error as? CKError
                logger.warning("[iCloudTrace] fetchRecentV2 engine.fetchChanges failed: code=\(nse.code) ck=\(ck?.code.rawValue ?? -1) desc=\(error.localizedDescription)")
                fetchHadError = true
                if let after = ck?.retryAfterSeconds {
                    let until = Date().addingTimeInterval(after)
                    if (self.retryAfter ?? .distantPast) < until {
                        self.retryAfter = until
                    }
                }
            }
        }
        if fetchHadError {
            consecutiveFetchFailures += 1
            logger.warning("[iCloudTrace] fetchRecentV2 had errors this run (streak=\(consecutiveFetchFailures)); next attempt on the regular cadence" + (retryAfter.map { " or after server retryAfter \($0)" } ?? ""))
        } else if consecutiveFetchFailures > 0 {
            logger.info("[iCloudTrace] fetchRecentV2 recovered — clearing failure streak (was \(consecutiveFetchFailures))")
            consecutiveFetchFailures = 0
        }
    }

    /// Per-session CKQuery returning portables WITHOUT applying them.
    func fetchSessionPortables(sessionId: String) async throws -> [PortableRecord] {
        let zoneID = CKRecordZone.ID(zoneName: Self.sharedZoneName)
        let registry = SyncableTypeRegistry.shared
        var portables: [PortableRecord] = []
        var byType: [String: Int] = [:]
        let typesAndPredicate: [(String, NSPredicate)] = [
            ("SessionV2", NSPredicate(format: "sessionId == %@", sessionId)),
            ("MessageV2", NSPredicate(format: "sessionId == %@", sessionId)),
            ("CompactMarkerV2", NSPredicate(format: "sessionId == %@", sessionId)),
        ]
        for (type, predicate) in typesAndPredicate {
            logger.info("[iCloudTrace] fetchSessionPortables querying type=\(type) sid=\(sessionId.prefix(8))")
            let query = CKQuery(recordType: type, predicate: predicate)
            do {
                var result = try await container.privateCloudDatabase.records(
                    matching: query,
                    inZoneWith: zoneID,
                    desiredKeys: nil,
                    resultsLimit: CKQueryOperation.maximumResults
                )
                while true {
                    for (_, recResult) in result.matchResults {
                        if case .success(let rec) = recResult {
                            byType[type, default: 0] += 1
                            serverRecordCache[rec.recordID] = rec
                            etagCacheDirty = true
                            if let portable = toPortable(rec, registry: registry) {
                                portables.append(portable)
                            }
                        }
                    }
                    guard let cursor = result.queryCursor else { break }
                    result = try await container.privateCloudDatabase.records(
                        continuingMatchFrom: cursor,
                        desiredKeys: nil,
                        resultsLimit: CKQueryOperation.maximumResults
                    )
                }
                logger.info("[iCloudTrace] fetchSessionPortables type=\(type) count=\(byType[type] ?? 0)")
            } catch {
                let nse = error as NSError
                let ck = error as? CKError
                logger.warning("[iCloudTrace] fetchSessionPortables type=\(type) failed: code=\(nse.code) ck=\(ck?.code.rawValue ?? -1) desc=\(error.localizedDescription)")
                throw error
            }
        }
        return portables
    }

    /// Direct CKDatabase zone-create that completes only when the server has actually committed the zone.
    private func ensureZonesExist() async {
        logger.info("[SyncTransport] ensureZonesExist: starting modifyRecordZones")
        let zones = [Self.sharedZoneName, Self.devicesZoneName, Self.secretsZoneName]
            .map { CKRecordZone(zoneID: CKRecordZone.ID(zoneName: $0)) }
        do {
            let result = try await container.privateCloudDatabase.modifyRecordZones(
                saving: zones,
                deleting: []
            )
            logger.info("[SyncTransport] ensureZonesExist: modifyRecordZones returned, parsing results")
            var saved: [String] = []
            var failed: [(String, Error)] = []
            for (id, r) in result.saveResults {
                switch r {
                case .success:           saved.append(id.zoneName)
                case .failure(let e):    failed.append((id.zoneName, e))
                }
            }
            logger.info("[SyncTransport] ensureZonesExist: saved=\(saved) failed=\(failed.map{ $0.0 })")
            for (zone, err) in failed {
                let nse = err as NSError
                logger.warning("[SyncTransport] ensureZonesExist zone=\(zone) error code=\(nse.code) desc=\(err.localizedDescription)")
            }
        } catch {
            let nse = error as NSError
            let ck = error as? CKError
            logger.warning("[SyncTransport] ensureZonesExist threw: code=\(nse.code) ckCode=\(ck?.code.rawValue ?? -1) desc=\(error.localizedDescription) userInfoKeys=\(Array(nse.userInfo.keys))")
        }
    }

    func stop() async {
        syncEngine = nil
        recentFetchTimer?.cancel()
        recentFetchTimer = nil
    }

    func observe(handler: @escaping (SyncInboundBatch) -> Void) {
        self.observeHandler = handler
    }

    // MARK: - send

    func send(_ batch: SyncOutboundBatch, trigger: SyncSendTrigger) async throws -> [SyncOutcome] {
        guard let engine = syncEngine else { throw SyncTransportError.notStarted }
        if sendCompletion != nil {
            throw SyncTransportError.sendInFlight
        }

        pendingRecords.removeAll()
        pendingDeletes.removeAll()

        var ckIds: [CKRecord.ID] = []
        var seenIDs: Set<String> = []
        for portable in batch.records {
            guard let zoneName = Self.zoneByRecordType[portable.id.type] else {
                logger.warning("[SyncTransport] no zone mapping for type=\(portable.id.type) id=\(portable.id.id.prefix(8))")
                continue
            }
            let zoneID = CKRecordZone.ID(zoneName: zoneName)
            let recordName = "\(portable.id.type):\(portable.id.id)"
            if !seenIDs.insert(recordName).inserted { continue }
            guard Self.isValidCKRecordName(recordName) else {
                logger.warning("[SyncTransport] skipping invalid recordName for save: \(Self.escapeForLog(recordName)) type=\(portable.id.type)")
                continue
            }
            // [T-ckrecordname-defense-in-depth] Belt AND braces, matching the
            // CloudSyncEngine sites. The guard above is the primary defence and
            // must stay primary: this enclosing `send` is `async`, and an
            // NSException that crosses an `await` boundary escapes the ObjC
            // @try frame entirely (see SyncV2Bootstrap's notes), so a try/catch
            // can never be the thing we rely on here. It is safe and useful at
            // THIS call site only because the wrapped work is purely
            // synchronous — no `await` occurs between @try and @catch — so the
            // frame is intact and it catches whatever the validator failed to
            // anticipate about CloudKit's rules.
            var recordIDOpt: CKRecord.ID?
            let recordIDOk = noff_try_objc {
                recordIDOpt = CKRecord.ID(recordName: recordName, zoneID: zoneID)
            }
            guard recordIDOk, let recordID = recordIDOpt else {
                logger.error("[SyncTransport] CKRecord.ID threw for save recordName \(Self.escapeForLog(recordName)) type=\(portable.id.type) — skipping")
                continue
            }
            let ck = serverRecordCache[recordID] ?? CKRecord(recordType: portable.id.type, recordID: recordID)
            applyPortable(portable, to: ck)
            pendingRecords.append(ck)
            ckIds.append(recordID)
        }
        for d in batch.deletes {
            guard let zoneName = Self.zoneByRecordType[d.type] else {
                logger.warning("[SyncTransport] delete: no zone mapping for type=\(d.type) id=\(d.id.prefix(8)) — dropped")
                continue
            }
            let zoneID = CKRecordZone.ID(zoneName: zoneName)
            let recordName = "\(d.type):\(d.id)"
            guard Self.isValidCKRecordName(recordName) else {
                logger.warning("[SyncTransport] skipping invalid recordName for delete: \(Self.escapeForLog(recordName)) type=\(d.type)")
                continue
            }
            var recordIDOpt: CKRecord.ID?
            let recordIDOk = noff_try_objc {
                recordIDOpt = CKRecord.ID(recordName: recordName, zoneID: zoneID)
            }
            guard recordIDOk, let recordID = recordIDOpt else {
                logger.error("[SyncTransport] CKRecord.ID threw for delete recordName \(Self.escapeForLog(recordName)) type=\(d.type) — skipping")
                continue
            }
            pendingDeletes.append(recordID)
            logger.info("[iCloudTrace] queue delete \(d.type):\(d.id.prefix(8)) → zone=\(zoneName)")
        }
        engine.state.add(pendingRecordZoneChanges:
            ckIds.map { .saveRecord($0) } +
            pendingDeletes.map { .deleteRecord($0) }
        )

        let recordCount = pendingRecords.count
        let deleteCount = pendingDeletes.count
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[SyncOutcome], Error>) in
            self.sendCompletion = cont
            Task.detached { [weak self] in
                do {
                    try await engine.sendChanges()
                    await self?.completeSend()
                } catch {
                    let nse = error as NSError
                    let ck = error as? CKError
                    logger.error("[SyncTransport] iCloud send error: pending=\(recordCount) deletes=\(deleteCount) domain=\(nse.domain) code=\(nse.code) ckCode=\(ck?.code.rawValue ?? -1) desc=\(error.localizedDescription)")
                    if let after = ck?.retryAfterSeconds {
                        let until = Date().addingTimeInterval(after)
                        await MainActor.run { [weak self] in
                            if let self, (self.retryAfter ?? .distantPast) < until {
                                self.retryAfter = until
                                logger.warning("[SyncTransport] CloudKit throttle: retry-after \(after)s (gate=\(until))")
                            }
                        }
                    }
                    if let partials = nse.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
                        var byCode: [Int: Int] = [:]
                        var firstSamples: [String] = []
                        for (recordId, perError) in partials {
                            let pe = perError as NSError
                            byCode[pe.code, default: 0] += 1
                            if firstSamples.count < 5 {
                                firstSamples.append("\(recordId) → code=\(pe.code) \(pe.localizedDescription.prefix(120))")
                            }
                        }
                        logger.error("[SyncTransport] CKPartialErrors total=\(partials.count) byCode=\(byCode) samples=\(firstSamples.joined(separator: " | "))")
                    } else {
                        logger.error("[SyncTransport] no CKPartialErrorsByItemID; userInfo keys=\(Array(nse.userInfo.keys))")
                    }
                    if let ckCode = ck?.code,
                       ckCode == .requestRateLimited
                        || ckCode == .serviceUnavailable
                        || ckCode == .zoneBusy
                        || ckCode == .networkUnavailable
                        || ckCode == .networkFailure {
                        await self?.dropUnsentPending(error: error)
                    }
                    await self?.completeSendDespiteError(error)
                }
            }
        }
    }

    /// Throw away the saveRecord intents the engine still has queued (i.e. the batch the implementation
    /// just tried to send and CK rate-limited / rejected at the engine level).
    @MainActor
    private func dropUnsentPending(error: Error) {
        guard let engine = syncEngine else { return }
        let keep = Set(pendingOutcomes.keys)
        let stale = pendingRecords.filter { !keep.contains($0.recordID.recordName) }
        guard !stale.isEmpty else { return }
        let intents: [CKSyncEngine.PendingRecordZoneChange] = stale.map { .saveRecord($0.recordID) }
        engine.state.remove(pendingRecordZoneChanges: intents)
        pendingRecords.removeAll { !keep.contains($0.recordID.recordName) }
        logger.warning("[SyncTransport] dropped \(stale.count) unsent pending intents after throttle so SyncCore can re-prioritize next batch")
    }

    /// Used when engine.sendChanges() throws but the implementation still received some per-record outcomes
    /// through `.sentRecordZoneChanges`.
    private func completeSendDespiteError(_ error: Error) {
        let outcomes = Array(pendingOutcomes.values)
        pendingOutcomes.removeAll()
        flushEtagCacheIfDirty()
        if outcomes.isEmpty {
            sendCompletion?.resume(throwing: error)
        } else {
            logger.warning("[SyncTransport] iCloud send error preserved \(outcomes.count) partial outcomes")
            sendCompletion?.resume(returning: outcomes)
        }
        sendCompletion = nil
    }

    func completeSend() {
        let outcomes = Array(pendingOutcomes.values)
        pendingOutcomes.removeAll()
        flushEtagCacheIfDirty()
        sendCompletion?.resume(returning: outcomes)
        sendCompletion = nil
    }

    private func completeSendWithError(_ error: Error) {
        sendCompletion?.resume(throwing: error)
        sendCompletion = nil
        pendingOutcomes.removeAll()
    }

    // MARK: - fetch

    func fetchChanges(trigger: SyncFetchTrigger) async throws -> SyncInboundBatch {
        guard let engine = syncEngine else { throw SyncTransportError.notStarted }
        if fetchCompletion != nil {
            throw SyncTransportError.fetchInFlight
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SyncInboundBatch, Error>) in
            self.fetchAccumulator = (records: [], deletes: [])
            self.fetchCompletion = cont
            Task.detached {
                do {
                    try await engine.fetchChanges()
                } catch {
                    await self.completeFetchWithError(error)
                    return
                }
                await self.completeFetch()
            }
        }
    }

    func fullFetch(trigger: SyncFetchTrigger) async throws -> SyncInboundBatch {
        if let cont = sendCompletion {
            cont.resume(throwing: SyncTransportError.notStarted)
            sendCompletion = nil
        }
        if let cont = fetchCompletion {
            cont.resume(throwing: SyncTransportError.notStarted)
            fetchCompletion = nil
        }
        pendingRecords.removeAll()
        pendingDeletes.removeAll()
        pendingOutcomes.removeAll()
        fetchAccumulator = nil
        stateSerialization = nil
        try? FileManager.default.removeItem(at: stateURL)
        syncEngine = nil
        try await start()
        return try await fetchChanges(trigger: trigger)
    }

    private func completeFetch() {
        let acc = fetchAccumulator ?? (records: [], deletes: [])
        let batch = SyncInboundBatch(records: acc.records, deletes: acc.deletes, sourceDeviceId: nil)
        fetchAccumulator = nil
        flushEtagCacheIfDirty()
        fetchCompletion?.resume(returning: batch)
        fetchCompletion = nil
    }

    private func completeFetchWithError(_ error: Error) {
        fetchAccumulator = nil
        fetchCompletion?.resume(throwing: error)
        fetchCompletion = nil
    }

    // MARK: - delete

    func delete(_ ids: [SyncRecordID]) async throws -> [SyncOutcome] {
        let batch = SyncOutboundBatch(records: [], deletes: ids)
        return try await send(batch, trigger: .manual)
    }

    // MARK: - PortableRecord → CKRecord

    /// Write metadata-known fields from a PortableRecord onto a CKRecord.
    func applyPortable(_ portable: PortableRecord, to record: CKRecord) {
        for (key, value) in portable.fields {
            switch value {
            case .null:
                record[key] = nil
            case .string(let s):
                if let n = portable.fields[key + "_inlineSize"], case .int(let size) = n, size > Self.assetInlineThreshold {
                    if let url = portable.assets[key]?.fileURL {
                        record[key] = nil
                        record[key + "Asset"] = CKAsset(fileURL: url)
                    } else {
                        record[key] = s as CKRecordValue
                    }
                } else {
                    record[key] = s as CKRecordValue
                }
            case .int(let i):    record[key] = i as CKRecordValue
            case .double(let d): record[key] = d as CKRecordValue
            case .bool(let b):   record[key] = (b ? 1 : 0) as CKRecordValue
            case .date(let d):   record[key] = d as CKRecordValue
            case .data(let d):   record[key] = d as CKRecordValue
            case .json(let s):   record[key] = s as CKRecordValue
            }
        }
        for (key, asset) in portable.assets {
            if portable.fields[key] != nil { continue }
            record[key] = CKAsset(fileURL: asset.fileURL)
            record[key + "_size"] = asset.size as CKRecordValue
            if let mime = asset.mimeType { record[key + "_mime"] = mime as CKRecordValue }
        }
        record["syncSchemaVersion"] = portable.schemaVersion as CKRecordValue
        if let mcv = portable.minimumCompatibleVersion {
            record["syncMinimumCompatibleVersion"] = mcv as CKRecordValue
        }
    }

    /// Reverse direction: CKRecord → PortableRecord.
    nonisolated func toPortable(_ record: CKRecord, registry: SyncableTypeRegistry) -> PortableRecord? {
        guard let metadata = registry.metadata(for: record.recordType) else { return nil }
        let knownKeys = metadata.knownCloudKeys
        var fields: [String: PortableFieldValue] = [:]
        var unknown: [String: PortableFieldValue] = [:]
        var assets: [String: PortableAsset] = [:]
        for key in record.allKeys() {
            if key == "syncSchemaVersion" || key == "syncMinimumCompatibleVersion" { continue }
            let value = record[key]
            if let asset = value as? CKAsset, let url = asset.fileURL {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                assets[key] = PortableAsset(key: key, fileURL: url, size: size, mimeType: nil)
                continue
            }
            let portable: PortableFieldValue
            switch value {
            case let s as String: portable = .string(s)
            case let i as Int:    portable = .int(i)
            case let d as Double: portable = .double(d)
            case let d as Date:   portable = .date(d)
            case let d as Data:   portable = .data(d)
            case .none:           portable = .null
            default:              portable = .string(String(describing: value as Any))
            }
            if knownKeys.contains(key) { fields[key] = portable }
            else                       { unknown[key] = portable }
        }
        let parts = record.recordID.recordName.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let rid = SyncRecordID(type: String(parts[0]), id: String(parts[1]))
        let updatedAt: Date = (record["updatedAt"] as? Date)
            ?? record.modificationDate
            ?? Date()
        let schemaVersion = (record["syncSchemaVersion"] as? Int) ?? 1
        let mcv = record["syncMinimumCompatibleVersion"] as? Int
        return PortableRecord(
            id: rid,
            fields: fields,
            assets: assets,
            schemaVersion: schemaVersion,
            minimumCompatibleVersion: mcv,
            unknownFields: unknown,
            updatedAt: updatedAt
        )
    }
}
