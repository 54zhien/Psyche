#!/usr/bin/env swift
// [T-retry-badge-footer-gap] → [T-retry-log-sheet]
//
// History: during an automatic retry the "↻ N" stream-interrupt badge row
// appeared under "<name> is thinking…" with nothing re-measuring the footer,
// so SwiftUI centred the taller content in the stale 22pt cell and the
// indicator rode ~15pt up into the name row (iPhone 11, mock endpoint). That
// was fixed by observing `streamInterruptCount` and re-measuring.
//
// Keep retry controls off the typing row even when a stream retry is active.
// Recovery and the log belong to the floating notice above the composer.
//
// Run: swift RetryBadgeFooterGapTests.swift
import Foundation

/// [T-messagelist-v3-split] CollectionViewMessageListV3.swift became the folder
/// Agent/MessageList/CollectionViewMessageListV3/ (code moved verbatim); read all
/// of it as one text, the way the single file used to be read.
func messageListV3Source() -> String {
    let ios = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = ios.appendingPathComponent("Agent/MessageList/CollectionViewMessageListV3")
    let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
    return files.sorted { $0.path < $1.path }
        .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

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
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r1 = s.range(of: a), let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { return nil }
    return String(s[r1.upperBound..<r2.lowerBound])
}

let list = messageListV3Source()
let blockView = source("Views/Chat/AssistantBlockView.swift")
check("the live indicator is sized like the chat avatar",
      blockView.contains("size: BotBubbleMetrics.avatarSize, botID: botID, activity: work.phase == .idle ? .thinking : work.phase, live: true"))
check("stream interruptions no longer add a separate row",
      !list.contains("streamInterruptBadge") && !list.contains("streamInterruptCount"))
let shape = between(list, "struct FooterHeightShape: Equatable {", "\n        }\n") ?? ""
check("FooterHeightShape no longer carries the badge field",
      !shape.isEmpty && !shape.contains("showsInterruptBadge"))
check("the badge's subscription and re-measure helper are gone",
      !list.contains("lastMessageInterruptBadgeSub") && !list.contains("func remeasureFooter("))
let composer = source("Views/Chat/AIChatView/AIChatView+InputBar.swift")
check("the conversation list renders no retry buttons",
      !list.contains("RetryMarkerButton") && !list.contains("RetryLogSheet(key:")
      && !list.contains("resumeBanner"))
check("the composer capsule opens the active conversation's retry log",
      composer.contains("retryLog.isRetrying(key: vm.retryLogKey)")
      && composer.contains(".sheet(isPresented: $showRetryLog)")
      && composer.contains("RetryLogSheet(key: vm.retryLogKey)"))
check("automatic retries still report their countdown",
      composer.contains("Text(\"Retry in \\(vm.autoRetryCountdown)s (\\(vm.autoRetryAttempt)/\\(AIChatViewModel.retryDelays.count))\")"))

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
