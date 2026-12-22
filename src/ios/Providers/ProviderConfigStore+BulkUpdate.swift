import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Bulk Update (for migration)

    /// Parameter orderReason: for the `[GroupOrder]` log only (`restore-merge` from a backup restore).
    func applyConfig(_ newConfig: ProviderConfig, orderReason: String = "apply-config") {
        GroupOrderLog.noteAll(reason: orderReason, before: config.modelGroups, after: newConfig.modelGroups)
        config = newConfig
        save()
    }

    /// Apply a merged config from iCloud sync without triggering a markDirty upload.
    private static let postForegroundSettleSeconds: TimeInterval = 1.5

    private func shouldDeferSyncApply() -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        if Date().timeIntervalSince(lastDidBecomeActiveAt) < Self.postForegroundSettleSeconds {
            return true
        }
        if RunLoop.main.currentMode == .tracking { return true }
        return false
    }

    private func armSyncApplyRetry() {
        guard syncApplyRetryTimer == nil else { return }
        logger.info("[v3sync] applyMergedConfigFromSync DEFERRED (settleWindow=\(Date().timeIntervalSince(self.lastDidBecomeActiveAt) < Self.postForegroundSettleSeconds) tracking=\(RunLoop.main.currentMode == .tracking)) — will retry on quiet")
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.syncApplyRetryTimer = nil
                guard let pending = self.pendingSyncApply else { return }
                self.pendingSyncApply = nil
                self.applyMergedConfigFromSync(pending, source: "deferred")
            }
        }
        syncApplyRetryTimer = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    /// Parameter source: who produced `newConfig`, for the `[GroupOrder] reason=sync-apply` line only.
    func applyMergedConfigFromSync(_ newConfig: ProviderConfig, source: String = "v3-db-refresh") {
        let priorInstanceIds = Set(config.instances.map(\.id))
        let instancesNeedingRefresh: [ProviderInstance] = newConfig.instances.filter { inst in
            let entriesAfter = newConfig.modelEntries.filter { $0.providerInstanceId == inst.id }
            return entriesAfter.isEmpty && (!priorInstanceIds.contains(inst.id) ||
                                            !config.modelEntries.contains { $0.providerInstanceId == inst.id })
        }

        let (deduped, prunedEntryIds) = Self.dedupeEntriesByModel(newConfig)

        if deduped == config, prunedEntryIds.isEmpty, instancesNeedingRefresh.isEmpty {
            return
        }

        if shouldDeferSyncApply() {
            pendingSyncApply = newConfig
            armSyncApplyRetry()
            return
        }

        GroupOrderLog.noteAll(reason: "sync-apply", before: config.modelGroups,
                              after: deduped.modelGroups, detail: "source=\(source)")
        config = deduped
        let groupMembers = deduped.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
        logger.info("[v3sync] applyMergedConfigFromSync: instances=\(deduped.instances.count) entries=\(deduped.modelEntries.count) groups=\(deduped.modelGroups.count) groupMembers=\(groupMembers) prunedDup=\(prunedEntryIds.count)")
        let snapshotForDisk = config
        let diskURL = fileURL
        Task.detached(priority: .utility) {
            do {
                let data = try JSONEncoder().encode(snapshotForDisk)
                try data.write(to: diskURL, options: .atomic)
            } catch {
                AppLogger(category: "ProviderConfigStore").error("Failed to persist merged provider config: \(error)")
            }
        }
        lastSavedSnapshot = config
        if let db {
            let snapshot = config
            let toDelete = prunedEntryIds
            Task.detached {
                await db.bulkReplace(from: snapshot, preserveLocalOnlyStateIfEmpty: true)
                for eid in toDelete { await db.deleteEntryRow(id: eid) }
            }
        }
        if !prunedEntryIds.isEmpty {
            logger.info("[ModelList] applyMergedConfigFromSync: collapsed \(prunedEntryIds.count) cross-device duplicate entry/entries; rewrote group refs to representatives")
            for eid in prunedEntryIds {
                Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: eid, operation: "delete") }
            }
        }

        if !instancesNeedingRefresh.isEmpty {
            logger.info("[ModelList] applyMergedConfigFromSync: \(instancesNeedingRefresh.count) instance(s) have empty model lists, scheduling refresh")
            for inst in instancesNeedingRefresh {
                Task { await refreshModels(for: inst) }
            }
        }
    }

    /// Collapse duplicate model entries that share the same (providerInstanceId, baseModel.id) - the
    /// cross-device duplication caused by random per-device entry uuids.
    static func dedupeEntriesByModel(_ input: ProviderConfig) -> (config: ProviderConfig, prunedEntryIds: [String]) {
        var config = input
        var byKey: [String: [ModelEntry]] = [:]
        for e in config.modelEntries {
            byKey[e.compositeKey, default: []].append(e)
        }
        guard byKey.values.contains(where: { $0.count > 1 }) else {
            return (config, [])
        }
        var uuidRewrite: [String: String] = [:]
        var pruned: [String] = []
        var survivors: [ModelEntry] = []
        for (_, entries) in byKey {
            if entries.count == 1 { survivors.append(entries[0]); continue }
            var rep = entries.sorted { a, b in
                if a.isCustom != b.isCustom { return !a.isCustom }
                return a.uuid < b.uuid
            }.first!
            if let best = entries
                .compactMap({ e in e.userModifiedAt.map { (e, $0) } })
                .max(by: { $0.1 < $1.1 }),
               (rep.userModifiedAt ?? .distantPast) < best.1 {
                rep.isHidden = best.0.isHidden
                rep.overrides = best.0.overrides
                rep.userModifiedAt = best.1
            }
            survivors.append(rep)
            for e in entries where e.uuid != rep.uuid {
                uuidRewrite[e.uuid] = rep.uuid
                pruned.append(e.uuid)
            }
        }
        config.modelEntries = survivors
        if !uuidRewrite.isEmpty {
            let groupsBeforeRewrite = config.modelGroups   // [T-group-order-log]
            defer {
                GroupOrderLog.noteAll(reason: "dedupe", before: groupsBeforeRewrite, after: config.modelGroups,
                                      detail: "rewrittenEntries=\(uuidRewrite.count)")
            }
            for i in config.modelGroups.indices {
                var seen = Set<String>()
                config.modelGroups[i].memberEntryIds = config.modelGroups[i].memberEntryIds.compactMap { mid in
                    let mapped = uuidRewrite[mid] ?? mid
                    return seen.insert(mapped).inserted ? mapped : nil
                }
                for (pruned, rep) in uuidRewrite {
                    if let t = config.modelGroups[i].addedMembers.removeValue(forKey: pruned) {
                        config.modelGroups[i].addedMembers[rep] = max(config.modelGroups[i].addedMembers[rep] ?? .distantPast, t)
                    }
                    if let t = config.modelGroups[i].removedMembers.removeValue(forKey: pruned) {
                        config.modelGroups[i].removedMembers[rep] = max(config.modelGroups[i].removedMembers[rep] ?? .distantPast, t)
                    }
                }
            }
            var seenAL = Set<String>()
            config.agentLoopModelEntryIds = config.agentLoopModelEntryIds.compactMap { id in
                let mapped = uuidRewrite[id] ?? id
                return seenAL.insert(mapped).inserted ? mapped : nil
            }
        }
        return (config, pruned)
    }

    // MARK: - [T-provider-entry-composite-key] legacyUuid normalization

    /// Rewrite every group / binding / agent-loop reference that matches a known legacyUuid to its
    /// composite key, using `legacyUuidToCompositeKey`.
    @discardableResult
    func normalizeReferences() -> Bool {
        guard !legacyUuidToCompositeKey.isEmpty else { return false }
        let map = legacyUuidToCompositeKey
        var changed = false

        func remap(_ ref: String) -> String { map[ref] ?? ref }

        for i in config.modelGroups.indices {
            let before = config.modelGroups[i].memberEntryIds
            var seen = Set<String>()
            let after = before.compactMap { mid -> String? in
                let m = remap(mid)
                return seen.insert(m).inserted ? m : nil
            }
            if after != before {
                GroupOrderLog.note(reason: "normalize", groupId: config.modelGroups[i].id,
                                   name: config.modelGroups[i].name,
                                   before: before.map(remap), after: after, warnOnReorder: true,
                                   detail: "stage=legacy-uuid-remap")
                config.modelGroups[i].memberEntryIds = after; changed = true
            }

            for (oldKey, t) in config.modelGroups[i].addedMembers where map[oldKey] != nil {
                let nk = map[oldKey]!
                config.modelGroups[i].addedMembers.removeValue(forKey: oldKey)
                config.modelGroups[i].addedMembers[nk] = Swift.max(config.modelGroups[i].addedMembers[nk] ?? .distantPast, t)
                changed = true
            }
            for (oldKey, t) in config.modelGroups[i].removedMembers where map[oldKey] != nil {
                let nk = map[oldKey]!
                config.modelGroups[i].removedMembers.removeValue(forKey: oldKey)
                config.modelGroups[i].removedMembers[nk] = Swift.max(config.modelGroups[i].removedMembers[nk] ?? .distantPast, t)
                changed = true
            }
        }

        let alBefore = config.agentLoopModelEntryIds
        var seenAL = Set<String>()
        let alAfter = alBefore.compactMap { id -> String? in
            let m = remap(id); return seenAL.insert(m).inserted ? m : nil
        }
        if alAfter != alBefore { config.agentLoopModelEntryIds = alAfter; changed = true }

        for (sid, var binding) in config.sessionBindings {
            var bChanged = false
            func fixSource(_ src: SessionModelSource) -> SessionModelSource {
                switch src {
                case .directEntry(let mid, let ck):
                    if ck == nil, let mapped = map[mid] {
                        bChanged = true
                        return .directEntry(modelEntryId: mid, compositeKey: mapped)
                    }
                    return src
                case .group(let gid, let rid):
                    let nr = remap(rid)
                    if nr != rid { bChanged = true; return .group(groupId: gid, resolvedEntryId: nr) }
                    return src
                }
            }
            binding.primarySource = fixSource(binding.primarySource)
            if let sub = binding.subModelSource { binding.subModelSource = fixSource(sub) }
            if bChanged { config.sessionBindings[sid] = binding; changed = true }
        }

        if changed {
            logger.info("[CompositeKeyMigrate] normalizeReferences: rewrote uuid→compositeKey references (lmap=\(map.count))")
        }
        return changed
    }

    /// Merge new legacyUuid→compositeKey entries into the map and persist.
    func learnLegacyUuids(_ pairs: [String: String]) {
        var learnedNew = false
        var learnedKeys: [String] = []
        for (uuid, ck) in pairs where legacyUuidToCompositeKey[uuid] != ck {
            legacyUuidToCompositeKey[uuid] = ck
            learnedNew = true
            learnedKeys.append("\(uuid.prefix(8))→\(ck)")
        }
        guard learnedNew else {
            logger.info("[CompositeKeyMigrate] learnLegacyUuids: \(pairs.count) inbound pair(s), none new (lmap=\(self.legacyUuidToCompositeKey.count))")
            return
        }
        logger.info("[CompositeKeyMigrate] learnLegacyUuids: learned \(learnedKeys.count) new mapping(s) [\(learnedKeys.prefix(6).joined(separator: ","))] lmap=\(self.legacyUuidToCompositeKey.count)")
        persistLegacyUuidMap()
        if normalizeReferences() {
            save()
            logger.info("[CompositeKeyMigrate] learnLegacyUuids: normalizeReferences rewrote references after learning + saved")
        }
    }

    /// Resolve a (possibly legacy random-uuid) entry id to its canonical composite key, if a mapping is
    /// known.
    func canonicalEntryId(forLegacy id: String) -> String? {
        if id.contains("/") { return nil }
        return legacyUuidToCompositeKey[id]
    }

    private func persistLegacyUuidMap() {
        guard let db else { return }
        let snapshot = legacyUuidToCompositeKey
        let json = (try? JSONEncoder().encode(snapshot)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        Task.detached { await db.setLegacyUuidMapKV(json) }
    }

    func loadLegacyUuidMap() async {
        guard let db else { return }
        if let s = await db.localKV("legacyUuidMap"),
           let data = s.data(using: .utf8),
           let map = try? JSONDecoder().decode([String: String].self, from: data) {
            self.legacyUuidToCompositeKey = map
        }
    }
}
