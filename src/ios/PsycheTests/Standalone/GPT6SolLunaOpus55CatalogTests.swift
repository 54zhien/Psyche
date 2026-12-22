#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

func source(_ rel: String) -> String {
    if rel == "Providers/Anthropic/OAuthHTTPClient.swift" {
        let base = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Providers/Anthropic/OAuthHTTPClient.swift"), encoding: .utf8)) ?? ""
        let parts = ["RequestBodyPatcher.swift"].map { source("Providers/Anthropic/" + $0) }
        return ([base] + parts).joined(separator: "\n")
    }
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

let types = codeOnly(source("Providers/LLMTypes.swift"))
let catalog = codeOnly(source("Providers/ThinkingLevelCatalog.swift"))
let openai = codeOnly(source("Providers/OpenAI/OpenAIProvider.swift"))
let anthropicUA = codeOnly(source("Providers/Anthropic/OAuthHTTPClient.swift"))
let anthropic = codeOnly(source("Providers/Anthropic/AnthropicProvider.swift"))
guard !types.isEmpty, !catalog.isEmpty, !openai.isEmpty, !anthropicUA.isEmpty, !anthropic.isEmpty else {
    print("  ⏭  sources not readable from \(#filePath)")
    exit(0)
}

/// Compare dotted version strings numerically ("0.9.0" < "0.155.0").
func atLeast(_ v: String, _ floor: String) -> Bool {
    let a = v.split(separator: ".").map { Int($0) ?? 0 }
    let b = floor.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return true
}

print("▶️  1. the three catalog entries ship")
do {
    check("claude-opus-5-5 is defined",
          types.contains("static let claudeOpus55 = LLMModel(")
          && types.contains("id: \"claude-opus-5-5\""))
    check("…with 1M context and 128k output",
          types.range(of: "static let claudeOpus55 = LLMModel(").map {
              let tail = types[$0.upperBound...].prefix(300)
              return tail.contains("contextWindow: 1_000_000") && tail.contains("maxOutputTokens: 128_000")
          } ?? false)
    check("gpt-6-sol is defined",
          types.contains("static let gpt6Sol = LLMModel(") && types.contains("id: \"gpt-6-sol\""))
    check("gpt-6-luna is defined",
          types.contains("static let gpt6Luna = LLMModel(") && types.contains("id: \"gpt-6-luna\""))
}

print("\n▶️  2. they are reachable from the pickers")
do {
    let anthropicList: String = {
        guard let s = types.range(of: "static let allAnthropic: [LLMModel] = ["),
              let e = types.range(of: "]", range: s.upperBound..<types.endIndex) else { return "" }
        return String(types[s.upperBound..<e.lowerBound])
    }()
    let codexList: String = {
        guard let s = types.range(of: "static let allOpenAICodexOAuth: [LLMModel] = ["),
              let e = types.range(of: "]", range: s.upperBound..<types.endIndex) else { return "" }
        return String(types[s.upperBound..<e.lowerBound])
    }()
    check("the Anthropic list was located", !anthropicList.isEmpty)
    check("allAnthropic carries claudeOpus55", anthropicList.contains(".claudeOpus55"))
    check("the Codex list was located", !codexList.isEmpty)
    check("allOpenAICodexOAuth carries gpt6Sol", codexList.contains(".gpt6Sol"))
    check("allOpenAICodexOAuth carries gpt6Luna", codexList.contains(".gpt6Luna"))
    check("gpt6Astra is still the first entry",
          codexList.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(".gpt6Astra"))
}

print("\n▶️  3. supportsReasoning is explicit on both GPT-6 ids")
do {
    func body(_ decl: String) -> String {
        guard let s = types.range(of: decl),
              let e = types.range(of: ")", range: s.upperBound..<types.endIndex) else { return "" }
        return String(types[s.upperBound..<e.lowerBound])
    }
    check("gpt6Sol declares supportsReasoning: true",
          body("static let gpt6Sol = LLMModel(").contains("supportsReasoning: true"))
    check("gpt6Luna declares supportsReasoning: true",
          body("static let gpt6Luna = LLMModel(").contains("supportsReasoning: true"))
}

print("\n▶️  4. thinking ceilings")
do {
    check("a rule covers gpt-6-sol and gpt-6-luna",
          catalog.contains("{ $0.hasPrefix(\"gpt-6-sol\") || $0.hasPrefix(\"gpt-6-luna\") }, .max)"))
    check("the ceiling is .max, not .ultra",
          !catalog.contains("hasPrefix(\"gpt-6-sol\") || $0.hasPrefix(\"gpt-6-luna\") }, .ultra)"))
    check("the shared ultra→max wire clamp is intact",
          codeOnly(["OpenAIAgentProvider.swift", "OpenAIAgentProvider+ChatCompletions.swift", "OpenAIAgentProvider+ResponsesAPI.swift", "OpenAIAgentProvider+PromptCache.swift", "OpenAIAgentProvider+Thinking.swift", "OpenAIAgentProvider+ChatConversion.swift", "OpenAIAgentProvider+ResponsesConversion.swift", "OpenAIAgentProvider+Tools.swift", "OpenAIAgentProvider+ThinkTags.swift", "OpenAIAgentProvider+Helpers.swift", "ResponsesFunctionCallAssembler.swift"].map { source("Providers/OpenAI/" + $0) }.joined(separator: "\n"))
              .contains("case .max, .ultra: \"max\""))
}

print("\n▶️  4b. Claude Opus 5.5 reaches Max in the picker")
do {
    check("a rule covers the claude-opus-5 family",
          catalog.contains("{ Self.normalizedHasPrefix($0, \"claude-opus-5\") }, .max)"))
    check("…and the 4.x rule is still there",
          catalog.contains("{ Self.normalizedHasPrefix($0, \"claude-opus-4\") }, .max)"))

    func normalizedHasPrefix(_ id: String, _ prefix: String) -> Bool {
        id.replacingOccurrences(of: ".", with: "-").hasPrefix(prefix)
    }
    /// The shipping rule list, in order, for the ids this section cares about.
    func declaredMaxLevel(for id: String) -> String? {
        if normalizedHasPrefix(id, "claude-opus-4") { return "max" }
        if normalizedHasPrefix(id, "claude-opus-5") { return "max" }
        return nil
    }
    /// Rank the levels so the port's `max` means "higher tier", not lexicographic order - `max("xhigh",
    /// "max")` as Strings is "xhigh", which would model the real `Swift.max` on the `ThinkingLevel` enum
    /// backwards.
    let order = ["off": 0, "low": 1, "medium": 2, "high": 3, "xhigh": 4, "max": 5, "ultra": 6]
    func higher(_ a: String, _ b: String) -> String {
        (order[a] ?? -1) >= (order[b] ?? -1) ? a : b
    }
    /// `LLMModel.catalogMaxThinkingLevel`'s tail: declared tiers win, else the rule, else the historical
    /// .xhigh default.
    func ceiling(id: String, declaredTiers: [String]) -> String {
        if let top = declaredTiers.last { return higher(top, declaredMaxLevel(for: id) ?? top) }
        return declaredMaxLevel(for: id) ?? "xhigh"
    }

    checkEq("declaredMaxLevel(claude-opus-5-5) == max", declaredMaxLevel(for: "claude-opus-5-5"), "max")
    checkEq("claude-opus-5 too", declaredMaxLevel(for: "claude-opus-5"), "max")
    checkEq("…and a dotted id that genuinely needs normalising",
            declaredMaxLevel(for: "claude-opus.5-5"), "max")

    checkEq("unenriched claude-opus-5-5 now ceilings at max",
            ceiling(id: "claude-opus-5-5", declaredTiers: []), "max")
    func ceilingPreFix(id: String, declaredTiers: [String]) -> String {
        let rule = normalizedHasPrefix(id, "claude-opus-4") ? "max" : nil
        if let top = declaredTiers.last { return higher(top, rule ?? top) }
        return rule ?? "xhigh"
    }
    checkEq("PRE-FIX it silently fell back to xhigh",
            ceilingPreFix(id: "claude-opus-5-5", declaredTiers: []), "xhigh")

    checkEq("enriched claude-opus-5 is unaffected",
            ceiling(id: "claude-opus-5", declaredTiers: ["low", "medium", "high", "max"]), "max")

    check("claude-sonnet-5 is not caught by the Opus rule",
          declaredMaxLevel(for: "claude-sonnet-5") == nil)
    check("claude-haiku-4-5 is not caught either",
          declaredMaxLevel(for: "claude-haiku-4-5") == nil)

    let catalogJSON = (try? String(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/models-dev-api.json"), encoding: .utf8)) ?? ""
    if catalogJSON.isEmpty {
        print("  ⏭  models-dev-api.json not readable")
    } else {
        check("models-dev-api.json still lacks claude-opus-5-5",
              !catalogJSON.contains("\"claude-opus-5-5\""))
        check("…while carrying claude-opus-5 (so the comparison is meaningful)",
              catalogJSON.contains("\"claude-opus-5\""))
    }
}

print("\n▶️  5. both client-version floors are cleared")
do {
    let codexVer: String? = {
        guard let r = openai.range(of: "static let codexClientVersion = \"") else { return nil }
        return String(openai[r.upperBound...].prefix { $0 != "\"" })
    }()
    check("codexClientVersion was found", codexVer != nil)
    if let v = codexVer {
        check("…>= 0.155.0 (gpt-6-sol / gpt-6-luna)", atLeast(v, "0.155.0"))
        check("…>= 0.153.0 (gpt-6-astra still clears)", atLeast(v, "0.153.0"))
    }

    let ua: String? = {
        guard let r = anthropicUA.range(of: "\"User-Agent\": \"claude-cli/") else { return nil }
        return String(anthropicUA[r.upperBound...].prefix { $0 != " " })
    }()
    check("the claude-cli User-Agent was found", ua != nil)
    if let v = ua {
        check("…>= 2.1.280 (claude-opus-5-5)", atLeast(v, "2.1.280"))
        check("…>= 2.1.251 (claude-fable-5-1 still clears)", atLeast(v, "2.1.251"))
    }
}

print("\n▶️  6. Opus 5.5 must never be sent thinking.type=disabled")
do {
    func parseClaudeVersion(_ modelId: String) -> (major: Int, minor: Int)? {
        let lower = modelId.lowercased()
        guard let claudeRange = lower.range(of: "claude") else { return nil }
        let pattern = #"[-/]?(\d+)(?:[-.](\d{1,2}))?(?:\b|[^0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(claudeRange.upperBound..<lower.endIndex, in: lower)
        guard let m = regex.firstMatch(in: lower, range: range), m.numberOfRanges >= 3,
              let majorRange = Range(m.range(at: 1), in: lower),
              let major = Int(lower[majorRange]) else { return nil }
        let minor = Range(m.range(at: 2), in: lower).flatMap { Int(lower[$0]) } ?? 0
        return (major, minor)
    }
    func acceptsDisabled(_ id: String) -> Bool {
        guard let v = parseClaudeVersion(id) else { return false }
        if v.major < 4 || (v.major == 4 && v.minor < 6) { return false }
        if v.major == 4 { return true }
        return v.major == 5 && v.minor == 0 && id.lowercased().contains("sonnet")
    }

    check("claude-opus-5-5 does NOT accept thinking.type=disabled",
          acceptsDisabled("claude-opus-5-5"), false)
    let v = parseClaudeVersion("claude-opus-5-5")
    checkEq("…because it parses as major 5", v?.major, 5)
    checkEq("…minor 5", v?.minor, 5)

    check("claude-opus-4-8 still accepts it", acceptsDisabled("claude-opus-4-8"))
    check("claude-opus-4-6 still accepts it", acceptsDisabled("claude-opus-4-6"))
    check("claude-opus-5 still does not", acceptsDisabled("claude-opus-5"), false)
    check("claude-fable-5-1 still does not", acceptsDisabled("claude-fable-5-1"), false)
    check("claude-sonnet-4-5 still does not", acceptsDisabled("claude-sonnet-4-5"), false)

    check("the shipping gate is unchanged",
          anthropic.contains("        if v.major == 4 { return .disabled }\n        if v.major == 5, modelId.lowercased().contains(\"sonnet\") {\n            if v.minor == 0 { return .disabled }"))
}

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
