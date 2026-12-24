import SwiftUI

// MARK: - Context-menu preview

/// Opaque, scrollable platter shown during a message's long press.
struct MessageContextMenuPreview: View {
    let text: String
    var isUserMessage = false
    var neighbors = BubbleNeighbors()

    /// [T-ios-usermsg-preview-adaptive-width] Width is now a CAP, not a fixed
    /// size. A short user bubble ("ok") previously lifted into a full 360pt
    /// platter; the platter now hugs the laid-out text width (measured by the
    /// same GeometryReader that already measured height) and only long lines
    /// wrap at this cap, iMessage-style.
    private let maxCardWidth: CGFloat = 360
    /// Long messages cap the platter to this fraction of screen height and
    /// scroll inside; short messages size to content (min of the two).
    private var maxCardHeight: CGFloat { UIScreen.main.bounds.height * 0.55 }

    @State private var contentSize: CGSize = .zero

    /// [T-ios-ctxmenu-preview-watchdog] Hard cap on the characters handed to
    /// the preview's `Text`.
    ///
    /// This platter is a lift-to-peek preview: it is capped to 55% of screen
    /// height and scrolls, so only the first screenful is ever readable. But
    /// the `Text` was given the WHOLE reply, and the `GeometryReader` below
    /// forces SwiftUI to typeset all of it through CoreText — on the main
    /// thread — just to produce `contentSize`. Cost is super-linear in length.
    /// Measured at this exact font (16.5pt) and wrap width (360 - 2*16 = 328pt):
    ///
    ///      4,000 chars   0.25s
    ///      8,000 chars   0.98s
    ///     12,000 chars   1.63s
    ///     20,000 chars   4.50s
    ///     24,000 chars   6.48s     <- the reported 5591ms hang lands here
    ///     30,000 chars  10.14s
    ///     40,000 chars  17.96s
    ///
    /// which is the issue #284 foreground SIGKILL: a long reply, a main-thread
    /// hang of 5591ms in CTLineCreateWithAttributedString ->
    /// ResolvedStyledText.draw, watchdog kill, memory normal (not an OOM).
    ///
    /// Note the cost is driven by LENGTH, not by LaTeX: raw LaTeX source
    /// measured FASTER than prose at equal length (40,000 chars of formula
    /// source = 0.178s), because its long unspaced backslash runs produce far
    /// fewer line-break opportunities than CJK, where nearly every character is
    /// a break candidate. The reporter's LaTeX-heavy reply was simply a long
    /// one. Capping the string keeps this flat at ~0.06s for any input size.
    private static let maxPreviewChars = 2000

    var body: some View {
        let shown = text.isEmpty ? " " : String(text.prefix(Self.maxPreviewChars))
        ScrollView(.vertical, showsIndicators: true) {
            // No `.frame(maxWidth: .infinity)` here — the Text must report its
            // NATURAL width so short messages yield a narrow platter. The wrap
            // width comes from the ScrollView's width (the outer .frame below),
            // which starts at the cap and shrinks to the measured content.
            Text(shown)
                .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                .foregroundStyle(isUserMessage ? Color.white : PsycheColors.textPrimary)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, isUserMessage ? UserMessageBubbleMetrics.horizontalPadding : BotBubbleMetrics.horizontal)
                .padding(.vertical, BotBubbleMetrics.vertical)
                .background(
                    // Measure the laid-out text size so the platter can hug
                    // content (short) or cap + wrap/scroll (long).
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: PreviewContentSizeKey.self, value: geo.size)
                    }
                )
        }
        .onPreferenceChange(PreviewContentSizeKey.self) { contentSize = $0 }
        // Size = content size, capped. Falls back to the caps until the first
        // measurement lands so the platter never collapses to zero. The small
        // width floor keeps an (attachment-only) empty-text preview from
        // rendering as a sliver.
        .frame(
            width: contentSize.width > 0 ? min(max(contentSize.width, 60), maxCardWidth) : maxCardWidth,
            height: contentSize.height > 0 ? min(contentSize.height, maxCardHeight) : maxCardHeight
        )
        .modifier(ContextMenuPreviewSurface(isUserMessage: isUserMessage, neighbors: neighbors))
    }
}

/// Keep the preview opaque while matching the lifted bubble's corner radii.
private struct ContextMenuPreviewSurface: ViewModifier {
    let isUserMessage: Bool
    let neighbors: BubbleNeighbors

