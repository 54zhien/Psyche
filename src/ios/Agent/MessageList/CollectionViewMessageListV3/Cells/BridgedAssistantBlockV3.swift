//
//  BridgedAssistantBlockV3.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Cell content for one assistant block (text / thinking / tool / info), wraps
//  AssistantBlockView, and owns the block's long-press menu (Copy All, Copy as
//  Markdown, Read from Start, Share, Force Sync, the thinking auto-expand
//  toggle, Compact Above). Hosted by AssistantBlockCellV3.
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Single block within an assistant turn — text, tool capsule, or info.
/// V3: No GeometryReader — UIKit self-sizing is the sole height source.
struct BridgedAssistantBlockV3: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    var neighbors: BubbleNeighbors
    var botName: String
    var botID: String?
    let work: BotWorkMotion
    let playback: ReplyPlayback
    var onOpenSoulSettings: (() -> Void)?
    /// [T-in-chat-search] The "Search in Chat" opener (nil: no search bar).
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

    private var showsBubble: Bool { block.kind == .text && !block.content.isEmpty }

    private var blockContent: some View {
        AssistantBlockView(
            block: block,
            message: message,
            isActiveMessage: bridge.isActiveMessage,
            commandStartTime: bridge.isActiveMessage ? bridge.commandStartTime : nil,
            onStop: bridge.isActiveMessage ? bridge.onStop : nil,
            onTapBlank: { _ in
                toggleUsage()
            },
            // [#414] Only the text block the capsule sits under responds, and
            // only in its last 5 visual lines (UsageTapBand). Decided at tap
            // time: while streaming, a newly appended block takes over, and a
            // reply ending in a tool / thinking block has no responding text.
            blankTapEligible: { [message, block] in
                Self.isUsageAnchor(block: block, in: message)
            },
            onShareMessages: { bridge.onShareMessages?() },
            // [T-selection-menu-psyche-tts] Selection-menu TTS: whole-reply
            // replay is suppressed while this reply is still streaming (same
            // rule as the overlay context menu); Read Selection stays available.
            onReadAloud: bridge.isStreaming ? nil : bridge.onReadAloud,
            onSpeakText: bridge.onSpeakText,
            browserPool: bridge.browserPool,
            toolSnapshots: bridge.toolSnapshots,
            highlightedBlockId: .constant(nil),
            detailBlock: $bridge.detailBlock
        )
    }

    private var textBubble: some View {
        blockContent
            .padding(.horizontal, BotBubbleMetrics.horizontal)
            .padding(.vertical, BotBubbleMetrics.outerVertical - 2)
            .frame(minHeight: BotBubbleMetrics.avatarSize)
            .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
            .overlay(alignment: .bottomLeading) {
                if bridge.isStreaming, Self.isUsageAnchor(block: block, in: message) {
                    NovaStreamingCursorDot()
                        .padding(.leading, BotBubbleMetrics.horizontal)
                        .padding(.bottom, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder
    private var row: some View {
        if showsBubble {
            VStack(alignment: .leading, spacing: 0) {
                if let time = neighbors.botTime {
                    BotMessageHeading(name: botName, date: time)
                }
                textBubble
            }
            .modifier(BotBubbleColumn(neighbors: neighbors) {
                BridgedAssistantAvatarV3(
                    name: botName, botID: botID,
                    work: bridge.isActiveMessage ? work : .resting,
                    messageID: message.id, playback: playback,
                    onOpenSoulSettings: onOpenSoulSettings
                )
            })
            .padding(.horizontal, BotBubbleMetrics.rowMargin)
            .frame(maxWidth: maxWidth > 0 ? maxWidth : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
        } else {
            blockContent
                .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PsycheMetrics.Conversation.rowPaddingH)
        }
    }

    var body: some View {
        row
        // [T-in-chat-search] The tool capsule / cards key their highlights by
        // this message; compacted rows use stronger highlight colours.
        .environment(\.chatSearchMessageId, message.id)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityAddTraits(bridge.isStreaming ? .updatesFrequently : [])
        .accessibilityIdentifier(blockAccessibilityId)
        // Context menu on zero-size overlay so it doesn't inflate self-sizing
        // (same pattern as BridgedAssistantFooterV3).
        .overlay {
            if !bridge.peerControlsOnly {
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
                            // Greyed out while streaming so it can't clash with the
                            // live streaming TTS of the same reply.
                            .disabled(bridge.isStreaming)
                        }
                        if let onShareMessages = bridge.onShareMessages {
                            Button {
                                onShareMessages()
                            } label: {
                                PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                            }
                        }
                        // [T-in-chat-search]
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
                        if let onCompact = bridge.onCompact {
                            Divider()
                            Button(role: .destructive) {
                                onCompact()
                            } label: {
                                PsycheLabel(AppLocalized("Compact Above"), icon: .collapse)
                            }
                        }
                    } preview: {
                        // [T-ios-longpress-menu-preview-background] This .contextMenu
                        // is on a zero-size Color.clear overlay (kept zero-size to
                        // avoid inflating self-sizing), so without an explicit preview
                        // SwiftUI snapshots that transparent overlay → see-through
                        // preview. Supply an opaque card of the message text.
                        MessageContextMenuPreview(text: message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n"), neighbors: neighbors)
                    }
            }
        }
    }

    /// [#414] The block the usage capsule sits right after: the message's LAST
    /// block, and only when it is text. No fallback to an earlier text block.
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
                // The footer cell may have been omitted from the snapshot
                // (no content at build time). Notify the coordinator so it
                // re-snapshots and removes the now-empty footer.
                NotificationCenter.default.post(name: .messageListNeedsResnapshot, object: nil)
            }
        } else {
            bridge.showUsage = true
            // The footer cell may not exist yet — notify the coordinator to
            // re-snapshot and insert it.
            NotificationCenter.default.post(name: .messageListNeedsResnapshot, object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(.easeInOut(duration: 0.2)) { bridge.usageContentVisible = true }
            }
        }
    }
}

/// Subtle pulsing dot appended beneath the active streaming text block (removed immediately
/// once streaming completes so no stray glyph remains in the transcript).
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
