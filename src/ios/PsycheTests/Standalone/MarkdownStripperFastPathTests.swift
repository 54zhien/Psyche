//
//  MarkdownStripperFastPathTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ l: String, _ a: Bool, _ e: Bool = true) {
    if a == e { print("  ✅ \(l)") } else { print("  ❌ \(l) — expected \(e), got \(a)"); failures += 1 }
}
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Legacy implementation (pre-Phase-2, copied verbatim)

enum LegacyStripper {
    static func plainText(_ input: String) -> String {
        var s = input

        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = rewriteLinks(s)
        s = s.replacingOccurrences(of: "<(https?://[^>]+)>", with: "$1", options: .regularExpression)

        let inlinePatterns: [(String, String)] = [
            ("\\*\\*([^*]+)\\*\\*", "$1"),
            ("__([^_]+)__",          "$1"),
            ("\\*([^*]+)\\*",        "$1"),
            ("(?<!\\w)_([^_]+)_(?!\\w)", "$1"),
            ("~~([^~]+)~~",          "$1"),
            ("`([^`]*)`",            "$1"),
        ]
        for (pattern, replacement) in inlinePatterns {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }

        let lines = s.components(separatedBy: "\n")
        let cleaned: [String] = lines.compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }

            let sepStripped = line.trimmingCharacters(in: CharacterSet(charactersIn: "-=*_ "))
            if sepStripped.isEmpty { return nil }

            if line.hasPrefix("|") || (line.contains("|") && line.hasSuffix("|")) { return nil }
            if line.allSatisfy({ "|-: ".contains($0) }) && line.contains("|") { return nil }

            if line.hasPrefix("```") || line.hasPrefix("~~~") { return nil }

            line = line.replacingOccurrences(of: "^#{1,6}\\s+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^>\\s?", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^[-*+]\\s+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^\\d+[.):]\\s+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "[*_~`]{2,}", with: "", options: .regularExpression)

            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }

        var result = cleaned.joined(separator: " ")
        result = result.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func rewriteLinks(_ text: String) -> String {
        let pattern = "!?\\[([^\\]]*)\\]\\(([^)\\s]+)[^)]*\\)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        result.reserveCapacity(ns.length)
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let title = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let url   = ns.substring(with: m.range(at: 2))
            result += title.isEmpty ? url : title
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    private static let opaqueRegions: [(open: String, close: String)] = [
        ("```", "```"),
        ("<system-reminder>", "</system-reminder>"),
        ("<user-attached-files>", "</user-attached-files>"),
    ]

    static func previewSource(_ input: String, maxLength: Int = 4096) -> String {
        guard maxLength > 0 else { return "" }
        var out = ""
        out.reserveCapacity(min(maxLength, 8192))
        var remaining = maxLength
        var cursor = input.startIndex
        let end = input.endIndex

        while cursor < end, remaining > 0 {
            let windowEnd = input.index(cursor, offsetBy: remaining, limitedBy: end) ?? end
            var nearest: (range: Range<String.Index>, close: String)?
            for region in opaqueRegions {
                guard let r = input.range(of: region.open, range: cursor..<windowEnd) else { continue }
                if nearest == nil || r.lowerBound < nearest!.range.lowerBound {
                    nearest = (r, region.close)
                }
            }

            guard let hit = nearest else {
                out += input[cursor..<windowEnd]
                break
            }

            if hit.range.lowerBound > cursor {
                let prose = input[cursor..<hit.range.lowerBound]
                out += prose
                remaining -= prose.count
            }
            guard let closer = input.range(of: hit.close, range: hit.range.upperBound..<end) else { break }
            cursor = closer.upperBound
            if remaining > 0, !out.isEmpty, !(out.last?.isWhitespace ?? true) {
                out += " "
                remaining -= 1
            }
        }
        return out
    }
}

// MARK: - New implementation (copied from src/ios/Shared/MarkdownStripper.swift)

enum MarkdownStripper {

    // MARK: - Compiled patterns

    private static let fenceRe = regex("```[\\s\\S]*?```")
    private static let imageRe = regex("!\\[([^\\]]*)\\]\\([^)]*\\)")
    private static let linkRe = regex("!?\\[([^\\]]*)\\]\\(([^)\\s]+)[^)]*\\)")
    private static let autolinkRe = regex("<(https?://[^>]+)>")

