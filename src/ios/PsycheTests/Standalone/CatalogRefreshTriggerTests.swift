//
//  CatalogRefreshTriggerTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ l: String, _ a: Bool, _ e: Bool = true) {
    if a == e { print("  ✅ \(l)") } else { print("  ❌ \(l) — expected \(e), got \(a)"); failures += 1 }
}
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Ported model of the types under test

enum ProviderType: String, CaseIterable {
    case anthropic, gemini, openAI, openAIResponses, antigravity
    case openRouter, xAI, kimiCode, githubCopilot, unsupported

    /// Verbatim from ProviderTypes.swift:76.
    var oauthSupportsModelDiscovery: Bool {
        switch self {
        case .anthropic, .gemini, .antigravity, .openRouter, .xAI, .kimiCode, .githubCopilot:
            return true
        case .openAI:      return false
        case .openAIResponses: return false
        case .unsupported: return false
        }
    }

    /// Whether `builtInModels` is non-empty - only Copilot is deliberately empty.
    var hasBuiltInModels: Bool { self != .githubCopilot && self != .unsupported }
}

enum CredentialType { case apiKey, oauth }

struct Instance {
    var id = UUID().uuidString
    var providerType: ProviderType
    var credentialType: CredentialType
    var customBaseURL: String?
    /// Keychain state, modelled explicitly: nil = no entry at all.
    var storedAPIKey: String?
    var manualOAuthToken: String?

    /// Verbatim from ProviderInstance.swift:260.
    var allowsEmptyAPIKey: Bool {
        guard credentialType == .apiKey,
              let base = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty else { return false }
        switch providerType {
        case .openAI, .openAIResponses, .anthropic: return true
        default: return false
        }
    }

    /// The `allowsEmptyAPIKey` short-circuit at the top of computeHasAnyCredential - the reason these
    /// instances read as configured everywhere else, which is what made refresh's disagreement a bug.
    var hasAnyCredential: Bool {
        if allowsEmptyAPIKey { return true }
        if let k = storedAPIKey, !k.isEmpty { return true }
        if manualOAuthToken != nil { return true }
        return false
    }
}

/// Verbatim from ProviderConfigStore.modelFetchAPIKey.
func modelFetchAPIKey(for instance: Instance) -> String? {
    if let key = instance.storedAPIKey, !key.isEmpty { return key }
    return instance.allowsEmptyAPIKey ? "" : nil
}

/// The OLD behaviour, kept as a witness.
func legacyFetchAPIKey(for instance: Instance) -> String? { instance.storedAPIKey }

/// The `addInstance` OAuth-seed gate, verbatim.
func firesOneShotRefresh(_ instance: Instance) -> Bool {
    guard instance.credentialType == .oauth else {
        return true
    }
    let hasManualToken = instance.manualOAuthToken != nil
    return hasManualToken || instance.providerType.oauthSupportsModelDiscovery
}

/// The OLD gate: manual token or OpenRouter only.
func legacyFiresOneShotRefresh(_ instance: Instance) -> Bool {
    guard instance.credentialType == .oauth else { return true }
    return instance.manualOAuthToken != nil || instance.providerType == .openRouter
}


print("\n[1] OAuth sign-in fires a one-shot catalog refresh")

let xaiOAuth = Instance(providerType: .xAI, credentialType: .oauth)
check("xAI OAuth refreshes after being added", firesOneShotRefresh(xaiOAuth))
check("…which the OLD gate did not (this is GH#265)", legacyFiresOneShotRefresh(xaiOAuth), false)

for t in [ProviderType.xAI, .kimiCode, .antigravity, .anthropic, .gemini, .githubCopilot] {
    check("\(t.rawValue) OAuth refreshes", firesOneShotRefresh(Instance(providerType: t, credentialType: .oauth)))
}
for t in [ProviderType.openAI, .openAIResponses] {
    check("\(t.rawValue) OAuth does NOT refresh (its branch is compiled-in)",
          firesOneShotRefresh(Instance(providerType: t, credentialType: .oauth)), false)
}
check("a manual OAuth token forces a refresh even for openAI",
      firesOneShotRefresh(Instance(providerType: .openAI, credentialType: .oauth,
                                   manualOAuthToken: "sk-manual")))
