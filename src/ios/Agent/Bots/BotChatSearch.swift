//
//  BotChatSearch.swift
//  Psyche - Bot self-chat search (Agent/Bots)
//
//  Foundation-only on purpose: must compile standalone via
//  `xcrun swiftc src/ios/Agent/Bots/BotChatSearch.swift ...` without UIKit,
//  SwiftUI, SQLite3, or LLMTypes.
//
//  DS-Bot parity: a Bot can search its own earlier parts, side threads, and
//  condensed messages through `read_own_chat`.
//

import Foundation

struct BotChatSearchMessage: Equatable, Sendable {
    let id: String
    let role: String
    let text: String
    let sortOrder: Int

    init(id: String, role: String, text: String, sortOrder: Int) {
        self.id = id
        self.role = role
        self.text = text
        self.sortOrder = sortOrder
    }
}

struct BotChatSearchPart: Equatable, Sendable {
    let sessionId: String
    let partIndex: Int
    let title: String
    let isArchived: Bool
    let updatedAt: TimeInterval
    let messages: [BotChatSearchMessage]

    init(
        sessionId: String,
        partIndex: Int,
        title: String,
        isArchived: Bool,
        updatedAt: TimeInterval,
        messages: [BotChatSearchMessage]
    ) {
        self.sessionId = sessionId
        self.partIndex = partIndex
        self.title = title
        self.isArchived = isArchived
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

struct BotChatSearchHit: Equatable, Sendable {
    let sessionId: String
    let partIndex: Int
    let title: String
    let isArchived: Bool
    let role: String
    let snippet: String
    let score: Int
    let sortOrder: Int
    let updatedAt: TimeInterval
}

enum BotChatSearch {
    static let maxSnippetChars = 640

    /// Lowercased query tokens. Whitespace and common Chinese/English punctuation split tokens.
    static func tokenize(_ query: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",，、;；|/\\"))
        return query
            .lowercased()
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func search(parts: [BotChatSearchPart], query: String, limit: Int = 20) -> [BotChatSearchHit] {
        let capped = max(1, min(limit, 50))
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = tokenize(trimmed)
        var hits: [BotChatSearchHit] = []

        for part in parts {
            if trimmed.isEmpty {
                let recent = part.messages.sorted { $0.sortOrder < $1.sortOrder }.suffix(capped)
                for message in recent {
                    hits.append(BotChatSearchHit(
                        sessionId: part.sessionId,
                        partIndex: part.partIndex,
                        title: part.title,
                        isArchived: part.isArchived,
                        role: message.role,
                        snippet: bounded(message.text, limit: maxSnippetChars),
                        score: 0,
                        sortOrder: message.sortOrder,
                        updatedAt: part.updatedAt
                    ))
                }
                continue
            }

            let lowerNeedle = trimmed.lowercased()
            for message in part.messages {
                let text = message.text
                guard !text.isEmpty else { continue }
                let lower = text.lowercased()
                let phraseMatch = lower.contains(lowerNeedle)
                var tokenMatches = 0
                var occurrences = 0
                for token in tokens where lower.contains(token) {
                    tokenMatches += 1
                    occurrences += countOccurrences(of: token, in: lower)
                }
                guard phraseMatch || tokenMatches > 0 else { continue }

                var score = (phraseMatch ? 12 : 0) + tokenMatches * 4 + min(occurrences, 20)
                if message.role == "user" { score += 1 }

                hits.append(BotChatSearchHit(
                    sessionId: part.sessionId,
                    partIndex: part.partIndex,
                    title: part.title,
                    isArchived: part.isArchived,
                    role: message.role,
                    snippet: snippet(from: text, matching: trimmed, tokens: tokens),
                    score: score,
                    sortOrder: message.sortOrder,
                    updatedAt: part.updatedAt
                ))
            }
        }

        if trimmed.isEmpty {
            return Array(hits.sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                if $0.partIndex != $1.partIndex { return $0.partIndex > $1.partIndex }
                return $0.sortOrder > $1.sortOrder
            }.prefix(capped))
        }

        return Array(hits.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            if $0.partIndex != $1.partIndex { return $0.partIndex > $1.partIndex }
            return $0.sortOrder > $1.sortOrder
        }.prefix(capped))
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, options: [], range: searchRange) {
            count += 1
            if count >= 50 { break }
            if found.upperBound == searchRange.upperBound { break }
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        return String(clean.prefix(limit)) + "…"
    }

    private static func snippet(from text: String, matching phrase: String, tokens: [String]) -> String {
        let clean = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > maxSnippetChars else { return clean }

        let needles = [phrase] + tokens
        var matchRange: Range<String.Index>?
        for needle in needles where !needle.isEmpty {
            if let found = clean.range(of: needle, options: [.caseInsensitive]) {
                matchRange = found
                break
            }
        }
        guard let found = matchRange else {
            return bounded(clean, limit: maxSnippetChars)
        }

        let start = clean.index(found.lowerBound, offsetBy: -220, limitedBy: clean.startIndex) ?? clean.startIndex
        let end = clean.index(found.upperBound, offsetBy: 360, limitedBy: clean.endIndex) ?? clean.endIndex
        var result = String(clean[start..<end])
        if start > clean.startIndex { result = "…" + result }
        if end < clean.endIndex { result += "…" }
        return bounded(result, limit: maxSnippetChars + 40)
    }
}