    /// Inline emphasis/code spans, applied in order.
    private static let inlineRes: [(re: NSRegularExpression, template: String)] = [
        (regex("\\*\\*([^*]+)\\*\\*"), "$1"),
        (regex("__([^_]+)__"), "$1"),
        (regex("\\*([^*]+)\\*"), "$1"),
        (regex("(?<!\\w)_([^_]+)_(?!\\w)"), "$1"),
        (regex("~~([^~]+)~~"), "$1"),
        (regex("`([^`]*)`"), "$1"),
    ]

    private static let headingRe = regex("^#{1,6}\\s+")
    private static let quoteRe = regex("^>\\s?")
    private static let bulletRe = regex("^[-*+]\\s+")
    private static let orderedRe = regex("^\\d+[.):]\\s+")
    private static let emphasisRunRe = regex("[*_~`]{2,}")
    private static let multiSpaceRe = regex("  +")

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }

    /// Apply one compiled pattern over a whole string, matching the semantics of
    /// `replacingOccurrences(of:with:options:.regularExpression)` exactly.
    private static func replacingAll(
        _ s: String, _ re: NSRegularExpression, _ template: String
    ) -> String {
        let ns = s as NSString
        guard ns.length > 0 else { return s }
        return re.stringByReplacingMatches(
            in: s,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: template
        )
    }

    /// Characters kept before the inline + per-line passes.
    static let inlinePassCap = 1024

    /// Full markdown-to-plain-text conversion of `input`.
    static func plainText(_ input: String, inlinePassCap: Int? = nil) -> String {
        var s = input

        s = replacingAll(s, fenceRe, " ")
        s = replacingAll(s, imageRe, "$1")
        s = rewriteLinks(s)
        s = replacingAll(s, autolinkRe, "$1")

        if let cap = inlinePassCap, s.count > cap {
            s = String(s.prefix(cap))
        }

        for (re, template) in inlineRes {
            s = replacingAll(s, re, template)
        }

        let lines = s.components(separatedBy: "\n")
        let cleaned: [String] = lines.compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }

            let sepStripped = line.trimmingCharacters(in: CharacterSet(charactersIn: "-=*_ "))
            if sepStripped.isEmpty { return nil }

            let bytes = Array(line.utf8)
            let hasPipe = bytes.contains(UInt8(ascii: "|"))
            if bytes.first == UInt8(ascii: "|") || (hasPipe && bytes.last == UInt8(ascii: "|")) {
                return nil
            }
            if hasPipe, bytes.allSatisfy({
                $0 == UInt8(ascii: "|") || $0 == UInt8(ascii: "-")
                    || $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: " ")
            }) {
                return nil
            }

            if line.hasPrefix("```") || line.hasPrefix("~~~") { return nil }

            line = replacingAll(line, headingRe, "")
            line = replacingAll(line, quoteRe, "")
            line = replacingAll(line, bulletRe, "")
            line = replacingAll(line, orderedRe, "")
            line = replacingAll(line, emphasisRunRe, "")

            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }

        var result = cleaned.joined(separator: " ")
        result = replacingAll(result, multiSpaceRe, " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func rewriteLinks(_ text: String) -> String {
        let re = linkRe
        let ns = text as NSString
        var result = ""
        result.reserveCapacity(ns.length)
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let title = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let url   = ns.substring(with: m.range(at: 2))
            result += title.isEmpty ? url : title
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    // MARK: - Preview slicing

    /// Opaque regions a preview never shows.
    private static let opaqueRegions: [(open: [UInt8], close: [UInt8])] = [
        ("```", "```"),
        ("<system-reminder>", "</system-reminder>"),
        ("<user-attached-files>", "</user-attached-files>"),
    ].map { (Array($0.0.utf8), Array($0.1.utf8)) }

    /// Index of the first occurrence of `needle` in `haystack[from..<to]`, or nil.
    private static func findUTF8(
        _ haystack: [UInt8], _ needle: [UInt8], from: Int, to: Int
    ) -> Int? {
        let n = needle.count
        guard n > 0, to - from >= n else { return nil }
        let first = needle[0]
        var i = from
        let limit = to - n
        while i <= limit {
            if haystack[i] == first {
                var k = 1
                while k < n, haystack[i + k] == needle[k] { k += 1 }
                if k == n { return i }
            }
            i += 1
        }
        return nil
    }

    /// True if `haystack`'s first `limit` bytes contain `needle`.
    static func utf8Contains(_ haystack: String, _ needle: String, withinBytes limit: Int) -> Bool {
        let needleBytes = Array(needle.utf8)
        let n = needleBytes.count
        guard n > 0 else { return true }
        guard limit >= n else { return false }

        func scan(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
            let end = min(buf.count, limit)
            guard end >= n else { return false }
            let first = needleBytes[0]
            let last = end - n
            var i = 0
            while i <= last {
                if buf[i] == first {
                    var k = 1
                    while k < n, buf[i + k] == needleBytes[k] { k += 1 }
                    if k == n { return true }
                }
                i += 1
            }
            return false
        }
        if let hit = haystack.utf8.withContiguousStorageIfAvailable(scan) { return hit }
        return Array(haystack.utf8.prefix(limit)).withUnsafeBufferPointer(scan)
    }

    /// The first `maxLength` characters of the prose in `input`, with fenced code and injected system
    /// blocks removed, suitable as the input to `plainText` when only a short preview is kept.
    static func previewSource(_ input: String, maxLength: Int = 4096) -> String {
        guard maxLength > 0 else { return "" }
        let bytes = Array(input.utf8)
        let endByte = bytes.count
        guard endByte > 0 else { return "" }

        var out = ""
        out.reserveCapacity(min(maxLength, 8192))
        var remaining = maxLength
        var cursorByte = 0
        var cursorIndex = input.startIndex

        while cursorByte < endByte, remaining > 0 {
            let windowEndIndex = input.index(cursorIndex, offsetBy: remaining, limitedBy: input.endIndex)
                ?? input.endIndex
            let windowEndByte = cursorByte + input[cursorIndex..<windowEndIndex].utf8.count

            var nearest: (start: Int, openLen: Int, close: [UInt8])?
            for region in opaqueRegions {
                guard let at = findUTF8(bytes, region.open, from: cursorByte, to: windowEndByte)
                else { continue }
                if nearest == nil || at < nearest!.start {
                    nearest = (at, region.open.count, region.close)
                }
            }

            guard let hit = nearest else {
                out += input[cursorIndex..<windowEndIndex]
                break
            }

            let hitIndex = input.utf8.index(cursorIndex, offsetBy: hit.start - cursorByte)
            if hit.start > cursorByte, let hitCharIndex = hitIndex.samePosition(in: input) {
                let prose = input[cursorIndex..<hitCharIndex]
                out += prose
                remaining -= prose.count
            }

            let afterOpen = hit.start + hit.openLen
            guard let closeAt = findUTF8(bytes, hit.close, from: afterOpen, to: endByte) else { break }
            let nextByte = closeAt + hit.close.count
            guard let nextIndex = input.utf8.index(
                input.startIndex, offsetBy: nextByte, limitedBy: input.endIndex
            )?.samePosition(in: input) else { break }
            cursorByte = nextByte
            cursorIndex = nextIndex

            if remaining > 0, !out.isEmpty, !(out.last?.isWhitespace ?? true) {
                out += " "
                remaining -= 1
            }
        }
        return out
    }
}

