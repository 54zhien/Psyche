//
//  BridgedWholeMessageV3.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Cell content for messages rendered as one row: wraps ChatMessageRow for
//  user / compactDivider / systemInfo messages (agent callback cards get their
//  own horizontal inset). Hosted by WholeMessageCellV3.
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Wraps the existing ChatMessageRow for user / compactDivider / systemInfo messages.
/// V3: No GeometryReader.
struct BridgedWholeMessageV3: View {
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    var bubbleNeighbors = BubbleNeighbors()

    var body: some View {
        ChatMessageRow(
            message: message,
            onRetry: bridge.onRetry,
            onEdit: bridge.onEdit,
            onDeleteFrom: bridge.onDeleteFrom,
            onWithdraw: bridge.onWithdraw,
            onCompact: bridge.onCompact,
            onShareMessages: bridge.onShareMessages,
            onShowCompactSummary: bridge.onShowCompactSummary,
            bubbleNeighbors: bubbleNeighbors
        )
        // User rows pad inside the reading width. Cards pad outside it.
        .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, message.agentCallback != nil ? AgentCallbackCellView.horizontalInset : 0)
        // [bot-handoff-card] The delegation card is a full-width system card,
        // so it gets the same inset outside the cap (callback and handoff are
        // mutually exclusive, so at most one of the two lines applies).
        .padding(.horizontal, message.botHandoffEnvelope != nil ? AgentCallbackCellView.horizontalInset : 0)
        // [T-in-chat-search] Compacted rows are drawn at half opacity; their
        // search highlights use stronger colours to stay visible.
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .accessibilityIdentifier(message.role == .user ? "userMessage" : "wholeMessage")
    }
}
