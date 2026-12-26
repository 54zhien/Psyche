//
//  ContentView+Search.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  The roster filters Bot and Room metadata synchronously.

import SwiftUI

extension ContentView {
    // MARK: - Search Bar

    func dismissSearch() {
        homeControls.searchText = ""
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
        guard homeControls.query.isEmpty else { return }
        dismissSearch()
    }

    /// Focus the home search field. Bound to the hardware ⌘F shortcut.
    func focusSearch() {
        guard navigationPath.isEmpty, !showHomeInbox else { return }
        DispatchQueue.main.async {
            guard navigationPath.isEmpty, !showHomeInbox else { return }
            searchFocused = true
        }
    }
}