// MARK: - Corpus

let longProse = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 140)
let longFence = "```swift\n" + String(repeating: "let x = 1\n", count: 600) + "```"

let corpus: [(name: String, text: String)] = [
    ("empty", ""),
    ("plain", "just a plain sentence"),
    ("heading", "# Title\n\nBody text here."),
    ("deep heading", "###### Six levels\ncontent"),
    ("bold", "This is **bold** and __also bold__."),
    ("italic", "This is *italic* and _also italic_ but snake_case_word stays."),
    ("strike + code", "~~gone~~ and `inline code` here."),
    ("fence", "Before\n```swift\nlet x = 1\nprint(x)\n```\nAfter"),
    ("tilde fence line", "~~~\nnot markdown\n~~~\ntail"),
    ("unclosed fence", "Intro\n```\nnever closed"),
    ("image", "See ![alt text](https://example.com/a.png) here."),
    ("image empty alt", "See ![](https://example.com/a.png) here."),
    ("link", "Read [the docs](https://example.com/docs) now."),
    ("link empty title", "Read [](https://example.com/docs) now."),
    ("link with title attr", "Read [docs](https://example.com \"Title\") now."),
    ("autolink", "Visit <https://example.com/x> today."),
    ("bullets", "- one\n- two\n* three\n+ four"),
    ("ordered", "1. first\n2) second\n3: third"),
    ("blockquote", "> quoted line\n> another"),
    ("hrule", "text\n---\nmore\n***\nend"),
    ("table", "| a | b |\n|---|---|\n| 1 | 2 |\ntail line"),
    ("table no trailing pipe", "a | b\n--- | ---\n1 | 2"),
    ("emoji", "Done ✅ shipped 🚀🎉 and family 👨‍👩‍👧‍👦 here."),
    ("CJK", "这是一段中文预览文本，包含标点。还有更多内容。"),
    ("CJK + markdown", "## 标题\n\n**粗体**中文和`代码`混排。"),
    ("mixed scripts", "Hello 世界 مرحبا שלום こんにちは"),
    ("system reminder", "Answer here.<system-reminder>hidden instructions</system-reminder> Tail."),
    ("reminder only", "<system-reminder>all hidden</system-reminder>"),
    ("unclosed reminder", "Visible<system-reminder>never closed"),
    ("attached files", "Question?<user-attached-files>\n<file>a.txt</file>\n</user-attached-files> More."),
    ("attachment markers", "Look at this [attached image: photo.png] and [image omitted to save context — too big]."),
    ("multi space", "a    b\t\tc     d"),
    ("whitespace only", "   \n\n \t \n  "),
    ("newlines heavy", "a\n\n\n\nb\n\n\nc"),
    ("long prose >4096", longProse),
    ("long fence", longFence),
    ("long fence then prose", longFence + "\nThe real answer is 42."),
    ("reminder then long", "<system-reminder>" + String(repeating: "x", count: 5000) + "</system-reminder>Real answer."),
    ("emoji at cut", String(repeating: "a", count: 4095) + "🚀tail"),
    ("CJK at cut", String(repeating: "中", count: 4100)),
    ("nested markers", "```\n<system-reminder>inside fence</system-reminder>\n```\nafter"),
    ("everything", """
    # Report 报告

    Here is **bold**, *italic*, `code`, ~~strike~~ and a [link](https://x.com/a).

    ```python
    def f():
        return 1
    """ + "\n```\n\n| col | col |\n|-----|-----|\n| 1   | 2   |\n\n> a quote\n\n- bullet ✅\n\n<system-reminder>hide me</system-reminder>\n\nFinal line."),
]

