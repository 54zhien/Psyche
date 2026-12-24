import Foundation

private let logger = AppLogger(category: "Backup")

/// Writes a package's credential section back into the Keychain
/// (docs/backup-restore-design.md §5.4).
///
/// [T-ios-backup-credential-restore] Before this existed, `secrets.json` was
/// collected, base64'd, encrypted, decrypted on restore — and then **discarded**,
/// because nothing read it. The restore UI meanwhile said providers "may need
/// to be re-authenticated if their tokens have expired", when in truth they
/// always did. That is precisely the "provider list intact, every request 401"
/// half-restored state design §3.3 merged Providers+Credentials to prevent, and
/// it made device migration — the feature's primary purpose — silently fail.
///
/// Merge semantics match every other category (§8.2): a credential already
/// present locally is NOT overwritten. Restoring an old backup must not clobber
/// a key the user has since rotated; the local value is the newer one by
/// definition, since the backup is a snapshot of the past.
enum BackupSecretsImporter {

    struct Result {
        var providersRestored = 0
        var providersSkippedExisting = 0
        var envVarsRestored = 0
        var envVarsSkippedExisting = 0
        var mcpOAuthRestored = 0
        var mcpOAuthSkippedExisting = 0

        var total: Int { providersRestored + envVarsRestored + mcpOAuthRestored }
    }

    /// [T-envvar-backup-values] Write environment variable VALUES from a
    /// package's secrets.json, never overwriting a value already present.
    ///
    /// Called from the Environment Variables category itself, BEFORE it
    /// creates the variables. The values used to be applied only by the
    /// Providers category's credential pass, so restoring Environment
    /// Variables without Providers (or a package that has only that category,
    /// e.g. from the Android export) created every variable with an EMPTY
    /// value. With both categories selected it worked only because Providers
    /// happens to run first. Running it twice is harmless: the second pass
    /// finds the values present and keeps them.
    @MainActor
    @discardableResult
    static func restoreEnvVarValues(from root: URL, allowedNames: Set<String>) -> (restored: Int, kept: Int) {
        guard let secrets = read(from: root) else { return (0, 0) }
        let existing = Set(EnvVarStore.shared.entries.map(\.key))
        return restoreEnvVarValues(secrets.envVars.filter {
            allowedNames.contains($0.name) && !existing.contains($0.name)
        })
    }

    @MainActor
    private static func restoreEnvVarValues(_ envVars: [BackupSecrets.EnvVarSecret]) -> (restored: Int, kept: Int) {
        var restored = 0, kept = 0
        for e in envVars {
            guard let value = decode(e.value) else { continue }
            if EnvVarStore.loadValueSync(forKey: e.name) == nil {
                EnvVarStore.saveValueSync(value, forKey: e.name)
                restored += 1
            } else {
                kept += 1
            }
        }
        return (restored, kept)
    }

    /// Read `secrets.json` from an unpacked package root and apply it.
    ///
    /// Returns nil when the package carries no credential section at all —
    /// which is the normal case for a "share copy" export (§3.3).
    @MainActor
    static func read(from root: URL) -> BackupSecrets? {
        let url = root.appendingPathComponent("secrets.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let secrets = try? JSONDecoder().decode(BackupSecrets.self, from: data) else {
            logger.error("[Restore] secrets.json present but unreadable — credentials NOT restored")
            return nil
        }
        return secrets
    }

