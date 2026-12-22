//
//  OpenCodeSessionHeaderTests.swift
//  Psyche
//

import Foundation

/// The sources that used to be the single file Agent/Chat/AIChatViewModel.swift - the class body plus
/// the AIChatViewModel+<Concern>.swift files it was split into (the older extension files are not
/// included).
func chatViewModelSource() -> String {
    let chat = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Agent/Chat")
    let names = ["AIChatViewModel", "AIChatViewModel+Lifecycle", "AIChatViewModel+ContextUsage",
                 "AIChatViewModel+StreamingUI", "AIChatViewModel+Speech", "AIChatViewModel+AutoPlayAudio",
                 "AIChatViewModel+SystemPrompt", "AIChatViewModel+Send", "AIChatViewModel+Rerun",
                 "AIChatViewModel+EditMessage", "AIChatViewModel+Cancel", "AIChatViewModel+PromptQueue",
                 "AIChatViewModel+DebugDumps", "AIChatViewModel+TurnCompletion", "AIChatViewModel+AgentLoop",
                 "AIChatViewModel+ThinkingLevel", "LLMProviderError"]
    return names.compactMap { try? String(contentsOf: chat.appendingPathComponent($0 + ".swift"), encoding: .utf8) }
        .joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(expected)\n     actual:   \(actual)"); failures += 1 }
}

// MARK: - Reproduced from OpenCodeChannel.swift

let openCodeSessionHeader = "x-opencode-session"
let draftSessionPrefix = "__new__"

func isOpenCodeBaseURL(_ base: String?) -> Bool {
    guard let raw = base?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty else { return false }
    let withScheme = raw.contains("://") ? raw : "https://" + raw
    guard let host = URLComponents(string: withScheme)?.host?.lowercased(),
          !host.isEmpty else { return false }
    return host == "opencode.ai" || host.hasSuffix(".opencode.ai")
}

/// Mirrors OpenCodeChannel.normalizedSessionId.
func normalizedSessionId(_ raw: String?) -> String? {
    guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !s.isEmpty,
          !s.hasPrefix(draftSessionPrefix) else { return nil }
    return s
}

/// Mirrors the per-request hook OpenCodeChannel.attach installs: the id is read from a live resolver at
/// request time, not captured when the provider is made.
func openCodeHook(inChannel: Bool,
                  resolveSessionId: @escaping () -> String?,
                  existing: (() -> [String: String])? = nil) -> () -> [String: String] {
    guard inChannel else { return { existing?() ?? [:] } }
    return {
        var headers = existing?() ?? [:]
        if headers[openCodeSessionHeader] == nil,
           let sid = normalizedSessionId(resolveSessionId()) {
            headers[openCodeSessionHeader] = sid
        }
        return headers
    }
}

let realSession = "3F71FD1D-5374-4254-8786-02C9A06FB787"

// MARK: - [1] Host matching

print("\n[1] Only OpenCode's own hosts match")
for good in [
    "https://opencode.ai/zen/go/v1",
    "https://opencode.ai",
    "opencode.ai/zen/go/v1",
    "  https://opencode.ai/zen/go/v1  ",
    "https://API.OpenCode.AI/zen/go/v1",
    "https://api.opencode.ai/v1",
    "http://opencode.ai/v1",
] { check("matches: \(good)", isOpenCodeBaseURL(good)) }

print("\n[2] Look-alike hosts must NOT match (this is why substring is wrong)")
for bad in [
    "https://opencode.ai.mycorp.net/v1",
    "https://my-opencode.ai-proxy.example/v1",
    "https://notopencode.ai/v1",
    "https://opencode.aix/v1",
    "https://relay.example.com/opencode.ai/v1",
    "https://api.openai.com/v1",
    "https://openrouter.ai/api",
    nil, "", "   ",
] { check("does NOT match: \(bad ?? "<nil>")", isOpenCodeBaseURL(bad), false) }

print("\n[3] The stricter rule genuinely changes behaviour")
let suffixAttack = "https://opencode.ai.mycorp.net/v1"
check("substring test WOULD have matched the look-alike", suffixAttack.contains("opencode.ai"))
check("host test does not", isOpenCodeBaseURL(suffixAttack), false)

// MARK: - Injection

// MARK: - [2] The channel decides, not the URL

print("\n[2] Membership is the gate — a relay in the channel still gets the header")
let relayHook = openCodeHook(inChannel: true, resolveSessionId: { realSession })
checkEq("relay in channel → header present", relayHook()[openCodeSessionHeader], realSession)

