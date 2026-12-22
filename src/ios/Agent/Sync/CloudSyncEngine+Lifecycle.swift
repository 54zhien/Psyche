import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Start / Stop

    /// Tear the CKSyncEngine down so the `saveZone` changes it keeps pending for `device-<myId>` and the
    /// legacy `devices` zone cannot land after the user deletes those zones from the Zones inventory.
    func suspendForZonePurge() {
        guard syncEngine != nil else { return }
        logger.info("[CloudSync] suspending engine for zone purge")
        syncEngine = nil
        stopForegroundSyncTimer()
        pendingSendTask?.cancel()
        pendingSendTask = nil
    }

    /// Restart after a zone purge, but only if sync is still switched on. `start()` is idempotent, and
    /// `queueZonesAndDeviceRecord` now skips any zone on the purge list, so restarting cannot undo the
    /// delete.
    func resumeAfterZonePurge() async {
        guard isEnabled else { return }
        logger.info("[CloudSync] resuming engine after zone purge")
        await start()
    }

    /// Zone names the user has explicitly deleted from the Zones inventory.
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

    /// Forget every purge tombstone - used when the user re-enables sync or runs the "Delete iCloud Data"
    /// recovery flow, both of which legitimately want a clean slate rather than the old suppressions.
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

        guard !DeviceIdentity.isProvisional else {
            logger.warning("[CloudSync] start deferred — device identity is provisional (keychain locked after reboot); will start after first unlock")
            return
        }

        logger.info("[CloudSync] Starting sync engine for device \(DeviceIdentity.zoneName)")

        await ChatStore.shared.setSyncZoneName(DeviceIdentity.zoneName)

        let localSessions = await ChatStore.shared.listSessions()
        isRestoringFromCloud = localSessions.isEmpty
        if isRestoringFromCloud {
            logger.info("[CloudSync] Fresh install detected — will import own-zone records from iCloud")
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

        loadGlobalEtagCache()

        queueZonesAndDeviceRecord()

        await discoverDeviceZones()

        let backfillKey = "cloudSync.backfillDone.v1"
        if !UserDefaults.standard.bool(forKey: backfillKey) {
            await ChatStore.shared.backfillRemoteToLocal()
            UserDefaults.standard.set(true, forKey: backfillKey)
        }

        SyncDirtyScanner.shared.start()

        startForegroundSyncTimer()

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
                self.deviceRecordFailCount = 0
                self.queueDeviceRecord()
                let t1 = CFAbsoluteTimeGetCurrent()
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

    /// Build CKRecords from dirty records.
    func refreshPendingChanges() async {
        let refreshStart = CFAbsoluteTimeGetCurrent()
        let enabled = enabledRecordTypes
        let dirtyRecords = await ChatStore.shared.loadDirtyRecords()
            .filter { enabled.contains($0.recordType) }

        let alreadyQueued = pendingChanges.queuedRecordNames()
        let filteredDirty = dirtyRecords.filter { dirty in
            let recordName = "\(dirty.recordType):\(dirty.recordId)"
            return !alreadyQueued.contains(recordName)
        }
        guard !filteredDirty.isEmpty else { return }

        let (records, deleteIDs) = await Task.detached { [weak self] () -> ([CKRecord], [CKRecord.ID]) in
            guard let self else { return ([], []) }
            var records: [CKRecord] = []
            var deleteIDs: [CKRecord.ID] = []

            for dirty in filteredDirty {
                guard !dirty.recordType.isEmpty, !dirty.recordId.isEmpty, !dirty.zoneName.isEmpty else {
                    logger.warning("[CloudSync] Skipping dirty record with empty fields: type='\(dirty.recordType)' id='\(dirty.recordId)' zone='\(dirty.zoneName)'")
                    let recordName = "\(dirty.recordType):\(dirty.recordId)"
                    await ChatStore.shared.clearDirtyRecord(recordName: recordName)
                    continue
                }
                if dirty.operation == "delete" {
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
    func scheduleSend(delay: TimeInterval = 3.0) {
        guard isEnabled, syncEngine != nil else { return }
        pendingSendTask?.cancel()
        pendingSendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            await self.triggerSend()
        }
    }

    /// Full sync reset: clear all sync state, caches, and remote reference tables, then re-fetch everything
    /// from iCloud and re-upload all local content.
    func forceFullSync() async {
        let prior = await ChatStore.shared.countDirtyRecords()
        logger.info("[CloudSync] forceFullSync START priorDirty total=\(prior.total) byType=\(prior.byType)")
        fullSyncUploadCounts = [:]
        syncEngine = nil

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

        await ChatStore.shared.clearRemoteReferenceTables()
        knownDevices = []

        await start()
        await triggerFetch()

        await markAllLocalContentDirty()

        await triggerSend()

        let uploadCounts = fullSyncUploadCounts ?? [:]
        fullSyncUploadCounts = nil
        logger.info("[CloudSync] forceFullSync upload tally: \(uploadCounts)")
        for category in ["Session", "Message", "CompactMarker", "SessionFile",
                          "Skill", "ProviderConfig", "EnvVar", "SyncDevice"] {
            if (uploadCounts[category] ?? 0) == 0 {
                logger.warning("[CloudSync] forceFullSync: no \(category) uploaded during full sync")
            }
        }

        knownDevices = await ChatStore.shared.listSyncDevices()
            .filter { $0.id != DeviceIdentity.deviceId }
        NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
        logger.info("[CloudSync] forceFullSync DONE")
    }

    /// Re-mark every local record type as dirty for a full re-upload.
    private func markAllLocalContentDirty() async {
        await ChatStore.shared.markAllLocalForReupload(force: true)

        let skills = await MainActor.run { SkillStore.shared.skills }
        for skill in skills {
            await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id)
            logger.info("[CloudSync] markAllLocalContentDirty Skill marked dirty id=\(skill.id) name=\(skill.name) updatedAt=\(skill.updatedAt)")
        }
        if skills.isEmpty {
            logger.warning("[CloudSync] markAllLocalContentDirty: 0 skills on device — no Skill records will be uploaded")
        }

        let soulURL = await MainActor.run { SoulStore.fileURL }
        if FileManager.default.fileExists(atPath: soulURL.path) {
            await ChatStore.shared.markDirty(recordType: "SoulV2", recordId: "soul")
            logger.info("[CloudSync] markAllLocalContentDirty Soul marked dirty (file present)")
        } else {
            logger.info("[CloudSync] markAllLocalContentDirty: SOUL.md missing on disk — skipping SoulV2 enqueue")
        }

        let memoryMarked = await ForceSyncHelper.markMemoryDirty()
        logger.info("[CloudSync] markAllLocalContentDirty Memory rows marked: \(memoryMarked)")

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

    /// Destructively delete every record this device has uploaded to iCloud across all of this user's
    /// device zones (not just the local device).
    func deleteAllCloudData() async throws {
        logger.warning("[CloudSync] Delete iCloud Data: STARTING destructive wipe")
        syncStatus = .syncing
        Self.clearZonePurgeTombstones()

        syncEngine = nil
        stopForegroundSyncTimer()
        SyncDirtyScanner.shared.stop()
        pendingSendTask?.cancel()
        pendingSendTask = nil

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
        await ChatStore.shared.clearAllRemoteTables()
        knownDevices = []
        lastSyncDate = nil

        await ChatStore.shared.markAllLocalForReupload(force: true)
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

    /// Full state wipe for account switches - clears everything including dirty records.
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
