#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label) — expected true, got false")
    if !cond { failures += 1 }
}

func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if rel == "Views/Providers/ProviderInstanceDetailView.swift" {
        return ["Views/Providers/ProviderInstanceDetailView.swift", "Views/Providers/ProviderInstanceDetailSheets.swift"].compactMap { try? String(contentsOf: here.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

/// The modifier chain attached to the first field whose declaration contains `needle`, up to the next
/// field declaration or the end of the view builder.
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

func modifierChain(after needle: String, in src: String) -> String {
    guard let start = src.range(of: needle) else { return "" }
    let rest = src[start.upperBound...]
    let stops = ["TextField(", "SecureField("]
    var end = rest.endIndex
    for s in stops {
        if let r = rest.range(of: s) { end = min(end, r.lowerBound) }
    }
    return String(rest[rest.startIndex..<end])
}

let add = source("Views/Providers/AddProviderView.swift")
let detail = source("Views/Providers/ProviderInstanceDetailView.swift")
let mcp = source("Views/MCP/MCPFormSheet.swift")

guard !add.isEmpty, !detail.isEmpty, !mcp.isEmpty else {
    print("  ⏭  sources not readable from \(#filePath)")
    exit(0)
}

print("▶️  1. every provider credential field opts out of AutoFill")
do {
    let addKeyPlain = modifierChain(after: "TextField(keyPlaceholder, text: $apiKeyInput)", in: add)
    check("Add: API key plaintext branch declares .oneTimeCode",
          addKeyPlain.contains(".textContentType(.oneTimeCode)"))

    let addKeySecure = modifierChain(after: "SecureField(keyPlaceholder, text: $apiKeyInput)", in: add)
    check("Add: API key SecureField declares .oneTimeCode",
          addKeySecure.contains(".textContentType(.oneTimeCode)"))

    let addBearer = modifierChain(after: "SecureField(\"Bearer Token\", text: $manualOAuthTokenInput)", in: add)
    check("Add: Bearer Token SecureField declares .oneTimeCode",
          addBearer.contains(".textContentType(.oneTimeCode)"))

    let detailKey = modifierChain(after: "TextField(keyPlaceholder(instance.providerType), text: $keyInputText)", in: detail)
    check("Edit: API key field declares .oneTimeCode (the #364 fix)",
          detailKey.contains(".textContentType(.oneTimeCode)"))

    let detailBearer = modifierChain(after: "SecureField(\"Bearer token\", text: $manualTokenInputText)", in: detail)
    check("Edit: Bearer token SecureField declares .oneTimeCode (the #364 fix)",
          detailBearer.contains(".textContentType(.oneTimeCode)"))

    let mcpSecret = modifierChain(after: "SecureField(AppLocalized(\"Client Secret (optional)\"), text: $oauthClientSecret)", in: mcp)
    check("MCP: Client Secret declares .oneTimeCode",
          mcpSecret.contains(".textContentType(.oneTimeCode)"))
}

print("\n▶️  2. both Label fields carry a POSITIVE non-credential marker")
do {
    let addLabel = modifierChain(after: "TextField(\"Provider label\", text: $labelInput)", in: add)
    check("Add: Label declares .nickname", addLabel.contains(".textContentType(.nickname)"))
    check("Add: Label keeps an explicit .default keyboard", addLabel.contains(".keyboardType(.default)"))

    let detailLabel = modifierChain(after: "TextField(\"Label\", text: $editingLabel)", in: detail)
    check("Edit: Label declares .nickname", detailLabel.contains(".textContentType(.nickname)"))
    check("Edit: Label keeps an explicit .default keyboard", detailLabel.contains(".keyboardType(.default)"))

    check("Add: Label no longer declares the no-op .none",
          !codeOnly(addLabel).contains(".textContentType(.none)"))
    check("Edit: Label no longer declares the no-op .none",
          !codeOnly(detailLabel).contains(".textContentType(.none)"))
}

print("\n▶️  3. the pairing type is never declared on these screens")
do {
    for (name, src) in [("AddProviderView", add), ("ProviderInstanceDetailView", detail), ("MCPFormSheet", mcp)] {
        check("\(name) never declares .username", !src.contains(".textContentType(.username)"))
        check("\(name) never declares .password / .newPassword",
              !src.contains(".textContentType(.password)") && !src.contains(".textContentType(.newPassword)"))
    }
}

print("\n▶️  4. every SecureField in the app is accounted for")
do {
    let allowlisted: Set<String> = [
        "Views/Settings/BackupSettingsView.swift",
        "Views/Settings/BackupRestoreView.swift",
        "Views/Settings/BackupDestinationDetailView.swift",
        "Views/Settings/RcloneAddServerView.swift",
    ]
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var offenders: [String] = []
    var scanned = 0
    if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
        for case let url as URL in e {
            guard url.pathExtension == "swift" else { continue }
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            guard !rel.hasPrefix("PsycheTests/") else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  text.contains("SecureField(") else { continue }
            scanned += 1
            if allowlisted.contains(rel) { continue }
            var cursor = text.startIndex
            while let r = text.range(of: "SecureField(", range: cursor..<text.endIndex) {
                let chain = modifierChain(after: String(text[r.lowerBound..<text.index(r.upperBound, offsetBy: 0)]), in: String(text[r.lowerBound...]))
                _ = chain
                let rest = String(text[r.upperBound...])
                var end = rest.endIndex
                for s in ["TextField(", "SecureField("] {
                    if let rr = rest.range(of: s) { end = min(end, rr.lowerBound) }
                }
                let ownChain = String(rest[rest.startIndex..<end])
                if !ownChain.contains(".textContentType(") {
                    offenders.append(rel)
                }
                cursor = r.upperBound
            }
        }
    }
    check("at least the known SecureField hosts were scanned", scanned >= 5)
    check("no un-allowlisted SecureField is missing a textContentType — found: \(Set(offenders).sorted())",
          offenders.isEmpty)
}

print("")
if failures == 0 {
    print("✅ ALL PASSED")
} else {
    print("❌ \(failures) FAILURE(S)")
}
exit(failures == 0 ? 0 : 1)
