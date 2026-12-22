#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

struct Msg { var parts: [String]; var reasoningEcho: String? = nil; var dbMessageId: String? = nil }
var anchor = Msg(parts: ["text", "image"], reasoningEcho: "enc", dbMessageId: "ANCHOR")
let rebuilt = Msg(parts: ["text", "[image placeholder]"])
check("OLD: rebuilding drops the anchor id (lookup would fail)", rebuilt.dbMessageId == nil)
anchor.parts = ["text", "[image placeholder]"]
check("NEW: in-place edit keeps dbMessageId", anchor.dbMessageId == "ANCHOR")
check("NEW: in-place edit keeps reasoningEcho", anchor.reasoningEcho == "enc")

print("\nsource")
let off = source("Agent/Chat/AIChatViewModel+Offloading.swift")
let vm = source("Agent/Chat/AIChatViewModel.swift")
check("image eviction edits parts in place", off.contains("agentHistory[mi].parts = newParts"))
check("retry cleanup edits parts in place", vm.contains("agentHistory[i].parts = cleaned  // [T-history-rebuild-keeps-ids]"))
check("in-loop orphan sweep edits parts in place", vm.contains("agentHistory[i].parts = cleanedParts  // [T-history-rebuild-keeps-ids]"))
let rebuildPattern = try! NSRegularExpression(pattern: #"agentHistory\[[A-Za-z_]+\]\s*=\s*AgentMessage\("#)
for (name, text) in [("Offloading", off), ("AIChatViewModel", vm)] {
    let n = rebuildPattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    check("no `agentHistory[i] = AgentMessage(` rebuild left in \(name) (found \(n))", n == 0)
}

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
