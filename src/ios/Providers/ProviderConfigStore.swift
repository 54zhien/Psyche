import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")


// MARK: - ProviderConfigStore

/// Single source of truth for provider instances, model entries, groups, and bindings.
@MainActor
final class ProviderConfigStore: ObservableObject {
    static let shared = ProviderConfigStore()

    @Published var config: ProviderConfig {
        didSet { entryIndex = nil }
    }

    /// Positions in `config.modelEntries` by each reference form `entry(for:)` accepts.
    struct EntryIndex {
        var byId: [String: Int] = [:]
        var byUuid: [String: Int] = [:]
        var byColonKey: [String: Int] = [:]
    }
    private var entryIndex: EntryIndex?

    func currentEntryIndex() -> EntryIndex {
        if let entryIndex { return entryIndex }
        var index = EntryIndex()
        for (i, e) in config.modelEntries.enumerated() {
            if index.byId[e.id] == nil { index.byId[e.id] = i }
            if index.byUuid[e.uuid] == nil { index.byUuid[e.uuid] = i }
            let colon = e.legacyColonCompositeKey
            if index.byColonKey[colon] == nil { index.byColonKey[colon] = i }
        }
        entryIndex = index
        return index
    }

    /// Bumped whenever an OAuth token or string is saved/deleted in the Keychain, so views observing the
    /// store re-evaluate auth state.
    @Published var authRevision: UInt = 0

    /// Bumped in `save()` - i.e. on any provider/group/member add/update/remove.
    private(set) var configRevision: UInt = 0

    let fileURL: URL

