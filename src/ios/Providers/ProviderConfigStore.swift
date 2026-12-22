import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")


// MARK: - ProviderConfigStore

/// Single source of truth for provider instances, model entries, groups, and bindings.
/// Replaces scattered APIKeyStore, ActiveProviderStore, LastModelStore, AgentModelSettingsStore.
@MainActor
final class ProviderConfigStore: ObservableObject {
    static let shared = ProviderConfigStore()

    @Published var config: ProviderConfig {
        // [T-composer-typing-lag] Any change to the config drops the entry index
        // and bumps configRevision so L1 caches stay valid even when config is
        // replaced by reloadFromDB / sync / recovery without calling save().
        willSet { configRevision &+= 1 }
        didSet { entryIndex = nil }
    }

    /// [T-composer-typing-lag] Positions in `config.modelEntries` by each
    /// reference form `entry(for:)` accepts. A chat's body resolves the bound
    /// entry ~6 times per evaluation (title, toolbar, thinking levels, fast
    /// mode, cache toggle), and during streaming the body re-runs per token;
    /// each lookup was up to four linear scans copying ModelEntry structs —
    /// ~15% of the main thread in an iOS 16 Time Profiler trace, enough to make
    /// typing in the composer lag while a reply streamed. Built lazily, dropped
    /// whenever `config` changes.
    struct EntryIndex {
        var byId: [String: Int] = [:]
        var byUuid: [String: Int] = [:]
        var byColonKey: [String: Int] = [:]
    }
    private var entryIndex: EntryIndex?

    func currentEntryIndex() -> EntryIndex {
        if let entryIndex { return entryIndex }
        var index = EntryIndex()
        // First occurrence wins, matching the `first(where:)` scans it replaces.
        for (i, e) in config.modelEntries.enumerated() {
            if index.byId[e.id] == nil { index.byId[e.id] = i }
            if index.byUuid[e.uuid] == nil { index.byUuid[e.uuid] = i }
            let colon = e.legacyColonCompositeKey
            if index.byColonKey[colon] == nil { index.byColonKey[colon] = i }
        }
        entryIndex = index
        return index
    }

    /// Bumped whenever an OAuth token or string is saved/deleted in the Keychain,
    /// so views observing the store re-evaluate auth state. Also an L1 cache key
    /// component (T-new-session-hang-credential-cache): any credential change
    /// invalidates cached resolveCurrentEntry results.
    @Published var authRevision: UInt = 0

    /// Bumped in `save()` — i.e. on ANY provider/group/member add/update/remove.
    /// An L1 cache key component: any config mutation invalidates cached
    /// resolveCurrentEntry results. [T-new-session-hang-credential-cache]
    private(set) var configRevision: UInt = 0

    let fileURL: URL

