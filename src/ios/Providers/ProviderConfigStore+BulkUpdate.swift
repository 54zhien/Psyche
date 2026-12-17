import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Bulk Update (for migration)

    /// - Parameter orderReason: [T-group-order-log] for the `[GroupOrder]`
    ///   log only (`restore-merge` from a backup restore).
    func applyConfig(_ newConfig: ProviderConfig, orderReason: String = "apply-config") {
        GroupOrderLog.noteAll(reason: orderReason, before: config.modelGroups, after: newConfig.modelGroups)
        config = newConfig
        save()
    }

    /// Apply a merged config from iCloud sync without triggering a markDirty upload.
    /// Used by `CloudSyncEngine.mergeProviderConfig` — it replaces the in-memory config,
    /// writes it to disk, and publishes the change, but does NOT schedule a re-upload.
    /// The caller decides separately whether the merge produced data that needs to be
    /// pushed back to iCloud (via the existing "localHasUnique" re-upload path).
    // [T-provider-sync-apply-interaction-defer] Deferral plumbing for
    // applyMergedConfigFromSync — see the gate comment inside it. The stored
    // properties live in ProviderConfigStore.swift (extensions can't declare them).
    private static let postForegroundSettleSeconds: TimeInterval = 1.5

    private func shouldDeferSyncApply() -> Bool {
        // Backgrounded: apply immediately as before. Rendering is suspended
        // (no async-render race), and a long-running background agent must
        // keep reading fresh provider config for routing.
        guard UIApplication.shared.applicationState == .active else { return false }
        if Date().timeIntervalSince(lastDidBecomeActiveAt) < Self.postForegroundSettleSeconds {
            return true
        }
        // Any UIKit scroll drag/deceleration puts the main runloop into
        // tracking mode — a global signal that covers every scrollable
        // surface, including the provider instance and model picker lists.
        if RunLoop.main.currentMode == .tracking { return true }
        return false
    }

    private func armSyncApplyRetry() {
        guard syncApplyRetryTimer == nil else { return }
        logger.info("[v3sync] applyMergedConfigFromSync DEFERRED (settleWindow=\(Date().timeIntervalSince(self.lastDidBecomeActiveAt) < Self.postForegroundSettleSeconds) tracking=\(RunLoop.main.currentMode == .tracking)) — will retry on quiet")
        // .default runloop mode only: while a scroll keeps the runloop in
        // tracking mode the timer stays parked, and it fires on the first
        // idle frame after the interaction ends — exactly the quiet moment
        // the deferral is waiting for.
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

    /// - Parameter source: [T-group-order-log] who produced `newConfig`, for
    ///   the `[GroupOrder] reason=sync-apply` line only: `v3-db-refresh` (the
    ///   row-level inbound merges, read back from the database),
    ///   `legacy-merge`, `restore`, or `deferred` for an apply that was held
    ///   back and is replayed.
    func applyMergedConfigFromSync(_ newConfig: ProviderConfig, source: String = "v3-db-refresh") {
        // Compute the set of instances that ended up with zero model
        // entries after the merge. The remote ProviderConfig snapshot
        // can be missing model rows when the peer hadn't refreshed yet
        // (or pushed before its own model fetch completed). Without a
        // follow-up refresh the model picker would be empty for those
        // instances on this device.
        let priorInstanceIds = Set(config.instances.map(\.id))
        let instancesNeedingRefresh: [ProviderInstance] = newConfig.instances.filter { inst in
            // Only instances that are either brand-new on this device
            // (never seen before) OR have no model entries after the
            // merge are worth refreshing — an existing instance with a
            // populated picker should be left alone.
            let entriesAfter = newConfig.modelEntries.filter { $0.providerInstanceId == inst.id }
            return entriesAfter.isEmpty && (!priorInstanceIds.contains(inst.id) ||
                                            !config.modelEntries.contains { $0.providerInstanceId == inst.id })
        }

        // [T-icloud-provider-sync-consistency] Collapse cross-device duplicate
        // entries. Each device assigns a RANDOM uuid to a freshly-refreshed
        // model, so two devices refreshing the same instance produce two
        // ProviderModelEntryV3 records for the same (instanceId, modelId) —
        // surfacing as the same model appearing 2-3× in the picker. Fold them
        // to one deterministic representative (lexicographically smallest uuid,
        // non-custom preferred) AND rewrite every group member reference from
        // the pruned uuids to the representative, so a group that pointed at a
        // now-removed duplicate doesn't become a dangling reference. Because
        // the representative is chosen deterministically, every device
        // converges to the SAME survivor and the SAME group references.
        let (deduped, prunedEntryIds) = Self.dedupeEntriesByModel(newConfig)

        // [T-ios-config-noop-publish-storm] No-op compensation short-circuit.
        // The periodic fetchRecent poll is purely a safety net — the common
        // case is "nothing changed since the last push", so `deduped` comes
        // back byte-identical to the in-memory `config`. Assigning it anyway
        // fired `@Published config`'s objectWillChange unconditionally, which
        // invalidated EVERY SwiftUI view observing ProviderConfigStore.shared —
        // including ContentView (whose body re-eval re-creates AIChatView, each
        // re-init wastefully constructing a throwaway CachedViewModel) and
        // AIChatView itself. During a scroll glide that landed on the main
        // thread as a deceleration-phase frame drop (see the MLTRACE decel
        // trace: AIChatView.init + updateUIViewController + applySubViewport-
        // Compensation firing mid-decel right before a ~100ms dropped frame).
        // When the merged result is identical AND there's nothing to prune /
        // refresh, skip the publish + disk + DB write entirely — the poll was
        // genuinely a no-op. Any real change (diff, prune, empty-picker
        // instance) still falls through to the full apply below.
        if deduped == config, prunedEntryIds.isEmpty, instancesNeedingRefresh.isEmpty {
            return
        }

        // [T-provider-sync-apply-interaction-defer] Hold the whole-store
        // publish out of the two windows where it has raced the async
        // renderer into an AttributeGraph SIGSEGV (field pair 2026-08-01,
        // 1.12(2) iOS 27: both crashes = foreground return + large inbound
        // provider merge, one mid-scroll — ViewGraph.updateOutputsAsync /
        // AGGraphWithMainThreadHandler, the FB13213926 async-render family):
        //   1. the first seconds after didBecomeActive, while SwiftUI is
        //      rebuilding the hosting graph for the returning scene — and
        //      exactly when the foreground sync fetch delivers its burst;
        //   2. any live scroll (RunLoop.main in UITracking mode — global,
        //      covers the provider/model pickers, not just the chat list).
        // Assigning `config` invalidates EVERY observer of the shared store
        // at once; deferring it a few hundred ms to the next quiet moment is
        // invisible to the user and keeps the giant graph update out of the
        // fragile frames. Latest snapshot wins while deferred; DB/disk
        // mirrors move with the apply, so state stays consistent.
        if shouldDeferSyncApply() {
            pendingSyncApply = newConfig
            armSyncApplyRetry()
            return
        }

        // [T-group-order-log] The moment an inbound result replaces what the
        // app is using. The sync paths log their own decision in detail; this
        // line also catches anything they did not (and the dedupe above).
        GroupOrderLog.noteAll(reason: "sync-apply", before: config.modelGroups,
                              after: deduped.modelGroups, detail: "source=\(source)")
        config = deduped
        // [T-icloud-fresh-restore-provider-groups] Summary of what this device
        // holds after an inbound merge — the single most useful triage line for
        // "fresh restore is missing providers/groups": shows instance / entry /
        // group counts plus total group members actually present.
        let groupMembers = deduped.modelGroups.reduce(0) { $0 + $1.memberEntryIds.count }
        logger.info("[v3sync] applyMergedConfigFromSync: instances=\(deduped.instances.count) entries=\(deduped.modelEntries.count) groups=\(deduped.modelGroups.count) groupMembers=\(groupMembers) prunedDup=\(prunedEntryIds.count)")
        // [T-icloud-provider-sync-apply-offmain] Persist to disk WITHOUT going
        // through `save()` (which would markDirty) — and do the encode + atomic
        // write OFF the main thread. Encoding the full provider config (hundreds
        // of model entries) + a synchronous file write was a measurable chunk of
        // the per-apply main-thread cost behind the scroll stalls. The in-memory
        // `config` (@Published) is already assigned above, so the disk mirror is
        // a fire-and-forget snapshot write with no ordering dependency; a later
        // apply simply overwrites it atomically. The SQLite mirror below is
        // likewise already off-main.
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
        // Mirror the merged config into SQLite too — but suppress v3
        // markDirty emission since this update originated INBOUND from
        // sync (re-emitting it would round-trip the same payload back
        // to cloud, exactly the v2 ping-pong we're trying to escape).
        // The lastSavedSnapshot is also updated so the next mutate's
        // diff is correctly anchored against the freshly-merged state.
        lastSavedSnapshot = config
        if let db {
            let snapshot = config
            let toDelete = prunedEntryIds
            Task.detached {
                // [T-icloud-agentloop-wipe] INBOUND path — turn on the
                // local-only preserve guard. agentLoopModelEntryIds is
                // per-device state that a peer's config knows nothing about, so
                // an inbound snapshot legitimately carries `[]` for it; without
                // this the replace below would erase the user's agent-loop
                // selection on every merge (Psyche#98 defect 2). The
                // user-initiated save() path deliberately does NOT set this —
                // there, an empty list really does mean "clear it".
                await db.bulkReplace(from: snapshot, preserveLocalOnlyStateIfEmpty: true)
                // Physically remove the pruned duplicate entry rows so they
                // don't reappear from the DB, and tombstone them so the
                // deletion propagates instead of resurrecting from a peer.
                for eid in toDelete { await db.deleteEntryRow(id: eid) }
            }
        }
        if !prunedEntryIds.isEmpty {
            logger.info("[ModelList] applyMergedConfigFromSync: collapsed \(prunedEntryIds.count) cross-device duplicate entry/entries; rewrote group refs to representatives")
            // Tombstone the pruned uuids so the fold propagates to peers.
            for eid in prunedEntryIds {
                Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: eid, operation: "delete") }
            }
        }

        // Fire-and-forget model refreshes for instances left empty.
        // refreshModels handles errors internally and writes back via
        // replaceEntries — which will markDirty for the next sync round
        // (idempotent if the picker is genuinely empty).
        if !instancesNeedingRefresh.isEmpty {
            logger.info("[ModelList] applyMergedConfigFromSync: \(instancesNeedingRefresh.count) instance(s) have empty model lists, scheduling refresh")
            for inst in instancesNeedingRefresh {
                Task { await refreshModels(for: inst) }
            }
        }
    }

    /// [T-icloud-provider-sync-consistency] Collapse duplicate model entries
    /// that share the same (providerInstanceId, baseModel.id) — the cross-device
    /// duplication caused by random per-device entry uuids — and rewrite all
    /// group member references onto the surviving representative.
    ///
    /// Determinism (so every device converges identically):
    ///   representative = among entries with the same composite key, prefer
    ///   isCustom==false; tie-break by lexicographically smallest uuid.
    ///
    /// Returns the deduped config and the list of pruned (non-representative)
    /// entry uuids so the caller can delete + tombstone them.
    static func dedupeEntriesByModel(_ input: ProviderConfig) -> (config: ProviderConfig, prunedEntryIds: [String]) {
        var config = input
        // Group entries by composite key.
        var byKey: [String: [ModelEntry]] = [:]
        for e in config.modelEntries {
            byKey[e.compositeKey, default: []].append(e)
        }
        guard byKey.values.contains(where: { $0.count > 1 }) else {
            return (config, [])  // no duplicates — fast path
        }
        // For each duplicated key pick a deterministic representative and map
        // every other uuid → representative uuid.
        var uuidRewrite: [String: String] = [:]  // prunedUuid → representativeUuid
        var pruned: [String] = []
        var survivors: [ModelEntry] = []
        for (_, entries) in byKey {
            if entries.count == 1 { survivors.append(entries[0]); continue }
            var rep = entries.sorted { a, b in
                if a.isCustom != b.isCustom { return !a.isCustom }  // non-custom first
                return a.uuid < b.uuid                              // then smallest uuid
            }.first!
            // [T-ios-hidden-models-restored] The representative choice is
            // deterministic by uuid, NOT by user intent — a duplicate that
            // carries the user's overlay (isHidden / overrides) could be the
            // one pruned, silently unhiding the model. Fold the overlay from
            // the duplicate with the newest userModifiedAt into the survivor.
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
            // Rewrite group member references from pruned uuids → representative.
            for i in config.modelGroups.indices {
                var seen = Set<String>()
                config.modelGroups[i].memberEntryIds = config.modelGroups[i].memberEntryIds.compactMap { mid in
                    let mapped = uuidRewrite[mid] ?? mid
                    return seen.insert(mapped).inserted ? mapped : nil  // de-dup after rewrite
                }
                // Carry add/remove tombstones across the rewrite too.
                for (pruned, rep) in uuidRewrite {
                    if let t = config.modelGroups[i].addedMembers.removeValue(forKey: pruned) {
                        config.modelGroups[i].addedMembers[rep] = max(config.modelGroups[i].addedMembers[rep] ?? .distantPast, t)
                    }
                    if let t = config.modelGroups[i].removedMembers.removeValue(forKey: pruned) {
                        config.modelGroups[i].removedMembers[rep] = max(config.modelGroups[i].removedMembers[rep] ?? .distantPast, t)
                    }
                }
            }
            // Rewrite agent-loop entry references too.
            var seenAL = Set<String>()
            config.agentLoopModelEntryIds = config.agentLoopModelEntryIds.compactMap { id in
                let mapped = uuidRewrite[id] ?? id
                return seenAL.insert(mapped).inserted ? mapped : nil
            }
        }
        return (config, pruned)
    }

    // MARK: - [T-provider-entry-composite-key] legacyUuid normalization

    /// Rewrite every group / binding / agent-loop reference that matches a known
    /// legacyUuid to its composite key, using `legacyUuidToCompositeKey`.
    /// Idempotent. Returns true if anything changed (so caller can persist).
    /// References that don't match any known legacyUuid are LEFT AS-IS — never
    /// dropped — so an out-of-order arrival just normalizes later when the entry
    /// record (and thus its legacyUuid mapping) shows up.
    @discardableResult
    func normalizeReferences() -> Bool {
        guard !legacyUuidToCompositeKey.isEmpty else { return false }
        let map = legacyUuidToCompositeKey
        var changed = false

        func remap(_ ref: String) -> String { map[ref] ?? ref }

        // Groups: memberEntryIds + added/removed member keys.
        for i in config.modelGroups.indices {
            let before = config.modelGroups[i].memberEntryIds
            var seen = Set<String>()
            let after = before.compactMap { mid -> String? in
                let m = remap(mid)
                return seen.insert(m).inserted ? m : nil
            }
            if after != before {
                // [T-group-order-log] Ids are remapped here, so compare the
                // remapped "before" with the result: what is left is a member
                // dropped as a duplicate or one that changed places.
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

        // Agent-loop entry ids.
        let alBefore = config.agentLoopModelEntryIds
        var seenAL = Set<String>()
        let alAfter = alBefore.compactMap { id -> String? in
            let m = remap(id); return seenAL.insert(m).inserted ? m : nil
        }
        if alAfter != alBefore { config.agentLoopModelEntryIds = alAfter; changed = true }

        // Session bindings: directEntry.compositeKey + group.resolvedEntryId.
        for (sid, var binding) in config.sessionBindings {
            var bChanged = false
            func fixSource(_ src: SessionModelSource) -> SessionModelSource {
                switch src {
                case .directEntry(let mid, let ck):
                    // Prefer composite key; if absent but mid is a known legacy
                    // uuid, fill composite key (keep mid for downgrade).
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
    /// Triggers normalizeReferences when anything new was learned.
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

    /// [T-provider-entry-id-canonicalize] Resolve a (possibly legacy random-uuid)
    /// entry id to its canonical composite key, if a mapping is known. Returns
    /// nil when the id is already composite (contains "/") or unknown — callers
    /// then fall back to the id as-is. Used by the inbound delete path so a
    /// raw-uuid `op=delete` from the cloud removes the locally composite-keyed
    /// row instead of silently no-op'ing.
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