    /// New packages keep free-form provider fields in the encrypted section.
    /// Legacy packages have no such field and retain their original config.
    @MainActor
    static func providerConfig(from root: URL, publicConfig: ProviderConfig) throws -> ProviderConfig {
        guard let encoded = read(from: root)?.providerConfig else { return publicConfig }
        guard let data = Data(base64Encoded: encoded) else {
            throw BackupError.writeFailed("Invalid provider credentials", underlying: nil)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let original = try decoder.decode(ProviderConfig.self, from: data)
        guard try BackupCredentialScope.providerData(BackupCredentialScope.redactedProviderConfig(original))
                == BackupCredentialScope.providerData(publicConfig) else {
            throw BackupError.writeFailed("Provider credentials do not match this backup", underlying: nil)
        }
        return original
    }

    @MainActor
    static func mcpConfig(from root: URL, publicConfig: [String: Any]) throws -> [String: Any] {
        guard let encoded = read(from: root)?.mcpConfig else { return publicConfig }
        guard let data = Data(base64Encoded: encoded),
              let original = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              try BackupCredentialScope.canonicalJSON(BackupCredentialScope.redactedMCP(original))
                == BackupCredentialScope.canonicalJSON(publicConfig) else {
            throw BackupError.writeFailed("MCP credentials do not match this backup", underlying: nil)
        }
        return original
    }

    /// Restore only credentials belonging to the selected provider records.
    @MainActor
    static func restoreProviders(from root: URL, instanceIds: Set<String>) -> Result? {
        guard let secrets = read(from: root) else { return nil }

        var result = Result()

        for p in secrets.providers where instanceIds.contains(p.instanceId) {
            var wrote = false
            // Each field is independent: an instance may carry an apiKey, an
            // OAuth blob, or both, and a missing one must not block the others.
            if let b64 = p.apiKey, let value = decode(b64) {
                if ProviderKeychainHelper.loadAPIKey(instanceId: p.instanceId) == nil {
                    ProviderKeychainHelper.saveAPIKey(value, instanceId: p.instanceId)
                    wrote = true
                } else {
                    result.providersSkippedExisting += 1
                }
            }
            if let b64 = p.manualOAuthToken, let value = decode(b64),
               ProviderKeychainHelper.loadOAuthString(
                   instanceId: p.instanceId, account: "manual-oauth-token") == nil {
                ProviderKeychainHelper.saveOAuthString(
                    value, instanceId: p.instanceId, account: "manual-oauth-token")
                wrote = true
            }
            if let b64 = p.oauthEmail, let value = decode(b64),
               ProviderKeychainHelper.loadOAuthString(
                   instanceId: p.instanceId, account: "oauth-email") == nil {
                ProviderKeychainHelper.saveOAuthString(
                    value, instanceId: p.instanceId, account: "oauth-email")
                wrote = true
            }
            if let b64 = p.oauthGcpProject, let value = decode(b64),
               ProviderKeychainHelper.loadOAuthString(
                   instanceId: p.instanceId, account: "oauth-gcp-project") == nil {
                ProviderKeychainHelper.saveOAuthString(
                    value, instanceId: p.instanceId, account: "oauth-gcp-project")
                wrote = true
            }
            if let b64 = p.oauthBaseURL, let value = decode(b64),
               ProviderKeychainHelper.loadOAuthString(
                   instanceId: p.instanceId, account: "oauth-base-url") == nil {
                ProviderKeychainHelper.saveOAuthString(
                    value, instanceId: p.instanceId, account: "oauth-base-url")
                wrote = true
            }
            // The structured OAuth blob is stored under a per-provider-type
            // Codable. It is written back as raw JSON under the same Keychain
            // account, so the importer doesn't have to switch on every provider
            // type (and stays correct when a new one is added).
            if let b64 = p.oauthToken, let raw = Data(base64Encoded: b64) {
                if ProviderKeychainHelper.loadRawOAuthToken(instanceId: p.instanceId) == nil {
                    ProviderKeychainHelper.saveRawOAuthToken(raw, instanceId: p.instanceId)
                    wrote = true
                }
            }
            if wrote { result.providersRestored += 1 }
        }

        return result
    }

    @MainActor
    static func restoreMCP(from root: URL, serverIds: Set<String>) -> Result? {
        guard let secrets = read(from: root) else { return nil }
        var result = Result()
        for m in secrets.mcpOAuth where serverIds.contains(m.serverId) {
            var wrote = false
            if let encoded = m.token {
                if MCPOAuthController.tokens(server: m.serverId) == nil,
                   let raw = Data(base64Encoded: encoded),
                   let tokens = try? JSONDecoder().decode(
                       MCPOAuthController.StoredTokens.self, from: raw) {
                    MCPOAuthController.restoreTokens(tokens, server: m.serverId)
                    wrote = true
                } else {
                    result.mcpOAuthSkippedExisting += 1
                }
            }
            if let b64 = m.clientSecret, let secret = decode(b64),
               MCPOAuthController.clientSecret(server: m.serverId) == nil {
                MCPOAuthController.setClientSecret(secret, server: m.serverId)
                wrote = true
            }
            if wrote { result.mcpOAuthRestored += 1 }
        }

        return result
    }

    private static func decode(_ b64: String) -> String? {
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
