//
//  BridgedAssistantFooterV3.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Footer: typing indicator, error, resume banner, token usage.
struct BridgedAssistantFooterV3: View {
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    /// Which conversation's retry log the marker reads.
    var retryLogKey: String
    var onBranch: (@MainActor () async -> Void)?
    @ObservedObject private var retryLog = RetryLogStore.shared
    @State private var showRetryLog = false
    @State private var isBranching = false
    /// Highlights for the error line; "Search in Chat".
    @Environment(\.chatSearchHighlights) private var searchHighlights


    /// Single source of truth on `ChatMessage` - see `shouldShowTypingIndicator` for the per-round
    /// semantics.
    private var showsTypingIndicator: Bool {
        bridge.isActiveMessage && message.shouldShowTypingIndicator
    }

    /// True when any of the footer's conditional sections will actually render.
    private var hasFooterContent: Bool {
        let showTyping = showsTypingIndicator
        let showError = message.error != nil
        let showResume = bridge.canResume && message.error == nil
        let showUsageRow = bridge.showUsage
        return showTyping || showError || showResume || showUsageRow || bridge.showsReplyActions
    }

    nonisolated static let replyActionsHeight = PsycheControlHeight.standard + 2 * PsycheSpacing.xxs

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            if showsTypingIndicator {
                HStack(spacing: 6) {
                    if retryLog.isRetrying(key: retryLogKey) {
                        RetryMarkerButton { showRetryLog = true }
                    }
                    TypingIndicator()
                }
            }

            if let error = message.error {
                inlineError(error)
            }

            // Resume banner
            if bridge.canResume && message.error == nil {
                resumeBanner
            }

            if bridge.showsReplyActions {
                replyActions
            }

            if bridge.showUsage {
                HStack(spacing: 6) {
                    if let usage = message.usage {
                        usageCapsule(usage)
                            .opacity(bridge.usageContentVisible ? 1 : 0)
                            .accessibilityHidden(!bridge.usageContentVisible)
                    }
                    Spacer()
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
        .padding(.horizontal, hasFooterContent ? PsycheMetrics.Conversation.rowPaddingH : 0)
        .padding(.vertical, hasFooterContent ? PsycheSpacing.xxs : 0)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityIdentifier("assistantFooter")
        .overlay {
            Color.clear.frame(width: 0, height: 0)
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

    private var replyActions: some View {
        HStack(spacing: 0) {
            replyAction("Copy reply", icon: "doc.on.doc", action: copyReply)
            if let onRetry = bridge.onRetry {
                replyAction("Regenerate reply", icon: "arrow.clockwise", action: onRetry)
            }
            if let onReadAloud = bridge.onReadAloud {
                replyAction("Read aloud", icon: "speaker.wave.2", action: onReadAloud)
            }
            if let onBranch, bridge.onRetry != nil, !bridge.canResume {
                replyAction("Branch Chat", icon: "arrow.branch") {
                    isBranching = true
                    Task {
                        await onBranch()
                        isBranching = false
                    }
                }
                .disabled(isBranching)
            }
        }
    }

    private func copyReply() {
        UIPasteboard.general.string = message.blocks
            .filter { if case .text = $0.kind { return true }; return false }
            .map(\.content).joined(separator: "\n\n")
    }

    private func replyAction(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PsycheIconView(systemName: icon, size: 21, fallbackWeight: .medium)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(title))
    }

    // MARK: - Footer sub-views

    @ViewBuilder
    private func inlineError(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                SearchHighlightText(error, key: ChatSearchUnitKey(messageId: message.id, blockId: nil, field: .footerError))
                    .font(.caption).foregroundStyle(.red).lineLimit(2)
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

    /// 24-hour HH:mm, locale-pinned.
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
