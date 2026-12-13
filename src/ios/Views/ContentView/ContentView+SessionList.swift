//
//  ContentView+SessionList.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Legacy sessionList bridge — delegates to HomeBotListView (`homeBotListRoot`)
//  while keeping the `⌘F` search shortcut and `.soulMdChanged` / sync subtitle
//  refresh wiring clean.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Home List Host

    @ViewBuilder
    var homeListHost: some View {
        homeBotListRoot
            .background {
                if navigationPath.isEmpty {
                    Button(action: focusSearch) { EmptyView() }
                        .keyboardShortcut("f", modifiers: .command)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            .task { await migrationSubtitleLoop() }
            .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
                let n = SoulStore.cachedMetadata.name
                soulName = n.isEmpty ? "Psyche" : n
            }
    }

    static let searchFolderPageSize = 20

    // BEGIN searchFolderPage
    static func searchFolderPage(total: Int, pages: Int, pageSize: Int = searchFolderPageSize)
        -> (shown: Int, remaining: Int) {
        let shown = min(max(0, total), max(1, pages) * max(1, pageSize))
        return (shown, max(0, total) - shown)
    }
    // END searchFolderPage
}
