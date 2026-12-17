import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

// MARK: - CKSyncEngineDelegate

@available(iOS 17.0, *)
extension CloudSyncEngine: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        // CKSyncEngine requires that delegate callbacks don't re-enter the engine.
        // Use Task.detached to avoid actor isolation issues, and fire-and-forget for
        // events that don't need to block the engine.
        switch event {
        case .stateUpdate(let stateUpdate):
            Task { @MainActor [weak self] in
                self?.saveState(stateUpdate.stateSerialization)
            }

        case .accountChange(let accountChange):
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch accountChange.changeType {
                case .signIn:
                    logger.info("[CloudSync] Account signed in")
                    self.queueZonesAndDeviceRecord()
                case .signOut:
                    logger.info("[CloudSync] Account signed out")
                    self.syncStatus = .error("Not signed in to iCloud")
                case .switchAccounts:
                    logger.info("[CloudSync] Account switched")
                    await self.resetSyncState()
                    await self.start()
                @unknown default:
                    break
                }
            }

        case .fetchedDatabaseChanges(let dbChanges):
            for modification in dbChanges.modifications {
                let zoneName = modification.zoneID.zoneName
                if zoneName.hasPrefix("device-") {
                    logger.info("[CloudSync] Discovered remote device zone: \(zoneName)")
                }
            }

        case .fetchedRecordZoneChanges(let zoneChanges):
            Task.detached { [weak self] in
                guard let self else { return }
                let ownDeviceId = await MainActor.run { DeviceIdentity.deviceId }
                // Only count changes from OTHER devices (not our own zone echoed back).
                let hasRemoteModifications = zoneChanges.modifications.contains { mod in
                    let zoneDeviceId = mod.record.recordID.zoneID.zoneName.replacingOccurrences(of: "device-", with: "")
                    return zoneDeviceId != ownDeviceId
                }
                let hasRemoteDeletions = zoneChanges.deletions.contains { del in
                    let zoneDeviceId = del.recordID.zoneID.zoneName.replacingOccurrences(of: "device-", with: "")
                    return zoneDeviceId != ownDeviceId
                }
                if hasRemoteModifications || hasRemoteDeletions {
                    await MainActor.run { self.fetchHadRemoteChanges = true }
                }
                let knownDevices = await MainActor.run { self.knownDevices }
                for modification in zoneChanges.modifications {
                    let rec = modification.record
                    let zoneName = rec.recordID.zoneID.zoneName
                    let deviceId = zoneName.replacingOccurrences(of: "device-", with: "")
                    let deviceName = knownDevices.first(where: { $0.id == deviceId })?.deviceName
                    // V2 record types belong to v2 transport; v1 just sees
                    // them when fetching psyche-shared. Skip logging to
                    // avoid tens of thousands of noise lines during
                    // migration.
                    if rec.recordType.hasSuffix("V2") { continue }
                    logger.info("[iCloud] fetchedRecordZoneChanges: type=\(rec.recordType) recordName=\(rec.recordID.recordName) zone=\(zoneName)")
                    await MainActor.run {
                        SyncLogStore.shared.append(SyncLogEntry(
                            timestamp: Date(), direction: .received,
                            recordType: rec.recordType,
                            recordName: rec.recordID.recordName,
                            summary: Self.summaryForRecord(rec),
                            detail: zoneName,
                            deviceName: deviceName ?? deviceId
                        ))
                    }
                    await self.processRemoteRecord(rec)
                }
                // Collect session IDs that are being deleted in this batch so
                // message-level deletions can distinguish "session deleted" (ignore)
                // from "individual message deleted" (propagate to keep lists in sync).
                let deletedSessionIds: Set<String> = Set(zoneChanges.deletions.compactMap { del in
                    guard del.recordType == "Session" else { return nil }
                    let name = del.recordID.recordName
                    // recordName = "Session:sessionId"
                    return name.contains(":") ? String(name.split(separator: ":", maxSplits: 1).last ?? "") : name
                })

                for deletion in zoneChanges.deletions {
                    let zoneName = deletion.recordID.zoneID.zoneName
                    let deviceId = zoneName.replacingOccurrences(of: "device-", with: "")
                    let deviceName = knownDevices.first(where: { $0.id == deviceId })?.deviceName
                    await MainActor.run {
                        SyncLogStore.shared.append(SyncLogEntry(
                            timestamp: Date(), direction: .received,
                            recordType: "Delete:\(deletion.recordType)",
                            recordName: deletion.recordID.recordName,
                            summary: Self.summaryForRecordName(deletion.recordID.recordName, type: deletion.recordType),
                            detail: zoneName,
                            deviceName: deviceName ?? deviceId
                        ))
                    }
                    await self.processRemoteDeletion(deletion.recordID, recordType: deletion.recordType, deletedSessionIds: deletedSessionIds)
                }
                await MainActor.run { [weak self] in self?.lastSyncDate = Date() }
            }

        case .sentRecordZoneChanges(let sentChanges):
            // Process results off the main thread to avoid blocking UI.
            // Only hop to MainActor for state mutations (cacheServerRecord, etc.).
            Task { [weak self] in
                guard let self else { return }
                let batchStart = CFAbsoluteTimeGetCurrent()
                let savedCount = sentChanges.savedRecords.count
                let failedCount = sentChanges.failedRecordSaves.count
                let deletedCount = sentChanges.deletedRecordIDs.count
                // Count by type
                var savedTypes: [String: Int] = [:]
                for r in sentChanges.savedRecords { savedTypes[r.recordType, default: 0] += 1 }
                let typeBreakdown = savedTypes.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                logger.info("[CloudSync] ⏱ sentRecordZoneChanges: saved=\(savedCount) failed=\(failedCount) deleted=\(deletedCount) [\(typeBreakdown)]")

                // -- Collect all data off MainActor, batch state updates at the end --
                var syncLogEntries: [SyncLogEntry] = []
                var syncedSessionIds: [String] = []
                var recordNamesToClean: [String] = []
                var serverRecordsToCache: [CKRecord] = []
                var savedRecordsToCache: [CKRecord] = []
                var recordIDsToRemove: [CKRecord.ID] = []
                var hasSyncDeviceConflict = false
                var hasSyncDeviceSaved = false
                // [T-icloud-notfound-retry-loop] Snapshot the MainActor-isolated
                // once-guard for the off-MainActor classification gate; collect
                // mutations into locals and apply them inside the MainActor block.
                let clearedSnapshot = await MainActor.run { self.unknownItemEtagCleared }
                var unknownItemMarkInserted: [String] = []   // recreate attempted now
                var unknownItemMarkCleared: [String] = []     // saved -> reset budget

                // Process successful saves
                for saved in sentChanges.savedRecords {
                    logger.debug("[CloudSync] Saved record: \(saved.recordID.recordName)")
                    savedRecordsToCache.append(saved)
                    recordNamesToClean.append(saved.recordID.recordName)
                    // [T-icloud-notfound-retry-loop] A successful save (incl. a
                    // post-NOT_FOUND recreate) refreshes the recovery budget, so
                    // a future legitimate NOT_FOUND on this record is recoverable
                    // again. Also bounds the set: healthy records don't linger.
                    unknownItemMarkCleared.append(saved.recordID.recordName)
                    if saved.recordType == "SyncDevice" { hasSyncDeviceSaved = true }
                    if saved.recordType == "Session" {
                        let parts = saved.recordID.recordName.split(separator: ":", maxSplits: 1)
                        if parts.count > 1 { syncedSessionIds.append(String(parts[1])) }
                    }
                }

                // Process failed saves
                var conflictRetryIDs: [CKRecord.ID] = []
                var transientRetryIDs: [CKRecord.ID] = []
                // Records whose stale etag must be evicted from serverRecordCache
                // after a NOT_FOUND, so the next rebuild re-creates them clean.
                // [T-icloud-notfound-retry-loop]
                var unknownItemEtagToClear: [CKRecord.ID] = []
                for failed in sentChanges.failedRecordSaves {
                    let recordName = failed.record.recordID.recordName
                    logger.error("[CloudSync] Failed to save: \(recordName) — \(failed.error)")
                    if failed.error.code == .serverRecordChanged {
                        let localTag = failed.record.recordChangeTag ?? "(nil)"
                        let serverTag = failed.error.serverRecord?.recordChangeTag ?? "(nil)"
                        logger.info("[CloudSync] serverRecordChanged \(failed.record.recordType) \(recordName) localEtag=\(localTag) serverEtag=\(serverTag)")
                        if let serverRecord = failed.error.serverRecord {
                            serverRecordsToCache.append(serverRecord)
                        }
                        if failed.record.recordType == "SyncDevice" {
                            hasSyncDeviceConflict = true
                        } else {
                            // Re-queue non-SyncDevice conflicts explicitly.
                            // The engine clears failed records from its pending
                            // state, so without this the record would only be
                            // retried when something else re-marks it dirty —
                            // which is what drove the repeating 3-minute
                            // CONFLICT Skill/ProviderConfig loops seen in the
                            // 2026-04-20 diagnostic.
                            conflictRetryIDs.append(failed.record.recordID)
                        }
                    } else if Self.isTransientCKError(failed.error) {
                        // Transient (network, throttling, server busy). Keep
                        // the dirty mark in DB and re-queue with the engine so
                        // the record is retried on the next send. Without
                        // this, a single TLS / network blip on a batch
                        // permanently strands those rows: clearDirtyRecord
                        // would forget them locally while the cloud never
                        // received them. See T-icloudsync-diag.
                        logger.warning("[CloudSync] transient save error — re-queueing \(failed.record.recordType) \(recordName) (code=\(failed.error.code.rawValue))")
                        transientRetryIDs.append(failed.record.recordID)
                    } else if failed.error.code == .unknownItem,
                              !clearedSnapshot.contains(recordName) {
                        // NOT_FOUND ("recordChangeTag specified, but record not
                        // found"): our cached etag points at a server record
                        // that no longer exists (peer-deleted / zone wiped).
                        // Clearing the dirty mark alone is NOT enough: SyncDevice
                        // is re-queued on every heartbeat and ProviderConfig on
                        // every config change, and queueDeviceRecord /
                        // buildCKRecord both rebuild from `serverRecordCache`
                        // (line ~966 / ~1012), so the STALE ETAG would be reused
                        // and CloudKit would return NOT_FOUND again — the forever
                        // retry loop seen in the 2026-06-04 diagnostic
                        // (ProviderConfig + SyncDevice looping every few seconds
                        // for ~47 min). [T-icloud-notfound-retry-loop]
                        //
                        // Drop the stale etag so the next rebuild produces a
                        // clean, etag-less CKRecord that CloudKit accepts as a
                        // fresh create. Do NOT clear the dirty mark — we WANT the
                        // record re-sent (as a create) on the next pass. Gated by
                        // unknownItemEtagCleared so if the etag-less recreate
                        // ITSELF keeps failing NOT_FOUND we don't loop forever;
                        // the second NOT_FOUND falls through to the permanent
                        // branch (clears dirty + drops). The marker is cleared on
                        // a successful save so a later legitimate NOT_FOUND is
                        // recoverable again.
                        logger.warning("[CloudSync] NOT_FOUND \(failed.record.recordType) \(recordName) — clearing stale etag so next send re-creates the record")
                        unknownItemMarkInserted.append(recordName)
                        unknownItemEtagToClear.append(failed.record.recordID)
                        recordIDsToRemove.append(failed.record.recordID)
                    } else {
                        if failed.error.code == .unknownItem {
                            // Recreate already attempted and still NOT_FOUND —
                            // stop looping: clear dirty + drop from pending.
                            logger.error("[CloudSync] NOT_FOUND \(failed.record.recordType) \(recordName) — recreate already attempted, permanent-failing")
                        }
                        // Permanent failure (badRequest, invalidArguments,
                        // unknown record-type, etc.) — drop dirty mark and
                        // remove from pending so we don't retry forever.
                        recordNamesToClean.append(recordName)
                        recordIDsToRemove.append(failed.record.recordID)
                    }
                }

                // Process deletes
                for (recordID, deleteError) in sentChanges.failedRecordDeletes {
                    logger.warning("[CloudSync] Failed to delete: \(recordID.recordName) — \(deleteError)")
                    recordNamesToClean.append(recordID.recordName)
                }
                for deletedID in sentChanges.deletedRecordIDs {
                    recordNamesToClean.append(deletedID.recordName)
                }

                // Clear dirty records in DB (ChatStore is an actor, safe from any context)
                for name in recordNamesToClean {
                    await ChatStore.shared.clearDirtyRecord(recordName: name)
                }
                for sid in syncedSessionIds {
                    await ChatStore.shared.markSessionSynced(id: sid)
                }

                // Batch all MainActor state updates into a single hop
                // [T-swift6-sendable-hop] This hop is a @Sendable closure,
                // so it may not read the enclosing local `var`s. Snapshot the
                // accumulators gathered off-MainActor first; nothing writes
                // them between here and the closure body.
                let savedRecordsSnapshot = savedRecordsToCache
                let syncDeviceSavedSnapshot = hasSyncDeviceSaved
                let serverRecordsSnapshot = serverRecordsToCache
                let unknownEtagClearSnapshot = unknownItemEtagToClear
                let unknownEtagInsertSnapshot = unknownItemMarkInserted
                let unknownEtagRemoveSnapshot = unknownItemMarkCleared
                let syncDeviceConflictSnapshot = hasSyncDeviceConflict
                let conflictRetrySnapshot = conflictRetryIDs
                let transientRetrySnapshot = transientRetryIDs
                let recordIDsToRemoveSnapshot = recordIDsToRemove
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    // Cache saved records (etags)
                    for record in savedRecordsSnapshot {
                        self.cacheServerRecord(record)
                    }
                    if syncDeviceSavedSnapshot { self.deviceRecordFailCount = 0 }
                    // Tally successful uploads into the full-sync bucket if
                    // one is currently active (see `forceFullSync`).
                    if self.fullSyncUploadCounts != nil {
                        for record in savedRecordsSnapshot {
                            self.fullSyncUploadCounts?[record.recordType, default: 0] += 1
                        }
                    }
                    // Cache conflict server records (etags for retry)
                    for record in serverRecordsSnapshot {
                        self.cacheServerRecord(record)
                    }
                    // Evict stale etags for NOT_FOUND records so the next send
                    // rebuilds them as fresh creates (breaks the retry loop).
                    // Flag the matching cache tier dirty (per-session vs global)
                    // so the cleared etag survives an app restart — mirroring
                    // cacheServerRecord's tiering. [T-icloud-notfound-retry-loop]
                    if !unknownEtagClearSnapshot.isEmpty {
                        for rid in unknownEtagClearSnapshot {
                            let cached = self.serverRecordCache[rid]
                            self.serverRecordCache.removeValue(forKey: rid)
                            if let rtype = cached?.recordType,
                               Self.sessionRecordTypes.contains(rtype),
                               let sessionId = Self.extractSessionId(from: rid.recordName, type: rtype) {
                                self.dirtySessionCaches.insert(sessionId)
                            } else {
                                self.globalEtagCacheDirty = true
                            }
                        }
                        logger.info("[CloudSync] cleared \(unknownEtagClearSnapshot.count) stale etag(s) after NOT_FOUND; records will re-create on next send")
                    }
                    // Apply the once-guard mutations collected off-MainActor.
                    // [T-icloud-notfound-retry-loop]
                    for name in unknownEtagInsertSnapshot { self.unknownItemEtagCleared.insert(name) }
                    for name in unknownEtagRemoveSnapshot { self.unknownItemEtagCleared.remove(name) }
                    if syncDeviceConflictSnapshot {
                        self.deviceRecordFailCount += 1
                        if self.deviceRecordFailCount < 3 { self.queueDeviceRecord() }
                    }
                    // Re-queue conflicted records so the engine retries the
                    // save now that `serverRecordCache` holds the fresh etag.
                    if !conflictRetrySnapshot.isEmpty {
                        self.syncEngine?.state.add(pendingRecordZoneChanges: conflictRetrySnapshot.map { .saveRecord($0) })
                        logger.info("[CloudSync] re-queued \(conflictRetrySnapshot.count) records for immediate retry after serverRecordChanged")
                    }
                    // Re-queue transient-error records (network, throttling,
                    // server busy) so they actually get retried instead of
                    // having their dirty marks cleared. The dirty rows in DB
                    // are NOT cleared for these — clearDirtyRecord was only
                    // called for permanent-failure recordNames above.
                    if !transientRetrySnapshot.isEmpty {
                        self.syncEngine?.state.add(pendingRecordZoneChanges: transientRetrySnapshot.map { .saveRecord($0) })
                        logger.info("[CloudSync] re-queued \(transientRetrySnapshot.count) records after transient save error")
                    }
                    // Remove non-recoverable failures from pending queue
                    if !recordIDsToRemoveSnapshot.isEmpty {
                        self.syncEngine?.state.remove(pendingRecordZoneChanges: recordIDsToRemoveSnapshot.map { .saveRecord($0) })
                    }
                    // Write SyncLog entries (batched)
                    let now = Date()
                    for saved in sentChanges.savedRecords {
                        SyncLogStore.shared.append(SyncLogEntry(
                            timestamp: now, direction: .sent,
                            recordType: saved.recordType,
                            recordName: saved.recordID.recordName,
                            summary: Self.summaryForRecord(saved),
                            detail: saved.recordID.zoneID.zoneName,
                            deviceName: nil
                        ))
                    }
                    for failed in sentChanges.failedRecordSaves {
                        let dir: SyncLogEntry.Direction = failed.error.code == .serverRecordChanged ? .conflict : .error
                        SyncLogStore.shared.append(SyncLogEntry(
                            timestamp: now, direction: dir,
                            recordType: failed.record.recordType,
                            recordName: failed.record.recordID.recordName,
                            summary: Self.summaryForRecord(failed.record),
                            detail: failed.error.code == .serverRecordChanged
                                ? "Server record changed, will retry with updated etag"
                                : failed.error.localizedDescription,
                            deviceName: nil
                        ))
                    }
                    // Persist per-session etag caches
                    self.flushDirtySessionCaches()
                    // Persist global etag cache (Skill/EnvVar/ProviderConfig/SyncDevice)
                    self.flushGlobalEtagCacheIfNeeded()
                }

                let batchMs = (CFAbsoluteTimeGetCurrent() - batchStart) * 1000
                if batchMs > 500 {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        logger.warning("[CloudSync] ⏱ sentRecordZoneChanges total: \(String(format: "%.0f", batchMs))ms (saved=\(savedCount) cacheSize=\(self.serverRecordCache.count)) ⚠️ SLOW")
                    }
                }
            }

        case .willFetchChanges:
            Task { @MainActor [weak self] in
                self?.syncStatus = .syncing
                self?.fetchHadRemoteChanges = false
            }

        case .didFetchChanges:
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isRestoringFromCloud {
                    logger.info("[CloudSync] Cloud restore complete — resuming normal sync mode")
                    self.isRestoringFromCloud = false
                }
                self.syncStatus = .idle
                self.lastSyncDate = Date()
                if self.fetchHadRemoteChanges {
                    logger.info("[iCloud] didFetchChanges completed WITH changes, posting notification")
                    NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
                } else {
                    logger.info("[iCloud] didFetchChanges completed, no remote changes — skipping notification")
                }
            }

        case .willSendChanges:
            // Don't call refreshPendingChanges here — this is a delegate callback
            // where async work may not complete before nextRecordZoneChangeBatch runs.
            // refreshPendingChanges is called in triggerSend() BEFORE engine.sendChanges().
            Task { @MainActor [weak self] in
                self?.syncStatus = .syncing
            }

        case .didSendChanges:
            // Don't manually retry here. CKSyncEngine manages its own send cycles —
            // if pendingChanges still has records, it will call willSendChanges again.
            // Manual triggerSend() caused double refreshPendingChanges (once from
            // willSendChanges callback, once from the retry), building duplicate
            // CKRecords that hit "record to insert already exists" errors.
            Task { @MainActor [weak self] in
                self?.syncStatus = .idle
            }

        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        // No await — reads from thread-safe PendingRecordChanges, no re-entry possible.
        let (allRecords, allDeleteIDs) = pendingChanges.takeAll()

        guard !allRecords.isEmpty || !allDeleteIDs.isEmpty else { return nil }

        // CloudKit enforces a 400-item batch limit. Prioritize deletes (small),
        // then records. Overflow goes back into pendingChanges for next cycle.
        let maxBatchSize = 400
        let deleteIDs = Array(allDeleteIDs.prefix(maxBatchSize))
        let remaining = maxBatchSize - deleteIDs.count
        let records = Array(allRecords.prefix(remaining))

        // Put overflow back for next batch
        let overflowRecords = Array(allRecords.dropFirst(remaining))
        let overflowDeletes = Array(allDeleteIDs.dropFirst(maxBatchSize))
        if !overflowRecords.isEmpty || !overflowDeletes.isEmpty {
            pendingChanges.append(records: overflowRecords, deleteIDs: overflowDeletes)
        }

        return CKSyncEngine.RecordZoneChangeBatch(
            recordsToSave: records,
            recordIDsToDelete: deleteIDs,
            atomicByZone: false
        )
    }
}
