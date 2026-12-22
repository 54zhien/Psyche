//
//  BridgedWholeMessageV3.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Wraps the existing ChatMessageRow for user / compactDivider / systemInfo messages.
struct BridgedWholeMessageV3: View {
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat

    var body: some View {
        ChatMessageRow(
            message: message,
            isActiveMessage: false,
            commandStartTime: nil,
            onStop: nil,
            onRetry: bridge.onRetry,
            onEdit: bridge.onEdit,
            onDeleteFrom: bridge.onDeleteFrom,
            onWithdraw: bridge.onWithdraw,
            autoRetryAttempt: 0,
            autoRetryCountdown: 0,
            canResume: false,
            onResume: nil,
            onCompact: bridge.onCompact,
            onShareMessages: bridge.onShareMessages,
            onShowCompactSummary: bridge.onShowCompactSummary,
            browserPool: nil,
            toolSnapshots: []
        )
        .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, message.agentCallback != nil ? AgentCallbackCellView.horizontalInset : 0)
        .padding(.horizontal, message.botHandoffEnvelope != nil ? AgentCallbackCellView.horizontalInset : 0)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .accessibilityIdentifier(message.role == .user ? "userMessage" : "wholeMessage")
    }
}
