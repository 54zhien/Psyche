//
//  ChatSearchHighlights.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine

/// What one unit highlights: the first `count` occurrences of `query`, with occurrence `current` (if
/// any) drawn as the current result.
struct ChatSearchUnitHighlight: Equatable {
    let query: String
    let count: Int
    let current: Int?

    /// Occurrences to draw: the first `ChatSearchEngine.perUnitLimit`, and the current one is always among
    /// them (it is < count <= limit).
    var drawLimit: Int { min(count, ChatSearchEngine.perUnitLimit) }
}

/// One unit's highlight, observed by the view that draws that unit.
@MainActor
final class ChatSearchHighlightToken: ObservableObject {
    @Published fileprivate(set) var state: ChatSearchUnitHighlight?
    init(state: ChatSearchUnitHighlight?) { self.state = state }
}

@MainActor
final class ChatSearchHighlightCenter {
    /// Opens the chat's search bar with an optional query.
    var openSearch: ((String?) -> Void)?
    /// Which chat page installed `openSearch`, so a page going away cannot clear the opener a newer page
    /// for the same conversation installed.
    var openSearchOwner: UUID?

    private var tokens: [ChatSearchUnitKey: ChatSearchHighlightToken] = [:]
    private var states: [ChatSearchUnitKey: ChatSearchUnitHighlight] = [:]

    /// The token for `key`, created on first use with the current state.
    func token(for key: ChatSearchUnitKey) -> ChatSearchHighlightToken {
        if let t = tokens[key] { return t }
        let t = ChatSearchHighlightToken(state: states[key])
        tokens[key] = t
        return t
    }

    func state(for key: ChatSearchUnitKey) -> ChatSearchUnitHighlight? { states[key] }

    /// A new result set.
    func apply(result: ChatSearchResult, query: String, current: ChatSearchMatch?) {
        var next: [ChatSearchUnitKey: ChatSearchUnitHighlight] = [:]
        next.reserveCapacity(result.countByUnit.count)
        for (key, count) in result.countByUnit {
            next[key] = ChatSearchUnitHighlight(query: query, count: count,
                                                current: current?.key == key ? current?.ordinal : nil)
        }
        let changed = Set(next.keys).union(states.keys).filter { next[$0] != states[$0] }
        states = next
        for key in changed { tokens[key]?.state = next[key] }
    }

    /// Moves the current mark: touches at most the two units involved.
    func setCurrent(from old: ChatSearchMatch?, to new: ChatSearchMatch?) {
        var keys: [ChatSearchUnitKey] = []
        if let old { keys.append(old.key) }
        if let new, new.key != old?.key { keys.append(new.key) }
        for key in keys {
            guard let s = states[key] else { continue }
            let current = new?.key == key ? new?.ordinal : nil
            let updated = ChatSearchUnitHighlight(query: s.query, count: s.count, current: current)
            guard updated != s else { continue }
            states[key] = updated
            tokens[key]?.state = updated
        }
    }

    /// Search closed: every highlight goes away.
    func clear() {
        let keys = Array(states.keys)
        states.removeAll()
        for key in keys { tokens[key]?.state = nil }
    }
}

// MARK: - Environment

private struct ChatSearchHighlightsKey: EnvironmentKey {
    static let defaultValue: ChatSearchHighlightCenter? = nil
}

private struct ChatSearchDimmedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ChatSearchMessageIdKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    /// The chat's highlight center; nil outside the message list.
    var chatSearchHighlights: ChatSearchHighlightCenter? {
        get { self[ChatSearchHighlightsKey.self] }
        set { self[ChatSearchHighlightsKey.self] = newValue }
    }

    /// The row is drawn at reduced opacity (compacted history): highlights use stronger colours so they
    /// still read through the fade.
    var chatSearchDimmed: Bool {
        get { self[ChatSearchDimmedKey.self] }
        set { self[ChatSearchDimmedKey.self] = newValue }
    }

    /// The message a block view belongs to, for views that only hold the block (tool capsule, sub agent
    /// card, user_ask card).
    var chatSearchMessageId: UUID? {
        get { self[ChatSearchMessageIdKey.self] }
        set { self[ChatSearchMessageIdKey.self] = newValue }
    }
}

// MARK: - Colours

enum ChatSearchHighlightStyle {
    /// Every match: a highlighter-pen yellow.
    static func matchColor(dimmed: Bool) -> UIColor {
        UIColor.systemYellow.withAlphaComponent(dimmed ? 0.9 : 0.45)
    }

    /// The current match: orange, clearly stronger than the others.
    static func currentColor(dimmed: Bool) -> UIColor {
        UIColor.systemOrange.withAlphaComponent(dimmed ? 1 : 0.85)
    }
}

// MARK: - SwiftUI text with highlights

/// Drop-in for `Text(text)` on a searchable row.
struct SearchHighlightText: View {
    let text: String
    let key: ChatSearchUnitKey?
    var searchOffset: Int = 0
    @Environment(\.chatSearchHighlights) private var center
    @Environment(\.chatSearchDimmed) private var dimmed

    init(_ text: String, key: ChatSearchUnitKey?, searchOffset: Int = 0) {
        self.text = text
        self.key = key
        self.searchOffset = searchOffset
    }

    /// For a block's views: the key from the message id in the environment.
    init(_ text: String, blockId: UUID, field: ChatSearchField, messageId: UUID?) {
        self.init(text, key: messageId.map { ChatSearchUnitKey(messageId: $0, blockId: blockId, field: field) })
    }

    var body: some View {
        if let center, let key {
            Observed(token: center.token(for: key), text: text, searchOffset: searchOffset, dimmed: dimmed)
        } else {
            Text(text)
        }
    }

    private struct Observed: View {
        @ObservedObject var token: ChatSearchHighlightToken
        let text: String
        let searchOffset: Int
        let dimmed: Bool

        var body: some View {
            if let state = token.state {
                Text(SearchHighlightText.attributed(text, searchOffset: searchOffset, state: state, dimmed: dimmed))
            } else {
                Text(text)
            }
        }
    }

    /// `text` with its first `state.drawLimit` occurrences backed in yellow and the current one in orange.
    static func attributed(_ text: String, searchOffset: Int, state: ChatSearchUnitHighlight,
                           dimmed: Bool) -> AttributedString {
        let start = text.index(text.startIndex, offsetBy: min(max(searchOffset, 0), text.count))
        let searchable = text[start...]
        let ranges = ChatSearchMatcher.ranges(of: state.query, in: String(searchable), limit: state.drawLimit)
        guard !ranges.isEmpty else { return AttributedString(text) }
        let searchableString = String(searchable)
        var out = AttributedString(String(text[..<start]))
        var cursor = searchableString.startIndex
        let match = Color(ChatSearchHighlightStyle.matchColor(dimmed: dimmed))
        let current = Color(ChatSearchHighlightStyle.currentColor(dimmed: dimmed))
        for (ordinal, r) in ranges.enumerated() {
            out += AttributedString(String(searchableString[cursor..<r.lowerBound]))
            var hit = AttributedString(String(searchableString[r]))
            hit.backgroundColor = ordinal == state.current ? current : match
            out += hit
            cursor = r.upperBound
        }
        out += AttributedString(String(searchableString[cursor...]))
        return out
    }
}
