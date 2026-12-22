import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Model Entries

    // MARK: - Entry access (stable sort)
    var modelEntries: [ModelEntry] {
        sortedEntries(config.modelEntries)
    }

    /// All entries for one instance (hidden included), newest/most capable first.
    func entries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
    }

    /// Entries a picker should show for one instance, newest/most capable first.
    func visibleEntries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId && !$0.isHidden })
    }

    /// Release-rank sort that ranks each entry ONCE (decorate-sort-undecorate), which is what every
    /// list-shaped caller should use instead of `sorted(by: releaseRankOrder)`.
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

    /// The shared comparator.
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

    /// Shared sort used by the flat-list getter.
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
        if entryId == SystemVoiceProvider.builtinProviderId
            || entryId.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
            return SystemVoiceCatalog.entry(forCompositeId: entryId)
        }
        let index = currentEntryIndex()
        let entries = config.modelEntries
        if let i = index.byId[entryId] { return entries[i] }
        if let i = index.byUuid[entryId] { return entries[i] }
        if let mapped = legacyUuidToCompositeKey[entryId], let i = index.byId[mapped] { return entries[i] }
        if let i = index.byColonKey[entryId] { return entries[i] }
        return nil
    }

    /// Normalize an entry reference in any historical form (composite key, legacy random uuid, legacy ":"
    /// composite) to the entry's CURRENT id (the composite key).
    func normalizeEntryRef(_ ref: String) -> String {
        entry(for: ref)?.id ?? ref
    }

    /// Add a model entry, deduplicating by providerInstanceId + baseModel.id across all entries.
    @discardableResult
    func addEntry(_ entry: ModelEntry) -> Bool {
        guard !config.modelEntries.contains(where: {
            $0.providerInstanceId == entry.providerInstanceId && $0.baseModel.id == entry.baseModel.id
        }) else { return false }
        let inferredModel = entry.baseModel.withInferredModality()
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
        var stamped = entry
        stamped.userModifiedAt = Date()
        config.modelEntries[idx] = stamped
        save()
    }

    func removeEntry(_ entryId: String) {
        config.modelEntries.removeAll { $0.id == entryId }
        let now = Date()
        let groupsBeforePrune = config.modelGroups   // [T-group-order-log]
        for i in config.modelGroups.indices where config.modelGroups[i].memberEntryIds.contains(entryId) {
            config.modelGroups[i].memberEntryIds.removeAll { $0 == entryId }
            config.modelGroups[i].removedMembers[entryId] = now
            config.modelGroups[i].addedMembers[entryId] = nil
        }
        GroupOrderLog.noteAll(reason: "entry-prune", before: groupsBeforePrune, after: config.modelGroups,
                              detail: "cause=remove-entry entry=\(GroupOrderDiff.shortId(entryId))")
        config.agentLoopModelEntryIds.removeAll { $0 == entryId }
        Self.recordTombstone(in: &config.deletedModelEntries, ids: [entryId])
        save()
        Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entryId, operation: "delete") }
    }

    /// Replace model entries for an instance with fresh ones (e.g. after API fetch).
    @discardableResult
    func replaceEntries(for instanceId: String, models rawModels: [LLMModel], caller: String = #function) -> ModelListDiff {
        var seenModelIds = Set<String>()
        let models = rawModels.filter { seenModelIds.insert($0.id).inserted }
        if models.count != rawModels.count {
            logger.warning("[ModelList] replaceEntries caller=\(caller) instance=\(instanceId.prefix(8)) — provider returned \(rawModels.count - models.count) duplicate model id(s); deduped to \(models.count)")
        }
        let existing = Self.collapsingRepeatedEntries(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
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

        var existingByModelId: [String: ModelEntry] = [:]
        for entry in existing {
            if let prev = existingByModelId[entry.baseModel.id] {
                if entry.isCustom && !prev.isCustom { continue }
            }
            existingByModelId[entry.baseModel.id] = entry
        }

        config.modelEntries.removeAll { $0.providerInstanceId == instanceId }

        let refreshedModelIds = Set(models.map(\.id))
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
                uuid: prior?.uuid ?? UUID().uuidString,
                providerInstanceId: instanceId,
                model: resolved,
                overrides: prior?.overrides ?? ModelOverrides(),
                isCustom: false,
                isHidden: prior?.isHidden ?? false,
                userModifiedAt: prior?.userModifiedAt,
                absentSince: nil
            )
        }
        config.modelEntries.append(contentsOf: newEntries)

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
                kept.absentSince = since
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
                absentSince: entry.absentSince
            )
        }
        config.modelEntries.append(contentsOf: enrichedCustom)
        if !enrichedCustom.isEmpty {
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) preserved \(enrichedCustom.count) custom entries: [\(enrichedCustom.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }

        if let tpl = VoiceProviderTemplate.template(forBaseURL: config.instances.first(where: { $0.id == instanceId })?.effectiveCustomBaseURL) {
            let templateVoiceIds = Set(tpl.mockModels
                .filter { ($0.modalityOverride ?? []).contains(.audioInput) || ($0.modalityOverride ?? []).contains(.audioOutput) }
                .map { $0.id })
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
        return ModelListDiff(total: models.count, added: added.count,
                             removed: expiredAbsent.count, unlisted: keptAbsent.count)
    }
}
