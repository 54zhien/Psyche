import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Model Groups

    var modelGroups: [ModelGroup] { config.modelGroups }

    func addGroup(_ group: ModelGroup) {
        config.modelGroups.append(group)
        save()
    }

    /// - Parameter orderReason: [T-group-order-log] why the caller is writing
    ///   the group, used ONLY for the `[GroupOrder]` log line when the member
    ///   order or membership differs from what is stored (`user-drag`,
    ///   `user-add`, `user-delete`, `config-tool`, `debug-rpc`; `group-update`
    ///   for a caller that only meant to change a setting - a reorder logged
    ///   under that reason means it wrote back a stale copy of the members).
    func updateGroup(_ group: ModelGroup, orderReason: String = "group-update",
                     file: String = #fileID, line: Int = #line) {
        guard let idx = config.modelGroups.firstIndex(where: { $0.id == group.id }) else { return }
        GroupOrderLog.note(reason: orderReason, groupId: group.id, name: group.name,
                           before: config.modelGroups[idx].memberEntryIds, after: group.memberEntryIds,
                           warnOnReorder: orderReason == "group-update",
                           detail: "via=\(file):\(line)")
        // [T-icloud-provider-sync-consistency] Stamp per-member add/remove
        // timestamps by diffing the prior member list against the new one, so
        // the inbound union-merge on other devices can arbitrate concurrent
        // edits. A member newly present → addedMembers[m]=now (and clear any
        // stale removed tombstone). A member newly absent → removedMembers[m]=now
        // (and clear its added entry). Carries forward existing timestamps for
        // unchanged members.
        let prior = config.modelGroups[idx]
        var stamped = group
        let now = Date()
        let priorSet = Set(prior.memberEntryIds)
        let newSet = Set(group.memberEntryIds)
        var added = prior.addedMembers
        var removed = prior.removedMembers
        // Carry forward caller-supplied maps if it set any (UI usually doesn't).
        for (k, v) in group.addedMembers { added[k] = v }
        for (k, v) in group.removedMembers { removed[k] = v }
        for m in newSet where !priorSet.contains(m) {   // newly added
            added[m] = now
            removed[m] = nil
        }
        for m in priorSet where !newSet.contains(m) {   // newly removed
            removed[m] = now
            added[m] = nil
        }
        // Prune maps to relevant ids (present → added only; absent → removed only).
        stamped.addedMembers = added.filter { newSet.contains($0.key) }
        stamped.removedMembers = removed.filter { !newSet.contains($0.key) }
        config.modelGroups[idx] = stamped
        save()
    }

    /// Reorder model groups. This order drives the display order in the
    /// Model Groups list and SessionModelPicker. Unknown ids are dropped,
    /// and any groups missing from newOrder are appended in their existing
    /// relative order to keep state consistent.
    func reorderGroups(_ newOrder: [String]) {
        let existingById = Self.dictByIdLastWins(config.modelGroups.map { ($0.id, $0) })
        var seen = Set<String>()
        var reordered: [ModelGroup] = []
        for id in newOrder {
            guard !seen.contains(id), let group = existingById[id] else { continue }
            seen.insert(id)
            reordered.append(group)
        }
        for group in config.modelGroups where !seen.contains(group.id) {
            reordered.append(group)
        }
        config.modelGroups = reordered
        save()
    }

    func removeGroup(_ groupId: String) {
        config.modelGroups.removeAll { $0.id == groupId }
        if config.defaultPrimaryGroupId == groupId { config.defaultPrimaryGroupId = nil }
        if config.defaultSubGroupId == groupId { config.defaultSubGroupId = nil }
        // [T-ios-vision-group #182] Clear the vision pointer too, so deleting the
        // group turns the feature off cleanly instead of leaving a dangling id
        // that would keep `read_image` exposed to a non-vision model with no
        // describer behind it. (The resolver also guards, but the tool-exposure
        // gate reads the pointer directly.)
        if config.visionGroupId == groupId { config.visionGroupId = nil }
        // [T-sub-agents-v1] Mirrors the pointer cleanups above.
        SubAgentStore.shared.clearModelGroup(groupId)
        config.agentLoopGroupIds.removeAll { $0 == groupId }
        Self.recordTombstone(in: &config.deletedModelGroups, ids: [groupId])
        save()
        // [T-icloud-provider-sync-consistency] Explicit V3 delete tombstone —
        // emitV3MarkDirty no longer diff-infers group deletions.
        Task { await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: groupId, operation: "delete") }
    }

    func group(for id: String) -> ModelGroup? {
        config.modelGroups.first { $0.id == id }
    }

    // MARK: - Agent Loop Models

    var agentLoopModelEntryIds: [String] {
        get { config.agentLoopModelEntryIds }
        set {
            config.agentLoopModelEntryIds = newValue
            save()
        }
    }

    var agentLoopGroupIds: [String] {
        get { config.agentLoopGroupIds }
        set {
            config.agentLoopGroupIds = newValue
            save()
        }
    }

    func addAgentLoopEntry(_ entryId: String) {
        guard !config.agentLoopModelEntryIds.contains(entryId) else { return }
        config.agentLoopModelEntryIds.append(entryId)
        save()
    }

    func removeAgentLoopEntry(_ entryId: String) {
        config.agentLoopModelEntryIds.removeAll { $0 == entryId }
        save()
    }

    func addAgentLoopGroup(_ groupId: String) {
        guard !config.agentLoopGroupIds.contains(groupId) else { return }
        config.agentLoopGroupIds.append(groupId)
        save()
    }

    func removeAgentLoopGroup(_ groupId: String) {
        config.agentLoopGroupIds.removeAll { $0 == groupId }
        save()
    }

    // MARK: - Voice group selectors (ASR / TTS)
    //
    // Parallel to Default Primary/Sub: each points at a ModelGroup whose
    // audio-capable members serve voice. Local-only (per-device), not synced.

    var voiceInputGroupId: String? {
        get { config.voiceInputGroupId }
        set { config.voiceInputGroupId = newValue; save() }
    }

    var voiceOutputGroupId: String? {
        get { config.voiceOutputGroupId }
        set { config.voiceOutputGroupId = newValue; save() }
    }

    // MARK: - Vision group selector (image understanding fallback)
    //
    // [T-ios-vision-group #182] Same shape as the voice selectors: a pointer at
    // an ordinary ModelGroup whose image-capable members describe images for a
    // main model that can't see them. Local-only (per-device), not synced.

    var visionGroupId: String? {
        get { config.visionGroupId }
        set { config.visionGroupId = newValue; save() }
    }

    /// Ensure a default Voice INPUT group exists and is bound when the user hasn't
    /// configured one. Called on first entry into voice-input mode. Creates a
    /// "Voice Input" fallback group with the two built-in System ASR models —
    /// Online (cloud, accurate) first, then Offline (on-device, private) — and
    /// binds it. No-op if a group is already set. Members are the System sentinel
    /// composite ids, which resolve via SystemVoiceCatalog (never stored/synced).
    @discardableResult
    func ensureDefaultVoiceInputGroup() -> String? {
        if let gid = config.voiceInputGroupId, group(for: gid) != nil { return gid }
        let sentinel = SystemVoiceProvider.builtinProviderId
        let group = ModelGroup(
            name: AppLocalized("Voice Input", comment: "Default voice input group name"),
            memberEntryIds: ["\(sentinel)/system-asr-online", "\(sentinel)/system-asr-offline"])
        config.modelGroups.append(group)
        config.voiceInputGroupId = group.id
        save()
        logger.info("[Voice] auto-created default Voice Input group \(group.id.prefix(8)) [System ASR online+offline]")
        return group.id
    }

    /// Ensure a default Voice OUTPUT group exists and is bound when the user hasn't
    /// configured one. Creates a "Voice Output" group with "System Voice (Auto)" —
    /// which picks the best installed voice for each reply's language automatically
    /// (a Chinese sentence reads in a Chinese voice, English in an English one). The
    /// user can add/replace with specific voices later. No-op if already set.
    @discardableResult
    func ensureDefaultVoiceOutputGroup() -> String? {
        if let gid = config.voiceOutputGroupId, group(for: gid) != nil { return gid }
        let sentinel = SystemVoiceProvider.builtinProviderId
        let group = ModelGroup(
            name: AppLocalized("Voice Output", comment: "Default voice output group name"),
            memberEntryIds: ["\(sentinel)/system-tts"])
        config.modelGroups.append(group)
        config.voiceOutputGroupId = group.id
        save()
        logger.info("[Voice] auto-created default Voice Output group \(group.id.prefix(8)) [System Voice (Auto)]")
        return group.id
    }

    /// All unique model entries available in agent loop: individual entries + entries from groups.
    var resolvedAgentLoopEntries: [ModelEntry] {
        var seen = Set<String>()
        var result: [ModelEntry] = []
        // Individual entries first
        for id in config.agentLoopModelEntryIds {
            guard !seen.contains(id), let entry = entry(for: id) else { continue }
            seen.insert(id)
            result.append(entry)
        }
        // Then entries from groups
        for groupId in config.agentLoopGroupIds {
            guard let group = group(for: groupId) else { continue }
            for entryId in group.memberEntryIds {
                guard !seen.contains(entryId), let entry = entry(for: entryId) else { continue }
                seen.insert(entryId)
                result.append(entry)
            }
        }
        return result
    }

    // MARK: - Defaults

    var defaultPrimaryGroupId: String? {
        get { config.defaultPrimaryGroupId }
        set {
            config.defaultPrimaryGroupId = newValue
            save()
        }
    }

    var defaultSubGroupId: String? {
        get { config.defaultSubGroupId }
        set {
            config.defaultSubGroupId = newValue
            save()
        }
    }

    // MARK: - Sub Agents  [T-sub-agents-v1]

    // [T-subagent-own-store] The sub agent roster API moved to
    // `SubAgentStore.shared` — see that type's header. Call sites use the
    // store directly; nothing proxies through here, so the lossy v3 mirror
    // can never touch the roster again.

    // MARK: - Session Bindings

    func binding(for sessionId: String) -> SessionModelBinding? {
        config.sessionBindings[sessionId]
    }

    func setBinding(_ binding: SessionModelBinding, for sessionId: String) {
        config.sessionBindings[sessionId] = binding
        save()
    }

    func removeBinding(for sessionId: String) {
        config.sessionBindings.removeValue(forKey: sessionId)
        save()
    }

    // MARK: - Session Inference Config

    func inferenceConfig(for sessionId: String) -> SessionInferenceConfig? {
        config.sessionInferenceConfigs[sessionId]
    }

    func setInferenceConfig(_ cfg: SessionInferenceConfig, for sessionId: String) {
        config.sessionInferenceConfigs[sessionId] = cfg
        save()
    }

    func removeInferenceConfig(for sessionId: String) {
        config.sessionInferenceConfigs.removeValue(forKey: sessionId)
        save()
    }
}
