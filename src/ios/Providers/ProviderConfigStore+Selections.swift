import Foundation

extension ModelEntry {
    var sessionSource: SessionModelSource {
        .directEntry(modelEntryId: uuid, compositeKey: id)
    }
}

extension ProviderConfigStore {
    var chatEntries: [ModelEntry] {
        instances.filter { $0.isEnabled && $0.hasAnyCredential }.flatMap { instance in
            visibleEntries(for: instance.id).filter { entry in
                let modes = entry.model.modalityOverride ?? entry.model.capabilities.supportedModalities
                return modes.isSuperset(of: .textOnly)
            }
        }
    }

    func availableEntry(_ id: String?) -> ModelEntry? {
        guard let id, let entry = entry(for: id), !entry.isHidden,
              let instance = instance(for: entry.providerInstanceId),
              instance.isEnabled, instance.hasAnyCredential else { return nil }
        return entry
    }

    var defaultPrimaryEntry: ModelEntry? { availableEntry(defaultPrimaryEntryId) }
    var defaultSubEntry: ModelEntry? { availableEntry(defaultSubEntryId) }

    func clearSelections(for removed: Set<String>) {
        if let id = config.defaultPrimaryEntryId, removed.contains(id) { config.defaultPrimaryEntryId = nil }
        if let id = config.defaultSubEntryId, removed.contains(id) { config.defaultSubEntryId = nil }
        if let id = config.visionEntryId, removed.contains(id) { config.visionEntryId = nil }
        let voice = VoiceSelectionStore.shared
        if let id = voice.inputEntryId, removed.contains(id) { voice.inputEntryId = nil }
        if let id = voice.outputEntryId, removed.contains(id) { voice.outputEntryId = nil }
        SubAgentStore.shared.clearModelEntries(removed)
    }

    // MARK: - Agent Loop Models

    var agentLoopModelEntryIds: [String] {
        get { config.agentLoopModelEntryIds }
        set {
            config.agentLoopModelEntryIds = newValue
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
    var visionEntryId: String? {
        get { config.visionEntryId }
        set {
            config.visionEntryId = newValue
            VisionModelResolver.refreshConfiguredMirror()
            save()
        }
    }

    var resolvedAgentLoopEntries: [ModelEntry] {
        var seen = Set<String>()
        var result: [ModelEntry] = []
        // Individual entries first
        for id in config.agentLoopModelEntryIds {
            guard !seen.contains(id), let entry = entry(for: id) else { continue }
            seen.insert(id)
            result.append(entry)
        }
        return result
    }

    // MARK: - Defaults

    var defaultPrimaryEntryId: String? {
        get { config.defaultPrimaryEntryId }
        set {
            config.defaultPrimaryEntryId = newValue
            save()
        }
    }

    var defaultSubEntryId: String? {
        get { config.defaultSubEntryId }
        set {
            config.defaultSubEntryId = newValue
            save()
        }
    }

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
