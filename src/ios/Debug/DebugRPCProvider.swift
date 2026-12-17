#if DEBUG
import Foundation
import UIKit

// MARK: - Provider Methods

@MainActor
enum DebugRPCProvider {

    static func types() -> [String: Any] {
        let allTypes = ProviderType.allCases.map { type -> [String: Any] in
            let supportedCreds: [String]
            switch type {
            case .openAI, .anthropic: supportedCreds = ["apiKey", "oauth"]
            case .gemini, .antigravity: supportedCreds = ["oauth"]
            case .openRouter: supportedCreds = ["apiKey", "oauth"]
            case .openAIResponses: supportedCreds = ["apiKey"]
            case .xAI: supportedCreds = ["apiKey", "oauth"]
            case .kimiCode: supportedCreds = ["oauth"]
            // [T-copilot-provider] OAuth only — there is no API-key form.
            case .githubCopilot: supportedCreds = ["oauth"]
            case .unsupported: supportedCreds = []
            }
            let customBaseSupported: Bool
            switch type {
            case .openAI, .openRouter, .openAIResponses, .gemini, .xAI, .kimiCode: customBaseSupported = true
            // Copilot's host is fixed; a custom base would just break the
            // header/endpoint contract the integration depends on.
            case .anthropic, .antigravity, .githubCopilot, .unsupported: customBaseSupported = false
            }
            return [
                "id": type.rawValue,
                "displayName": type.displayName,
                "supportedCredentials": supportedCreds,
                "customBaseURLSupported": customBaseSupported,
                "appendV1SuffixConfigurable": customBaseSupported,
                "defaultModality": type.defaultModality.rawValue,
                "builtInModelIds": type.builtInModels.map(\.id),
            ]
        }
        return ["types": allTypes]
    }

    static func instancesList(includeDisabled: Bool) -> [String: Any] {
        let store = ProviderConfigStore.shared
        let all = store.instances
        let filtered = includeDisabled ? all : all.filter(\.isEnabled)
        let dicts = filtered.map { instanceDict($0, store: store) }
        return ["count": dicts.count, "instances": dicts]
    }

    static func instancesCreate(params: [String: Any]) throws -> [String: Any] {
        let providerTypeRaw = try require(params["providerType"] as? String, "providerType")
        guard let providerType = ProviderType(rawValue: providerTypeRaw) else {
            throw DebugRPCErr(-32602, "Unknown providerType: \(providerTypeRaw)")
        }
        let label = try require(params["label"] as? String, "label")
        let credentialRaw = (params["credentialType"] as? String) ?? "apiKey"
        guard let credentialType = ProviderCredential(rawValue: credentialRaw) else {
            throw DebugRPCErr(-32602, "Unknown credentialType: \(credentialRaw)")
        }
        let apiKey = params["apiKey"] as? String
        let oauthToken = params["oauthToken"] as? String
        let customBaseURL = params["customBaseURL"] as? String
        let appendV1Suffix = (params["appendV1Suffix"] as? Bool) ?? true
        let isEnabled = (params["isEnabled"] as? Bool) ?? true
        let seedBuiltInModels = (params["seedBuiltInModels"] as? Bool) ?? true

        let instance = ProviderInstance(
            label: label,
            providerType: providerType,
            credentialType: credentialType,
            isEnabled: isEnabled,
            customBaseURL: customBaseURL,
            appendV1Suffix: appendV1Suffix
        )

        // [T-empty-key-compat-endpoints] Keyless is a valid configuration for
        // a third-party OpenAI/Anthropic-compatible endpoint with a custom
        // base URL (ollama, LM Studio, an internal gateway) — the same
        // `allowsEmptyAPIKey` predicate the rest of the app already trusts
        // (hasAnyCredential, model refresh, AddProviderView). This RPC used
        // to hard-refuse any empty key, which blocked agents from creating
        // exactly the instances the UI happily creates.
        if credentialType == .apiKey, (apiKey ?? "").isEmpty, !instance.allowsEmptyAPIKey {
            throw DebugRPCErr(-32602, "apiKey is required when credentialType=apiKey "
                + "(keyless is allowed only for OpenAI/Anthropic-compatible instances "
                + "with a custom base URL)")
        }

        // Persist credential before adding instance — if Keychain write fails we
        // abort. Never write an empty string: hasAnyCredential treats empty as
        // absent, and an empty Keychain entry is how the AddProviderView keyless
        // flow avoids phantom credentials too.
        if credentialType == .apiKey, let key = apiKey, !key.isEmpty {
            ProviderKeychainHelper.saveAPIKey(key, instanceId: instance.id)
        }
        if let token = oauthToken, !token.isEmpty {
            ProviderKeychainHelper.saveOAuthString(token, instanceId: instance.id, account: "manual-oauth-token")
        }

        let store = ProviderConfigStore.shared
        store.addInstance(instance)

        // `addInstance` triggers an async model fetch for apiKey instances and
        // pre-populates built-ins for OAuth ones. The `seedBuiltInModels=false`
        // hint here is best-effort: if the caller wants a clean slate, they can
        // still drop the auto-fetched entries via `provider.models.delete`.
        _ = seedBuiltInModels

        return ["instance": instanceDict(instance, store: store)]
    }

