import Foundation

/// Maps text to a locale-appropriate phonetic key, so that homophone/near-homophone ASR errors ("张山" vs
/// "张三") collapse onto the same lookup key (design §4.2).
protocol PhoneticNormalizer: Sendable {
    /// The locale this normalizer serves ("zh", "en", "ja"…).
    var locale: String { get }
    /// Normalized phonetic key for `text`.
    func normalize(_ text: String) -> String
}

// MARK: - Registry

/// Routes text to a normalizer by locale. v1 registers only `PinyinNormalizer` (zh);
/// `MetaphoneNormalizer` (en) / `KanaNormalizer` (ja) plug in here later without any change to callers
/// or schema (design §8).
enum PhoneticNormalizerRegistry {
    /// Normalizer for `locale`, or nil when the locale has no phonetic support yet.
    static func normalizer(for locale: String) -> (any PhoneticNormalizer)? {
        switch normalizedLocaleKey(locale) {
        case "zh": return PinyinNormalizer.shared
        default:   return nil
        }
    }

    /// "zh-Hans", "zh_CN", "zh-Hant" → "zh".
    static func normalizedLocaleKey(_ locale: String) -> String {
        let lower = locale.lowercased()
        guard let base = lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first else {
            return lower
        }
        return String(base)
    }
}

// MARK: - Chinese (pinyin)

/// Chinese phonetic key = toneless, space-collapsed pinyin.
struct PinyinNormalizer: PhoneticNormalizer {
    static let shared = PinyinNormalizer()

    let locale = "zh"

    func normalize(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let mutable = NSMutableString(string: trimmed) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)

        let latin = (mutable as String).lowercased()
        let syllables = latin.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
        return syllables.joined()
    }

    /// Similarity in [0, 1] between two phonetic keys - used by the recorder to tell an ASR homophone fix
    /// apart from a genuine content rewrite (design §3.2/§5).
    static func similarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty && b.isEmpty { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }
        if a == b { return 1.0 }
        let distance = levenshtein(Array(a), Array(b))
        let longest = max(a.count, b.count)
        return 1.0 - (Double(distance) / Double(longest))
    }

    /// Plain Levenshtein edit distance (two-row DP - the implementation only ever need the previous row).
    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1,
                                 current[j - 1] + 1,
                                 substitution)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
