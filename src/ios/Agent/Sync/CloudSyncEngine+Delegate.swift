import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

// MARK: - CKSyncEngineDelegate

@available(iOS 17.0, *)
extension CloudSyncEngine: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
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
                let deletedSessionIds: Set<String> = Set(zoneChanges.deletions.compactMap { del in
                    guard del.recordType == "Session" else { return nil }
                    let name = del.recordID.recordName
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
            Task { [weak self] in
                guard let self else { return }
                let batchStart = CFAbsoluteTimeGetCurrent()
                let savedCount = sentChanges.savedRecords.count
                let failedCount = sentChanges.failedRecordSaves.count
                let deletedCount = sentChanges.deletedRecordIDs.count
                var savedTypes: [String: Int] = [:]
                for r in sentChanges.savedRecords { savedTypes[r.recordType, default: 0] += 1 }
                let typeBreakdown = savedTypes.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                logger.info("[CloudSync] ⏱ sentRecordZoneChanges: saved=\(savedCount) failed=\(failedCount) deleted=\(deletedCount) [\(typeBreakdown)]")

                var syncLogEntries: [SyncLogEntry] = []
                var syncedSessionIds: [String] = []
                var recordNamesToClean: [String] = []
                var serverRecordsToCache: [CKRecord] = []
                var savedRecordsToCache: [CKRecord] = []
                var recordIDsToRemove: [CKRecord.ID] = []
                var hasSyncDeviceConflict = false
                var hasSyncDeviceSaved = false
                let clearedSnapshot = await MainActor.run { self.unknownItemEtagCleared }
                var unknownItemMarkInserted: [String] = []
                var unknownItemMarkCleared: [String] = []

                for saved in sentChanges.savedRecords {
                    logger.debug("[CloudSync] Saved record: \(saved.recordID.recordName)")
                    savedRecordsToCache.append(saved)
                    recordNamesToClean.append(saved.recordID.recordName)
                    unknownItemMarkCleared.append(saved.recordID.recordName)
                    if saved.recordType == "SyncDevice" { hasSyncDeviceSaved = true }
                    if saved.recordType == "Session" {
                        let parts = saved.recordID.recordName.split(separator: ":", maxSplits: 1)
                        if parts.count > 1 { syncedSessionIds.append(String(parts[1])) }
                    }
                }

                var conflictRetryIDs: [CKRecord.ID] = []
                var transientRetryIDs: [CKRecord.ID] = []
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
                            conflictRetryIDs.append(failed.record.recordID)
                        }
                    } else if Self.isTransientCKError(failed.error) {
                        logger.warning("[CloudSync] transient save error — re-queueing \(failed.record.recordType) \(recordName) (code=\(failed.error.code.rawValue))")
                        transientRetryIDs.append(failed.record.recordID)
                    } else if failed.error.code == .unknownItem,
                              !clearedSnapshot.contains(recordName) {
                        logger.warning("[CloudSync] NOT_FOUND \(failed.record.recordType) \(recordName) — clearing stale etag so next send re-creates the record")
                        unknownItemMarkInserted.append(recordName)
                        unknownItemEtagToClear.append(failed.record.recordID)
                        recordIDsToRemove.append(failed.record.recordID)
                    } else {
                        if failed.error.code == .unknownItem {
                            logger.error("[CloudSync] NOT_FOUND \(failed.record.recordType) \(recordName) — recreate already attempted, permanent-failing")
                        }
                        recordNamesToClean.append(recordName)
                        recordIDsToRemove.append(failed.record.recordID)
                    }
                }

                for (recordID, deleteError) in sentChanges.failedRecordDeletes {
                    logger.warning("[CloudSync] Failed to delete: \(recordID.recordName) — \(deleteError)")
                    recordNamesToClean.append(recordID.recordName)
                }
                for deletedID in sentChanges.deletedRecordIDs {
                    recordNamesToClean.append(deletedID.recordName)
                }

                for name in recordNamesToClean {
                    await ChatStore.shared.clearDirtyRecord(recordName: name)
                }
                for sid in syncedSessionIds {
                    await ChatStore.shared.markSessionSynced(id: sid)
                }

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
                    for record in savedRecordsSnapshot {
                        self.cacheServerRecord(record)
                    }
                    if syncDeviceSavedSnapshot { self.deviceRecordFailCount = 0 }
                    if self.fullSyncUploadCounts != nil {
                        for record in savedRecordsSnapshot {
                            self.fullSyncUploadCounts?[record.recordType, default: 0] += 1
                        }
                    }
                    for record in serverRecordsSnapshot {
                        self.cacheServerRecord(record)
                    }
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
                    for name in unknownEtagInsertSnapshot { self.unknownItemEtagCleared.insert(name) }
                    for name in unknownEtagRemoveSnapshot { self.unknownItemEtagCleared.remove(name) }
                    if syncDeviceConflictSnapshot {
                        self.deviceRecordFailCount += 1
                        if self.deviceRecordFailCount < 3 { self.queueDeviceRecord() }
                    }
                    if !conflictRetrySnapshot.isEmpty {
                        self.syncEngine?.state.add(pendingRecordZoneChanges: conflictRetrySnapshot.map { .saveRecord($0) })
                        logger.info("[CloudSync] re-queued \(conflictRetrySnapshot.count) records for immediate retry after serverRecordChanged")
                    }
                    if !transientRetrySnapshot.isEmpty {
                        self.syncEngine?.state.add(pendingRecordZoneChanges: transientRetrySnapshot.map { .saveRecord($0) })
                        logger.info("[CloudSync] re-queued \(transientRetrySnapshot.count) records after transient save error")
                    }
                    if !recordIDsToRemoveSnapshot.isEmpty {
                        self.syncEngine?.state.remove(pendingRecordZoneChanges: recordIDsToRemoveSnapshot.map { .saveRecord($0) })
                    }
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
                    self.flushDirtySessionCaches()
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
            Task { @MainActor [weak self] in
                self?.syncStatus = .syncing
            }

        case .didSendChanges:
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
        let (allRecords, allDeleteIDs) = pendingChanges.takeAll()

        guard !allRecords.isEmpty || !allDeleteIDs.isEmpty else { return nil }

        let maxBatchSize = 400
        let deleteIDs = Array(allDeleteIDs.prefix(maxBatchSize))
        let remaining = maxBatchSize - deleteIDs.count
        let records = Array(allRecords.prefix(remaining))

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
