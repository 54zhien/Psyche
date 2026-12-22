import SwiftUI

// MARK: - Context-menu preview

/// Opaque, scrollable platter shown during a message's long press.
struct MessageContextMenuPreview: View {
    let text: String
    var isUserMessage = false
    var isQueued = false

    /// Width is now a CAP, not a fixed size.
    private let maxCardWidth: CGFloat = 360
    /// Long messages cap the platter to this fraction of screen height and scroll inside; short messages
    /// size to content (min of the two).
    private var maxCardHeight: CGFloat { UIScreen.main.bounds.height * 0.55 }

    @State private var contentSize: CGSize = .zero

    /// Hard cap on the characters handed to the preview's `Text`.
    private static let maxPreviewChars = 2000

    var body: some View {
        let shown = text.isEmpty ? " " : String(text.prefix(Self.maxPreviewChars))
        ScrollView(.vertical, showsIndicators: true) {
            Text(shown)
                .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                .foregroundStyle(isQueued ? PsycheColors.textSecondary : PsycheColors.textPrimary)
                .multilineTextAlignment(.leading)
                .padding(PsycheSpacing.lg)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: PreviewContentSizeKey.self, value: geo.size)
                    }
                )
        }
        .onPreferenceChange(PreviewContentSizeKey.self) { contentSize = $0 }
        .frame(
            width: contentSize.width > 0 ? min(max(contentSize.width, 60), maxCardWidth) : maxCardWidth,
            height: contentSize.height > 0 ? min(contentSize.height, maxCardHeight) : maxCardHeight
        )
        .modifier(ContextMenuPreviewSurface(isUserMessage: isUserMessage, isQueued: isQueued))
    }
}

private var chatBubbleShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: 20, style: .continuous)
}

enum UserMessageBubbleMetrics {
    static let horizontalPadding = PsycheSpacing.lg
    static let verticalPadding = PsycheSpacing.smPlus
}

/// The preview is composited over an opaque floor, including queued bubbles.
private struct ContextMenuPreviewSurface: ViewModifier {
    let isUserMessage: Bool
    let isQueued: Bool

