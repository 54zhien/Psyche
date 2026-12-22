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

struct Sync {
    var binding = false, last: Bool? = nil, focused = false, leaving = false, writeBack: Bool
    mutating func update() {
        let changed = last != binding
        last = binding
        guard changed, binding != focused else { return }
        if binding {
            if leaving { if writeBack { binding = false; last = false }; return }
            focused = true
        }
    }
}
for writeBack in [false, true] {
    var s = Sync(writeBack: writeBack)
    s.leaving = true
    s.binding = true; s.update()
    s.leaving = false
    s.binding = true; s.update()
    if writeBack { check("NEW: a later focus request works", s.focused) }
    else { check("OLD: reproduces — later focus request is a no-op", !s.focused && s.binding) }
}

print("\nsource")
let bar = ["ChatInputBar.swift", "ChatInputBar+PastableUITextView.swift", "ChatInputBar+PastableTextView.swift", "ChatInputBar+Coordinator.swift", "ChatInputBar+Support.swift"].map { source("Views/Chat/" + $0) }.joined(separator: "\n")
check("refusal writes the binding back",
      bar.contains("if coordinator.parent.isFocused { coordinator.parent.isFocused = false }\n                        coordinator.lastRequestedFocus = false"))
check("a cancelled swipe restores binding + request before refocusing",
      bar.contains("coordinator?.lastRequestedFocus = true\n                            coordinator?.parent.isFocused = true"))

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
