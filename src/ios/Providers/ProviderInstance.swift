import Foundation

/// User preference for which OpenAI-compatible endpoint to use for image generation. - `auto`: try
/// /v1/images/generations first; fall back to /v1/chat/completions on 4xx.
enum ImageEndpointMode: String, Codable, Hashable, CaseIterable {
    case auto
    case imagesGenerations = "images_generations"
    case chatCompletions = "chat_completions"
}

/// A configured provider source (type + credential + label).
struct ProviderInstance: Identifiable, Codable, Hashable {
    let id: String
    var label: String
    let providerType: ProviderType
    let credentialType: ProviderCredential
    var isEnabled: Bool
    let createdAt: Date
    /// Optional custom API base URL (e.g. for proxy services). nil = use provider default.
    var customBaseURL: String?
    /// When true (default), "/v1" is automatically appended to the custom base URL.
    var appendV1Suffix: Bool
    /// User preference for image-generation endpoint.
    var imageEndpointMode: ImageEndpointMode
    /// Persisted cache of which endpoint actually worked under `.auto`.
    var imageEndpointResolved: ImageEndpointMode?
    /// Optional custom `User-Agent` header for outbound requests. nil/empty = use the Psyche default UA.
    var customUserAgent: String?
    /// Azure OpenAI mode.
    var azureMode: Bool
    /// When `providerType == .unsupported`, the ORIGINAL raw type string from a newer build, kept so the
    /// implementation re-serialize it faithfully (no data loss / no rewrite to a wrong type). nil for
    /// normal instances.
    var unknownProviderTypeRaw: String?

    init(
        id: String = UUID().uuidString,
        label: String,
        providerType: ProviderType,
        credentialType: ProviderCredential,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        customBaseURL: String? = nil,
        appendV1Suffix: Bool = true,
        imageEndpointMode: ImageEndpointMode = .auto,
        imageEndpointResolved: ImageEndpointMode? = nil,
        customUserAgent: String? = nil,
        azureMode: Bool = false,
        unknownProviderTypeRaw: String? = nil
    ) {
        self.id = id
        self.label = label
        self.providerType = providerType
        self.credentialType = credentialType
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.customBaseURL = customBaseURL
        self.appendV1Suffix = appendV1Suffix
        self.imageEndpointMode = imageEndpointMode
        self.imageEndpointResolved = imageEndpointResolved
        self.customUserAgent = customUserAgent
        self.azureMode = azureMode
        self.unknownProviderTypeRaw = unknownProviderTypeRaw
    }

    // MARK: - Codable (manual, for backwards compatibility)

