import Foundation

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
