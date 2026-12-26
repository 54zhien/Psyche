//
//  ContentView+SessionList.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Legacy sessionList bridge — delegates to HomeBotListView (`homeBotListRoot`)
//  while keeping the `⌘F` search shortcut.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Home List Host

    @ViewBuilder
    var homeListHost: some View {
        // [T-home-pop-glass-stability] The Cmd-F button is always present so
        // popping a chat back to home never inserts a subtree mid-transition
        // (which made the home Liquid Glass controls flicker). focusSearch()
        // itself ignores the shortcut while a chat is pushed or the field is
        // already focused.
        homeBotListRoot
            // During a pop this view is visible while the outgoing chat
            // still owns the keyboard. Keep its dock at the physical edge.
            // After closing search, let the native safe area finish moving
            // until this specific keyboard has settled at the bottom.
            .ignoresSafeArea(.keyboard, edges: (searchFocused || homeKeyboardRaised) && navigationPath.isEmpty ? [] : .bottom)
            .background {
                Button(action: focusSearch) { EmptyView() }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}
