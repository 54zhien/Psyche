import XCTest
@testable import Psyche

final class BackupCredentialScopeTests: XCTestCase {
    func testScopeOnlyIncludesSelectedCategories() {
        let scope = BackupCredentialScope(categories: [.environmentVariables], includeCredentials: true)
        XCTAssertTrue(scope.environment)
        XCTAssertFalse(scope.providers)
        XCTAssertFalse(scope.mcp)
        let sanitized = BackupCredentialScope(categories: Set(BackupCategory.backupable), includeCredentials: false)
        XCTAssertFalse(sanitized.environment)
        XCTAssertFalse(sanitized.providers)
        XCTAssertFalse(sanitized.mcp)
    }

    func testProviderRedactionRemovesFreeFormRequestCredentials() throws {
        var config = ProviderConfig.empty
        let instance = ProviderInstance(label: "Proxy", providerType: .openAI, credentialType: .apiKey,
                                        customBaseURL: "https://example.org/?token=secret",
                                        customUserAgent: "secret-agent")
        config.instances = [instance]
        let model = LLMModel(id: "model", displayName: "Model", provider: "openAI")
        config.modelEntries = [ModelEntry(providerInstanceId: instance.id, model: model,
            overrides: ModelOverrides(customHeaders: ["Authorization": "secret-header"],
                                      extraBodyParams: ["token": "secret-body"]))]
        let clean = BackupCredentialScope.redactedProviderConfig(config)
        XCTAssertNil(clean.instances[0].customBaseURL)
        XCTAssertNil(clean.instances[0].customUserAgent)
        XCTAssertFalse(clean.instances[0].isEnabled)
        XCTAssertNil(clean.modelEntries[0].overrides.customHeaders)
        XCTAssertNil(clean.modelEntries[0].overrides.extraBodyParams)
    }

    func testMCPRedactionDropsAllTransportFields() throws {
        let raw: [String: Any] = ["mcpServers": ["server": [
            "url": "https://example.org/secret", "headers": ["Authorization": "secret"],
            "command": "secret-command", "args": ["secret-arg"], "env": ["TOKEN": "secret"],
            "oauth": ["clientId": "secret"], "enabled": true, "note": "example",
            "futureSecret": "secret"
        ]]]
        let clean = try BackupCredentialScope.redactedMCP(raw)
        let server = try XCTUnwrap((clean["mcpServers"] as? [String: [String: Any]])?["server"])
        XCTAssertEqual(server["enabled"] as? Bool, false)
        for key in ["url", "headers", "command", "args", "env", "oauth", "futureSecret"] {
            XCTAssertNil(server[key], key)
        }
    }

    func testExportRequiresPassphraseForCredentials() {
        XCTAssertTrue(BackupCredentialScope.requiresPassphrase(categories: [.providers], includeCredentials: true))
        XCTAssertTrue(BackupCredentialScope.requiresPassphrase(categories: [.mcpServers], includeCredentials: true))
        XCTAssertFalse(BackupCredentialScope.requiresPassphrase(categories: [.providers], includeCredentials: false))
        XCTAssertFalse(BackupCredentialScope.requiresPassphrase(categories: [.chats], includeCredentials: true))
    }

    func testExporterRejectsUnencryptedCredentialExports() async {
        for category in [BackupCategory.providers, .mcpServers, .environmentVariables] {
            do {
                _ = try await BackupExporter().export(options: .init(categories: [category]))
                XCTFail("An unencrypted credential export must be refused")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("passphrase"))
            }
        }
    }

    @MainActor
    func testLegacySecretsAndMismatchedProviderConfiguration() throws {
        let legacy = Data(#"{"v":1,"envVars":[{"name":"TOKEN","value":"YQ=="}]}"#.utf8)
        let decoded = try JSONDecoder().decode(BackupSecrets.self, from: legacy)
        XCTAssertNil(decoded.providerConfig)
        XCTAssertEqual(decoded.envVars.first?.name, "TOKEN")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var original = ProviderConfig.empty
        original.instances = [ProviderInstance(label: "A", providerType: .openAI,
                                               credentialType: .apiKey, customBaseURL: "https://example.org")]
        var secrets = BackupSecrets()
        secrets.providerConfig = try BackupCredentialScope.providerData(original).base64EncodedString()
        try JSONEncoder().encode(secrets).write(to: root.appendingPathComponent("secrets.json"))
        let clean = BackupCredentialScope.redactedProviderConfig(original)
        let restored = try BackupSecretsImporter.providerConfig(from: root, publicConfig: clean)
        XCTAssertEqual(restored.instances.first?.customBaseURL, "https://example.org")
        XCTAssertThrowsError(try BackupSecretsImporter.providerConfig(from: root, publicConfig: .empty))
    }
}
