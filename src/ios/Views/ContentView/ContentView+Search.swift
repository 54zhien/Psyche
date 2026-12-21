//
//  ContentView+Search.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView, search: debounced session search (titles, then message
//  content), dismissing it, and focusing the field (Cmd-F).
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Search Bar

    func scheduleSearch() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            searchMatchedIds = nil
            searchMatchSnippets = [:]
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // 300ms debounce
            guard !Task.isCancelled else { return }
            let results = await ChatStore.shared.searchSessions(query: query)
            if !Task.isCancelled {
                searchMatchedIds = Set(results.map(\.session.id))
                // [T-search-hit-line] sessionId → the line that holds the
                // query, for every session with a message hit — including
                // those whose title matched too, so the row shows where in the
                // conversation the keyword is. Title-only matches keep the
                // normal preview under the highlighted title.
                var snippets: [String: String] = [:]
                for r in results {
                    if let snip = r.matchSnippet, !snip.isEmpty {
                        snippets[r.session.id] = snip
                    }
                }
                searchMatchSnippets = snippets
            }
        }
    }

    func dismissSearch() {
        searchText = ""
        searchMatchedIds = nil
        searchMatchSnippets = [:]
        searchTask?.cancel()
        searchFocused = false
    }

    /// [T-ios-search-focus-sticky] Auto-exit the search bar when the user
    /// navigates into a session (or starts a new chat) WITHOUT having typed an
    /// actual query. Rationale: tapping the search field then tapping a chat
    /// without searching used to leave the field revealed + focused on return,
    /// forcing a manual tap on the ✕. If there IS a non-blank query, we keep the
    /// search state intact so the user returns to their results. Whitespace-only
    /// text counts as empty. No-op when the search bar isn't focused.
    func dismissSearchIfEmptyOnNavigate() {
        guard searchFocused else { return }
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        dismissSearch()
    }

    /// Focus the home search field. Bound to the hardware ⌘F shortcut.
    func focusSearch() {
        guard navigationPath.isEmpty else { return }
        DispatchQueue.main.async {
            guard navigationPath.isEmpty else { return }
            searchFocused = true
        }
    }
}
