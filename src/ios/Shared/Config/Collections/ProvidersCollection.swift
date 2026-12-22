import Foundation

/// Exposes ProviderInstance fields under `providers.<id>.
@MainActor
struct ProvidersCollection: ConfigCollection {
    let basePath = "providers"
    let displayName = "LLM provider instances"
    let description = "Configured provider accounts (Anthropic, OpenAI, …). Credentials can be written but are never read back."
    let addable = true
    let removable = false
    let risk: ConfigRisk = .sensitive
    let addPayloadSchema: ConfigValueSchema = .json

    func childIds() -> [String] {
        ProviderConfigStore.shared.config.instances.map(\.id)
    }

    func fields(for id: String) -> [ConfigField] {
        guard ProviderConfigStore.shared.config.instances.contains(where: { $0.id == id }) else {
            return []
        }
        return [
            providerType(for: id),
            credentialType(for: id),
            label(for: id),
            enabled(for: id),
            customBaseURL(for: id),
            customUserAgent(for: id),
            appendV1Suffix(for: id),
            imageEndpointMode(for: id),
            apiKeyField(for: id),
            HiddenField(
                path: "providers.\(id).oauthToken",
                displayName: "OAuth Token",
                description: "Hidden — managed by the in-app OAuth login flow.",
                reason: "OAuth tokens are never exposed to psyche-config"
            ),
        ]
    }

    // MARK: - Add

    /// Create a new provider instance.
    func add(_ payload: ConfigValue) throws -> String {
        guard case .object(let dict) = payload else {
            throw ConfigError.invalidValue("Expected a JSON object")
        }
        guard case .string(let typeRaw)? = dict["providerType"], !typeRaw.isEmpty else {
            throw ConfigError.invalidValue("`providerType` is required (e.g. \"openAI\", \"anthropic\")")
        }
        guard let providerType = ProviderType(rawValue: typeRaw) else {
            let valid = ProviderType.allCases.map(\.rawValue).joined(separator: ", ")
            throw ConfigError.invalidValue("Unknown providerType \"\(typeRaw)\". Valid: \(valid)")
        }
        guard case .string(let label)? = dict["label"], !label.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ConfigError.invalidValue("`label` is required")
        }

        let store = ProviderConfigStore.shared
        if store.config.instances.contains(where: { $0.label == label }) {
            throw ConfigError.invalidValue("A provider labelled \"\(label)\" already exists")
        }

        var resolvedKey: String? = nil
        if case .string(let rawKey)? = dict["apiKey"], !rawKey.isEmpty {
            resolvedKey = try Self.resolveSecret(rawKey)
        }

        var customBaseURL: String? = nil
        if case .string(let s)? = dict["customBaseURL"], !s.isEmpty { customBaseURL = s }

        var appendV1Suffix = true
        if case .bool(let b)? = dict["appendV1Suffix"] { appendV1Suffix = b }

        var imageEndpointMode: ImageEndpointMode = .auto
        if case .string(let s)? = dict["imageEndpointMode"], let m = ImageEndpointMode(rawValue: s) {
            imageEndpointMode = m
        }

        let instance = ProviderInstance(
            label: label,
            providerType: providerType,
            credentialType: .apiKey,
            customBaseURL: customBaseURL,
            appendV1Suffix: appendV1Suffix,
            imageEndpointMode: imageEndpointMode
        )

