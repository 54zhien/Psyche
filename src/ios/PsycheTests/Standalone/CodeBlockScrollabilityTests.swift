//
//  CodeBlockScrollabilityTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

// MARK: - Reproduced from CodeBlockAttachment

/// Layout constants as they appear in SelectableMarkdownView.
let kBoxCap = 400.0
let kBottomPad = 12.0
func topOffset(hasLanguage: Bool) -> Double { hasLanguage ? 28 : 12 }
func maxCodeHeight(hasLanguage: Bool) -> Double { kBoxCap - topOffset(hasLanguage: hasLanguage) - kBottomPad }

struct ScrollView {
    var contentW = 0.0, contentH = 0.0
    var boundsW = 0.0, boundsH = 0.0
    var insetBottom = kBottomPad
    var showsV = true, showsH = true
    var bounceV = true, bounceH = true
    var scrollEnabled = true
}

/// Mirrors `syncScrollability`.
func syncScrollability(_ s: inout ScrollView, scrollHeight: Double, visibleWidth: Double) {
    let canV = s.contentH > scrollHeight + 0.5
    let canH = s.contentW > visibleWidth + 0.5
    s.showsV = canV; s.showsH = canH
    s.bounceV = canV; s.bounceH = canH
    s.scrollEnabled = canV || canH
}

/// Mirrors the yield decision in `gestureRecognizerShouldBegin`.
func outerYieldsPan(_ s: ScrollView, horizontalSwipe: Bool) -> Bool {
    let usableH = s.boundsH - s.insetBottom
    let canH = s.contentW > s.boundsW + 0.5
    let canV = s.contentH > usableH + 0.5
    return horizontalSwipe ? canH : canV
}

/// Build a block the way makeView does, for `lines` of code at the default font (Menlo at 16.5*0.85 ≈
/// 14pt → lineHeight 17, lineSpacing 4).
func block(lines: Int, longestLineWidth: Double, hasLanguage: Bool = false,
           viewWidth: Double = 340) -> (ScrollView, Double, Double) {
    let lh = 17.0, spacing = 4.0
    let contentH = Double(lines) * lh + Double(max(0, lines - 1)) * spacing
    let scrollH = min(contentH, maxCodeHeight(hasLanguage: hasLanguage))
    var s = ScrollView(contentW: longestLineWidth, contentH: contentH,
                       boundsW: viewWidth, boundsH: scrollH + kBottomPad)
    syncScrollability(&s, scrollHeight: scrollH, visibleWidth: viewWidth)
    return (s, scrollH, viewWidth)
}

print("\n[1] The reported case — a single-line code block")

let (one, _, _) = block(lines: 1, longestLineWidth: 120)
check("no vertical scrollbar", one.showsV, false)
check("no horizontal scrollbar", one.showsH, false)
check("no vertical bounce", one.bounceV, false)
check("scrolling disabled entirely (recognizer leaves arbitration)", one.scrollEnabled, false)
check("a vertical drag is NOT taken by the block", outerYieldsPan(one, horizontalSwipe: false), false)
check("a horizontal drag is NOT taken either", outerYieldsPan(one, horizontalSwipe: true), false)

print("\n[2] A single line that IS too wide — horizontal only")

let (wide, _, _) = block(lines: 1, longestLineWidth: 900)
check("horizontal scrollbar shown", wide.showsH)
check("vertical scrollbar still hidden", wide.showsV, false)
check("scrolling stays enabled", wide.scrollEnabled)
check("horizontal drag goes to the block", outerYieldsPan(wide, horizontalSwipe: true))
check("vertical drag still belongs to the list", outerYieldsPan(wide, horizontalSwipe: false), false)

print("\n[3] A long block — vertical scrolling must still work")

let (tall, _, _) = block(lines: 60, longestLineWidth: 300)
check("vertical scrollbar shown", tall.showsV)
check("scrolling enabled", tall.scrollEnabled)
check("vertical drag goes to the block", outerYieldsPan(tall, horizontalSwipe: false))

print("\n[4] Several short blocks — the everyday case")

for n in [2, 3, 5, 10] {
    let (b, _, _) = block(lines: n, longestLineWidth: 200)
    check("\(n)-line block: no scrollbars, no gesture steal",
          !b.showsV && !b.showsH && !b.scrollEnabled
            && !outerYieldsPan(b, horizontalSwipe: false))
}

print("\n[5] Boundary — exactly filling the visible height")

let (fits, _, _) = block(lines: 17, longestLineWidth: 300)
check("17 lines still fit → no scrollbar", fits.showsV, false)
let (spills, _, _) = block(lines: 19, longestLineWidth: 300)
check("19 lines spill → scrollbar appears", spills.showsV)

print("\n[6] Regression — usable height must exclude the bottom inset")
var naive = ScrollView(contentW: 100, contentH: 380, boundsW: 340, boundsH: 376 + kBottomPad)
let wrongCanV = naive.contentH > naive.boundsH + 0.5
let rightCanV = naive.contentH > (naive.boundsH - naive.insetBottom) + 0.5
check("frame-height test wrongly says 'fits'", wrongCanV, false)
check("inset-aware test correctly says 'scrolls'", rightCanV)
syncScrollability(&naive, scrollHeight: 376, visibleWidth: 340)
check("shipped helper agrees with the inset-aware test", naive.showsV)

print("\n[7] Anti-drift — re-read the shipping source")

let root = FileManager.default.currentDirectoryPath
func source(_ rel: String) -> String {
    var dir = URL(fileURLWithPath: root)
    for _ in 0..<7 {
        let p = dir.appendingPathComponent("src/ios/" + rel).path
        if let s = try? String(contentsOfFile: p, encoding: .utf8) { return s }
        dir = dir.deletingLastPathComponent()
    }
    print("  ⚠️  could not locate \(rel) — skipping drift checks")
    return ""
}

/// The markdown renderer module (Views/Chat/Markdown/, formerly the single file
/// SelectableMarkdownView.swift), read as one text with its files in path order.
func markdownModuleSource() -> String {
    var dir = URL(fileURLWithPath: root)
    for _ in 0..<7 {
        let module = dir.appendingPathComponent("src/ios/Views/Chat/Markdown")
        let files = (FileManager.default.enumerator(at: module, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
        if !files.isEmpty {
            return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        }
        dir = dir.deletingLastPathComponent()
    }
    print("  ⚠️  could not locate Views/Chat/Markdown")
    return ""
}
let src = markdownModuleSource()
if !src.isEmpty {
    check("syncScrollability exists", src.contains("private static func syncScrollability("))
    check("it disables scrolling when neither axis moves",
          src.contains("scrollView.isScrollEnabled = canScrollV || canScrollH"))
    check("makeView calls it", src.contains("Self.syncScrollability(scrollView,"))
    check("the streaming update path calls it too",
          src.components(separatedBy: "Self.syncScrollability(").count - 1 >= 2)
    check("the pan guard uses the SCROLL VIEW, not the text view",
          src.contains("findCodeScrollView(in: subview)"))
    check("the dead isScrollEnabled-on-UITextView guard is gone",
          src.contains("findCodeTextView(in: subview), codeTV.isScrollEnabled"), false)
    check("the pan guard accounts for contentInset.bottom",
          src.contains("codeScroll.bounds.height - codeScroll.contentInset.bottom"))
}

print(failures == 0 ? "\n✅ ALL PASS" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
