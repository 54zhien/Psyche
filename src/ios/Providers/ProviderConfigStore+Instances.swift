import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Provider Instances

    var instances: [ProviderInstance] { config.instances }

    func addInstance(_ instance: ProviderInstance) {
        config.instances.append(instance)
        if instance.credentialType == .oauth {
            let builtIn: [LLMModel]
            let hasManualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil
            if instance.providerType == .openAI {
                builtIn = ModelsDevAPI.enrichModels(LLMModel.allOpenAICodexOAuth)
            } else if instance.providerType == .openRouter {
                builtIn = ModelsDevAPI.enrichModels(instance.providerType.builtInModels)
            } else {
                builtIn = ModelsDevAPI.enrichModels(instance.providerType.builtInModels)
            }
            let entries = builtIn.map { model in
                ModelEntry(providerInstanceId: instance.id, model: model)
            }
            config.modelEntries.append(contentsOf: entries)
            logger.info("[ModelList] addInstance (OAuth): instance=\(instance.label) seeded \(entries.count) built-in entries: [\(entries.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
            if hasManualToken || instance.providerType.oauthSupportsModelDiscovery {
                Task { await refreshModels(for: instance) }
            }
        } else if !VoiceProviderTemplate.mockEntries(for: instance).isEmpty {
            let mock = VoiceProviderTemplate.mockEntries(for: instance)
            config.modelEntries.append(contentsOf: mock)
            logger.info("[ModelList] addInstance (voice): instance=\(instance.label) seeded \(mock.count) mock voice entries: [\(mock.map { $0.baseModel.id }.joined(separator: ","))]")
            if instance.credentialType == .apiKey {
                Task { await refreshModels(for: instance) }
            }
        } else {
            Task { await refreshModels(for: instance) }
        }
        save()
    }

    /// Sync voice-template instances' model entries with the current template.
    func ensureVoiceTemplateModels() {
        var changed = false
        for instance in config.instances {
            guard let tpl = VoiceProviderTemplate.template(forBaseURL: instance.effectiveCustomBaseURL) else { continue }
            let templateById = Dictionary(tpl.mockModels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let templateIds = Set(templateById.keys)
            let existingIds = Set(config.modelEntries
                .filter { $0.providerInstanceId == instance.id }
                .map { $0.baseModel.id })

            let seedShapes: [ModelModality] = [.audioOutput, .audioInput]
            let voiceExistingIds = Set(config.modelEntries
                .filter { $0.providerInstanceId == instance.id }
                .filter { seedShapes.contains($0.baseModel.modalityOverride ?? []) }
                .map { $0.baseModel.id })
            let toRemove = voiceExistingIds.subtracting(templateIds)
            let toAdd = templateIds.subtracting(existingIds)
            if !toRemove.isEmpty {
                config.modelEntries.removeAll { $0.providerInstanceId == instance.id && toRemove.contains($0.baseModel.id) }
                changed = true
                logger.info("[VoiceTemplateMigrate] \(instance.label): removed stale voice entries: \(toRemove.sorted())")
            }
            if !toAdd.isEmpty {
                let newEntries = tpl.mockModels
                    .filter { toAdd.contains($0.id) }
                    .map { ModelEntry(providerInstanceId: instance.id, model: $0) }
                config.modelEntries.append(contentsOf: newEntries)
                changed = true
                logger.info("[VoiceTemplateMigrate] \(instance.label): added \(newEntries.count) new entries: \(toAdd.sorted())")
            }
            for i in config.modelEntries.indices {
                let e = config.modelEntries[i]
                guard e.providerInstanceId == instance.id,
                      let tplModel = templateById[e.baseModel.id],
                      e.baseModel.modalityOverride != tplModel.modalityOverride else { continue }
                logger.info("[VoiceTemplateMigrate] \(instance.label): healing modality for \(e.baseModel.id): \(e.baseModel.modalityOverride?.rawValue ?? -1) → \(tplModel.modalityOverride?.rawValue ?? -1)")
                config.modelEntries[i] = ModelEntry(
                    uuid: e.uuid,
                    providerInstanceId: e.providerInstanceId,
                    model: tplModel,
                    overrides: e.overrides,
                    isCustom: e.isCustom,
                    isHidden: e.isHidden,
                    userModifiedAt: e.userModifiedAt
                )
                changed = true
            }
        }
        if changed { save() }
    }

    func updateInstance(_ instance: ProviderInstance) {
        guard let idx = config.instances.firstIndex(where: { $0.id == instance.id }) else { return }
        var updated = instance
        let old = config.instances[idx]
        if old.customBaseURL != updated.customBaseURL || old.appendV1Suffix != updated.appendV1Suffix {
            updated.imageEndpointResolved = nil
        }
        config.instances[idx] = updated
        save()
    }

    /// Persist the probed image-generation endpoint for an instance under `.auto` mode.
    func setImageEndpointResolved(instanceId: String, endpoint: ImageEndpointMode) {
        guard let idx = config.instances.firstIndex(where: { $0.id == instanceId }) else { return }
        guard config.instances[idx].imageEndpointResolved != endpoint else { return }
        config.instances[idx].imageEndpointResolved = endpoint
        save()
    }

    /// Reorder provider instances.
    func reorderInstances(_ newOrder: [String]) {
        let existingById = Self.dictByIdLastWins(config.instances.map { ($0.id, $0) })
        var seen = Set<String>()
        var reordered: [ProviderInstance] = []
        for id in newOrder {
            guard !seen.contains(id), let inst = existingById[id] else { continue }
            seen.insert(id)
            reordered.append(inst)
        }
        for inst in config.instances where !seen.contains(inst.id) {
            reordered.append(inst)
        }
        config.instances = reordered
        save()
    }

    func removeInstance(_ instanceId: String) {
        let removedEntryIds = Set(config.modelEntries.filter { $0.providerInstanceId == instanceId }.map(\.id))
        let removedGroupIds = Set(config.modelGroups.filter { g in
            !g.memberEntryIds.isEmpty &&
            g.memberEntryIds.allSatisfy { removedEntryIds.contains($0) }
        }.map(\.id))
        config.instances.removeAll { $0.id == instanceId }
        config.modelEntries.removeAll { $0.providerInstanceId == instanceId }
        let nowTs = Date()
        let groupsBeforePrune = config.modelGroups   // [T-group-order-log]
        for i in config.modelGroups.indices {
            let hit = config.modelGroups[i].memberEntryIds.filter { removedEntryIds.contains($0) }
            guard !hit.isEmpty else { continue }
            config.modelGroups[i].memberEntryIds.removeAll { removedEntryIds.contains($0) }
            for e in hit {
                config.modelGroups[i].removedMembers[e] = nowTs
                config.modelGroups[i].addedMembers[e] = nil
            }
        }
        GroupOrderLog.noteAll(reason: "entry-prune", before: groupsBeforePrune, after: config.modelGroups,
                              detail: "cause=remove-instance instance=\(instanceId.prefix(8))")
        config.modelGroups.removeAll { removedGroupIds.contains($0.id) }
        config.agentLoopModelEntryIds.removeAll { removedEntryIds.contains($0) }
        Self.recordTombstone(in: &config.deletedInstances, ids: [instanceId])
        Self.recordTombstone(in: &config.deletedModelEntries, ids: Array(removedEntryIds))
        if !removedGroupIds.isEmpty {
            Self.recordTombstone(in: &config.deletedModelGroups, ids: Array(removedGroupIds))
        }
        ProviderKeychainHelper.deleteAPIKey(instanceId: instanceId)
        ProviderKeychainHelper.deleteOAuthToken(instanceId: instanceId)
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "oauth-email")
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "oauth-gcp-project")
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "manual-oauth-token")
        save()
        let entryIds = removedEntryIds
        let groupIds = removedGroupIds
        Task {
            await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: instanceId, operation: "delete")
            for eid in entryIds {
                await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: eid, operation: "delete")
            }
            for gid in groupIds {
                await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: gid, operation: "delete")
            }
        }
    }

    func instance(for id: String) -> ProviderInstance? {
        if id == SystemVoiceProvider.builtinProviderId
            || id.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
            return SystemVoiceProvider.providerInstance
        }
        return config.instances.first { $0.id == id }
    }

    func enabledInstances(for providerType: ProviderType) -> [ProviderInstance] {
        config.instances.filter { $0.providerType == providerType && $0.isEnabled }
    }

    /// Export an instance as shareable JSON (includes API key if present).
    func exportInstanceJSON(_ instanceId: String) -> String? {
        guard let instance = instance(for: instanceId) else { return nil }
        let entries = entries(for: instanceId)
        var dict: [String: Any] = [
            "providerType": instance.providerType.rawValue,
            "label": instance.label,
            "credentialType": instance.credentialType.rawValue,
            "models": entries.map { entry -> [String: Any] in
                let base = entry.baseModel
                var m: [String: Any] = [
                    "modelId": base.id,
                    "displayName": base.displayName,
                    "isHidden": entry.isHidden,
                ]
                if entry.isCustom { m["isCustom"] = true }
                if let modality = base.modalityOverride {
                    m["modalityOverride"] = modality.rawValue
                }
                if let ctx = base.contextWindow {
                    m["contextWindow"] = ctx
                }
                if let maxOut = base.maxOutputTokens {
                    m["maxOutputTokens"] = maxOut
                }
                if let reasoning = base.supportsReasoning {
                    m["supportsReasoning"] = reasoning
                }
                if let field = base.interleavedReasoningField {
                    m["interleavedReasoningField"] = field
                }
                if !entry.overrides.isEmpty {
                    var o: [String: Any] = [:]
                    if let dn = entry.overrides.displayName { o["displayName"] = dn }
                    if let mt = entry.overrides.maxOutputTokens { o["maxOutputTokens"] = mt }
                    if let mod = entry.overrides.modalityOverride { o["modalityOverride"] = mod.rawValue }
                    if let ctx = entry.overrides.contextWindow { o["contextWindow"] = ctx }
                    if let sr = entry.overrides.supportsReasoning { o["supportsReasoning"] = sr }
                    if let mtl = entry.overrides.maxThinkingLevel { o["maxThinkingLevel"] = mtl.rawValue }
                    // [T-model-custom-params] The four phase-one fields. This
                    // serializer enumerates keys BY HAND, so a new field is
                    // dropped on export unless it is added here — which is the
                    // exact bug the note above records for modalityOverride /
                    // contextWindow / supportsReasoning. Same additive contract:
                    // older builds ignore unknown keys, and the importer reads
                    // each independently.
                    if let temp = entry.overrides.temperature { o["temperature"] = temp }
                    if let tp = entry.overrides.topP { o["topP"] = tp }
                    if let ch = entry.overrides.customHeaders, !ch.isEmpty { o["customHeaders"] = ch }
                    if let eb = entry.overrides.extraBodyParams, !eb.isEmpty { o["extraBodyParams"] = eb }
                    m["overrides"] = o
                }
                return m
            },
        ]
        if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instanceId) {
            dict["apiKey"] = Data(key.utf8).base64EncodedString()
        }
        if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instanceId, account: "manual-oauth-token") {
            dict["manualOAuthToken"] = Data(manualToken.utf8).base64EncodedString()
        }
        let oauthTokenBlob: Data? = {
            switch instance.providerType {
            case .anthropic:
                return ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: ClaudeTokenStorage.self).flatMap { try? JSONEncoder().encode($0) }
            case .openAI:
                return ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: CodexTokenStorage.self).flatMap { try? JSONEncoder().encode($0) }
            case .gemini:
                return ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: GeminiTokenStorage.self).flatMap { try? JSONEncoder().encode($0) }
            case .xAI:
                return ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: XAITokenStorage.self).flatMap { try? JSONEncoder().encode($0) }
            case .kimiCode:
                return ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: KimiTokenStorage.self).flatMap { try? JSONEncoder().encode($0) }
            default:
                return nil
            }
        }()
        if let blob = oauthTokenBlob {
            dict["oauthToken"] = blob.base64EncodedString()
        }
        if instance.providerType == .gemini {
            if let email = ProviderKeychainHelper.loadOAuthString(instanceId: instanceId, account: "oauth-email") {
                dict["oauthEmail"] = Data(email.utf8).base64EncodedString()
            }
            if let project = ProviderKeychainHelper.loadOAuthString(instanceId: instanceId, account: "oauth-gcp-project") {
                dict["oauthGcpProject"] = Data(project.utf8).base64EncodedString()
            }
        }
        if let url = instance.customBaseURL {
            dict["customBaseURL"] = url
        }
        if !instance.appendV1Suffix {
            dict["appendV1Suffix"] = false
        }
        if let ua = instance.effectiveCustomUserAgent {
            dict["customUserAgent"] = ua
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    /// Import a provider from exported JSON.
    @discardableResult
    func importInstanceJSON(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providerTypeRaw = dict["providerType"] as? String,
              let providerType = ProviderType(rawValue: providerTypeRaw),
              let label = dict["label"] as? String else {
            return nil
        }

        let credentialType: ProviderCredential
        if let raw = dict["credentialType"] as? String, let ct = ProviderCredential(rawValue: raw) {
            credentialType = ct
        } else {
            credentialType = .apiKey
        }

        let existingLabels = Set(config.instances.map(\.label))
        var resolvedLabel = label
        if existingLabels.contains(resolvedLabel) {
            var suffix = 2
            while existingLabels.contains("\(label) (\(suffix))") { suffix += 1 }
            resolvedLabel = "\(label) (\(suffix))"
        }

        let customBaseURL = dict["customBaseURL"] as? String
        let appendV1 = dict["appendV1Suffix"] as? Bool ?? true
        let customUserAgent = dict["customUserAgent"] as? String
        let instance = ProviderInstance(
            label: resolvedLabel,
            providerType: providerType,
            credentialType: credentialType,
            customBaseURL: customBaseURL,
            appendV1Suffix: appendV1,
            customUserAgent: customUserAgent
        )


        if let keyValue = dict["apiKey"] as? String, !keyValue.isEmpty {
            let apiKey: String
            if let decoded = Data(base64Encoded: keyValue), let str = String(data: decoded, encoding: .utf8) {
                apiKey = str
            } else {
                apiKey = keyValue
            }
            ProviderKeychainHelper.saveAPIKey(apiKey, instanceId: instance.id)
        }

        if let tokenValue = dict["manualOAuthToken"] as? String, !tokenValue.isEmpty {
            let token: String
            if let decoded = Data(base64Encoded: tokenValue), let str = String(data: decoded, encoding: .utf8) {
                token = str
            } else {
                token = tokenValue
            }
            ProviderKeychainHelper.saveOAuthString(token, instanceId: instance.id, account: "manual-oauth-token")
        }

        if let oauthB64 = dict["oauthToken"] as? String, !oauthB64.isEmpty,
           let blob = Data(base64Encoded: oauthB64) {
            switch providerType {
            case .anthropic:
                if let t = (try? JSONDecoder().decode(ClaudeTokenStorage.self, from: blob))
                    ?? Self.decodeClaudeTokenFromRawOAuth(blob) {
                    ProviderKeychainHelper.saveOAuthToken(t, instanceId: instance.id)
                }
            case .openAI:
                if let t = (try? JSONDecoder().decode(CodexTokenStorage.self, from: blob))
                    ?? Self.decodeCodexTokenFromRawOAuth(blob) {
                    ProviderKeychainHelper.saveOAuthToken(t, instanceId: instance.id)
                }
            case .gemini:
                if let t = (try? JSONDecoder().decode(GeminiTokenStorage.self, from: blob))
                    ?? Self.decodeGeminiTokenFromRawOAuth(blob) {
                    ProviderKeychainHelper.saveOAuthToken(t, instanceId: instance.id)
                }
            case .xAI:
                if let t = (try? JSONDecoder().decode(XAITokenStorage.self, from: blob))
                    ?? Self.decodeXAITokenFromRawOAuth(blob) {
                    ProviderKeychainHelper.saveOAuthToken(t, instanceId: instance.id)
                }
            case .kimiCode:
                if let t = try? JSONDecoder().decode(KimiTokenStorage.self, from: blob) {
                    ProviderKeychainHelper.saveOAuthToken(t, instanceId: instance.id)
                }
            default:
                break
            }
        }
        if providerType == .gemini {
            if let b64 = dict["oauthEmail"] as? String, let d = Data(base64Encoded: b64),
               let email = String(data: d, encoding: .utf8) {
                ProviderKeychainHelper.saveOAuthString(email, instanceId: instance.id, account: "oauth-email")
            }
            if let b64 = dict["oauthGcpProject"] as? String, let d = Data(base64Encoded: b64),
               let project = String(data: d, encoding: .utf8) {
                ProviderKeychainHelper.saveOAuthString(project, instanceId: instance.id, account: "oauth-gcp-project")
            }
        }

        config.instances.append(instance)
        save()

        if let models = dict["models"] as? [[String: Any]] {
            for m in models {
                guard let modelId = m["modelId"] as? String else { continue }
                let displayName = m["displayName"] as? String ?? modelDisplayName(from: modelId)
                let isCustom = m["isCustom"] as? Bool ?? false
                let isHidden = m["isHidden"] as? Bool ?? false
                let modalityOverride = (m["modalityOverride"] as? Int).map { ModelModality(rawValue: $0) }
                let contextWindow = m["contextWindow"] as? Int
                let maxOutputTokens = m["maxOutputTokens"] as? Int
                let supportsReasoning = m["supportsReasoning"] as? Bool
                let interleavedReasoningField = m["interleavedReasoningField"] as? String
                var model = LLMModel(
                    id: modelId, displayName: displayName, provider: providerType.displayName,
                    modalityOverride: modalityOverride,
                    contextWindow: contextWindow,
                    maxOutputTokens: maxOutputTokens,
                    supportsReasoning: supportsReasoning,
                    interleavedReasoningField: interleavedReasoningField
                )
                if modalityOverride == nil && contextWindow == nil && maxOutputTokens == nil && supportsReasoning == nil {
                    model = model.withInferredModality()
                }
                if model.modalityOverride == nil {
                    model = LLMModel(id: model.id, displayName: model.displayName,
                                     provider: model.provider,
                                     modalityOverride: [.textInput, .textOutput],
                                     contextWindow: model.contextWindow,
                                     maxOutputTokens: model.maxOutputTokens,
                                     supportsReasoning: model.supportsReasoning,
                                     interleavedReasoningField: model.interleavedReasoningField)
                }
                var overrides = ModelOverrides()
                if let o = m["overrides"] as? [String: Any] {
                    overrides.displayName = o["displayName"] as? String
                    overrides.maxOutputTokens = o["maxOutputTokens"] as? Int
                    overrides.modalityOverride = (o["modalityOverride"] as? Int).map { ModelModality(rawValue: $0) }
                    overrides.contextWindow = o["contextWindow"] as? Int
                    overrides.supportsReasoning = o["supportsReasoning"] as? Bool
                    overrides.maxThinkingLevel = (o["maxThinkingLevel"] as? String)
                        .flatMap { ThinkingLevel(rawValue: $0.lowercased()) }
                    overrides.temperature = o["temperature"] as? Double
                    overrides.topP = o["topP"] as? Double
                    overrides.customHeaders = o["customHeaders"] as? [String: String]
                    overrides.extraBodyParams = o["extraBodyParams"] as? [String: String]
                }
                let entry = ModelEntry(
                    providerInstanceId: instance.id,
                    model: model,
                    overrides: overrides,
                    isCustom: isCustom,
                    isHidden: isHidden
                )
                addEntry(entry)
            }
        }

        let importedModelCount = config.modelEntries.filter { $0.providerInstanceId == instance.id }.count
        logger.info("Imported provider '\(resolvedLabel)' (\(providerType.rawValue)) with \(importedModelCount) models")
        if importedModelCount == 0 {
            Task { await refreshModels(for: instance) }
        }
        return resolvedLabel
    }
}
