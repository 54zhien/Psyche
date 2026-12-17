//
//  BotSummaryCache.swift
//  Psyche - Bot hierarchical chunked summarization & prompt-cache summary store (Agent/Bots)
//
//  1:1 port of OpenBot/shared/context-summary.ts (lines 36-200).
//
//  Foundation-only on purpose: this file must compile standalone via
//  `xcrun swiftc src/ios/Agent/Bots/BotSummaryCache.swift ...` without UIKit,
//  SwiftUI, SQLite3, or LLMTypes.
//

import Foundation

enum BotContextSummaryRole: String, Equatable, Sendable {
    case user
    case assistant
    case tool
}

struct BotSaidEntry: Equatable, Sendable {
    let role: BotContextSummaryRole
    let text: String
    /// For a call: the tool's name. For a result: the tool that returned it.
    let tool: String?

    init(role: BotContextSummaryRole, text: String, tool: String? = nil) {
        self.role = role
        self.text = text
        self.tool = tool
    }
}

enum BotContextSummaryError: Error, Equatable, LocalizedError, Sendable {
    case emptyModelSummary

    var errorDescription: String? {
        switch self {
        case .emptyModelSummary:
            return "The model gave no summary."
        }
    }
}

enum BotContextSummary {
    /// Characters per token for sizing the summarizer's request: the engines' own estimate.
    static let charsPerToken: Double = 2.3
    /// The longest summary asked for, in tokens.
    static let summaryTokens = 2_000
    static let maxSummaries = 200
    static let failedSummaryTTL: TimeInterval = 10 * 60

    private static let entryCharsUser = 6_000
    private static let entryCharsAssistant = 4_000
    private static let entryCharsCall = 600
    private static let entryCharsResult = 1_500

    /// What the summarizer is told. Written for the model.
    static let summaryInstructions: String = [
        "You are summarizing the earlier part of a conversation between a person and an AI assistant, so the assistant can carry on within its model's context window without the original messages.",
        "Keep: what the person asked for, and every instruction, preference and correction they gave; decisions made; the facts, names, numbers, IDs, links and file names the work depends on; what the assistant did and found, including which tools it used and what they returned that still matters; and anything left unfinished or promised.",
        "Leave out greetings and anything later superseded. Write plain prose and short lists, in the language of the conversation. Add nothing that is not in the conversation.",
    ].joined(separator: "\n\n")

    /// How the summary starts in what the model is sent.
    static let summaryNoteStart =
        "[The earlier part of this conversation was summarized to make room in the model's context window. Work from this summary: an earlier tool result it covers is not put back whole. For one detail from one, call recall_earlier_results with a search for that detail.]"

