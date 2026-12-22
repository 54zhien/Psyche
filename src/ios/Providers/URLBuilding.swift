import Foundation

/// Safe URL joining for provider endpoints.
enum URLBuilding {

    /// Join a base URL with one or more path segments.
    static func join(_ base: String, _ segments: String...) -> String {
        join(base, segments: segments)
    }

    static func join(_ base: String, segments: [String]) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            return mergePathSegments(segments)
        }

        var pathSegments: [String] = []
        var trailingQuery: String?
        var trailingFragment: String?

        for (idx, raw) in segments.enumerated() {
            let isLast = idx == segments.count - 1
            var seg = raw
            if isLast {
                if let hashIdx = seg.firstIndex(of: "#") {
                    trailingFragment = String(seg[seg.index(after: hashIdx)...])
                    seg = String(seg[..<hashIdx])
                }
                if let qIdx = seg.firstIndex(of: "?") {
                    trailingQuery = String(seg[seg.index(after: qIdx)...])
                    seg = String(seg[..<qIdx])
                }
            }
            pathSegments.append(seg)
        }

        if var components = URLComponents(string: trimmedBase) {
            let basePath = components.path
            let appended = mergePathSegments([basePath] + pathSegments)
            components.path = appended.isEmpty ? "" : appended

            if let q = trailingQuery, !q.isEmpty {
                let safeQuery = percentEncodedQueryValue(q)
                if let existing = components.percentEncodedQuery, !existing.isEmpty {
                    components.percentEncodedQuery = existing + "&" + safeQuery
                } else {
                    components.percentEncodedQuery = safeQuery
                }
            }
            if let f = trailingFragment, !f.isEmpty {
                components.percentEncodedFragment = percentEncodedFragmentValue(f)
            }

            if let s = components.string {
                return s
            }
        }

        var result = stripTrailingSlashes(trimmedBase)
        let mergedTail = mergePathSegments(pathSegments)
        if !mergedTail.isEmpty {
            result += mergedTail.hasPrefix("/") ? mergedTail : "/" + mergedTail
        }
        if let q = trailingQuery, !q.isEmpty {
            result += "?" + q
        }
        if let f = trailingFragment, !f.isEmpty {
            result += "#" + f
        }
        return result
    }

    /// `URL` variant.
    static func joinURL(_ base: String, _ segments: String...) -> URL? {
        URL(string: join(base, segments: segments))
    }

    // MARK: - Percent-encoding validation

    /// True if `s` is already a legal value for `percentEncodedQuery` / `percentEncodedFragment`.
    private static func isAlreadyPercentEncoded(_ s: String, allowed: CharacterSet) -> Bool {
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if c == "%" {
                guard i + 2 < scalars.count,
                      isHexDigit(scalars[i + 1]),
                      isHexDigit(scalars[i + 2]) else {
                    return false
                }
                i += 3
                continue
            }
            guard allowed.contains(c) else { return false }
            i += 1
        }
        return true
    }

    private static func isHexDigit(_ c: Unicode.Scalar) -> Bool {
        (c >= "0" && c <= "9") || (c >= "a" && c <= "f") || (c >= "A" && c <= "F")
    }

    /// Return `q` unchanged when it is already a valid encoded query, otherwise percent-encode it so the
    /// assignment cannot abort the process.
    private static func percentEncodedQueryValue(_ q: String) -> String {
        if isAlreadyPercentEncoded(q, allowed: .urlQueryAllowed) {
            return q
        }
        return q.split(separator: "&", omittingEmptySubsequences: false)
            .map { pair -> String in
                let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return halves.map { encodeComponent(String($0)) }.joined(separator: "=")
            }
            .joined(separator: "&")
    }

    private static func percentEncodedFragmentValue(_ f: String) -> String {
        if isAlreadyPercentEncoded(f, allowed: .urlFragmentAllowed) {
            return f
        }
        return encodeComponent(f)
    }

    /// Percent-encode one query key or value. `&`, `=` and `+` are excluded from the allowed set so they
    /// cannot be mistaken for structure or (in `+`'s case) be decoded as a space by a server that follows
    /// the form-encoding.
    private static func encodeComponent(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    // MARK: - Helpers

    /// Joins path segments with exactly one `/` between each non-empty piece.
    private static func mergePathSegments(_ segments: [String]) -> String {
        let pieces = segments
            .map { stripSurroundingSlashes($0) }
            .filter { !$0.isEmpty }

        guard !pieces.isEmpty else {
            return ""
        }

        let firstHadLeadingSlash = segments.first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.hasPrefix("/") ?? false

        let body = pieces.joined(separator: "/")
        return firstHadLeadingSlash ? "/" + body : body
    }

    private static func stripSurroundingSlashes(_ s: String) -> String {
        var start = s.startIndex
        var end = s.endIndex
        while start < end, s[start] == "/" {
            start = s.index(after: start)
        }
        while end > start, s[s.index(before: end)] == "/" {
            end = s.index(before: end)
        }
        return String(s[start..<end])
    }

    private static func stripTrailingSlashes(_ s: String) -> String {
        var end = s.endIndex
        while end > s.startIndex, s[s.index(before: end)] == "/" {
            end = s.index(before: end)
        }
        return String(s[s.startIndex..<end])
    }
}
