import Foundation

/// Relevance scoring for the model picker (GH#272).
enum ModelSearchScorer {

    /// Tiers, in the order the issue specifies.
    enum Tier: Int {
        case exact = 1000
        case prefix = 900
        case tokenPrefix = 800
        case substring = 700
        case subsequence = 100
    }

    /// 0 means "no match" - the caller drops the row.
    static func score(_ text: String, query: String) -> Int {
        guard !query.isEmpty else { return Tier.exact.rawValue }
        let target = text.lowercased()
        if target == query { return Tier.exact.rawValue }
        if target.hasPrefix(query) {
            return Tier.prefix.rawValue + lengthBonus(target)
        }
        if tokenHasPrefix(target, query) { return Tier.tokenPrefix.rawValue + lengthBonus(target) }
        if target.contains(query) { return Tier.substring.rawValue + lengthBonus(target) }
        if isSubsequence(query, of: target) { return Tier.subsequence.rawValue }
        return 0
    }

    /// Best score across several fields (display name, id, provider label).
    static func bestScore(of texts: [String], query: String) -> Int {
        var best = 0
        for t in texts {
            let s = score(t, query: query)
            if s > best { best = s }
            if best >= Tier.exact.rawValue { break }
        }
        return best
    }

    /// Up to 99 points, decreasing with length.
    private static func lengthBonus(_ target: String) -> Int {
        max(0, 99 - min(99, target.count))
    }

    /// True when any word of `target` starts with `query`.
    private static func tokenHasPrefix(_ target: String, _ query: String) -> Bool {
        var atBoundary = true
        var i = target.startIndex
        while i < target.endIndex {
            let ch = target[i]
            if atBoundary, target[i...].hasPrefix(query) { return true }
            atBoundary = (ch == "-" || ch == "/" || ch == "." || ch == "_" || ch == ":" || ch == " ")
            i = target.index(after: i)
        }
        return false
    }

    /// The original loose match, kept as the lowest tier so nothing that used to be findable stops being
    /// findable.
    private static func isSubsequence(_ query: String, of target: String) -> Bool {
        var idx = target.startIndex
        for ch in query {
            guard let found = target[idx...].firstIndex(of: ch) else { return false }
            idx = target.index(after: found)
        }
        return true
    }
}