    static func instancesUpdate(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["instanceId"] as? String, "instanceId")
        let store = ProviderConfigStore.shared
        guard var instance = store.instance(for: id) else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(id)")
        }
        if let label = params["label"] as? String { instance.label = label }
        if params.keys.contains("customBaseURL") {
            instance.customBaseURL = params["customBaseURL"] as? String
        }
        if let v1 = params["appendV1Suffix"] as? Bool { instance.appendV1Suffix = v1 }
        if let enabled = params["isEnabled"] as? Bool { instance.isEnabled = enabled }
        if let modeRaw = params["imageEndpointMode"] as? String,
           let mode = ImageEndpointMode(rawValue: modeRaw) {
            instance.imageEndpointMode = mode
            // User-forced mode supersedes any cached probe result.
            if mode != .auto { instance.imageEndpointResolved = nil }
        }
        if params.keys.contains("imageEndpointResolved") {
            // Allow tests to manually clear the cache (pass null).
            if let resolvedRaw = params["imageEndpointResolved"] as? String {
                instance.imageEndpointResolved = ImageEndpointMode(rawValue: resolvedRaw)
            } else {
                instance.imageEndpointResolved = nil
            }
        }
        store.updateInstance(instance)
        if let key = params["apiKey"] as? String {
            if key.isEmpty {
                ProviderKeychainHelper.deleteAPIKey(instanceId: instance.id)
            } else {
                ProviderKeychainHelper.saveAPIKey(key, instanceId: instance.id)
            }
        }
        if let token = params["oauthToken"] as? String {
            if token.isEmpty {
                ProviderKeychainHelper.deleteOAuthString(instanceId: instance.id, account: "manual-oauth-token")
            } else {
                ProviderKeychainHelper.saveOAuthString(token, instanceId: instance.id, account: "manual-oauth-token")
            }
        }
        // Reload after possible side-effect of updateInstance (it can clear imageEndpointResolved).
        let refreshed = store.instance(for: id) ?? instance
        return ["instance": instanceDict(refreshed, store: store)]
    }

    static func instancesDelete(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["instanceId"] as? String, "instanceId")
        let confirm = (params["confirm"] as? Bool) ?? false
        guard confirm else { throw DebugRPCErr(-32602, "confirm=true required to delete an instance") }
        let store = ProviderConfigStore.shared
        guard store.instance(for: id) != nil else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(id)")
        }
        let entriesBefore = store.entries(for: id).count
        let bindingsBefore = store.config.sessionBindings.values.filter { binding in
            switch binding.primarySource {
            case .directEntry(let entryId, _):
                return store.entry(for: entryId)?.providerInstanceId == id
            case .group: return false
            }
        }.count
        ProviderKeychainHelper.deleteAPIKey(instanceId: id)
        ProviderKeychainHelper.deleteOAuthString(instanceId: id, account: "manual-oauth-token")
        store.removeInstance(id)
        return [
            "instanceId": id,
            "deletedModelEntries": entriesBefore,
            "affectedSessionBindings": bindingsBefore,
        ]
    }

    static func modelsList(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["instanceId"] as? String, "instanceId")
        let includeHidden = (params["includeHidden"] as? Bool) ?? false
        let store = ProviderConfigStore.shared
        guard store.instance(for: id) != nil else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(id)")
        }
        let raw = store.entries(for: id)
        let entries = includeHidden ? raw : raw.filter { !$0.isHidden }
        return [
            "instanceId": id,
            "count": entries.count,
            "entries": entries.map(entryDict),
        ]
    }

    static func modelsAdd(params: [String: Any]) throws -> [String: Any] {
        let instanceId = try require(params["instanceId"] as? String, "instanceId")
        let modelId = try require(params["modelId"] as? String, "modelId")
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: instanceId) else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(instanceId)")
        }
        let displayName = (params["displayName"] as? String) ?? prettifyModelId(modelId)
        var modality: ModelModality = instance.providerType.defaultModality
        if let yes = params["supportsImageInput"] as? Bool {
            if yes { modality.insert(.imageInput) } else { modality.remove(.imageInput) }
        }
        if let yes = params["supportsAudioInput"] as? Bool {
            if yes { modality.insert(.audioInput) } else { modality.remove(.audioInput) }
        }
        if let yes = params["supportsVideoInput"] as? Bool {
            if yes { modality.insert(.videoInput) } else { modality.remove(.videoInput) }
        }
        if let yes = params["supportsPDFInput"] as? Bool {
            if yes { modality.insert(.pdfInput) } else { modality.remove(.pdfInput) }
        }
        if let yes = params["supportsImageOutput"] as? Bool {
            if yes { modality.insert(.imageOutput) } else { modality.remove(.imageOutput) }
        }

        let model = LLMModel(
            id: modelId,
            displayName: displayName,
            provider: instance.providerType.displayName,
            modalityOverride: modality,
            contextWindow: params["contextWindow"] as? Int,
            maxOutputTokens: params["maxOutputTokens"] as? Int,
            supportsReasoning: params["supportsReasoning"] as? Bool
        )
        let entry = ModelEntry(
            providerInstanceId: instanceId,
            model: model,
            isCustom: true
        )
        guard store.addEntry(entry) else {
            throw DebugRPCErr(-32602, "Model with id \(modelId) already exists for this instance")
        }
        guard let saved = store.entry(for: entry.id) else {
            throw DebugRPCErr(-32000, "Failed to retrieve newly added entry")
        }
        return entryDict(saved)
    }

    static func modelsUpdate(params: [String: Any]) throws -> [String: Any] {
        let entryId = try require(params["entryId"] as? String, "entryId")
        let store = ProviderConfigStore.shared
        guard var entry = store.entry(for: entryId) else {
            throw DebugRPCErr(-32602, "Unknown entryId: \(entryId)")
        }
        if params.keys.contains("displayName") {
            entry.overrides.displayName = params["displayName"] as? String
        }
        if params.keys.contains("maxOutputTokens") {
            entry.overrides.maxOutputTokens = params["maxOutputTokens"] as? Int
        }
        if let hidden = params["isHidden"] as? Bool {
            entry.isHidden = hidden
        }
        if params.keys.contains("supportsReasoning") {
            entry.overrides.supportsReasoning = params["supportsReasoning"] as? Bool
        }
        if let newModelId = params["modelId"] as? String {
            guard entry.isCustom else {
                throw DebugRPCErr(-32602, "built-in model ID is immutable")
            }
            // Rebuild baseModel with new id (baseModel is a let; entry.baseModel is a let too,
            // so we replace the entry whole-cloth via removeEntry + addEntry to keep IDs stable
            // we'd need to drop the entry — but the user asked to rename. Instead, mark it hidden
            // and add a new one. For simplicity, refuse the rename in the RPC for now.
            throw DebugRPCErr(-32000, "Renaming custom model IDs is not supported via RPC; delete + add instead.")
        }
        store.updateEntry(entry)
        guard let saved = store.entry(for: entryId) else {
            throw DebugRPCErr(-32000, "Update succeeded but entry vanished")
        }
        return entryDict(saved)
    }

    static func modelsDelete(params: [String: Any]) throws -> [String: Any] {
        let entryId = try require(params["entryId"] as? String, "entryId")
        let confirm = (params["confirm"] as? Bool) ?? false
        guard confirm else { throw DebugRPCErr(-32602, "confirm=true required") }
        let store = ProviderConfigStore.shared
        guard let entry = store.entry(for: entryId) else {
            throw DebugRPCErr(-32602, "Unknown entryId: \(entryId)")
        }
        guard entry.isCustom else {
            throw DebugRPCErr(-32602, "built-in entries cannot be deleted; set isHidden=true instead")
        }
        let bindingsBefore = store.config.sessionBindings.values.filter { binding in
            switch binding.primarySource {
            case .directEntry(let id, _): return id == entryId
            case .group(_, let resolved): return resolved == entryId
            }
        }.count
        store.removeEntry(entryId)
        return [
            "entryId": entryId,
            "deleted": true,
            "affectedSessionBindings": bindingsBefore,
        ]
    }

    /// Override the modality flags on an existing entry's baseModel. Useful when the
    /// upstream catalog mis-classified a model (e.g. gpt-image-2 reported as
    /// vision-input only when it's actually an image-output endpoint).
    /// Pass any subset of the boolean flags; omitted flags retain their current value.
    static func modelsSetModality(params: [String: Any]) throws -> [String: Any] {
        let entryId = try require(params["entryId"] as? String, "entryId")
        let store = ProviderConfigStore.shared
        guard let entry = store.entry(for: entryId) else {
            throw DebugRPCErr(-32602, "Unknown entryId: \(entryId)")
        }
        var modality = entry.baseModel.modalityOverride ?? entry.baseModel.capabilities.supportedModalities
        func apply(_ key: String, _ flag: ModelModality) {
            if let val = params[key] as? Bool {
                if val { modality.insert(flag) } else { modality.remove(flag) }
            }
        }
        apply("textInput", .textInput)
        apply("textOutput", .textOutput)
        apply("imageInput", .imageInput)
        apply("imageOutput", .imageOutput)
        apply("audioInput", .audioInput)
        apply("audioOutput", .audioOutput)
        apply("videoInput", .videoInput)
        apply("videoOutput", .videoOutput)
        apply("pdfInput", .pdfInput)
        // Rebuild baseModel with the new modalityOverride; ModelEntry.baseModel is `let`,
        // so we use replaceEntries with a fresh model list for this instance.
        let newModel = LLMModel(
            id: entry.baseModel.id,
            displayName: entry.baseModel.displayName,
            provider: entry.baseModel.provider,
            modalityOverride: modality,
            contextWindow: entry.baseModel.contextWindow,
            maxOutputTokens: entry.baseModel.maxOutputTokens,
            supportsReasoning: entry.baseModel.supportsReasoning,
            interleavedReasoningField: entry.baseModel.interleavedReasoningField
        )
        // Build the full instance entry list, swapping just this one.
        let instanceId = entry.providerInstanceId
        let allEntries = store.entries(for: instanceId)
        let newModels: [LLMModel] = allEntries.map { e in
            e.id == entryId ? newModel : e.baseModel
        }
        store.replaceEntries(for: instanceId, models: newModels, caller: "rpc.setModality")
        guard let saved = store.entry(for: entryId) else {
            throw DebugRPCErr(-32000, "Modality update succeeded but entry vanished")
        }
        return entryDict(saved)
    }

    static func modelsSetAgentLoop(params: [String: Any]) throws -> [String: Any] {
        let entryId = try require(params["entryId"] as? String, "entryId")
        let inLoop = try require(params["inLoop"] as? Bool, "inLoop")
        let store = ProviderConfigStore.shared
        guard store.entry(for: entryId) != nil else {
            throw DebugRPCErr(-32602, "Unknown entryId: \(entryId)")
        }
        if inLoop {
            store.addAgentLoopEntry(entryId)
        } else {
            store.removeAgentLoopEntry(entryId)
        }
        return [
            "entryId": entryId,
            "inLoop": store.config.agentLoopModelEntryIds.contains(entryId),
        ]
    }

    // MARK: - Group methods

    static func groupsList(params: [String: Any]) -> [String: Any] {
        let store = ProviderConfigStore.shared
        let includeMembers = (params["includeMembers"] as? Bool) ?? true
        let groups = store.modelGroups.map { groupDict($0, store: store, includeMembers: includeMembers) }
        return [
            "defaultGroupId": store.config.defaultPrimaryGroupId ?? NSNull(),
            "count": groups.count,
            "groups": groups,
        ]
    }

    static func groupsCreate(params: [String: Any]) throws -> [String: Any] {
        let name = try require(params["name"] as? String, "name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DebugRPCErr(-32602, "name must be non-empty") }
        let store = ProviderConfigStore.shared
        let memberIds = (params["memberEntryIds"] as? [String]) ?? []
        let validMembers = memberIds.filter { store.entry(for: $0) != nil }
        let strategy = parseRoutingStrategy(params["strategy"]) ?? .fallback
        let fallbackStrategy = parseFallbackStrategy(params["fallbackStrategy"]) ?? .limited
        let thinking = parseThinkingLevel(params["defaultThinkingLevel"])
        let ctxLimit = params["contextLimitTokens"] as? Int
        let group = ModelGroup(
            name: name,
            memberEntryIds: validMembers,
            strategy: strategy,
            fallbackStrategy: fallbackStrategy,
            defaultThinkingLevel: thinking,
            contextLimitTokens: ctxLimit
        )
        store.addGroup(group)
        return ["group": groupDict(group, store: store, includeMembers: true)]
    }

    static func groupsUpdate(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["groupId"] as? String, "groupId")
        let store = ProviderConfigStore.shared
        guard var group = store.group(for: id) else {
            throw DebugRPCErr(-32602, "Unknown groupId: \(id)")
        }
        if let name = params["name"] as? String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw DebugRPCErr(-32602, "name must be non-empty") }
            group.name = trimmed
        }
        if let memberIds = params["memberEntryIds"] as? [String] {
            group.memberEntryIds = memberIds.filter { store.entry(for: $0) != nil }
        }
        if let s = parseRoutingStrategy(params["strategy"]) { group.strategy = s }
        if let fs = parseFallbackStrategy(params["fallbackStrategy"]) { group.fallbackStrategy = fs }
        if params.keys.contains("defaultThinkingLevel") {
            group.defaultThinkingLevel = parseThinkingLevel(params["defaultThinkingLevel"])
        }
        if params.keys.contains("contextLimitTokens") {
            group.contextLimitTokens = params["contextLimitTokens"] as? Int
        }
        store.updateGroup(group, orderReason: "debug-rpc")
        return ["group": groupDict(group, store: store, includeMembers: true)]
    }

    static func groupsDelete(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["groupId"] as? String, "groupId")
        let confirm = (params["confirm"] as? Bool) ?? false
        guard confirm else { throw DebugRPCErr(-32602, "confirm=true required") }
        let store = ProviderConfigStore.shared
        guard store.group(for: id) != nil else {
            throw DebugRPCErr(-32602, "Unknown groupId: \(id)")
        }
        let wasDefault = store.config.defaultPrimaryGroupId == id
        let affected = store.config.sessionBindings.values.filter { binding in
            if case .group(let gid, _) = binding.primarySource { return gid == id }
            return false
        }.count
        store.removeGroup(id)
        return [
            "groupId": id,
            "deleted": true,
            "wasDefault": wasDefault,
            "affectedSessionBindings": affected,
        ]
    }

    static func groupsSetDefault(params: [String: Any]) throws -> [String: Any] {
        let store = ProviderConfigStore.shared
        guard params.keys.contains("groupId") else {
            throw DebugRPCErr(-32602, "Missing required param: groupId (pass null to clear)")
        }
        if let id = params["groupId"] as? String {
            guard store.group(for: id) != nil else {
                throw DebugRPCErr(-32602, "Unknown groupId: \(id)")
            }
            store.defaultPrimaryGroupId = id
        } else {
            // Explicit null → clear
            store.defaultPrimaryGroupId = nil
        }
        return ["defaultGroupId": store.defaultPrimaryGroupId ?? NSNull()]
    }

    static func groupsSetAgentLoop(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["groupId"] as? String, "groupId")
        let inLoop = try require(params["inLoop"] as? Bool, "inLoop")
        let store = ProviderConfigStore.shared
        guard store.group(for: id) != nil else {
            throw DebugRPCErr(-32602, "Unknown groupId: \(id)")
        }
        if inLoop {
            store.addAgentLoopGroup(id)
        } else {
            store.removeAgentLoopGroup(id)
        }
        return [
            "groupId": id,
            "inLoop": store.config.agentLoopGroupIds.contains(id),
        ]
    }

    private static func groupDict(_ group: ModelGroup, store: ProviderConfigStore, includeMembers: Bool) -> [String: Any] {
        var dict: [String: Any] = [
            "id": group.id,
            "name": group.name,
            "strategy": group.strategy.rawValue,
            "fallbackStrategy": group.fallbackStrategy.rawValue,
            "memberEntryIds": group.memberEntryIds,
            "isDefault": store.config.defaultPrimaryGroupId == group.id,
            "inAgentLoop": store.config.agentLoopGroupIds.contains(group.id),
            "defaultThinkingLevel": group.defaultThinkingLevel?.rawValue ?? NSNull(),
            "contextLimitTokens": group.contextLimitTokens ?? NSNull(),
        ]
        if includeMembers {
            let members: [[String: Any]] = group.memberEntryIds.compactMap { eid in
                guard let entry = store.entry(for: eid) else { return nil }
                let inst = store.instance(for: entry.providerInstanceId)
                return [
                    "entryId": entry.id,
                    "modelId": entry.model.id,
                    "displayName": entry.model.displayName,
                    "providerLabel": inst?.label ?? "",
                ]
            }
            dict["members"] = members
        }
        return dict
    }

    private static func parseRoutingStrategy(_ raw: Any?) -> RoutingStrategy? {
        guard let s = raw as? String else { return nil }
        return RoutingStrategy(rawValue: s)
    }
    private static func parseFallbackStrategy(_ raw: Any?) -> FallbackStrategy? {
        guard let s = raw as? String else { return nil }
        return FallbackStrategy(rawValue: s)
    }
    private static func parseThinkingLevel(_ raw: Any?) -> ThinkingLevel? {
        guard let s = raw as? String else { return nil }
        return ThinkingLevel(rawValue: s)
    }

    static func modelsRefresh(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["instanceId"] as? String, "instanceId")
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: id) else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(id)")
        }
        let beforeIds = Set(store.entries(for: id).map(\.baseModel.id))
        let start = Date()
        let outcome = await store.refreshModels(for: instance, caller: "refreshModels(rpc)")
        let afterEntries = store.entries(for: id)
        let afterIds = Set(afterEntries.map(\.baseModel.id))
        return [
            "instanceId": id,
            // [T-ios-model-refresh-visible] Same outcome the Refresh row shows.
            "source": outcome.source.rawValue,
            "vendorError": outcome.vendorError ?? NSNull(),
            "listed": outcome.diff.total,
            "removed": outcome.diff.removed,
            "unlisted": outcome.diff.unlisted,
            "added": afterIds.subtracting(beforeIds).count,
            "updated": afterIds.intersection(beforeIds).count,
            "disappeared": beforeIds.subtracting(afterIds).count,
            "total": afterEntries.count,
            "durationMs": Int(Date().timeIntervalSince(start) * 1000),
        ]
    }

    // MARK: - Export / Import (T147)

    /// Export a provider instance + its model entries + stored credential as
    /// a portable JSON document. Mirrors the `Share` button in
    /// ProviderInstanceDetailView. Wraps the underlying JSON under a
    /// versioned envelope so importers can probe schema explicitly.
    /// API key is base64-wrapped — same shape as the in-app export, NOT a
    /// security boundary (5321 RPC is a trusted local debug surface).
    static func exportInstance(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["instanceId"] as? String, "instanceId")
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: id) else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(id)")
        }
        guard let raw = store.exportInstanceJSON(id) else {
            throw DebugRPCErr(-32000, "Export failed for instance \(id)")
        }
        guard let data = raw.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DebugRPCErr(-32000, "Export produced invalid JSON")
        }
        return [
            "version": 1,
            "exportedAt": iso8601(Date()),
            "platform": "ios",
            "instanceId": id,
            "instanceLabel": instance.label,
            "config": payload,
        ]
    }

    /// Import a provider instance from a JSON document produced by
    /// `provider.export` or the in-app Share button. Accepts either the
    /// versioned envelope `{version,config:{...}}` or the raw legacy config
    /// JSON for cross-platform compatibility — Android exports under the
    /// envelope, in-app share emits raw config; the importer is the same.
    static func importInstance(params: [String: Any]) throws -> [String: Any] {
        let raw = try require(params["configJson"] as? String, "configJson")
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DebugRPCErr(-32602, "Invalid configJson — not a JSON object")
        }
        let configString: String
        if let inner = parsed["config"] as? [String: Any] {
            guard let innerData = try? JSONSerialization.data(withJSONObject: inner),
                  let innerStr = String(data: innerData, encoding: .utf8) else {
                throw DebugRPCErr(-32602, "Invalid configJson — config field is not serializable")
            }
            configString = innerStr
        } else {
            configString = raw
        }
        let store = ProviderConfigStore.shared
        guard let resolvedLabel = store.importInstanceJSON(configString) else {
            throw DebugRPCErr(-32000, "Import failed — invalid or unsupported configJson")
        }
        // The repository auto-renames on label conflict; find by label match
        // after the import completes (the most recently added wins).
        guard let newInstance = store.instances.last(where: { $0.label == resolvedLabel }) else {
            throw DebugRPCErr(-32000, "Import succeeded but instance lookup failed for label \(resolvedLabel)")
        }
        return [
            "instanceId": newInstance.id,
            "instanceLabel": newInstance.label,
            "modelEntryCount": store.entries(for: newInstance.id).count,
            "success": true,
        ]
    }

    // MARK: - Helpers

    private static func instanceDict(_ instance: ProviderInstance, store: ProviderConfigStore) -> [String: Any] {
        var dict: [String: Any] = [
            "id": instance.id,
            "label": instance.label,
            "providerType": instance.providerType.rawValue,
            "credentialType": instance.credentialType.rawValue,
            "isEnabled": instance.isEnabled,
            "appendV1Suffix": instance.appendV1Suffix,
            "createdAt": iso8601(instance.createdAt),
            "modelEntryCount": store.entries(for: instance.id).count,
        ]
        dict["customBaseURL"] = instance.customBaseURL ?? NSNull()
        // [T-empty-key-compat-endpoints] `hasCredential` answers the question a
        // caller actually asks: "is this instance usable?" That is
        // hasAnyCredential — the same predicate every picker, router and chat
        // path gates on — and it is true for a keyless compatible endpoint. The
        // old raw Keychain probe reported false for a fully working keyless
        // instance, sending agents chasing a credential the server never
        // wanted. `hasStoredKey` keeps the raw probe for callers that really
        // do need to know whether a secret is stored (e.g. before an export).
        dict["hasCredential"] = instance.hasAnyCredential
        dict["hasStoredKey"] = {
            if instance.credentialType == .apiKey {
                return ProviderKeychainHelper.loadAPIKey(instanceId: instance.id)?.isEmpty == false
            } else {
                return ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token")?.isEmpty == false
            }
        }() as Bool
        if instance.supportsImageEndpointSetting {
            dict["imageEndpointMode"] = instance.imageEndpointMode.rawValue
            if let resolved = instance.imageEndpointResolved {
                dict["imageEndpointResolved"] = resolved.rawValue
            }
        }
        return dict
    }

    fileprivate static func entryDict(_ entry: ModelEntry) -> [String: Any] {
        let model = entry.model
        return [
            "id": entry.id,
            "modelId": model.id,
            "displayName": model.displayName,
            "baseModelDisplayName": entry.baseModel.displayName,
            "isCustom": entry.isCustom,
            "isHidden": entry.isHidden,
            "supportsReasoning": model.supportsReasoning ?? NSNull(),
            "contextWindow": model.contextWindow ?? NSNull(),
            "maxOutputTokens": model.maxOutputTokens ?? NSNull(),
            "overrides": [
                "displayName": (entry.overrides.displayName as Any?) ?? NSNull(),
                "maxOutputTokens": (entry.overrides.maxOutputTokens as Any?) ?? NSNull(),
            ] as [String: Any],
            "userModifiedAt": entry.userModifiedAt.map(iso8601) ?? NSNull(),
        ]
    }

    private static func prettifyModelId(_ id: String) -> String {
        id
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }

    // MARK: - Thinking rules (Phase 2 §3 verification surface)
    //
    // [T-thinking-rules-phase2] These call the SAME ProviderConfigStore API the UI calls
    // (saveThinkingRule / deleteThinkingRule / thinkingRules), so a rule created here goes
    // through the real persistence path, the real cache refresh, and the real resolver.
    // They exist because `debug.tap` cannot activate controls inside the sheet-hosted Form
    // the editor lives in, which left the end-to-end path unverifiable on device. This is
    // NOT a bypass of the application layer — writing the SQLite file directly would have
    // been that, and was rejected (the new table lives in the WAL, so a file-level write
    // would split the DB and risk the user's real provider config).
    //
    // DEBUG-only, like every other method in this file.

    static func thinkingRulesList(params: [String: Any]) async throws -> [String: Any] {
        let instanceId = try require(params["instanceId"] as? String, "instanceId")
        let rules = await ProviderConfigStore.shared.thinkingRules(for: instanceId)
        let builtIns = ThinkingRuleResolver.builtInRulesForDisplay(instanceId: instanceId)
        return [
            "instanceId": instanceId,
            "custom": rules.map(describeRule),
            "builtIn": builtIns.map(describeRule),
        ]
    }

    /// Create or update ONE user rule. `wireFormat` accepts the same encoded shape the
    /// persistence layer stores, so this exercises the real coder too.
    static func thinkingRulesAdd(params: [String: Any]) async throws -> [String: Any] {
        let instanceId = try require(params["instanceId"] as? String, "instanceId")
        let label = try require(params["label"] as? String, "label")
        let fmtObj = try require(params["wireFormat"] as? [String: Any], "wireFormat")
        guard let fmt = ThinkingWireFormat.fromPersistedJSON(fmtObj) else {
            throw DebugRPCErr(-32602, "Unrecognized wireFormat: \(fmtObj)")
        }
        let scope: ThinkingRule.Scope = {
            if let pattern = params["pattern"] as? String, !pattern.isEmpty {
                return .modelPattern(pattern)
            }
            return .allModels
        }()
        let rule = ThinkingRule(
            kind: .custom, scope: scope, wireFormat: fmt,
            label: label, id: params["id"] as? String
        )
        let order = (params["sortOrder"] as? Int) ?? 0
        let ok = await ProviderConfigStore.shared.saveThinkingRule(rule, instanceId: instanceId, sortOrder: order)
        return ["ok": ok, "id": rule.id, "instanceId": instanceId]
    }

    static func thinkingRulesDelete(params: [String: Any]) async throws -> [String: Any] {
        let instanceId = try require(params["instanceId"] as? String, "instanceId")
        let id = try require(params["id"] as? String, "id")
        let ok = await ProviderConfigStore.shared.deleteThinkingRule(id: id, instanceId: instanceId)
        return ["ok": ok, "id": id]
    }

    /// Resolve a (model, level) pair through the REAL resolver, including whatever user
    /// rules are currently stored, and return both the emitted body and the trace. This is
    /// what makes "did my rule actually take effect" answerable without sending a request.
    static func thinkingRulesResolve(params: [String: Any]) async throws -> [String: Any] {
        let instanceId = try require(params["instanceId"] as? String, "instanceId")
        let modelId = try require(params["modelId"] as? String, "modelId")
        let levelRaw = (params["level"] as? String) ?? "high"
        let level = ThinkingLevel(rawValue: levelRaw) ?? .high
        // ProviderConfigStore is @MainActor — reading it off the main actor traps at
        // runtime and takes the app down with it. Hop once and carry out plain values.
        // [T-thinking-vision-diag] `authoritative` added to the carried-out values. Without
        // it this RPC could not reproduce the off-tier guard at all — it always resolved
        // with the flag defaulted to false, so the one path that took three rounds to get
        // right was the one path this diagnostic could not show.
        let resolved: (base: String, supportsReasoning: Bool?, effortValues: [String]?,
                       noEffortTiers: Bool, authoritative: Bool)? =
            await MainActor.run {
                let store = ProviderConfigStore.shared
                guard let instance = store.instance(for: instanceId) else { return nil }
                let entry = store.entries(for: instanceId).first { $0.baseModel.id == modelId }
                return (instance.effectiveCustomBaseURL?.lowercased() ?? "",
                        entry?.model.supportsReasoning,
                        entry?.model.reasoningEffortValues,
                        entry?.model.declaresNoEffortTiers ?? false,
                        entry?.model.effortDeclarationIsAuthoritative ?? false)
            }
        guard let resolved else {
            throw DebugRPCErr(-32602, "Unknown instanceId: \(instanceId)")
        }
        let base = resolved.base

        var body: [String: Any] = [:]
        let ctx = ThinkingResolveContext(
            modelId: modelId,
            supportsReasoning: resolved.supportsReasoning ?? true,
            declaredEffortValues: resolved.effortValues,
            declaresNoEffortTiers: resolved.noEffortTiers,
            effortDeclarationIsAuthoritative: resolved.authoritative,
            isXAI: base.contains("api.x.ai") || base.contains("//x.ai"),
            level: level,
            maxTokens: (params["maxTokens"] as? Int) ?? 8192,
            isOpenRouter: base.contains("openrouter.ai"),
            usesUnifiedReasoningEffort: base.contains("volces") || base.contains("ark.") || base.contains("api.venice.ai"),
            isMistral: base.contains("mistral.ai"),
            offEffort: params["offEffort"] as? String,
            // Read through the same cache the request path reads.
            userRules: ThinkingRuleCache.shared.rules(for: instanceId)
        )
        let trace = ThinkingRuleResolver.apply(to: &body, ctx: ctx)
        return [
            "modelId": modelId,
            "level": level.rawValue,
            "body": body,
            "trace": [
                "rule": trace.matchedRuleLabel,
                "kind": "\(trace.matchedRuleKind)",
                "source": trace.formatSource,
                "emittedKeys": trace.emittedKeys.sorted(),
                // [T-thinking-vision-diag] Which gates intervened, and on what class of
                // evidence. An empty array is a positive answer, not missing data: it
                // means nothing overrode the matched rule.
                "gates": trace.gateEvents.map {
                    ["id": $0.id, "evidence": $0.evidence.rawValue, "verdict": $0.verdict]
                },
            ] as [String: Any],
            // [T-thinking-vision-diag] The inputs the decision turned on, echoed back so a
            // surprising verdict can be explained from one call instead of cross-checking
            // the catalog by hand.
            "inputs": [
                "supportsReasoning": resolved.supportsReasoning as Any,
                "declaredEffortValues": resolved.effortValues as Any,
                "declaresNoEffortTiers": resolved.noEffortTiers,
                "effortDeclarationIsAuthoritative": resolved.authoritative,
                "offEffort": (params["offEffort"] as? String) as Any,
                "endpoint": [
                    "isOpenRouter": base.contains("openrouter.ai"),
                    "usesUnifiedReasoningEffort": base.contains("volces") || base.contains("ark.") || base.contains("api.venice.ai"),
                    "isMistral": base.contains("mistral.ai"),
                    "isXAI": base.contains("api.x.ai") || base.contains("//x.ai"),
                ] as [String: Any],
                "userRuleCount": ThinkingRuleCache.shared.rules(for: instanceId).count,
            ] as [String: Any],
        ]
    }

    private static func describeRule(_ r: ThinkingRule) -> [String: Any] {
        [
            "id": r.id,
            "label": r.label,
            "kind": "\(r.kind)",
            "scope": r.scope.persistedKind,
            "pattern": (r.scope.persistedPattern as Any?) ?? NSNull(),
            "wireFormat": r.wireFormat?.persistedJSON as Any? ?? NSNull(),
            "editable": r.isEditable,
        ]
    }
}


#endif
