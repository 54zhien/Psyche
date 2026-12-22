import Foundation

// MARK: - VoiceTextSanitizer

enum VoiceTextSanitizer {

    /// Strip common Markdown syntax + emoji / non-speakable symbols and tidy whitespace.
    static func sanitize(_ text: String) -> String {
        var s = stripMarkdown(text)
        s = rewriteBareURLs(s)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(s.unicodeScalars.count)
        for scalar in s.unicodeScalars {
            out.append(isSpeakable(scalar) ? scalar : " ")
        }
        s = String(out)
        return s
            .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Remove the common Markdown syntax that shouldn't be pronounced, keeping the visible text.
    private static func stripMarkdown(_ text: String) -> String {
        var s = text
        func sub(_ pattern: String, _ replacement: String) {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        sub("```[\\s\\S]*?```", " ")
        sub("`([^`]+)`", "$1")
        s = rewriteMarkdownLinks(s)
        sub("\\*\\*([^*]+)\\*\\*", "$1")
        sub("__([^_]+)__", "$1")
        sub("\\*([^*]+)\\*", "$1")
        sub("(?<!\\w)_([^_]+)_(?!\\w)", "$1")
        sub("~~([^~]+)~~", "$1")
        sub("(?m)^\\s{0,3}#{1,6}\\s*", "")
        sub("(?m)^\\s{0,3}>\\s?", "")
        sub("(?m)^\\s{0,3}[-*+]\\s+", "")
        sub("(?m)^\\s{0,3}\\d+[.)]\\s+", "")
        sub("(?m)^\\s*\\|?[-:| ]+\\|?\\s*$", " ")
        sub("\\|", " ")
        sub("(?m)^\\s*([-*_])\\1{2,}\\s*$", " ")
        sub("(?<!\\w)_+|_+(?!\\w)", "")
        sub("[*~`]{1,}", "")
        return s
    }

    // MARK: - Link handling

    /// Rewrite Markdown links/images `[desc](url)` / `.[.
    private static func rewriteMarkdownLinks(_ text: String) -> String {
        let pattern = "!?\\[([^\\]]*)\\]\\(([^)\\s]+)[^)]*\\)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let desc = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let url = ns.substring(with: m.range(at: 2))
            result += desc.isEmpty ? linkPhrase(for: url) : desc
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// Replace bare http(s) URLs in plain text with "<host> 的链接".
    private static func rewriteBareURLs(_ text: String) -> String {
        let pattern = "https?://[^\\s)\\]]+"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            result += linkPhrase(for: ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// "<host> 的链接" - host stripped of a leading "www.".
    private static func linkPhrase(for url: String) -> String {
        let host = hostOf(url)
        return host.isEmpty ? "链接" : "\(host) 的链接"
    }

    private static func hostOf(_ url: String) -> String {
        if let h = URL(string: url)?.host { return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        var s = url
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let slash = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { s = String(s[..<slash]) }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        return s
    }

    /// True if the scalar should be spoken (kept).
    private static func isSpeakable(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x80 { return true }

        let v = s.value
        switch v {
        case 0x200B...0x200F,
             0xFE00...0xFE0F,
             0x2190...0x21FF,
             0x2300...0x23FF,
             0x2460...0x24FF,
             0x2500...0x257F,
             0x2580...0x259F,
             0x25A0...0x25FF,
             0x2600...0x26FF,
             0x2700...0x27BF,
             0x2B00...0x2BFF,
             0x1F000...0x1FAFF,
             0xE0000...0xE007F:
            return false
        default:
            break
        }
        if (0x1F1E6...0x1F1FF).contains(v) { return false }
        if v == 0x20E3 { return false }
        return true
    }
}
