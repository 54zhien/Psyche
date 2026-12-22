import Foundation

private let logger = AppLogger(category: "ModelReleaseIndex")

/// Ranks models so the newest / most capable land at the top of any list the user picks from - without
/// anyone hand-maintaining an order.
enum ModelReleaseIndex {

    /// Sort key for one model.
    struct Rank: Comparable {
        /// Days since epoch; `nil` release date sorts last (see `<`).
        let releaseDay: Int?
        let outputCostPerMTok: Double
        let contextWindow: Int
        let displayName: String

        static func < (lhs: Rank, rhs: Rank) -> Bool {
            switch (lhs.releaseDay, rhs.releaseDay) {
            case let (l?, r?) where l != r: return l > r
            case (nil, _?): return false
            case (_?, nil): return true
            default: break
            }
            if lhs.outputCostPerMTok != rhs.outputCostPerMTok {
                return lhs.outputCostPerMTok > rhs.outputCostPerMTok
            }
            if lhs.contextWindow != rhs.contextWindow {
                return lhs.contextWindow > rhs.contextWindow
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    /// How a lookup resolved - surfaced for diagnostics only.
    enum MatchTier: String {
        case exact
        case tail
        case prefix
        case miss
    }

    /// Release date for a model id, or nil when the catalog has nothing for it.
    static func releaseDate(for modelId: String) -> Date? {
        resolve(modelId).date
    }

    /// Full ranking key.
    static func rank(modelId: String, displayName: String, contextWindow: Int?) -> Rank {
        let hit = resolve(modelId)
        return Rank(
            releaseDay: hit.day,
            outputCostPerMTok: hit.outputCost ?? 0,
            contextWindow: contextWindow ?? hit.context ?? 0,
            displayName: displayName
        )
    }

    // MARK: - Resolution

    private struct Hit {
        var date: Date?
        var day: Int?
        var outputCost: Double?
        var context: Int?
        var tier: MatchTier
    }

    private static func resolve(_ raw: String) -> Hit {
        guard let index = ModelsDevAPI.releaseIndex() else {
            return Hit(date: nil, day: nil, outputCost: nil, context: nil, tier: .miss)
        }
        let cleaned = clean(raw)

        if let e = index.byFullId[cleaned] { return hit(e, .exact) }

        var tail = cleaned.split(separator: "/").last.map(String.init) ?? cleaned
        tail = stripVendorDotPrefix(tail)
        if let e = index.byTail[tail] { return hit(e, .tail) }

        let undated = stripDateSuffix(tail)
        if undated != tail, let e = index.byTail[undated] { return hit(e, .tail) }

        var parts = undated.split(separator: "-").map(String.init)
        while parts.count > 1 {
            parts.removeLast()
            if let e = index.byTail[parts.joined(separator: "-")] { return hit(e, .prefix) }
        }

        return Hit(date: nil, day: nil, outputCost: nil, context: nil, tier: .miss)
    }

    private static func hit(_ e: ModelsDevAPI.ReleaseEntry, _ tier: MatchTier) -> Hit {
        Hit(date: e.date, day: e.day, outputCost: e.outputCost, context: e.context, tier: tier)
    }

    // MARK: - Id normalization

    /// Lowercase and strip the decorations providers bolt onto ids.
    private static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let i = s.firstIndex(of: ":") { s = String(s[s.startIndex..<i]) }
        if let i = s.firstIndex(of: "@") { s = String(s[s.startIndex..<i]) }
        for region in ["us.", "eu.", "apac.", "global."] where s.hasPrefix(region) {
            s = String(s.dropFirst(region.count))                              // Bedrock region
            break
        }
        return s
    }

    /// Drop a leading `vendor.` segment (`anthropic.claude-…`), but only when it looks like a namespace
    /// rather than part of a version.
    private static func stripVendorDotPrefix(_ s: String) -> String {
        guard let dot = s.firstIndex(of: ".") else { return s }
        let head = s[s.startIndex..<dot]
        guard !head.isEmpty, head.allSatisfy({ $0.isLetter }) else { return s }
        return String(s[s.index(after: dot)...])
    }

    /// Remove a trailing `-20YYMMDD` snapshot stamp.
    private static func stripDateSuffix(_ s: String) -> String {
        guard s.count > 9 else { return s }
        let tail = s.suffix(9)
        guard tail.first == "-" else { return s }
        let digits = tail.dropFirst()
        guard digits.count == 8, digits.allSatisfy(\.isNumber), digits.hasPrefix("20") else { return s }
        return String(s.dropLast(9))
    }

    // MARK: - Date parsing

    private static let calendar = Calendar(identifier: .gregorian)
    private static let epoch = DateComponents(calendar: Calendar(identifier: .gregorian),
                                              timeZone: TimeZone(secondsFromGMT: 0),
                                              year: 1970, month: 1, day: 1).date!

    /// Parse `YYYY-MM-DD` **or** `YYYY-MM` (181 bundled entries use the short form).
    static func parseReleaseDate(_ raw: String) -> (date: Date, day: Int)? {
        let parts = raw.split(separator: "-")
        guard parts.count == 2 || parts.count == 3,
              let year = Int(parts[0]), parts[0].count == 4,
              let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        var day = 1
        if parts.count == 3 {
            guard let d = Int(parts[2]), (1...31).contains(d) else { return nil }
            day = d
        }
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day
        c.timeZone = TimeZone(secondsFromGMT: 0)
        guard let date = calendar.date(from: c) else { return nil }
        let days = Int(date.timeIntervalSince(epoch) / 86_400)
        return (date, days)
    }
}