let officialButNotInChannel = openCodeHook(inChannel: false, resolveSessionId: { realSession })
check("an instance NOT in the channel never gets the header",
      officialButNotInChannel()[openCodeSessionHeader] == nil)

// MARK: - [3] Per-request resolution (the first-turn fix)

print("\n[3] A draft promoted mid-conversation is picked up with no rebuild")
var liveId: String? = nil
let hook = openCodeHook(inChannel: true, resolveSessionId: { liveId })

check("turn 1 while still a draft → omitted, never faked", hook()[openCodeSessionHeader] == nil)
liveId = realSession
checkEq("turn 2, same provider → header now present",
        hook()[openCodeSessionHeader], realSession)
checkEq("turn 3 → still present and unchanged",
        hook()[openCodeSessionHeader], realSession)

print("\n[4] The id is stable across every request of the conversation")
var seen = Set<String>()
for _ in 0..<50 { seen.insert(hook()[openCodeSessionHeader] ?? "<missing>") }
checkEq("one id for every request", seen, [realSession])

print("\n[5] A draft placeholder is never sent")
for placeholder in ["__new__ABC", "__new__\(realSession)"] {
    var v: String? = placeholder
    let h = openCodeHook(inChannel: true, resolveSessionId: { v })
    check("placeholder \"\(placeholder.prefix(12))…\" omitted", h()[openCodeSessionHeader] == nil)
    v = realSession
    checkEq("…and the real id lands once promoted", h()[openCodeSessionHeader], realSession)
}

print("\n[6] Blank / empty ids are omitted, not sent as empty")
for empty in ["", "   ", "\n"] {
    let h = openCodeHook(inChannel: true, resolveSessionId: { empty })
    check("blank session omitted", h()[openCodeSessionHeader] == nil)
}

print("\n[7] An explicitly-set value wins over the inference")
let preset = openCodeHook(inChannel: true, resolveSessionId: { realSession },
                          existing: { [openCodeSessionHeader: "explicitly-set"] })
checkEq("pre-existing value preserved", preset()[openCodeSessionHeader], "explicitly-set")

print("\n[8] The hook composes with an existing per-request hook")
let composed = openCodeHook(inChannel: true, resolveSessionId: { realSession },
                            existing: { ["x-other": "kept"] })
checkEq("the other hook's header survives", composed()["x-other"], "kept")
checkEq("and ours is added alongside", composed()[openCodeSessionHeader], realSession)

// MARK: - Anti-drift