    /// [review B3] The on-disk config path, exposed so the backup importer can
    /// snapshot it before a restore. Read-only accessor — the file itself is
    /// still written exclusively through `save()`.
    nonisolated static var configFileURLForBackup: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("PsycheChat/provider-config.json")
    }

    /// v3 SQLite store. Populated on first launch from `provider-config.json`
    /// (migration); then becomes the source of truth for sync record
    /// emission and inbound merge. The JSON file is kept as a downgrade
    /// safety mirror — every mutate rewrites both.
    /// Held as Optional so init can short-circuit if DB open fails (rare,
    /// but we'd rather degrade to JSON-only than crash).
    private(set) var db: ProviderConfigDB?

    /// Snapshot of the config the last time `save()` ran, used to diff
    /// against the current `config` for per-record v3 markDirty emission.
    /// `nil` until the first save() runs after init.
    var lastSavedSnapshot: ProviderConfig?

    /// [T-provider-entry-composite-key] legacyUuid → compositeKey map.
    /// Populated by migration (every old entry's uuid → its composite key) and
    /// by inbound sync (a peer's entry record's uuid / legacyUuid → composite
    /// key, computed from the record's instanceId+modelId). `entry(for:)` uses
    /// it to resolve a still-uuid reference; `normalizeReferences(using:)`
    /// rewrites group/binding/agent-loop references that match a known
    /// legacyUuid to the composite key. Persisted in provider_local_kv so it
    /// survives restarts and deferred (out-of-order) record arrival.
    var legacyUuidToCompositeKey: [String: String] = [:]

    /// True while the one-shot composite-key migration is running. Resolve /
    /// save use the pre-migration snapshot during this window; the migrated
    /// config is swapped in atomically when it flips back to false. Prevents a
    /// half-migrated state from being read or pushed.
    private(set) var compositeKeyMigrationInFlight = false

    // [T-provider-sync-apply-interaction-defer] Deferral plumbing for
    // applyMergedConfigFromSync — see the gate comment in ProviderConfigStore+BulkUpdate.swift.
    var pendingSyncApply: ProviderConfig?
    var syncApplyRetryTimer: Timer?
    var syncApplyForegroundObserver: NSObjectProtocol?
    var lastDidBecomeActiveAt: Date = .distantPast

    init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let baseURL = libraryURL.appendingPathComponent("PsycheChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        self.fileURL = baseURL.appendingPathComponent("provider-config.json")
        // First-frame value comes from the V2 JSON so the UI has something to
        // render before the SQLite DB finishes opening. Once the DB is ready
        // and V3 is the authoritative store (migration done), we overwrite
        // `config` from `dumpProviderConfig()` — the V3 path that preserves
        // group members verbatim — so the JSON's (potentially member-truncated
        // from an older build) snapshot never becomes the persisted/pushed
        // source of truth. [T-icloud-modelgroup-member-loss]
        // [T-ios-reboot-config-loss] Load with missing-vs-unreadable
        // discrimination. After a device reboot iOS can relaunch the app in
        // the background BEFORE first unlock (BGTask / CloudKit push /
        // location session); the default file-protection class
        // (completeUntilFirstUserAuthentication) makes provider-config.json
        // unreadable then, and the old silent `.empty` fallback plus any
        // later save() overwrote the real JSON, bulk-replaced the V3 DB from
        // the empty snapshot, and pushed the wipe to iCloud — the "blank app
        // after reboot" field report.
        let loaded = Self.loadGuarded(from: fileURL)
        self.config = loaded.config
        self.loadDegradation = loaded.degradation
        self.lastSavedSnapshot = self.config
        if loaded.degradation == .none {
            ensureVoiceTemplateModels()
        } else {
            registerDegradedRecovery()
        }
        Self.setupDBAndMigrate(jsonURL: fileURL) { [weak self] db in
            Task { @MainActor in
                await self?.adoptDB(db)
            }
        }
        registerKeychainSyncObserver()
        // [T-provider-sync-apply-interaction-defer] Timestamp foreground
        // activations so applyMergedConfigFromSync can hold its whole-store
        // publish out of the fragile post-foreground rebuild window.
        syncApplyForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastDidBecomeActiveAt = Date() }
        }
    }

    /// [T-ios-reboot-config-loss] Adopt the opened V3 DB and, when it is
    /// authoritative, replace the JSON-seeded config with its dump. Extracted
    /// verbatim from init's completion closure so degraded-load recovery can
    /// re-run the same adoption after protected data becomes available.
    private func adoptDB(_ db: ProviderConfigDB?) async {
                self.db = db
                guard let db else { return }
                // [T-thinking-rules-phase2] Prime the synchronous thinking-rule cache the
                // resolver reads during request assembly. Done here because this is the
                // first point where the DB is known-open; before this the cache is empty,
                // which resolves to built-in behaviour rather than anything wrong.
                await self.reloadThinkingRuleCache()
                // [T-provider-entry-composite-key] Load the persisted
                // legacyUuid→compositeKey map (normalization runs AFTER the
                // authoritative config is loaded below, so it operates on the
                // real config, not the JSON seed).
                await self.loadLegacyUuidMap()
                // V3 authoritative-load: replace the JSON-seeded config with
                // the DB dump when V3 is enabled. dumpProviderConfig() never
                // truncates group memberEntryIds.
                //
                // [T-icloud-fresh-restore-provider-groups] Previously this also
                // required the `migrationCompleted` flag — but that flag is ONLY
                // set when a local `provider-config.json` was migrated at first
                // launch. A fresh device restored from iCloud has no JSON, so the
                // flag stayed false forever, and providers/model-groups that
                // arrived via inbound sync (written into the V3 DB) were never
                // loaded authoritatively — they vanished on every relaunch even
                // though the rows were in the DB. Treat the DB as authoritative
                // whenever V3 is on AND the DB is non-empty (or migration ran),
                // and stamp the flag so the rest of the store stays consistent.
                let migratedFlag = UserDefaults.standard.bool(forKey: "cloudSync.providerV3.migrationCompleted")
                let dbNonEmpty = !(await db.isEmpty())
                guard ProviderV3Bootstrap.isEnabled, (migratedFlag || dbNonEmpty) else {
                    logger.info("[GroupLoad] init: staying on V2 JSON config (v3Enabled=\(ProviderV3Bootstrap.isEnabled) migrated=\(migratedFlag) dbNonEmpty=\(dbNonEmpty))")
                    return
                }
                if !migratedFlag && dbNonEmpty {
                    UserDefaults.standard.set(true, forKey: "cloudSync.providerV3.migrationCompleted")
                    logger.info("[GroupLoad] init: V3 DB is authoritative via inbound sync (no local JSON migration) — stamping migrationCompleted")
                }
                let fresh = await db.dumpProviderConfig()
                let jsonGroupMembers = self.config.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
                let dbGroupMembers = fresh.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
                // [T-icloud-provider-sync-consistency] Heal any cross-device
                // duplicate entries already on disk at load time (e.g. a DB
                // that accumulated dup rows before this fix shipped). The fold
                // is deterministic so it converges with peers; pruned rows are
                // deleted + tombstoned so they don't resurrect.
                let (deduped, prunedAtLoad) = Self.dedupeEntriesByModel(fresh)
                // [T-group-order-log] The JSON mirror and the V3 database can
                // disagree; from here on the database's order is the one used.
                GroupOrderLog.noteAll(reason: "reload-db", before: self.config.modelGroups,
                                      after: deduped.modelGroups, detail: "stage=init json-vs-db")
                self.config = deduped
                self.lastSavedSnapshot = deduped
                // [T-provider-entry-composite-key] Build the legacyUuid map from
                // the local entries (each entry's random uuid → its composite
                // key), then normalize any group/binding/agent-loop reference
                // still pointing at a uuid to the composite key. This is what
                // heals group memberEntryIds that were written as uuids before
                // the entry id became a composite key. Detailed logging so the
                // migration/normalization is auditable in the field.
                var localPairs: [String: String] = [:]
                for e in deduped.modelEntries where e.uuid != e.compositeKey {
                    localPairs[e.uuid] = e.compositeKey
                }
                let danglingBefore = deduped.modelGroups.reduce(0) { acc, g in
                    acc + g.memberEntryIds.filter { ref in !deduped.modelEntries.contains { $0.id == ref || $0.uuid == ref } }.count
                }
                logger.info("[CompositeKeyMigrate] init: entries=\(deduped.modelEntries.count) localUuid→ckPairs=\(localPairs.count) danglingGroupRefs(before)=\(danglingBefore) lmapSize(persisted)=\(self.legacyUuidToCompositeKey.count)")
                for (u, ck) in localPairs where self.legacyUuidToCompositeKey[u] != ck {
                    self.legacyUuidToCompositeKey[u] = ck
                }
                if self.normalizeReferences() {
                    self.lastSavedSnapshot = self.config
                    self.save()
                    let danglingAfter = self.config.modelGroups.reduce(0) { acc, g in
                        acc + g.memberEntryIds.filter { ref in !self.config.modelEntries.contains { $0.id == ref || $0.uuid == ref } }.count
                    }
                    logger.info("[CompositeKeyMigrate] init: normalizeReferences rewrote refs → danglingGroupRefs(after)=\(danglingAfter); persisted+saved")
                } else {
                    logger.info("[CompositeKeyMigrate] init: normalizeReferences no-op (no uuid refs matched lmap; \(danglingBefore) dangling refs need a cloud entry record to normalize)")
                }
                logger.info("[GroupLoad] init: loaded authoritative config from V3 DB — groups=\(deduped.modelGroups.count) entries=\(deduped.modelEntries.count) groupMembers(json=\(jsonGroupMembers)→db=\(dbGroupMembers)) prunedDuplicates=\(prunedAtLoad.count)")
                self.ensureVoiceTemplateModels()
                self.objectWillChange.send()
                if !prunedAtLoad.isEmpty {
                    let snapshot = deduped
                    let toDelete = prunedAtLoad
                    Task.detached {
                        await db.bulkReplace(from: snapshot)
                        for eid in toDelete { await db.deleteEntryRow(id: eid) }
                    }
                    for eid in prunedAtLoad {
                        Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: eid, operation: "delete") }
                    }
                }
    }

    /// [T-new-session-hang-credential-cache] L2 invalidation hook #3: iCloud
    /// Keychain sync. A `-25300` (item-not-synced) miss cached as `false` on
    /// THIS device must be dropped once the sibling device's credential syncs
    /// in, or routing would keep skipping a now-credentialed provider until
    /// the 15s TTL. The sync event carries no instanceId, so clear all.
    private func registerKeychainSyncObserver() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                ProviderCredentialCache.shared.invalidateAll()
                // [T-ios-provider-row-keychain-in-body] The Providers-list row cache
                // keys on `authRevision`, which a Keychain sync does NOT bump — clear
                // it here too or the row would show stale credential state until its
                // own TTL lapses.
                ProviderRowCredentialCache.shared.invalidateAll()
            },
            "com.apple.security.view-change" as CFString,
            nil,
            .deliverImmediately
        )
    }

    // MARK: - [T-ios-reboot-config-loss] Degraded-load guard

    /// Why the load was degraded. `.unreadable` = the file exists but Data(contentsOf:)
    /// failed — the classic pre-first-unlock file-protection state after a device
    /// reboot (or a transient I/O error). `.undecodable` = bytes were readable but
    /// JSON decoding failed (corrupt file). In both cases the on-disk state must
    /// not be overwritten by the empty in-memory seed.
    private enum ConfigLoadDegradation { case none, unreadable, undecodable }
    private var loadDegradation: ConfigLoadDegradation = .none
    private var degradedRecoveryObservers: [NSObjectProtocol] = []

    /// Load wrapper distinguishing "no file" (fresh install → empty is correct)
    /// from "file present but unreadable/undecodable" (must NOT clobber disk).
    private static func loadGuarded(from url: URL) -> (config: ProviderConfig, degradation: ConfigLoadDegradation) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (.empty, .none) }
        guard let data = readConfigData(from: url) else {
            logger.error("[RebootGuard] provider-config.json exists but is UNREADABLE (protected data locked before first unlock, or I/O error) — degraded mode, save() suppressed")
            return (.empty, .unreadable)
        }
        guard (try? JSONDecoder().decode(ProviderConfig.self, from: data)) != nil else {
            logger.error("[RebootGuard] provider-config.json exists but FAILED TO DECODE — degraded mode, not overwriting the on-disk bytes")
            return (.empty, .undecodable)
        }
        return (load(from: url), .none)
    }

    /// Arm one-shot recovery: retry the load when protected data becomes
    /// available (post-unlock) and again on every foreground activation
    /// (covers the race where unlock happened between load and registration).
    private func registerDegradedRecovery() {
        let names: [Notification.Name] = [
            UIApplication.protectedDataDidBecomeAvailableNotification,
            UIApplication.didBecomeActiveNotification,
        ]
        for name in names {
            degradedRecoveryObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.recoverFromDegradedLoad() }
            })
        }
    }

    private func recoverFromDegradedLoad() {
        guard loadDegradation != .none else { return }
        let reloaded = Self.loadGuarded(from: fileURL)
        switch reloaded.degradation {
        case .none:
            loadDegradation = .none
            config = reloaded.config
            lastSavedSnapshot = reloaded.config
            ensureVoiceTemplateModels()
            objectWillChange.send()
            logger.info("[RebootGuard] recovered provider config after unlock — instances=\(reloaded.config.instances.count) entries=\(reloaded.config.modelEntries.count) groups=\(reloaded.config.modelGroups.count)")
        case .unreadable:
            // Still locked (e.g. didBecomeActive raced the unlock) — keep waiting.
            return
        case .undecodable:
            // Bytes readable but corrupt while the device is unlocked: the JSON
            // itself is unrecoverable. Exit degraded mode so the app is usable
            // again and rely on the V3 DB's authoritative dump (adoptDB below)
            // to restore the real config; the corrupt JSON gets rewritten by
            // the next legitimate save().
            guard UIApplication.shared.isProtectedDataAvailable else { return }
            loadDegradation = .none
            logger.error("[RebootGuard] provider-config.json is corrupt (readable but undecodable while unlocked) — exiting degraded mode; V3 DB dump will restore state if present")
        }
        for o in degradedRecoveryObservers { NotificationCenter.default.removeObserver(o) }
        degradedRecoveryObservers.removeAll()
        // Re-run DB adoption: if the DB never opened (pre-unlock open failure)
        // this establishes it now; if it is open and non-empty, its dump
        // becomes authoritative again on top of the reloaded JSON seed.
        if self.db == nil {
            Self.setupDBAndMigrate(jsonURL: fileURL) { [weak self] db in
                Task { @MainActor in await self?.adoptDB(db) }
            }
        } else {
            let existing = self.db
            Task { @MainActor in await self.adoptDB(existing) }
        }
    }

    /// Test-only initializer.
    init(fileURL: URL) {
        self.fileURL = fileURL
        self.config = Self.load(from: fileURL)
        self.lastSavedSnapshot = self.config
        // Tests don't open the DB by default.
    }

    /// Async DB open + one-shot migration from provider-config.json.
    /// Runs off the main thread so a slow open doesn't block UI launch.
    private static func setupDBAndMigrate(jsonURL: URL, completion: @escaping (ProviderConfigDB?) -> Void) {
        Task.detached {
            do {
                let db = try ProviderConfigDB()
                // Migration: if DB is empty (fresh install or first v3
                // launch) and JSON exists, ingest the JSON. The
                // UserDefaults flag prevents re-running migration even
                // if the DB is later emptied (rare; usually a sync
                // bulk-replace would re-populate it).
                let migratedKey = "cloudSync.providerV3.migrationCompleted"
                let alreadyMigrated = UserDefaults.standard.bool(forKey: migratedKey)
                if await db.isEmpty(), !alreadyMigrated,
                   FileManager.default.fileExists(atPath: jsonURL.path) {
                    let ok = await db.migrateFromLegacyJSON(at: jsonURL)
                    if ok {
                        UserDefaults.standard.set(true, forKey: migratedKey)
                        logger.info("[v3] ProviderConfig migration to SQLite complete")
                    }
                }
                completion(db)
            } catch {
                logger.error("[v3] ProviderConfigDB open failed: \(error) — staying on JSON-only mode")
                completion(nil)
            }
        }
    }

    // MARK: - Persistence

    /// [T-model-entry-voice-seed-doubling] A healthy provider-config.json is
    /// well under 1 MB (1,160 entries over 22 instances: 455 KB); past this
    /// size it is almost certainly full of repeated model entries, and
    /// decoding them all into `ModelEntry` on the main thread is slow - a
    /// 303 MB file outlasted the launch watchdog on every launch. A large
    /// file with nothing repeated only costs one extra JSONSerialization pass.
    static let bloatedConfigThreshold = 4 * 1024 * 1024

    /// One entry per (instance, uuid), in first-seen order. The copies the old
    /// refresh produced are the same entry and differ only in `absentSince`:
    /// every refresh stamped the still-unstamped copies with its own time, so
    /// they drifted apart. Keep the EARLIEST stamp - when the provider first
    /// stopped listing the model, which is what the grace window counts from.
    static func collapsingRepeatedEntries(_ entries: [ModelEntry]) -> [ModelEntry] {
        var indexByKey: [String: Int] = [:]
        var unique: [ModelEntry] = []
        unique.reserveCapacity(entries.count)
        for entry in entries {
            let key = "\(entry.providerInstanceId)/\(entry.uuid)"
            guard let i = indexByKey[key] else {
                indexByKey[key] = unique.count
                unique.append(entry)
                continue
            }
            if let since = entry.absentSince, unique[i].absentSince.map({ since < $0 }) ?? true {
                unique[i].absentSince = since
            }
        }
        return unique
    }

    /// `collapsingRepeatedEntries` on the raw JSON, which is several times
    /// cheaper than decoding the entries. Entries without a uuid are kept
    /// as they are. Returns nil when the data is not a config object or
    /// nothing was repeated.
    static func collapsingDuplicateModelEntries(in data: Data) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["modelEntries"] as? [[String: Any]] else { return nil }
        var indexByKey: [String: Int] = [:]
        var unique: [[String: Any]] = []
        unique.reserveCapacity(entries.count)
        for entry in entries {
            guard let uuid = entry["uuid"] as? String else { unique.append(entry); continue }
            let key = "\(entry["providerInstanceId"] as? String ?? "")/\(uuid)"
            guard let i = indexByKey[key] else {
                indexByKey[key] = unique.count
                unique.append(entry)
                continue
            }
            if let since = entry["absentSince"] as? Double,
               (unique[i]["absentSince"] as? Double).map({ since < $0 }) ?? true {
                unique[i]["absentSince"] = since
            }
        }
        guard unique.count != entries.count else { return nil }
        root["modelEntries"] = unique
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// Read provider-config.json, first collapsing a bloated file (see
    /// `bloatedConfigThreshold`) and writing the collapsed bytes back so the
    /// next launch reads the small file directly.
    private static func readConfigData(from url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard data.count > bloatedConfigThreshold,
              let healed = collapsingDuplicateModelEntries(in: data) else { return data }
        // Never replace a readable file with one the app cannot read: a
        // collapsed copy that fails to decode is dropped, and the original
        // bytes go down the normal (degraded-mode) path untouched.
        guard (try? JSONDecoder().decode(ProviderConfig.self, from: healed)) != nil else {
            logger.error("[ModelList] collapsed provider-config.json (\(healed.count) bytes) does not decode; keeping the original \(data.count) bytes")
            return data
        }
        logger.warning("[ModelList] provider-config.json was \(data.count) bytes of repeated model entries; collapsed to \(healed.count) bytes before decoding")
        do {
            try healed.write(to: url, options: .atomic)
        } catch {
            logger.error("[ModelList] could not write the collapsed provider-config.json back: \(error)")
        }
        return healed
    }

    private static func load(from url: URL) -> ProviderConfig {
        guard let data = readConfigData(from: url),
              var config = try? JSONDecoder().decode(ProviderConfig.self, from: data) else {
            return .empty
        }
        // [T-model-entry-voice-seed-doubling] Merge the repeated copies of one
        // entry that replaceEntries used to append on every refresh. Distinct
        // entries never share a uuid within an instance, so nothing real goes.
        let entryCountBefore = config.modelEntries.count
        config.modelEntries = collapsingRepeatedEntries(config.modelEntries)
        if config.modelEntries.count != entryCountBefore {
            logger.warning("[ModelList] load dropped \(entryCountBefore - config.modelEntries.count) duplicate model entr(ies) (same uuid); \(config.modelEntries.count) remain")
        }
        // Migrate group memberEntryIds from legacy composite keys to stable UUIDs.
        //
        // [T-icloud-modelgroup-member-loss] CRITICAL: this path must NOT drop a
        // member just because the referenced entry isn't in `modelEntries`
        // right now. The entry can be legitimately absent for a transient
        // reason (its own ProviderModelEntryV3 record hasn't merged in yet,
        // or a per-instance model refresh is still in flight) — dropping it
        // here would truncate the fully-synced member list, then `save()`
        // would write the truncated list back to the V2 JSON *and* re-push a
        // truncated V3
        // group record, propagating the deletion to every device. A member
        // that is a syntactically valid UUID but currently unresolved is the
        // ModelGroupRouter's problem to filter at ROUTE time, NOT ours to
        // delete from the persisted group. We only rewrite legacy composite
        // keys → UUID; anything that already looks like a UUID is preserved
        // verbatim even when unresolved.
        let compositeToUUID = Dictionary(
            config.modelEntries.map { ($0.compositeKey, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        let validEntryIds = Set(config.modelEntries.map(\.id))
        func looksLikeUUID(_ s: String) -> Bool { UUID(uuidString: s) != nil }
        for i in config.modelGroups.indices {
            let before = config.modelGroups[i].memberEntryIds
            var unresolvedPreserved = 0
            config.modelGroups[i].memberEntryIds = before.compactMap { entryId in
                // 1. Already valid UUID resolvable in the current store → keep.
                if validEntryIds.contains(entryId) { return entryId }
                // 2. Legacy composite key → map to UUID.
                if let mapped = compositeToUUID[entryId] { return mapped }
                // 3. Looks like a UUID but isn't in the store yet → PRESERVE.
                //    Do not treat a transient sync gap as a permanent stale id.
                if looksLikeUUID(entryId) {
                    unresolvedPreserved += 1
                    return entryId
                }
                // 3.5. Built-in System engine member (sentinel-prefixed) → PRESERVE.
                //    These never live in the store (synthetic, local-only) and are
                //    resolved by id-prefix at route time, so they'd otherwise be
                //    wrongly dropped as "unrecognisable" on a V2 JSON load.
                if entryId == SystemVoiceProvider.builtinProviderId
                    || entryId.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
                    return entryId
                }
                // 4. Neither a known composite key nor a UUID → genuinely
                //    unrecognisable; drop (this is the only safe drop).
                logger.warning("[GroupLoad] group \(config.modelGroups[i].id.prefix(8)) dropping unrecognisable member token '\(entryId.prefix(12))' (not a UUID, not a known composite key)")
                return nil
            }
            // [T-group-order-log] Legacy composite keys are mapped to ids and
            // unrecognisable tokens dropped just above.
            GroupOrderLog.note(reason: "normalize", groupId: config.modelGroups[i].id,
                               name: config.modelGroups[i].name,
                               before: before.map { compositeToUUID[$0] ?? $0 },
                               after: config.modelGroups[i].memberEntryIds, warnOnReorder: true,
                               detail: "stage=load-json")
            if unresolvedPreserved > 0 {
                logger.info("[GroupLoad] group \(config.modelGroups[i].id.prefix(8)) (\(config.modelGroups[i].name)) preserved \(unresolvedPreserved) unresolved UUID member(s) across load — entries may still be syncing; members=\(before.count)→\(config.modelGroups[i].memberEntryIds.count)")
            }
        }
        // Remove groups that became empty after cleanup and fix up default
        // pointers. With step 3 above preserving unresolved UUIDs, a group
        // only becomes empty here if it genuinely had zero members or only
        // unrecognisable (non-UUID, non-composite) tokens — never from a
        // transient sync gap.
        let emptyGroupIds = Set(config.modelGroups.filter { $0.memberEntryIds.isEmpty }.map(\.id))
        if !emptyGroupIds.isEmpty {
            logger.warning("[GroupLoad] removing \(emptyGroupIds.count) group(s) that are empty after member normalisation: \(emptyGroupIds.map { $0.prefix(8) }.joined(separator: ","))")
            config.modelGroups.removeAll { emptyGroupIds.contains($0.id) }
            if let def = config.defaultPrimaryGroupId, emptyGroupIds.contains(def) {
                config.defaultPrimaryGroupId = config.modelGroups.first?.id
            }
            if let def = config.defaultSubGroupId, emptyGroupIds.contains(def) {
                config.defaultSubGroupId = nil
            }
            // [T-sub-agents-v1] Same reference cleanup as the pointers above: a
            // sub agent pinned to a group that just went away must fall back to
            // "chosen per task", not keep a dangling id the resolver would have
            // to re-check on every delegation.
            for gid in emptyGroupIds {
                SubAgentStore.shared.clearModelGroup(gid)
            }
        }
        // Restore default group pointer if lost (e.g. missing key in JSON) but groups exist.
        if config.defaultPrimaryGroupId == nil, let firstGroup = config.modelGroups.first {
            config.defaultPrimaryGroupId = firstGroup.id
        }
        // Infer output modalities from model names for entries that don't have modalityOverride yet.
        for i in config.modelEntries.indices {
            let entry = config.modelEntries[i]
            let base = entry.baseModel
            if base.modalityOverride == nil {
                let inferred = base.withInferredModality()
                if inferred.modalityOverride != nil {
                    config.modelEntries[i] = ModelEntry(
                        uuid: entry.id,
                        providerInstanceId: entry.providerInstanceId,
                        model: inferred,
                        overrides: entry.overrides,
                        isCustom: entry.isCustom,
                        isHidden: entry.isHidden
                    )
                }
            }
        }
        return config
    }

    func save() {
        // [T-ios-reboot-config-loss] HARD STOP while the on-disk config could
        // not be read (pre-first-unlock launch after a device reboot, or a
        // corrupt file pending DB restore). Persisting now would overwrite
        // the real provider-config.json with the empty in-memory seed,
        // bulk-replace the V3 SQLite store from it, AND markDirty-push the
        // wipe to iCloud — propagating the loss to every synced device.
        guard loadDegradation == .none else {
            logger.error("[RebootGuard] save() suppressed — config load was degraded (\(String(describing: self.loadDegradation))); awaiting post-unlock recovery")
            return
        }
        // Any config mutation funnels through here — bump the L1 cache epoch so
        // resolveCurrentEntry re-resolves. [T-new-session-hang-credential-cache]
        configRevision &+= 1

        // 1. Downgrade-safety mirror: keep provider-config.json fully
        //    current so a user reverting to a v2 build sees a complete
        //    snapshot. v2 builds ignore unknown SQLite files; the JSON
        //    remains the cross-version source.
        do {
            let data = try JSONEncoder().encode(config)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save provider config: \(error)")
        }

        // 2. v3 SQLite mirror — bulk-replace the whole DB from the
        //    current ProviderConfig. At single-instance-per-row sizes
        //    (< 1MB total) full-replace per mutate is < 1ms inside a
        //    single transaction; not a hot path.
        let snapshot = config
        let prior = lastSavedSnapshot
        lastSavedSnapshot = snapshot
        if let db {
            Task.detached {
                await db.bulkReplace(from: snapshot)
                await Self.emitV3MarkDirty(prior: prior, current: snapshot)
            }
        }

        // [T-icloud-drop-wholefile-producers] The legacy whole-file
        // ProviderConfigV2 record is no longer emitted here. Every v3 device
        // drops it on receipt (S7 short-circuit), so on a v3 fleet it was an
        // 882 KB record in EVERY outbound batch that nobody read — and it is
        // the record behind "You can't save the same record twice" (CKError
        // 12) whenever two saves raced. The inbound merger stays so a
        // not-yet-upgraded peer's snapshot can still be read.
    }

    /// [T-backup-restore-tombstone] Queue v3 upserts for everything a backup
    /// restore changed, relative to the config before the restore.
    ///
    /// The restore merge commits through `applyMergedConfigFromSync`, which is
    /// shaped for INBOUND data and so suppresses v3 emission; its only upload
    /// signal was the whole-file record v3 peers drop. A restore is local
    /// authorship, so it uses the same per-record diff as `save()`. The
    /// re-inserted rows carry `updated_at = now` (bulkReplace), which is what
    /// lets a peer's recently-deleted guard accept them as a genuine re-create.
    func markRestoredRecordsDirty(prior: ProviderConfig) async {
        let current = config
        await Self.emitV3MarkDirty(prior: prior, current: current)
    }

    /// Diff `prior` vs `current` and emit per-record V3 markDirty calls
    /// for what changed. Insertions and updates both go as op="upsert";
    /// removals go as op="delete" so CloudKit propagates a real
    /// deletion tombstone (the v3 fix for "deleted provider resurrects").
    static func emitV3MarkDirty(
        prior: ProviderConfig?,
        current: ProviderConfig
    ) async {
        // Without a prior snapshot, treat everything as an upsert. This
        // happens on first save() after a fresh launch when the
        // lastSavedSnapshot is the initial JSON-loaded state — we
        // still want all of it in the dirty queue so the v3 sync
        // engine's first batch carries the full picture to cloud.
        guard let prior else {
            for inst in current.instances {
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: inst.id, operation: "upsert")
            }
            for entry in current.modelEntries {
                // Plan-X: V3 entry record is keyed by uuid (= DB primary key).
                await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entry.uuid, operation: "upsert")
            }
            for group in current.modelGroups {
                await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: group.id, operation: "upsert")
            }
            return
        }

        // Instances
        let priorInst = Self.dictByIdLastWins(prior.instances.map { ($0.id, $0) })
        let curInst = Self.dictByIdLastWins(current.instances.map { ($0.id, $0) })
        for (id, inst) in curInst {
            if priorInst[id] != inst {
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: id, operation: "upsert")
            }
        }
        // [T-ios-provider-reorder] A pure reorder changes no instance STRUCT
        // (order is positional in config.instances), so the per-record diff
        // above emits nothing — the new sort_order values written by
        // bulkReplace never uploaded and peers pulled devices back to the old
        // order. Detect an order change explicitly and mark every instance
        // dirty so records carry the fresh sortOrder (+ updated_at bumped by
        // bulkReplace, so LWW protects the new order against stale echoes).
        // [T-icloud-sync-tier3-row-level] Re-mark only the instances whose
        // POSITION changed, not the whole list. Adding one provider used to
        // re-queue all 24 (sortOrder is part of the record), which the server
        // then reported as `conflict=8` against the peer's untouched copies.
        let priorPos = Dictionary(uniqueKeysWithValues: prior.instances.enumerated().map { ($1.id, $0) })
        for (idx, inst) in current.instances.enumerated() where priorPos[inst.id] != idx {
            if priorInst[inst.id] == inst {   // content-equal but moved: the loop above skipped it
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: inst.id, operation: "upsert")
            }
        }
        // [T-icloud-provider-sync-consistency] Do NOT diff-infer instance
        // deletions — same reasoning as entries/groups below. A "prior had it,
        // current doesn't" gap is also produced when dumpProviderConfig drops
        // an instance it couldn't parse (e.g. a providerType from a newer build)
        // or when the in-memory config is transiently incomplete; inferring a
        // delete from that wipes the instance on every device. removeInstance
        // emits its own explicit ProviderInstanceV3 delete record.
        for id in priorInst.keys where curInst[id] == nil {
            logger.info("[v3] emitV3MarkDirty: instance \(id.prefix(8)) absent in current snapshot — NOT auto-deleting (explicit removal emits its own tombstone)")
        }

        // Model entries — Plan-X: key the diff + V3 record by uuid (DB primary
        // key), not the composite key, so markDirty targets the right record.
        let priorEntries = Self.dictByIdLastWins(prior.modelEntries.map { ($0.uuid, $0) })
        let curEntries = Self.dictByIdLastWins(current.modelEntries.map { ($0.uuid, $0) })
        for (uuid, entry) in curEntries {
            if priorEntries[uuid] != entry {
                await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: uuid, operation: "upsert")
            }
        }
        // [T-icloud-provider-sync-consistency] Do NOT diff-infer entry/group
        // deletions here. A "prior had it, current doesn't" gap is NOT proof of
        // a user deletion — it also happens when the in-memory config is
        // transiently incomplete (a peer's entry record hasn't merged in yet, a
        // refresh is mid-flight, a reload raced). Diff-inferred deletes were the
        // amplifier that propagated member/entry loss to every device. Real
        // deletions are emitted explicitly by removeEntry/removeGroup/
        // removeInstance via markDirtyDelete(...) at the moment the user acts.
        for id in priorEntries.keys where curEntries[id] == nil {
            logger.info("[v3] emitV3MarkDirty: entry \(id.prefix(8)) absent in current snapshot — NOT auto-deleting (explicit removal emits its own tombstone)")
        }

        // Groups
        let priorGroups = Self.dictByIdLastWins(prior.modelGroups.map { ($0.id, $0) })
        let curGroups = Self.dictByIdLastWins(current.modelGroups.map { ($0.id, $0) })
        for (id, group) in curGroups {
            if priorGroups[id] != group {
                await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: id, operation: "upsert")
            }
        }
        for id in priorGroups.keys where curGroups[id] == nil {
            logger.info("[v3] emitV3MarkDirty: group \(id.prefix(8)) absent in current snapshot — NOT auto-deleting (explicit removal emits its own tombstone)")
        }
    }

    /// Build `[String: T]` from a sequence of `(id, value)` pairs where
    /// later occurrences win on duplicates. Safe replacement for
    /// `Dictionary(uniqueKeysWithValues:)` — that initializer traps on
    /// duplicate keys (Swift stdlib precondition), which has crashed
    /// the app when sync-merge paths or external Share Extension flows
    /// produce arrays containing the same provider/entry/group id more
    /// than once.
    static func dictByIdLastWins<T>(_ pairs: [(String, T)]) -> [String: T] {
        var out: [String: T] = [:]
        out.reserveCapacity(pairs.count)
        for (k, v) in pairs { out[k] = v }
        return out
    }

    /// Reload config from disk (e.g. after iCloud sync overwrites the file).
    ///
    /// [T-icloud-modelgroup-member-loss] When V3 is the authoritative store,
    /// reload from the SQLite DB (dumpProviderConfig — preserves group members
    /// verbatim) instead of the V2 JSON. The legacy whole-file V2 sync path
    /// (CloudSyncEngine) calls this after merging; routing it through the
    /// member-truncating `load(from:)` is exactly what propagated group-member
    /// deletions. The JSON branch remains for pre-migration / kill-switched
    /// devices.
    func reloadFromDisk() async {
        // [T-icloud-fresh-restore-provider-groups] Mirror the init gate: the V3
        // DB is authoritative when V3 is on AND (migration ran OR the DB is
        // non-empty). On a fresh iCloud-restore device the migrationCompleted
        // flag is never set (no local JSON to migrate), so without the
        // dbNonEmpty clause a reload here would fall back to the truncating
        // V2 JSON path and drop inbound-synced group members.
        let migratedFlag = UserDefaults.standard.bool(forKey: "cloudSync.providerV3.migrationCompleted")
        var dbAuthoritative = false
        if let db, ProviderV3Bootstrap.isEnabled {
            if migratedFlag {
                dbAuthoritative = true
            } else {
                dbAuthoritative = !(await db.isEmpty())
            }
        }
        if let db, dbAuthoritative {
            let priorMembers = config.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
            let fresh = await db.dumpProviderConfig()
            let freshMembers = fresh.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
            GroupOrderLog.noteAll(reason: "reload-db", before: config.modelGroups,
                                  after: fresh.modelGroups, detail: "stage=reloadFromDisk")   // [T-group-order-log]
            config = fresh
            lastSavedSnapshot = fresh
            logger.info("[GroupLoad] reloadFromDisk: V3 DB dump — groups=\(fresh.modelGroups.count) groupMembers(\(priorMembers)→\(freshMembers))")
            objectWillChange.send()
            return
        }
        logger.info("[GroupLoad] reloadFromDisk: V2 JSON path (no DB / v3 disabled / not migrated)")
        let reloadedFromJSON = Self.load(from: fileURL)
        GroupOrderLog.noteAll(reason: "reload-json", before: config.modelGroups,
                              after: reloadedFromJSON.modelGroups, detail: "stage=reloadFromDisk")   // [T-group-order-log]
        config = reloadedFromJSON
        objectWillChange.send()
    }

    // MARK: - Tombstones

    /// Append (or refresh `deletedAt` on) tombstones for the given ids.
    /// `mergeProviderConfig` reads these to suppress resurrection from a
    /// peer's older snapshot.
    static func recordTombstone(in list: inout [ProviderConfigTombstone], ids: [String]) {
        guard !ids.isEmpty else { return }
        let now = Date()
        var byId = Self.dictByIdLastWins(list.map { ($0.id, $0) })
        for id in ids {
            byId[id] = ProviderConfigTombstone(id: id, deletedAt: now)
        }
        list = Array(byId.values)
    }

}

