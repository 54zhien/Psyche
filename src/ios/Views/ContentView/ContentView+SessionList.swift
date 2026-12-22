//
//  ContentView+SessionList.swift
//  Psyche
//

import SwiftUI

extension ContentView {
    // MARK: - Home List Host

    @ViewBuilder
    var homeListHost: some View {
        homeBotListRoot
            .background {
                Button(action: focusSearch) { EmptyView() }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}
