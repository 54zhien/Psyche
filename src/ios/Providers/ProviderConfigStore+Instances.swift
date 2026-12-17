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
            // OAuth instances: pre-populate with static built-in list, enriched with models.dev data.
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
            // [T-provider-oauth-model-discovery] Reconcile the seed against the
            // vendor's live catalog (GH#265).
            //
            // The seed above is this BUILD's idea of the provider's models, so
            // it goes stale the moment the vendor ships anything new — a user
            // who authenticated xAI saw a list with no grok-4.6 and had to find
            // Settings → provider → Models → Refresh to fix it. Nothing was
            // broken; the refresh simply was never triggered at the one moment
            // it obviously should be.
            //
            // This used to fire only for a manual OAuth token or OpenRouter.
            // The condition is now "can this provider discover models at all",
            // which is the question actually being asked — so xAI, Kimi Code,
            // Antigravity, Anthropic and Gemini OAuth are covered too, and a
            // provider added later inherits the behaviour by answering
            // `oauthSupportsModelDiscovery` rather than by someone remembering
            // to edit this line.
            //
            // Safe by construction, and deliberately fire-and-forget:
            //   * the credential already exists — OAuth completes and writes
            //     its token BEFORE the instance is saved (AddProviderView's
            //     startOAuth → saveOAuthInstance share `pendingInstanceId`), and
            //     a manual token is written just above its `addInstance` call;
            //   * it cannot leave the provider unusable — the seed is already
            //     committed, and `fetchModelsWithFallback` degrades
            //     API → models.dev → built-in, so a failure lands back on what
            //     is on screen;
            //   * it does not block the UI — the sheet dismisses immediately and
            //     the list updates when the fetch lands.
            if hasManualToken || instance.providerType.oauthSupportsModelDiscovery {
                Task { await refreshModels(for: instance) }
            }
        } else if !VoiceProviderTemplate.mockEntries(for: instance).isEmpty {
            let mock = VoiceProviderTemplate.mockEntries(for: instance)
            config.modelEntries.append(contentsOf: mock)
            logger.info("[ModelList] addInstance (voice): instance=\(instance.label) seeded \(mock.count) mock voice entries: [\(mock.map { $0.baseModel.id }.joined(separator: ","))]")
            // Dual-purpose providers (MiMo, DashScope) also serve text models
            // via /v1/models. Fetch them now; replaceEntries preserves the
            // voice seeds above (T-mimo-shadow-voice guard).
            if instance.credentialType == .apiKey {
                Task { await refreshModels(for: instance) }
            }
        } else {
            Task { await refreshModels(for: instance) }
        }
        save()
    }

    /// Sync voice-template instances' model entries with the current template.
    /// Adds new entries introduced in template updates and removes stale ones
    /// that no longer exist in the template (e.g. the old generic "seed-tts-2.0"
    /// Doubao entry replaced by per-speaker entries in 502a0854).
    func ensureVoiceTemplateModels() {
        var changed = false
        for instance in config.instances {
            guard let tpl = VoiceProviderTemplate.template(forBaseURL: instance.effectiveCustomBaseURL) else { continue }
            let templateById = Dictionary(tpl.mockModels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let templateIds = Set(templateById.keys)
            let existingIds = Set(config.modelEntries
                .filter { $0.providerInstanceId == instance.id }
                .map { $0.baseModel.id })

            // Only remove stale VOICE-TEMPLATE SEEDS not in the current template
            // (seeds a previous template version added, e.g. Doubao's retired
            // seed-tts-2.0). Never remove API-fetched models — dual-purpose
            // vendors serve both template voice seeds and API models (from
            // /v1/models) on one host, and the API models must survive launch.
            //
            // This guard distinguishes "template seed" from "API model" by
            // modality SHAPE. Two prior attempts widened the shape too far:
            //   - 9485394c scoped removal to "has .audioInput OR .audioOutput",
            //     assuming API models never carry an audio modality. False for
            //     MiMo, whose /v1/models returns audio-capable models.
            //   - [T-mimo-launch-model-count-shrink] tightened to "audio AND NOT
            //     .textInput", which spared API TTS ([.textInput,.audioOutput])
            //     and chat-with-audio (has .textInput) — but NOT a future
            //     API-fetched dedicated ASR model, which is [.audioInput,
            //     .textOutput] (no .textInput) and would still be wrongly wiped
            //     every launch once a vendor exposes one via /v1/models.
            //
            // Robust discriminator [T-voice-seed-shape-exact]: every template
            // mockModel seed is authored as EXACTLY ONE modality flag —
            // .audioOutput alone (TTS voices) or .audioInput alone (ASR). No
            // API-derived model is ever a single audio flag: OpenAIModelsAPI /
            // inferDedicatedVoiceModality always attach the paired text side
            // (TTS → [.textInput,.audioOutput], ASR → [.audioInput,.textOutput],
            // chat → text ∪ …), i.e. ≥2 flags. So only remove entries whose
            // modality is EXACTLY .audioOutput or EXACTLY .audioInput — this
            // still cleans up any retired single-flag template seed while
            // sparing every API model regardless of its ASR/TTS/omni shape.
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
            // Heal corrupted modality: auto-refresh can overwrite template
            // entries with text-only modality from /v1/models. Restore the
            // template's authoritative modalityOverride for any entry whose
            // baseModel modality diverged.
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
        // If the user changed the base URL or v1 suffix, the previously probed image
        // endpoint may no longer be valid (different upstream). Drop the cached
        // resolution so the next image-gen request re-probes.
        var updated = instance
        let old = config.instances[idx]
        if old.customBaseURL != updated.customBaseURL || old.appendV1Suffix != updated.appendV1Suffix {
            updated.imageEndpointResolved = nil
        }
        config.instances[idx] = updated
        save()
    }

    /// Persist the probed image-generation endpoint for an instance under `.auto` mode.
    /// Called by `ModelUseOffloadBridge` after a successful image-gen call so subsequent
    /// requests skip the probe and go straight to the working endpoint.
    func setImageEndpointResolved(instanceId: String, endpoint: ImageEndpointMode) {
        guard let idx = config.instances.firstIndex(where: { $0.id == instanceId }) else { return }
        guard config.instances[idx].imageEndpointResolved != endpoint else { return }
        config.instances[idx].imageEndpointResolved = endpoint
        save()
    }

    /// Reorder provider instances. This order drives the display order in
    /// SessionModelPicker and ProviderInstancesView. Unknown ids are dropped,
    /// and any instances missing from newOrder are appended in their existing
    /// relative order to keep state consistent.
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
        // Collect entry UUIDs to remove from groups before deleting entries
        let removedEntryIds = Set(config.modelEntries.filter { $0.providerInstanceId == instanceId }.map(\.id))
        // Capture groups that go empty as a side effect of this removal so we
        // can tombstone them too — otherwise the other device's snapshot of
        // those groups would resurrect them post-merge with no members.
        let removedGroupIds = Set(config.modelGroups.filter { g in
            // group will be empty after removing the entries we're about to drop
            !g.memberEntryIds.isEmpty &&
            g.memberEntryIds.allSatisfy { removedEntryIds.contains($0) }
        }.map(\.id))
        config.instances.removeAll { $0.id == instanceId }
        // Remove associated model entries
        config.modelEntries.removeAll { $0.providerInstanceId == instanceId }
        // Remove from groups — stamp member-removal tombstones so the removal
        // survives the inbound union-merge on peers.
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
        // [T-icloud-provider-sync-consistency] Remove ONLY the groups that
        // became empty as a direct result of THIS instance removal (computed
        // above as removedGroupIds). The old code removed EVERY empty group —
        // which also deleted a user's intentionally-empty group (newly created,
        // or temporarily cleared) and propagated that deletion via tombstone.
        config.modelGroups.removeAll { removedGroupIds.contains($0.id) }
        // Remove from agent loop list
        config.agentLoopModelEntryIds.removeAll { removedEntryIds.contains($0) }
        // Stamp tombstones so iCloud sync can propagate the delete instead
        // of resurrecting these ids from the peer's snapshot.
        Self.recordTombstone(in: &config.deletedInstances, ids: [instanceId])
        Self.recordTombstone(in: &config.deletedModelEntries, ids: Array(removedEntryIds))
        if !removedGroupIds.isEmpty {
            Self.recordTombstone(in: &config.deletedModelGroups, ids: Array(removedGroupIds))
        }
        // Clean up credentials from Keychain
        ProviderKeychainHelper.deleteAPIKey(instanceId: instanceId)
        ProviderKeychainHelper.deleteOAuthToken(instanceId: instanceId)
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "oauth-email")
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "oauth-gcp-project")
        ProviderKeychainHelper.deleteOAuthString(instanceId: instanceId, account: "manual-oauth-token")
        save()
        // [T-icloud-provider-sync-consistency] Explicit V3 delete tombstones —
        // emitV3MarkDirty no longer diff-infers deletions, so the instance, its
        // cascaded entries, and any groups emptied by the removal must each
        // emit their own delete record here.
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
        // The built-in System engine is a synthetic, local-only instance (never in
        // config.instances → never synced). Return it for the sentinel id and for
        // any System composite id ("<sentinel>/<voice|asr>") so the factory /
        // resolver / picker can treat it like a real provider instance.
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
                // Export baseModel (API-reported values) for all metadata fields,
                // and user overrides in a separate "overrides" object so the importing
                // device preserves both layers and survives future API refreshes correctly.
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
                    // [T-provider-export-model-overrides] Serialize the FULL
                    // ModelOverrides layer (the user's manual edits), not just
                    // displayName/maxOutputTokens. modalityOverride, contextWindow
                    // and supportsReasoning were previously dropped on export, so a
                    // hand-corrected proxied model lost those edits on round-trip.
                    // Each key is additive + optional: older builds ignore unknown
                    // keys, and import below reads each independently so a partial
                    // override object restores exactly the fields present.
                    var o: [String: Any] = [:]
                    if let dn = entry.overrides.displayName { o["displayName"] = dn }
                    if let mt = entry.overrides.maxOutputTokens { o["maxOutputTokens"] = mt }
                    if let mod = entry.overrides.modalityOverride { o["modalityOverride"] = mod.rawValue }
                    if let ctx = entry.overrides.contextWindow { o["contextWindow"] = ctx }
                    if let sr = entry.overrides.supportsReasoning { o["supportsReasoning"] = sr }
                    // [T-provider-export-thinking-ceiling] The user's per-model
                    // thinking CEILING. It rides Codable (so backup and iCloud
                    // sync always carried it) but was missing from this
                    // hand-written list, so sharing a provider silently reset
                    // the recipient's ceiling to the catalog default — the same
                    // shape of bug as modalityOverride/contextWindow above.
                    //
                    // Encoded as the lowercase level id (`ThinkingLevel.rawValue`,
                    // e.g. "xhigh"), which is also what the Codable/backup
                    // payload writes, so the two agree. Android's importer reads
                    // this id case-insensitively (its own enum names are
                    // upper-case) — see ProviderRepository.thinkingLevelFromWire.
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
        // [T-ios-provider-export-oauth-token] Export the structured OAuth-login
        // credential (access + refresh + expiry) saved by the OAuth flow via
        // ProviderKeychainHelper.saveOAuthToken<T:Codable>. This is a DIFFERENT
        // keychain account ("oauth-token") than apiKey / manual-oauth-token, and
        // was previously omitted — so an OAuth-logged-in Claude/OpenAI/Gemini/xAI
        // provider exported with an empty credential and imported as
        // hasCredential=false. We JSON-encode the typed token blob and base64 it
        // (matching the apiKey / manualOAuthToken encoding) under "oauthToken".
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
        // Gemini also stores the resolved account email + GCP project as separate
        // OAuth strings; carry them so the imported instance can call the API.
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
        // [T-provider-custom-user-agent] Additive + optional: only emitted when set.
        // Old builds ignore the key; a new build reading an old export leaves it nil
        // (default UA). No credential exposure — UA is not secret.
        if let ua = instance.effectiveCustomUserAgent {
            dict["customUserAgent"] = ua
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    /// Import a provider from exported JSON. Returns the new instance label on success.
    /// - Auto-renames on label conflict (appends " (2)", " (3)", etc.)
    /// - Decodes base64-encoded API key and saves to Keychain
    /// - Also supports plain-text API key for backward compatibility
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

        // Resolve label conflict
        let existingLabels = Set(config.instances.map(\.label))
        var resolvedLabel = label
        if existingLabels.contains(resolvedLabel) {
            var suffix = 2
            while existingLabels.contains("\(label) (\(suffix))") { suffix += 1 }
            resolvedLabel = "\(label) (\(suffix))"
        }

        // Create instance
        let customBaseURL = dict["customBaseURL"] as? String
        let appendV1 = dict["appendV1Suffix"] as? Bool ?? true
        // [T-provider-custom-user-agent] Optional; absent in old exports → nil (default UA).
        let customUserAgent = dict["customUserAgent"] as? String
        let instance = ProviderInstance(
            label: resolvedLabel,
            providerType: providerType,
            credentialType: credentialType,
            customBaseURL: customBaseURL,
            appendV1Suffix: appendV1,
            customUserAgent: customUserAgent
        )

        // Save credentials to Keychain BEFORE addInstance(), so that
        // addInstance() can detect hasManualToken and skip built-in model population.

        // Decode API key (base64 or plain text for backward compat)
        if let keyValue = dict["apiKey"] as? String, !keyValue.isEmpty {
            let apiKey: String
            if let decoded = Data(base64Encoded: keyValue), let str = String(data: decoded, encoding: .utf8) {
                apiKey = str
            } else {
                apiKey = keyValue // plain text fallback
            }
            ProviderKeychainHelper.saveAPIKey(apiKey, instanceId: instance.id)
        }

        // Decode manual OAuth token (base64 or plain text for backward compat)
        if let tokenValue = dict["manualOAuthToken"] as? String, !tokenValue.isEmpty {
            let token: String
            if let decoded = Data(base64Encoded: tokenValue), let str = String(data: decoded, encoding: .utf8) {
                token = str
            } else {
                token = tokenValue
            }
            ProviderKeychainHelper.saveOAuthString(token, instanceId: instance.id, account: "manual-oauth-token")
        }

        // [T-ios-provider-export-oauth-token] Restore the structured OAuth-login
        // credential. Decode base64 → JSON → the provider-specific Codable token,
        // then saveOAuthToken back to the keychain so the imported instance is
        // authenticated. saveOAuthToken already calls notifyAuthChanged()
        // (bumps authRevision), so the auth UI refreshes without extra work.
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
        // Gemini account email + GCP project (base64-encoded OAuth strings).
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

        // Append instance directly (skip addInstance to avoid built-in model
        // population and async refreshModels — we already have models from the JSON).
        config.instances.append(instance)
        save()

        // Import models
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
                // Only run inference if no attributes were provided in the export
                if modalityOverride == nil && contextWindow == nil && maxOutputTokens == nil && supportsReasoning == nil {
                    model = model.withInferredModality()
                }
                // Ensure modalityOverride is never nil after import — a nil
                // falls through to knownCapabilities["OpenAI"] = .vision,
                // which includes .imageInput even for text-only models.
                // Mirrors OpenAIModelsAPI.swift line 139 (always-write).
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
                    // [T-provider-export-model-overrides] Restore the full
                    // overrides layer. Each key is read independently with `as?`
                    // so a missing key (old export, or a partial override object)
                    // simply stays nil → the field falls back to the baseModel /
                    // inferred default. modalityOverride is an OptionSet stored as
                    // its Int rawValue (same encoding as the baseModel modality).
                    overrides.displayName = o["displayName"] as? String
                    overrides.maxOutputTokens = o["maxOutputTokens"] as? Int
                    overrides.modalityOverride = (o["modalityOverride"] as? Int).map { ModelModality(rawValue: $0) }
                    overrides.contextWindow = o["contextWindow"] as? Int
                    overrides.supportsReasoning = o["supportsReasoning"] as? Bool
                    // [T-provider-export-thinking-ceiling] Mirror of the export
                    // above. `ThinkingLevel(rawValue:)` rather than
                    // `ThinkingLevel.decoded`, because `decoded` clamps an
                    // unrecognized token to `.xhigh` — correct when reading this
                    // build's own persisted data, wrong here: a level a newer
                    // build invented must stay nil ("inherit the catalog rule")
                    // instead of silently pinning the ceiling to XHigh.
                    // Lower-cased first so an Android export (its enum names are
                    // upper-case, e.g. "XHIGH") is read rather than dropped.
                    overrides.maxThinkingLevel = (o["maxThinkingLevel"] as? String)
                        .flatMap { ThinkingLevel(rawValue: $0.lowercased()) }
                    // [T-model-custom-params] Mirror of the export above.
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
        // If the imported JSON had no `models` array (older exports / a
        // bare-bones template), the new instance would be left with an
        // empty model list — exactly the "empty list" symptom the user
        // reported. Kick off the same refreshModels path addInstance()
        // uses so the new provider ends up with a populated picker.
        if importedModelCount == 0 {
            Task { await refreshModels(for: instance) }
        }
        return resolvedLabel
    }
}
