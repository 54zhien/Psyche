import SwiftUI

// MARK: - Equatable-gated context menu (message bubbles)

/// Wraps heavy `.contextMenu` content in an Equatable view keyed on a small value so SwiftUI skips
/// rebuilding the whole menu subtree on every cell `body` re-evaluation.
struct EquatableMenuGate<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content() }
}

/// Value key for the assistant reply bubble's long-press menu.
struct AssistantMenuKey: Equatable {
    let messageId: UUID
    let hasReadAloud: Bool
    let hasShareMessages: Bool
    let hasCompact: Bool
    let isActive: Bool
    /// Offers "Search in Chat".
    var hasSearchInChat: Bool = false
}

/// Value key for the tool-capsule long-press menu. `blockId` identifies the tool; `isProcessing`
/// toggles the "Re-run From Here" branch; `canRevokeMemoryWrite` toggles the "Undo This Memory Write"
/// branch.
struct ToolMenuKey: Equatable {
    let blockId: UUID
    let isProcessing: Bool
    let canRevokeMemoryWrite: Bool
    var canSearchInChat: Bool = false
}
