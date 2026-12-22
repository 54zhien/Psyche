//
//  ContextWindowDefaultsTests.swift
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

// MARK: - Ported verbatim from LLMModel.contextWindowTokens

struct Model {
    var id: String
    /// From models.dev / the provider API.
    var contextWindow: Int?

    var contextWindowTokens: Int {
        if let ctx = contextWindow, ctx > 0 { return ctx }
        let lid = id.lowercased()
        if lid.contains("claude") {
            if lid.contains("haiku") { return 200_000 }
            if lid.contains("claude-2") || lid.contains("claude-3") { return 200_000 }
            return 1_000_000
        }
        if lid.contains("gemini") {
            if lid.contains("1.0") { return 32_000 }
            return 1_000_000
        }
        if lid.contains("gpt-3.5") { return 16_000 }
        if lid.contains("gpt-4o") || lid.contains("gpt-4-turbo") { return 128_000 }
        if lid.contains("gpt-5") { return 400_000 }
        if lid.contains("gpt-4") { return 8_000 }
        if lid.contains("o3") || lid.contains("o4") { return 200_000 }
        if lid.contains("codex") { return 200_000 }
        if lid.contains("deepseek") { return 128_000 }
        if lid.contains("grok") {
            if lid.contains("grok-2") || lid.contains("grok-3") { return 131_072 }
            return 256_000
        }
        return 128_000
    }
}

/// The override layer (ModelOverrides.contextWindow applied by ModelEntry.model).
struct Entry {
    var baseModel: Model
    var overrideContextWindow: Int? = nil
    var model: Model {
        var m = baseModel
        if let o = overrideContextWindow { m.contextWindow = o }
        return m
    }
    var window: Int { model.contextWindowTokens }
}

/// What ContextPolicy does with the answer - why an underestimate is expensive.
func compactThreshold(_ window: Int) -> Int { max(0, window - 20_000) }

func w(_ id: String) -> Int { Model(id: id, contextWindow: nil).contextWindowTokens }


print("\n[1] Unknown Grok must NOT get the generic 128K default")

for id in ["grok-4.6", "grok-4.5", "grok-4.3", "grok-4", "grok-4-fast",
           "grok-4.20-0309-reasoning", "grok-4.20-multi-agent-0309",
           "grok-code-fast-1", "grok-composer-2.5-fast", "grok-build-0.1",
           "grok-5-whatever-ships-next"] {
    checkEq("\(id) → 256K, not 128K", w(id), 256_000)
}
check("…and none of them lands on the generic default",
      ["grok-4.6", "grok-4", "grok-4-fast"].allSatisfy { w($0) != 128_000 })
for id in ["grok-3", "grok-3-mini", "grok-3-mini-fast", "grok-2", "grok-2-vision-1212"] {
    checkEq("\(id) → 131072 (the only 131K generation)", w(id), 131_072)
}
checkEq("the old 128K default gave a 108K compact threshold",
        compactThreshold(128_000), 108_000)
checkEq("…where 256K gives 236K", compactThreshold(256_000), 236_000)
check("a grok-4.6 conversation is no longer compacted at 108K",
      compactThreshold(w("grok-4.6")) > 108_000)

print("\n[2] Modern Claude is 1M, not 200K")

for id in ["claude-opus-5", "claude-sonnet-5", "claude-sonnet-4-6", "claude-opus-4-5",
           "claude-fable-5", "claude-mythos-5", "claude-sonnet-4", "claude-opus-4"] {
    checkEq("\(id) → 1M", w(id), 1_000_000)
}
for id in ["claude-haiku-4-5", "claude-3-5-haiku-20241022", "claude-haiku-5"] {
    checkEq("\(id) → 200K (Haiku)", w(id), 200_000)
}
for id in ["claude-3-5-sonnet-20241022", "claude-3-opus-20240229", "claude-3-haiku", "claude-2.1"] {
    checkEq("\(id) → 200K (legacy generation)", w(id), 200_000)
}
checkEq("a legacy Haiku resolves to 200K either way", w("claude-3-5-haiku"), 200_000)
for id in ["anthropic/claude-opus-5", "us.anthropic.claude-opus-4-5-20251101-v1:0",
           "CLAUDE-SONNET-5", "claude-sonnet-5@default", "claude-opus-5:free"] {
    checkEq("\(id) still resolves to 1M", w(id), 1_000_000)
}

