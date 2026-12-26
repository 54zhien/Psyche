import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Start / Stop

    /// [T-icloud-zone-delete-resurrect] Tear the CKSyncEngine down so the
    /// `saveZone` changes it keeps pending for `device-<myId>` and the legacy
    /// `devices` zone cannot land after the user deletes those zones from the
    /// Zones inventory. Deliberately does NOT touch `isEnabled`: this is a
    /// momentary hold, not the user turning sync off, and the preference must
    /// survive so `resumeAfterZonePurge()` can put things back exactly as they
    /// were. Dropping the engine also drops its queued changes, which is the
    /// point — `state.remove(pendingDatabaseChanges:)` has no public spelling
    /// for "forget this saveZone".
    func suspendForZonePurge() {
        guard syncEngine != nil else { return }
        logger.info("[CloudSync] suspending engine for zone purge")
        syncEngine = nil
        stopForegroundSyncTimer()
        pendingSendTask?.cancel()
        pendingSendTask = nil
    }

    /// Restart after a zone purge, but only if sync is still switched on.
    /// `start()` is idempotent, and `queueZonesAndDeviceRecord` now skips any
    /// zone on the purge list, so restarting cannot undo the delete.
    func resumeAfterZonePurge() async {
        guard isEnabled else { return }
        logger.info("[CloudSync] resuming engine after zone purge")
        await start()
    }

    /// [T-icloud-zone-delete-resurrect] Zone names the user has explicitly
    /// deleted from the Zones inventory. Persisted, because the resurrection
    /// otherwise comes back on the NEXT LAUNCH: `start()` unconditionally
    /// re-queues `saveZone` for this device's v1 zone and the legacy `devices`
    /// zone, so without a durable record the zone the user deleted today is
    /// simply re-created tomorrow.
    ///
    /// This is a v1-only tombstone. v1 is the legacy engine being migrated
    /// away from, and re-creating its zones has no value once the user has
    /// deliberately reclaimed that space; if v1 ever genuinely needs the zone
    /// again (sync re-enabled from scratch), `clearZonePurgeTombstones()`
    /// drops the list.
    private static let purgedZonesKey = "cloudSync.v1.purgedZones"

    static var purgedZoneNames: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: purgedZonesKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: purgedZonesKey) }
    }

    static func markZonePurged(_ zoneName: String) {
        var set = purgedZoneNames
        guard !set.contains(zoneName) else { return }
        set.insert(zoneName)
        purgedZoneNames = set
        logger.info("[CloudSync] zone marked purged (will not be re-created): \(zoneName)")
    }

    /// Forget every purge tombstone — used when the user re-enables sync or
    /// runs the "Delete iCloud Data" recovery flow, both of which legitimately
    /// want a clean slate rather than the old suppressions.
    static func clearZonePurgeTombstones() {
        guard !purgedZoneNames.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: purgedZonesKey)
        logger.info("[CloudSync] cleared zone purge tombstones")
    }

    func start() async {
        guard isEnabled else {
            syncStatus = .disabled
            return
        }
        guard syncEngine == nil else { return }

        // [T-ios-reboot-keychain-identity-rotation] Refuse to start on a
        // provisional identity. `start()` is reached from the scenePhase→.active
        // handler, which iOS can run on a background relaunch BEFORE first unlock
        // after a reboot; the Keychain is unreadable in that window, so
        // `DeviceIdentity.deviceId` answers with a throwaway id. Starting here
        // would name the zone `device-provisional-…`, register a duplicate
        // SyncDevice, and orphan this device's real zone — and every
        // `$0.id != DeviceIdentity.deviceId` filter below would then treat our own
        // records as a peer's. Bail; the same handler runs again after unlock (and
        // `syncEngine == nil` still holds, so it starts properly then).
        guard !DeviceIdentity.isProvisional else {
            logger.warning("[CloudSync] start deferred — device identity is provisional (keychain locked after reboot); will start after first unlock")
            return
        }

        guard let container = try? SyncCloudKit.container() else {
            isEnabled = false
            syncStatus = .error(SyncCloudKit.Unavailable().localizedDescription)
            return
        }

        logger.info("[CloudSync] Starting sync engine for device \(DeviceIdentity.zoneName)")

        // Set zone name on ChatStore so markDirty() works
        await ChatStore.shared.setSyncZoneName(DeviceIdentity.zoneName)

        // Detect fresh install: if local DB has no sessions, allow importing
        // own-zone records from iCloud (normally skipped to avoid duplicates).
        let localSessions = await ChatStore.shared.listSessions()
        isRestoringFromCloud = localSessions.isEmpty
        if isRestoringFromCloud {
            logger.info("[CloudSync] Fresh install detected — will import own-zone records from iCloud")
            // Reset backfill key so remote→local merge runs after restore
            UserDefaults.standard.removeObject(forKey: "cloudSync.backfillDone.v1")
        }

        let config: CKSyncEngine.Configuration
        if let state = stateSerialization {
            config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: state,
                delegate: self
            )
        } else {
            config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: nil,
                delegate: self
            )
        }

        let engine = CKSyncEngine(config)
        self.syncEngine = engine

        // Restore global etags (SyncDevice/Skill/ProviderConfig/EnvVar)
        // before any upload so the first post-launch save reuses the
        // server's existing etag instead of colliding with "record to
        // insert already exists".
        loadGlobalEtagCache()

        // Queue zones + device record via CKSyncEngine pending changes (no direct CloudKit calls)
        queueZonesAndDeviceRecord()

        // Discover and subscribe to remote device zones
        await discoverDeviceZones()

        // One-time backfill: merge remote_sessions/messages into local tables
        // (handles data fetched before mergeRemoteSession was added)
        let backfillKey = "cloudSync.backfillDone.v1"
        if !UserDefaults.standard.bool(forKey: backfillKey) {
            await ChatStore.shared.backfillRemoteToLocal()
            UserDefaults.standard.set(true, forKey: backfillKey)
        }

        // Start periodic dirty scanner for skills
        SyncDirtyScanner.shared.start()

        // Start periodic foreground sync (every 60s)
        startForegroundSyncTimer()

        // Pre-compute pending changes so nextRecordZoneChangeBatch can return them synchronously
        await refreshPendingChanges()
    }

    private func startForegroundSyncTimer() {
        foregroundSyncTimer?.invalidate()
        foregroundSyncTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard self.syncEngine != nil else { return }
                let t0 = CFAbsoluteTimeGetCurrent()
                logger.info("[CloudSync] Periodic foreground sync")
                // Reset device record fail counter so periodic sync can retry
                self.deviceRecordFailCount = 0
                self.queueDeviceRecord()
                let t1 = CFAbsoluteTimeGetCurrent()
                // Re-discover device zones periodically in case new devices registered
                await self.discoverDeviceZones()
                let t2 = CFAbsoluteTimeGetCurrent()
                await self.triggerSend()
                let t3 = CFAbsoluteTimeGetCurrent()
                await self.triggerFetch()
                let t4 = CFAbsoluteTimeGetCurrent()
                logger.info("[CloudSync] Periodic sync done: queue=\(String(format: "%.0f", (t1-t0)*1000))ms discover=\(String(format: "%.0f", (t2-t1)*1000))ms send=\(String(format: "%.0f", (t3-t2)*1000))ms fetch=\(String(format: "%.0f", (t4-t3)*1000))ms total=\(String(format: "%.0f", (t4-t0)*1000))ms")
            }
        }
    }

    func stopForegroundSyncTimer() {
        foregroundSyncTimer?.invalidate()
        foregroundSyncTimer = nil
    }

    /// Build CKRecords from dirty records. Must be called OUTSIDE delegate callbacks.
    func refreshPendingChanges() async {
        let refreshStart = CFAbsoluteTimeGetCurrent()
        let enabled = enabledRecordTypes
        let dirtyRecords = await ChatStore.shared.loadDirtyRecords()
            .filter { enabled.contains($0.recordType) }

        // Skip records that are already queued in pendingChanges to avoid
        // building duplicate CKRecords when willSendChanges is called before
        // the previous batch's clearDirtyRecord has completed.
        let alreadyQueued = pendingChanges.queuedRecordNames()
        let filteredDirty = dirtyRecords.filter { dirty in
            let recordName = "\(dirty.recordType):\(dirty.recordId)"
            return !alreadyQueued.contains(recordName)
        }
        guard !filteredDirty.isEmpty else { return }

        // Build CKRecords off the main actor to avoid blocking UI.
        // buildCKRecord reads SQLite (via ChatStore actor), encodes JSON, and may
        // ZIP skill files — all CPU/IO-intensive work that shouldn't run on @MainActor.
        let (records, deleteIDs) = await Task.detached { [weak self] () -> ([CKRecord], [CKRecord.ID]) in
            guard let self else { return ([], []) }
            var records: [CKRecord] = []
            var deleteIDs: [CKRecord.ID] = []

            for dirty in filteredDirty {
                // Guard against empty values — CKRecord.ID throws NSException for empty recordName
                guard !dirty.recordType.isEmpty, !dirty.recordId.isEmpty, !dirty.zoneName.isEmpty else {
                    logger.warning("[CloudSync] Skipping dirty record with empty fields: type='\(dirty.recordType)' id='\(dirty.recordId)' zone='\(dirty.zoneName)'")
                    let recordName = "\(dirty.recordType):\(dirty.recordId)"
                    await ChatStore.shared.clearDirtyRecord(recordName: recordName)
                    continue
                }
                if dirty.operation != "delete" {
                    switch await ChatStore.shared.ordinaryUploadScope(
                        recordType: dirty.recordType, recordId: dirty.recordId
                    ) {
                    case .roomExecution, .missing:
                        await ChatStore.shared.clearDirtyRecord(
                            recordName: "\(dirty.recordType):\(dirty.recordId)",
                            ifOperation: dirty.operation, ifCreatedAtAtMost: dirty.createdAt)
                        continue
                    case .unavailable: continue
                    case .ordinary, .unrelated: break
                    }
                }
                if dirty.operation == "delete" {
                    // Sync the deletion to CloudKit so the cloud record is removed.
                    // Other devices will receive the deletion but won't delete local data —
                    // they just clean up reference tables. The deleted content will only
                    // re-appear in the cloud if it's genuinely modified on another device.
                    let zoneID = CKRecordZone.ID(zoneName: dirty.zoneName)
                    let deleteRecordName = "\(dirty.recordType):\(dirty.recordId)"
                    var deleteRecordID: CKRecord.ID?
                    let deleteOk = noff_try_objc {
                        deleteRecordID = CKRecord.ID(recordName: deleteRecordName, zoneID: zoneID)
                    }
                    guard deleteOk, let deleteRecordID else {
                        logger.error("[CloudSync] CKRecord.ID threw for delete recordName '\(deleteRecordName)' — clearing")
                        await ChatStore.shared.clearDirtyRecord(recordName: deleteRecordName)
                        continue
                    }
                    deleteIDs.append(deleteRecordID)
                    logger.info("[CloudSync] Queued cloud deletion: \(deleteRecordName)")
                } else {
                    if let record = await self.buildCKRecord(type: dirty.recordType, id: dirty.recordId) {
                        records.append(record)
                    } else {
                        // Messages with a failed payload and unstable Skills must remain dirty.
                        // For other types, nil means the record no longer exists — clear it.
                        if dirty.recordType == "Message",
                           await ChatStore.shared.sessionIdForMessage(dirty.recordId) != nil {
                            logger.warning("[CloudSync] Message asset preparation failed; keeping dirty revision")
                            continue
                        }
                        if dirty.recordType == "Skill" {
                            let localExists = await MainActor.run { SkillStore.shared.skills.contains { $0.id == dirty.recordId } }
                            if localExists {
                                logger.info("[SkillSync] QUEUE deferred: '\(dirty.recordId)' still exists but unstable — keeping dirty for next cycle")
                                continue
                            } else {
                                logger.info("[SkillSync] QUEUE clear: '\(dirty.recordId)' no longer exists locally — removing dirty entry")
                            }
                        }
                        let recordName = "\(dirty.recordType):\(dirty.recordId)"
                        logger.debug("[CloudSync] buildCKRecord returned nil for \(recordName), clearing stale dirty")
                        await ChatStore.shared.clearDirtyRecord(recordName: recordName)
                    }
                }
            }
            return (records, deleteIDs)
        }.value

        pendingChanges.append(records: records, deleteIDs: deleteIDs)

        if !records.isEmpty || !deleteIDs.isEmpty {
            let refreshMs = (CFAbsoluteTimeGetCurrent() - refreshStart) * 1000
            var typeCounts: [String: Int] = [:]
            for r in records { typeCounts[r.recordType, default: 0] += 1 }
            let breakdown = typeCounts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            logger.info("[CloudSync] ⏱ refreshPendingChanges: \(records.count) to save, \(deleteIDs.count) to delete in \(String(format: "%.0f", refreshMs))ms (dirty=\(dirtyRecords.count) filtered=\(filteredDirty.count)) [\(breakdown)]")
        }
    }

    func triggerFetch() async {
        guard let engine = syncEngine else { return }
        syncStatus = .syncing
        // Call engine.fetchChanges() in a detached task to avoid re-entering
        // CKSyncEngine from @MainActor context that may overlap with delegate callbacks.
        do {
            try await Task.detached { [engine] in
                try await engine.fetchChanges()
            }.value
            syncStatus = .idle
            lastSyncDate = Date()
        } catch {
            logger.error("[CloudSync] Fetch error: \(error)")
            syncStatus = .error(error.localizedDescription)
        }
    }

    func triggerSend() async {
        guard let engine = syncEngine else { return }
        guard !isSending else {
            logger.debug("[CloudSync] triggerSend skipped — already sending")
            return
        }
        isSending = true
        let s0 = CFAbsoluteTimeGetCurrent()
        await cleanStalePendingRecords()
        let s1 = CFAbsoluteTimeGetCurrent()
        await refreshPendingChanges()
        let s2 = CFAbsoluteTimeGetCurrent()
        syncStatus = .syncing
        do {
            try await Task.detached { [engine] in
                try await engine.sendChanges()
            }.value
            syncStatus = .idle
            lastSyncDate = Date()
        } catch {
            logger.error("[CloudSync] Send error: \(error)")
            syncStatus = .error(error.localizedDescription)
        }
        let s3 = CFAbsoluteTimeGetCurrent()
        logger.info("[CloudSync] triggerSend: cleanStale=\(String(format: "%.0f", (s1-s0)*1000))ms refresh=\(String(format: "%.0f", (s2-s1)*1000))ms sendChanges=\(String(format: "%.0f", (s3-s2)*1000))ms")
        isSending = false
    }

    /// Schedule a debounced send after a short delay (default 3s).
    /// Cancels any previously scheduled send, coalescing rapid markDirty calls.
    func scheduleSend(delay: TimeInterval = 3.0) {
        guard isEnabled, syncEngine != nil else { return }
        pendingSendTask?.cancel()
        pendingSendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return // cancelled
            }
            await self.triggerSend()
        }
    }

    /// Full sync reset: clear all sync state, caches, and remote reference tables,
    /// then re-fetch everything from iCloud and re-upload all local content.
    /// Local data (sessions, messages, skills, files) is never deleted.
    func forceFullSync() async {
        let prior = await ChatStore.shared.countDirtyRecords()
        logger.info("[CloudSync] forceFullSync START priorDirty total=\(prior.total) byType=\(prior.byType)")
        // Start tallying uploads by type — the .sentRecordZoneChanges delegate
        // checks this and bumps counts so we can print a completion summary.
        fullSyncUploadCounts = [:]
        // 1. Tear down the sync engine
        syncEngine = nil

        // 2. Clear CKSyncEngine persisted state (change tokens) so next fetch is full
        stateSerialization = nil
        try? FileManager.default.removeItem(at: stateURL)

        // 3. Clear server record cache (etags) to avoid stale conflict detection
        serverRecordCache.removeAll()
        loadedSessionCaches.removeAll()
        dirtySessionCaches.removeAll()
        sessionCacheLRU.removeAll()
        globalEtagCacheDirty = false
        try? FileManager.default.removeItem(at: sessionCacheDir)
        try? FileManager.default.removeItem(at: globalEtagCacheURL)
        try? FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)

        // 4. Clear remote reference tables (will be re-populated by the full fetch).
        //    Preserve sync_dirty_records so pending local changes still get pushed.
        await ChatStore.shared.clearRemoteReferenceTables()
        knownDevices = []

        // 5. Restart engine, full fetch (merges remote → local)
        await start()
        await triggerFetch()

        // 6. Mark all local content as dirty so everything is re-uploaded.
        //    This ensures the cloud gets the latest local state (e.g. skill files
        //    that were missed due to updatedAt mismatches).
        await markAllLocalContentDirty()

        // 7. Push all dirty records (including our SyncDevice record queued by start())
        await triggerSend()

        // Summary of what actually got uploaded during this full-sync window.
        // Warn about any category with zero uploads — that's the signature of
        // the "iPhone full-synced but iPad saw no Skill/EnvVar" bug and the
        // precise diagnostic the user needs to confirm a fix works.
        let uploadCounts = fullSyncUploadCounts ?? [:]
        fullSyncUploadCounts = nil
        logger.info("[CloudSync] forceFullSync upload tally: \(uploadCounts)")
        for category in ["Session", "Message", "CompactMarker", "SessionFile",
                          "Skill", "ProviderConfig", "EnvVar", "SyncDevice"] {
            if (uploadCounts[category] ?? 0) == 0 {
                logger.warning("[CloudSync] forceFullSync: no \(category) uploaded during full sync")
            }
        }

        // 8. Refresh known devices from DB and notify UI
        knownDevices = await ChatStore.shared.listSyncDevices()
            .filter { $0.id != DeviceIdentity.deviceId }
        NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
        logger.info("[CloudSync] forceFullSync DONE")
    }

    /// Re-mark every local record type as dirty for a full re-upload.
    ///
    /// `forceFullSync` runs this after wiping the CKSyncEngine state/etag
    /// caches. If another device has independently deleted the iCloud data
    /// (per the user's reported scenario), the server zone is effectively
    /// empty and this device's content is the only source of truth — so we
    /// need every local Session/Message/CompactMarker/SessionFile/Skill/
    /// ProviderConfig/EnvVar re-queued. A conservative "only if filesystem
    /// is newer than DB" check (the previous behavior) left Sessions/Messages
    /// untouched and broke cross-device restore after an iCloud wipe.
    private func markAllLocalContentDirty() async {
        // Sessions, messages, compact markers, session files, provider config,
        // env vars — ChatStore already has an enumerate-everything helper used
        // by the Delete-iCloud-Data flow. Reuse it so the two "restart sync
        // from scratch" paths stay in sync.
        // force=true bypasses the once-per-install guard — this caller
        // genuinely needs a full re-mark after wiping cloud state.
        await ChatStore.shared.markAllLocalForReupload(force: true)

        // Skills live in SkillStore's own DB, so enumerate them here and mark
        // each one dirty unconditionally. Unlike the previous filesystem
        // mtime check, we must push every skill even when local state matches
        // the DB — the remote zone may have been wiped and is relying on
        // this device to republish.
        let skills = await MainActor.run { SkillStore.shared.skills }
        for skill in skills {
            await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id)
            logger.info("[CloudSync] markAllLocalContentDirty Skill marked dirty id=\(skill.id) name=\(skill.name) updatedAt=\(skill.updatedAt)")
        }
        if skills.isEmpty {
            logger.warning("[CloudSync] markAllLocalContentDirty: 0 skills on device — no Skill records will be uploaded")
        }

        // SOUL.md is a per-account singleton — only enqueue when the
        // file actually exists, otherwise the dirty row would just
        // keep cycling through buildSoul returning nil.
        let soulURL = await MainActor.run { SoulStore.fileURL }
        if FileManager.default.fileExists(atPath: soulURL.path) {
            await ChatStore.shared.markDirty(recordType: "SoulV2", recordId: "soul")
            logger.info("[CloudSync] markAllLocalContentDirty Soul marked dirty (file present)")
        } else {
            logger.info("[CloudSync] markAllLocalContentDirty: SOUL.md missing on disk — skipping SoulV2 enqueue")
        }

        // GLOBAL.md + recent daily memory logs. Reuses ForceSyncHelper
        // so the file-presence rules stay in lockstep with the manual
        // "Force iCloud Sync" button on the Memory screen.
        let memoryMarked = await ForceSyncHelper.markMemoryDirty()
        logger.info("[CloudSync] markAllLocalContentDirty Memory rows marked: \(memoryMarked)")

        // Summary: count dirty records broken down by type so we can confirm
        // every category actually got queued for upload.
        let after = await ChatStore.shared.countDirtyRecords()
        logger.info("[CloudSync] markAllLocalContentDirty DONE total=\(after.total) byType=\(after.byType)")
        for category in ["Session", "Message", "CompactMarker", "SessionFile",
                          "Skill", "ProviderConfig", "EnvVar",
                          "SoulV2", "MemoryGlobalV2", "MemoryDailyV2"] {
            if (after.byType[category] ?? 0) == 0 {
                logger.warning("[CloudSync] markAllLocalContentDirty: 0 \(category) records queued — category will not be uploaded")
            }
        }
    }

    /// Destructively delete every record this device has uploaded to iCloud across
    /// all of this user's device zones (not just the local device). Local data is
    /// never touched. After the wipe, the engine restarts and re-uploads this
    /// device's local content into a fresh zone.
    ///
    /// Guarded by two UI confirmations — see CloudSyncSettingsView.
    func deleteAllCloudData() async throws {
        let container = try SyncCloudKit.container()
        logger.warning("[CloudSync] Delete iCloud Data: STARTING destructive wipe")
        syncStatus = .syncing
        // [T-icloud-zone-delete-resurrect] This flow ends by re-uploading into
        // a FRESH zone, so any purge tombstone must go — leaving one would
        // suppress the very zone the restart is about to need.
        Self.clearZonePurgeTombstones()

        // 1. Tear down the engine and any pending work so nothing races the wipe.
        syncEngine = nil
        stopForegroundSyncTimer()
        SyncDirtyScanner.shared.stop()
        pendingSendTask?.cancel()
        pendingSendTask = nil

        // 2. Enumerate every zone in this user's private database and delete them.
        //    `allRecordZones()` only returns zones owned by the current iCloud user,
        //    so this cannot touch another user's data. We delete *every* zone
        //    (device-* and the shared "devices" zone) — deleting a zone removes
        //    every record it contains in a single server operation.
        let db = container.privateCloudDatabase
        var deletedZones = 0
        var failedZones: [String] = []
        do {
            let zones = try await Task.detached { try await db.allRecordZones() }.value
            logger.warning("[CloudSync] Delete iCloud Data: found \(zones.count) zones to delete")
            for zone in zones {
                do {
                    _ = try await Task.detached {
                        try await db.deleteRecordZone(withID: zone.zoneID)
                    }.value
                    deletedZones += 1
                    logger.warning("[CloudSync] Delete iCloud Data: deleted zone \(zone.zoneID.zoneName)")
                } catch {
                    failedZones.append(zone.zoneID.zoneName)
                    logger.error("[CloudSync] Delete iCloud Data: failed to delete zone \(zone.zoneID.zoneName): \(error)")
                }
            }
        } catch {
            logger.error("[CloudSync] Delete iCloud Data: failed to list zones: \(error)")
            syncStatus = .error("Failed to list iCloud zones")
            throw error
        }

        // 3. Clear all local sync bookkeeping so the next start() begins from scratch.
        //    Local sessions/messages/files are NOT touched — only sync state is cleared.
        stateSerialization = nil
        try? FileManager.default.removeItem(at: stateURL)
        serverRecordCache.removeAll()
        loadedSessionCaches.removeAll()
        dirtySessionCaches.removeAll()
        sessionCacheLRU.removeAll()
        globalEtagCacheDirty = false
        try? FileManager.default.removeItem(at: sessionCacheDir)
        try? FileManager.default.removeItem(at: globalEtagCacheURL)
        try? FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)
        await ChatStore.shared.clearAllRemoteTables() // also wipes sync_dirty_records
        knownDevices = []
        lastSyncDate = nil

        // 4. Re-mark all local content as dirty so the next send re-populates the
        //    fresh zone from this device's local state. Category toggles still apply.
        // force=true: this is the "Delete iCloud Data" recovery flow,
        // explicitly the case the once-per-install guard exempts.
        await ChatStore.shared.markAllLocalForReupload(force: true)
        // Skills live in SkillStore — enumerate and mark each dirty so they
        // get re-uploaded alongside sessions/messages.
        let skillsForReupload = await MainActor.run { SkillStore.shared.skills }
        for skill in skillsForReupload {
            await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id)
            logger.info("[CloudSync] Delete iCloud Data Skill marked dirty id=\(skill.id) name=\(skill.name)")
        }
        if !skillsForReupload.isEmpty {
            logger.info("[CloudSync] Delete iCloud Data: marked \(skillsForReupload.count) skills dirty for reupload")
        } else {
            logger.warning("[CloudSync] Delete iCloud Data: 0 skills on device — no Skill records will be uploaded")
        }
        let dirtyAfter = await ChatStore.shared.countDirtyRecords()
        logger.info("[CloudSync] Delete iCloud Data: dirty records after reupload-mark total=\(dirtyAfter.total) byType=\(dirtyAfter.byType)")

        // 5. Restart the sync engine — it will re-create this device's zone on
        //    first send and push everything we just marked dirty.
        await start()
        await triggerSend()

        if failedZones.isEmpty {
            logger.warning("[CloudSync] Delete iCloud Data: DONE (deleted \(deletedZones) zones, re-uploading local state)")
            syncStatus = .idle
            NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
        } else {
            let msg = "Deleted \(deletedZones) zones; \(failedZones.count) failed"
            logger.error("[CloudSync] Delete iCloud Data: partial failure — \(msg)")
            syncStatus = .error(msg)
        }
    }

    /// Full state wipe for account switches — clears everything including dirty records.
    func resetSyncState() async {
        syncEngine = nil
        stateSerialization = nil
        try? FileManager.default.removeItem(at: stateURL)
        serverRecordCache.removeAll()
        loadedSessionCaches.removeAll()
        dirtySessionCaches.removeAll()
        sessionCacheLRU.removeAll()
        try? FileManager.default.removeItem(at: sessionCacheDir)
        try? FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)
        await ChatStore.shared.clearAllRemoteTables()
        knownDevices = []
        lastSyncDate = nil
        syncStatus = .idle
    }

    /// Remove any CKSyncEngine pending saves not backed by a dirty record.
    /// Prevents "ghost" pendings left from crash recovery that block the queue.
    private func cleanStalePendingRecords() async {
        guard let engine = syncEngine else { return }
        let dirtyRecords = await ChatStore.shared.loadDirtyRecords()
        let dirtyNames = Set(dirtyRecords.map { "\($0.recordType):\($0.recordId)" })

        var staleChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for pending in engine.state.pendingRecordZoneChanges {
            if case .saveRecord(let recordID) = pending {
                let name = recordID.recordName
                if !dirtyNames.contains(name) {
                    staleChanges.append(pending)
                }
            }
        }
        if !staleChanges.isEmpty {
            logger.info("[CloudSync] Removing \(staleChanges.count) stale pending records")
            engine.state.remove(pendingRecordZoneChanges: staleChanges)
        }
    }
}
