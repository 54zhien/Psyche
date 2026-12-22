import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Model Refresh

    /// Manual refresh: fetch models from the API (with models.dev fallback) and merge into entries.
    @discardableResult
    func refreshModels(for instance: ProviderInstance, caller: String = "refreshModels(manual)") async -> ModelRefreshOutcome {
        logger.info("[ModelList] \(caller): instance=\(instance.label) starting fetch")
        let outcome: ModelRefreshOutcome
        do {
            let result = try await Self.fetchModelsWithFallback(instance, forceRefresh: true)
            let diff = replaceEntries(for: instance.id, models: result.models, caller: caller)
            for w in result.warnings { logger.warning("⚠️ \(w)") }
            outcome = ModelRefreshOutcome(source: ModelRefreshSource(fetchSource: result.source),
                                          diff: diff, vendorError: result.vendorError)
        } catch {
            let kept = config.modelEntries.filter { $0.providerInstanceId == instance.id }.count
            outcome = ModelRefreshOutcome(source: .kept, diff: ModelListDiff(total: kept),
                                          vendorError: Self.keptReason(error))
        }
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
        let hasCustomModels = config.modelEntries.contains { $0.providerInstanceId == instance.id && $0.isCustom }
        if hasCustomModels {
            logger.info("[ModelList] autoRefreshModels (DAILY): instance=\(instance.label) SKIP — user has custom models")
            return
        }
        await refreshModels(for: instance, caller: "autoRefreshModels(daily)")
    }

    /// One-time upgrade migration: existing users whose mixed-modality provider (MiMo, DashScope/百炼, …) was
    /// mis-classified as voice-only by the old base-URL whitelist have polluted model lists.
    private static let voiceModalityMigrationKey = "voiceModalityMigration.v1.done"
    func migrateVoiceModalityIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.voiceModalityMigrationKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.voiceModalityMigrationKey)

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
        for instance in affected {
            Task { [weak self] in
                await self?.refreshModels(for: instance)
                logger.info("[VoiceMigrate] one-time refresh done: instance=\(instance.label) hasVoiceModels=\(self?.hasVoiceModels(for: instance.id) ?? false)")
            }
        }
    }

    /// Refresh models for all enabled provider instances.
    static let modelsRefreshWindow: TimeInterval = 6 * 60 * 60

    /// How long a catalog model may stay unlisted by its provider before the entry (and its overrides) is
    /// really deleted.
    nonisolated static let modelAbsenceGracePeriod: TimeInterval = 7 * 24 * 60 * 60

    func refreshAllModelsIfNeeded() {
        let key = "lastModelsRefreshDate"
        let lastRefresh = UserDefaults.standard.object(forKey: key) as? Date
        let calendar = Calendar.current
        let lastStr = lastRefresh.map { ISO8601DateFormatter().string(from: $0) } ?? "nil"

        _ = calendar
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

    /// For existing users who have providers but no model groups, silently create a "Default Models" group
    /// using the past week's most-used model (or the first visible entry as fallback).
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

    /// The API key to fetch `/models` with, or `nil` when the instance genuinely has no usable credential.
    private static func modelFetchAPIKey(for instance: ProviderInstance) -> String? {
        if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id), !key.isEmpty {
            return key
        }
        return instance.allowsEmptyAPIKey ? "" : nil
    }

    /// Fetch the model list from a provider's API for the given instance.
    static func fetchModelsForInstance(_ instance: ProviderInstance, forceRefresh: Bool = false) async throws -> [LLMModel] {
        let customBase = instance.effectiveCustomBaseURL
        let appendV1 = instance.appendV1Suffix
        let ua = instance.supportsCustomUserAgent ? instance.effectiveCustomUserAgent : nil
        switch (instance.providerType, instance.credentialType) {
        case (.anthropic, .apiKey):
            guard let key = modelFetchAPIKey(for: instance) else {
                throw ModelRefreshError.noCredential
            }
            return try await AnthropicModelsAPI.fetchModels(apiKey: key, baseURL: customBase, appendV1Suffix: appendV1, forceRefresh: forceRefresh, userAgent: ua)
        case (.anthropic, .oauth):
            if let manualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") {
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
            return try await OpenAIModelsAPI.fetchModelsOAuth(
                instanceId: instance.id, forceRefresh: forceRefresh)
        case (.antigravity, .apiKey):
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
            let kimiAppendV1 = customBase == nil ? true : appendV1
            return try await OpenAIModelsAPI.fetchModels(apiKey: key, baseURL: kimiBase, appendV1Suffix: kimiAppendV1, forceRefresh: forceRefresh, userAgent: ua)
        case (.kimiCode, .oauth):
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
            let kimiAppendV1 = customBase == nil ? true : appendV1
            return try await OpenAIModelsAPI.fetchModels(apiKey: token, baseURL: kimiBase, appendV1Suffix: kimiAppendV1, forceRefresh: forceRefresh, userAgent: nil)
        case (.githubCopilot, _):
            let token = try await CopilotOAuthManager.shared.validSessionToken(instanceId: instance.id)
            return try await CopilotModelsAPI.fetchModels(sessionToken: token)
        case (.unsupported, _):
            return []
        }
    }

    /// Result of a model fetch with fallback - includes diagnostic warnings for each step.
    struct ModelFetchResult {
        let models: [LLMModel]
        let source: String
        let warnings: [String]
        /// Why the provider's own list was not used, when `source` is a fallback; nil for a list from the
        /// provider.
        var vendorError: String? = nil
    }

    /// Whether the instance uses a third-party (non-official) OpenAI-compatible base URL (e.g. vLLM,
    /// Ollama, LiteLLM).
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

    /// Fetch models from the provider API, falling back to models.dev when the API returns an empty list or
    /// fails (e.g. custom base URL without /v1/models support).
    static func fetchModelsWithFallback(_ instance: ProviderInstance, forceRefresh: Bool = false) async throws -> ModelFetchResult {
        var warnings: [String] = []
        let isThirdParty = isThirdPartyOpenAICompat(instance)
        var vendorError: String?
        var vendorThrew = false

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
        switch instance.providerType {
        case .anthropic: return "https://api.anthropic.com"
        case .openAI, .openAIResponses: return "https://api.openai.com"
        case .xAI: return "https://api.x.ai"
        case .kimiCode: return "https://api.kimi.com/coding"
        case .githubCopilot: return CopilotConstants.apiBaseURL
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .openRouter: return "https://openrouter.ai/api"
        case .antigravity: return nil
        case .unsupported: return nil
        }
    }
}
