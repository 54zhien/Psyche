//
//  BotDrawerSection.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  The Bot roster in the sidebar: one Liquid Glass row per Bot plus the
//  compact "Bots" section header used by both the iPhone drawer and the
//  iPad split list. Rows mirror SessionRow's geometry (30pt identity tile,
//  two text lines, trailing status slot) and use the same drawer card
//  surfaces as Pinned / date-grouped chats.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

/// One Bot in the sidebar roster. Tapping opens (or creates) its active
/// segment; the context menu owns every destructive / lifecycle action.
struct BotDrawerRow: View {
    let bot: BotProfile
    /// A segment of this Bot is currently running an agent loop.
    let isActive: Bool
    let isHighlighted: Bool
    let previewText: String?
    let sideThreadCount: Int
    let segmentKind: DrawerCardSegmentKind
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onNewSideThread: () -> Void
    let onShowThreads: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    private var subtitleText: String {
        if let previewText, !previewText.isEmpty { return previewText }
        let role = bot.roleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return role.isEmpty ? AppLocalized("Tap to chat") : role
    }

    var body: some View {
        HStack(spacing: PsycheSpacing.xs) {
            Button(action: onOpen) {
                rowContent
            }
            .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: bot.name))
            .accessibilityValue(Text(verbatim: subtitleText))
            .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : [.isButton])

            if sideThreadCount > 0 {
                Button(action: onShowThreads) {
                    HStack(spacing: 3) {
                        PsycheIconView(systemName: "bubble.left.and.bubble.right", size: 10.5)
                        Text(verbatim: "\(sideThreadCount)")
                            .font(.system(size: fontSettings.scaledApp(11), weight: .semibold))
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(PsycheColors.bgTertiary))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .padding(.trailing, bot.executionTarget.isLocal ? PsycheMetrics.Sidebar.drawerCardRowPaddingH : 0)
                .accessibilityLabel(Text("Side Threads (\(sideThreadCount))"))
            }

            if !bot.executionTarget.isLocal {
                // Phase 3 slot: a Bot running on a remote Windows/macOS host.
                PsycheIconView(systemName: "desktopcomputer", size: 12)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .padding(.trailing, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
                    .accessibilityHidden(true)
            }
        }
        .contextMenu { contextMenu }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: isHighlighted)
        )
    }

    private var rowContent: some View {
        HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
            botIcon

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: 5) {
                    Text(verbatim: bot.name)
                        .font(.system(size: fontSettings.scaledApp(15), weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if bot.isMain { mainBadge }
                    if bot.isPrivate {
                        PsycheIconView(systemName: "lock.shield.fill", size: 10)
                            .foregroundStyle(PsycheColors.textTertiary)
                            .accessibilityHidden(true)
                    }
                    if bot.isPinned {
                        PsycheIconView(systemName: "pin.fill", size: 10)
                            .foregroundStyle(PsycheColors.textTertiary)
                            .accessibilityHidden(true)
                    }
                }

                Text(verbatim: subtitleText)
                    .font(.system(size: fontSettings.scaledApp(13)))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
        .padding(.trailing, (sideThreadCount > 0 || !bot.executionTarget.isLocal) ? 4 : PsycheMetrics.Sidebar.drawerCardRowPaddingH)
        .padding(.vertical, 6)
        .frame(minHeight: PsycheMetrics.Sidebar.drawerRowMinHeight)
        .contentShape(Rectangle())
    }

    private var botIcon: some View {
        SoulIconView(icon: bot.displayIcon, size: 30)
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .fill(PsycheColors.bgListIcon)
            )
            .overlay {
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if isActive {
                    BotRunningDot()
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private var mainBadge: some View {
        Text("Main")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(PsycheColors.textAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(PsycheColors.textAccent.opacity(0.14)))
            .fixedSize()
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button { onEdit() } label: {
            Label("Edit Bot", systemImage: "pencil")
        }
        Button { onNewSideThread() } label: {
            Label("New Side Thread", systemImage: "plus.bubble")
        }
        Button { onShowThreads() } label: {
            Label("Side Threads", systemImage: "bubble.left.and.bubble.right")
        }
        Button { onTogglePin() } label: {
            Label(bot.isPinned ? "Unpin" : "Pin",
                  systemImage: bot.isPinned ? "pin.slash" : "pin")
        }
        if !bot.isMain && bot.id != BotProfile.defaultMainId {
            Divider()
            Button(role: .destructive) { onDelete() } label: {
                Label("Delete Bot", systemImage: "trash")
            }
        }
    }
}

/// Small pulsing success dot layered over the Bot icon while its active
/// segment runs. Reduce Motion keeps the dot static.
private struct BotRunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.statusSuccessText)
            .frame(width: 8, height: 8)
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.bgElevatedPrimary, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .scaleEffect(pulsing ? 1.15 : 0.92)
            .opacity(pulsing ? 0.86 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Compact row for an open Side Thread or a matching Bot thread in search.
struct BotThreadDrawerRow: View {
    let bot: BotProfile?
    let session: ChatSession
    let isMainThread: Bool
    let isActive: Bool
    let isHighlighted: Bool
    let highlightQuery: String?
    let matchSnippet: String?
    let segmentKind: DrawerCardSegmentKind
    let onOpen: () -> Void
    let onShowAllThreads: (() -> Void)?
    let onArchive: (() -> Void)?

    @ObservedObject private var fontSettings = FontSettings.shared

    private var threadTitle: String {
        let trimmed = session.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isMainThread {
            if trimmed.isEmpty
                || trimmed == bot?.name
                || trimmed == BotMainThread.untitledThread
                || trimmed == BotMainThread.untitledTask {
                return BotMainThread.mainThreadTitle
            }
            return trimmed
        }
        if !trimmed.isEmpty { return trimmed }
        if session.effectiveSegmentIndex > 1 {
            return "Side Thread · Part \(session.effectiveSegmentIndex)"
        }
        return "Side Thread"
    }

    private var subtitleText: String {
        if let matchSnippet, !matchSnippet.isEmpty { return matchSnippet }
        if let last = session.lastMessage, !last.isEmpty { return last }
        return AppLocalized("No messages yet")
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
                ZStack(alignment: .bottomTrailing) {
                    SoulIconView(icon: bot?.displayIcon ?? "", size: 20)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
                                .fill(PsycheColors.bgListIcon)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
                                .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                                .allowsHitTesting(false)
                        }
                    if isActive {
                        BotRunningDot()
                            .offset(x: 2, y: 2)
                    }
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    HStack(spacing: 5) {
                        highlightedTitle
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let botName = bot?.name, !botName.isEmpty {
                            Text(verbatim: botName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(PsycheColors.textAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(PsycheColors.textAccent.opacity(0.12)))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }

                    highlightedSubtitle
                        .lineLimit(matchSnippet != nil ? 2 : 1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: SessionRow.relativeDateImpl(session.updatedAt))
                    .font(.system(size: fontSettings.scaledApp(11.5)))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
            .padding(.vertical, 6)
            .frame(minHeight: PsycheMetrics.Sidebar.drawerRowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
        .contextMenu {
            Button(action: onOpen) {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            if let onShowAllThreads {
                Button(action: onShowAllThreads) {
                    Label("Side Threads", systemImage: "bubble.left.and.bubble.right")
                }
            }
            if let onArchive {
                Divider()
                Button(role: .destructive, action: onArchive) {
                    Label("Archive Thread", systemImage: "archivebox")
                }
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: isHighlighted)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: threadTitle))
        .accessibilityValue(Text(verbatim: subtitleText))
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : [.isButton])
    }

    @ViewBuilder
    private var highlightedTitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(14.5), weight: .semibold)
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: threadTitle, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: threadTitle, query: query, baseColor: PsycheColors.textPrimary))
                .font(font)
        } else {
            Text(verbatim: threadTitle)
                .font(font)
                .foregroundStyle(PsycheColors.textPrimary)
        }
    }

    @ViewBuilder
    private var highlightedSubtitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(12.5))
        if let query = highlightQuery, !query.isEmpty, let snippet = matchSnippet, !snippet.isEmpty,
           SearchKeywords.firstHit(in: snippet, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: snippet, query: query, baseColor: PsycheColors.textSecondary))
                .font(font)
        } else {
            Text(verbatim: subtitleText)
                .font(font)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

extension ContentView {
    /// "Bots" — the Pure Bot Mode roster rendered by both list layouts, plus
    /// an inline "Active Side Threads" subsection for jumping directly into any
    /// Bot's open Side Threads.
    @ViewBuilder
    var novaBotsSection: some View {
        if botStore.hasBootstrapped {
            botSectionHeaderRow

            let bots = botStore.bots
            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                botDrawerRow(bot, segmentKind: botSegmentKind(index: index, total: bots.count))
            }

            Color.clear
                .frame(height: 8)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .modifier(SelectionDisabledIfAvailable())

            let activeSideThreads = activeBotSideThreads
            if !activeSideThreads.isEmpty {
                botSectionSubheader("Active Side Threads", systemImage: "bubble.left.and.bubble.right")

                ForEach(Array(activeSideThreads.enumerated()), id: \.element.session.id) { index, item in
                    botThreadDrawerRow(
                        item.session,
                        bot: item.bot,
                        isMainThread: false,
                        highlightQuery: nil,
                        matchSnippet: nil,
                        segmentKind: botSegmentKind(index: index, total: activeSideThreads.count)
                    )
                }

                Color.clear
                    .frame(height: 8)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .modifier(SelectionDisabledIfAvailable())
            }
        }
    }

    private var matchedSearchBots: [BotProfile] {
        let terms = SearchKeywords.terms(searchQuery)
        guard !terms.isEmpty else { return [] }
        return botStore.bots.filter { bot in
            SearchKeywords.firstHit(in: bot.name, terms: terms) != nil
                || SearchKeywords.firstHit(in: bot.roleSummary, terms: terms) != nil
        }
    }

    private var matchedSearchThreads: [ChatSession] {
        guard let matchedIds = searchMatchedIds else { return [] }
        return sessions.filter {
            $0.botId != nil && !$0.isArchivedBotSegment && matchedIds.contains($0.id)
        }
    }

    var hasBotSearchMatches: Bool {
        !matchedSearchBots.isEmpty || !matchedSearchThreads.isEmpty
    }

    /// Pure Bot Mode search results: matching Bots + non-archived matching Bot threads.
    @ViewBuilder
    var novaBotSearchResultsSection: some View {
        let bots = matchedSearchBots
        let threads = matchedSearchThreads

        if !bots.isEmpty {
            botSectionSubheader("Bots")
            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                botDrawerRow(bot, segmentKind: botSegmentKind(index: index, total: bots.count))
            }
            Color.clear
                .frame(height: 8)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .modifier(SelectionDisabledIfAvailable())
        }

        if !threads.isEmpty {
            botSectionSubheader("Threads")
            ForEach(Array(threads.enumerated()), id: \.element.id) { index, thread in
                let ownerBot = thread.botId.flatMap { botStore.bot(id: $0) }
                let mainId = ownerBot.flatMap { bot in
                    botStore.resolvedMainThreadId(
                        for: bot.id,
                        segments: sessions.filter { $0.botId == bot.id }
                    ) ?? bot.activeSessionId
                }
                botThreadDrawerRow(
                    thread,
                    bot: ownerBot,
                    isMainThread: thread.id == mainId,
                    highlightQuery: searchQuery,
                    matchSnippet: searchMatchSnippets[thread.id],
                    segmentKind: botSegmentKind(index: index, total: threads.count)
                )
            }
            Color.clear
                .frame(height: 8)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .modifier(SelectionDisabledIfAvailable())
        }
    }

    private func botSectionSubheader(_ title: LocalizedStringKey, systemImage: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let systemImage {
                PsycheIconView(systemName: systemImage, size: 10.5, fallbackWeight: .semibold)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .modifier(DrawerSectionLabelBadge())
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .modifier(SelectionDisabledIfAvailable())
    }

    private var botSectionHeaderRow: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Text("Bots")
                .font(.system(size: 12.5, weight: .semibold))
                .modifier(DrawerSectionLabelBadge())

            Spacer(minLength: 0)

            Button {
                editingBot = nil
                showBotEditor = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(PsycheColors.bgListIcon))
                    .overlay {
                        Circle()
                            .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Bot"))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .modifier(SelectionDisabledIfAvailable())
    }

    private func botDrawerRow(_ bot: BotProfile,
                              segmentKind: DrawerCardSegmentKind) -> BotDrawerRow {
        BotDrawerRow(
            bot: bot,
            isActive: botIsRunning(bot),
            isHighlighted: botIsHighlighted(bot),
            previewText: botPreviewText(bot),
            sideThreadCount: botSideThreadCount(bot),
            segmentKind: segmentKind,
            onOpen: { openBot(bot) },
            onEdit: {
                editingBot = bot
                showBotEditor = true
            },
            onNewSideThread: { startNewBotSideThread(bot) },
            onShowThreads: { segmentsSheetBot = bot },
            onTogglePin: {
                Task { @MainActor in
                    await botStore.togglePin(botId: bot.id)
                }
            },
            onDelete: { deletingBot = bot }
        )
    }

    private func botIsRunning(_ bot: BotProfile) -> Bool {
        if let sessionId = bot.activeSessionId, sessionIsRunning(sessionId) {
            return true
        }
        return sessions.contains {
            $0.botId == bot.id && !$0.isArchivedBotSegment && sessionIsRunning($0.id)
        }
    }

    private func botIsHighlighted(_ bot: BotProfile) -> Bool {
        guard novaDestination == .home else { return false }
        let activeRoute: String? = isWideLayout
            ? selectedSessionId
            : (navigationPath.isEmpty ? novaActiveSessionId : currentStackSessionId)
        guard let activeId = activeRoute.flatMap({ persistedSessionId(for: $0) }) else {
            return false
        }
        if sessionsByIdCache[activeId]?.botId == bot.id {
            return true
        }
        return bot.activeSessionId == activeId
    }

    private var activeBotSideThreads: [(bot: BotProfile, session: ChatSession)] {
        botStore.bots.flatMap { bot in
            botOpenSideThreads(bot).map { (bot: bot, session: $0) }
        }
    }

    private func botOpenSideThreads(_ bot: BotProfile) -> [ChatSession] {
        let openSessions = sessions.filter {
            $0.botId == bot.id
                && !$0.isArchivedBotSegment
                && $0.source != "scheduled"
                && $0.source != "room"
        }
        let mainId = botStore.resolvedMainThreadId(for: bot.id, segments: openSessions) ?? bot.activeSessionId
        return openSessions.filter { $0.id != mainId }
    }

    private func botSideThreadCount(_ bot: BotProfile) -> Int {
        botOpenSideThreads(bot).count
    }

    private func botThreadDrawerRow(
        _ session: ChatSession,
        bot: BotProfile?,
        isMainThread: Bool,
        highlightQuery: String?,
        matchSnippet: String?,
        segmentKind: DrawerCardSegmentKind
    ) -> BotThreadDrawerRow {
        BotThreadDrawerRow(
            bot: bot,
            session: session,
            isMainThread: isMainThread,
            isActive: sessionIsRunning(session.id),
            isHighlighted: novaDestination == .home && isSessionHighlighted(session.id),
            highlightQuery: highlightQuery,
            matchSnippet: matchSnippet,
            segmentKind: segmentKind,
            onOpen: {
                switchToSession(session.id, animated: true)
                closeNovaDrawer()
            },
            onShowAllThreads: bot.map { owner in { segmentsSheetBot = owner } },
            onArchive: (!isMainThread && bot != nil) ? {
                let botId = bot!.id
                Task { @MainActor in
                    if await botStore.archiveThread(sessionId: session.id, botId: botId) {
                        refreshSessionList()
                    }
                }
            } : nil
        )
    }

    private func botPreviewText(_ bot: BotProfile) -> String? {
        guard let sessionId = bot.activeSessionId else { return nil }
        let session = sessionsByIdCache[sessionId] ?? sessions.first { $0.id == sessionId }
        guard let preview = session?.lastMessage, !preview.isEmpty else { return nil }
        return preview
    }

    private func botSegmentKind(index: Int, total: Int) -> DrawerCardSegmentKind {
        if total <= 1 { return .lone }
        if index == 0 { return .top }
        if index >= total - 1 { return .bottom }
        return .middle
    }

    /// Open the Bot's current segment, creating Part 1 on first tap.
    func openBot(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.openOrCreateActiveSession(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }

    /// `/new-part` equivalent from the row's context menu.
    func startNewBotPart(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.startNewSegment(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }

    /// Open a new parallel side thread under `bot` without archiving Main.
    func startNewBotSideThread(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.createSideThread(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }
}
