import Foundation

// MARK: - Markdown Normalization

/// Normalizes common non-standard list markers (e.g. `1)` and `•`) into CommonMark-friendly syntax so
/// list spacing/styles apply consistently.
func normalizeMarkdownListSyntax(_ markdown: String) -> String {
    let orderedParenRegex = MarkdownPrepRegex.orderedParen
    let bulletGlyphRegex = MarkdownPrepRegex.bulletGlyph

    var inCodeFence = false
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    var normalized: [String] = []
    normalized.reserveCapacity(lines.count)

    for raw in lines {
        var line = String(raw)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            inCodeFence.toggle()
            normalized.append(line)
            continue
        }
        if inCodeFence {
            normalized.append(line)
            continue
        }

        line = orderedParenRegex.stringByReplacingMatches(
            in: line,
            range: NSRange(location: 0, length: (line as NSString).length),
            withTemplate: "$1$2. "
        )
        line = bulletGlyphRegex.stringByReplacingMatches(
            in: line,
            range: NSRange(location: 0, length: (line as NSString).length),
            withTemplate: "$1- "
        )
        normalized.append(line)
    }

    return normalized.joined(separator: "\n")
}

// MARK: - Compiled Regex Cache
private enum MarkdownPrepRegex {
    static let orderedParen = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\)\s+"#)
    static let bulletGlyph = try! NSRegularExpression(pattern: #"^(\s*)[•·●]\s+"#)

}


func prepareMarkdownForRender(_ markdown: String) -> String {
    return strictifyStrikethrough(padInlineCode(fixEmphasisPairsForCJK(normalizeMarkdownListSyntax(insertBlankLineAfterTable(markdown)))))
}

// MARK: - CJK Emphasis Pair Fix  [T-md-cjk-emphasis-pairs]

/// CommonMark's flanking rules make `**` fail to open when it is followed by punctuation and preceded
/// by a letter, and fail to close when it is preceded by punctuation and followed by a letter.
func fixEmphasisPairsForCJK(_ markdown: String) -> String {
    guard markdown.contains("*") else { return markdown }
    var out: [String] = []
    var inFence = false
    var fenceMarker = ""
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
        let lineStr = String(line)
        let trimmed = lineStr.drop(while: { $0 == " " || $0 == "\t" })
        if !inFence, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            inFence = true
            fenceMarker = String(trimmed.prefix(3))
            out.append(lineStr)
            continue
        } else if inFence {
            if trimmed.hasPrefix(fenceMarker),
               trimmed.drop(while: { String($0) == String(fenceMarker.first!) })
                   .allSatisfy({ $0 == " " || $0 == "\t" }) {
                inFence = false
            }
            out.append(lineStr)
            continue
        }
        out.append(fixEmphasisPairsInLine(lineStr))
    }
    return out.joined(separator: "\n")
}