print("\n[3] The rest of the ladder, in its declared order")

checkEq("gemini-3-pro → 1M", w("gemini-3-pro"), 1_000_000)
checkEq("gemini-2.5-flash → 1M", w("gemini-2.5-flash"), 1_000_000)
checkEq("gemini-1.0-pro → 32K", w("gemini-1.0-pro"), 32_000)
checkEq("gpt-3.5-turbo → 16K", w("gpt-3.5-turbo"), 16_000)
checkEq("gpt-4o → 128K", w("gpt-4o"), 128_000)
checkEq("gpt-4-turbo → 128K", w("gpt-4-turbo"), 128_000)
checkEq("gpt-5 → 400K", w("gpt-5"), 400_000)
checkEq("gpt-6-astra → 128K (no gpt-6 rule; the generic default)", w("gpt-6-astra"), 128_000)
checkEq("gpt-4 → 8K", w("gpt-4"), 8_000)
checkEq("o3 → 200K", w("o3"), 200_000)
checkEq("o4-mini → 200K", w("o4-mini"), 200_000)
checkEq("codex-auto-review → 200K", w("codex-auto-review"), 200_000)
checkEq("deepseek-v4 → 128K", w("deepseek-v4"), 128_000)
checkEq("an id matching nothing → 128K, the modern-long-context default",
        w("some-relay/unknown-model-v1"), 128_000)
checkEq("an empty id → the default", w(""), 128_000)

print("\n[4] Order hazards — an id that could match two branches")

check("gpt-4o is not captured by the bare gpt-4 rule", w("gpt-4o") != 8_000)
checkEq("gpt-4o-mini → 128K", w("gpt-4o-mini"), 128_000)
checkEq("gpt-4.1 → 8K (only the gpt-4 rule matches)", w("gpt-4.1"), 8_000)
checkEq("gpt-5-codex → 400K (gpt-5 wins over codex)", w("gpt-5-codex"), 400_000)
checkEq("gpt-5.3-codex-spark → 400K", w("gpt-5.3-codex-spark"), 400_000)
checkEq("a relay id naming both claude and gpt resolves as Claude",
        w("relay/claude-opus-5-via-gpt-proxy"), 1_000_000)
checkEq("deepseek is checked before grok", w("deepseek-grok-mix"), 128_000)
check("grok-4-fast is not captured by the grok-3 rule", w("grok-4-fast") != 131_072)

print("\n[5] Precedence: models.dev / the provider API beats the heuristic")

checkEq("a catalogued grok wins over the 256K floor",
        Model(id: "grok-4-fast", contextWindow: 2_000_000).contextWindowTokens, 2_000_000)
checkEq("a catalogued value LOWER than the heuristic also wins",
        Model(id: "grok-4.6", contextWindow: 131_072).contextWindowTokens, 131_072)
checkEq("a catalogued Claude value wins over 1M",
        Model(id: "claude-opus-5", contextWindow: 200_000).contextWindowTokens, 200_000)
checkEq("contextWindow = 0 falls back to the heuristic",
        Model(id: "grok-4.6", contextWindow: 0).contextWindowTokens, 256_000)
checkEq("a negative contextWindow falls back too",
        Model(id: "claude-opus-5", contextWindow: -1).contextWindowTokens, 1_000_000)

print("\n[6] Precedence: a user override beats everything")

let catalogued = Model(id: "grok-4.6", contextWindow: 256_000)
checkEq("no override → the catalog value", Entry(baseModel: catalogued).window, 256_000)
checkEq("an override wins over the catalog",
        Entry(baseModel: catalogued, overrideContextWindow: 1_000_000).window, 1_000_000)
checkEq("…including a SMALLER one (the user may be working around a relay cap)",
        Entry(baseModel: catalogued, overrideContextWindow: 64_000).window, 64_000)