print("\n[9] Shipping source still matches these assumptions")
func sourceOf(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if rel == "NativeOffloads/ModelUseOffloadBridge.swift" {
        return ["ModelUseOffloadBridge.swift", "ModelUseOffloadBridge+Media.swift"]
            .compactMap { try? String(contentsOf: here.appendingPathComponent("NativeOffloads/" + $0), encoding: .utf8) }
            .joined(separator: "\n")
    }
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

let ch = sourceOf("Providers/OpenAI/OpenCodeChannel.swift")
check("the dedicated channel exists", ch.contains("enum OpenCodeChannel"))
check("header constant present",
      ch.contains("static let sessionHeader = \"x-opencode-session\""))
check("host match is anchored, not a substring test",
      ch.contains("host == serviceHost || host.hasSuffix(\".\" + serviceHost)"))
let chCode = ch.split(separator: "\n")
    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    .joined(separator: "\n")
check("does NOT use a bare substring test in CODE",
      chCode.contains("base.contains(\"opencode.ai\")"), false)
check("(sanity) the comment explaining the pitfall is still there",
      ch.contains("a substring test fires"))
check("the draft placeholder is rejected",
      ch.contains("!s.hasPrefix(Self.draftSessionPrefix)"))

check("attaches via perRequestHeaders", ch.contains("provider.perRequestHeaders = { body in"))
check("resolves the id lazily", ch.contains("resolveSessionId: @escaping @Sendable () -> String?"))
check("does NOT stamp extraHeaders (the bug being fixed)",
      chCode.contains("extraHeaders"), false)
check("composes with an existing hook", ch.contains("existing?(body) ?? [:]"))

let inst = sourceOf("Providers/ProviderInstance.swift")
check("instances expose channel membership", inst.contains("var isOpenCodeChannel: Bool"))
check("non-OpenAI families can never join",
      inst.contains("case .anthropic, .gemini, .antigravity, .unsupported:"))

let f = sourceOf("Providers/LLMProviderFactory.swift")
check("old applyOpenCodeSession removed", f.contains("static func applyOpenCodeSession"), false)
check("old isOpenCodeBaseURL removed", f.contains("static func isOpenCodeBaseURL"), false)
check("factory gates on channel membership", f.contains("instance.isOpenCodeChannel"))
check("factory offers a live-resolver form",
      f.contains("resolveSessionId: @escaping @Sendable () -> String?"))

let vm = sourceOf("Agent/Chat/AIChatViewModel+ProviderFactory.swift")
check("the instance path passes a LIVE resolver, not a captured value",
      vm.contains("resolveSessionId: { box.value }"))
check("the static path still offers the resolver form",
      vm.contains("resolveSessionId: @escaping @Sendable () -> String?"))

let vmMain = chatViewModelSource()
check("sessionId didSet updates the off-actor mirror",
      vmMain.contains("openCodeSessionBox.value = sessionId"))
check("the box is owned per conversation", vmMain.contains("let openCodeSessionBox = OpenCodeSessionBox()"))

let bridge = sourceOf("NativeOffloads/ModelUseOffloadBridge.swift")
check("model_use passes its caller session",
      bridge.contains("OpenCodeChannel.normalizedSessionId(callerSid)"))

let quick = sourceOf("Views/Providers/ModelQuickTestSheet.swift")
check("quick test builds its provider with a fresh random session id",
      quick.contains("static func quickTestSessionId() -> String { UUID().uuidString }")
      && quick.contains("try await LLMProviderFactory.makeProvider(for: entry, sessionId: quickTestSessionId())"))
check("both the text and the image test go through it",
      quick.components(separatedBy: "let provider = try await quickTestProvider(for: entry)").count - 1 == 2)
check("no quick test path builds a provider without a session id",
      quick.contains("LLMProviderFactory.makeProvider(for: entry)"), false)

print("\n[10] Every entry point carries a session id")
let compaction = sourceOf("Agent/Chat/AIChatViewModel+Compaction.swift")
check("compaction builds through the shared factory with the LIVE session",
      compaction.contains("LLMProviderFactory.makeProvider(for: entry, resolveSessionId: { box.value })"))
check("the hand-written duplicate factory is gone (it skipped the channel, overrides and Azure)",
      vm.contains("static func makeLLMProvider("), false)
check("no default nil session id on the static agent factory (callers must decide)",
      vm.contains("sessionId: String? = nil"), false)
check("no default nil session id on LLMProviderFactory.makeProvider",
      f.contains("sessionId: String? = nil"), false)
check("one-off id helper exists on the channel",
      ch.contains("static func oneOffSessionId() -> String"))
let correction = sourceOf("Providers/Voice/CorrectionStrategy.swift")
check("voice correction is its own one-off conversation",
      correction.contains("makeAgentProvider(for: resolved.entry, sessionId: OpenCodeChannel.oneOffSessionId())"))
let vision = sourceOf("Providers/VisionGroupResolver.swift")
check("Vision describe is its own one-off conversation",
      vision.contains("makeAgentProvider(for: entry, sessionId: OpenCodeChannel.oneOffSessionId())"))
let titleGen = sourceOf("Agent/Chat/AIChatViewModel+TitleGeneration.swift")
check("folder suggestion is its own one-off conversation",
      titleGen.contains("AIChatViewModel.makeAgentProvider(for: entry, sessionId: OpenCodeChannel.oneOffSessionId())"))
check("model_use with no caller session still gets an id",
      bridge.contains("sessionId: OpenCodeChannel.normalizedSessionId(callerSid) ?? OpenCodeChannel.oneOffSessionId()"))

let oai = sourceOf("Providers/OpenAI/OpenAIProvider.swift")
func body(of signature: String, in src: String) -> String {
    guard let r = src.range(of: signature) else { return "" }
    let rest = src[r.upperBound...]
    let end = rest.range(of: "\n    func ")?.lowerBound ?? rest.endIndex
    return String(rest[..<end])
}
for fn in ["func rawPassthroughRequest(", "func generateImage(", "func editImage("] {
    check("\(fn)…) applies perRequestHeaders", body(of: fn, in: oai).contains("perRequestHeaders?("))
}

print("\n" + String(repeating: "\u{2500}", count: 60))
