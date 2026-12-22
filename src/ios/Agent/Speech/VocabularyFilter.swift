import Foundation

private let logger = AppLogger(category: "VoiceCorrection")

/// The pure `typed_vocabulary` intake rules (design §3.3), split out of `TypedVocabularyBuilder`.
enum VocabularyFilter {

// MARK: - Filtering (design §3.3)

/// The scoring breakdown, returned by `evaluate` rather than recomputed by callers.
struct ScoreBreakdown: Equatable {
    var backgroundRank = 0
    var posTag = 0
    var hasLatinOrDigit = 0
    var lengthOk = 0
    var total: Int { backgroundRank + posTag + hasLatinOrDigit + lengthOk }
}

enum Decision {
    case accepted(score: Int, breakdown: ScoreBreakdown)
    case rejected(reason: String)
}

/// The §3.3 gauntlet.
static func evaluate(term: String, posTag: String?) -> Decision {
    if StopWords.contains(term) { return .rejected(reason: "stopword_blacklist") }
    if term.count < 2 { return .rejected(reason: "too_short") }
    if term.count > 12 { return .rejected(reason: "too_long") }
    if term.allSatisfy({ ($0.isASCII && $0.isNumber) || $0.isPunctuation || $0.isWhitespace }) {
        return .rejected(reason: "no_lexical_content")
    }

    var b = ScoreBreakdown()
    let rank = BackgroundWordFrequency.shared.rank(of: term)
    if rank == nil || rank! > VoiceCorrectionConfig.vocabBackgroundRankThreshold { b.backgroundRank = 2 }
    if let posTag, ["nr", "ns", "nz", "nt"].contains(posTag) { b.posTag = 2 }
    let hasLatin = term.contains { $0.isASCII && $0.isLetter }
    let hasDigit = term.contains { $0.isASCII && $0.isNumber }
    if hasLatin || hasDigit { b.hasLatinOrDigit = 1 }
    if (2...6).contains(term.count) { b.lengthOk = 1 }

    return b.total >= VoiceCorrectionConfig.vocabMinScore
        ? .accepted(score: b.total, breakdown: b)
        : .rejected(reason: "low_score(\(b.total))")
}

/// Segment + POS-tag one message into (term, occurrences, tag) triples.
static func candidates(in text: String) -> [(String, Int, String?)] {
    let tagged = TextSegmenter.shared.posTag(text)
    if !tagged.isEmpty {
        var counts: [String: Int] = [:]
        var tags: [String: String] = [:]
        for pair in tagged {
            counts[pair.token, default: 0] += 1
            tags[pair.token] = pair.tag
        }
        return counts.map { ($0.key, $0.value, tags[$0.key]) }
    }
    var counts: [String: Int] = [:]
    for token in TextSegmenter.shared.segment(text) { counts[token, default: 0] += 1 }
    return counts.map { ($0.key, $0.value, nil) }
}


}

// MARK: - Stop words

/// Conversational filler that carries no vocabulary signal (design §3.3 Layer 1).
enum StopWords {
    /// English function words.
    static let english: Set<String> = [
        "the", "a", "an", "and", "or", "but", "if", "then", "than", "that", "this", "these", "those",
        "is", "are", "was", "were", "be", "been", "being", "am",
        "do", "does", "did", "done", "have", "has", "had",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them",
        "my", "your", "his", "its", "our", "their",
        "to", "of", "in", "on", "at", "by", "for", "with", "from", "into", "about", "as",
        "not", "no", "yes", "ok", "okay", "so", "just", "very", "too", "also", "only",
        "what", "which", "who", "when", "where", "why", "how",
        "there", "here", "some", "any", "all", "more", "most", "one", "two",
        "get", "got", "let", "make", "made", "use", "used", "like", "want", "need",
        "please", "thanks", "thank", "hi", "hello", "now", "still", "even", "up", "out", "over",
    ]

    static let set: Set<String> = [
        "的", "了", "是", "我", "你", "他", "她", "它", "我们", "你们", "他们",
        "这", "那", "这个", "那个", "什么", "怎么", "为什么", "哪里", "谁",
        "有", "没有", "不", "也", "都", "很", "太", "就", "还", "又", "再", "才", "只",
        "可以", "能", "会", "要", "想", "需要", "应该", "可能", "或者", "但是", "因为", "所以",
        "然后", "而且", "不过", "虽然", "如果", "继续", "好的", "嗯", "就是", "其实", "反正",
        "一下", "一点", "一样", "一起", "现在", "今天", "明天", "昨天",
        "说", "讲", "看", "听", "做", "用", "给", "让", "把", "被", "在", "和", "与", "对",
    ]
    static func contains(_ term: String) -> Bool {
        if set.contains(term) { return true }
        return english.contains(term.lowercased())
    }
}

// MARK: - Background word frequency

/// The bundled common-word list (design §3.3).
final class BackgroundWordFrequency: @unchecked Sendable {
    static let shared = BackgroundWordFrequency()

    private var ranks: [String: Int] = [:]
    private(set) var version = 0

    private init() {
        let bundle = Bundle(for: BackgroundWordFrequency.self)
        guard let url = bundle.url(forResource: "zh_background_wordfreq", withExtension: "txt")
                ?? Bundle.main.url(forResource: "zh_background_wordfreq", withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            logger.warning("[VoiceCorrection][VocabBuild] background word-frequency list missing — every term will score as 'rare'")
            return
        }
        for line in content.split(separator: "\n") {
            if line.hasPrefix("#") {
                if line.contains("version:"),
                   let v = line.split(separator: ":").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
                    version = v
                }
                continue
            }
            let parts = line.split(separator: " ")
            guard parts.count == 2, let rank = Int(parts[1]) else { continue }
            ranks[String(parts[0])] = rank
        }
        logger.info("[VoiceCorrection][VocabBuild] background word-frequency list loaded terms=\(ranks.count) version=\(version)")
    }

    /// Rank if the term is a known common word; nil = not in the list ⇒ treat as rare.
    func rank(of term: String) -> Int? { ranks[term] }
}