    /// [review B3] The on-disk config path, exposed so the backup importer can snapshot it before a
    /// restore.
    nonisolated static var configFileURLForBackup: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("PsycheChat/provider-config.json")
    }

    /// v3 SQLite store.
    private(set) var db: ProviderConfigDB?

    /// Snapshot of the config the last time `save()` ran, used to diff against the current `config` for
    /// per-record v3 markDirty emission. `nil` until the first save() runs after init.
    var lastSavedSnapshot: ProviderConfig?

    /// legacyUuid → compositeKey map.
    var legacyUuidToCompositeKey: [String: String] = [:]

    /// True while the one-shot composite-key migration is running.
    private(set) var compositeKeyMigrationInFlight = false

    var pendingSyncApply: ProviderConfig?
    var syncApplyRetryTimer: Timer?
    var syncApplyForegroundObserver: NSObjectProtocol?
    var lastDidBecomeActiveAt: Date = .distantPast

    init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let baseURL = libraryURL.appendingPathComponent("PsycheChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        self.fileURL = baseURL.appendingPathComponent("provider-config.json")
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
        syncApplyForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastDidBecomeActiveAt = Date() }
        }
    }

    /// Adopt the opened V3 DB and, when it is authoritative, replace the JSON-seeded config with its dump.
    private func adoptDB(_ db: ProviderConfigDB?) async {
                self.db = db
                guard let db else { return }
                await self.reloadThinkingRuleCache()
                await self.loadLegacyUuidMap()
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
                let (deduped, prunedAtLoad) = Self.dedupeEntriesByModel(fresh)
                GroupOrderLog.noteAll(reason: "reload-db", before: self.config.modelGroups,
                                      after: deduped.modelGroups, detail: "stage=init json-vs-db")
                self.config = deduped
                self.lastSavedSnapshot = deduped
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

    /// L2 invalidation hook #3: iCloud Keychain sync.
    private func registerKeychainSyncObserver() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                ProviderCredentialCache.shared.invalidateAll()
                ProviderRowCredentialCache.shared.invalidateAll()
            },
            "com.apple.security.view-change" as CFString,
            nil,
            .deliverImmediately
        )
    }

    // MARK: - [T-ios-reboot-config-loss] Degraded-load guard

    /// Why the load was degraded.
    private enum ConfigLoadDegradation { case none, unreadable, undecodable }
    private var loadDegradation: ConfigLoadDegradation = .none
    private var degradedRecoveryObservers: [NSObjectProtocol] = []

    /// Load wrapper distinguishing "no file" (fresh install → empty is correct) from "file present but
    /// unreadable/undecodable" (must not clobber disk).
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

    /// Arm one-shot recovery: retry the load when protected data becomes available (post-unlock) and again
    /// on every foreground activation (covers the race where unlock happened between load and
    /// registration).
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
            return
        case .undecodable:
            guard UIApplication.shared.isProtectedDataAvailable else { return }
            loadDegradation = .none
            logger.error("[RebootGuard] provider-config.json is corrupt (readable but undecodable while unlocked) — exiting degraded mode; V3 DB dump will restore state if present")
        }
        for o in degradedRecoveryObservers { NotificationCenter.default.removeObserver(o) }
        degradedRecoveryObservers.removeAll()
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
    }

    /// Async DB open + one-shot migration from provider-config.json.
    private static func setupDBAndMigrate(jsonURL: URL, completion: @escaping (ProviderConfigDB?) -> Void) {
        Task.detached {
            do {
                let db = try ProviderConfigDB()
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

    /// A healthy provider-config.json is well under 1 MB.
    static let bloatedConfigThreshold = 4 * 1024 * 1024

    /// One entry per (instance, uuid), in first-seen order.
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

    /// `collapsingRepeatedEntries` on the raw JSON, which is several times cheaper than decoding the
    /// entries.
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

    /// Read provider-config.json, first collapsing a bloated file (see `bloatedConfigThreshold`) and
    /// writing the collapsed bytes back so the next launch reads the small file directly.
    private static func readConfigData(from url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard data.count > bloatedConfigThreshold,
              let healed = collapsingDuplicateModelEntries(in: data) else { return data }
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
        let entryCountBefore = config.modelEntries.count
        config.modelEntries = collapsingRepeatedEntries(config.modelEntries)
        if config.modelEntries.count != entryCountBefore {
            logger.warning("[ModelList] load dropped \(entryCountBefore - config.modelEntries.count) duplicate model entr(ies) (same uuid); \(config.modelEntries.count) remain")
        }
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
                if validEntryIds.contains(entryId) { return entryId }
                if let mapped = compositeToUUID[entryId] { return mapped }
                if looksLikeUUID(entryId) {
                    unresolvedPreserved += 1
                    return entryId
                }
                if entryId == SystemVoiceProvider.builtinProviderId
                    || entryId.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
                    return entryId
                }
                logger.warning("[GroupLoad] group \(config.modelGroups[i].id.prefix(8)) dropping unrecognisable member token '\(entryId.prefix(12))' (not a UUID, not a known composite key)")
                return nil
            }
            GroupOrderLog.note(reason: "normalize", groupId: config.modelGroups[i].id,
                               name: config.modelGroups[i].name,
                               before: before.map { compositeToUUID[$0] ?? $0 },
                               after: config.modelGroups[i].memberEntryIds, warnOnReorder: true,
                               detail: "stage=load-json")
            if unresolvedPreserved > 0 {
                logger.info("[GroupLoad] group \(config.modelGroups[i].id.prefix(8)) (\(config.modelGroups[i].name)) preserved \(unresolvedPreserved) unresolved UUID member(s) across load — entries may still be syncing; members=\(before.count)→\(config.modelGroups[i].memberEntryIds.count)")
            }
        }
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
            for gid in emptyGroupIds {
                SubAgentStore.shared.clearModelGroup(gid)
            }
        }
        if config.defaultPrimaryGroupId == nil, let firstGroup = config.modelGroups.first {
            config.defaultPrimaryGroupId = firstGroup.id
        }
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
        guard loadDegradation == .none else {
            logger.error("[RebootGuard] save() suppressed — config load was degraded (\(String(describing: self.loadDegradation))); awaiting post-unlock recovery")
            return
        }
        configRevision &+= 1

        do {
            let data = try JSONEncoder().encode(config)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save provider config: \(error)")
        }

        let snapshot = config
        let prior = lastSavedSnapshot
        lastSavedSnapshot = snapshot
        if let db {
            Task.detached {
                await db.bulkReplace(from: snapshot)
                await Self.emitV3MarkDirty(prior: prior, current: snapshot)
            }
        }

    }

    /// Queue v3 upserts for everything a backup restore changed, relative to the config before the restore.
    func markRestoredRecordsDirty(prior: ProviderConfig) async {
        let current = config
        await Self.emitV3MarkDirty(prior: prior, current: current)
    }

    /// Diff `prior` vs `current` and emit per-record V3 markDirty calls for what changed.
    static func emitV3MarkDirty(
        prior: ProviderConfig?,
        current: ProviderConfig
    ) async {
        guard let prior else {
            for inst in current.instances {
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: inst.id, operation: "upsert")
            }
            for entry in current.modelEntries {
                await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entry.uuid, operation: "upsert")
            }
            for group in current.modelGroups {
                await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: group.id, operation: "upsert")
            }
            return
        }

        let priorInst = Self.dictByIdLastWins(prior.instances.map { ($0.id, $0) })
        let curInst = Self.dictByIdLastWins(current.instances.map { ($0.id, $0) })
        for (id, inst) in curInst {
            if priorInst[id] != inst {
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: id, operation: "upsert")
            }
        }
        let priorPos = Dictionary(uniqueKeysWithValues: prior.instances.enumerated().map { ($1.id, $0) })
        for (idx, inst) in current.instances.enumerated() where priorPos[inst.id] != idx {
            if priorInst[inst.id] == inst {
                await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: inst.id, operation: "upsert")
            }
        }
        for id in priorInst.keys where curInst[id] == nil {
            logger.info("[v3] emitV3MarkDirty: instance \(id.prefix(8)) absent in current snapshot — NOT auto-deleting (explicit removal emits its own tombstone)")
        }

        let priorEntries = Self.dictByIdLastWins(prior.modelEntries.map { ($0.uuid, $0) })
        let curEntries = Self.dictByIdLastWins(current.modelEntries.map { ($0.uuid, $0) })
        for (uuid, entry) in curEntries {
            if priorEntries[uuid] != entry {
                await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: uuid, operation: "upsert")
            }
        }
        for id in priorEntries.keys where curEntries[id] == nil {
            logger.info("[v3] emitV3MarkDirty: entry \(id.prefix(8)) absent in current snapshot — NOT auto-deleting (explicit removal emits its own tombstone)")
        }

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

    /// Build `[String: T]` from a sequence of `(id, value)` pairs where later occurrences win on
    /// duplicates.
    static func dictByIdLastWins<T>(_ pairs: [(String, T)]) -> [String: T] {
        var out: [String: T] = [:]
        out.reserveCapacity(pairs.count)
        for (k, v) in pairs { out[k] = v }
        return out
    }

    /// Reload config from disk (e.g. after iCloud sync overwrites the file).
    func reloadFromDisk() async {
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

    /// Append (or refresh `deletedAt` on) tombstones for the given ids. `mergeProviderConfig` reads these
    /// to suppress resurrection from a peer's older snapshot.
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