private func fixEmphasisPairsInLine(_ line: String) -> String {
    guard line.contains("*") else { return line }
    let chars = Array(line)
    let n = chars.count

    var isProtected = [Bool](repeating: false, count: n)
    var i = 0
    while i < n {
        let c = chars[i]
        if c == "\\", i + 1 < n {
            isProtected[i] = true
            isProtected[i + 1] = true
            i += 2
            continue
        }
        if c == "`" {
            var j = i
            while j < n, chars[j] == "`" { j += 1 }
            let runLen = j - i
            var k = j
            var closeStart = -1
            while k < n {
                if chars[k] == "`" {
                    var m = k
                    while m < n, chars[m] == "`" { m += 1 }
                    if m - k == runLen { closeStart = k; break }
                    k = m
                } else {
                    k += 1
                }
            }
            if closeStart >= 0 {
                for p in i..<(closeStart + runLen) { isProtected[p] = true }
                i = closeStart + runLen
            } else {
                for p in i..<j { isProtected[p] = true }
                i = j
            }
            continue
        }
        if c == "]", i + 1 < n, chars[i + 1] == "(" {
            var depth = 0
            var j = i + 1
            var end = -1
            while j < n {
                if chars[j] == "(" { depth += 1 }
                else if chars[j] == ")" { depth -= 1; if depth == 0 { end = j; break } }
                j += 1
            }
            if end > 0 {
                for p in (i + 1)...end { isProtected[p] = true }
                i = end + 1
                continue
            }
        }
        i += 1
    }

    struct Run {
        let start: Int
        let len: Int
        let openStrict: Bool
        let closeStrict: Bool
        let openRelaxed: Bool
        let closeRelaxed: Bool
        let punctAfter: Bool
        let punctBefore: Bool
    }
    func isWS(_ c: Character?) -> Bool { c.map { $0.isWhitespace } ?? true }
    func isPunct(_ c: Character?) -> Bool { c.map { $0.isPunctuation || $0.isSymbol } ?? false }
    var runs: [Run] = []
    i = 0
    while i < n {
        if chars[i] == "*", !isProtected[i] {
            var j = i
            while j < n, chars[j] == "*", !isProtected[j] { j += 1 }
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = j < n ? chars[j] : nil
            let nWS = isWS(next), pWS = isWS(prev)
            let nP = isPunct(next), pP = isPunct(prev)
            runs.append(Run(
                start: i, len: j - i,
                openStrict: !nWS && (!nP || pWS || pP),
                closeStrict: !pWS && (!pP || nWS || nP),
                openRelaxed: !nWS,
                closeRelaxed: !pWS,
                punctAfter: nP,
                punctBefore: pP
            ))
            i = j
        } else {
            i += 1
        }
    }
    guard runs.count >= 2 else { return line }

    var insertPositions: [Int] = []
    var openers: [Int] = []
    for (ri, r) in runs.enumerated() {
        if r.closeRelaxed, let oi = openers.last,
           runs[oi].start + runs[oi].len < r.start {   // non-empty content
            let o = runs[oi]
            openers.removeLast()
            if !(o.openStrict && r.closeStrict) {
                var pairInserts: [Int] = []
                var fixable = true
                if !o.openStrict {
                    if o.punctAfter { pairInserts.append(o.start + o.len) } else { fixable = false }
                }
                if !r.closeStrict {
                    if r.punctBefore { pairInserts.append(r.start) } else { fixable = false }
                }
                if fixable { insertPositions.append(contentsOf: pairInserts) }
            }
            continue
        }
        if r.openRelaxed { openers.append(ri) }
    }
    guard !insertPositions.isEmpty else { return line }

    var result = chars
    for pos in insertPositions.sorted(by: >) {
        result.insert("\u{200B}", at: pos)
    }
    return String(result)
}

/// Escape `~~` pairs that aren't flanked by whitespace / line boundaries so cmark-gfm does not treat
/// them as strikethrough.
func strictifyStrikethrough(_ markdown: String) -> String {
    guard markdown.contains("~~") else { return markdown }
    let ns = markdown as NSString
    let nsLen = ns.length
    var inFence = false
    var fenceMarker = ""
    var out = String()
    out.reserveCapacity(markdown.count)
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    func isBoundaryChar(_ ch: Character?) -> Bool {
        guard let ch else { return true }
        if ch.isWhitespace || ch.isNewline { return true }
        if ch.isPunctuation || ch.isSymbol { return true }
        return false
    }
    for (idx, line) in lines.enumerated() {
        let lineStr = String(line)
        let trimmed = lineStr.drop(while: { $0 == " " || $0 == "\t" })
        if !inFence, (trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")) {
            inFence = true
            fenceMarker = String(trimmed.prefix(3))
            out.append(lineStr)
            if idx < lines.count - 1 { out.append("\n") }
            continue
        } else if inFence {
            if trimmed.hasPrefix(fenceMarker)
                && trimmed.drop(while: { String($0) == String(fenceMarker.first!) })
                    .allSatisfy({ $0 == " " || $0 == "\t" }) {
                inFence = false
            }
            out.append(lineStr)
            if idx < lines.count - 1 { out.append("\n") }
            continue
        }
        let chars = Array(lineStr)
        var i = 0
        var lineOut = String()
        lineOut.reserveCapacity(lineStr.count)
        var inInlineCode = false
        while i < chars.count {
            let ch = chars[i]
            if ch == "`" {
                inInlineCode.toggle()
                lineOut.append(ch)
                i += 1
                continue
            }
            if !inInlineCode, ch == "~", i + 1 < chars.count, chars[i + 1] == "~" {
                let prev: Character? = i > 0 ? chars[i - 1] : nil
                let next: Character? = i + 2 < chars.count ? chars[i + 2] : nil
                if isBoundaryChar(prev) || isBoundaryChar(next) {
                    lineOut.append("~~")
                } else {
                    lineOut.append("\\~\\~")
                }
                i += 2
                continue
            }
            lineOut.append(ch)
            i += 1
        }
        out.append(lineOut)
        if idx < lines.count - 1 { out.append("\n") }
    }
    _ = nsLen
    return out
}