checkEq("an override wins over the heuristic too",
        Entry(baseModel: Model(id: "claude-opus-5", contextWindow: nil),
              overrideContextWindow: 300_000).window, 300_000)
checkEq("an override of 0 falls back to the heuristic",
        Entry(baseModel: Model(id: "claude-opus-5", contextWindow: nil),
              overrideContextWindow: 0).window, 1_000_000)
let chain = Model(id: "grok-4.6", contextWindow: nil)
checkEq("layer 3 (heuristic)", Entry(baseModel: chain).window, 256_000)
var withCatalog = chain; withCatalog.contextWindow = 2_000_000
checkEq("layer 2 (catalog) beats layer 3", Entry(baseModel: withCatalog).window, 2_000_000)
checkEq("layer 1 (user) beats layer 2",
        Entry(baseModel: withCatalog, overrideContextWindow: 500_000).window, 500_000)

print("\n[7] Source-grep drift guard (LLMTypes.contextWindowTokens)")

let rel = "src/ios/Providers/LLMTypes.swift"
var root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
while !FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path),
      root.pathComponents.count > 1 { root.deleteLastPathComponent() }
let src = (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
check("source read", !src.isEmpty)

check("the catalog value is consulted first, and only when positive",
      src.contains("if let ctx = contextWindow, ctx > 0 { return ctx }"))
check("the scan is on the LOWERCASED id", src.contains("let lid = id.lowercased()"))
check("modern Claude returns 1M", src.contains("if lid.contains(\"claude\") {")
        && src.contains("return 1_000_000"))
check("Haiku is checked before the generation rule", {
    guard let r = src.range(of: "if lid.contains(\"claude\") {") else { return false }
    let body = String(src[r.upperBound...]).prefix(500)
    guard let h = body.range(of: "lid.contains(\"haiku\")"),
          let g = body.range(of: "lid.contains(\"claude-2\")") else { return false }
    return h.lowerBound < g.lowerBound
}())
check("the Grok branch exists and floors unknown Grok at 256K",
      src.contains("if lid.contains(\"grok\") {")
        && src.contains("if lid.contains(\"grok-2\") || lid.contains(\"grok-3\") { return 131_072 }")
        && src.contains("return 256_000"))
check("gpt-4o is checked before the bare gpt-4 rule", {
    guard let a = src.range(of: "if lid.contains(\"gpt-4o\") || lid.contains(\"gpt-4-turbo\")"),
          let b = src.range(of: "if lid.contains(\"gpt-4\") { return 8_000 }") else { return false }
    return a.lowerBound < b.lowerBound
}())
check("gpt-5 is checked before codex", {
    guard let a = src.range(of: "if lid.contains(\"gpt-5\") { return 400_000 }"),
          let b = src.range(of: "if lid.contains(\"codex\") { return 200_000 }") else { return false }
    return a.lowerBound < b.lowerBound
}())
check("deepseek is checked before grok", {
    guard let a = src.range(of: "if lid.contains(\"deepseek\") { return 128_000 }"),
          let b = src.range(of: "if lid.contains(\"grok\") {") else { return false }
    return a.lowerBound < b.lowerBound
}())
check("the terminal default is 128_000, not 64K", {
    guard let r = src.range(of: "var contextWindowTokens: Int {") else { return false }
    let body = String(src[r.upperBound...]).prefix(3000)
    guard let marker = body.range(of: "// Default: assume a modern long-context model rather than 64K")
    else { return false }
    return body[marker.upperBound...].contains("return 128_000")
}())
check("the Grok rationale (models.dev still overrides) is still documented",
      src.contains("[T-ios-grok-context-underestimate]"))
check("the Anthropic rationale is still documented",
      src.contains("The old \"everything non-`-1m` is 200K\" default wrongly capped"))
let entrySrc = (try? String(contentsOf: root.appendingPathComponent("src/ios/Providers/ModelEntry.swift"),
                            encoding: .utf8)) ?? ""
check("ModelEntry read", !entrySrc.isEmpty)
check("ModelEntry.model applies the contextWindow override over the base",
      entrySrc.contains("contextWindow: overrides.contextWindow ?? baseModel.contextWindow"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILED") }
exit(failures == 0 ? 0 : 1)
