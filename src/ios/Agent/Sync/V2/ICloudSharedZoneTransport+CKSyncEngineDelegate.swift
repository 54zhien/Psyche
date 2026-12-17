//
//  ICloudSharedZoneTransport+CKSyncEngineDelegate.swift
//  PsycheApp (split from ICloudSharedZoneTransport.swift)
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
            // Treat as start-from-scratch on next start().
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
            // [T-icloud-batch-byte-budget] Bound the batch by BYTES, not by
            // record count.
            //
            // History: this was 400, dropped to a flat 20 after resident memory
            // spiked past 2 GB on a large backlog. That fixed the spike but
            // mispriced the cost — peak memory here tracks payload size (each
            // batch materializes PortableRecord payloads and reads asset files),
            // not how many records are in it. A flat 20 therefore throttles the
            // common case, which is thousands of small text records, to 1/20th
            // of its former rate: Psyche#141's backlog became ~190 CKSyncEngine
            // round trips at ~94 records/hour, every one of them able to draw a
            // fresh retryAfter penalty and make the throttling worse.
            //
            // Budgeting by bytes keeps the 2 GB fix intact — a batch of large
            // assets still cuts off early — while letting a batch of ordinary
            // messages carry a useful number of records again. The record count
            // remains capped as a backstop for pathological cases (very many
            // near-empty records) and to keep the migration progress UI moving
            // in visible steps.
            // [T-icloud-sync-tier2-bytes-first] Two facts from the field
            // logs drove this: a batch is bounded by BYTES long before the
            // record cap (8.6 MB at 32 records), and what fills the bytes is
            // SessionFileV2 assets (~270 KB each) while a message is 5–10 KB.
            // A finished turn's three records were routinely queued behind
            // megabytes of files. So: records WITHOUT assets go first, in
            // their own batch capped at Apple's 250 and 1 MB; asset-bearing
            // records only start once no small record is waiting, under the
            // larger byte budget. Deletes ride with whichever batch is built.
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
                // Always admit the first record even if it alone blows the
                // budget — otherwise a single oversized record would stall the
                // queue forever, never shipping and never making room.
                if !recordSlice.isEmpty && budget <= 0 { break }
                recordSlice.append(rec)
                budget -= Self.estimatedRecordBytes(rec)
            }
            // Spill overflow back for the next batch, small ones ahead of assets.
            let sentIDs = Set(recordSlice.map { $0.recordID })
            let overflowRecs = small.filter { !sentIDs.contains($0.recordID) } + withAssets.filter { !sentIDs.contains($0.recordID) }
            let overflowDels = Array(dels.dropFirst(deleteSlice.count))
            self.pendingRecords.append(contentsOf: overflowRecs)
            self.pendingDeletes.append(contentsOf: overflowDels)
            // [T-icloud-batch-byte-budget] Makes the batching decision visible:
            // a backlog draining slowly should show large record counts here,
            // and a run cut short by bytes should show a small count with the
            // budget consumed. Without this the only observable was the record
            // count, which is exactly what mispriced the original 400→20 change.
            logger.info("[iCloudTrace] batch: kind=\(batchKind) records=\(recordSlice.count) deletes=\(deleteSlice.count) bytesUsed=\(maxBatchBytes - budget) overflow=\(overflowRecs.count + overflowDels.count)")
            return CKSyncEngine.RecordZoneChangeBatch(
                recordsToSave: recordSlice,
                recordIDsToDelete: deleteSlice,
                atomicByZone: false
            )
        }
    }

    /// [T-icloud-batch-byte-budget] Rough in-memory cost of one outbound record,
    /// used only to decide where to cut a batch.
    ///
    /// Assets dominate and are the reason the batch needs a byte budget at all,
    /// so they are counted from the `_size` field the writer already records
    /// (see applyPortable) — the file is not opened here. Everything else is a
    /// small flat estimate: precision doesn't matter for a cut-off decision, and
    /// walking every value of every record on the main actor would cost more
    /// than it saves.
    /// True when any field of the record is a CKAsset. Keeps asset-bearing
    /// records (SessionFileV2, large attachments) out of the small batch.
    private static func carriesAsset(_ record: CKRecord) -> Bool {
        record.allKeys().contains { record[$0] is CKAsset }
    }

    private static func estimatedRecordBytes(_ record: CKRecord) -> Int {
        var total = 4096   // record overhead + typical small text fields
        for key in record.allKeys() {
            if record[key] is CKAsset {
                // The writer stores the byte count alongside as "<key>_size".
                if let size = record[key + "_size"] as? Int {
                    total += size
                } else {
                    // Unknown asset size: assume it is large enough to matter,
                    // so an un-sized asset can't silently blow the budget.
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
        // [T-icloud-sync-tier1-fetch-source-tag] Say WHO asked for this
        // fetch. `fetchAccumulator` is non-nil only inside an explicit
        // `fetchChanges(trigger:)` (poll tail, foreground resume, manual);
        // when it is nil the engine fetched on its own — a silent push from
        // its CKDatabaseSubscription, or its own periodic schedule. Until
        // this tag existed nobody could tell from a log that the push path
        // was working at all (it was: a session crossed devices 17 s after
        // the server ack on 2026-09-19, between two poll ticks).
        let source = (fetchAccumulator != nil || pollTailEngineFetchInFlight) ? "app-fetch" : "push/engine"
        logger.info("[iCloudTrace] handleFetchedZoneChanges called: mods=\(zoneChanges.modifications.count) dels=\(zoneChanges.deletions.count) source=\(source)")
        let registry = SyncableTypeRegistry.shared
        let v2Zones: Set<String> = [Self.sharedZoneName, Self.devicesZoneName, Self.secretsZoneName]
        // [OwnEchoSkip transport-level] Prune expired echo-suppress entries
        // once per fetch so the map stays bounded over a long-running session.
        let _now = Date()
        let _ttl = recentlyPushedTTL
        recentlyPushedRecordNames = recentlyPushedRecordNames.filter {
            _now.timeIntervalSince($0.value) < _ttl
        }
        var records: [PortableRecord] = []
        var deletes: [SyncRecordID] = []
        var skippedV1 = 0
        var skippedOwnEcho = 0
        // Filter + parse inside an autoreleasepool so the temporary
        // CKRecord/CKAsset objects from a 600-record fetch are released
        // promptly instead of piling up until the function returns.
        // Without this we observed ~3GB resident on a single big fetch
        // and OOM crash.
        autoreleasepool {
            for modification in zoneChanges.modifications {
                let rec = modification.record
                // Skip v1 device-* zones — CKSyncEngine fetches across the
                // entire private database; psyche-* zones belong to v2 only.
                guard v2Zones.contains(rec.recordID.zoneID.zoneName) else {
                    skippedV1 += 1
                    continue
                }
                // [OwnEchoSkip transport-level] If we just saved this record
                // ourselves within `recentlyPushedTTL`, the engine is
                // re-delivering our own write through the changeToken stream.
                // Drop it from inbound so it never reaches SyncCore and
                // therefore never fires cloudSyncDidFetchChanges. The
                // SyncCore-side filter still catches stragglers from
                // SyncCore.sendOnce-driven pushes.
                if let pushedAt = recentlyPushedRecordNames[rec.recordID.recordName],
                   _now.timeIntervalSince(pushedAt) < _ttl {
                    skippedOwnEcho += 1
                    continue
                }
                // Cache server etag for next write.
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
        // Trace: list the first few inbound IDs + arrival latency vs.
        // their server modification time so we can correlate against
        // the sender's [iCloudTrace] outgoing batch head log.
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
        // Append into fetch accumulator (if a fetchChanges() is in flight)
        // and broadcast to the live observer.
        if let acc = fetchAccumulator {
            fetchAccumulator = (records: acc.records + records, deletes: acc.deletes + deletes)
        }
        if (!records.isEmpty || !deletes.isEmpty), let h = observeHandler {
            // Slice into 50-record sub-batches before fan-out so the
            // downstream hydrator (SyncCore.processInbound) doesn't
            // hold a 600-portable array in main-actor scope all at once.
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
            // Diagnostic split: how many of this batch's recordIDs we've
            // never seen saved before (this process lifetime) vs how
            // many are repeats of records we already pushed at least
            // once. Repeats are 100% expected — every CKSyncEngine batch
            // includes records the engine retried, plus everything we
            // re-marked dirty after relaunch. They should NOT inflate
            // the migration UI %; that's why pushedCumulative is now
            // backed by SQLite `sync_pushed_records` (set semantics)
            // rather than the old UserDefaults event counter.
            var firstSeen = 0
            var repeats = 0
            for r in sent.savedRecords {
                if Self.observedSavedRecordIDs.insert(r.recordID.recordName).inserted {
                    firstSeen += 1
                } else {
                    repeats += 1
                }
            }
            // Persistent unique-record counter. INSERT OR IGNORE keeps
            // the same recordName from being counted twice across
            // launches.
            let names = sent.savedRecords.map { $0.recordID.recordName }
            Task { await ChatStore.shared.markRecordsPushed(names) }
            // Legacy UserDefaults counter — keep updating it for
            // backwards compatibility with any old code path that still
            // reads it; new UI code reads from sync_pushed_records.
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
            // [T-icloud-notfound-retry-loop] A successful save (including a
            // successful post-NOT_FOUND recreate) clears the once-guard so a
            // FUTURE, legitimate NOT_FOUND on this same record (e.g. a second
            // peer-delete in a long-lived session) is recoverable again. The
            // guard only persists while the record is stuck failing — a record
            // that saves is healthy and earns a fresh recovery budget. Also
            // bounds the set's growth: healthy records don't accumulate.
            unknownItemRecreateAttempted.remove(saved.recordID.recordName)
            let id = parseRecordName(saved.recordID.recordName)
            pendingOutcomes[saved.recordID.recordName] = .success(id)
            // [OwnEchoSkip transport-level] Stamp now — even though SyncCore
            // also stamps via applyOutcomes, that path only fires after
            // completeSend(); the engine's internal re-deliver of the same
            // record via fetchChanges can race us, so stamping at the exact
            // moment CK acknowledges the save plugs the window.
            recentlyPushedRecordNames[saved.recordID.recordName] = _nowStamp
            // Schedule the corresponding v1 record for deletion. Reclaiming
            // v1 space incrementally (every v1DeleteBatchSize saves) avoids
            // the user's iCloud quota holding both v1 + v2 copies for the
            // entire migration window.
            if let v1id = Self.v1RecordID(forV2Saved: saved.recordID) {
                // Bound the resident queue. Once it's already backed up to the
                // cap (delete pipeline throttled, failing, or migration
                // out-running deletes), stop accumulating IDs — the leftover v1
                // records are reclaimed wholesale by deleteOwnZone later.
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
                // Re-queue with the fresh etag. CKSyncEngine consults
                // both engine.state AND nextRecordZoneChangeBatch — only
                // adding to engine.state without re-appending the record
                // body silently drops the retry. So rebuild a fresh
                // CKRecord on top of the server's system fields, copy
                // failed.record's known fields onto it, and re-append
                // to pendingRecords so the next batch ships the merge.
                let mergedRecord = server   // server has correct etag + system fields
                for key in failed.record.allKeys() {
                    mergedRecord[key] = failed.record[key]
                }
                pendingRecords.append(mergedRecord)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(failed.record.recordID)])
            } else if Self.isTransientCKError(failed.error) {
                pendingOutcomes[failed.record.recordID.recordName] = .transientFailure(id, retryAfter: failed.error.retryAfterSeconds)
                // Same C1 fix: re-append the record body so the engine
                // actually has something to send next pass. The record
                // already has the correct etag (it just transiently
                // failed, server didn't change anything).
                pendingRecords.append(failed.record)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(failed.record.recordID)])
            } else if failed.error.code == .unknownItem,
                      unknownItemRecreateAttempted.insert(failed.record.recordID.recordName).inserted {
                // NOT_FOUND (Code 11 UnknownItem / "recordChangeTag specified,
                // but record not found"): our cached etag points at a server
                // record that no longer exists — typically peer-deleted or the
                // device zone was wiped. The old behavior permanent-failed and
                // moved on, BUT the stale etag stayed in serverRecordCache, so
                // every subsequent send rebuilt the same update-with-stale-etag
                // request and CloudKit kept returning NOT_FOUND — a forever
                // retry loop (observed: one device's ProviderConfig + SyncDevice
                // looping every few seconds for ~47 min).
                //
                // Fix [T-icloud-notfound-retry-loop]: drop the stale cache entry
                // and re-queue the record as a FRESH create — a brand-new
                // CKRecord carrying NO recordChangeTag — so CloudKit accepts it
                // as a new record instead of a doomed update. Guarded by
                // unknownItemRecreateAttempted so each record only triggers this
                // once; if the create itself fails it falls through to a real
                // permanent failure next time rather than re-looping.
                let recordID = failed.record.recordID
                let rtype = failed.record.recordType
                let cachedTag = (serverRecordCache[recordID]?.recordChangeTag).map { String($0.prefix(12)) } ?? "nil"
                logger.error("[iCloudTrace] NOT_FOUND code=11 type=\(rtype) id=\(recordID.recordName.prefix(40)) cachedTag=\(cachedTag) — clearing stale etag and re-queuing as fresh create.")
                serverRecordCache.removeValue(forKey: recordID)
                etagCacheDirty = true
                // Rebuild an etag-less CKRecord and copy the failed record's
                // fields onto it (failed.record may itself carry the stale etag
                // via system fields, so we must start from a clean instance).
                let freshRecord = CKRecord(recordType: rtype, recordID: recordID)
                for key in failed.record.allKeys() {
                    freshRecord[key] = failed.record[key]
                }
                pendingRecords.append(freshRecord)
                syncEngine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
                pendingOutcomes[recordID.recordName] = .transientFailure(id, retryAfter: nil)
            } else {
                if failed.error.code == .unknownItem {
                    // Recreate already attempted once for this record — stop
                    // looping; report a real permanent failure.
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
    /// [T-icloud-sync-tier1-cursor-after-apply] Commit the fetchRecentV2
    /// cursor. `stamp` is the FETCH time (not now), so records that arrived
    /// on the server during a long apply are still inside the next window.
    /// Monotonic: never moves the cursor backwards if two runs overlap.
    private func commitRecentFetchCursor(_ stamp: TimeInterval) {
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

    /// Map a freshly-saved V2 CKRecord.ID to the corresponding V1 record
    /// in this device's v1 zone. Returns nil for record types that have
    /// no v1 counterpart (e.g. SyncDeviceV2 — v1 had no devices table).
    private static func v1RecordID(forV2Saved v2: CKRecord.ID) -> CKRecord.ID? {
        // recordName format is "TypeV2:id"; strip the V2 suffix.
        let parts = v2.recordName.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let v2Type = String(parts[0])
        guard v2Type.hasSuffix("V2") else { return nil }
        let v1Type = String(v2Type.dropLast(2))
        // Type-name allowlist — only types that actually existed in v1.
        let v1Types: Set<String> = ["Session", "Message", "CompactMarker", "SessionFile", "ProviderConfig", "EnvVar"]
        guard v1Types.contains(v1Type) else { return nil }
        let v1Name = "\(v1Type):\(parts[1])"
        // [T-ckrecordname-defense-in-depth] Validate here too, for consistency
        // with every other construction site in this file.
        //
        // Today this cannot fail: the input is a recordID CloudKit itself
        // accepted and echoed back, and the derivation only DROPS the "V2"
        // suffix while copying the id verbatim, so the result is always shorter
        // than an already-legal name. The one shape that would produce an
        // illegal name is a `"<Type>V2:"` with an empty id (deriving a trailing
        // `:`), and the save path above rejects those before they can reach the
        // server. The guard exists so that reasoning does not have to be
        // re-derived by the next person to touch this — and so a future change
        // to either side cannot silently reintroduce the crash that 8af19b48
        // fixed.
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
        // Respect server throttle gate: don't issue more delete ops while
        // CloudKit is asking us to back off.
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
        // Per-record completion lets us classify .unknownItem (already
        // deleted server-side) as success and drop them from the queue.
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
                        // Already gone server-side — accept as a successful
                        // reclamation so we don't get stuck retrying.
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
                        // The pipeline is halted until next launch. Don't retain
                        // the (potentially huge) queue across the whole session
                        // for nothing — free it. The un-deleted v1 records are
                        // still reclaimed by deleteOwnZone at end-of-migration.
                        let dropped = self.pendingV1Deletions.count
                        self.pendingV1Deletions.removeAll()
                        Self.republishV1DeletePending(0)
                        logger.warning("[SyncTransport] v1-incremental-delete halted after \(self.v1DeleteConsecutiveFailures) consecutive failures (last code=\(nse.code) ck=\(ck?.code.rawValue ?? -1) desc=\(err.localizedDescription)) — freed \(dropped) queued ID(s); v1 zone reclaimed by deleteOwnZone, will retry on next app launch")
                    } else {
                        logger.warning("[SyncTransport] v1-incremental-delete partial failure (\(transientReQueue.count) requeued, \(successCount) succeeded): code=\(nse.code) ck=\(ck?.code.rawValue ?? -1)")
                    }
                }
                // Drain remaining queue if still over threshold AND we haven't
                // tripped the failure cap.
                if self.pendingV1Deletions.count >= Self.v1DeleteBatchSize,
                   self.v1DeleteConsecutiveFailures < Self.v1DeleteFailureCap {
                    self.triggerV1Deletion()
                }
            }
        }
        db.add(op)
    }

    /// Publish pending count to UserDefaults so the migration progress UI
    /// can read it without a callback channel.
    private static func republishV1DeletePending(_ count: Int) {
        UserDefaults.standard.set(count, forKey: v1DeletePendingKey)
    }

    nonisolated private static func isTransientCKError(_ error: CKError) -> Bool {
        switch error.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable,
             .requestRateLimited, .zoneBusy, .resultsTruncated,
             .changeTokenExpired, .partialFailure, .internalError,
             .zoneNotFound, .userDeletedZone:
            // .zoneNotFound: zone create not yet committed when record
            // saves race ahead — transient, retry next pass.
            // .userDeletedZone: peer deleted zone; we re-create on next
            // start() and retry.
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