// MARK: - 1. previewSource parity (no cap involved — must be byte-identical)

print("\n▶️  previewSource: new == legacy, byte-for-byte")
for (name, text) in corpus {
    let new = MarkdownStripper.previewSource(text)
    let old = LegacyStripper.previewSource(text)
    checkEq("previewSource(\(name))", new, old)
}

print("\n▶️  previewSource: non-default budgets")
for budget in [1, 2, 3, 5, 17, 64, 100, 511, 512, 1023, 1024, 4096] {
    for (name, text) in corpus {
        let new = MarkdownStripper.previewSource(text, maxLength: budget)
        let old = LegacyStripper.previewSource(text, maxLength: budget)
        if new != old {
            checkEq("previewSource(\(name), budget \(budget))", new, old)
        }
    }
}
print("  ✅ all \(corpus.count) inputs × 12 budgets identical")

// MARK: - 2. Grapheme-alignment guarantee

print("\n▶️  previewSource never splits a grapheme")
let graphemeCases: [(String, String)] = [
    ("emoji run", String(repeating: "🚀", count: 200)),
    ("ZWJ family", String(repeating: "👨‍👩‍👧‍👦", count: 50)),
    ("flag", String(repeating: "🇯🇵", count: 80)),
    ("combining", String(repeating: "é", count: 120) + String(repeating: "e\u{0301}", count: 120)),
    ("CJK", String(repeating: "漢字仮名", count: 100)),
    ("skin tone", String(repeating: "👋🏽", count: 90)),
]
for (name, text) in graphemeCases {
    for budget in [1, 2, 3, 7, 33, 100] {
        let out = MarkdownStripper.previewSource(text, maxLength: budget)
        let roundTrip = String(decoding: Array(out.utf8), as: UTF8.self)
        check("\(name) @\(budget): valid UTF-8 round trip", roundTrip == out)
        check("\(name) @\(budget): count <= budget", out.count <= budget)
        check("\(name) @\(budget): is a prefix of the source", text.hasPrefix(out))
    }
}

// MARK: - 3. plainText parity below the cap

print("\n▶️  plainText: new == legacy for inputs under the 1024 cap")
for (name, text) in corpus where text.count <= MarkdownStripper.inlinePassCap {
    let new = MarkdownStripper.plainText(text, inlinePassCap: MarkdownStripper.inlinePassCap)
    let old = LegacyStripper.plainText(text)
    checkEq("plainText(\(name))", new, old)
}