    /// The summary, as the model is sent it in place of what it summarizes.
    static func summaryNote(_ summary: String) -> String {
        "\(summaryNoteStart)\n\n\(summary.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// Whether a message's text is a summary this module wrote.
    static func isSummaryNote(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.hasPrefix(summaryNoteStart)
    }

    private static func cut(_ text: String, most: Int) -> String {
        guard most >= 0 else { return " [...]" }
        if text.count <= most { return text }
        return "\(text.prefix(most)) [...]"
    }

    /// The earlier messages as one transcript for the summarizer.
    static func transcriptOf(_ said: [BotSaidEntry]) -> String {
        said.compactMap { entry -> String? in
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let line: String
            switch entry.role {
            case .user:
                line = "Person: \(cut(text, most: entryCharsUser))"
            case .tool:
                line = "Result of \(entry.tool ?? "a tool"): \(cut(text, most: entryCharsResult))"
            case .assistant:
                if let tool = entry.tool {
                    line = "Assistant called \(tool): \(cut(text, most: entryCharsCall))"
                } else {
                    line = "Assistant: \(cut(text, most: entryCharsAssistant))"
                }
            }
            if line.range(of: ":\\s*$", options: .regularExpression) != nil {
                return nil
            }
            return line
        }.joined(separator: "\n\n")
    }

    /// The text cut into pieces of at most `most` characters, at a paragraph break where there is one.
    static func piecesOf(_ text: String, most: Int) -> [String] {
        guard most > 0 else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [text]
        }
        var pieces: [String] = []
        var rest = text[...]
        while let limitIndex = rest.index(rest.startIndex, offsetBy: most, limitedBy: rest.endIndex),
              limitIndex < rest.endIndex {
            let searchEnd = rest.index(limitIndex, offsetBy: 2, limitedBy: rest.endIndex) ?? rest.endIndex
            let endIndex: Substring.Index
            if let range = rest[..<searchEnd].range(of: "\n\n", options: .backwards),
               rest.distance(from: rest.startIndex, to: range.lowerBound) > most / 2 {
                endIndex = range.lowerBound
            } else {
                endIndex = limitIndex
            }
            pieces.append(String(rest[..<endIndex]))
            var after = rest[endIndex...]
            while after.first == "\n" {
                after = after.dropFirst()
            }
            rest = after
        }
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pieces.append(String(rest))
        }
        return pieces
    }

    /// A summary of `transcript`, made in pieces that each fit `roomTokens` of the model's window,
    /// and the pieces' summaries summarized again until one fits. Throws when the model gives nothing.
    static func summarize(
        transcript: String,
        roomTokens: Int,
        ask: @Sendable (String, String) async throws -> String
    ) async throws -> String {
        let most = max(
            4_000,
            Int(floor(Double(roomTokens - summaryTokens) * charsPerToken * 0.8))
        )
        var text = transcript
        for _ in 0..<4 {
            let pieces = piecesOf(text, most: most)
            var summaries: [String] = []
            for piece in pieces {
                try Task.checkCancellation()
                let summary = try await ask(summaryInstructions, piece)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !summary.isEmpty else {
                    throw BotContextSummaryError.emptyModelSummary
                }
                summaries.append(summary)
            }
            if summaries.count == 1 {
                return summaries[0]
            }
            text = summaries.joined(separator: "\n\n")
            if text.count <= most {
                return text
            }
        }
        return cut(text, most: most)
    }

    /// A short hash of a string (cyrb53), to keep a summary by what it summarizes.
    static func textHash(_ text: String) -> String {
        var h1: UInt32 = 0xdeadbeef
        var h2: UInt32 = 0x41c6ce57
        for code in text.utf16 {
            let c = UInt32(code)
            h1 = (h1 ^ c) &* 2654435761
            h2 = (h2 ^ c) &* 1597334677
        }
        h1 = (h1 ^ (h1 >> 16)) &* 2246822507
        h1 ^= (h2 ^ (h2 >> 13)) &* 3266489909
        h2 = (h2 ^ (h2 >> 16)) &* 2246822507
        h2 ^= (h1 ^ (h1 >> 13)) &* 3266489909
        let combined = (UInt64(h2 & 2_097_151) << 32) | UInt64(h1)
        return String(combined, radix: 36)
    }
}

actor BotSummaryCache {
    static let shared = BotSummaryCache()

    private struct Entry {
        let id: UUID
        let task: Task<String, Error>
        var failedAt: Date?
    }

    private let failedSummaryTTL: TimeInterval
    private let maxEntries: Int
    private var cache: [String: Entry] = [:]
    private var insertionOrder: [String] = []

    init(
        failedSummaryTTL: TimeInterval = BotContextSummary.failedSummaryTTL,
        maxEntries: Int = BotContextSummary.maxSummaries
    ) {
        self.failedSummaryTTL = failedSummaryTTL
        self.maxEntries = max(1, maxEntries)
    }

    /// The summary of `transcript`, made once and then the same words for every step that
    /// sends the same earlier part. A failed summary fails the same way for `failedSummaryTTL`,
    /// after which a step may ask again.
    func cachedSummary(
        transcript: String,
        roomTokens: Int,
        ask: @escaping @Sendable (String, String) async throws -> String
    ) async throws -> String {
        let key = BotContextSummary.textHash(transcript)
        if let existing = cache[key] {
            if let failedAt = existing.failedAt,
               Date().timeIntervalSince(failedAt) >= failedSummaryTTL {
                removeKey(key)
            } else {
                do {
                    return try await existing.task.value
                } catch {
                    markFailed(key: key, entryId: existing.id)
                    throw error
                }
            }
        }

        let entryId = UUID()
        let task = Task<String, Error> {
            try await BotContextSummary.summarize(
                transcript: transcript,
                roomTokens: roomTokens,
                ask: ask
            )
        }
        cache[key] = Entry(id: entryId, task: task, failedAt: nil)
        insertionOrder.append(key)
        while insertionOrder.count > maxEntries {
            let oldest = insertionOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }

        do {
            return try await task.value
        } catch {
            markFailed(key: key, entryId: entryId)
            throw error
        }
    }

    func forgetSummaries() {
        cache.removeAll()
        insertionOrder.removeAll()
    }

    private func markFailed(key: String, entryId: UUID) {
        guard var entry = cache[key], entry.id == entryId else { return }
        if entry.failedAt == nil {
            entry.failedAt = Date()
            cache[key] = entry
        }
    }

    private func removeKey(_ key: String) {
        cache.removeValue(forKey: key)
        insertionOrder.removeAll { $0 == key }
    }
}
