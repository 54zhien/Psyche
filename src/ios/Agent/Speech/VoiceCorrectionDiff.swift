import Foundation

/// Pure text-diff helpers for voice correction, split out of `VoiceCorrectionEngine`.
enum VoiceCorrectionDiff {

    // MARK: - Diff helpers

    /// Share of the text that changed, by Levenshtein over edit units: each CJK character or symbol is one
    /// unit, and each run of ASCII letters/digits is ONE unit.
    static func charChangeRatio(from: String, to: String) -> Double {
        let a = editUnits(from), b = editUnits(to)
        if a.isEmpty && b.isEmpty { return 0 }
        return Double(levenshtein(a, b)) / Double(max(a.count, b.count, 1))
    }

    static func editUnits(_ text: String) -> [String] {
        var units: [String] = []
        var word = ""
        for c in text {
            if c.isASCII && (c.isLetter || c.isNumber) { word.append(c); continue }
            if !word.isEmpty { units.append(word); word = "" }
            units.append(String(c))
        }
        if !word.isEmpty { units.append(word) }
        return units
    }

    private static func levenshtein(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                 previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// The substitutions between two texts, as (was, became) pairs - this is what the UI shows ("张山→张三")
    /// and what attributes negative feedback to a dictionary row (§15.3.4).
    static func tokenPairs(from: String, to: String) -> [(from: String, to: String)] {
        let aTokens = TextSegmenter.shared.segment(from)
        let bTokens = TextSegmenter.shared.segment(to)
        guard !aTokens.isEmpty || !bTokens.isEmpty else { return [] }

        var pairs: [(from: String, to: String)] = []
        for op in LCSDiff.diff(aTokens, bTokens) {
            guard case .replace(let old, let new) = op else { continue }
            let was = joinTokens(old)
            let became = joinTokens(new)
            guard !was.isEmpty, !became.isEmpty, was != became else { continue }
            let ratio = Double(max(was.count, became.count)) / Double(max(1, min(was.count, became.count)))
            guard ratio <= 8.0 else { continue }
            pairs.append((from: was, to: became))
        }
        return pairs
    }

    /// Join tokens back into a readable span.
    private static func joinTokens(_ tokens: [String]) -> String {
        var out = ""
        for token in tokens {
            if !out.isEmpty,
               let last = out.last, let first = token.first,
               isLatinOrDigit(last), isLatinOrDigit(first) {
                out.append(" ")
            }
            out.append(token)
        }
        return out
    }

    private static func isLatinOrDigit(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }
}

// MARK: - LCS token diff

/// Token-level LCS diff (design §5).
enum LCSDiff {
    enum Op: Equatable {
        case equal([String])
        case replace(old: [String], new: [String])
        case insert([String])
        case delete([String])
    }

    static func diff(_ a: [String], _ b: [String]) -> [Op] {
        let n = a.count, m = b.count
        if n == 0 && m == 0 { return [] }
        if n == 0 { return [.insert(b)] }
        if m == 0 { return [.delete(a)] }

        var lengths = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lengths[i][j] = a[i] == b[j]
                    ? lengths[i + 1][j + 1] + 1
                    : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }

        var ops: [Op] = []
        var i = 0, j = 0
        var pendingOld: [String] = [], pendingNew: [String] = [], pendingEqual: [String] = []

        func flushChanges() {
            guard !pendingOld.isEmpty || !pendingNew.isEmpty else { return }
            if !pendingOld.isEmpty && !pendingNew.isEmpty {
                ops.append(.replace(old: pendingOld, new: pendingNew))
            } else if !pendingOld.isEmpty {
                ops.append(.delete(pendingOld))
            } else {
                ops.append(.insert(pendingNew))
            }
            pendingOld = []; pendingNew = []
        }
        func flushEqual() {
            guard !pendingEqual.isEmpty else { return }
            ops.append(.equal(pendingEqual)); pendingEqual = []
        }

        while i < n && j < m {
            if a[i] == b[j] {
                flushChanges()
                pendingEqual.append(a[i]); i += 1; j += 1
            } else {
                flushEqual()
                if lengths[i + 1][j] >= lengths[i][j + 1] {
                    pendingOld.append(a[i]); i += 1
                } else {
                    pendingNew.append(b[j]); j += 1
                }
            }
        }
        flushEqual()
        while i < n { pendingOld.append(a[i]); i += 1 }
        while j < m { pendingNew.append(b[j]); j += 1 }
        flushChanges()
        return ops
    }
}

