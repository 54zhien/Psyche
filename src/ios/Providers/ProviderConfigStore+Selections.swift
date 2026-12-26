import Foundation

enum ChatModelIssue: Error, Equatable {
    case noProvider, noSelection, unavailable, disabled, missingCredential

    var message: String {
        switch self {
        case .noProvider: return AppLocalized("No provider configured")
        case .noSelection: return AppLocalized("No model selected")
        case .unavailable: return AppLocalized("Selected model unavailable")
        case .disabled: return AppLocalized("Provider is disabled")
        case .missingCredential: return AppLocalized("Provider credentials unavailable")
        }
    }
}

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
        guard let id else { return nil }
        return try? checkedEntry(entry(for: id)).get()
    }

    func checkedEntry(_ entry: ModelEntry?) -> Result<ModelEntry, ChatModelIssue> {
        guard let entry, !entry.isHidden, !entry.isUnavailableFromProvider,
              let instance = instance(for: entry.providerInstanceId) else { return .failure(.unavailable) }
        guard instance.isEnabled else { return .failure(.disabled) }
        guard instance.hasAnyCredential else { return .failure(.missingCredential) }
        return .success(entry)
    }

    /// Session overrides are provider-specific. An unresolved selection must
    /// remain visible to the caller until the user chooses a model.
    func chatModel(sessionId: String?, botModelId: String?) -> Result<ModelEntry, ChatModelIssue> {
        if let sessionId, let binding = binding(for: sessionId), binding.inheritsPrimary != true {
            return checkedEntry(entry(for: binding.primarySource.preferredReference))
        }
        if let id = botModelId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            if let exact = entry(for: id) { return checkedEntry(exact) }
            // A wire name does not identify a provider. Legacy references are
            // normalized during restore when the package supplies that identity.
            return .failure(.unavailable)
        }
        if let id = defaultPrimaryEntryId { return checkedEntry(entry(for: id)) }
        if instances.isEmpty { return .failure(.noProvider) }
        return .failure(.noSelection)
    }

    /// Upgrade only legacy values that match the defaults *before* a Bot edit.
    /// An explicit per-chat selection always wins, even if equal to a default.
    func markInheritedSelections(sessionIds: [String], oldModelId: String?, oldLevel: ThinkingLevel?) {
        let oldEntry = try? chatModel(sessionId: nil, botModelId: oldModelId).get()
        var updated = config
        var changed = false
        for id in sessionIds {
            if let binding = binding(for: id), binding.inheritsPrimary == nil,
               let oldEntry, entry(for: binding.primarySource.preferredReference)?.id == oldEntry.id {
                updated.sessionBindings[id]?.inheritsPrimary = true
                changed = true
            }
            if let settings = inferenceConfig(for: id), settings.inheritsThinkingLevel == nil,
               settings.thinkingLevel == oldLevel {
                updated.sessionInferenceConfigs[id]?.inheritsThinkingLevel = true
                changed = true
            }
        }
        if changed {
            config = updated
            save()
        }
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
