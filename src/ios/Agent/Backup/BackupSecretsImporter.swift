import Foundation

private let logger = AppLogger(category: "Backup")

/// Writes a package's credential section back into the Keychain (docs/backup-restore-design.md §5.4).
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

    /// Write environment variable VALUES from a package's secrets.json, never overwriting a value already
    /// present.
    @MainActor
    @discardableResult
    static func restoreEnvVarValues(from root: URL) -> (restored: Int, kept: Int) {
        let url = root.appendingPathComponent("secrets.json")
        guard let data = try? Data(contentsOf: url),
              let secrets = try? JSONDecoder().decode(BackupSecrets.self, from: data) else {
            return (0, 0)
        }
        return restoreEnvVarValues(secrets.envVars)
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
    @MainActor
    static func restore(from root: URL) -> Result? {
        let url = root.appendingPathComponent("secrets.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let secrets = try? JSONDecoder().decode(BackupSecrets.self, from: data) else {
            logger.error("[Restore] secrets.json present but unreadable — credentials NOT restored")
            return nil
        }

        var result = Result()

        for p in secrets.providers {
            var wrote = false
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
            if let b64 = p.oauthToken, let raw = Data(base64Encoded: b64) {
                if ProviderKeychainHelper.loadRawOAuthToken(instanceId: p.instanceId) == nil {
                    ProviderKeychainHelper.saveRawOAuthToken(raw, instanceId: p.instanceId)
                    wrote = true
                }
            }
            if wrote { result.providersRestored += 1 }
        }

        let env = restoreEnvVarValues(secrets.envVars)
        result.envVarsRestored = env.restored
        result.envVarsSkippedExisting = env.kept

        for m in secrets.mcpOAuth {
            if MCPOAuthController.tokens(server: m.serverId) == nil,
               let raw = Data(base64Encoded: m.token),
               let tokens = try? JSONDecoder().decode(
                   MCPOAuthController.StoredTokens.self, from: raw) {
                MCPOAuthController.restoreTokens(tokens, server: m.serverId)
                result.mcpOAuthRestored += 1
            } else {
                result.mcpOAuthSkippedExisting += 1
            }
            if let b64 = m.clientSecret, let secret = decode(b64),
               MCPOAuthController.clientSecret(server: m.serverId) == nil {
                MCPOAuthController.setClientSecret(secret, server: m.serverId)
            }
        }

        logger.info("[Restore] credentials: providers=\(result.providersRestored) (kept \(result.providersSkippedExisting)) envVars=\(result.envVarsRestored) mcpOAuth=\(result.mcpOAuthRestored)")
        return result
    }

    private static func decode(_ b64: String) -> String? {
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
