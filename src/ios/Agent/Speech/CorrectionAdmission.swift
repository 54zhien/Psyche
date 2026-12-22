import Foundation

/// Decides whether one diffed edit span (`from` → `to`, already jieba-widened to word boundaries by
/// `VoiceCorrectionDiff.tokenPairs`) is an ASR/IME-style mistake worth learning into
/// `confusion_dictionary`.
enum CorrectionAdmission {

    /// Tunables, grouped so they're easy to retune from the tests.
    enum Config {
        /// Phonetic-key Levenshtein similarity at/above which a span counts as a homophone/near-homophone
        /// (covers Chinese homophones AND literally similar Latin like cloud/claude).
        static let phoneticSimilarity = 0.6
        /// A span may be short but still be a rewrite if it is a big fraction of the whole sentence.
        static let maxEditLocality = 0.6
        /// Acronym/subsequence relation requires the short side to be meaningfully shorter than the long side
        /// (else "abc"⊆"abcd" trivially matches near-equal strings and lets rewrites through).
        static let maxAcronymLengthFraction = 0.9
        /// Signal 4: Levenshtein similarity of the two consonant skeletons at or above which a
        /// same-syllable-count Latin pair counts as a near-sound.
        static let latinSkeletonSimilarity = 0.30
    }

    /// Why a span was admitted or rejected - surfaced in logs (privacy-safe: it names the SIGNAL, never the
    /// user's text) and asserted in tests.
    enum Verdict: Equatable {
        case homophone(sim: Double)
        case acronym
        case digitNorm
        case latinPhonetic
        case rejectedReword(sim: Double)
        case rejectedReorder
        case rejectedTooGlobal(locality: Double)

        var isAdmitted: Bool {
            switch self {
            case .homophone, .acronym, .digitNorm, .latinPhonetic: return true
            case .rejectedReword, .rejectedReorder, .rejectedTooGlobal: return false
            }
        }
        /// Privacy-safe reason tag for logs.
        var reason: String {
            switch self {
            case .homophone(let s): return "homophone(sim=\(String(format: "%.2f", s)))"
            case .acronym: return "acronym"
            case .digitNorm: return "digit_norm"
            case .latinPhonetic: return "latin_phonetic"
            case .rejectedReword(let s): return "reword(sim=\(String(format: "%.2f", s)))"
            case .rejectedReorder: return "reorder"
            case .rejectedTooGlobal(let l): return "too_global(loc=\(String(format: "%.2f", l)))"
            }
        }
    }

    /// Judge one span. `sentenceLength` is the character length of the sentence the span was diffed within
    /// - used for the locality guard.
    static func judge(from: String, to: String,
                      normalizer: any PhoneticNormalizer,
                      sentenceLength: Int) -> Verdict {
        let a = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = to.trimmingCharacters(in: .whitespacesAndNewlines)

        let spanLen = max(a.count, b.count)
        let locality = sentenceLength > 0 ? Double(spanLen) / Double(sentenceLength) : 1.0
        if locality > Config.maxEditLocality {
            return .rejectedTooGlobal(locality: locality)
        }

        if isPureReorder(a, b) {
            return .rejectedReorder
        }

        let keyA = normalizer.normalize(a)
        let keyB = normalizer.normalize(b)

        let sim = PinyinNormalizer.similarity(keyA, keyB)
        if sim >= Config.phoneticSimilarity, !keyA.isEmpty {
            return .homophone(sim: sim)
        }

        if isDigitTermNormalization(a, b) {
            return .digitNorm
        }

        if isAcronymRelated(keyA, keyB) {
            return .acronym
        }

        if isLatinOrigin(a), isLatinOrigin(b), isLatinPhoneticSimilar(keyA, keyB) {
            return .latinPhonetic
        }

        return .rejectedReword(sim: sim)
    }

    // MARK: - Signals

