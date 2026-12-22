//
//  PopKeyboardReleaseTests.swift
//  Psyche
//

import Foundation

/// The chat page's sources, read as one text: AIChatView.swift (state and `body`) first, then every
/// other file under Views/Chat/AIChatView/ - the old single AIChatView.swift was split into them.
func chatViewSource() -> String {
    let ios = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = ios.appendingPathComponent("Views/Chat/AIChatView")
    let main = dir.appendingPathComponent("AIChatView.swift")
    let rest = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "AIChatView.swift" }
        .sorted { $0.path < $1.path }
    return ([main] + rest).compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let chat = chatViewSource()
let bar = ["ChatInputBar.swift", "ChatInputBar+PastableUITextView.swift", "ChatInputBar+PastableTextView.swift", "ChatInputBar+Coordinator.swift", "ChatInputBar+Support.swift"].compactMap { try? String(contentsOf: root.appendingPathComponent("Views/Chat/" + $0), encoding: .utf8) }.joined(separator: "\n")
check("source found", !chat.isEmpty)

print("\n▶️  timing model")
enum Pop { case button, swipe(committed: Bool) }
func releases(_ p: Pop) -> (atStart: Bool, atLift: Bool) {
    switch p {
    case .button: return (true, false)
    case .swipe(let committed): return (false, committed)
    }
}
check("back button: released at transition start", releases(.button) == (true, false))
check("swipe committed: released when the finger lifts", releases(.swipe(committed: true)) == (false, true))
check("swipe cancelled: keyboard untouched", releases(.swipe(committed: false)) == (false, false))
check("source: non-interactive runs immediately",
      chat.contains("guard let coordinator = transitionCoordinator, coordinator.isInteractive else {\n                action()\n                return\n            }"))
check("source: interactive waits for the lift and skips a cancel",
      chat.contains("coordinator.notifyWhenInteractionChanges { [weak self] context in\n                guard !context.isCancelled else { return }\n                self?.action()"))
check("hook view never takes touches", chat.contains("v.isUserInteractionEnabled = false"))
check("hook refreshes its action on update", chat.contains("controller.action = action"))
check("chat attaches the hook, which ends editing",
      chat.contains(".background(ViewWillDisappearHook(action: {") && chat.contains("released the keyboard before the transition"))
guard let hook = chat.range(of: ".background(ViewWillDisappearHook(action: {"),
      let disappear = chat.range(of: ".onDisappear {\n            composerAttachmentPanel.cancel()\n            isChatViewVisible = false") else {
    check("hook and onDisappear located", false); exit(1)
}
check("hook sits on the same chain, just before onDisappear", hook.lowerBound < disappear.lowerBound
      && chat.distance(from: hook.upperBound, to: disappear.lowerBound) < 800)
check("onDisappear keeps its own release as the backstop",
      chat.contains("chat onDisappear — released a lingering first responder"))

check("hook clears the focus state through the channel (no view capture)",
      chat.contains(".background(ViewWillDisappearHook(action: { [composerActions, composerAttachmentPanel, pageLeaveLatch] in\n            pageLeaveLatch.markLeaving()\n            composerAttachmentPanel.cancel()\n            _ = composerActions.send(.releaseFocus)"))
check("channel handles releaseFocus", chat.contains("case .releaseFocus: inputFocused = false; return true"))
check("focus sync skips re-focus while the page is leaving",
      bar.contains("if w.isMovingFromParent || w.isBeingDismissed { return (true, w.transitionCoordinator) }")
      && bar.contains("skipping becomeFirstResponder — page is leaving"))

check("focus sync skips the page the transition is leaving (view-based)",
      bar.contains("for tc in [w.transitionCoordinator, w.navigationController?.transitionCoordinator].compactMap({ $0 }) {")
      && bar.contains("view.isDescendant(of: from)"))
check("refocus decision is logged", bar.contains("[updateUIView] refocus check leaving="))

print("\n▶️  latched hold model")
final class Hold {
    var hold = false, focused = true, restored = false
    func externalResign(leaving: Bool) { focused = false; if leaving { hold = true } }
    func asyncRefocus(leavingNow: Bool) { if !(leavingNow || hold) { focused = true } }
    func transitionEnded(cancelled: Bool) { hold = false; if cancelled { focused = true; restored = true } }
}
do {
    let h = Hold()
    h.externalResign(leaving: true)
    h.asyncRefocus(leavingNow: false)
    check("hold blocks the refocus even when the late check says 'not leaving'", !h.focused)
    h.transitionEnded(cancelled: true)
    check("a cancelled swipe restores focus and drops the hold", h.focused && h.restored && !h.hold)
    let c = Hold(); c.externalResign(leaving: true); c.transitionEnded(cancelled: false)
    check("a committed pop drops the hold without refocusing", !c.focused && !c.hold)
    let o = Hold(); o.externalResign(leaving: false); o.asyncRefocus(leavingNow: false)
    check("a resign that is not a page leaving holds nothing", !o.hold)
}
check("source: hold latched at resign time", bar.contains("if isLeaving { holdFocusForTransition = true }"))
check("source: transition completion releases the hold", bar.contains("self?.holdFocusForTransition = false"))
check("source: refocus honours the hold", bar.contains("let leaving = leavingNow || coordinator.holdFocusForTransition"))
check("source: focus gained clears the hold", bar.contains("// Focus is back (user tap or restore): no transition hold applies.\n            holdFocusForTransition = false"))
check("a cancelled swipe gets its focus back",
      bar.contains("guard context.isCancelled, let tv, let coordinator,")
      && bar.contains("tv.window != nil, !tv.isFirstResponder else { return }"))

print("\n▶️  edge-triggered focus sync model")
final class Sync {
    var binding = true, focused = true, last: Bool? = true, becomeCalls = 0
    func update() {
        let changed = last != binding; last = binding
        if changed && binding != focused { focused = binding; if binding { becomeCalls += 1 } }
    }
    func externalResign() { focused = false; binding = false; last = false }
}
do {
    let s = Sync()
    s.focused = false
    s.update()
    check("resign by someone else is not reverted by the next update", !s.focused && s.becomeCalls == 0)
    let t = Sync(); t.externalResign(); t.update()
    check("external resign is written back to the binding", !t.binding && !t.focused)
    t.binding = true; t.update()
    check("a later inputFocused = true still focuses (binding was not stale)", t.focused && t.becomeCalls == 1)
}
check("source: sync acts only when the request changed",
      bar.contains("if coordinator.lastRequestedFocus != wantsFocus {")
      && bar.contains("if wantsFocus != hasFocus {"))
check("source: external resign writes the binding back",
      bar.contains("if !isResigningForSync {")
      && bar.contains("if parent.isFocused { parent.isFocused = false }"))
check("source: own resign is marked",
      bar.contains("coordinator.isResigningForSync = true\n                        tv.resignFirstResponder()"))
check("source: modal-blocked focus retries later", bar.contains("coordinator.lastRequestedFocus = nil"))
check("source: cancelled swipe restores focus after an external resign",
      bar.contains("pasteLog.debug(\"[Coordinator] swipe cancelled — restoring focus\")"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)"); exit(1) }
