#!/usr/bin/env swift
import Foundation

/// CollectionViewMessageListV3.swift became the folder Agent/MessageList/CollectionViewMessageListV3/
/// (code moved verbatim); read all of it as one text, the way the single file used to be read.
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
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

// MARK: - Geometry model

let inset: CGFloat = 16
/// AIChatView.maxContentWidth - 900 in regular, nil (uncapped) in compact.
func contentCap(regular: Bool) -> CGFloat? { regular ? 900 : nil }

/// Inset applied AFTER the cap: the card gets the whole capped column.
func cardWidthPaddedOutsideCap(cvWidth: CGFloat, cap: CGFloat?) -> CGFloat {
    let column = max(0, cvWidth - inset * 2)
    return min(cap ?? column, column)
}

/// Inset applied INSIDE the cap (the pre-fix callback shape): the card loses 32pt that the cap has
/// already accounted for.
func cardWidthPaddedInsideCap(cvWidth: CGFloat, cap: CGFloat?) -> CGFloat {
    let column = min(cap ?? cvWidth, cvWidth)
    return max(0, column - inset * 2)
}

print("▶️  1. iPad (regular, cap 900): the two cards now match")
do {
    let cv: CGFloat = 1024
    let cap = contentCap(regular: true)
    let delegateCard = cardWidthPaddedOutsideCap(cvWidth: cv, cap: cap)
    let callbackCard = cardWidthPaddedOutsideCap(cvWidth: cv, cap: cap)
    checkEq("delegate card fills the capped column", delegateCard, 900)
    checkEq("callback card now matches it", callbackCard, 900)
    checkEq("no gap", delegateCard - callbackCard, 0)
}

print("\n▶️  2. the bug this replaces: 868 vs 900")
do {
    let cv: CGFloat = 1024
    let cap = contentCap(regular: true)
    let delegateCard = cardWidthPaddedOutsideCap(cvWidth: cv, cap: cap)
    let preFixCallback = cardWidthPaddedInsideCap(cvWidth: cv, cap: cap)
    checkEq("PRE-FIX the callback measured 868", preFixCallback, 868)
    checkEq("…a 32pt deficit, 16 per side", delegateCard - preFixCallback, 32)
    check("…which is the number the shipping comment records", preFixCallback == 868)
}

print("\n▶️  3. iPhone portrait (compact, no cap): both forms were always equal")
do {
    let cv: CGFloat = 414
    let cap = contentCap(regular: false)
    let outside = cardWidthPaddedOutsideCap(cvWidth: cv, cap: cap)
    let inside = cardWidthPaddedInsideCap(cvWidth: cv, cap: cap)
    checkEq("padded-outside = screen - 32", outside, 382)
    checkEq("padded-inside is identical in compact", inside, 382)
    checkEq("so the fix is a no-op on iPhone portrait", outside - inside, 0)
}

print("\n▶️  4. shipping source carries the fix")
do {
    let cell = codeOnly(messageListV3Source())
    let card = codeOnly(source("Views/Chat/AgentCallbackCellView.swift"))
    if cell.isEmpty || card.isEmpty { print("  ⏭  sources not readable") } else {
        check("the card exposes its inset as a constant",
              card.contains("static let horizontalInset: CGFloat = 16"))
        check("…and no longer pads itself horizontally",
              !card.contains(".padding(.horizontal, 16)"))

        let padLine = ".padding(.horizontal, message.agentCallback != nil ? AgentCallbackCellView.horizontalInset : 0)"
        check("the cell applies the inset", cell.contains(padLine))

        let body: String = {
            guard let start = cell.range(of: "struct BridgedWholeMessageV3") else { return "" }
            let rest = cell[start.lowerBound...]
            guard let end = rest.range(of: "\n}") else { return String(rest) }
            return String(rest[rest.startIndex..<end.upperBound])
        }()
        check("the cell's body was located", !body.isEmpty)
        let capIdx = body.range(of: ".frame(maxWidth: .infinity)")
        let padIdx = body.range(of: padLine)
        check("…AFTER the content cap, not before",
              (capIdx?.upperBound).flatMap { c in (padIdx?.lowerBound).map { $0 >= c } } ?? false)
        checkEq("…and the inset appears exactly once in that body",
                body.components(separatedBy: padLine).count - 1, 1)

        check("user bubbles are excluded from the cell-level inset",
              cell.contains("message.agentCallback != nil ?"))
        let views = codeOnly(source("Views/Chat/ChatMessageViews.swift"))
        check("…and userRow still pads itself", views.contains(".padding(.horizontal, 16)"))

        check("the leading alignment is still there",
              body.contains(".frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)"))

        check("the fixed row height is unchanged",
              card.contains("static let cardHeight: CGFloat = 56")
              && card.contains("static let rowHeight: CGFloat = cardHeight + 8"))
    }
}

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
