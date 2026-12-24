//
//  BridgedAssistantFooterV3.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Cell content for the assistant footer row: typing indicator (with the
//  retry marker), error, resume banner, token usage, and its long-press menu.
//  Its height shape is tracked by +BridgeUpdates / +FooterHeight. Hosted by
//  AssistantFooterCellV3.
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Footer: typing indicator, error, resume banner, token usage.
/// V3: No GeometryReader. Sheet moved to zero-size overlay to prevent
/// inflated self-sizing from sheet-capable view modifiers.
struct BridgedAssistantFooterV3: View {
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    /// [T-retry-log-sheet] Which conversation's retry log the marker reads.
    let vm: AIChatViewModel
    var retryLogKey: String
    var botID: String?
    @ObservedObject private var retryLog = RetryLogStore.shared
    @State private var showRetryLog = false
    /// [T-in-chat-search] Highlights for the error line; "Search in Chat".
    @Environment(\.chatSearchHighlights) private var searchHighlights

    // showUsage and usageContentVisible are on bridge, toggled by double-tap on block cells.

    /// [T-ios-typing-indicator-scope] Single source of truth on `ChatMessage`
    /// — see `shouldShowTypingIndicator` for the per-round semantics.
    private var showsTypingIndicator: Bool {
        bridge.isActiveMessage && message.shouldShowTypingIndicator(replyOnly: bridge.replyOnly)
    }

    /// True when any of the footer's conditional sections will actually
    /// render. When false the footer should collapse to zero height so it
    /// doesn't insert a phantom 4pt gap between the last assistant block
    /// and the next user message.
    private var hasFooterContent: Bool {
        let showTyping = showsTypingIndicator
        let showError = message.error != nil
        let showResume = bridge.canResume && message.error == nil
        let showUsageRow = bridge.showUsage
        return showTyping || showError || showResume || showUsageRow || bridge.showsReplyActions
    }

    nonisolated static let replyActionsHeight: CGFloat = 34

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            // Typing indicator — "request out, nothing back yet", evaluated per
            // ROUND. See `ChatMessage.shouldShowTypingIndicator`.
            if showsTypingIndicator {
                // [T-retry-log-sheet] A yellow retry marker in front of the
                // indicator, only WHILE a retry is under way (see
                // RetryLogStore.isRetrying). Same line, no extra height, so
                // its appearing needs no footer re-measure.
                HStack(spacing: 6) {
                    if retryLog.isRetrying(key: retryLogKey) {
                        RetryMarkerButton { showRetryLog = true }
                    }
                    TypingIndicator(botID: botID)
                }
            }