check("an unsupported (future) provider type does not refresh",
      firesOneShotRefresh(Instance(providerType: .unsupported, credentialType: .oauth)), false)
check("an API-key instance always refreshes on add",
      firesOneShotRefresh(Instance(providerType: .xAI, credentialType: .apiKey, storedAPIKey: "k")))

print("\n[2] The capability bit is declarative — every type must answer it")

var discovery: [String: Bool] = [:]
for t in ProviderType.allCases { discovery[t.rawValue] = t.oauthSupportsModelDiscovery }
checkEq("every provider type has an explicit answer", discovery.count, ProviderType.allCases.count)
checkEq("exactly three types answer false (openAI, openAIResponses, unsupported)",
        discovery.filter { !$0.value }.keys.sorted(),
        ["openAI", "openAIResponses", "unsupported"])
for t in ProviderType.allCases where !t.hasBuiltInModels && t != .unsupported {
    check("\(t.rawValue) has no built-in list, so it MUST support discovery",
          t.oauthSupportsModelDiscovery)
}

print("\n[3] Keyless self-hosted endpoint: an empty key does not block refresh")

let ollama = Instance(providerType: .openAI, credentialType: .apiKey,
                      customBaseURL: "http://192.168.1.50:11434/v1", storedAPIKey: nil)
check("the instance reads as configured everywhere else", ollama.hasAnyCredential)
checkEq("refresh gets an empty key and builds a request", modelFetchAPIKey(for: ollama), "")
checkEq("the OLD helper returned nil → .noCredential before any request",
        legacyFetchAPIKey(for: ollama), nil)

for t in [ProviderType.openAIResponses, .anthropic] {
    let inst = Instance(providerType: t, credentialType: .apiKey,
                        customBaseURL: "https://gateway.internal/v1", storedAPIKey: nil)
    checkEq("\(t.rawValue) + custom base + no key → empty key", modelFetchAPIKey(for: inst), "")
}

print("\n[4] …and the scope stays exactly as narrow as allowsEmptyAPIKey")

let officialOpenAI = Instance(providerType: .openAI, credentialType: .apiKey,
                              customBaseURL: nil, storedAPIKey: nil)
checkEq("official endpoint with no key → nil (.noCredential)",
        modelFetchAPIKey(for: officialOpenAI), nil)
check("…and it does not read as configured either", officialOpenAI.hasAnyCredential, false)
checkEq("a whitespace-only base URL is not a custom base URL",
        modelFetchAPIKey(for: Instance(providerType: .openAI, credentialType: .apiKey,
                                       customBaseURL: "   ", storedAPIKey: nil)), nil)
checkEq("an empty-string base URL likewise",
        modelFetchAPIKey(for: Instance(providerType: .openAI, credentialType: .apiKey,
                                       customBaseURL: "", storedAPIKey: nil)), nil)
for t in [ProviderType.openRouter, .xAI, .kimiCode, .gemini, .antigravity, .githubCopilot] {
    let inst = Instance(providerType: t, credentialType: .apiKey,
                        customBaseURL: "https://relay.example/v1", storedAPIKey: nil)
    checkEq("\(t.rawValue) keeps its .noCredential guard", modelFetchAPIKey(for: inst), nil)
}
checkEq("an OAuth instance with a custom base URL is still not keyless",
        modelFetchAPIKey(for: Instance(providerType: .openAI, credentialType: .oauth,
                                       customBaseURL: "https://relay.example/v1")), nil)
checkEq("a stored key is used verbatim",
        modelFetchAPIKey(for: Instance(providerType: .openAI, credentialType: .apiKey,
                                       customBaseURL: "http://localhost:1234/v1",
                                       storedAPIKey: "sk-real")), "sk-real")
checkEq("an empty stored string falls through to the keyless path",
        modelFetchAPIKey(for: Instance(providerType: .openAI, credentialType: .apiKey,
                                       customBaseURL: "http://localhost:1234/v1",
                                       storedAPIKey: "")), "")
checkEq("…and to nil for a type that is not keyless-capable",
        modelFetchAPIKey(for: Instance(providerType: .xAI, credentialType: .apiKey,
                                       customBaseURL: "http://localhost:1234/v1",
                                       storedAPIKey: "")), nil)

