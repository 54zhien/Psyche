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

    /// Merge a ProviderConfig into local state for a BACKUP RESTORE.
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

    /// The actual union-by-id merge, shared by inbound sync and backup restore. `isRestore` only affects
    /// the re-upload decision at the end.
    @MainActor
    @discardableResult
    private static func mergeProviderConfigBody(remote: ProviderConfig,
                                                isRestore: Bool) async
        -> ProviderConfigMergeOutcome {
        let store = ProviderConfigStore.shared
        var local = store.config

        let localInstanceIds = Set(local.instances.map { $0.id })
        let localGroupIds = Set(local.modelGroups.map { $0.id })

        let preRestoreConfig = local
        let mergedInstanceTombstones: [ProviderConfigTombstone]
        let mergedEntryTombstones: [ProviderConfigTombstone]
        let mergedGroupTombstones: [ProviderConfigTombstone]
        if isRestore {
            mergedInstanceTombstones = ProviderConfigTombstone.survivingRestore(
                local.deletedInstances, restoring: Set(remote.instances.map(\.id)))
            mergedEntryTombstones = ProviderConfigTombstone.survivingRestore(
                local.deletedModelEntries, restoring: Set(remote.modelEntries.map(\.id)))
            mergedGroupTombstones = ProviderConfigTombstone.survivingRestore(
                local.deletedModelGroups, restoring: Set(remote.modelGroups.map(\.id)))
            let revived = local.deletedModelGroups.count - mergedGroupTombstones.count
            if revived > 0 {
                logger.info("[Restore] provider merge: \(revived) deleted model group(s) restored from the backup (local tombstones cleared)")
            }
        } else {
            mergedInstanceTombstones = mergeTombstones(local.deletedInstances, remote.deletedInstances)
            mergedEntryTombstones    = mergeTombstones(local.deletedModelEntries, remote.deletedModelEntries)
            mergedGroupTombstones    = mergeTombstones(local.deletedModelGroups, remote.deletedModelGroups)
        }
        let tombstonedInstanceIds = Set(mergedInstanceTombstones.map(\.id))
        let tombstonedEntryIds    = Set(mergedEntryTombstones.map(\.id))
        let tombstonedGroupIds    = Set(mergedGroupTombstones.map(\.id))

        var instanceMap = Dictionary(local.instances.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for ri in remote.instances where !tombstonedInstanceIds.contains(ri.id) {
            instanceMap[ri.id] = ri
        }
        for tid in tombstonedInstanceIds {
            instanceMap.removeValue(forKey: tid)
        }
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
            for inst in instanceMap.values where !placed.contains(inst.id) {
                ordered.append(inst)
            }
            local.instances = ordered
        } else {
            local.instances = Array(instanceMap.values).sorted(by: { $0.createdAt < $1.createdAt })
        }
        local.modelEntries.removeAll { tombstonedInstanceIds.contains($0.providerInstanceId) }

        let localEntriesSnapshot = local.modelEntries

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
        var skippedLegacyOverlay = 0
        var skippedOlderRemote = 0

        if !tombstonedEntryIds.isEmpty {
            local.modelEntries.removeAll { tombstonedEntryIds.contains($0.id) }
            localIndex.removeAll(keepingCapacity: true)
            for (idx, e) in local.modelEntries.enumerated() {
                localIndex[EntryKey(instanceId: e.providerInstanceId, modelId: e.baseModel.id)] = idx
            }
        }

        for re in remote.modelEntries {
            if tombstonedEntryIds.contains(re.id) { continue }
            if tombstonedInstanceIds.contains(re.providerInstanceId) { continue }
            guard re.isUserModified else {
                skipped += 1
                continue
            }
            accepted += 1

            let key = EntryKey(instanceId: re.providerInstanceId, modelId: re.baseModel.id)
            if let idx = localIndex[key] {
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
                    updated.userModifiedAt = re.userModifiedAt
                    local.modelEntries[idx] = updated
                }
            } else if re.isCustom {
                local.modelEntries.append(re)
                localIndex[key] = local.modelEntries.count - 1
                insertedCustom += 1
            }
        }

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

        if !tombstonedGroupIds.isEmpty {
            local.modelGroups.removeAll { tombstonedGroupIds.contains($0.id) }
        }
        var groupMap = Dictionary(local.modelGroups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let orderLogReason = isRestore ? "restore-merge" : "sync-inbound-legacy"
        var groupIdRewrites: [String: String] = [:]
        var localGroupByName: [String: String] = [:]
        for g in local.modelGroups { localGroupByName[g.name] = g.id }
        for rg in remote.modelGroups {
            if tombstonedGroupIds.contains(rg.id) { continue }
            var rg = rg
            if !tombstonedEntryIds.isEmpty {
                rg.memberEntryIds.removeAll { tombstonedEntryIds.contains($0) }
            }
            if let localGroup = groupMap[rg.id] {
                var merged = rg
                var order = rg.memberEntryIds
                let remoteSet = Set(order)
                for mid in localGroup.memberEntryIds where !remoteSet.contains(mid) {
                    order.append(mid)
                }
                merged.memberEntryIds = order
                GroupOrderLog.note(reason: orderLogReason, groupId: rg.id, name: rg.name,
                                   before: localGroup.memberEntryIds, after: order, warnOnReorder: true,
                                   detail: "path=same-id winner=remote remote=\(GroupOrderDiff.describe(rg.memberEntryIds))")
                groupMap[rg.id] = merged
            } else if let collidingLocalId = localGroupByName[rg.name], collidingLocalId != rg.id {
                let canonicalId = min(collidingLocalId, rg.id)
                let otherId = max(collidingLocalId, rg.id)
                groupIdRewrites[otherId] = canonicalId

                if canonicalId == collidingLocalId {
                    if var winner = groupMap[canonicalId] {
                        let orderBefore = winner.memberEntryIds   // [T-group-order-log]
                        var seen = Set(winner.memberEntryIds)
                        for mid in rg.memberEntryIds where !seen.contains(mid) {
                            winner.memberEntryIds.append(mid)
                            seen.insert(mid)
                        }
                        GroupOrderLog.note(reason: orderLogReason, groupId: canonicalId, name: winner.name,
                                           before: orderBefore, after: winner.memberEntryIds, warnOnReorder: true,
                                           detail: "path=same-name winner=local collapsed=\(otherId.prefix(8)) remote=\(GroupOrderDiff.describe(rg.memberEntryIds))")
                        groupMap[canonicalId] = winner
                    }
                } else {
                    var winner = rg
                    if let oldLocal = groupMap[collidingLocalId] {
                        var seen = Set(winner.memberEntryIds)
                        for mid in oldLocal.memberEntryIds where !seen.contains(mid) {
                            winner.memberEntryIds.append(mid)
                            seen.insert(mid)
                        }
                        GroupOrderLog.note(reason: orderLogReason, groupId: canonicalId, name: winner.name,
                                           before: oldLocal.memberEntryIds, after: winner.memberEntryIds, warnOnReorder: true,
                                           detail: "path=same-name winner=remote collapsed=\(otherId.prefix(8)) remote=\(GroupOrderDiff.describe(rg.memberEntryIds))")
                    }
                    groupMap.removeValue(forKey: collidingLocalId)
                    groupMap[canonicalId] = winner
                    localGroupByName[winner.name] = canonicalId
                }
                logger.info("[ModelList] mergeProviderConfig: group name collision '\(rg.name)' collapsed: \(otherId.prefix(8)) -> \(canonicalId.prefix(8))")
            } else {
                groupMap[rg.id] = rg
                localGroupByName[rg.name] = rg.id
            }
        }
        if isRestore {
            var orderedGroups: [ModelGroup] = []
            var placedGroups = Set<String>()
            for rg in remote.modelGroups {
                if let merged = groupMap[rg.id] {
                    orderedGroups.append(merged)
                    placedGroups.insert(merged.id)
                }
            }
            for lg in local.modelGroups where !placedGroups.contains(lg.id) {
                if let merged = groupMap[lg.id] {
                    orderedGroups.append(merged)
                    placedGroups.insert(merged.id)
                }
            }
            for g in groupMap.values where !placedGroups.contains(g.id) {
                orderedGroups.append(g)
                placedGroups.insert(g.id)
            }
            local.modelGroups = orderedGroups
        } else {
            var orderedGroups: [ModelGroup] = []
            var placedGroups = Set<String>()
            for lg in local.modelGroups {
                if let merged = groupMap[lg.id] {
                    orderedGroups.append(merged)
                    placedGroups.insert(merged.id)
                }
            }
            for g in groupMap.values where !placedGroups.contains(g.id) {
                orderedGroups.append(g)
                placedGroups.insert(g.id)
            }
            local.modelGroups = orderedGroups
        }

        if !groupIdRewrites.isEmpty {
            if let def = local.defaultPrimaryGroupId, let replacement = groupIdRewrites[def] {
                local.defaultPrimaryGroupId = replacement
            }
            if let def = local.defaultSubGroupId, let replacement = groupIdRewrites[def] {
                local.defaultSubGroupId = replacement
            }
            local.agentLoopGroupIds = local.agentLoopGroupIds.map { groupIdRewrites[$0] ?? $0 }
        }


        let remoteInstanceIds = Set(remote.instances.map { $0.id })
        let remoteGroupIds = Set(remote.modelGroups.map { $0.id })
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
        let remoteTombstoneIds = Set(remote.deletedInstances.map(\.id))
            .union(remote.deletedModelEntries.map(\.id))
            .union(remote.deletedModelGroups.map(\.id))
        let localTombstoneIds = Set(local.deletedInstances.map(\.id))
            .union(local.deletedModelEntries.map(\.id))
            .union(local.deletedModelGroups.map(\.id))
        let localHasUniqueTombstones = !localTombstoneIds.subtracting(remoteTombstoneIds).isEmpty
        let localHasUnique = !localInstanceIds.subtracting(remoteInstanceIds).isEmpty
            || !localUserIntentKeys.subtracting(remoteUserIntentKeys).isEmpty
            || !localGroupIds.subtracting(remoteGroupIds).isEmpty
            || localHasUniqueTombstones

        local.deletedInstances    = mergedInstanceTombstones
        local.deletedModelEntries = mergedEntryTombstones
        local.deletedModelGroups  = mergedGroupTombstones


        store.applyMergedConfigFromSync(local, source: isRestore ? "restore" : "legacy-merge")
        logger.info("[iCloud] mergeProviderConfig: merged \(instanceMap.count) instances, \(local.modelEntries.count) entries, \(local.modelGroups.count) groups")

        if isRestore {
            Task {
                await ChatStore.shared.markDirty(recordType: "ProviderConfig",
                                                 recordId: "provider-config")
            }
            let prior = preRestoreConfig
            Task { await store.markRestoredRecordsDirty(prior: prior) }
            logger.info("[iCloud] mergeProviderConfigForRestore: merged and marked dirty")
            return .applied
        }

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

    /// Union of two tombstone arrays by id, keeping the most recent `deletedAt` per id.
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
    @MainActor
    static func mergeEnvVars(remoteJson: String) {
        guard let remoteData = remoteJson.data(using: .utf8),
              let remoteVars = try? JSONDecoder().decode([EnvVarEntry].self, from: remoteData) else {
            logger.info("[iCloud] mergeEnvVars: failed to decode remote JSON")
            return
        }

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

        var varMap = Dictionary(localVars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var addedNew = false
        for rv in remoteVars {
            if varMap[rv.id] == nil { addedNew = true }
            varMap[rv.id] = rv
        }

        let remoteIdSet = Set(remoteVars.map { $0.id })
        let localHasUniqueKeys = !localIdSet.subtracting(remoteIdSet).isEmpty

        let merged = Array(varMap.values).sorted(by: { $0.createdAt < $1.createdAt })
        if let data = try? JSONEncoder().encode(merged) {
            try? data.write(to: localURL, options: .atomic)
            EnvVarStore.shared.reloadFromDisk()
            logger.info("[iCloud] mergeEnvVars: merged \(merged.count) vars (addedNew=\(addedNew), localHasUnique=\(localHasUniqueKeys))")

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
