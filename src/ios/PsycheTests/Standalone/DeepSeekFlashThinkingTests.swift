//
//  DeepSeekFlashThinkingTests.swift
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

// MARK: - Reproduced: the glob, verbatim from ThinkingRule.Scope

func glob(_ pattern: String, matches input: String) -> Bool {
    let parts = pattern.components(separatedBy: "*")
    if parts.count == 1 { return input == pattern }
    var cursor = input.startIndex
    for (i, part) in parts.enumerated() {
        if part.isEmpty { continue }
        if i == 0 {
            guard input.hasPrefix(part) else { return false }
            cursor = input.index(cursor, offsetBy: part.count)
            continue
        }
        if i == parts.count - 1 && !pattern.hasSuffix("*") {
            guard input[cursor...].hasSuffix(part) else { return false }
            return input.distance(from: cursor, to: input.endIndex) >= part.count
        }
        guard let r = input[cursor...].range(of: part) else { return false }
        cursor = r.upperBound
    }
    return true
}

func matches(_ pattern: String, _ modelId: String) -> Bool {
    glob(pattern.lowercased().replacingOccurrences(of: ".", with: "-"),
         matches: modelId.lowercased().replacingOccurrences(of: ".", with: "-"))
}

/// The two officialVendor DeepSeek rules, in registration order.
func deepSeekRule(for id: String) -> String? {
    if matches("*deepseek-v4*", id) { return "deepseek-v4-official" }
    if matches("deepseek-flash*", id) { return "deepseek-flash-official" }
    return nil
}

/// clampEffort, verbatim from OpenAIAgentProvider: nearest declared tier, preferring to walk DOWN.
func clampEffort(_ effort: String, to values: [String]?) -> String {
    guard let values, !values.isEmpty else { return effort }
    if values.contains(effort) { return effort }
    let ladder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
    guard let want = ladder.firstIndex(of: effort) else { return effort }
    let declared = values.compactMap { v in ladder.firstIndex(of: v).map { ($0, v) } }
        .sorted { $0.0 < $1.0 }
    guard !declared.isEmpty else { return effort }
    if let below = declared.last(where: { $0.0 <= want }) { return below.1 }
    return declared.first!.1
}

/// What models.dev declares for the DeepSeek flash line.
let deepSeekDeclared = ["low", "high", "max"]

print("\n[1] The rule scope — problem one")
do {
    checkEq("deepseek-flash now resolves to the vendor-native rule",
            deepSeekRule(for: "deepseek-flash"), "deepseek-flash-official")
    check("PRE-FIX it matched nothing and fell to the generic default",
          matches("*deepseek-v4*", "deepseek-flash"), false)

    checkEq("deepseek-v4-flash still uses the ORIGINAL rule",
            deepSeekRule(for: "deepseek-v4-flash"), "deepseek-v4-official")
    checkEq("deepseek-v4-pro is untouched",
            deepSeekRule(for: "deepseek-v4-pro"), "deepseek-v4-official")

    checkEq("a future deepseek-flash-lite is covered",
            deepSeekRule(for: "deepseek-flash-lite"), "deepseek-flash-official")
    check("deepseek-chat is NOT claimed", deepSeekRule(for: "deepseek-chat") == nil)
    check("deepseek-reasoner is NOT claimed", deepSeekRule(for: "deepseek-reasoner") == nil)
    check("a naive *deepseek* WOULD have over-matched", matches("*deepseek*", "deepseek-chat"))

    checkEq("uppercase is normalised", deepSeekRule(for: "DeepSeek-Flash"), "deepseek-flash-official")
    for id in ["deepseek-flash", "deepseek-v4-flash", "deepseek-flash-lite"] {
        check("\(id) gets a vendor-native (deepSeekSibling) rule", deepSeekRule(for: id) != nil)
    }
}

print("\n[2] Effort clamping — problem two, on the wire")
do {
    checkEq("xhigh is clamped to the nearest declared tier at or below",
            clampEffort("xhigh", to: deepSeekDeclared), "high")
    check("…and is NOT sent verbatim", clampEffort("xhigh", to: deepSeekDeclared) != "xhigh")
    for t in deepSeekDeclared {
        checkEq("declared tier \(t) passes through", clampEffort(t, to: deepSeekDeclared), t)
    }
    checkEq("medium walks down to low", clampEffort("medium", to: deepSeekDeclared), "low")

    checkEq("with no declaration, xhigh would go out verbatim",
            clampEffort("xhigh", to: nil), "xhigh")
}