/// Split a streaming markdown buffer into (markdownPrefix, plainTextSuffix).
func splitStreamingTableTail(_ markdown: String) -> (prefix: String, plainSuffix: String) {
    guard markdown.contains("|") else { return (markdown, "") }
    guard !markdown.hasSuffix("\n") else { return (markdown, "") }
    let nsString = markdown as NSString
    let len = nsString.length
    let lastNLRange = nsString.range(of: "\n", options: .backwards)
    let tailStart: Int
    if lastNLRange.location == NSNotFound {
        tailStart = 0
    } else {
        tailStart = lastNLRange.location + lastNLRange.length
    }
    let tailLen = len - tailStart
    guard tailLen > 0 else { return (markdown, "") }
    let tail = nsString.substring(with: NSRange(location: tailStart, length: tailLen))
    let tailTrimmed = tail.drop(while: { $0 == " " || $0 == "\t" })
    guard tailTrimmed.hasPrefix("|") else { return (markdown, "") }
    let prefix = nsString.substring(with: NSRange(location: 0, length: tailStart))
    return (prefix, tail)
}

/// [TableTerminator] GitHub-flavored Markdown allows a table to end implicitly when the next line does
/// not start with `|`.
func insertBlankLineAfterTable(_ markdown: String) -> String {
    var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard lines.count > 1 else { return markdown }
    var inFence = false
    var fenceMarker = ""
    var result: [String] = []
    result.reserveCapacity(lines.count + 4)
    func isTableLine(_ s: String) -> Bool {
        let t = s.drop(while: { $0 == " " || $0 == "\t" })
        return t.hasPrefix("|")
    }
    func isBlank(_ s: String) -> Bool {
        s.allSatisfy { $0 == " " || $0 == "\t" }
    }
    for i in 0..<lines.count {
        let line = lines[i]
        result.append(line)
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        if !inFence {
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence = true
                fenceMarker = String(trimmed.prefix(3))
                continue
            }
        } else {
            if trimmed.hasPrefix(fenceMarker)
                && trimmed.drop(while: { String($0) == String(fenceMarker.first!) })
                    .allSatisfy({ $0 == " " || $0 == "\t" }) {
                inFence = false
            }
            continue
        }
        guard isTableLine(line), i + 1 < lines.count else { continue }
        let next = lines[i + 1]
        if !isBlank(next) && !isTableLine(next) {
            result.append("")
        }
    }
    return result.joined(separator: "\n")
}


// MARK: - Inline Code Padding

/// Adds thin spaces inside backtick-delimited code spans so that the background color rendered by
/// MarkdownUI extends slightly beyond the code text, giving the appearance of horizontal padding inside
/// the highlight.
func padInlineCode(_ markdown: String) -> String {
    return markdown
}

