#!/usr/bin/env swift
// The foreground conversation recovers above the composer. Historical errors
// and the live typing row still take part in the transcript spacing policy.
import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    print(ok ? "  ✅ \(label)" : "  ❌ \(label)")
    if !ok { failures += 1 }
}
let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    if rel == "Agent/MessageList/MessageListLayout.swift" {
        return ["Agent/MessageList/MessageListLayout.swift", "Agent/MessageList/MessageListLayoutSupport.swift"].compactMap { try? String(contentsOf: iosRoot.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }
    return (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}
func ordered(_ s: String, _ parts: [String]) -> Bool {
    var from = s.startIndex
    for p in parts {
        guard let r = s.range(of: p, range: from..<s.endIndex) else { return false }
        from = r.upperBound
    }
    return true
}

let V3 = "Agent/MessageList/CollectionViewMessageListV3/"
let footerHeight = source(V3 + "Coordinator/MessageListV3Coordinator+FooterHeight.swift")
let bridges = source(V3 + "Coordinator/MessageListV3Coordinator+BridgeUpdates.swift")
let snapshot = source(V3 + "Coordinator/MessageListV3Coordinator+Snapshot.swift")
let layout = source("Agent/MessageList/MessageListLayout.swift")
let view = source(V3 + "Cells/BridgedAssistantFooterV3.swift")
check("sources readable", ![footerHeight, bridges, snapshot, layout, view].contains(""))

print("[1] One prominence rule")
let prominent = between(footerHeight, "func isFooterProminent(", "func refreshFooterHug(") ?? ""
let composer = source("Views/Chat/AIChatView/AIChatView+InputBar.swift")
check("only historical errors and live activity reserve space in normal chat",
      prominent.contains("let hasError = footerMsg?.error != nil && !(replyOnly && isLastMsg)")
      && prominent.contains("return hasError || isActive"))
check("the snapshot seed uses it (no second copy)",
      snapshot.contains("footerProminent = isFooterProminent(footerMsgId, footerMessage: footerMsg,")
      && !snapshot.contains("let showsResume = isLastMsg"))
check("recovery is a floating capsule even on entry",
      !view.contains("resumeBanner") && composer.contains("vm.canResume")
      && composer.contains("PsycheFloatingGlassSurface(shape: Capsule()")
      && composer.contains("if interrupted { vm.resume() } else { vm.retry() }"))

print("[2] A shape flip re-applies the policy")
let flip = between(bridges, "if !isInitialBridgeSetup, afterShape != beforeShape {", "AppLogger(") ?? ""
check("updateBridge refreshes the hug next to the height invalidation",
      ordered(flip, ["invalidateFooterHeightCaches(messageId: message.id)",
                     "refreshFooterHug(messageId: message.id, message: message, in: messages)"]))
check("historical errors participate in the footer shape",
      (between(bridges, "struct FooterHeightShape: Equatable {", "init(") ?? "").contains("let historicalError: Bool"))
let refresh = between(footerHeight, "func refreshFooterHug(", "func invalidateFooterHeightCaches(") ?? ""
check("refresh the height even if the spacing policy stays the same",
      ordered(refresh, ["indexPath(for: .assistantFooter(messageId))?.item",
                        "isFooterProminent(messageId, footerMessage: message, messages: messages, vm: vm)",
                        "layout.setEstimatedHeight(footer.estimate, at: idx)",
                        "layout.setFooterHug(!prominent, at: idx)",
                        "layout.invalidateLayout()"]))

print("[3] Layout")
let setter = between(layout, "func setFooterHug(_ hug: Bool, at index: Int) -> Bool {", "}") ?? ""
check("setFooterHug reports a change against the default (hug)",
      setter.contains("let changed = (footerHugByIndex[index] ?? true) != hug") && setter.contains("return changed"))
check("prepare() still reads the policy with hug as the default",
      layout.contains("&& (withLayoutCacheLock { footerHugByIndex[i + 1] ?? true })"))

print(failures == 0 ? "ALL PASSED" : "❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
