//
//  BridgedAssistantBlockV3.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Single block within an assistant turn - text, tool capsule, or info.
struct BridgedAssistantBlockV3: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    /// The "Search in Chat" opener (nil: no search bar).
    @Environment(\.chatSearchHighlights) private var searchHighlights

    private var blockAccessibilityId: String {
        switch block.kind {
        case .text: return "assistantTextBlock"
        case .thinking: return "assistantThinkingBlock"
        case .shellTool: return "assistantShellBlock"
        case .fileReadTool: return "assistantFileReadBlock"
        case .fileWriteTool: return "assistantFileWriteBlock"
        case .fileEditTool: return "assistantFileEditBlock"
        case .browserTool: return "assistantBrowserBlock"
        case .readImageTool: return "assistantReadImageBlock"
        case .memoryTool: return "assistantMemoryBlock"
        case .delegateTool: return "assistantDelegateBlock"
        case .userAskTool: return "assistantUserAskBlock"
        case .info: return "assistantInfoBlock"
        }
    }

    var body: some View {
        AssistantBlockView(
            block: block,
            message: message,
            isActiveMessage: bridge.isActiveMessage,
            commandStartTime: bridge.isActiveMessage ? bridge.commandStartTime : nil,
            onStop: bridge.isActiveMessage ? bridge.onStop : nil,
            onTapBlank: { _ in
                toggleUsage()
            },
            blankTapEligible: { [message, block] in
                Self.isUsageAnchor(block: block, in: message)
            },
            onShareMessages: { bridge.onShareMessages?() },
            onReadAloud: bridge.isStreaming ? nil : bridge.onReadAloud,
            onSpeakText: bridge.onSpeakText,
            browserPool: bridge.browserPool,
            toolSnapshots: bridge.toolSnapshots,
            highlightedBlockId: .constant(nil),
            detailBlock: $bridge.detailBlock
        )
        .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .environment(\.chatSearchMessageId, message.id)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .overlay(alignment: .bottomLeading) {
            if bridge.isStreaming,
               case .text = block.kind,
               Self.isUsageAnchor(block: block, in: message) {
                NovaStreamingCursorDot()
                    .padding(.leading, PsycheMetrics.Conversation.rowPaddingH)
                    .padding(.bottom, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(bridge.isStreaming ? .updatesFrequently : [])
        .accessibilityIdentifier(blockAccessibilityId)
        .overlay {
            Color.clear.frame(width: 0, height: 0)
                .contextMenu {
                    Button {
                        let text = message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n")
                        UIPasteboard.general.string = text
                    } label: {
                        PsycheLabel(AppLocalized("Copy All"), icon: .copy)
                    }
                    Button {
                        let text = message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n")
                        UIPasteboard.general.string = text
                    } label: {
                        PsycheLabel(AppLocalized("Copy as Markdown"), icon: .quote)
                    }
                    if let onReadAloud = bridge.onReadAloud {
                        Button {
                            onReadAloud()
                        } label: {
                            PsycheLabel(AppLocalized("Read from Start"), icon: .playCircle)
                        }
                        .disabled(bridge.isStreaming)
                    }
                    if let onShareMessages = bridge.onShareMessages {
                        Button {
                            onShareMessages()
                        } label: {
                            PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                        }
                    }
                    if let open = searchHighlights?.openSearch {
                        Button {
                            open(nil)
                        } label: {
                            PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                        }
                    }
                    if let onForceSync = bridge.onForceSync {
                        Divider()
                        Button {
                            onForceSync()
                        } label: {
                            PsycheLabel(AppLocalized("Force Sync"), icon: .cloudSync)
                        }
                    }
                    if case .thinking = block.kind {
                        Divider()
                        Toggle(isOn: ThinkingAutoExpand.binding(liveBlock: { [bridge, message, block] in
                            bridge.isActiveMessage && message.blocks.last?.id == block.id ? block : nil
                        })) {
                            PsycheLabel(AppLocalized("Expand Thinking While Streaming"), systemName: "brain")
                        }
                    }
                    if let onCompact = bridge.onCompact {
                        Divider()
                        Button(role: .destructive) {
                            onCompact()
                        } label: {
                            PsycheLabel(AppLocalized("Compact Above"), icon: .collapse)
                        }
                    }
                } preview: {
                    MessageContextMenuPreview(text: message.blocks
                        .filter { if case .text = $0.kind { return true }; return false }
                        .map(\.content).joined(separator: "\n\n"))
                }
        }
    }

    /// [#414] The block the usage capsule sits right after: the message's LAST block, and only when it is
    /// text.
    static func isUsageAnchor(block: AssistantBlock, in message: ChatMessage) -> Bool {
        guard message.blocks.last?.id == block.id else { return false }
        if case .text = block.kind { return true }
        return false
    }

    private func toggleUsage() {
        guard message.usage != nil else { return }
        if bridge.showUsage {
            withAnimation(.easeInOut(duration: 0.15)) { bridge.usageContentVisible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                bridge.showUsage = false
                NotificationCenter.default.post(name: .messageListNeedsResnapshot, object: nil)
            }
        } else {
            bridge.showUsage = true
            NotificationCenter.default.post(name: .messageListNeedsResnapshot, object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(.easeInOut(duration: 0.2)) { bridge.usageContentVisible = true }
            }
        }
    }
}

/// Subtle pulsing dot appended beneath the active streaming text block (removed immediately once
/// streaming completes so no stray glyph remains in the transcript).
private struct NovaStreamingCursorDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.textPrimary)
            .frame(width: 7, height: 7)
            .opacity(reduceMotion ? 0.75 : (pulsing ? 0.28 : 0.85))
            .scaleEffect(reduceMotion ? 1.0 : (pulsing ? 0.84 : 1.0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: PsycheMotion.shimmerCycleSeconds * 0.45).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
    }
}