    /// True when the two strings are anagrams over their non-space characters - i.e. the same content
    /// reordered, not a substitution.
    static func isPureReorder(_ a: String, _ b: String) -> Bool {
        func bag(_ s: String) -> [Character: Int] {
            var m: [Character: Int] = [:]
            for c in s where !c.isWhitespace { m[c, default: 0] += 1 }
            return m
        }
        let ba = bag(a), bb = bag(b)
        guard !ba.isEmpty, ba == bb else { return false }
        return a != b
    }

    /// One side's phonetic key is an ordered subsequence of the other's and clearly shorter - an initialism
    /// / abbreviation of an expansion.
    static func isAcronymRelated(_ keyA: String, _ keyB: String) -> Bool {
        let (short, long) = keyA.count <= keyB.count ? (keyA, keyB) : (keyB, keyA)
        guard !short.isEmpty, short.count < long.count else { return false }
        guard Double(short.count) / Double(long.count) < Config.maxAcronymLengthFraction else { return false }
        var it = long.startIndex
        for ch in short {
            guard let f = long[it...].firstIndex(of: ch) else { return false }
            it = long.index(after: f)
        }
        return true
    }

    /// True when the ORIGINAL span is Latin-script - ASCII letters, digits and separators only, with at
    /// least one letter.
    static func isLatinOrigin(_ s: String) -> Bool {
        var sawLetter = false
        for ch in s {
            if ch.isLetter {
                guard ch.isASCII else { return false }
                sawLetter = true
            } else if !(ch.isWhitespace || ch.isNumber && ch.isASCII || ch == "-" || ch == "_" || ch == ".") {
                return false
            }
        }
        return sawLetter
    }

    /// True when two Latin phonetic keys plausibly sound alike to an ASR: same syllable count (vowel-group
    /// parity), and consonant skeletons that are Levenshtein-similar AND share a consonant at the same
    /// skeleton index.
    static func isLatinPhoneticSimilar(_ keyA: String, _ keyB: String) -> Bool {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]

        func syllableCount(_ s: String) -> Int {
            var count = 0, inVowel = false
            for c in s {
                if vowels.contains(c) {
                    if !inVowel { count += 1; inVowel = true }
                } else {
                    inVowel = false
                }
            }
            return count
        }
        let scA = syllableCount(keyA), scB = syllableCount(keyB)
        guard scA > 0, scB > 0, scA == scB else { return false }

        let skelA = Array(keyA.filter { !vowels.contains($0) })
        let skelB = Array(keyB.filter { !vowels.contains($0) })
        guard !skelA.isEmpty, !skelB.isEmpty else { return false }

        var anchored = false
        for i in 0..<min(skelA.count, skelB.count) where skelA[i] == skelB[i] {
            anchored = true
            break
        }
        guard anchored else { return false }

        let distance = levenshtein(skelA, skelB)
        let longest = max(skelA.count, skelB.count)
        let sim = longest > 0 ? 1.0 - Double(distance) / Double(longest) : 0.0
        return sim >= Config.latinSkeletonSimilarity
    }

    /// Plain Levenshtein edit distance over character arrays (two-row DP).
    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : min(previous[j - 1], previous[j], current[j - 1]) + 1
            }
            previous = current
        }
        return previous[b.count]
    }

    /// One side carries Chinese number words while the other carries Arabic digits - the user normalized
    /// spoken numbers ("十七"→"17", "二V三"→"v3"), which pinyin similarity scores as totally dissimilar.
    static func isDigitTermNormalization(_ a: String, _ b: String) -> Bool {
        let chineseNumerals = Set("零一二三四五六七八九十百千万两")
        func hasChineseNumeral(_ s: String) -> Bool { s.contains(where: chineseNumerals.contains) }
        func hasArabicDigit(_ s: String) -> Bool { s.contains(where: { $0.isNumber && $0.isASCII }) }
        let aCN = hasChineseNumeral(a), bCN = hasChineseNumeral(b)
        let aDigit = hasArabicDigit(a), bDigit = hasArabicDigit(b)
        return (aCN && bDigit && !bCN) || (bCN && aDigit && !aCN)
    }
}