        if let key = resolvedKey {
            ProviderKeychainHelper.saveAPIKey(key, instanceId: instance.id)
        }
        store.addInstance(instance)
        return instance.id
    }

    func remove(id: String) throws {
        throw ConfigError.permissionDenied(
            reason: "Removing a provider may orphan its models/groups and break later tool calls — use the Settings UI"
        )
    }

    /// Resolve a credential string: a `$$VAR` reference is expanded from the App environment variables
    /// (reusing the existing EnvVarStore); anything else is treated as a literal secret.
    static func resolveSecret(_ raw: String) throws -> String {
        guard raw.hasPrefix("$$") else { return raw }
        let name = String(raw.dropFirst(2))
        guard !name.isEmpty else {
            throw ConfigError.invalidValue("`$$` reference is missing a variable name")
        }
        guard let value = EnvVarStore.loadValueSync(forKey: name), !value.isEmpty else {
            throw ConfigError.invalidValue("Environment variable \"\(name)\" is not set — create it in Settings → Environment Variables first")
        }
        guard EnvVarStore.isKeyEnabledSync(name) else {
            let warning = "$$\(name) refers to a disabled environment variable, so it resolved to an empty value. Enable it in Settings → Environment Variables and set this again to use it."
            AppLogger(category: "EnvVarRef").warning("[EnvVarRef] \(warning)")
            ConfigWriteWarnings.add(warning)
            return ""
        }
        return value
    }

    // MARK: [T-config-readable] Readable descriptions

    let readableSubjectFormat = "Provider “%1$@” – %2$@"

    func entityLabel(id: String) -> String? {
        ConfigRefResolver.instanceLabel(id)
    }

    static let imageModeLabels: [String: String] = [
        "auto": "Automatic",
        "images_generations": "Images API",
        "chat_completions": "Chat Completions",
    ]

    /// The payload is already masked: `apiKey` is either "••• (hidden)" or a `$$VAR` reference.
    func readableForAdd(_ payload: RedactedConfigValue) -> [ReadableLine] {
        guard case .object(let d) = payload.value else { return [] }
        let label: String = { if case .string(let s)? = d["label"] { return s }; return "?" }()
        let type: ReadableArg = {
            if case .string(let t)? = d["providerType"], let pt = ProviderType(rawValue: t) { return .text(pt.displayName) }
            if case .string(let t)? = d["providerType"] { return .text(t) }
            return .text("?")
        }()
        var lines = [ReadableLine("Add provider “%1$@” (%2$@)", [.text(label), type])]
        if case .string(let k)? = d["apiKey"], !k.isEmpty {
            if k.hasPrefix("$$"), k.count > 2 {
                lines.append(ReadableLine("API key from the environment variable $%@", [.text(String(k.dropFirst(2)))]))
            } else {
                lines.append(ReadableLine("API key provided (value hidden)"))
            }
        } else {
            lines.append(ReadableLine("No API key yet"))
        }
        if case .string(let u)? = d["customBaseURL"], !u.isEmpty {
            lines.append(ReadableLine("Base URL: %@", [.text(ReadableCore.safeURL(u))]))
        }
        return lines
    }

    /// Not reachable today (`removable = false`); kept so the text is right if removal is ever allowed.
    func readableForRemove(id: String) -> [ReadableLine] {
        guard let label = ConfigRefResolver.instanceLabel(id) else { return [] }
        let models = ProviderConfigStore.shared.config.modelEntries.filter { $0.providerInstanceId == id }.count
        return [ReadableLine("Delete provider “%1$@” and its %2$@ models", [.text(label), .text("\(models)")])]
    }

    // MARK: Field factories

    private func instance(_ id: String) -> ProviderInstance? {
        ProviderConfigStore.shared.config.instances.first(where: { $0.id == id })
    }

    private func mutate(_ id: String, _ apply: (inout ProviderInstance) -> Void) throws {
        guard var inst = instance(id) else {
            throw ConfigError.unknownPath("providers.\(id)")
        }
        apply(&inst)
        ProviderConfigStore.shared.updateInstance(inst)
    }

    /// Write-only credential field: writing accepts a literal secret or a `$$ENV` reference (resolved to
    /// the real value, then stored in Keychain); reading always returns permission_denied.
    private func apiKeyField(for id: String) -> ConfigField {
        WriteOnlySecretField(
            path: "providers.\(id).apiKey",
            displayName: "API Key",
            description: "Write a literal API key or a `$$ENV_VAR` reference (resolved at write time). Cannot be read back.",
            readDenyReason: "API keys are never exposed to psyche-config",
            writer: { v in
                guard case .string(let raw) = v else {
                    throw ConfigError.typeMismatch(expected: "string")
                }
                guard instance(id) != nil else { throw ConfigError.unknownPath("providers.\(id)") }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw ConfigError.invalidValue("API key cannot be empty")
                }
                let resolved = try Self.resolveSecret(trimmed)
                ProviderKeychainHelper.saveAPIKey(resolved, instanceId: id)
                try? mutate(id) { _ in }
            }
        )
    }

    private func providerType(for id: String) -> ConfigField {
        ReadOnlyField(
            path: "providers.\(id).providerType",
            displayName: "Provider type",
            description: "Anthropic / OpenAI / Gemini / OpenRouter / OpenAI-compatible / Anthropic-compatible.",
            valueSchema: .string(),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(inst.providerType.rawValue)
            }
        )
    }

    private func credentialType(for id: String) -> ConfigField {
        ReadOnlyField(
            path: "providers.\(id).credentialType",
            displayName: "Credential type",
            description: "API key vs OAuth.",
            valueSchema: .string(),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(String(describing: inst.credentialType))
            }
        )
    }

    private func label(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).label",
            displayName: "Label",
            description: "User-facing nickname for this instance.",
            valueSchema: .string(maxLength: 200),
            risk: .normal, revertable: true,
            readable: ConfigReadable(.text()),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(inst.label)
            },
            writer: { [self] v in
                guard case .string(let s) = v else { throw ConfigError.typeMismatch(expected: "string") }
                try mutate(id) { $0.label = s }
            }
        )
    }

    private func enabled(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).isEnabled",
            displayName: "Enabled",
            description: "When false, the instance is excluded from agent calls.",
            valueSchema: .bool,
            risk: .sensitive, revertable: true,
            readable: ConfigReadable(.bool(on: "Enabled", off: "Disabled"), label: "Status"),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .bool(inst.isEnabled)
            },
            writer: { [self] v in
                guard case .bool(let b) = v else { throw ConfigError.typeMismatch(expected: "bool") }
                try mutate(id) { $0.isEnabled = b }
            }
        )
    }

    private func customBaseURL(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).customBaseURL",
            displayName: "Custom base URL",
            description: "Override the default API endpoint. Empty string = use default.",
            valueSchema: .string(maxLength: 1000),
            risk: .sensitive, revertable: true,
            readable: ConfigReadable(.url()),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(inst.customBaseURL ?? "")
            },
            writer: { [self] v in
                guard case .string(let s) = v else { throw ConfigError.typeMismatch(expected: "string") }
                try mutate(id) {
                    $0.customBaseURL = s.isEmpty ? nil : s
                    $0.imageEndpointResolved = nil
                }
            }
        )
    }

    private func customUserAgent(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).customUserAgent",
            displayName: "Custom User-Agent",
            description: "Override the outbound User-Agent header. Empty string = use default.",
            valueSchema: .string(maxLength: 256),
            risk: .normal, revertable: true,
            readable: ConfigReadable(.text(preview: 60, empty: "Default")),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(inst.customUserAgent ?? "")
            },
            writer: { [self] v in
                guard case .string(let s) = v else { throw ConfigError.typeMismatch(expected: "string") }
                guard let inst = instance(id) else { throw ConfigError.invalidValue("Provider not found") }
                guard inst.credentialType == .apiKey else {
                    throw ConfigError.invalidValue("Custom User-Agent is only supported for third-party API-key providers. OAuth providers (Anthropic/Codex) use their own authentication UA and cannot be overridden.")
                }
                try mutate(id) {
                    $0.customUserAgent = s.isEmpty ? nil : s
                }
            }
        )
    }

    private func appendV1Suffix(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).appendV1Suffix",
            displayName: "Append /v1 suffix",
            description: "When false, the custom base URL is treated as already-versioned.",
            valueSchema: .bool,
            risk: .normal, revertable: true,
            readable: ConfigReadable(.bool()),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .bool(inst.appendV1Suffix)
            },
            writer: { [self] v in
                guard case .bool(let b) = v else { throw ConfigError.typeMismatch(expected: "bool") }
                try mutate(id) {
                    $0.appendV1Suffix = b
                    $0.imageEndpointResolved = nil
                }
            }
        )
    }

    private func imageEndpointMode(for id: String) -> ConfigField {
        ClosureField(
            path: "providers.\(id).imageEndpointMode",
            displayName: "Image endpoint mode",
            description: "auto / images_generations / chat_completions.",
            valueSchema: .stringEnum(ImageEndpointMode.allCases.map(\.rawValue)),
            risk: .normal, revertable: true,
            readable: ConfigReadable(.enumLabels(Self.imageModeLabels)),
            reader: { [self] in
                guard let inst = instance(id) else { return .null }
                return .string(inst.imageEndpointMode.rawValue)
            },
            writer: { [self] v in
                guard case .string(let s) = v,
                      let mode = ImageEndpointMode(rawValue: s) else {
                    throw ConfigError.invalidValue("Unknown image endpoint mode")
                }
                try mutate(id) {
                    $0.imageEndpointMode = mode
                    $0.imageEndpointResolved = nil
                }
            }
        )
    }
}