print("\n[5] .noCredential short-circuits the fallback ladder — so it must not fire spuriously")

enum Source: String, Equatable { case api, modelsDev = "models.dev", builtIn = "built-in" }
enum Fallback: Equatable { case got(Source), threwNoCredential, threwNoMatch }

func fetchWithFallback(_ instance: Instance,
                       apiSucceeds: Bool,
                       modelsDevHasMatch: Bool,
                       isThirdParty: Bool) -> Fallback {
    if instance.credentialType == .apiKey, modelFetchAPIKey(for: instance) == nil {
        return .threwNoCredential
    }
    if apiSucceeds { return .got(.api) }
    if isThirdParty { return .threwNoMatch }
    if modelsDevHasMatch { return .got(.modelsDev) }
    if instance.providerType.hasBuiltInModels { return .got(.builtIn) }
    return .threwNoMatch
}

checkEq("keyless endpoint, server answers → api",
        fetchWithFallback(ollama, apiSucceeds: true, modelsDevHasMatch: false, isThirdParty: true),
        .got(.api))
checkEq("keyless endpoint unreachable → no-match, NOT a built-in GPT list",
        fetchWithFallback(ollama, apiSucceeds: false, modelsDevHasMatch: true, isThirdParty: true),
        .threwNoMatch)
checkEq("official endpoint with no key still short-circuits the whole ladder",
        fetchWithFallback(officialOpenAI, apiSucceeds: true, modelsDevHasMatch: true, isThirdParty: false),
        .threwNoCredential)
checkEq("the OLD helper made the keyless case unrescuable too",
        legacyFetchAPIKey(for: ollama) == nil, true)
checkEq("a failed refresh for a discoverable OAuth provider falls back to built-in",
        fetchWithFallback(Instance(providerType: .xAI, credentialType: .oauth,
                                   manualOAuthToken: "t"),
                          apiSucceeds: false, modelsDevHasMatch: false, isThirdParty: false),
        .got(.builtIn))

print("\n[6] Source-grep drift guard")

func source(_ rel: String) -> String {
    var root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while !FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path),
          root.pathComponents.count > 1 { root.deleteLastPathComponent() }
    let direct = (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
    if rel.hasSuffix("Views/Providers/ProviderInstanceDetailView.swift") {
        let sibling = root.appendingPathComponent(rel).deletingLastPathComponent().appendingPathComponent("ProviderInstanceDetailSheets.swift")
        let extra = (try? String(contentsOf: sibling, encoding: .utf8)) ?? ""
        return direct + "\n" + extra
    }
    return direct
}
let types = source("src/ios/Providers/ProviderTypes.swift")
let inst = source("src/ios/Providers/ProviderInstance.swift")
let store = ["ProviderConfig.swift","ProviderConfigStore.swift","ProviderConfigStore+Instances.swift","ProviderConfigStore+Entries.swift","ProviderConfigStore+Groups.swift","ProviderConfigStore+BulkUpdate.swift","ProviderConfigStore+ShadowVoice.swift","ProviderConfigStore+ModelRefresh.swift","ProviderConfigStore+ThinkingRules.swift","ModelRefreshSupport.swift","ProviderKeychainHelper.swift"].map { source("src/ios/Providers/" + $0) }.joined(separator: "\n")
let detail = source("src/ios/Views/Providers/ProviderInstanceDetailView.swift")
check("ProviderTypes read", !types.isEmpty)
check("ProviderInstance read", !inst.isEmpty)
check("ProviderConfigStore read", !store.isEmpty)
check("ProviderInstanceDetailView read", !detail.isEmpty)

check("oauthSupportsModelDiscovery is a property of the TYPE",
      types.contains("var oauthSupportsModelDiscovery: Bool"))
check("its true-list names the seven discovering providers",
      types.contains("case .anthropic, .gemini, .antigravity, .openRouter, .xAI, .kimiCode, .githubCopilot:"))
