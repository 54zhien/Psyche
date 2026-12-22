import Foundation

private let htmlMetaLogger = AppLogger(category: "WebAppHtmlMeta")

/// Pulls a default title and a candidate icon URL out of an HTML file at rest.
enum WebAppHtmlMetadata {
    struct Parsed {
        let title: String?
        /// Icon URL as it appeared in the HTML (relative or absolute).
        let iconHref: String?
    }

    /// Read at most `maxBytes` bytes of the HTML and return what the implementation can glean.
    static func parse(htmlURL: URL, maxBytes: Int = 64 * 1024) -> Parsed {
        guard let handle = try? FileHandle(forReadingFrom: htmlURL) else {
            htmlMetaLogger.warning("parse: cannot open \(htmlURL.lastPathComponent)")
            return Parsed(title: nil, iconHref: nil)
        }
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: maxBytes) ?? Data()
        } catch {
            htmlMetaLogger.warning("parse: read failed \(error)")
            return Parsed(title: nil, iconHref: nil)
        }
        let head = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return Parsed(
            title: extractTitle(head),
            iconHref: extractIconHref(head)
        )
    }

    // MARK: - Title

    /// Find `<title>...</title>`, case-insensitive, first match.
    private static func extractTitle(_ html: String) -> String? {
        guard let openStart = html.range(of: "<title", options: .caseInsensitive) else { return nil }
        guard let openEnd = html.range(of: ">", range: openStart.upperBound..<html.endIndex) else { return nil }
        guard let closeStart = html.range(of: "</title>", options: .caseInsensitive,
                                          range: openEnd.upperBound..<html.endIndex) else { return nil }
        let raw = String(html[openEnd.upperBound..<closeStart.lowerBound])
        let cleaned = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - Icon

    /// Locate the first usable `<link rel="...icon...">` and return its `href`.
    private static func extractIconHref(_ html: String) -> String? {
        let priorities = [
            "apple-touch-icon",
            "apple-touch-icon-precomposed",
            "icon",
            "shortcut icon",
        ]
        for rel in priorities {
            if let href = findLinkHref(html, relMatching: rel) {
                return href
            }
        }
        return nil
    }

    private static func findLinkHref(_ html: String, relMatching wantedRel: String) -> String? {
        var cursor = html.startIndex
        while cursor < html.endIndex,
              let openStart = html.range(of: "<link", options: .caseInsensitive, range: cursor..<html.endIndex),
              let openEnd = html.range(of: ">", range: openStart.upperBound..<html.endIndex) {
            let tag = String(html[openStart.lowerBound..<openEnd.upperBound])
            cursor = openEnd.upperBound
            guard let rel = attribute(tag, name: "rel")?.lowercased() else { continue }
            let tokens = rel.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let wantedTokens = wantedRel.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let allPresent = wantedTokens.allSatisfy { tokens.contains($0) }
            if !allPresent { continue }
            if let href = attribute(tag, name: "href")?.trimmingCharacters(in: .whitespaces),
               !href.isEmpty {
                return href
            }
        }
        return nil
    }

    /// Extract a single attribute value from a tag string.
    private static func attribute(_ tag: String, name: String) -> String? {
        let lower = tag.lowercased()
        let needle = "\(name.lowercased())="
        guard let attrStart = lower.range(of: needle) else { return nil }
        let valStart = tag.index(tag.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: attrStart.upperBound))
        guard valStart < tag.endIndex else { return nil }
        let firstChar = tag[valStart]
        if firstChar == "\"" || firstChar == "'" {
            let quote = firstChar
            let inner = tag.index(after: valStart)
            guard let close = tag.range(of: String(quote), range: inner..<tag.endIndex) else { return nil }
            return decodeEntities(String(tag[inner..<close.lowerBound]))
        } else {
            var end = valStart
            while end < tag.endIndex, !tag[end].isWhitespace, tag[end] != ">" {
                end = tag.index(after: end)
            }
            return decodeEntities(String(tag[valStart..<end]))
        }
    }

    /// Decode the small set of HTML entities likely to appear in titles and href attributes.
    private static func decodeEntities(_ s: String) -> String {
        var out = s
        let map: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
        ]
        for (entity, char) in map {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }

    /// Resolve a relative `iconHref` against the HTML's directory and return the resulting host file URL if
    /// it exists.
    static func resolveLocalIconURL(href: String, htmlURL: URL) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//") || lower.hasPrefix("data:") {
            return nil
        }
        let baseDir = htmlURL.deletingLastPathComponent()
        let resolved: URL
        if trimmed.hasPrefix("/") {
            resolved = baseDir.appendingPathComponent(String(trimmed.dropFirst())).standardizedFileURL
        } else {
            resolved = baseDir.appendingPathComponent(trimmed).standardizedFileURL
        }
        if FileManager.default.fileExists(atPath: resolved.path) {
            return resolved
        }
        return nil
    }
}