    enum CodingKeys: String, CodingKey {
        case id, label, providerType, credentialType, isEnabled, createdAt, customBaseURL, appendV1Suffix
        case imageEndpointMode, imageEndpointResolved, customUserAgent, azureMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        let typeRaw = try c.decode(String.self, forKey: .providerType)
        providerType = ProviderType.decoded(typeRaw)
        unknownProviderTypeRaw = (providerType == .unsupported) ? typeRaw : nil
        credentialType = try c.decode(ProviderCredential.self, forKey: .credentialType)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        customBaseURL = try c.decodeIfPresent(String.self, forKey: .customBaseURL)
        appendV1Suffix = try c.decodeIfPresent(Bool.self, forKey: .appendV1Suffix) ?? true
        imageEndpointMode = (try? c.decodeIfPresent(ImageEndpointMode.self, forKey: .imageEndpointMode)) ?? .auto
        imageEndpointResolved = try? c.decodeIfPresent(ImageEndpointMode.self, forKey: .imageEndpointResolved)
        customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent)
        azureMode = (try? c.decodeIfPresent(Bool.self, forKey: .azureMode)) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(unknownProviderTypeRaw ?? providerType.rawValue, forKey: .providerType)
        try c.encode(credentialType, forKey: .credentialType)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(customBaseURL, forKey: .customBaseURL)
        try c.encode(appendV1Suffix, forKey: .appendV1Suffix)
        try c.encode(imageEndpointMode, forKey: .imageEndpointMode)
        try c.encodeIfPresent(imageEndpointResolved, forKey: .imageEndpointResolved)
        try c.encodeIfPresent(customUserAgent, forKey: .customUserAgent)
        if azureMode { try c.encode(azureMode, forKey: .azureMode) }
    }

    /// Returns customUserAgent if non-nil and non-empty (trimmed), otherwise nil.
    var effectiveCustomUserAgent: String? {
        guard let ua = customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !ua.isEmpty else { return nil }
        return ua
    }

    /// Whether this instance should expose / inject a custom User-Agent.
    var supportsCustomUserAgent: Bool {
        guard effectiveCustomBaseURL != nil else { return false }
        switch providerType {
        case .openAI, .openAIResponses, .openRouter, .xAI, .kimiCode, .anthropic:
            return true
        case .gemini, .antigravity, .githubCopilot, .unsupported:
            return false
        }
    }


    /// Whether this instance is served by the dedicated OpenCode Go channel (`OpenCodeChannel`).
    var isOpenCodeChannel: Bool {
        switch providerType {
        case .openAI, .openAIResponses, .openRouter, .xAI, .kimiCode, .githubCopilot:
            return OpenCodeChannel.looksLikeOpenCodeBaseURL(effectiveCustomBaseURL)
        case .anthropic, .gemini, .antigravity, .unsupported:
            return false
        }
    }

    /// Whether the Azure toggle applies to this instance - only OpenAI / OpenAI-Responses instances using
    /// an API key (Azure auths with an api-key header).
    var supportsAzureMode: Bool {
        (providerType == .openAI || providerType == .openAIResponses) && credentialType == .apiKey
    }

    /// Returns customBaseURL if non-nil and non-empty, otherwise nil.
    var effectiveCustomBaseURL: String? {
        guard let url = customBaseURL, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the base URL to use for API requests.
    func resolvedBaseURL(default defaultBase: String) -> (url: String, appendV1: Bool) {
        guard let custom = effectiveCustomBaseURL else {
            return (normalizeV1(defaultBase), true)
        }
        if appendV1Suffix {
            return (normalizeV1(custom), true)
        } else {
            return (custom, false)
        }
    }

    private func normalizeV1(_ s: String) -> String {
        var r = s
        if r.hasSuffix("/v1/") { r = String(r.dropLast(4)) }
        else if r.hasSuffix("/v1") { r = String(r.dropLast(3)) }
        if r.hasSuffix("/") { r = String(r.dropLast()) }
        return r
    }

    /// Keychain service name for storing this instance's API key.
    var keychainService: String {
        "com.psyche.app.provider.\(id)"
    }

    /// Whether this provider type's image-output models flow through OpenAIProvider (and therefore can be
    /// routed via /v1/images/generations vs /v1/chat/completions).
    var supportsImageEndpointSetting: Bool {
        switch providerType {
        case .openAI, .openAIResponses, .openRouter, .xAI, .kimiCode:
            return true
        default:
            return false
        }
    }

    /// Whether an EMPTY API key is a valid configuration for this instance.
    var allowsEmptyAPIKey: Bool {
        guard credentialType == .apiKey,
              let base = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty else { return false }
        switch providerType {
        case .openAI, .openAIResponses, .anthropic:
            return true
        default:
            return false
        }
    }

    /// Whether this instance currently has any usable credential - an API key, a manual OAuth token, or a
    /// stored per-provider OAuth token.
    var hasAnyCredential: Bool {
        ProviderCredentialCache.shared.value(for: id) { self.computeHasAnyCredential() }
    }

    /// The uncached credential probe.
    func computeHasAnyCredential() -> Bool {
        if allowsEmptyAPIKey { return true }
        if ProviderKeychainHelper.loadAPIKey(instanceId: id, caller: "hasAnyCredential")?.isEmpty == false {
            return true
        }
        if ProviderKeychainHelper.loadOAuthString(
            instanceId: id, account: "manual-oauth-token", caller: "hasAnyCredential"
        )?.isEmpty == false {
            return true
        }
        if ProviderKeychainHelper.oauthNeedsReauth(instanceId: id) { return false }
        switch providerType {
        case .anthropic:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: ClaudeTokenStorage.self, caller: "hasAnyCredential"
            ) != nil
        case .gemini:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: GeminiTokenStorage.self, caller: "hasAnyCredential"
            ) != nil
        case .openAI, .openAIResponses:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: CodexTokenStorage.self, caller: "hasAnyCredential"
            ) != nil
        case .xAI:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: XAITokenStorage.self, caller: "hasAnyCredential"
            ) != nil
        case .kimiCode:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: KimiTokenStorage.self, caller: "hasAnyCredential"
            ) != nil
        case .githubCopilot:
            return ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: CopilotTokenStorage.self, caller: "hasAnyCredential"
            )?.githubToken.isEmpty == false
        case .antigravity:
            guard let storage = ProviderKeychainHelper.loadOAuthToken(
                instanceId: id, as: AntigravityTokenStorage.self, caller: "hasAnyCredential"
            ) else {
                return false
            }
            return storage.isUsable
        case .openRouter, .unsupported:
            return false
        }
    }
}

/// L2 credential cache: memoizes `hasAnyCredential` per instanceId, negatives included.
final class ProviderCredentialCache: @unchecked Sendable {
    static let shared = ProviderCredentialCache()

    /// Backstop TTL.
    static let ttl: TimeInterval = 15

    private let lock = NSLock()
    private var entries: [String: (value: Bool, at: Date)] = [:]

    private init() {}

    /// Return the cached result if fresh, otherwise compute via `probe`, store, and return.
    func value(for instanceId: String, probe: () -> Bool) -> Bool {
        let now = Date()
        lock.lock()
        if let e = entries[instanceId], now.timeIntervalSince(e.at) < Self.ttl {
            lock.unlock()
            return e.value
        }
        lock.unlock()

        let fresh = probe()

        lock.lock()
        entries[instanceId] = (fresh, now)
        lock.unlock()
        return fresh
    }

    /// Drop one instance's cached result - call after any credential write for it.
    func invalidate(_ instanceId: String) {
        lock.lock()
        entries.removeValue(forKey: instanceId)
        lock.unlock()
    }

    /// Drop everything - foreground backstop, and the Keychain iCloud-sync hook (a sync event carries no
    /// instanceId, so the safe move is a full clear).
    func invalidateAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}