check("openAI answers false explicitly", types.contains("case .openAI:\n            // OpenAIModelsAPI.fetchModelsOAuth() is a compiled-in list.\n            return false"))
check("addInstance gates on the capability bit, not a provider name",
      store.contains("if hasManualToken || instance.providerType.oauthSupportsModelDiscovery {"))
check("…and the refresh is fired after the seed is committed", {
    guard let seed = store.range(of: "config.modelEntries.append(contentsOf: entries)"),
          let gate = store.range(of: "if hasManualToken || instance.providerType.oauthSupportsModelDiscovery {")
    else { return false }
    return seed.lowerBound < gate.lowerBound
}())
check("the refresh is fire-and-forget (does not block the sheet)",
      store.contains("Task { await refreshModels(for: instance) }"))
checkEq("the detail view consults the same bit (re-auth + device-code paths)",
        detail.components(separatedBy: "oauthSupportsModelDiscovery").count - 1, 3)
check("re-auth (oauthLogin) fires the refresh without awaiting it", {
    guard let a = detail.range(of: "private func oauthLogin(_ instance: ProviderInstance) async {"),
          let b = detail.range(of: "} catch {", range: a.upperBound..<detail.endIndex) else { return false }
    let fn = String(detail[a.lowerBound..<b.lowerBound])
    return fn.contains("Task { await store.refreshModels(for: instance) }")
        && !fn.contains("                await store.refreshModels(for: instance)\n")
        && (fn.range(of: "XAIOAuthManager.shared.login")?.lowerBound ?? fn.endIndex)
            < (fn.range(of: "Task { await store.refreshModels(for: instance) }")?.lowerBound ?? fn.startIndex)
}())
checkEq("all three sign-in paths in the detail view refresh detached",
        detail.components(separatedBy: "Task { await store.refreshModels(for: instance) }").count - 1, 3)

check("modelFetchAPIKey exists", store.contains("private static func modelFetchAPIKey(for instance: ProviderInstance) -> String?"))
check("it returns \"\" only when allowsEmptyAPIKey", store.contains("return instance.allowsEmptyAPIKey ? \"\" : nil"))
check("a non-empty stored key wins", store.contains("if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id), !key.isEmpty {\n            return key\n        }"))
checkEq("exactly three fetch cases route through it (anthropic/openAI/openAIResponses apiKey)",
        store.components(separatedBy: "guard let key = modelFetchAPIKey(for: instance) else").count - 1, 3)
check("allowsEmptyAPIKey still requires apiKey mode + a non-empty custom base URL",
      inst.contains("guard credentialType == .apiKey,")
        && inst.contains("let base = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),")
        && inst.contains("!base.isEmpty else { return false }"))
check("…and is limited to openAI / openAIResponses / anthropic",
      inst.contains("case .openAI, .openAIResponses, .anthropic:\n            return true"))
check("hasAnyCredential short-circuits on it (why refresh's disagreement was a bug)",
      inst.contains("if allowsEmptyAPIKey { return true }"))
check(".noCredential still short-circuits the fallback ladder",
      store.contains("throw error  // No credential — don't attempt fallback"))

check("the xAI OAuth branch calls OpenAIModelsAPI.fetchModels", {
    guard let r = store.range(of: "case (.xAI, .oauth):") else { return false }
    let branch = String(store[r.upperBound...]).prefix(900)
    return branch.contains("OpenAIModelsAPI.fetchModels(apiKey: token")
        && !branch.contains("XAIModelsAPI.allModels")
}())
check("…against api.x.ai/v1 unless a custom base URL is set", {
    guard let r = store.range(of: "case (.xAI, .oauth):") else { return false }
    let branch = String(store[r.upperBound...]).prefix(900)
    return branch.contains("let xaiBase = customBase ?? \"https://api.x.ai/v1\"")
}())
check("…using the live OAuth access token when there is no manual token", {
    guard let r = store.range(of: "case (.xAI, .oauth):") else { return false }
    let branch = String(store[r.upperBound...]).prefix(900)
    return branch.contains("XAIOAuthManager.shared.validAccessToken(instanceId: instance.id)")
}())
check("xAI's built-in list is only the SEED, still available as the last tier",
      types.contains("case .xAI: return XAIModelsAPI.allModels"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILED") }
exit(failures == 0 ? 0 : 1)