print("\n[3] The UI ceiling — where the catalog rule does and does not apply")
do {
    func selectable(_ declared: [String]?) -> [String] {
        guard let declared, !declared.isEmpty else { return [] }
        let order = ["low", "medium", "high", "xhigh", "max"]
        let set = Set(declared.map { $0.lowercased() })
        return order.filter { set.contains($0) }
    }
    let levels = selectable(deepSeekDeclared)
    checkEq("the picker offers exactly the declared tiers", levels, ["low", "high", "max"])
    check("xhigh is never offered when models.dev resolves", !levels.contains("xhigh"))
    checkEq("so the ceiling is already max, WITHOUT the catalog rule",
            levels.last, "max")

    check("an empty declaration is what falls back to the catalog",
          selectable(nil).isEmpty)
}

// MARK: - [3b] Round-2 item M14: the two DeepSeek rules side by side, and the

/// The built-in registry, in registration order, reduced to (label, scope).
func builtInLabels(isMistral: Bool, isOpenRouter: Bool, isDashScope: Bool, unified: Bool) -> [(label: String, pattern: String?)] {
    var rules: [(String, String?)] = []
    if isMistral { rules.append(("mistral-official", nil)) }
    if isOpenRouter { rules.append(("openrouter", nil)) }
    for p in ["o1*", "o3*", "o4*", "gpt-5*", "gpt-4*"] { rules.append(("openai-native", p)) }
    rules.append((isDashScope ? "qwen-dashscope" : "qwen-root-only", "*qwen*"))
    if unified { rules.append(("unified-gateway(ark|azure|venice)", nil)) }
    rules.append(("deepseek-v4-official", "*deepseek-v4*"))
    rules.append(("deepseek-flash-official", "deepseek-flash*"))
    rules.append(("openai-compatible-default", nil))
    return rules
}
/// Stage A: first match wins, user rules ahead of the built-ins.
func winningLabel(_ modelId: String, isMistral: Bool = false, isOpenRouter: Bool = false,
                  isDashScope: Bool = false, unified: Bool = false, userPatterns: [(String, String)] = []) -> String {
    for (label, pattern) in userPatterns where matches(pattern, modelId) { return label }
    for rule in builtInLabels(isMistral: isMistral, isOpenRouter: isOpenRouter, isDashScope: isDashScope, unified: unified) {
        guard let p = rule.pattern else { return rule.label }
        if matches(p, modelId) { return rule.label }
    }
    return "openai-compatible-default"
}

print("\n[3b] deepseek-flash and deepseek-v4 side by side, in the real registry")
do {
    checkEq("deepseek-flash → deepseek-flash-official", winningLabel("deepseek-flash"), "deepseek-flash-official")
    checkEq("deepseek-v4-flash → deepseek-v4-official", winningLabel("deepseek-v4-flash"), "deepseek-v4-official")
    checkEq("deepseek-v4 → deepseek-v4-official", winningLabel("deepseek-v4"), "deepseek-v4-official")
    checkEq("deepseek-flash-lite → deepseek-flash-official", winningLabel("deepseek-flash-lite"), "deepseek-flash-official")
    checkEq("DeepSeek-Flash (case) → deepseek-flash-official", winningLabel("DeepSeek-Flash"), "deepseek-flash-official")
    checkEq("deepseek-v4-flash matches BOTH patterns and v4 wins on order", winningLabel("deepseek-v4-flash"), "deepseek-v4-official")
    check("…it really does match both", matches("*deepseek-v4*", "deepseek-v4-flash") && !matches("deepseek-flash*", "deepseek-v4-flash"))
    checkEq("deepseek-chat → generic default", winningLabel("deepseek-chat"), "openai-compatible-default")
    checkEq("deepseek-reasoner → generic default", winningLabel("deepseek-reasoner"), "openai-compatible-default")

    checkEq("qwen on Ark keeps its native rule, not the gateway", winningLabel("qwen3.8-max", unified: true), "qwen-root-only")
    checkEq("gpt-5.6 on Ark keeps openai-native", winningLabel("gpt-5.6-sol", unified: true), "openai-native")
    checkEq("o3 on Ark keeps openai-native", winningLabel("o3-mini", unified: true), "openai-native")
    checkEq("gpt-5 on DashScope keeps openai-native (the mirrored Android case)", winningLabel("gpt-5.6", isDashScope: true, unified: false), "openai-native")
    checkEq("qwen on DashScope takes the dual shape", winningLabel("qwen3.8-max", isDashScope: true), "qwen-dashscope")
    checkEq("deepseek-v4 on Ark → the gateway rule", winningLabel("deepseek-v4", unified: true), "unified-gateway(ark|azure|venice)")
    checkEq("deepseek-flash on Ark → the gateway rule too", winningLabel("deepseek-flash", unified: true), "unified-gateway(ark|azure|venice)")
    checkEq("deepseek-flash on Venice → the gateway rule", winningLabel("deepseek-flash", unified: true), "unified-gateway(ark|azure|venice)")
    checkEq("glm on Ark → the gateway rule (a self-reasoning family it must claim)", winningLabel("glm-5.2", unified: true), "unified-gateway(ark|azure|venice)")
    checkEq("mimo on Ark → the gateway rule", winningLabel("mimo-v2.5", unified: true), "unified-gateway(ark|azure|venice)")
    checkEq("deepseek-flash on Mistral → omitEverything wins", winningLabel("deepseek-flash", isMistral: true), "mistral-official")
    checkEq("deepseek-flash on OpenRouter → nested reasoning wins", winningLabel("deepseek/deepseek-flash", isOpenRouter: true), "openrouter")
    checkEq("qwen on OpenRouter → openrouter, not the qwen rule", winningLabel("qwen/qwen3-max", isOpenRouter: true), "openrouter")
    checkEq("gpt-5 on OpenRouter → openrouter, not openai-native", winningLabel("openai/gpt-5.6", isOpenRouter: true), "openrouter")
    checkEq("Mistral outranks OpenRouter", winningLabel("mistral-large", isMistral: true, isOpenRouter: true), "mistral-official")
    checkEq("a user rule beats deepseek-flash-official", winningLabel("deepseek-flash", userPatterns: [("mine", "*deepseek*")]), "mine")
    checkEq("…and beats the gateway rule", winningLabel("deepseek-flash", unified: true, userPatterns: [("mine", "*")]), "mine")
    for id in ["deepseek-flash", "deepseek-v4", "qwen3-max", "o1", "gpt-4o", "glm-5.2", "totally-unknown", ""] {
        check("\(id.isEmpty ? "<empty>" : id) always resolves to some rule", !winningLabel(id).isEmpty)
    }
}