    func body(content: Content) -> some View {
        if isUserMessage {
            content
                .modifier(UserBubbleSurface(isQueued: isQueued))
                .background(chatBubbleShape.fill(PsycheColors.bgCanvas))
                .clipShape(chatBubbleShape)
        } else {
            content
                .background(chatBubbleShape.fill(PsycheColors.bgPrimary))
                .clipShape(chatBubbleShape)
                .overlay {
                    chatBubbleShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// Used by the offscreen export renderer to give translucent fills a canvas.
private struct ChatSnapshotRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var chatSnapshotRendering: Bool {
        get { self[ChatSnapshotRenderingKey.self] }
        set { self[ChatSnapshotRenderingKey.self] = newValue }
    }
}

private struct UserBubbleSurface: ViewModifier {
    let isQueued: Bool
    @Environment(\.chatSnapshotRendering) private var snapshotRendering

    func body(content: Content) -> some View {
        let shape = chatBubbleShape
        content
            .background(shape.fill(isQueued ? Color.clear : PsycheColors.bgUserBubble))
            .background {
                if snapshotRendering && !isQueued {
                    shape.fill(PsycheColors.bgCanvas)
                }
            }
            .overlay {
                if isQueued {
                    shape.strokeBorder(PsycheColors.borderDefault, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct PreviewContentSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value = CGSize(width: max(value.width, next.width), height: max(value.height, next.height))
    }
}

// MARK: - Chat Message Row

struct ChatMessageRow: View {
    @ObservedObject var message: ChatMessage
    /// Only the actively streaming message needs vm access (for typing indicator & stop button).
    let isActiveMessage: Bool
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?
    var onEdit: (() -> Void)?
    /// Delete this user message and everything after it.
    var onDeleteFrom: (() -> Void)?
    var onWithdraw: (() -> Void)?
    var autoRetryAttempt: Int = 0
    var autoRetryCountdown: Int = 0
    var canResume: Bool = false
    var onResume: (() -> Void)?
    var onCompact: (() -> Void)?
    var onShareMessages: (() -> Void)?
    /// Read this whole reply aloud from the start (clears any in-progress TTS).
    var onReadAloud: (() -> Void)?
    /// When set, presents the compact summary sheet outside the cell tree (V3).
    var onShowCompactSummary: ((String) -> Void)?
    /// Triggers AIChatViewModel.revertCompact().
    var onRevertCompact: (() -> Void)?
    var browserPool: BrowserTabPool?
    var toolSnapshots: [ToolSnapshotItem] = []
    @State private var showUsage = false
    @State private var showCompactSummary = false
    /// Confirmation gate for the suffix delete.
    @State private var showDeleteFromConfirm = false
    /// Two-phase token usage reveal: space expands first, then content fades in.
    @State private var usageContentVisible = false
    /// Row frame in window coordinates - used to gate token-usage tap to bottom zone.
    @State private var rowFrameInWindow: CGRect = .zero
    private let usageTapLogger = AppLogger(category: "UsageTap")
    /// ID of the block currently highlighted after a copy action.
    @State private var highlightedBlockId: UUID?
    /// The tool block whose detail sheet is currently presented.
    @State private var detailBlock: AssistantBlock?
    /// Highlights and the "Search in Chat" opener; nil outside the message list.
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// Key of this message's text for the search.
    private func searchKey(_ field: ChatSearchField = .body) -> ChatSearchUnitKey {
        ChatSearchUnitKey(messageId: message.id, blockId: nil, field: field)
    }

    /// All text block contents joined, for "Copy All".
    private var fullReplyText: String {
        message.blocks
            .filter { if case .text = $0.kind { return true }; return false }
            .map(\.content)
            .joined(separator: "\n\n")
    }

    /// Full message including tool calls and their results, for clipboard export.
    private var fullMessageText: String {
        var parts: [String] = []
        for block in message.blocks {
            switch block.kind {
            case .text:
                if !block.content.isEmpty { parts.append(block.content) }
            case .shellTool(let command):
                let cmd = command.isEmpty ? block.toolDescription : command
                var s = "$ \(cmd)"
                if !block.content.isEmpty {
                    let output = block.content.hasPrefix("$ ") ?
                        String(block.content.drop(while: { $0 != "\n" }).dropFirst()) : block.content
                    if !output.isEmpty { s += "\n\(output)" }
                }
                parts.append(s)
            case .fileReadTool(let path):
                parts.append("Read: \(path)\n\(block.content)")
            case .fileWriteTool(let path):
                parts.append("Write: \(path)\n\(block.content)")
            case .fileEditTool(let path):
                parts.append("Edit: \(path)\n\(block.content)")
            case .browserTool(let action):
                parts.append("Browser: \(action)\n\(block.content)")
            case .readImageTool(let path):
                parts.append("Image: \(path)")
            case .memoryTool(let action):
                parts.append("Memory: \(action)\n\(block.content)")
            case .delegateTool(let title):
                parts.append("Agent: \(title)\n\(block.content)")
            case .userAskTool:
                parts.append("Asked: \(UserAskCardModel.questionsSummary(block))\n\(block.content)")
            case .thinking:
                if !block.content.isEmpty { parts.append("[Thinking]\n\(block.content)") }
            case .info:
                if !block.content.isEmpty { parts.append(block.content) }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    var body: some View {
        switch message.role {
        case .user:
            if let callback = message.agentCallback {
                AgentCallbackCellView(callback: callback, sessionId: nil)
                    .environment(\.chatSearchMessageId, message.id)
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            } else if let envelope = message.botHandoffEnvelope {
                BotHandoffCardView(
                    envelope: envelope,
                    isExpanded: message.isBotHandoffExpanded,
                    onToggle: {
                        message.isBotHandoffExpanded.toggle()
                        NotificationCenter.default.post(
                            name: .botHandoffDisclosureToggled,
                            object: message.id
                        )
                    }
                )
                .environment(\.chatSearchMessageId, message.id)
                .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            } else {
                userRow
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            }
        case .assistant:
            assistantRow
                .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        case .compactDivider:
            compactDividerRow
        case .systemInfo:
            systemDividerRow(icon: message.isCompactLoading ? nil : (message.systemIcon ?? "info.circle"),
                             loading: message.isCompactLoading, compact: false)
        }
    }

    // MARK: Compact Divider Row

    private var compactDividerRow: some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if message.isCompactLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else {
                    PsycheIconView(.collapse, size: 10)
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(.system(size: 12, weight: .medium))
                if !message.isCompactLoading && message.compactSummary != nil {
                    Button {
                        let summary = message.compactSummary ?? ""
                        if let onShowCompactSummary {
                            onShowCompactSummary(summary)
                        } else {
                            showCompactSummary = true
                        }
                    } label: {
                        PsycheIconView(systemName: "info.circle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .sheet(isPresented: $showCompactSummary) {
            CompactSummarySheet(summary: message.compactSummary ?? "", onRevert: onRevertCompact)
        }
    }

    // MARK: System Divider Row

    /// Shared divider-style row for system info messages.
    private func systemDividerRow(icon: String?, loading: Bool, compact: Bool) -> some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if loading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else if let icon {
                    PsycheIconView(systemName: icon, size: 10)
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(.system(size: 12, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .layoutPriority(1)
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, compact ? 16 : 6)
    }

    // MARK: User Row

    /// User message text without the `<user-attached-files>` metadata and without any `<system-reminder>`
    /// note meant for the model (e.g. the answer to a deferred user_ask) - .
    private var userDisplayText: String {
        SystemReminderStripper.userBubbleText(message.content)
    }

    private var userRow: some View {
        HStack {
            Spacer(minLength: 60)

            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    UserAttachmentList(attachments: message.attachments, searchMessageId: message.id)
                } else if !message.inputAttachments.isEmpty {
                    QueuedAttachmentPreview(attachments: message.inputAttachments)
                }

                if !userDisplayText.isEmpty {
                    HStack(spacing: 6) {
                        SearchHighlightText(userDisplayText, key: searchKey())
                            .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                            .foregroundStyle(message.isQueued ? PsycheColors.textSecondary : PsycheColors.textPrimary)
                            .padding(.horizontal, UserMessageBubbleMetrics.horizontalPadding)
                            .padding(.vertical, UserMessageBubbleMetrics.verticalPadding)
                            .modifier(UserBubbleSurface(isQueued: message.isQueued))

                        if message.isQueued {
                            if let onWithdraw {
                                Button {
                                    onWithdraw()
                                } label: {
                                    PsycheIconView(.closeCircleFilled, size: 22)
                                        .foregroundStyle(PsycheColors.statusErrorText)
                                }
                                .accessibilityLabel(Text("Remove queued message"))
                            }
                        }
                    }
                }
            }
            .modifier(PsycheOpenURLHandler())
            .contentShape(Rectangle())
            .contentShape(.contextMenuPreview, chatBubbleShape)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.content
                } label: {
                    PsycheLabel("Copy", icon: .copy)
                }
                if let onEdit {
                    Button {
                        onEdit()
                    } label: {
                        PsycheLabel("Edit", icon: .pencilLine)
                    }
                }
                if let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        PsycheLabel("Retry", icon: .restore)
                    }
                }
                if let onShareMessages {
                    Divider()
                    Button {
                        onShareMessages()
                    } label: {
                        PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                    }
                }
                if let open = searchHighlights?.openSearch {
                    if onShareMessages == nil { Divider() }
                    Button {
                        open(nil)
                    } label: {
                        PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                    }
                }
                if onDeleteFrom != nil || onCompact != nil {
                    Divider()
                }
                if onDeleteFrom != nil {
                    Button(role: .destructive) {
                        showDeleteFromConfirm = true
                    } label: {
                        PsycheLabel("Delete From Here", icon: .trash)
                    }
                }
                if let onCompact {
                    Button(role: .destructive) {
                        onCompact()
                    } label: {
                        PsycheLabel("Compact Above", icon: .collapse)
                    }
                }
            } preview: {
                MessageContextMenuPreview(text: message.content, isUserMessage: true, isQueued: message.isQueued)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, PsycheSpacing.xs)
        .alert(AppLocalized("Delete Message?"), isPresented: $showDeleteFromConfirm) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Delete"), role: .destructive) {
                onDeleteFrom?()
            }
        } message: {
            Text("This message and all messages after it will be deleted. This cannot be undone.")
        }
    }

    // MARK: Assistant Row

    private var assistantRow: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                BotAvatarView(
                    name: SoulStore.cachedMetadata.name.isEmpty ? "Psyche" : SoulStore.cachedMetadata.name,
                    size: 18
                )
                .accessibilityHidden(true)
                AssistantSoulName()
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, PsycheSpacing.xs)

            ForEach(message.blocks) { block in
                AssistantBlockView(
                    block: block,
                    message: message,
                    isActiveMessage: isActiveMessage,
                    commandStartTime: commandStartTime,
                    onStop: onStop,
                    onTapBlank: message.usage != nil ? { windowPoint in
                        let bottomZoneTop = rowFrameInWindow.maxY - 100
                        let inZone = windowPoint.y >= bottomZoneTop
                        usageTapLogger.debug("[usageTap] windowPt=\(String(format: "%.0f,%.0f", windowPoint.x, windowPoint.y)) rowBottom=\(String(format: "%.0f", rowFrameInWindow.maxY)) zoneTop=\(String(format: "%.0f", bottomZoneTop)) inZone=\(inZone) showUsage=\(showUsage)")
                        guard inZone else { return }

                        if showUsage {
                            withAnimation(.easeInOut(duration: 0.15)) { usageContentVisible = false }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                showUsage = false
                            }
                        } else {
                            showUsage = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                withAnimation(.easeInOut(duration: 0.2)) { usageContentVisible = true }
                            }
                        }
                    } : nil,
                    onShareMessages: onShareMessages,
                    browserPool: browserPool,
                    toolSnapshots: toolSnapshots,
                    highlightedBlockId: $highlightedBlockId,
                    detailBlock: $detailBlock
                )
            }

            if isActiveMessage && message.shouldShowTypingIndicator {
                TypingIndicator()
            }

            if let error = message.error {
                inlineError(error)
            }

            if canResume && message.error == nil {
                resumeBanner
            }

            if showUsage {
                HStack(spacing: 6) {
                    if let usage = message.usage {
                        usageCapsule(usage)
                            .opacity(usageContentVisible ? 1 : 0)
                            .accessibilityHidden(!usageContentVisible)
                    }
                    Spacer()
                    if showUsage, let completedAt = message.completedAt {
                        Text(Self.completedAtFormatter.string(from: completedAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .opacity(usageContentVisible ? 1 : 0)
                            .accessibilityHidden(!usageContentVisible)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { rowFrameInWindow = $0 }
        .background {
            Color.clear
                .contentShape(Rectangle())
                .contextMenu {
                    EquatableMenuGate(key: AssistantMenuKey(
                        messageId: message.id,
                        hasReadAloud: onReadAloud != nil,
                        hasShareMessages: onShareMessages != nil,
                        hasCompact: onCompact != nil,
                        isActive: isActiveMessage,
                        hasSearchInChat: searchHighlights?.openSearch != nil
                    )) {
                        Button {
                            UIPasteboard.general.string = fullReplyText
                        } label: {
                            PsycheLabel("Copy All", icon: .copy)
                        }
                        Button {
                            UIPasteboard.general.string = fullReplyText
                        } label: {
                            PsycheLabel(AppLocalized("Copy as Markdown"), icon: .quote)
                        }
                        if let onReadAloud {
                            Button {
                                onReadAloud()
                            } label: {
                                PsycheLabel(AppLocalized("Read from Start"), icon: .playCircle)
                            }
                            .disabled(isActiveMessage)
                        }
                        if let onShareMessages {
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
                        if let onCompact {
                            Divider()
                            Button(role: .destructive) {
                                onCompact()
                            } label: {
                                PsycheLabel("Compact Above", icon: .collapse)
                            }
                        }
                    }
                    .equatable()
                } preview: {
                    MessageContextMenuPreview(text: fullReplyText)
                }
        }
        .sheet(item: $detailBlock) { block in
            ToolLiveSheet(toolBlocks: message.blocks.filter { $0.toolStatus != nil },
                          initialIdx: message.blocks.filter({ $0.toolStatus != nil }).firstIndex(where: { $0.id == block.id }) ?? 0,
                          toolSnapshots: toolSnapshots, browserPool: browserPool)
        }
    }

    /// 24-hour HH:mm for the capsule's completion clock.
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
            Text(usageSummary(usage))
                .font(.system(size: 10, design: .monospaced))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(PsycheColors.bgUserBubble)
        .clipShape(Capsule())
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    private func usageSummary(_ u: TokenUsage) -> String {
        var parts: [String] = []
        if u.latestContextTokens > 0 {
            parts.append("ctx:\(formatTokenCount(u.latestContextTokens))")
        }
        parts.append("in:\(formatTokenCount(u.inputTokens))")
        parts.append("out:\(formatTokenCount(u.outputTokens))")
        if u.cacheReadTokens > 0 {
            parts.append("cache:\(formatTokenCount(u.cacheReadTokens))")
        }
        if u.cacheCreationTokens > 0 {
            parts.append("+cache:\(formatTokenCount(u.cacheCreationTokens))")
        }
        return parts.joined(separator: " ")
    }

    /// Shared with the composer usage line; see TokenCountFormatter.
    private func formatTokenCount(_ count: Int) -> String {
        TokenCountFormatter.short(count)
    }

    @ViewBuilder
    private func inlineError(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(8)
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

            if autoRetryAttempt > 0 {
                Text("Retry in \(autoRetryCountdown)s (\(autoRetryAttempt)/\(AIChatViewModel.retryDelays.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
            } else if let onRetry {
                Button(action: onRetry) {
                    HStack(spacing: 4) {
                        PsycheIconView(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                        Text("Retry")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(ChatColors.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(ChatColors.primaryText.opacity(0.15))
                    .clipShape(Capsule())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var resumeBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                PsycheIconView(systemName: "pause.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("Interrupted — tap Resume to continue")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onResume {
                Button(action: onResume) {
                    HStack(spacing: 4) {
                        PsycheIconView(systemName: "play.fill")
                            .font(.caption.weight(.semibold))
                        Text("Resume")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.orange)
                    .clipShape(Capsule())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

}

// MARK: - Bot Handoff Card

extension Notification.Name {
    /// Posted when a peer-bot handoff card expands or collapses its full envelope. `object` is the owning
    /// `ChatMessage.id`.
    static let botHandoffDisclosureToggled = Notification.Name("botHandoffDisclosureToggled")
}

/// Fixed geometry for `BotHandoffCardView`, shared with the V3 height estimator so the precalculated
/// row height matches the hosted SwiftUI card.
enum BotHandoffCardMetrics {
    static let horizontalInset: CGFloat = 16
    static let outerVerticalPadding: CGFloat = 4
    static let cardPaddingHorizontal: CGFloat = 12
    static let cardPaddingVertical: CGFloat = 12
    static let headerRowHeight: CGFloat = 22
    static let headerChipSpacing: CGFloat = 4
    static let headerChipHeight: CGFloat = 18
    static let headerHeight: CGFloat = headerRowHeight + headerChipSpacing + headerChipHeight
    static let summaryHeight: CGFloat = 54
    static let footerHeight: CGFloat = 28
    static let sectionSpacing: CGFloat = 8
    static let rawDividerTop: CGFloat = 8
    static let rawDividerHeight: CGFloat = 1
    static let rawDividerBottom: CGFloat = 8
    static let rawTextHeight: CGFloat = 200

    static func cardHeight(expanded: Bool) -> CGFloat {
        let base = cardPaddingVertical * 2
            + headerHeight
            + sectionSpacing
            + summaryHeight
            + sectionSpacing
            + footerHeight
        guard expanded else { return base }
        return base + rawDividerTop + rawDividerHeight + rawDividerBottom + rawTextHeight
    }

    static func rowHeight(expanded: Bool) -> CGFloat {
        cardHeight(expanded: expanded) + outerVerticalPadding * 2
    }
}

/// Compact left-aligned card for a peer-bot handoff envelope.
struct BotHandoffCardView: View {
    let envelope: BotHandoffEnvelope
    let isExpanded: Bool
    let onToggle: () -> Void

    private var accent: Color { HelperAccent.color }

    private var titleText: String {
        switch envelope.kind {
        case .assignment:
            return String(format: AppLocalized("Delegated by @%@"), envelope.senderName)
        case .consultation:
            return String(format: AppLocalized("Consultation from @%@"), envelope.senderName)
        }
    }

    private var authorityText: String {
        switch envelope.authority {
        case .behalf:
            return AppLocalized("On behalf of the user")
        case .info:
            return AppLocalized("Information only")
        case .own:
            return AppLocalized("Their own request")
        }
    }

    private var summaryText: String {
        let brief = envelope.brief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !brief.isEmpty { return brief }
        if let asked = envelope.asked,
           !asked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(format: AppLocalized("Asked: \"%@\""), asked)
        }
        return envelope.raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var iconName: String {
        switch envelope.kind {
        case .assignment: return "arrow.triangle.branch"
        case .consultation: return "questionmark.circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: BotHandoffCardMetrics.headerHeight, alignment: .topLeading)

            Color.clear.frame(height: BotHandoffCardMetrics.sectionSpacing)

            Text(summaryText)
                .font(.system(size: 14))
                .foregroundStyle(ChatColors.primaryText)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: BotHandoffCardMetrics.summaryHeight, alignment: .topLeading)

            Color.clear.frame(height: BotHandoffCardMetrics.sectionSpacing)

            footer
                .frame(height: BotHandoffCardMetrics.footerHeight, alignment: .center)

            if isExpanded {
                Color.clear.frame(height: BotHandoffCardMetrics.rawDividerTop)
                Rectangle()
                    .fill(Color(UIColor.separator).opacity(0.4))
                    .frame(height: BotHandoffCardMetrics.rawDividerHeight)
                Color.clear.frame(height: BotHandoffCardMetrics.rawDividerBottom)
                rawEnvelope
                    .frame(height: BotHandoffCardMetrics.rawTextHeight)
            }
        }
        .padding(.horizontal, BotHandoffCardMetrics.cardPaddingHorizontal)
        .padding(.vertical, BotHandoffCardMetrics.cardPaddingVertical)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(0.28), lineWidth: 1)
        )
        .padding(.vertical, BotHandoffCardMetrics.outerVerticalPadding)
        .accessibilityIdentifier("botHandoffCard")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(accent.opacity(0.15))
                    PsycheIconView(systemName: iconName, size: 11, fallbackWeight: .semibold)
                        .foregroundStyle(accent)
                }
                .frame(width: BotHandoffCardMetrics.headerRowHeight,
                       height: BotHandoffCardMetrics.headerRowHeight)

                Text(titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ChatColors.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(verbatim: envelope.shortId)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(accent.opacity(0.12)))
                    .fixedSize()
            }
            .frame(height: BotHandoffCardMetrics.headerRowHeight)

            Color.clear.frame(height: BotHandoffCardMetrics.headerChipSpacing)

            HStack(spacing: 0) {
                Text(authorityText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ChatColors.secondaryText)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ChatColors.secondaryText.opacity(0.10)))
                Spacer(minLength: 0)
            }
            .frame(height: BotHandoffCardMetrics.headerChipHeight)
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Text(isExpanded
                         ? AppLocalized("Hide full delegation")
                         : AppLocalized("View full delegation"))
                        .font(.system(size: 12.5, weight: .semibold))
                    PsycheIconView(systemName: isExpanded ? "chevron.up" : "chevron.down",
                                   size: 9,
                                   fallbackWeight: .semibold)
                }
                .foregroundStyle(accent)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded
                                ? AppLocalized("Hide full delegation")
                                : AppLocalized("View full delegation"))
        }
    }

    private var rawEnvelope: some View {
        ScrollView(.vertical) {
            Text(verbatim: envelope.raw)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(ChatColors.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(8)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(UIColor.tertiarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(UIColor.separator).opacity(0.4), lineWidth: 1)
        )
        .accessibilityIdentifier("botHandoffRawEnvelope")
    }
}