            // Inline error
            if let error = message.error {
                inlineError(error)
                if bridge.peerControlsOnly {
                    Text("Ask the requesting Bot to try again.")
                        .font(.footnote)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }

            // Resume banner
            if bridge.canResume && message.error == nil {
                resumeBanner
            }

            if bridge.showsReplyActions {
                ReplyActionBar(message: message, vm: vm, playback: vm.replyPlayback,
                               copy: copyReply, regenerate: bridge.onRetry,
                               canRead: bridge.onReadAloud != nil)
                    .id(message.id)
            }

            // Token usage
            if bridge.showUsage {
                HStack(spacing: 6) {
                    if let usage = message.usage {
                        usageCapsule(usage)
                            .opacity(bridge.usageContentVisible ? 1 : 0)
                            .accessibilityHidden(!bridge.usageContentVisible)
                    }
                    Spacer()
                    // [T-usage-capsule-time] The completion clock sits at the
                    // far RIGHT of the row, on its own — not inside the usage
                    // capsule. It answers a different question ("when did this
                    // land") from the capsule's ("what did it cost"), and the
                    // capsule is a variable-width run of numbers, so a time
                    // tacked onto its end drifted horizontally from reply to
                    // reply. Anchored past the Spacer it lines up down the
                    // whole conversation and stays readable as a column.
                    //
                    // Gated on showUsage too, so it reveals and hides with the
                    // capsule rather than lingering on its own after a tap.
                    if bridge.showUsage, let completedAt = message.completedAt {
                        Text(Self.completedAtFormatter.string(from: completedAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .opacity(bridge.usageContentVisible ? 1 : 0)
                            .accessibilityHidden(!bridge.usageContentVisible)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, hasFooterContent && !bridge.showsReplyActions ? PsycheMetrics.Conversation.rowPaddingH : 0)
        .padding(.vertical, hasFooterContent && !bridge.showsReplyActions ? PsycheSpacing.xxs : 0)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityIdentifier("assistantFooter")
        // Sheet + contextMenu on zero-size overlay so they don't inflate self-sizing.
        // Both .sheet and .contextMenu wrap the view in interaction containers that
        // report inflated heights to systemLayoutSizeFitting, causing height oscillation.
        .overlay {
            if !bridge.peerControlsOnly {
                Color.clear.frame(width: 0, height: 0)
                    // [T-retry-log-sheet] The retry details, on the same zero-size view.
                    .sheet(isPresented: $showRetryLog) {
                        RetryLogSheet(key: retryLogKey)
                    }
                    .contextMenu {
                        Button(action: copyReply) {
                            PsycheLabel(AppLocalized("Copy All"), icon: .copy)
                        }
                        Button(action: copyReply) {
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
                        // [T-ios-longpress-menu-preview-background] Opaque preview
                        // for the footer's zero-size Color.clear contextMenu overlay.
                        MessageContextMenuPreview(text: message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n"))
                    }
            }
        }
    }

    private func copyReply() {
        UIPasteboard.general.string = message.blocks
            .filter { if case .text = $0.kind { return true }; return false }
            .map(\.content).joined(separator: "\n\n")
    }

    // MARK: - Footer sub-views

    @ViewBuilder
    private func inlineError(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                SearchHighlightText(error, key: ChatSearchUnitKey(messageId: message.id, blockId: nil, field: .footerError))
                    .font(.caption).foregroundStyle(.red).lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button {
                    UIPasteboard.general.string = error
                } label: {
                    PsycheLabel(AppLocalized("Copy Error"), icon: .copy)
                }
            }
            Spacer()
            if bridge.autoRetryAttempt > 0 {
                Text("Retry in \(bridge.autoRetryCountdown)s (\(bridge.autoRetryAttempt)/\(AIChatViewModel.retryDelays.count))")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.12)).clipShape(Capsule())
            } else if let onRetry = bridge.onRetry {
                Button(action: onRetry) {
                    HStack(spacing: 4) {
                        PsycheIconView(systemName: "arrow.clockwise").font(.caption.weight(.semibold))
                        Text(AppLocalized("Retry")).font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(ChatColors.primaryText)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(ChatColors.primaryText.opacity(0.15)).clipShape(Capsule())
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var resumeBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                PsycheIconView(systemName: "pause.circle.fill").font(.caption).foregroundStyle(.orange)
                Text(AppLocalized("Interrupted — tap Resume to continue")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let onResume = bridge.onResume {
                Button(action: onResume) {
                    HStack(spacing: 4) {
                        PsycheIconView(systemName: "play.fill").font(.caption.weight(.semibold))
                        Text(AppLocalized("Resume")).font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.orange).clipShape(Capsule())
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// [T-usage-capsule-time] 24-hour HH:mm, locale-pinned.
    ///
    /// `en_US_POSIX` is not cosmetic: a bare `dateFormat = "HH:mm"` is still
    /// resolved against the device locale, and a region on a 12-hour clock
    /// renders it as 12-hour. Static so the DateFormatter alloc is not paid
    /// per message per render pass. Mirrors ChatMessageRow's formatter.
    private static let completedAtFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    @ViewBuilder
    private func usageCapsule(_ usage: TokenUsage) -> some View {
        HStack(spacing: 4) {
            PsycheIconView(.speedometer, size: 10)
            Text(usageSummary(usage)).font(.system(size: 10, design: .monospaced))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(PsycheColors.bgUserBubble).clipShape(Capsule())
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    private func usageSummary(_ u: TokenUsage) -> String {
        var parts: [String] = []
        if u.latestContextTokens > 0 { parts.append("ctx:\(fmtTok(u.latestContextTokens))") }
        parts.append("in:\(fmtTok(u.inputTokens))")
        parts.append("out:\(fmtTok(u.outputTokens))")
        if u.cacheReadTokens > 0 { parts.append("cache:\(fmtTok(u.cacheReadTokens))") }
        if u.cacheCreationTokens > 0 { parts.append("+cache:\(fmtTok(u.cacheCreationTokens))") }
        return parts.joined(separator: " ")
    }
    private func fmtTok(_ c: Int) -> String {
        c >= 1000 ? (c >= 10000 ? "\(c/1000)k" : String(format: "%.1fk", Double(c)/1000)) : "\(c)"
    }
}

/// The icon edge, not the transparent hit target, lines up with the bubble.
/// Playback ownership outlives cell reuse, but transient tap feedback does not.
private struct ReplyActionBar: View {
    let message: ChatMessage
    let vm: AIChatViewModel
    @ObservedObject var playback: ReplyPlayback
    let copy: () -> Void
    let regenerate: (() -> Void)?
    let canRead: Bool
    @State private var copyRevision = 0
    @State private var rotating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isReading: Bool { playback.messageID == message.id }
    private let side: CGFloat = 16
    private let slot: CGFloat = 34

    var body: some View {
        HStack(spacing: 0) {
            Button {
                copy()
                copyRevision &+= 1
            } label: {
                glyph {
                    PsycheIconView(copyRevision == 0 ? .copy : .check, size: side)
                        .foregroundStyle(copyRevision == 0 ? PsycheColors.iconSecondary : PsycheColors.statusSuccessText)
                }
            }
            .accessibilityLabel(Text("Copy reply"))
            .task(id: copyRevision) {
                guard copyRevision != 0 else { return }
                do { try await Task.sleep(nanoseconds: 1_350_000_000) } catch { return }
                copyRevision = 0
            }

            if let regenerate {
                Button {
                    guard !rotating else { return }
                    rotating = true
                    // Retry removes this cell synchronously. Give the glyph a
                    // moment to turn, then recheck the target before retrying.
                    let target = message.id
                    let animate = !reduceMotion
                    Task { @MainActor [weak vm] in
                        if animate { try? await Task.sleep(nanoseconds: 240_000_000) }
                        defer { rotating = false }
                        guard let vm, !vm.isProcessing, !vm.isCompacting,
                              vm.messages.last?.id == target else { return }
                        regenerate()
                    }
                } label: {
                    glyph {
                        PsycheIconView(.refresh, size: side)
                            .rotationEffect(.degrees(rotating ? 360 : 0))
                            .animation(reduceMotion || !rotating ? nil : .easeInOut(duration: 0.24), value: rotating)
                    }
                }
                .accessibilityLabel(Text("Regenerate reply"))
            }

            if canRead {
                Button { vm.toggleReplyPlayback(message) } label: {
                    glyph {
                        if isReading {
                            switch playback.phase {
                            case .preparing:
                                ProgressView().controlSize(.mini)
                            case .paused:
                                PsycheIconView(.pause, size: side)
                            case .playing:
                                waveform
                            }
                        } else {
                            PsycheIconView(.speaker, size: side)
                        }
                    }
                }
                .accessibilityLabel(isReading ? Text("Stop") : Text("Read aloud"))
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .foregroundStyle(PsycheColors.iconSecondary)
        .padding(.leading, BotBubbleMetrics.rowMargin + BotBubbleMetrics.avatarColumn - (slot - side) / 2)
    }

    private func glyph<V: View>(@ViewBuilder content: () -> V) -> some View {
        content()
            .frame(width: slot, height: BridgedAssistantFooterV3.replyActionsHeight)
            .contentShape(Rectangle())
    }

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate * 9
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    let wave = abs(sin(t + Double(index) * 1.3))
                    Capsule().frame(width: 2, height: 5 + 11 * wave)
                }
            }
        }
    }
}
