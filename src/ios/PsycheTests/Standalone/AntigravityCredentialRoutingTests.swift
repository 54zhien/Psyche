#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

func readPsyche(_ rel: String) -> String {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

// MARK: - 1. usability rule (ported from AntigravityTokenStorage.isUsable)
print("▶️  1. credential usability")
func isUsable(accessToken: String?, refreshToken: String?, expireDate: Date?, now: Date) -> Bool {
    guard let token = accessToken, !token.isEmpty else { return false }
    guard let expireDate else { return true }
    if expireDate > now { return true }
    return refreshToken?.isEmpty == false
}

let now = Date()
let future = now.addingTimeInterval(3600)
let past = now.addingTimeInterval(-3600)

check("valid unexpired token", isUsable(accessToken: "at", refreshToken: nil, expireDate: future, now: now))
check("no expiry recorded", isUsable(accessToken: "at", refreshToken: nil, expireDate: nil, now: now))
check("expired but refreshable", isUsable(accessToken: "at", refreshToken: "rt", expireDate: past, now: now))
check("expired with no refresh token is unusable",
      !isUsable(accessToken: "at", refreshToken: nil, expireDate: past, now: now))
check("expired with empty refresh token is unusable",
      !isUsable(accessToken: "at", refreshToken: "", expireDate: past, now: now))
check("no token stored is unusable", !isUsable(accessToken: nil, refreshToken: "rt", expireDate: future, now: now))
check("empty access token is unusable", !isUsable(accessToken: "", refreshToken: "rt", expireDate: future, now: now))

// MARK: - 2. wiring in the shipping source
print("\n▶️  2. routing reads the same storage")
let provider = readPsyche("src/ios/Providers/ProviderInstance.swift")
check("antigravity has its own branch",
      provider.contains("case .antigravity:") && !provider.contains("case .antigravity, .openRouter, .unsupported:"))
check("branch loads AntigravityTokenStorage",
      provider.contains("as: AntigravityTokenStorage.self"))
check("branch applies the shared usability rule", provider.contains("return storage.isUsable"))

let oauth = readPsyche("src/ios/Providers/Antigravity/OAuth/AntigravityOAuthManager.swift")
check("isAuthenticated uses the same rule", oauth.contains("?.isUsable == true"))
check("one definition of usability lives on the storage type",
      oauth.contains("static func isUsable(accessToken: String?"))

let router = readPsyche("src/ios/Providers/ModelGroupRouter.swift")
check("group router still filters on hasAnyCredential", router.contains("guard instance.hasAnyCredential else"))

let factory = readPsyche("src/ios/Agent/Chat/AIChatViewModel+ProviderFactory.swift")
check("provider factory still filters on hasAnyCredential",
      factory.contains("inst.isEnabled && inst.hasAnyCredential"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
