#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    print(ok ? "  ✅ \(label)" : "  ❌ \(label)")
    if !ok { failures += 1 }
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let src = ["AIChatViewModel+Persistence.swift", "AIChatViewModel+Persistence+LoadSession.swift", "AIChatViewModel+Persistence+HistoryRecovery.swift", "AIChatViewModel+Persistence+SessionSetup.swift", "AIChatViewModel+Persistence+MessageEncoding.swift", "AIChatViewModel+Persistence+PersonaReminder.swift", "AIChatViewModel+Persistence+EffectiveHistory.swift", "AIChatViewModel+Persistence+ImageParts.swift"].map { (try? String(contentsOf: root.appendingPathComponent("Agent/Chat/" + $0), encoding: .utf8)) ?? "" }.joined(separator: "\n")
check("source readable", !src.isEmpty)

print("▶️  merge loop order")
let skip = src.range(of: "// [T-invisible-user-row-merge]")
let breakLog = src.range(of: "// Real user message — finalize any pending assistant and start fresh")
let reset = src.range(of: "            currentAssistant = nil\n            msg.sourceSortOrder = raw.sortOrder")
check("the invisible-row skip exists", skip != nil)
check("it runs BEFORE the chain break (log + currentAssistant = nil)",
      skip != nil && breakLog != nil && reset != nil
      && skip!.lowerBound < breakLog!.lowerBound && breakLog!.lowerBound < reset!.lowerBound)
if let skip, let breakLog {
    let block = String(src[skip.lowerBound..<breakLog.lowerBound])
    check("same 'renders nothing' rule as before: no text, no attachments, no blocks",
          block.contains("msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,")
          && block.contains("msg.attachments.isEmpty,") && block.contains("msg.blocks.isEmpty {"))
    check("its tool results reach the open message's calls (tool result + hidden note rows)",
          block.contains("if let assistant = currentAssistant {\n                    Self.applyToolResults(from: raw, to: assistant, mediaResolver: resolver)\n                }\n                continue"))
}
if let breakLog, let end = src.range(of: "loadedUIMessages.append(msg)\n        }", range: breakLog.upperBound..<src.endIndex) {
    check("the message is built once: no second toChatMessage after the break",
          !src[breakLog.upperBound..<end.lowerBound].contains("raw.toChatMessage("))
} else { check("break-to-append span found", false) }

print("\n▶️  chain rule over the field session's shape")
func assistantMessages(_ rows: String, skipInvisibleFirst: Bool) -> Int {
    var count = 0, open = false
    for r in rows {
        switch r {
        case "A": if !open { count += 1; open = true }
        case "R": continue
        case "I": if skipInvisibleFirst { continue }; open = false
        default: open = false
        }
    }
    return count
}
let field = "UARARIARA"
check("old rule: the reminder split the run into 2 messages", assistantMessages(field, skipInvisibleFirst: false) == 2)
check("fixed: one run, one message", assistantMessages(field, skipInvisibleFirst: true) == 1)
check("a visible user message still starts a new turn", assistantMessages("UARAUARA", skipInvisibleFirst: true) == 2)

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