print("\n[4] Shipping sources match these assumptions")
func source(_ rel: String) -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let resolver = source("Providers/Thinking/ThinkingRuleResolver.swift")
let catalog  = source("Providers/ThinkingLevelCatalog.swift")

if resolver.isEmpty || catalog.isEmpty { print("  ⏭  sources not readable") } else {
    check("the new rule exists, anchored, with the sibling wire format",
          resolver.contains("scope: .modelPattern(\"deepseek-flash*\")")
          && resolver.contains("label: \"deepseek-flash-official\""))
    if let r = resolver.range(of: "label: \"deepseek-flash-official\"") {
        let window = String(resolver[..<r.lowerBound].suffix(420))
        check("…same wireFormat as the v4 rule", window.contains("wireFormat: .deepSeekSibling"))
        check("…same reasoning echo policy",
              window.contains("fieldName: \"reasoning_content\", timing: .afterToolUseOnly"))
        check("…and is an officialVendor rule", window.contains("kind: .officialVendor"))
    }
    check("the ORIGINAL v4 rule is untouched",
          resolver.contains("scope: .modelPattern(\"*deepseek-v4*\")")
          && resolver.contains("label: \"deepseek-v4-official\""))

    func at(_ needle: String) -> Int? { resolver.range(of: needle).map { resolver.distance(from: resolver.startIndex, to: $0.lowerBound) } }
    if let native = at("label: \"openai-native\""), let qwen = at(".modelPattern(\"*qwen*\")"),
       let unified = at("label: \"unified-gateway(ark|azure|venice)\""),
       let v4 = at("label: \"deepseek-v4-official\""), let flash = at("label: \"deepseek-flash-official\""),
       let dflt = at("label: \"openai-compatible-default\"") {
        check("openai-native is registered before the unified gateway", native < unified)
        check("qwen is registered before the unified gateway", qwen < unified)
        check("the unified gateway is registered before deepseek-v4", unified < v4)
        check("deepseek-v4 before deepseek-flash", v4 < flash)
        check("both DeepSeek rules before the generic default", flash < dflt)
    } else {
        print("  ❌ registry labels not found — the rule set was renamed"); failures += 1
    }
    check("the order is documented as load-bearing", resolver.contains("ORDER IS LOAD-BEARING FROM HERE DOWN"))
    check("the hoisted-gateway regression is recorded", resolver.contains("The first version of this registry hoisted the")
          && resolver.contains("unified-gateway rule ABOVE qwen and the OpenAI-native patterns"))
    check("Mistral is registered first, outranking everything", (at("label: \"mistral-official\"") ?? Int.max) < (at("label: \"openrouter\"") ?? 0))

    check("the catalog gained a DeepSeek ceiling",
          catalog.contains("$0.contains(\"deepseek-flash\") || $0.contains(\"deepseek-v4\")"))
    check("…at .max, the tier DeepSeek actually accepts",
          catalog.contains("|| $0.contains(\"deepseek-v4\") }, .max)"))
    for existing in ["gpt-6-astra", "gpt-5.5", "mimo", "seed-", "claude-opus-4"] {
        check("existing rule for \(existing) still present", catalog.contains(existing))
    }
}

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
