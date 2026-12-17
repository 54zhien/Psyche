import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Model Entries

    // MARK: - Entry access (stable sort)
    //
    // The storage order of `config.modelEntries` is an implementation detail —
    // it drifts as a side-effect of `replaceEntries` (which removes all entries
    // for an instance and re-appends them at the end), concurrent auto-refresh
    // finishing in non-deterministic order, and iCloud merge insertions. None
    // of that should leak into the UI.
    //
    // All UI-facing reads go through these three getters, which apply a stable
    // sort: by `instance.createdAt` (so entries of the same provider cluster
    // together in a device-consistent order), then by `baseModel.id`
    // (alphabetic within each provider). This gives the user a predictable
    // layout that survives refreshes and syncs unchanged.
    var modelEntries: [ModelEntry] {
        sortedEntries(config.modelEntries)
    }

    /// All entries for one instance (hidden included), newest/most capable
    /// first. [T-model-release-ranking] Shares `visibleEntries`' ordering so the
    /// provider-detail list and the pickers can't disagree about which model is
    /// "first" — see that method for why alphabetical was actively harmful.
    func entries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
    }

    /// Entries a picker should show for one instance, newest/most capable first.
    ///
    /// [T-model-release-ranking] Deliberately NOT alphabetical. Sorting by
    /// `baseModel.id` puts `gpt-5` above `gpt-5.6-sol` — i.e. it surfaces the
    /// oldest model first, and in the Codex OAuth case the top of the list was
    /// a model the account cannot even call (Psyche#83: the 400 renders as an
    /// empty reply, so a new user reads it as "the app is broken"). Ranking by
    /// release date, then output price, then context window puts the six
    /// callable Codex models in the top six with no hand-maintained order.
    /// Undated models keep their alphabetical order and sit at the end — they
    /// are custom/local/relay entries, so they must stay visible.
    func visibleEntries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId && !$0.isHidden })
    }

    /// [T-model-release-ranking] Release-rank sort that ranks each entry ONCE
    /// (decorate-sort-undecorate), which is what every list-shaped caller should
    /// use instead of `sorted(by: releaseRankOrder)`.
    ///
    /// `releaseRankOrder` resolves BOTH sides on every comparison, so an n-entry
    /// sort performs O(n log n) `ModelReleaseIndex.rank` calls instead of n — and
    /// the first of those also pays for the lazy catalog build. Android hit
    /// exactly this and ANR'd (710b43a64): a Pixel 4a with 939 visible entries
    /// spent ~18,600 rank calls on the main thread while opening a chat, the
    /// first one parsing a 4.5 MB models.dev catalog under memory pressure. iOS
    /// has the same shape with a cheaper index; this removes the complexity
    /// cliff before it is reported.
    ///
    /// The ordering is bit-for-bit identical to `sorted(by: releaseRankOrder)` —
    /// same keys, same `baseModel.id` tiebreak, so the order stays total and the
    /// list cannot jitter. Fewer than two elements return as-is so a device with
    /// no models never triggers a catalog parse just to sort nothing.
    static func sortedByReleaseRank(_ entries: [ModelEntry]) -> [ModelEntry] {
        guard entries.count > 1 else { return entries }
        return entries
            .map { entry in
                (entry: entry, rank: ModelReleaseIndex.rank(
                    modelId: entry.baseModel.id,
                    displayName: entry.baseModel.displayName,
                    contextWindow: entry.baseModel.contextWindow))
            }
            .sorted { a, b in
                if a.rank < b.rank { return true }
                if b.rank < a.rank { return false }
                return a.entry.baseModel.id < b.entry.baseModel.id
            }
            .map(\.entry)
    }

    /// [T-model-release-ranking] The shared comparator. Falls back to the model
    /// id so the order is total and stable when two entries rank identically
    /// (both undated, same price, same context) — otherwise `sorted` could
    /// reshuffle equal elements between reads and the list would visibly jitter.
    ///
    /// Prefer `sortedByReleaseRank` for sorting a whole list — this pairwise form
    /// is for tiebreaking inside another comparator (e.g. the picker's
    /// search-relevance sort), where each side is ranked at most a few times.
    static func releaseRankOrder(_ a: ModelEntry, _ b: ModelEntry) -> Bool {
        let ra = ModelReleaseIndex.rank(modelId: a.baseModel.id,
                                        displayName: a.baseModel.displayName,
                                        contextWindow: a.baseModel.contextWindow)
        let rb = ModelReleaseIndex.rank(modelId: b.baseModel.id,
                                        displayName: b.baseModel.displayName,
                                        contextWindow: b.baseModel.contextWindow)
        if ra < rb { return true }
        if rb < ra { return false }
        return a.baseModel.id < b.baseModel.id
    }

    /// Shared sort used by the flat-list getter. Clusters entries by provider
    /// instance (in `createdAt` order), then alphabetizes by `baseModel.id`
    /// within each cluster. Instances not found in the current config fall to
    /// the end in a stable tail (handles the brief window where an entry exists
    /// but its owning instance was just removed).
    private func sortedEntries(_ entries: [ModelEntry]) -> [ModelEntry] {
        var instanceOrder: [String: Int] = [:]
        for (idx, inst) in config.instances.sorted(by: { $0.createdAt < $1.createdAt }).enumerated() {
            instanceOrder[inst.id] = idx
        }
        let orphanRank = Int.max
        return entries.sorted { a, b in
            let ai = instanceOrder[a.providerInstanceId] ?? orphanRank
            let bi = instanceOrder[b.providerInstanceId] ?? orphanRank
            if ai != bi { return ai < bi }
            return a.baseModel.id < b.baseModel.id
        }
    }

    func entry(for entryId: String) -> ModelEntry? {
        // Built-in System engine members are virtual (synthetic, never stored). They
        // must resolve here so a group with System members (e.g. a [Doubao, System]
        // fallback list) doesn't silently drop System at the entry-lookup guard.
        // Mirrors instance(for:)'s System branch.
        if entryId == SystemVoiceProvider.builtinProviderId
            || entryId.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
            return SystemVoiceCatalog.entry(forCompositeId: entryId)
        }
        // [T-provider-entry-composite-key] `id` is now the compositeKey
        // ("{instanceId}/{modelId}"). Resolve by composite key first; then fall
        // back to the legacy random uuid and the old ":" composite key so a
        // reference written by an older build (or synced from a not-yet-migrated
        // peer) still resolves. The legacyUuid normalization map rewrites these
        // to composite keys over time, but this lookup keeps them working in the
        // meantime — never returns nil just because a reference is still in an
        // old form.
        // [T-composer-typing-lag] Same precedence as before, via the index.
        let index = currentEntryIndex()
        let entries = config.modelEntries
        if let i = index.byId[entryId] { return entries[i] }
        if let i = index.byUuid[entryId] { return entries[i] }
        if let mapped = legacyUuidToCompositeKey[entryId], let i = index.byId[mapped] { return entries[i] }
        if let i = index.byColonKey[entryId] { return entries[i] }
        return nil
    }

    /// [T-ios-psyche-config-entry-id-composite] Normalize an entry reference in
    /// any historical form (composite key, legacy random uuid, legacy ":"
    /// composite) to the entry's CURRENT id (the composite key). Returns the
    /// input unchanged when nothing resolves — callers validate afterwards, so
    /// a truly-unknown reference still fails their existence check.
    func normalizeEntryRef(_ ref: String) -> String {
        entry(for: ref)?.id ?? ref
    }

    /// Add a model entry, deduplicating by providerInstanceId + baseModel.id across all entries.
    /// Returns `false` if a duplicate already exists.
    @discardableResult
    func addEntry(_ entry: ModelEntry) -> Bool {
        guard !config.modelEntries.contains(where: {
            $0.providerInstanceId == entry.providerInstanceId && $0.baseModel.id == entry.baseModel.id
        }) else { return false }
        let inferredModel = entry.baseModel.withInferredModality()
        // Stamp userModifiedAt — addEntry is only called when the user explicitly
        // creates a custom entry (UI "Add Model" flow), so the entry carries user intent.
        // [T-provider-entry-composite-key] uuid param wants the random uuid,
        // not entry.id (which is now the composite key).
        let e = ModelEntry(uuid: entry.uuid, providerInstanceId: entry.providerInstanceId,
                           model: inferredModel, overrides: entry.overrides,
                           isCustom: entry.isCustom, isHidden: entry.isHidden,
                           userModifiedAt: Date())
        config.modelEntries.append(e)
        save()
        return true
    }

    func updateEntry(_ entry: ModelEntry) {
        guard let idx = config.modelEntries.firstIndex(where: { $0.id == entry.id }) else { return }
        // Stamp userModifiedAt on every UI-driven edit so iCloud merge can resolve
        // same-field conflicts by last-write-wins. This is the single funnel for
        // override edits from ProviderInstanceDetailView.
        var stamped = entry
        stamped.userModifiedAt = Date()
        config.modelEntries[idx] = stamped
        save()
    }

    func removeEntry(_ entryId: String) {
        config.modelEntries.removeAll { $0.id == entryId }
        // Also remove from groups — stamp a member-removal tombstone on each
        // group so the removal survives the inbound union-merge on peers.
        let now = Date()
        let groupsBeforePrune = config.modelGroups   // [T-group-order-log]
        for i in config.modelGroups.indices where config.modelGroups[i].memberEntryIds.contains(entryId) {
            config.modelGroups[i].memberEntryIds.removeAll { $0 == entryId }
            config.modelGroups[i].removedMembers[entryId] = now
            config.modelGroups[i].addedMembers[entryId] = nil
        }
        GroupOrderLog.noteAll(reason: "entry-prune", before: groupsBeforePrune, after: config.modelGroups,
                              detail: "cause=remove-entry entry=\(GroupOrderDiff.shortId(entryId))")
        // Remove from agent loop list
        config.agentLoopModelEntryIds.removeAll { $0 == entryId }
        Self.recordTombstone(in: &config.deletedModelEntries, ids: [entryId])
        save()
        // [T-icloud-provider-sync-consistency] emitV3MarkDirty no longer
        // infers deletes from the snapshot diff, so an explicit removal must
        // emit its own V3 delete tombstone here.
        Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entryId, operation: "delete") }
    }

    /// Replace model entries for an instance with fresh ones (e.g. after API fetch).
    /// Reuses existing entry UUIDs by model ID so that group memberEntryIds remain valid.
    /// Preserves user state across refreshes:
    ///   - `overrides` (user edits like displayName / maxOutputTokens) carries forward
    ///   - `isHidden` carries forward
    /// When a built-in model matches a previously custom entry, the custom entry's UUID and
    /// overrides are preserved and the entry is converted to non-custom (so the user's
    /// selected model keeps working after refresh).
    /// - Returns: [T-ios-model-refresh-visible] what this call did to the
    ///   instance's list, for the Refresh row and the outcome log line.
    @discardableResult
    func replaceEntries(for instanceId: String, models rawModels: [LLMModel], caller: String = #function) -> ModelListDiff {
        // [T-icloud-provider-sync-consistency] Deduplicate the incoming model
        // list by id BEFORE building entries. Some provider /v1/models
        // endpoints (notably the OpenAI-compatible OAuth path) can return the
        // same model id multiple times; without this guard each duplicate
        // became its own entry row (one model showing up 2-3× in the picker).
        // Keep first occurrence, preserve order.
        var seenModelIds = Set<String>()
        let models = rawModels.filter { seenModelIds.insert($0.id).inserted }
        if models.count != rawModels.count {
            logger.warning("[ModelList] replaceEntries caller=\(caller) instance=\(instanceId.prefix(8)) — provider returned \(rawModels.count - models.count) duplicate model id(s); deduped to \(models.count)")
        }
        // [T-model-entry-voice-seed-doubling] One entry per uuid. Builds since
        // 974c19cbf appended an absent voice-template seed twice per refresh
        // (see `preservedVoice` below), so a store can hold the same entry
        // 2^n times; collapsing the copies here heals it on the next refresh.
        let existing = Self.collapsingRepeatedEntries(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
        // Capture UUIDs that existed before the refresh. Any that are absent afterward
        // must be pruned from groups / agent-loop list so stale references don't linger.
        let existingEntryIds = Set(existing.map(\.id))
        let beforeIds = existing.map { $0.baseModel.id }.sorted()
        let afterIds = models.map { $0.id }.sorted()
        let beforeSet = Set(beforeIds)
        let afterSet = Set(afterIds)
        let added = afterSet.subtracting(beforeSet).sorted()
        let removed = beforeSet.subtracting(afterSet).sorted()
        let kept = beforeSet.intersection(afterSet).count
        let instanceLabel = config.instances.first(where: { $0.id == instanceId })?.label ?? "?"
        logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) before=\(beforeIds.count) after=\(afterIds.count) kept=\(kept) added=\(added.count)[\(added.prefix(10).joined(separator: ","))] removed=\(removed.count)[\(removed.prefix(10).joined(separator: ","))]")

        // Build a single lookup: baseModel.id → existing entry (prefer non-custom if both exist).
        // Read baseModel.id here so lookup keys align with API-reported ids, not overridden names.
        var existingByModelId: [String: ModelEntry] = [:]
        for entry in existing {
            if let prev = existingByModelId[entry.baseModel.id] {
                // Prefer non-custom so its UUID is reused over a custom duplicate
                if entry.isCustom && !prev.isCustom { continue }
            }
            existingByModelId[entry.baseModel.id] = entry
        }

        config.modelEntries.removeAll { $0.providerInstanceId == instanceId }

        let refreshedModelIds = Set(models.map(\.id))
        // Template-sourced voice models have authoritative modalityOverride that
        // must never be overwritten by API-inferred modality (which typically lacks
        // audio bits). Build a lookup: model.id → template's modalityOverride.
        let templateModalityById: [String: ModelModality] = {
            guard let tpl = VoiceProviderTemplate.template(forBaseURL: config.instances.first(where: { $0.id == instanceId })?.effectiveCustomBaseURL) else { return [:] }
            var dict: [String: ModelModality] = [:]
            for m in tpl.mockModels {
                if let mod = m.modalityOverride, mod.contains(.audioInput) || mod.contains(.audioOutput) {
                    dict[m.id] = mod
                }
            }
            return dict
        }()
        let newEntries = models.map { model -> ModelEntry in
            let prior = existingByModelId[model.id]
            var resolved = model.withInferredModality()
            if let templateModality = templateModalityById[model.id] {
                resolved = resolved.withModalityOverride(templateModality)
            }
            return ModelEntry(
                uuid: prior?.uuid ?? UUID().uuidString,  // [composite-key] keep random uuid, not id(=compositeKey)
                providerInstanceId: instanceId,
                model: resolved,
                overrides: prior?.overrides ?? ModelOverrides(),
                isCustom: false,
                isHidden: prior?.isHidden ?? false,
                userModifiedAt: prior?.userModifiedAt,
                // [T-model-absence-grace] Listed again ⇒ clear any absence
                // mark. A model that comes back is indistinguishable from one
                // that never left, overrides included.
                absentSince: nil
            )
        }
        config.modelEntries.append(contentsOf: newEntries)

        // [T-model-absence-grace] Catalog entries the provider did NOT list this
        // time are KEPT, marked unavailable, and only deleted once the absence
        // has outlived `modelAbsenceGracePeriod`.
        //
        // Previously they were deleted on the spot, which conflated two
        // different facts: "this response did not mention the model" and "this
        // model is gone". Relay/aggregator endpoints drop a model from
        // /v1/models transiently (upstream quota, backend rotation, a partial
        // outage) and list it again minutes later — and the deletion took the
        // user's `overrides` with it, permanently. That is the reported case:
        // `gemini-3.8-flash-high` vanished from CPA-Mini2, and a context-window
        // override "reverted" on a later refresh, which was the same deletion
        // seen from the other side.
        //
        // `isCustom` entries already had this protection (they are kept
        // unconditionally below); this extends the same courtesy to entries the
        // provider itself gave us, which is where user overrides actually live.
        //
        // The two existing guards do not cover this: `fetchModelsWithFallback`
        // only rescues an EMPTY list or an unreachable endpoint, and
        // `suspiciousShrink` needs the list to roughly halve — losing one model
        // out of twelve trips neither, and `suspiciousShrink` protects only
        // group references, never the entry.
        let now = Date()
        let absentCatalog = existing.filter { !$0.isCustom && !refreshedModelIds.contains($0.baseModel.id) }
        var keptAbsent: [ModelEntry] = []
        var expiredAbsent: [ModelEntry] = []
        for entry in absentCatalog {
            let since = entry.absentSince ?? now
            if now.timeIntervalSince(since) > Self.modelAbsenceGracePeriod {
                expiredAbsent.append(entry)
            } else {
                var kept = entry
                kept.absentSince = since   // first miss stamps the clock; later misses keep it
                keptAbsent.append(kept)
            }
        }
        config.modelEntries.append(contentsOf: keptAbsent)
        if !keptAbsent.isEmpty {
            let newlyAbsent = keptAbsent.filter { $0.absentSince == now }.count
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) kept \(keptAbsent.count) unlisted catalog entr(ies) within the \(Int(Self.modelAbsenceGracePeriod / 3600))h grace window (\(newlyAbsent) newly absent): [\(keptAbsent.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }
        if !expiredAbsent.isEmpty {
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) dropped \(expiredAbsent.count) catalog entr(ies) absent for more than the grace window: [\(expiredAbsent.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }

        // Keep custom entries whose model ID was NOT covered by the refreshed list — enrich them too
        let remainingCustom = existing.filter { $0.isCustom && !refreshedModelIds.contains($0.baseModel.id) }
        let enrichedCustom = remainingCustom.map { entry in
            ModelEntry(
                uuid: entry.uuid,
                providerInstanceId: entry.providerInstanceId,
                model: entry.baseModel.withInferredModality(),
                overrides: entry.overrides,
                isCustom: true,
                isHidden: entry.isHidden,
                userModifiedAt: entry.userModifiedAt,
                // Custom entries were never deleted for being unlisted, so they
                // carry no absence state; preserve whatever they had rather than
                // silently resetting it.
                absentSince: entry.absentSince
            )
        }
        config.modelEntries.append(contentsOf: enrichedCustom)
        if !enrichedCustom.isEmpty {
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) preserved \(enrichedCustom.count) custom entries: [\(enrichedCustom.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }

        // [T-mimo-shadow-voice] Preserve AUDIO-modality template seed entries that
        // the real /models list didn't return. Vendors like MiMo ride their ASR/TTS
        // on /v1/chat/completions and never expose those models via /v1/models, so
        // the voice seed entries (from VoiceProviderTemplate.mockModels) aren't in
        // `refreshedModelIds` — without this they'd be wiped on every refresh (the
        // dual-purpose DashScope bug), breaking the Voice Services shadow view. Keep
        // any non-custom (custom already handled above) existing entry that is (a)
        // absent from the refreshed list, (b) audio-modality, and (c) a member of
        // this instance's voice template mockModels — so we only protect genuine
        // template seeds, not stray audio entries.
        if let tpl = VoiceProviderTemplate.template(forBaseURL: config.instances.first(where: { $0.id == instanceId })?.effectiveCustomBaseURL) {
            let templateVoiceIds = Set(tpl.mockModels
                .filter { ($0.modalityOverride ?? []).contains(.audioInput) || ($0.modalityOverride ?? []).contains(.audioOutput) }
                .map { $0.id })
            // [T-model-entry-voice-seed-doubling] Skip seeds the absence-grace
            // pass above already re-added: a non-custom entry missing from the
            // list is in `keptAbsent` too, and appending it here as well put
            // two copies back on every refresh - each copy was then preserved
            // twice on the next one (2^n; 1,048,574 copies of two MiniMax
            // speech seeds and a 303 MB provider-config.json after ~20
            // refreshes, so launch blew the 19 s scene-create watchdog).
            let keptAbsentUUIDs = Set(keptAbsent.map(\.uuid))
            let preservedVoice = existing.filter { e in
                !e.isCustom
                && !refreshedModelIds.contains(e.baseModel.id)
                && templateVoiceIds.contains(e.baseModel.id)
                && !keptAbsentUUIDs.contains(e.uuid)
            }
            if !preservedVoice.isEmpty {
                config.modelEntries.append(contentsOf: preservedVoice)
                logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) preserved \(preservedVoice.count) voice-template seed entries: [\(preservedVoice.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
            }
        }

        // Prune dangling references: any entry UUID that was for this instance before the
        // refresh but is no longer present (because the provider dropped the model from its
        // list and it wasn't a custom entry) is a candidate for removal from groups and the
        // agent-loop list.
        //
        // SAFETY GUARD against API degradation (e.g. provider returns a temporarily shrunk
        // list during an outage): if the new list is less than half the size of the old one
        // AND the old list had at least 4 models, we skip the group/agent-loop prune. The
        // now-stale entries are still removed from `modelEntries` (API is authoritative for
        // what the provider exposes), so the router won't try to use them; but group and
        // agent-loop references are left dangling so the UI can surface them as
        // `staleMemberRow` and the user can decide. If the next refresh confirms the drop,
        // the references remain visible until the user clears them or the model returns.
        //
        // Why this is safe with iCloud sync:
        //   - `replaceEntries` is a local-only side effect of a device's own refresh; iCloud
        //     merge never calls into it. So the skip decision is per-device and the guard
        //     can't create cross-device reverberation.
        //   - `memberEntryIds` IS synced. When device A prunes on a healthy refresh, device B
        //     will also prune on its next healthy refresh (both APIs agree) — they converge
        //     without needing to coordinate. When device A skips-prune on a degraded refresh,
        //     it uploads unchanged memberEntryIds; device B also uploads unchanged on its own
        //     skip — no flip-flop. The merge's union-of-members semantics means a member
        //     removal only fully propagates when both devices have done a healthy refresh and
        //     pruned the same UUIDs in their own local state, which is exactly the convergent
        //     outcome we want.
        //   - We never "un-prune" a reference we already removed: skip happens before removal,
        //     not after. So a genuine local removal, once uploaded, is final.
        let survivingEntryIds = Set(config.modelEntries.map(\.id))
        let prunedEntryIds = existingEntryIds.subtracting(survivingEntryIds)
        let suspiciousShrink = existing.count >= 4 && models.count * 2 < existing.count
        if !prunedEntryIds.isEmpty {
            if suspiciousShrink {
                logger.warning("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) SUSPICIOUS SHRINK before=\(existing.count) after=\(models.count) — stale entries removed from modelEntries but group/agent-loop references PRESERVED as stale (user will see them as unavailable)")
            } else {
                var affectedGroups: [String] = []
                let groupsBeforePrune = config.modelGroups   // [T-group-order-log]
                for i in config.modelGroups.indices {
                    let before = config.modelGroups[i].memberEntryIds.count
                    config.modelGroups[i].memberEntryIds.removeAll { prunedEntryIds.contains($0) }
                    if config.modelGroups[i].memberEntryIds.count != before {
                        affectedGroups.append(config.modelGroups[i].name)
                    }
                }
                GroupOrderLog.noteAll(reason: "entry-prune", before: groupsBeforePrune, after: config.modelGroups,
                                      detail: "cause=replace-entries instance=\(instanceId.prefix(8)) caller=\(caller)")
                config.agentLoopModelEntryIds.removeAll { prunedEntryIds.contains($0) }
                logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) pruned \(prunedEntryIds.count) stale entries from groups=[\(affectedGroups.joined(separator: ","))]")
            }
        }

        save()
        // `removed` is what really left the list now; a model the provider
        // merely stopped listing stays for the grace window and is `unlisted`.
        return ModelListDiff(total: models.count, added: added.count,
                             removed: expiredAbsent.count, unlisted: keptAbsent.count)
    }
}
