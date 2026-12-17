import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Model Refresh

    /// Manual refresh: fetch models from the API (with models.dev fallback) and merge into entries.
    /// Appends new models without removing user-added custom entries.
    /// Errors are logged but not thrown (fire-and-forget friendly).
    ///
    /// - Returns: [T-ios-model-refresh-visible] what the refresh did - where the
    ///   list came from, how it changed, and the provider's error if it had
    ///   one. A failed refresh returns `.kept`; it never throws and never
    ///   touches the stored list.
    @discardableResult
    func refreshModels(for instance: ProviderInstance, caller: String = "refreshModels(manual)") async -> ModelRefreshOutcome {
        // [T-mimo-shadow-voice] No longer skipped for "voice-only" providers.
        // Refresh ALWAYS runs the real /models fetch so a mixed vendor (e.g.
        // MiMo: text chat + voice on one host) gets its text models; audio-modality
        // template seed entries are preserved by replaceEntries (see below), so
        // the voice models are never wiped by the text list.
        logger.info("[ModelList] \(caller): instance=\(instance.label) starting fetch")
        let outcome: ModelRefreshOutcome
        do {
            let result = try await Self.fetchModelsWithFallback(instance, forceRefresh: true)
            let diff = replaceEntries(for: instance.id, models: result.models, caller: caller)
            for w in result.warnings { logger.warning("⚠️ \(w)") }
            outcome = ModelRefreshOutcome(source: ModelRefreshSource(fetchSource: result.source),
                                          diff: diff, vendorError: result.vendorError)
        } catch {
            // Nothing was replaced: the list on screen is the list from before.
            let kept = config.modelEntries.filter { $0.providerInstanceId == instance.id }.count
            outcome = ModelRefreshOutcome(source: .kept, diff: ModelListDiff(total: kept),
                                          vendorError: Self.keptReason(error))
        }
        // One line per refresh, whatever happened.
        logger.info("[ModelList] refresh outcome caller=\(caller) instance=\(instance.label)(\(instance.id.prefix(8))) \(outcome.logLine)")
        return outcome
    }

    /// Why a refresh kept the old list, as shown under the Refresh row.
    static func keptReason(_ error: Error) -> String {
        switch error {
        case ModelRefreshError.noCredential:
            return "no API key is set for this provider"
        case ModelRefreshError.modelsDevNoMatch(_, let vendorError):
            return vendorError ?? "no model list is available"
        default:
            return vendorErrorReason(error)
        }
    }

    /// The provider-side reason of a failed /models call.
    static func vendorErrorReason(_ error: Error) -> String {
        if let listError = error as? ModelListFetchError { return listError.reason }
        if case LLMError.invalidAPIKey(let detail) = error, !detail.isEmpty { return detail }
        return "could not read the model list: \(error.localizedDescription)"
    }

    /// Auto-refresh: fetch models for a single instance, skipping if user has custom models.
    private func autoRefreshModels(for instance: ProviderInstance) async {
        // [T-mimo-shadow-voice] No longer skipped for "voice-only" providers —
        // audio-modality template seed entries survive replaceEntries.
        let hasCustomModels = config.modelEntries.contains { $0.providerInstanceId == instance.id && $0.isCustom }
        if hasCustomModels {
            logger.info("[ModelList] autoRefreshModels (DAILY): instance=\(instance.label) SKIP — user has custom models")
            return
        }
        await refreshModels(for: instance, caller: "autoRefreshModels(daily)")
    }

    /// [T-mimo-shadow-voice] One-time upgrade migration: existing users whose
    /// mixed-modality provider (MiMo, DashScope/百炼, …) was mis-classified as
    /// voice-only by the old base-URL whitelist have polluted model lists (text
    /// models dropped, only voice mock left). Waiting for the next natural
    /// refresh is a poor experience. On first launch after this fix ships, force
    /// ONE real `refreshModels` for every third-party OpenAI-compatible instance
    /// so the corrected logic (never-skip fetch + replaceEntries voice-seed
    /// preservation) restores the correct model list. Runs once (guarded by a
    /// UserDefaults flag), silently, in the background, per-instance failure
    /// isolated. Once entries land, `shadowVoiceProviders()` recomputes off the
    /// updated `modelEntries` and the store's `objectWillChange` (fired by
    /// `save()` inside replaceEntries) refreshes the UI — no app restart needed.
    private static let voiceModalityMigrationKey = "voiceModalityMigration.v1.done"
    func migrateVoiceModalityIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.voiceModalityMigrationKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.voiceModalityMigrationKey)

        // Third-party OpenAI-compat instances are the affected population (covers
        // MiMo/DashScope and any similar mixed vendor); official OpenAI/OpenRouter
        // hosts were never mis-classified, so skip them.
        let affected = config.instances.filter { inst in
            inst.isEnabled
            && (inst.providerType == .openAI || inst.providerType == .openAIResponses)
            && Self.isThirdPartyOpenAICompat(inst)
        }
        guard !affected.isEmpty else {
            logger.info("[VoiceMigrate] one-time refresh: no affected third-party OpenAI-compat instances")
            return
        }
        logger.info("[VoiceMigrate] one-time refresh: FIRE for \(affected.count) instance(s): [\(affected.map { $0.label }.joined(separator: ","))]")
        // Force the manual-refresh path (does NOT skip instances with custom
        // models — the affected users often re-added custom text models). Each
        // instance in its own Task so one failure never blocks the others.
        for instance in affected {
            Task { [weak self] in
                await self?.refreshModels(for: instance)
                logger.info("[VoiceMigrate] one-time refresh done: instance=\(instance.label) hasVoiceModels=\(self?.hasVoiceModels(for: instance.id) ?? false)")
            }
        }
    }

    /// Refresh models for all enabled provider instances.
    /// Called on first daily launch to keep model lists up-to-date.
    /// Skips instances where the user has manually added custom models.
    /// [T-copilot-models-refresh-window] Minimum interval between automatic
    /// all-provider model-list refreshes.
    static let modelsRefreshWindow: TimeInterval = 6 * 60 * 60

    /// [T-model-absence-grace] How long a catalog model may stay unlisted by its
    /// provider before the entry (and its overrides) is really deleted.
    ///
    /// 7 days, chosen against `modelsRefreshWindow` above: automatic refreshes
    /// are at most every 6h, so this spans roughly 28 of them. A model has to be
    /// missing from many consecutive responses — not one unlucky one — before
    /// anything is lost, which is the whole point. Deliberately generous: the
    /// cost of keeping a dead entry a few days too long is one greyed-out row,
    /// while the cost of deleting a live one is the user's overrides, silently
    /// and permanently.
    nonisolated static let modelAbsenceGracePeriod: TimeInterval = 7 * 24 * 60 * 60

    func refreshAllModelsIfNeeded() {
        let key = "lastModelsRefreshDate"
        let lastRefresh = UserDefaults.standard.object(forKey: key) as? Date
        let calendar = Calendar.current
        let lastStr = lastRefresh.map { ISO8601DateFormatter().string(from: $0) } ?? "nil"

        // [T-copilot-models-refresh-window] Was "once per calendar day"
        // (`isDateInToday`). Field case 2026-09-19: GitHub enabled gpt-6-astra
        // and claude-opus-5 for the account mid-day; the Mac had refreshed at
        // 09:55 and held a 7-model Copilot list until a manual refresh at
        // 22:20 returned 26 — the user's "the official CLI has it, Psyche
        // can't see it" report exactly. Providers add models whenever they
        // like; a day-boundary gate turns that into a same-day outage. Now a
        // rolling window (6 h) checked at launch AND on every foreground
        // resume, so a model granted while the app was open shows up on the
        // next return to the app. Cost: at most four /models calls per
        // provider per day of continuous use.
        _ = calendar
        // [T-codex-client-0159] A new Codex client version can change what the
        // Codex catalogue offers (the 0.159.0 bump is for gpt-6.1-sol), so the
        // first launch after an update refreshes once without waiting out the
        // window — no manual "Refresh" needed. The discovery cache is keyed on
        // the version too, so this refresh really re-fetches.
        let versionKey = "lastModelsRefreshCodexClientVersion"
        let versionChanged = UserDefaults.standard.string(forKey: versionKey) != OpenAIProvider.codexClientVersion
        if versionChanged {
            logger.info("[ModelList] refreshAllModelsIfNeeded: Codex client version changed → \(OpenAIProvider.codexClientVersion), refreshing now")
        }
        if !versionChanged, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.modelsRefreshWindow {
            logger.info("[ModelList] refreshAllModelsIfNeeded: SKIP — refreshed \(Int(Date().timeIntervalSince(lastRefresh)))s ago (window \(Int(Self.modelsRefreshWindow))s, lastRefresh=\(lastStr))")
            return
        }

        let enabledInstances = config.instances.filter(\.isEnabled)
        guard !enabledInstances.isEmpty else {
            logger.info("[ModelList] refreshAllModelsIfNeeded: SKIP — no enabled instances")
            return
        }

        logger.info("[ModelList] refreshAllModelsIfNeeded: FIRE — lastRefresh=\(lastStr) instanceCount=\(enabledInstances.count) instances=[\(enabledInstances.map { $0.label }.joined(separator: ","))]")
        UserDefaults.standard.set(Date(), forKey: key)
        UserDefaults.standard.set(OpenAIProvider.codexClientVersion, forKey: versionKey)

        for instance in enabledInstances {
            Task {
                await autoRefreshModels(for: instance)
            }
        }
    }

    /// For existing users who have providers but no model groups, silently create a "Default Models"
    /// group using the past week's most-used model (or the first visible entry as fallback).
    func createDefaultGroupIfNeeded() async {
        guard !config.instances.isEmpty, config.modelGroups.isEmpty else { return }

        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        let topModelId = await ChatStore.shared.fetchMostUsedModelId(since: cutoff)

        let entry: ModelEntry?
        if let modelId = topModelId {
            entry = config.modelEntries.first { !$0.isHidden && $0.model.id == modelId }
        } else {
            entry = config.modelEntries.first { !$0.isHidden }
        }

        guard let entry else { return }

        let group = ModelGroup(
            name: "Default Models",
            memberEntryIds: [entry.id],
            strategy: .fallback
        )
        config.modelGroups.append(group)
        config.defaultPrimaryGroupId = group.id
        save()
        logger.info("Created default model group with \(entry.model.displayName)")
    }

    /// [T-ios-refresh-models-empty-key] The API key to fetch `/models` with, or
    /// `nil` when the instance genuinely has no usable credential.
    ///
    /// A keyless self-hosted endpoint (ollama, LM Studio, LiteLLM, an internal
    /// gateway) stores NO Keychain entry at all — the key field writes on edit
    /// and DELETES when emptied, and `AddProviderView` deliberately skips the
    /// write for a keyless endpoint. So `loadAPIKey` returns nil, and every
    /// `guard let key … else { throw .noCredential }` below used to abort the
    /// refresh before a request was ever made. The user saw "No API key
    /// configured for this provider instance." from a server that wanted no key.
    ///
    /// `allowsEmptyAPIKey` is the predicate that already models this — it is
    /// what makes such an instance read as configured in `hasAnyCredential`,
    /// and the chat path has always sent these requests (`loadAPIKey(…) ?? ""`
    /// in LLMProviderFactory). Refresh was simply the one path that never
    /// consulted it, so a provider you could chat with could not list models.
    ///
    /// Its scope is deliberately narrow and inherited as-is: API-key mode AND a
    /// custom base URL AND an OpenAI/Anthropic-compatible type. Official
    /// endpoints keep throwing `.noCredential`, because an empty key against
    /// api.openai.com is a misconfiguration and reporting it locally beats a
    /// confusing 401.
    private static func modelFetchAPIKey(for instance: ProviderInstance) -> String? {
        if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id), !key.isEmpty {
            return key
        }
        // Keyless-by-design endpoint: fetch with an empty credential and let the
        // server decide. A real auth failure now surfaces as its own HTTP error
        // instead of being masked by a local "no API key" message.
        return instance.allowsEmptyAPIKey ? "" : nil
    }

    /// Fetch the model list from a provider's API for the given instance.
    static func fetchModelsForInstance(_ instance: ProviderInstance, forceRefresh: Bool = false) async throws -> [LLMModel] {
        let customBase = instance.effectiveCustomBaseURL
        let appendV1 = instance.appendV1Suffix
        // Custom UA only for custom-base OpenAI/Anthropic-compat instances (proxy/relay);
        // OAuth-login paths keep their required client UA, so we never pass it there.
        let ua = instance.supportsCustomUserAgent ? instance.effectiveCustomUserAgent : nil
        switch (instance.providerType, instance.credentialType) {
        case (.anthropic, .apiKey):
            guard let key = modelFetchAPIKey(for: instance) else {
                throw ModelRefreshError.noCredential
            }
            return try await AnthropicModelsAPI.fetchModels(apiKey: key, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua)
        case (.anthropic, .oauth):
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                // Manual token — try Bearer auth first, fall back to x-api-key for compatibility
                return try await AnthropicModelsAPI.fetchModels(bearerToken: manualToken, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua)
            }
            let token = try await ClaudeOAuthManager.shared.validAccessToken(instanceId: instance.id)
            return try await AnthropicModelsAPI.fetchModels(oauthToken: token, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh)
        case (.gemini, .apiKey):
            guard let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) else {
                throw ModelRefreshError.noCredential
            }
            return try await GeminiModelsAPI.fetchModels(apiKey: key, customBaseURL: customBase, forceRefresh: forceRefresh)
        case (.gemini, .oauth):
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return try await GeminiModelsAPI.fetchModels(apiKey: manualToken, customBaseURL: customBase, forceRefresh: forceRefresh)
            }
            let token = try await GeminiOAuthManager.shared.validAccessToken(instanceId: instance.id)
            let projectID = GeminiOAuthManager.shared.gcpProjectID(instanceId: instance.id)
            return try await GeminiModelsAPI.fetchModels(oauthToken: token, gcpProjectID: projectID ?? "", customBaseURL: customBase)
        case (.openAI, .apiKey):
            guard let key = modelFetchAPIKey(for: instance) else {
                throw ModelRefreshError.noCredential
            }
            return try await OpenAIModelsAPI.fetchModels(apiKey: key, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua, expectedProtocol: .chatCompletions)
        case (.openAI, .oauth):
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return try await OpenAIModelsAPI.fetchModels(apiKey: manualToken, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua, expectedProtocol: .chatCompletions)
            }
            // [T-codex-model-discovery] Codex OAuth now discovers models from
            // the backend, so the token/account/forceRefresh the caller already
            // has must actually reach it (issue #319). The manual-token branch
            // directly above is untouched — that is a user-supplied bearer for
            // an OpenAI-compatible endpoint, not a Codex session.
            return try await OpenAIModelsAPI.fetchModelsOAuth(
                instanceId: instance.id, forceRefresh: forceRefresh)
        case (.antigravity, .apiKey):
            // Antigravity only supports OAuth
            return ModelsDevAPI.enrichModels(AntigravityModelsAPI.fetchModelsBuiltIn())
        case (.antigravity, .oauth):
            let token = try await AntigravityOAuthManager.shared.validAccessToken(instanceId: instance.id)
            let projectID = AntigravityOAuthManager.shared.projectID(instanceId: instance.id) ?? ""
            return try await AntigravityModelsAPI.fetchModels(oauthToken: token, projectID: projectID, forceRefresh: forceRefresh)
        case (.openRouter, .apiKey):
            guard let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) else {
                throw ModelRefreshError.noCredential
            }
            return try await OpenRouterModelsAPI.fetchModels(apiKey: key, forceRefresh: forceRefresh)
        case (.openRouter, .oauth):
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                return try await OpenRouterModelsAPI.fetchModels(apiKey: manualToken, forceRefresh: forceRefresh)
            }
            // OpenRouter OAuth produces a permanent API key stored via ProviderKeychainHelper.saveAPIKey
            guard let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) else {
                throw ModelRefreshError.noCredential
            }
            return try await OpenRouterModelsAPI.fetchModels(apiKey: key, forceRefresh: forceRefresh)
        case (.openAIResponses, .apiKey):
            guard let key = modelFetchAPIKey(for: instance) else {
                throw ModelRefreshError.noCredential
            }
            return try await OpenAIModelsAPI.fetchModels(apiKey: key, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua, expectedProtocol: .responses)
        case (.openAIResponses, .oauth):
            // Responses API provider type only supports API key auth
            return ModelsDevAPI.enrichModels(ProviderType.openAIResponses.builtInModels)
        case (.xAI, .apiKey):
            guard let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) else {
                throw ModelRefreshError.noCredential
            }
            let xaiBase = customBase ?? "https://api.x.ai/v1"
            let xaiAppendV1 = customBase == nil ? false : appendV1
            return try await OpenAIModelsAPI.fetchModels(apiKey: key, baseURL: xaiBase, appendV1Suffix: xaiAppendV1, forceRefresh: forceRefresh, userAgent: ua)
        case (.xAI, .oauth):
            let token: String
            // Custom UA applies only to the manual-token (relay) sub-case; the xAI
            // OAuth-login token keeps the default UA, matching the other OAuth paths.
            var xaiUA: String? = nil
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
                token = manualToken
                xaiUA = ua
            } else {
                token = try await XAIOAuthManager.shared.validAccessToken(instanceId: instance.id)
            }
            let xaiBase = customBase ?? "https://api.x.ai/v1"
            let xaiAppendV1 = customBase == nil ? false : appendV1
            return try await OpenAIModelsAPI.fetchModels(apiKey: token, baseURL: xaiBase, appendV1Suffix: xaiAppendV1, forceRefresh: forceRefresh, userAgent: xaiUA)
        case (.kimiCode, .apiKey):
            guard let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) else {
                throw ModelRefreshError.noCredential
            }
            let kimiBase = customBase ?? "https://api.kimi.com/coding"
            let kimiAppendV1 = customBase == nil ? true : appendV1  // default base …/coding needs /v1 appended
            return try await OpenAIModelsAPI.fetchModels(apiKey: key, baseURL: kimiBase, appendV1Suffix: kimiAppendV1, forceRefresh: forceRefresh, userAgent: ua)
        case (.kimiCode, .oauth):
            // [T-kimi-manual-token-ignored] Mirror of the factory branch: a
            // manually-pasted bearer token wins over the device-flow manager,
            // the same way the anthropic / gemini / openAI oauth cases above do.
            // Without it a manual Kimi instance could not even list its models.
            if let manualToken = ProviderKeychainHelper.loadOAuthString(
                instanceId: instance.id, account: "manual-oauth-token") {
                let kimiBase = customBase ?? "https://api.kimi.com/coding"
                let kimiAppendV1 = customBase == nil ? true : appendV1
                return try await OpenAIModelsAPI.fetchModels(
                    apiKey: manualToken, baseURL: kimiBase, appendV1Suffix: kimiAppendV1,
                    forceRefresh: forceRefresh, userAgent: ua)
            }
            let token = try await KimiOAuthManager.shared.validAccessToken(instanceId: instance.id)
            let kimiBase = customBase ?? "https://api.kimi.com/coding"
            let kimiAppendV1 = customBase == nil ? true : appendV1  // default base …/coding needs /v1 appended
            return try await OpenAIModelsAPI.fetchModels(apiKey: token, baseURL: kimiBase, appendV1Suffix: kimiAppendV1, forceRefresh: forceRefresh, userAgent: nil)
        case (.githubCopilot, _):
            // [T-copilot-provider] Always the OAuth path — there is no API-key
            // form of Copilot. The session token is minted on demand, so a
            // refresh right after sign-in works without any extra priming.
            let token = try await CopilotOAuthManager.shared.validSessionToken(instanceId: instance.id)
            return try await CopilotModelsAPI.fetchModels(sessionToken: token)
        case (.unsupported, _):
            // Synced from a newer build — can't fetch; keep whatever's stored.
            return []
        }
    }

    /// Result of a model fetch with fallback — includes diagnostic warnings for each step.
    struct ModelFetchResult {
        let models: [LLMModel]
        let source: String            // "api", "models.dev", or "built-in"
        let warnings: [String]        // Diagnostic messages from each failed step
        /// [T-ios-model-refresh-visible] Why the provider's own list was not
        /// used, when `source` is a fallback; nil for a list from the provider.
        var vendorError: String? = nil
    }

    /// Whether the instance uses a third-party (non-official) OpenAI-compatible base URL
    /// (e.g. vLLM, Ollama, LiteLLM). For these endpoints, we must never fall back to
    /// built-in GPT model lists when the API is unreachable — keep existing models instead.
    /// Decode a raw OpenAI OAuth token response (snake_case keys, `expire_at`
    /// as epoch-ms) into a `CodexTokenStorage`. Used when importing a provider
    /// exported from Android, which stores the raw OAuth JSON rather than the
    /// iOS-native camelCase `CodexTokenStorage` encoding.
    static func decodeCodexTokenFromRawOAuth(_ blob: Data) -> CodexTokenStorage? {
        guard let json = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              let accessToken = json["access_token"] as? String else { return nil }
        let refreshToken = json["refresh_token"] as? String
        let idToken = json["id_token"] as? String
        let expireDate = expireDateFromRawOAuth(json)
        var accountId: String?
        var planType: String?
        if let idToken, let payload = CodexOAuthManager.decodeJWTPayload(idToken) {
            let auth = payload["https://api.openai.com/auth"] as? [String: Any]
            accountId = auth?["chatgpt_account_id"] as? String
            planType = auth?["chatgpt_plan_type"] as? String
        }
        return CodexTokenStorage(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            expireDate: expireDate,
            lastRefresh: Date(),
            accountId: accountId,
            planType: planType
        )
    }

    /// Parse an Android-exported raw OAuth JSON into `ClaudeTokenStorage`.
    static func decodeClaudeTokenFromRawOAuth(_ blob: Data) -> ClaudeTokenStorage? {
        guard let json = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              let accessToken = json["access_token"] as? String else { return nil }
        return ClaudeTokenStorage(
            accessToken: accessToken,
            refreshToken: json["refresh_token"] as? String,
            expireDate: expireDateFromRawOAuth(json),
            lastRefresh: Date()
        )
    }

    /// Parse an Android-exported raw OAuth JSON into `GeminiTokenStorage`.
    static func decodeGeminiTokenFromRawOAuth(_ blob: Data) -> GeminiTokenStorage? {
        guard let json = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              let accessToken = json["access_token"] as? String else { return nil }
        return GeminiTokenStorage(
            accessToken: accessToken,
            refreshToken: json["refresh_token"] as? String,
            expireDate: expireDateFromRawOAuth(json),
            lastRefresh: Date()
        )
    }

    /// Parse an Android-exported raw OAuth JSON into `XAITokenStorage`.
    static func decodeXAITokenFromRawOAuth(_ blob: Data) -> XAITokenStorage? {
        guard let json = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              let accessToken = json["access_token"] as? String else { return nil }
        return XAITokenStorage(
            accessToken: accessToken,
            refreshToken: json["refresh_token"] as? String,
            idToken: json["id_token"] as? String,
            expireDate: expireDateFromRawOAuth(json),
            lastRefresh: Date(),
            tokenEndpoint: json["token_endpoint"] as? String,
            email: json["email"] as? String,
            displayName: json["display_name"] as? String ?? json["displayName"] as? String,
            accountId: json["account_id"] as? String
        )
    }

    private static func expireDateFromRawOAuth(_ json: [String: Any]) -> Date? {
        if let ms = json["expire_at"] as? Double { return Date(timeIntervalSince1970: ms / 1000) }
        if let secs = json["expires_in"] as? Double { return Date(timeIntervalSinceNow: secs) }
        return nil
    }

    private static func isThirdPartyOpenAICompat(_ instance: ProviderInstance) -> Bool {
        guard let custom = instance.effectiveCustomBaseURL?.lowercased() else { return false }
        let officialHosts = ["api.openai.com", "chatgpt.com", "openrouter.ai"]
        return !officialHosts.contains(where: { custom.contains($0) })
    }

    /// Fetch models from the provider API, falling back to models.dev when the API
    /// returns an empty list or fails (e.g. custom base URL without /v1/models support).
    static func fetchModelsWithFallback(_ instance: ProviderInstance, forceRefresh: Bool = false) async throws -> ModelFetchResult {
        var warnings: [String] = []
        let isThirdParty = isThirdPartyOpenAICompat(instance)
        // [T-ios-model-refresh-visible] Why the provider's own list is not
        // being used, in words the Refresh row can show.
        var vendorError: String?
        var vendorThrew = false

        // Step 1: Try /v1/models API
        do {
            let models = try await fetchModelsForInstance(instance, forceRefresh: forceRefresh)
            if !models.isEmpty {
                return ModelFetchResult(models: models, source: "api", warnings: [])
            }
            vendorError = "the provider listed no models"
            let msg = "API returned empty model list"
            warnings.append(msg)
            logger.info("\(msg) for \(instance.label)")
        } catch let error as ModelRefreshError {
            throw error  // No credential — don't attempt fallback
        } catch {
            vendorThrew = true
            vendorError = vendorErrorReason(error)
            let msg = "API fetch failed: \(error.localizedDescription)"
            warnings.append(msg)
            logger.info("\(msg) for \(instance.label)")
        }

        // Step 2: models.dev, matched by base URL. Step 3: the provider's
        // built-in list. Which one applies is `ModelRefreshFallback.decide`:
        // a third-party endpoint (vLLM, Ollama, a relay) that FAILED keeps its
        // previously fetched list, and never gets the built-in GPT models.
        let baseURL = modelsDevBaseURL(for: instance)
        var catalog: [LLMModel] = []
        if vendorThrew && isThirdParty {
            logger.info("Third-party endpoint unreachable, preserving existing models for \(instance.label)")
        } else if let baseURL {
            logger.info("models.dev fallback: matching baseURL=\(baseURL) for \(instance.label)")
            catalog = ModelsDevAPI.fetchModels(forBaseURL: baseURL)
            if catalog.isEmpty {
                let msg = "models.dev: no match for baseURL \(baseURL)"
                warnings.append(msg)
                logger.info("\(msg)")
            }
        } else {
            let msg = "No base URL resolved, cannot try models.dev"
            warnings.append(msg)
            logger.info("\(msg) for \(instance.label)")
        }
        let builtIn = (catalog.isEmpty && !isThirdParty)
            ? ModelsDevAPI.enrichModels(instance.providerType.builtInModels) : []

        switch ModelRefreshFallback.decide(vendorThrew: vendorThrew, isThirdParty: isThirdParty,
                                           catalogCount: catalog.count, builtInCount: builtIn.count) {
        case .modelsDev:
            logger.info("models.dev fallback returned \(catalog.count) models for \(instance.label)")
            return ModelFetchResult(models: catalog, source: "models.dev", warnings: warnings, vendorError: vendorError)
        case .builtIn:
            logger.info("Using \(builtIn.count) built-in models for \(instance.label)")
            return ModelFetchResult(models: builtIn, source: "built-in", warnings: warnings, vendorError: vendorError)
        case .kept, .vendor:
            if isThirdParty {
                logger.info("Third-party endpoint, skipping built-in fallback for \(instance.label)")
            }
            throw ModelRefreshError.modelsDevNoMatch(warnings: warnings, vendorError: vendorError)
        }
    }

    /// Resolve the effective API base URL for an instance (for models.dev matching).
    private static func modelsDevBaseURL(for instance: ProviderInstance) -> String? {
        if let custom = instance.effectiveCustomBaseURL {
            return custom
        }
        // Use the provider's well-known default base URL
        switch instance.providerType {
        case .anthropic: return "https://api.anthropic.com"
        case .openAI, .openAIResponses: return "https://api.openai.com"
        case .xAI: return "https://api.x.ai"
        case .kimiCode: return "https://api.kimi.com/coding"
        case .githubCopilot: return CopilotConstants.apiBaseURL
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .openRouter: return "https://openrouter.ai/api"
        case .antigravity: return nil // No public base URL
        case .unsupported: return nil // synced from newer build
        }
    }
}
