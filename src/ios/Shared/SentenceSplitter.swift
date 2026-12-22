import Foundation

/// Lightweight punctuation-based sentence splitting.
enum SentenceSplitter {

    /// Sentence-terminating punctuation, CJK + ASCII.
    static let terminators: Set<Character> = [
        "。", "！", "？", "；", "…",
        ".", "!", "?", ";",
    ]

    static func isTerminator(_ c: Character) -> Bool { terminators.contains(c) }

    /// Split `text` into sentences, keeping each sentence's trailing punctuation.
    static func split(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if isTerminator(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }
}
