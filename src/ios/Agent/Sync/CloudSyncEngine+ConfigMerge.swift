import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    enum ProviderConfigMergeOutcome {
        case applied
        case skippedDecodeFailure
        case skippedOwnEcho
        case skippedLocalDirty
    }

    @MainActor
    @discardableResult
    static func mergeProviderConfigForRestore(_ remote: ProviderConfig) async
        -> ProviderConfigMergeOutcome {
        await mergeProviderConfigBody(remote: remote, isRestore: true)
    }

    @MainActor
    @discardableResult
    static func mergeProviderConfig(remoteJson: String) async -> ProviderConfigMergeOutcome {
        guard let remoteData = remoteJson.data(using: .utf8),
              let remote = try? JSONDecoder().decode(ProviderConfig.self, from: remoteData) else {
            logger.info("[iCloud] mergeProviderConfig: failed to decode remote JSON")
            return .skippedDecodeFailure
        }

        // Echo detection: if the remote data matches what we last uploaded, skip.
        // This prevents our own upload from being re-applied as a "remote change".
        let remoteHash = SHA256.hash(data: remoteData).map { String(format: "%02x", $0) }.joined()
        if remoteHash == Self.lastUploadedProviderConfigHash {
            logger.info("[iCloud] mergeProviderConfig: remote matches our last upload — skipping (own echo)")
            return .skippedOwnEcho
        }

        let dirty = await ChatStore.shared.loadDirtyRecords(v2Only: true)
        if dirty.contains(where: { $0.recordType == "ProviderConfigV2" }) {
            logger.info("[iCloud] mergeProviderConfig: local has pending ProviderConfigV2 upload — skipping merge to avoid clobbering in-flight edit")
            return .skippedLocalDirty
        }

        return await mergeProviderConfigBody(remote: remote, isRestore: false)
    }

    /// The actual union-by-id merge, shared by inbound sync and backup restore.
    /// `isRestore` only affects the re-upload decision at the end.
    @MainActor
    @discardableResult
    private static func mergeProviderConfigBody(remote: ProviderConfig,
                                                isRestore: Bool) async
        -> ProviderConfigMergeOutcome {
        // Read the authoritative current state from the store's in-memory config,
        // NOT from disk. Reading from disk would lose any changes still in-flight
        // between a UI edit and the debounced disk write (tiny but real window),
        // and would silently overwrite per-device-only fields (sessionBindings,
        // sessionInferenceConfigs, default pointers) if the disk was stale.
        let store = ProviderConfigStore.shared
        var local = store.config

        let localInstanceIds = Set(local.instances.map { $0.id })

        // Merge strategy: genuine remote change (not our own echo).
        // Remote wins for same-ID items (propagates edits, renames, member changes).
        // Local-only items (not in remote) are kept (they haven't been synced yet).
        //
        // Tombstones drive deletion semantics. Union by id of local + remote
        // tombstones survives the merge (so the next device that sees this
        // record also sees the delete intent). An item whose id is in the
        // tombstone union with `deletedAt > the would-be-resurrected entry's
        // updatedAt-ish stamp` is suppressed. ProviderInstance has no per-row
        // updatedAt, so we apply tombstones unconditionally to instances —
        // a same-id "re-add" would have to happen on the device that holds
        // the tombstone (where removeInstance has already wiped it).
        //
        // Restoring providers and entries clears their local tombstones.
        // Restore never applies deletions from the backup.
        let preRestoreConfig = local
        let mergedInstanceTombstones: [ProviderConfigTombstone]
        let mergedEntryTombstones: [ProviderConfigTombstone]
        if isRestore {
            mergedInstanceTombstones = ProviderConfigTombstone.survivingRestore(
                local.deletedInstances, restoring: Set(remote.instances.map(\.id)))
            mergedEntryTombstones = ProviderConfigTombstone.survivingRestore(
                local.deletedModelEntries, restoring: Set(remote.modelEntries.map(\.id)))
        } else {
            mergedInstanceTombstones = mergeTombstones(local.deletedInstances, remote.deletedInstances)
            mergedEntryTombstones    = mergeTombstones(local.deletedModelEntries, remote.deletedModelEntries)
        }
        let tombstonedInstanceIds = Set(mergedInstanceTombstones.map(\.id))
        let tombstonedEntryIds    = Set(mergedEntryTombstones.map(\.id))

        // 1. Merge instances — remote wins for same-id, keep local-only,
        //    suppress anything in the tombstone union.
        var instanceMap = Dictionary(local.instances.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for ri in remote.instances where !tombstonedInstanceIds.contains(ri.id) {
            // A manual backup restore must not replace an existing local
            // endpoint or its authentication settings with a stale copy.
            if isRestore, instanceMap[ri.id] != nil { continue }
            instanceMap[ri.id] = ri
        }
        for tid in tombstonedInstanceIds {
            instanceMap.removeValue(forKey: tid)
        }
        // [T-backup-restore-order] Ordering is USER DATA here: the provider
        // list is drag-reorderable, and `config.instances`'s array order is
        // what carries it (ProviderConfigDB writes the array index into
        // `sort_order` and reads back `ORDER BY sort_order`).
        //
        // Sorting by `createdAt` is right for SYNC — two devices must converge
        // on the same order from the same set, and neither one's arrangement is
        // authoritative. It is wrong for RESTORE: the package records the order
        // the user arranged, and rebuilding by creation date discards it, which
        // is the reported "恢复会把服务商、分组的排序全部打乱".
        //
        // On restore: take the backup's order first, then append local-only
        // instances (which the backup could not know about) after it, keeping
        // their relative order. That makes the restored device match the
        // backup for everything the backup contained, and leaves anything
        // added since at the end rather than interleaved by date.
        if isRestore {
            var ordered: [ProviderInstance] = []
            var placed = Set<String>()
            for ri in remote.instances {
                if let merged = instanceMap[ri.id] {
                    ordered.append(merged)
                    placed.insert(ri.id)
                }
            }
            for li in local.instances where !placed.contains(li.id) {
                if let merged = instanceMap[li.id] {
                    ordered.append(merged)
                    placed.insert(li.id)
                }
            }
            // Anything only reachable through the map (defensive; should be
            // covered above) keeps the previous deterministic ordering.
            for inst in instanceMap.values where !placed.contains(inst.id) {
                ordered.append(inst)
            }
            local.instances = ordered
        } else {
            local.instances = Array(instanceMap.values).sorted(by: { $0.createdAt < $1.createdAt })
        }
        // Drop modelEntries whose providerInstanceId was tombstoned. The
        // remote snapshot may still carry orphaned entries pointing at the
        // tombstoned instance; the local snapshot was already pruned by
        // removeInstance. Either way, after this merge no instance =>
        // no entries that belong to it.
        local.modelEntries.removeAll { tombstonedInstanceIds.contains($0.providerInstanceId) }

        // 2. Merge modelEntries — consume only user-modified remote entries.
        //
        // iCloud must NOT propagate API-truth model metadata between devices: each
        // device can fetch its own models.dev/provider response, and copying one
        // device's fetched list on top of another's produces ghost entries when
        // the two fetches disagree (different UUIDs for the same model id, stale
        // contextWindow, etc.). This is what caused model lists to update
        // "spontaneously" with results that differed from a manual Refresh.
        //
        // New semantics: remote entries are only applied when they carry a user
        // intent — custom additions, overrides (displayName / maxOutputTokens),
        // or an explicit isHidden. Everything else is API truth and is dropped.
        // Pure API-truth entries are never touched; the local list stays exactly
        // as the last Refresh left it.
        //
        // Remote user-modified entries are aligned to local by (providerInstanceId,
        // baseModel.id), NOT by UUID — that way a model the user renamed on
        // device A ends up mapped onto device B's same-id local entry even if
        // the two devices generated different UUIDs during independent refreshes.
        let localEntriesSnapshot = local.modelEntries

        // Index local entries for lookup by (instanceId, baseModelId).
        struct EntryKey: Hashable { let instanceId: String; let modelId: String }
        var localIndex: [EntryKey: Int] = [:]
        for (idx, e) in local.modelEntries.enumerated() {
            localIndex[EntryKey(instanceId: e.providerInstanceId, modelId: e.baseModel.id)] = idx
        }

        var accepted = 0
        var skipped = 0
        var appliedOverrides = 0
        var appliedHidden = 0
        var insertedCustom = 0
        var skippedLegacyOverlay = 0   // remote had no userModifiedAt → overrides/isHidden not applied
        var skippedOlderRemote = 0     // remote userModifiedAt <= local userModifiedAt

        // Drop locally-known entries the union of tombstones marks as deleted.
        // Done before the remote loop so localIndex (built above) stays
        // consistent with the post-merge state. modelEntries that belong
        // to a tombstoned instance were already removed above.
        if !tombstonedEntryIds.isEmpty {
            local.modelEntries.removeAll { tombstonedEntryIds.contains($0.id) }
            // Rebuild localIndex so the per-key lookup below still works.
            localIndex.removeAll(keepingCapacity: true)
            for (idx, e) in local.modelEntries.enumerated() {
                localIndex[EntryKey(instanceId: e.providerInstanceId, modelId: e.baseModel.id)] = idx
            }
        }

        // A newly restored provider can have no locally fetched catalog yet.
        // Keep the backed-up model rows needed to resolve explicit session
        // selections until the next provider refresh. This is limited to a
        // user-initiated restore; ordinary sync still uses local API metadata.
        let restoreReferences: Set<String> = isRestore ? Set(remote.sessionBindings.values.flatMap { binding in
            [binding.primarySource.preferredReference, binding.subModelSource?.preferredReference].compactMap { $0 }
        }) : []
        for re in remote.modelEntries {
            let neededForRestore = isRestore && localIndex[EntryKey(instanceId: re.providerInstanceId,
                                                                     modelId: re.baseModel.id)] == nil
                && (restoreReferences.contains(re.id) || restoreReferences.contains(re.uuid)
                    || restoreReferences.contains(re.legacyColonCompositeKey)
                    || !localInstanceIds.contains(re.providerInstanceId))
            if neededForRestore, !tombstonedInstanceIds.contains(re.providerInstanceId),
               !tombstonedEntryIds.contains(re.id), instanceMap[re.providerInstanceId] != nil {
                localIndex[EntryKey(instanceId: re.providerInstanceId, modelId: re.baseModel.id)] = local.modelEntries.count
                local.modelEntries.append(re)
                continue
            }
            // Suppress entries the union of tombstones marks as deleted,
            // including any entries that hung off an instance the user
            // deleted on this device.
            if tombstonedEntryIds.contains(re.id) { continue }
            if tombstonedInstanceIds.contains(re.providerInstanceId) { continue }
            guard re.isUserModified else {
                skipped += 1
                continue
            }
            accepted += 1

            let key = EntryKey(instanceId: re.providerInstanceId, modelId: re.baseModel.id)
            if let idx = localIndex[key] {
                // Local already has this model id under this instance.
                //
                // Timestamp-based conflict resolution for overlay (overrides + isHidden):
                //   - Remote has no userModifiedAt → LEGACY data (pre-upgrade or not
                //     stamped by the uploader). Skip the overlay entirely to prevent
                //     stale override names from quietly re-appearing on newer devices.
                //   - Local has userModifiedAt but remote is older-or-equal → local wins.
                //   - Otherwise → remote wins, apply.
                //
                // We never touch baseModel (API truth) or isCustom (local Refresh owns it).
                let localEntry = local.modelEntries[idx]

                let remoteIsApplicable: Bool
                if re.userModifiedAt == nil {
                    remoteIsApplicable = false
                    skippedLegacyOverlay += 1
                } else if let localStamp = localEntry.userModifiedAt,
                          let remoteStamp = re.userModifiedAt,
                          remoteStamp <= localStamp {
                    remoteIsApplicable = false
                    skippedOlderRemote += 1
                } else {
                    remoteIsApplicable = true
                }

                guard remoteIsApplicable else { continue }

                var updated = localEntry
                var didChange = false
                if updated.overrides != re.overrides {
                    updated.overrides = re.overrides
                    appliedOverrides += 1
                    didChange = true
                }
                if updated.isHidden != re.isHidden {
                    updated.isHidden = re.isHidden
                    appliedHidden += 1
                    didChange = true
                }
                if didChange {
                    // Carry remote's userModifiedAt forward so subsequent merges on
                    // this device compare against the winning timestamp.
                    updated.userModifiedAt = re.userModifiedAt
                    local.modelEntries[idx] = updated
                }
            } else if re.isCustom {
                local.modelEntries.append(re)
                localIndex[key] = local.modelEntries.count - 1
                insertedCustom += 1
            }
            // else: remote has a non-custom entry for a model id local doesn't have.
            // That means the other device's API fetch returned a model this device's
            // fetch didn't — treat it as phantom and drop. Local Refresh is the only
            // authority for which non-custom models exist on this device.
        }

        // Per-instance before/after diff (unchanged structure — but now should be
        // mostly empty in the steady state, which is the whole point of the rewrite).
        let beforeByInstance = Dictionary(grouping: localEntriesSnapshot, by: { $0.providerInstanceId })
        let afterByInstance = Dictionary(grouping: local.modelEntries, by: { $0.providerInstanceId })
        let allInstanceIds = Set(beforeByInstance.keys).union(afterByInstance.keys)
        for iid in allInstanceIds {
            let beforeIds = Set((beforeByInstance[iid] ?? []).map { $0.baseModel.id })
            let afterIds = Set((afterByInstance[iid] ?? []).map { $0.baseModel.id })
            guard beforeIds != afterIds else { continue }
            let added = afterIds.subtracting(beforeIds).sorted()
            let removed = beforeIds.subtracting(afterIds).sorted()
            let instanceLabel = local.instances.first(where: { $0.id == iid })?.label ?? "?"
            logger.info("[ModelList] mergeProviderConfig: instance=\(instanceLabel)(\(iid.prefix(8))) before=\(beforeIds.count) after=\(afterIds.count) added=\(added.count)[\(added.prefix(10).joined(separator: ","))] removed=\(removed.count)[\(removed.prefix(10).joined(separator: ","))]")
        }
        logger.info("[ModelList] mergeProviderConfig: remoteEntries=\(remote.modelEntries.count) accepted=\(accepted) skipped=\(skipped) appliedOverrides=\(appliedOverrides) appliedHidden=\(appliedHidden) insertedCustom=\(insertedCustom) skippedLegacyOverlay=\(skippedLegacyOverlay) skippedOlderRemote=\(skippedOlderRemote) totalAfter=\(local.modelEntries.count)")


        // L1 — "localHasUnique" is now computed over *user intent*, not UUID sets.
        // Under the new model, modelEntries on the wire carry the full list but
        // only `isUserModified` entries are semantically meaningful. A UUID-diff
        // falsely reported "unique" for API-truth entries that differ purely
        // because each device fetched the list independently, triggering an
        // infinite ping-pong re-upload loop throttled only by 60s.
        //
        // Real uniqueness signal: local has a user-modified entry (by instance +
        // model.id) that isn't present in remote as user-modified, OR local has
        // an instance/group id remote doesn't. Anything else is noise.
        let remoteInstanceIds = Set(remote.instances.map { $0.id })
        struct EntryIntentKey: Hashable { let instanceId: String; let modelId: String }
        let remoteUserIntentKeys: Set<EntryIntentKey> = Set(
            remote.modelEntries.filter(\.isUserModified).map {
                EntryIntentKey(instanceId: $0.providerInstanceId, modelId: $0.baseModel.id)
            }
        )
        let localUserIntentKeys: Set<EntryIntentKey> = Set(
            local.modelEntries.filter(\.isUserModified).map {
                EntryIntentKey(instanceId: $0.providerInstanceId, modelId: $0.baseModel.id)
            }
        )
        // Tombstones the local side knows about but remote doesn't — these
        // need to be re-uploaded so the remote learns of the delete.
        let remoteTombstoneIds = Set(remote.deletedInstances.map(\.id))
            .union(remote.deletedModelEntries.map(\.id))
        let localTombstoneIds = Set(local.deletedInstances.map(\.id))
            .union(local.deletedModelEntries.map(\.id))
        let localHasUniqueTombstones = !localTombstoneIds.subtracting(remoteTombstoneIds).isEmpty
        let localHasUnique = !localInstanceIds.subtracting(remoteInstanceIds).isEmpty
            || !localUserIntentKeys.subtracting(remoteUserIntentKeys).isEmpty
            || localHasUniqueTombstones

        // Write back the union of tombstones so a third device pulling this
        // record also learns of the delete. Without this the delete intent
        // would only live on the device that issued it.
        local.deletedInstances    = mergedInstanceTombstones
        local.deletedModelEntries = mergedEntryTombstones


        // Commit: push merged config into store (in-memory + disk) WITHOUT
        // triggering a markDirty upload. We control the re-upload decision
        // explicitly below via localHasUnique.
        store.applyMergedConfigFromSync(local, source: isRestore ? "restore" : "legacy-merge")

        // A restore is user-initiated local authorship, not an inbound echo:
        // mark dirty unconditionally so the restored providers propagate, and
        // skip the anti-ping-pong throttle (which exists to damp device-to-
        // device loops that a manual restore is not part of). §8.3 wants
        // restored rows re-uploaded under this device's identity.
        if isRestore {
            Task {
                await ChatStore.shared.markDirty(recordType: "ProviderConfig",
                                                 recordId: "provider-config")
            }
            // [T-backup-restore-tombstone] The "ProviderConfig" row above is
            // dual-written as the whole-file ProviderConfigV2 record, which
            // every v3 device drops on receipt, and applyMergedConfigFromSync
            // deliberately emits no v3 records (it is built for INBOUND data).
            // So a restore never reached the user's other devices: a restored
            // group existed here only, and a peer that had applied the delete
            // kept it deleted. Emit the per-record v3 upserts for what the
            // restore changed, exactly as a local edit would.
            let prior = preRestoreConfig
            Task { await store.markRestoredRecordsDirty(prior: prior) }
            logger.info("[iCloud] mergeProviderConfigForRestore: merged and marked dirty")
            return .applied
        }

        // Re-upload merged result so other device gets our unique data too.
        // Throttle to at most once per 60s to prevent ping-pong between devices.
        let now = Date()
        if localHasUnique && now.timeIntervalSince(Self.lastProviderConfigReuploadDate) > 60 {
            Self.lastProviderConfigReuploadDate = now
            Task {
                await ChatStore.shared.markDirty(recordType: "ProviderConfig", recordId: "provider-config")
            }
            logger.info("[iCloud] mergeProviderConfig: marked dirty for re-upload (localHasUnique=true, throttled)")
        } else if localHasUnique {
            logger.info("[iCloud] mergeProviderConfig: skipping re-upload (throttled, last=\(Self.lastProviderConfigReuploadDate))")
        }
        return .applied
    }

    /// Union of two tombstone arrays by id, keeping the most recent
    /// `deletedAt` per id. The result drives both the suppression filter
    /// (later resurrections of the same id are blocked) and the merged
    /// list that gets written back so peers downstream also see the delete.
    private static func mergeTombstones(_ a: [ProviderConfigTombstone],
                                        _ b: [ProviderConfigTombstone]) -> [ProviderConfigTombstone] {
        var byId: [String: ProviderConfigTombstone] = [:]
        for t in a { byId[t.id] = t }
        for t in b {
            if let existing = byId[t.id] {
                if t.deletedAt > existing.deletedAt { byId[t.id] = t }
            } else {
                byId[t.id] = t
            }
        }
        return Array(byId.values)
    }

    /// Merge remote env vars into local by unioning by ID.
    /// For items with the same ID, the version from the newer file wins.
    @MainActor
    static func mergeEnvVars(remoteJson: String) {
        guard let remoteData = remoteJson.data(using: .utf8),
              let remoteVars = try? JSONDecoder().decode([EnvVarEntry].self, from: remoteData) else {
            logger.info("[iCloud] mergeEnvVars: failed to decode remote JSON")
            return
        }

        // Echo detection: skip if remote data matches our last upload
        let remoteHash = SHA256.hash(data: remoteData).map { String(format: "%02x", $0) }.joined()
        if remoteHash == Self.lastUploadedEnvVarHash {
            logger.info("[iCloud] mergeEnvVars: remote matches our last upload — skipping (own echo)")
            return
        }

        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let localURL = library.appendingPathComponent("PsycheChat/env-vars.json")
        let localVars: [EnvVarEntry]
        if let data = try? Data(contentsOf: localURL),
           let decoded = try? JSONDecoder().decode([EnvVarEntry].self, from: data) {
            localVars = decoded
        } else {
            localVars = []
        }

        let localIdSet = Set(localVars.map { $0.id })

        // Merge by id — remote wins for same-id (propagates edits), keep local-only
        var varMap = Dictionary(localVars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var addedNew = false
        for rv in remoteVars {
            if varMap[rv.id] == nil { addedNew = true }
            varMap[rv.id] = rv  // remote wins for existing; adds new
        }

        // Also check if remote has keys we don't — means local has keys remote doesn't
        let remoteIdSet = Set(remoteVars.map { $0.id })
        let localHasUniqueKeys = !localIdSet.subtracting(remoteIdSet).isEmpty

        let merged = Array(varMap.values).sorted(by: { $0.createdAt < $1.createdAt })
        if let data = try? JSONEncoder().encode(merged) {
            try? data.write(to: localURL, options: .atomic)
            // Reload EnvVarStore
            EnvVarStore.shared.reloadFromDisk()
            logger.info("[iCloud] mergeEnvVars: merged \(merged.count) vars (addedNew=\(addedNew), localHasUnique=\(localHasUniqueKeys))")

            // If local has keys that remote doesn't, re-upload our merged result
            // so the other device can pick up our keys too (bidirectional merge).
            // Throttle to at most once per 60s to prevent ping-pong between devices.
            let now = Date()
            if (localHasUniqueKeys || addedNew) && now.timeIntervalSince(Self.lastEnvVarReuploadDate) > 60 {
                Self.lastEnvVarReuploadDate = now
                Task {
                    await ChatStore.shared.markDirty(recordType: "EnvVar", recordId: "env-vars")
                }
                logger.info("[iCloud] mergeEnvVars: marked dirty for re-upload (bidirectional sync, throttled)")
            } else if localHasUniqueKeys || addedNew {
                logger.info("[iCloud] mergeEnvVars: skipping re-upload (throttled, last=\(Self.lastEnvVarReuploadDate))")
            }
        }
    }
}
