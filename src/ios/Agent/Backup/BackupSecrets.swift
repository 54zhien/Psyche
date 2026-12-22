import Foundation

private let logger = AppLogger(category: "Backup")

/// The credential section of a backup package (docs/backup-restore-design.md §5.4).
// BEGIN BackupSecretsShape
struct BackupSecrets: Codable {
    var v: Int = 1
    var providers: [ProviderSecret] = []
    var envVars: [EnvVarSecret] = []
    var mcpOAuth: [MCPOAuthSecret] = []

    init() {}

    /// Tolerant per §2.2 rule 2: a missing section is empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
        providers = try c.decodeIfPresent([ProviderSecret].self, forKey: .providers) ?? []
        envVars = try c.decodeIfPresent([EnvVarSecret].self, forKey: .envVars) ?? []
        mcpOAuth = try c.decodeIfPresent([MCPOAuthSecret].self, forKey: .mcpOAuth) ?? []
    }

    /// One provider instance's credentials.
    struct ProviderSecret: Codable {
        let instanceId: String
        /// Carried for human/debug legibility and to help a cross-platform importer match instances; not a
        /// secret.
        let label: String?
        let providerType: String?
        var apiKey: String?
        var manualOAuthToken: String?
        /// The structured OAuth login blob (access + refresh + expiry), JSON-encoded then base64'd - matching
        /// both platforms' `oauthToken`.
        var oauthToken: String?
        var oauthEmail: String?
        var oauthGcpProject: String?

        var isEmpty: Bool {
            apiKey == nil && manualOAuthToken == nil && oauthToken == nil
                && oauthEmail == nil && oauthGcpProject == nil
        }
    }

    struct EnvVarSecret: Codable {
        /// The variable name, e.g.
        let name: String
        /// base64 of the value's UTF-8 bytes.
        let value: String
    }

    struct MCPOAuthSecret: Codable {
        let serverId: String
        /// base64 of the JSON token blob.
        let token: String
        /// base64 of the client secret, when one was issued.
        var clientSecret: String?
    }
}
// END BackupSecretsShape

/// Reads credentials out of the Keychain and assembles the §5.4 structure.
enum BackupSecretsCollector {

    /// Assemble the credential section for the given provider instances.
    @MainActor
    static func collect(instances: [ProviderInstance]) -> BackupSecrets {
        var out = BackupSecrets()

        for instance in instances {
            var secret = BackupSecrets.ProviderSecret(
                instanceId: instance.id,
                label: instance.label,
                providerType: instance.providerType.rawValue)

            if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) {
                secret.apiKey = b64(key)
            }
            if let manual = ProviderKeychainHelper.loadOAuthString(
                instanceId: instance.id, account: "manual-oauth-token") {
                secret.manualOAuthToken = b64(manual)
            }
            if let blob = oauthTokenBlob(for: instance) {
                secret.oauthToken = blob.base64EncodedString()
            }
            if instance.providerType == .gemini {
                if let email = ProviderKeychainHelper.loadOAuthString(
                    instanceId: instance.id, account: "oauth-email") {
                    secret.oauthEmail = b64(email)
                }
                if let project = ProviderKeychainHelper.loadOAuthString(
                    instanceId: instance.id, account: "oauth-gcp-project") {
                    secret.oauthGcpProject = b64(project)
                }
            }

            if !secret.isEmpty { out.providers.append(secret) }
        }

        for entry in EnvVarStore.shared.entries {
            guard let value = EnvVarStore.loadValueSync(forKey: entry.key), !value.isEmpty
            else { continue }
            out.envVars.append(.init(name: entry.key, value: b64(value)))
        }

        for server in MCPStore.shared.servers {
            guard let tokens = MCPOAuthController.tokens(server: server.id),
                  let data = try? JSONEncoder().encode(tokens) else { continue }
            var item = BackupSecrets.MCPOAuthSecret(
                serverId: server.id, token: data.base64EncodedString())
            if let cs = MCPOAuthController.clientSecret(server: server.id), !cs.isEmpty {
                item.clientSecret = b64(cs)
            }
            out.mcpOAuth.append(item)
        }

        logger.info("[Backup] secrets collected providers=\(out.providers.count) envVars=\(out.envVars.count) mcpOAuth=\(out.mcpOAuth.count)")
        return out
    }

    @MainActor
    private static func oauthTokenBlob(for instance: ProviderInstance) -> Data? {
        let id = instance.id
        switch instance.providerType {
        case .anthropic:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: ClaudeTokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .openAI:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: CodexTokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .gemini:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: GeminiTokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .xAI:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: XAITokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .kimiCode:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: KimiTokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .githubCopilot:
            return ProviderKeychainHelper.loadOAuthToken(instanceId: id, as: CopilotTokenStorage.self)
                .flatMap { try? JSONEncoder().encode($0) }
        case .antigravity, .openAIResponses, .openRouter, .unsupported:
            return nil
        }
    }

    private static func b64(_ s: String) -> String {
        Data(s.utf8).base64EncodedString()
    }
}
