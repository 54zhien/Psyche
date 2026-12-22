//
//  ICloudSharedZoneTransport+CKSyncEngineDelegate.swift
//  Psyche
//

import Foundation
import CloudKit

private let logger = AppLogger(category: "SyncTransport")

// MARK: - CKSyncEngineDelegate

@available(iOS 17.0, *)
extension ICloudSharedZoneTransport: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let stateUpdate):
            Task { @MainActor [weak self] in
                self?.persistState(stateUpdate.stateSerialization)
            }
        case .accountChange:
            Task { @MainActor [weak self] in
                self?.serverRecordCache.removeAll()
            }
        case .fetchedRecordZoneChanges(let zoneChanges):
            Task { @MainActor [weak self] in
                self?.handleFetchedZoneChanges(zoneChanges)
            }
        case .sentRecordZoneChanges(let sent):
            Task { @MainActor [weak self] in
                self?.handleSentRecordZoneChanges(sent)
            }
        case .fetchedDatabaseChanges, .didSendChanges, .didFetchChanges,
             .didFetchRecordZoneChanges, .willSendChanges, .willFetchChanges,
             .willFetchRecordZoneChanges, .sentDatabaseChanges:
            break
        @unknown default:
            break
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await MainActor.run { [weak self] in
            guard let self else { return nil as CKSyncEngine.RecordZoneChangeBatch? }
            let recs = self.pendingRecords; self.pendingRecords.removeAll()
            let dels = self.pendingDeletes; self.pendingDeletes.removeAll()
            guard !recs.isEmpty || !dels.isEmpty else { return nil }
            let maxBatchRecords = 250
            let smallBatchBytes = 1 * 1024 * 1024
            let assetBatchBytes = 8 * 1024 * 1024

            let deleteSlice = Array(dels.prefix(maxBatchRecords))
            let recordRoom = maxBatchRecords - deleteSlice.count
            let small = recs.filter { !Self.carriesAsset($0) }
            let withAssets = recs.filter { Self.carriesAsset($0) }
            let source: [CKRecord]; let maxBatchBytes: Int; let batchKind: String
            if !small.isEmpty { source = small; maxBatchBytes = smallBatchBytes; batchKind = "records" }
            else { source = withAssets; maxBatchBytes = assetBatchBytes; batchKind = "assets" }
            var recordSlice: [CKRecord] = []
            var budget = maxBatchBytes
            for rec in source {
                if recordSlice.count >= recordRoom { break }
                if !recordSlice.isEmpty && budget <= 0 { break }
                recordSlice.append(rec)
                budget -= Self.estimatedRecordBytes(rec)
            }
            let sentIDs = Set(recordSlice.map { $0.recordID })
            let overflowRecs = small.filter { !sentIDs.contains($0.recordID) } + withAssets.filter { !sentIDs.contains($0.recordID) }
            let overflowDels = Array(dels.dropFirst(deleteSlice.count))
            self.pendingRecords.append(contentsOf: overflowRecs)
            self.pendingDeletes.append(contentsOf: overflowDels)
            logger.info("[iCloudTrace] batch: kind=\(batchKind) records=\(recordSlice.count) deletes=\(deleteSlice.count) bytesUsed=\(maxBatchBytes - budget) overflow=\(overflowRecs.count + overflowDels.count)")
            return CKSyncEngine.RecordZoneChangeBatch(
                recordsToSave: recordSlice,
                recordIDsToDelete: deleteSlice,
                atomicByZone: false
            )
        }
    }

    /// Rough in-memory cost of one outbound record, used only to decide where to cut a batch.
    private static func carriesAsset(_ record: CKRecord) -> Bool {
        record.allKeys().contains { record[$0] is CKAsset }
    }

    private static func estimatedRecordBytes(_ record: CKRecord) -> Int {
        var total = 4096
        for key in record.allKeys() {
            if record[key] is CKAsset {
                if let size = record[key + "_size"] as? Int {
                    total += size
                } else {
                    total += assetInlineThreshold
                }
            } else if let s = record[key] as? String {
                total += s.utf8.count
            } else if let d = record[key] as? Data {
                total += d.count
            }
        }
        return total
    }

    @MainActor
    private func handleFetchedZoneChanges(_ zoneChanges: CKSyncEngine.Event.FetchedRecordZoneChanges) {
        let source = (fetchAccumulator != nil || pollTailEngineFetchInFlight) ? "app-fetch" : "push/engine"
        logger.info("[iCloudTrace] handleFetchedZoneChanges called: mods=\(zoneChanges.modifications.count) dels=\(zoneChanges.deletions.count) source=\(source)")
        let registry = SyncableTypeRegistry.shared
        let v2Zones: Set<String> = [Self.sharedZoneName, Self.devicesZoneName, Self.secretsZoneName]
        let _now = Date()
        let _ttl = recentlyPushedTTL
        recentlyPushedRecordNames = recentlyPushedRecordNames.filter {
            _now.timeIntervalSince($0.value) < _ttl
        }
        var records: [PortableRecord] = []
        var deletes: [SyncRecordID] = []
        var skippedV1 = 0
        var skippedOwnEcho = 0
        autoreleasepool {
            for modification in zoneChanges.modifications {
                let rec = modification.record
                guard v2Zones.contains(rec.recordID.zoneID.zoneName) else {
                    skippedV1 += 1
                    continue
                }
                if let pushedAt = recentlyPushedRecordNames[rec.recordID.recordName],
                   _now.timeIntervalSince(pushedAt) < _ttl {
                    skippedOwnEcho += 1
                    continue
                }
                serverRecordCache[rec.recordID] = rec
                etagCacheDirty = true
                if let portable = toPortable(rec, registry: registry) {
                    records.append(portable)
                }
            }
        }
        if skippedV1 > 0 {
            logger.info("[iCloudTrace] skipped \(skippedV1) v1-zone records (handled by legacy CloudSyncEngine)")
        }
        if skippedOwnEcho > 0 {
            logger.info("[iCloudTrace] skipped \(skippedOwnEcho) own-echo records (re-delivery of our recent saves within \(Int(recentlyPushedTTL))s)")
        }
        if !records.isEmpty {
            var byType: [String: Int] = [:]
            for r in records { byType[r.id.type, default: 0] += 1 }
            let breakdown = byType.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            logger.info("[iCloudTrace] v2 inbound parsed=\(records.count) byType=[\(breakdown)]")
        }
        if !zoneChanges.modifications.isEmpty {
            let head = zoneChanges.modifications.prefix(5).map { mod -> String in
                let rec = mod.record
                let ageMs: String
                if let mod = rec.modificationDate {
                    ageMs = "\(Int(Date().timeIntervalSince(mod) * 1000))ms"
                } else {
                    ageMs = "?"
                }
                return "\(rec.recordType):\(rec.recordID.recordName.split(separator: ":").last?.prefix(8) ?? "") arrival=\(ageMs)"
            }.joined(separator: " | ")
            logger.info("[iCloudTrace] inbound fetched count=\(zoneChanges.modifications.count) head: \(head)")
        }
        for deletion in zoneChanges.deletions {
            let parts = deletion.recordID.recordName.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let sid = SyncRecordID(type: String(parts[0]), id: String(parts[1]))
            deletes.append(sid)
            if sid.type == "Message" {
                logger.warning("[EditSync] [iCloudTrace] inbound delete tombstone Message id=\(sid.id.prefix(8)) — will hand off to deletionApplier")
            }
        }
        if let acc = fetchAccumulator {
            fetchAccumulator = (records: acc.records + records, deletes: acc.deletes + deletes)
        }
        if (!records.isEmpty || !deletes.isEmpty), let h = observeHandler {
            let chunk = 50
            var i = 0
            while i < records.count {
                let end = min(i + chunk, records.count)
                let slice = Array(records[i..<end])
                h(SyncInboundBatch(records: slice, deletes: [], sourceDeviceId: nil))
                i = end
            }
            if !deletes.isEmpty {
                h(SyncInboundBatch(records: [], deletes: deletes, sourceDeviceId: nil))
            }
        }
    }

    @MainActor
    private func handleSentRecordZoneChanges(_ sent: CKSyncEngine.Event.SentRecordZoneChanges) {
        if !sent.savedRecords.isEmpty {
            var firstSeen = 0
            var repeats = 0
            for r in sent.savedRecords {
                if Self.observedSavedRecordIDs.insert(r.recordID.recordName).inserted {
                    firstSeen += 1
                } else {
                    repeats += 1
                }
            }
            let names = sent.savedRecords.map { $0.recordID.recordName }
            Task { await ChatStore.shared.markRecordsPushed(names) }
            let prev = UserDefaults.standard.integer(forKey: "cloudSync.v2.pushedCumulative")
            UserDefaults.standard.set(prev + sent.savedRecords.count, forKey: "cloudSync.v2.pushedCumulative")
            let head = sent.savedRecords.prefix(5).map {
                "\($0.recordType):\($0.recordID.recordName.split(separator: ":").last?.prefix(8) ?? "")"
            }.joined(separator: " | ")
            logger.info("[iCloudTrace] server-saved count=\(sent.savedRecords.count) firstSeen=\(firstSeen) repeats=\(repeats) cumulativeEvents=\(prev + sent.savedRecords.count) uniqueObserved=\(Self.observedSavedRecordIDs.count) head: \(head)")
        }
        let _nowStamp = Date()
        for saved in sent.savedRecords {
            serverRecordCache[saved.recordID] = saved
            etagCacheDirty = true
            unknownItemRecreateAttempted.remove(saved.recordID.recordName)
            let id = parseRecordName(saved.recordID.recordName)
            pendingOutcomes[saved.recordID.recordName] = .success(id)
            recentlyPushedRecordNames[saved.recordID.recordName] = _nowStamp
            if let v1id = Self.v1RecordID(forV2Saved: saved.recordID) {
                if pendingV1Deletions.count < Self.pendingV1DeletionsCap {
                    pendingV1Deletions.append(v1id)
                } else {
                    v1DeletionsDroppedOverCap += 1
                }
            }
        }
        if v1DeletionsDroppedOverCap > 0, v1DeletionsDroppedOverCap % 500 == 1 {
            logger.warning("[SyncTransport] v1-delete queue at cap (\(Self.pendingV1DeletionsCap)); dropped \(self.v1DeletionsDroppedOverCap) overflow ID(s) — will be reclaimed by deleteOwnZone")
        }
        if pendingV1Deletions.count >= Self.v1DeleteBatchSize, !v1DeleteInFlight {
            triggerV1Deletion()
        }
        Self.republishV1DeletePending(pendingV1Deletions.count)
        for failed in sent.failedRecordSaves {
            let id = parseRecordName(failed.record.recordID.recordName)
            if failed.error.code == .serverRecordChanged, let server = failed.error.serverRecord,
               let portable = toPortable(server, registry: SyncableTypeRegistry.shared) {
                serverRecordCache[server.recordID] = server
                etagCacheDirty = true
                pendingOutcomes[failed.record.recordID.recordName] = .conflict(id, serverRecord: portable)
                let mergedRecord = server
                for key in failed.record.allKeys() {
                    mergedRecord[key] = failed.record[key]
                }
                pendingRecords.append(mergedRecord)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(failed.record.recordID)])
            } else if Self.isTransientCKError(failed.error) {
                pendingOutcomes[failed.record.recordID.recordName] = .transientFailure(id, retryAfter: failed.error.retryAfterSeconds)
                pendingRecords.append(failed.record)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(failed.record.recordID)])
            } else if failed.error.code == .unknownItem,
                      unknownItemRecreateAttempted.insert(failed.record.recordID.recordName).inserted {
                let recordID = failed.record.recordID
                let rtype = failed.record.recordType
                let cachedTag = (serverRecordCache[recordID]?.recordChangeTag).map { String($0.prefix(12)) } ?? "nil"
                logger.error("[iCloudTrace] NOT_FOUND code=11 type=\(rtype) id=\(recordID.recordName.prefix(40)) cachedTag=\(cachedTag) — clearing stale etag and re-queuing as fresh create.")
                serverRecordCache.removeValue(forKey: recordID)
                etagCacheDirty = true
                let freshRecord = CKRecord(recordType: rtype, recordID: recordID)
                for key in failed.record.allKeys() {
                    freshRecord[key] = failed.record[key]
                }
                pendingRecords.append(freshRecord)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
                pendingOutcomes[recordID.recordName] = .transientFailure(id, retryAfter: nil)
            } else {
                if failed.error.code == .unknownItem {
                    logger.error("[iCloudTrace] NOT_FOUND code=11 type=\(failed.record.recordType) id=\(failed.record.recordID.recordName.prefix(40)) — recreate already attempted, permanent-failing.")
                } else {
                    logger.error("[iCloudTrace] permanent push failure type=\(failed.record.recordType) id=\(failed.record.recordID.recordName.prefix(40)) code=\(failed.error.code.rawValue) desc=\(failed.error.localizedDescription)")
                }
                pendingOutcomes[failed.record.recordID.recordName] = .permanentFailure(id, reason: failed.error.localizedDescription)
            }
        }
        for deletedID in sent.deletedRecordIDs {
            let id = parseRecordName(deletedID.recordName)
            pendingOutcomes[deletedID.recordName] = .success(id)
            serverRecordCache.removeValue(forKey: deletedID)
        }
        if !sent.deletedRecordIDs.isEmpty {
            let head = sent.deletedRecordIDs.prefix(5)
                .map { "\($0.recordName.prefix(40))@\($0.zoneID.zoneName)" }
                .joined(separator: " | ")
            logger.info("[iCloudTrace] server-deleted count=\(sent.deletedRecordIDs.count) head: \(head)")
        }
    }

    private func parseRecordName(_ name: String) -> SyncRecordID {
        let parts = name.split(separator: ":", maxSplits: 1)
        if parts.count == 2 {
            return SyncRecordID(type: String(parts[0]), id: String(parts[1]))
        }
        return SyncRecordID(type: "Unknown", id: name)
    }

    @MainActor
    /// Commit the fetchRecentV2 cursor. `stamp` is the FETCH time (not now), so records that arrived on the
    /// server during a long apply are still inside the next window.
    func commitRecentFetchCursor(_ stamp: TimeInterval) {
        let prev = UserDefaults.standard.object(forKey: Self.recentFetchLastKey) as? Double ?? 0
        guard stamp > prev else { return }
        UserDefaults.standard.set(stamp, forKey: Self.recentFetchLastKey)
        logger.info("[iCloudTrace] fetchRecentV2 cursor committed after apply (stamp=\(Int(stamp)))")
    }

    private func persistState(_ state: CKSyncEngine.State.Serialization) {
        self.stateSerialization = state
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    // MARK: - Incremental v1 deletion

    /// Map a freshly-saved V2 CKRecord.ID to the corresponding V1 record in this device's v1 zone.
    private static func v1RecordID(forV2Saved v2: CKRecord.ID) -> CKRecord.ID? {
        let parts = v2.recordName.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let v2Type = String(parts[0])
        guard v2Type.hasSuffix("V2") else { return nil }
        let v1Type = String(v2Type.dropLast(2))
        let v1Types: Set<String> = ["Session", "Message", "CompactMarker", "SessionFile", "ProviderConfig", "EnvVar"]
        guard v1Types.contains(v1Type) else { return nil }
        let v1Name = "\(v1Type):\(parts[1])"
        guard isValidCKRecordName(v1Name) else {
            logger.warning("[SyncTransport] v1RecordID: derived invalid recordName \(escapeForLog(v1Name)) from \(escapeForLog(v2.recordName)) — skipping v1 delete")
            return nil
        }
        let zoneID = CKRecordZone.ID(zoneName: DeviceIdentity.zoneName)
        var out: CKRecord.ID?
        let ok = noff_try_objc {
            out = CKRecord.ID(recordName: v1Name, zoneID: zoneID)
        }
        guard ok else {
            logger.error("[SyncTransport] v1RecordID: CKRecord.ID threw for \(escapeForLog(v1Name)) — skipping v1 delete")
            return nil
        }
        return out
    }

    @MainActor
    private func triggerV1Deletion() {
        guard !v1DeleteInFlight else { return }
        guard !pendingV1Deletions.isEmpty else { return }
        guard v1DeleteConsecutiveFailures < Self.v1DeleteFailureCap else { return }
        if let gate = retryAfter, gate > Date() {
            let wait = gate.timeIntervalSinceNow
            logger.info("[SyncTransport] v1-delete deferred — throttled \(String(format: "%.1f", wait))s")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 500_000_000)
                self?.triggerV1Deletion()
            }
            return
        }
        let batch = Array(pendingV1Deletions.prefix(Self.v1DeleteBatchSize))
        pendingV1Deletions.removeFirst(batch.count)
        v1DeleteInFlight = true
        Self.republishV1DeletePending(pendingV1Deletions.count)
        let db = CKContainer.default().privateCloudDatabase
        let op = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: batch)
        op.savePolicy = .changedKeys
        var successCount = 0
        var transientReQueue: [CKRecord.ID] = []
        op.perRecordDeleteBlock = { [weak self] recordID, result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success:
                    successCount += 1
                case .failure(let err):
                    let ck = err as? CKError
                    if ck?.code == .unknownItem {
                        successCount += 1
                        self.v1DeleteDropped.insert(recordID.recordName)
                    } else {
                        transientReQueue.append(recordID)
                    }
                }
            }
        }
        op.modifyRecordsResultBlock = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.v1DeleteInFlight = false
                if successCount > 0 {
                    let prev = UserDefaults.standard.integer(forKey: Self.v1DeletedKey)
                    UserDefaults.standard.set(prev + successCount, forKey: Self.v1DeletedKey)
                    logger.info("[SyncTransport] v1-incremental-delete: removed \(successCount) v1 records (cumulative \(prev + successCount))")
                }
                switch result {
                case .success:
                    self.v1DeleteConsecutiveFailures = 0
                case .failure(let err):
                    let nse = err as NSError
                    let ck = err as? CKError
                    self.v1DeleteConsecutiveFailures += 1
                    if let after = ck?.retryAfterSeconds {
                        let until = Date().addingTimeInterval(after)
                        if (self.retryAfter ?? .distantPast) < until {
                            self.retryAfter = until
                            logger.warning("[SyncTransport] v1-delete CloudKit throttle: retry-after \(after)s (gate=\(until))")
                        }
                    }
                    if !transientReQueue.isEmpty {
                        self.pendingV1Deletions.append(contentsOf: transientReQueue)
                        Self.republishV1DeletePending(self.pendingV1Deletions.count)
                    }
                    if self.v1DeleteConsecutiveFailures >= Self.v1DeleteFailureCap {
                        let dropped = self.pendingV1Deletions.count
                        self.pendingV1Deletions.removeAll()
                        Self.republishV1DeletePending(0)
                        logger.warning("[SyncTransport] v1-incremental-delete halted after \(self.v1DeleteConsecutiveFailures) consecutive failures (last code=\(nse.code) ck=\(ck?.code.rawValue ?? -1) desc=\(err.localizedDescription)) — freed \(dropped) queued ID(s); v1 zone reclaimed by deleteOwnZone, will retry on next app launch")
                    } else {
                        logger.warning("[SyncTransport] v1-incremental-delete partial failure (\(transientReQueue.count) requeued, \(successCount) succeeded): code=\(nse.code) ck=\(ck?.code.rawValue ?? -1)")
                    }
                }
                if self.pendingV1Deletions.count >= Self.v1DeleteBatchSize,
                   self.v1DeleteConsecutiveFailures < Self.v1DeleteFailureCap {
                    self.triggerV1Deletion()
                }
            }
        }
        db.add(op)
    }

    /// Publish pending count to UserDefaults so the migration progress UI can read it without a callback
    /// channel.
    private static func republishV1DeletePending(_ count: Int) {
        UserDefaults.standard.set(count, forKey: v1DeletePendingKey)
    }

    nonisolated private static func isTransientCKError(_ error: CKError) -> Bool {
        switch error.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable,
             .requestRateLimited, .zoneBusy, .resultsTruncated,
             .changeTokenExpired, .partialFailure, .internalError,
             .zoneNotFound, .userDeletedZone:
            return true
        default:
            return false
        }
    }
}

enum SyncTransportError: Error, LocalizedError {
    case notStarted
    case sendInFlight
    case fetchInFlight

    var errorDescription: String? {
        switch self {
        case .notStarted:    return "Transport not started"
        case .sendInFlight:  return "Another send is already in flight"
        case .fetchInFlight: return "Another fetch is already in flight"
        }
    }
}