    func body(content: Content) -> some View {
        let shape = ChatBubbleShape(side: isUserMessage ? .outgoing : .incoming, neighbors: neighbors)
        if isUserMessage {
            content
                .modifier(UserBubbleSurface(neighbors: neighbors))
                .background(PsycheColors.bgCanvas)
                .clipShape(shape)
        } else {
            content
                .background(PsycheColors.bgSecondary)
                .background(PsycheColors.bgCanvas)
                .clipShape(shape)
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
    var onRetry: (() -> Void)?
    var onEdit: (() -> Void)?
    /// [T-ios-delete-from-message] Delete this user message and everything
    /// after it. Only set for non-queued user bubbles when idle.
    var onDeleteFrom: (() -> Void)?
    var onWithdraw: (() -> Void)?
    var onCompact: (() -> Void)?
    var onShareMessages: (() -> Void)?
    /// When set, presents the compact summary sheet outside the cell tree (V3).
    /// Falls back to a local .sheet when nil (non-V3 / standalone usage).
    var onShowCompactSummary: ((String) -> Void)?
    /// Triggers AIChatViewModel.revertCompact(). Wired from AIChatView so the
    /// row + sheet stay free of view-model imports.
    var onRevertCompact: (() -> Void)?
    var bubbleNeighbors = BubbleNeighbors()
    @State private var showCompactSummary = false
    /// [T-ios-delete-from-message] Confirmation gate for the suffix delete.
    @State private var showDeleteFromConfirm = false
    /// [T-in-chat-search] Highlights and the "Search in Chat" opener; nil
    /// outside the message list.
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// [T-in-chat-search] Key of this message's text for the search.
    private func searchKey(_ field: ChatSearchField = .body) -> ChatSearchUnitKey {
        ChatSearchUnitKey(messageId: message.id, blockId: nil, field: field)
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
            // Replies are rendered block by block in the list and export.
            EmptyView()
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
            // [T-browser-download-ux-v4] No .lineLimit(1).fixedSize() here:
            // fixedSize forced the text to its full ideal width, so a long
            // systemInfo line (e.g. pre-v3 "Downloaded … to /var/psyche/… —
            // psyche://…" rows persisted in history) overflowed BOTH screen
            // edges from this centered row. layoutPriority keeps the flexible
            // dividers from squeezing the text; past the available width the
            // text wraps (UIKit breaks unspaced tokens like paths/URLs
            // mid-word) instead of clipping.
            .layoutPriority(1)
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, compact ? 16 : 6)
    }

    // MARK: User Row

    /// User message text without the `<user-attached-files>` metadata and
    /// without any `<system-reminder>` note meant for the model (e.g. the
    /// answer to a deferred user_ask) - [T-user-bubble-reminder-strip].
    private var userDisplayText: String {
        // [T-in-chat-search] The search reads the bubble through this same
        // function (ChatSearchDisplayText.userBubble).
        SystemReminderStripper.userBubbleText(message.content)
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                UserAttachmentList(attachments: message.attachments, searchMessageId: message.id)
            } else if !message.inputAttachments.isEmpty {
                QueuedAttachmentPreview(attachments: message.inputAttachments)
            }

            let text = userDisplayText
            if !text.isEmpty {
                HStack(spacing: UserMessageBubbleMetrics.withdrawSpacing) {
                    // A queued message keeps the same right edge as sent messages.
                    if message.isQueued, let onWithdraw {
                        Button(action: onWithdraw) {
                            PsycheIconView(.closeCircleFilled, size: UserMessageBubbleMetrics.withdrawSize)
                                .foregroundStyle(PsycheColors.statusErrorText)
                        }
                        .accessibilityLabel(Text("Remove queued message"))
                    }
                    BubbleTextLayout {
                        SearchHighlightText(text, key: searchKey())
                            .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, UserMessageBubbleMetrics.horizontalPadding)
                    .padding(.vertical, UserMessageBubbleMetrics.verticalPadding)
                    .modifier(UserBubbleSurface(neighbors: bubbleNeighbors))
                }
            }
        }
        .modifier(PsycheOpenURLHandler())
        .contentShape(Rectangle())
        // The hit area stays rectangular. The lift follows the bubble's shape.
        .contentShape(.contextMenuPreview, ChatBubbleShape(side: .outgoing, neighbors: bubbleNeighbors))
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
            // [T-multi-select-share] Copy / Edit / Retry, a divider, then Share
            // Chat… on its own; the destructive items stay last.
            if let onShareMessages {
                Divider()
                Button {
                    onShareMessages()
                } label: {
                    PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                }
            }
            // [T-in-chat-search]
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
            // [T-ios-longpress-menu-preview-background] Opaque card so the
            // long-press preview isn't transparent (see MessageContextMenuPreview).
            MessageContextMenuPreview(text: userDisplayText, isUserMessage: true, neighbors: bubbleNeighbors)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, UserMessageBubbleMetrics.leading)
        .padding(.horizontal, BotBubbleMetrics.rowMargin)
        // [T-ios-delete-from-message] Suffix deletion is irreversible and takes
        // the following replies with it, so it gets an explicit confirmation
        // rather than firing straight off the menu.
        .alert(AppLocalized("Delete Message?"), isPresented: $showDeleteFromConfirm) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Delete"), role: .destructive) {
                onDeleteFrom?()
            }
        } message: {
            Text("This message and all messages after it will be deleted. This cannot be undone.")
        }
    }

}

// MARK: - Bot Handoff Card

extension Notification.Name {
    /// Posted when a peer-bot handoff card expands or collapses its full
    /// envelope. `object` is the owning `ChatMessage.id`. The V3 list uses it
    /// to invalidate the cached row height so the disclosure reflows in place.
    static let botHandoffDisclosureToggled = Notification.Name("botHandoffDisclosureToggled")
}

/// Fixed geometry for `BotHandoffCardView`, shared with the V3 height
/// estimator so the precalculated row height matches the hosted SwiftUI card.
/// Every section inside the card has an explicit height (text is line-limited
/// to its box), so the card height depends only on the disclosure state.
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

/// Compact left-aligned card for a peer-bot handoff envelope. The raw prompt
/// stays intact in `ChatMessage.content` (the model still reads the full
/// envelope); this view only changes how that user-role row is presented.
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
                    PsycheIconView(systemName: iconName, size: 11)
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
                                   size: 9)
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