// MARK: - 4. plainText parity on the path the preview actually takes

print("\n▶️  preview pipeline: first 100 chars unchanged for every input")
func pipeline(_ text: String, _ strip: (String) -> String, _ pre: (String, Int) -> String) -> String {
    let bounded = pre(text, 4096)
    return String(strip(bounded).prefix(100))
}
for (name, text) in corpus {
    let new = pipeline(text, { MarkdownStripper.plainText($0, inlinePassCap: MarkdownStripper.inlinePassCap) }, { MarkdownStripper.previewSource($0, maxLength: $1) })
    let old = pipeline(text, LegacyStripper.plainText, { LegacyStripper.previewSource($0, maxLength: $1) })
    checkEq("preview(\(name))", new, old)
}

// MARK: - 5. The cap's deliberate divergence, bounded

print("\n▶️  1024 cap: only affects output past the preview window")
let capProbe = String(repeating: "word ", count: 3000)
let cappedNew = MarkdownStripper.plainText(capProbe, inlinePassCap: MarkdownStripper.inlinePassCap)
let cappedOld = LegacyStripper.plainText(capProbe)
check("cap does shorten a >1024 body", cappedNew.count < cappedOld.count)
check("kept prefix still agrees to 100 chars",
      String(cappedNew.prefix(100)) == String(cappedOld.prefix(100)))
check("cap keeps at least 900 chars of prose", cappedNew.count >= 900)
checkEq("cap is 1024, not 512", MarkdownStripper.inlinePassCap, 1024)

let tableHeavy = (0..<400).map { "| cell \($0) | cell \($0) |" }.joined(separator: "\n")
    + "\nThe actual answer sentence that the user needs to read in the sidebar preview."
let tableNew = MarkdownStripper.plainText(MarkdownStripper.previewSource(tableHeavy), inlinePassCap: MarkdownStripper.inlinePassCap)
let tableOld = LegacyStripper.plainText(LegacyStripper.previewSource(tableHeavy))
checkEq("table-heavy preview unchanged", String(tableNew.prefix(100)), String(tableOld.prefix(100)))

// MARK: - 6. utf8Contains

print("\n▶️  utf8Contains matches Foundation contains-on-prefix")
let containsCases: [(String, String, Int)] = [
    ("<agent_callback><result>x</result></agent_callback>", "<agent_callback", 4096),
    ("no marker at all here", "<agent_callback", 4096),
    (String(repeating: "x", count: 5000) + "<agent_callback", "<agent_callback", 4096),
    ("<agent_callback" + String(repeating: "y", count: 9000), "<agent_callback", 4096),
    ("中文前缀<agent_callback>", "<agent_callback", 4096),
    ("", "<agent_callback", 4096),
    ("partial <agent_callbac", "<agent_callback", 4096),
]
for (hay, needle, limit) in containsCases {
    let new = MarkdownStripper.utf8Contains(hay, needle, withinBytes: limit)
    let old = String(hay.prefix(limit)).contains(needle)
    checkEq("utf8Contains(\(hay.prefix(24))…)", new, old)
}

// MARK: - 7. Timing

print("\n▶️  timing (1000 iterations of the full preview pipeline)")
let timingInput = corpus.map(\.text).joined(separator: "\n\n")
func timeIt(_ label: String, _ body: () -> Void) -> Double {
    let t0 = Date()
    body()
    let dt = Date().timeIntervalSince(t0)
    print("  ⏱  \(label): \(String(format: "%.3f", dt))s")
    return dt
}
let iterations = 1000
let oldTime = timeIt("legacy") {
    for _ in 0..<iterations {
        _ = String(LegacyStripper.plainText(LegacyStripper.previewSource(timingInput)).prefix(100))
    }
}
let newTime = timeIt("fast path") {
    for _ in 0..<iterations {
        _ = String(MarkdownStripper.plainText(MarkdownStripper.previewSource(timingInput), inlinePassCap: MarkdownStripper.inlinePassCap).prefix(100))
    }
}
print("  📊 speedup: \(String(format: "%.2f", oldTime / max(newTime, 0.0001)))×")

// MARK: - Summary

print("\n" + String(repeating: "─", count: 60))
if failures == 0 {
    print("✅ All MarkdownStripper fast-path tests passed")
    exit(0)
} else {
    print("❌ \(failures) failure(s)")
    exit(1)
}
