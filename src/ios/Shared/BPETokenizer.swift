import Foundation
import UIKit
import os.log

/// Singleton BPE tokenizer using cl100k_base vocabulary.
final class BPETokenizer: @unchecked Sendable {
    static let shared = BPETokenizer()

    private let logger = AppLogger(category: "BPETokenizer")

    /// byte sequence → rank.
    private var encoder: [[UInt8]: Int] = [:]
    private var isLoaded = false
    private let lock = NSLock()

    private static let tokensPerMessage = 3
    private static let tokensPerReply = 3

    private init() {}

    // MARK: - Public API

    /// Count tokens in a text string using BPE encoding.
    func countTokens(_ text: String) -> Int {
        ensureLoaded()
        let tokens = encode(text)
        return tokens.count
    }

    /// Count tokens for an AgentContentPart.
    func countImageTokens(_ data: Data) -> Int {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return 1_000
        }
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let maxEdge: CGFloat = 2048
        let scale: CGFloat = (max(w, h) > maxEdge) ? maxEdge / max(w, h) : 1.0
        let sw = w * scale
        let sh = h * scale
        let tokens = Int(ceil(sw / 32.0) * ceil(sh / 32.0))
        return max(85, tokens)
    }

    func countPartTokens(_ part: AgentContentPart) -> Int {
        switch part {
        case .text(let text):
            return countTokens(text)
        case .toolUse(_, let name, let input, _):
            var total = countTokens(name)
            if let data = try? JSONSerialization.data(withJSONObject: input),
               let json = String(data: data, encoding: .utf8) {
                total += countTokens(json)
            }
            return total + 4
        case .toolResult(_, let name, let content, _, let imageData, _, _, _, _):
            var total = countTokens(name) + countTokens(content)
            if let imgData = imageData {
                total += countImageTokens(imgData)
            }
            return total + 4
        case .imageData(let data, _, _):
            return countImageTokens(data)
        }
    }

    // MARK: - Vocabulary Loading

    private func ensureLoaded() {
        lock.lock()
        defer { lock.unlock() }
        guard !isLoaded else { return }

        let start = CFAbsoluteTimeGetCurrent()

        guard let url = Bundle.main.url(forResource: "cl100k_base", withExtension: "tiktoken") else {
            logger.error("cl100k_base.tiktoken not found in bundle")
            return
        }

        guard let data = try? String(contentsOf: url, encoding: .utf8) else {
            logger.error("Failed to read cl100k_base.tiktoken")
            return
        }

        var dict = [[UInt8]: Int]()
        dict.reserveCapacity(100_300)

        for line in data.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2,
                  let decoded = Data(base64Encoded: String(parts[0])),
                  let rank = Int(parts[1]) else { continue }
            dict[Array(decoded)] = rank
        }

        encoder = dict
        isLoaded = true

        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        logger.info("BPE vocabulary loaded: \(dict.count) entries in \(String(format: "%.1f", elapsed))ms")
    }

    // MARK: - BPE Encoding (cl100k_base)

    /// Encode text into BPE token IDs.
    private func encode(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }

        let pieces = splitIntoPieces(text)
        var tokens = [Int]()
        tokens.reserveCapacity(text.utf8.count / 3) // rough estimate

        for piece in pieces {
            let bytes = Array(piece.utf8)
            if let rank = encoder[bytes] {
                tokens.append(rank)
                continue
            }
            let merged = bytePairEncode(bytes)
            tokens.append(contentsOf: merged)
        }

        return tokens
    }

    /// Split text into pieces matching cl100k_base's tokenization pattern.
    private func splitIntoPieces(_ text: String) -> [String] {
        let pattern = #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}{1,3}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return [text]
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: range)

        return matches.map { nsText.substring(with: $0.range) }
    }

    /// Core BPE algorithm: merge byte pairs until no more merges possible.
    private func bytePairEncode(_ bytes: [UInt8]) -> [Int] {
        guard bytes.count > 1 else {
            if let rank = encoder[bytes] {
                return [rank]
            }
            return []
        }

        var segStart = [Int](unsafeUninitializedCapacity: bytes.count) { buf, count in
            for i in 0..<bytes.count { buf[i] = i }
            count = bytes.count
        }
        var segEnd = [Int](unsafeUninitializedCapacity: bytes.count) { buf, count in
            for i in 0..<bytes.count { buf[i] = i + 1 }
            count = bytes.count
        }

        var scratch = [UInt8]()
        scratch.reserveCapacity(8)

        @inline(__always) func rankOf(_ i: Int) -> Int {
            scratch.removeAll(keepingCapacity: true)
            let lo = segStart[i]
            let hi = segEnd[i + 1]
            for k in lo..<hi { scratch.append(bytes[k]) }
            return encoder[scratch] ?? Int.max
        }

        var pairRank: [Int] = []
        pairRank.reserveCapacity(bytes.count - 1)
        for i in 0..<(bytes.count - 1) {
            pairRank.append(rankOf(i))
        }

        var segCount = bytes.count
        while segCount > 1 {
            var minRank = Int.max
            var minIdx = -1
            for i in 0..<(segCount - 1) {
                if pairRank[i] < minRank {
                    minRank = pairRank[i]
                    minIdx = i
                }
            }
            if minIdx < 0 { break }

            segEnd[minIdx] = segEnd[minIdx + 1]
            for j in (minIdx + 1)..<(segCount - 1) {
                segStart[j] = segStart[j + 1]
                segEnd[j] = segEnd[j + 1]
            }
            segCount -= 1

            if segCount > 1 {
                if minIdx + 1 < segCount - 1 {
                    for j in (minIdx + 1)..<(segCount - 1) {
                        pairRank[j] = pairRank[j + 1]
                    }
                }
                if minIdx < segCount - 1 {
                    pairRank[minIdx] = rankOf(minIdx)
                }
                if minIdx > 0 {
                    pairRank[minIdx - 1] = rankOf(minIdx - 1)
                }
            }
        }

        var tokens: [Int] = []
        tokens.reserveCapacity(segCount)
        for i in 0..<segCount {
            scratch.removeAll(keepingCapacity: true)
            for k in segStart[i]..<segEnd[i] { scratch.append(bytes[k]) }
            if let rank = encoder[scratch] { tokens.append(rank) }
        }
        return tokens
    }
}
