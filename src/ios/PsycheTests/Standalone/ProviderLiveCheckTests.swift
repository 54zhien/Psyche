import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}
func run(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

let fallback = source("Agent/Chat/AIChatViewModel+Fallback.swift")
let strings = source("Localizable.xcstrings")
guard let block = between(fallback, "// BEGIN ProviderAvailabilityRules", "// END ProviderAvailabilityRules") else {
    print("❌ ProviderAvailabilityRules block not found"); exit(1)
}

// AppLocalized returns the key, so the harness sees the English source text.
let prelude = """
import Foundation
func AppLocalized(_ key: String) -> String { key }
"""

let tests = """
typealias Rules = ProviderAvailabilityRules
let identity = Rules.Identity(entryId: "e", modelName: "Atlas", instanceId: "p", instanceLabel: "Relay")
precondition(Rules.problem(instanceExists: false, instanceEnabled: false) == .removed)
precondition(Rules.problem(instanceExists: false, instanceEnabled: true) == .removed)
precondition(Rules.problem(instanceExists: true, instanceEnabled: false) == .disabled)
precondition(Rules.problem(instanceExists: true, instanceEnabled: true) == nil)
for problem in [Rules.Problem.removed, .disabled] {
    let message = Rules.message(problem, identity: identity)
    precondition(message.contains("Relay") && message.contains("Atlas"))
}
"""
let testURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift")
try (prelude + "\n" + block + "\n" + tests).write(to: testURL, atomically: true, encoding: .utf8)
defer { try? FileManager.default.removeItem(at: testURL) }
let result = run("/usr/bin/env", ["swift", testURL.path])
check("direct provider availability rule and error messages \(result.1)", result.0 == 0)
let guarded = between(fallback, "if let hit = providerProblem(forEntryId: checkedEntryId)", "currentProvider.streamAgentMessage(")
check("check provider immediately before sending", guarded?.contains("throw LLMError.providerError") == true)
check("runtime can report removed providers from saved identities", fallback.contains("providerIdentities[entryId]"))
check("a retry follows a manual model change", fallback.contains("checkedEntryId = entry.id"))
for key in ["The provider %@ was removed", "The provider %@ is disabled"] {
    check("translated provider message", strings.contains(key))
}

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
