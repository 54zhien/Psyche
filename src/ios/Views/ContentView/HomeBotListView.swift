//
//  HomeBotListView.swift
//  Psyche - home screen (Bot roster, Multi-Bot rooms, concentric bottom dock)
//
//  Native toolbar above a scrolling roster and a keyboard-pinned search dock.

import SwiftUI
import UIKit

enum HomeDockMetrics {
    static let pillHeight: CGFloat = 56
    static let topBarControlSize: CGFloat = 44
    static let topBarInsetHeight: CGFloat = 56
    static let botRowHeight: CGFloat = 80
    static let starAvatarSize: CGFloat = 96
    static let starTileWidth: CGFloat = 108
    static let starTileSpacing: CGFloat = 18

    static func avatarRingWidth(for size: CGFloat) -> CGFloat {
        size >= starAvatarSize ? 5.5 : (size >= botRowHeight ? 4.5 : max(2, size * 0.056))
    }
}

extension ContentView {
    @MainActor
    private var concentricEdgeInset: CGFloat {
        PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: HomeDockMetrics.pillHeight)
    }

    var homeBotListRoot: some View {
        let topSafeArea = PsycheDisplayGeometry.topSafeAreaInset
        let restingInset = concentricEdgeInset
        let topHeight = topSafeArea + HomeDockMetrics.topBarInsetHeight

        return HomeBotListScrollBody(
            didInitialLoad: didInitialLoad,
            isSearching: isSearching,
            searchQuery: searchQuery,
            activeHomeFilter: activeHomeFilter,
            roomLastMessagePreviews: roomLastMessagePreviews,
            sessions: sessions,
            topInset: topHeight + 4,
            bottomInset: max(homeDockClearance, restingInset + HomeDockMetrics.pillHeight) + 20,
            botPreviewText: { botPreviewText($0) },
            botTimestamp: { botTimestamp($0) },
            onOpenBot: { openBot($0) },
            onEditBot: { bot in
                editingBot = bot
                newBotInitiallyPrivate = false
                showBotEditor = true
            },
            onNewBot: { initiallyPrivate in
                searchFocused = false
                dismissNovaKeyboard()
                editingBot = nil
                newBotInitiallyPrivate = initiallyPrivate
                showBotEditor = true
            },
            onTogglePin: { bot in
                Task { @MainActor in
                    await botStore.togglePin(botId: bot.id)
                }
            },
            onDeleteBot: { deletingBot = $0 },
            onOpenRoom: { openRoom($0) },
            onNewRoom: {
                searchFocused = false
                dismissNovaKeyboard()
                showNewRoomSheet = true
            },
            onToggleRoomPin: { room in
                Task { @MainActor in
                    await botRoomStore.togglePin(roomId: room.id)
                }
            },
            onDeleteRoom: { room in
                Task { @MainActor in
                    await botRoomStore.deleteRoom(id: room.id)
                }
            },
            onRoomSettings: { room in
                searchFocused = false
                dismissNovaKeyboard()
                roomSettingsRoom = room
            },
            onClearFilter: {
                activeHomeFilter = nil
            }
        )
        .overlay(alignment: .top) {
            HomeTopFade(height: topHeight)
        }
        .overlay {
            HomeDockHost(height: HomeDockMetrics.pillHeight, restingInset: restingInset,
                         isHome: navigationPath.isEmpty, focused: searchFocused,
                         clearance: $homeDockClearance) {
                HomeBottomSearchDock(
                    searchText: $searchText,
                    externalFocused: $searchFocused,
                    concentricEdgeInset: concentricEdgeInset,
                    activeFilter: activeHomeFilter,
                    onSelectFilter: { filter in
                        withAnimation(PsycheMotion.resolved(.spring(response: 0.3, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                            activeHomeFilter = filter
                        }
                    },
                    onOpenInbox: { openInbox() },
                    onDismissSearch: { dismissSearch() }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) { homeProfileButton }
            ToolbarItem(placement: .navigationBarTrailing) { homeNewBotButton }
        }
        .task(id: botRoomStore.revision) {
            await refreshRoomLastMessagePreviews()
        }
    }

    // MARK: - Top Bar

    private var homeProfileButton: some View {
        Button(action: presentSettings) {
            PsycheIconView(systemName: "gearshape", size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .accessibilityIdentifier("home.settings")
        .modifier(HomeProfileMenu(enabled: hasHomeProfileMenu) { homeProfileMenu })
        .accessibilityLabel(Text("Settings"))
    }

    /// Default (untinted) circular glass button in the top-right. Tap creates
    /// a new Bot directly; long-press offers New Bot / New Group Chat.
    private var homeNewBotButton: some View {
        Menu {
            Button {
                presentNewBot()
            } label: {
                PsycheLabel("New Bot", icon: .bot)
            }
            Button {
                presentNewRoom()
            } label: {
                PsycheLabel("New Group Chat", icon: .chatBubbles)
            }
        } label: {
            PsycheIconView(systemName: "plus", size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .clipShape(Circle())
                .contentShape(Circle())
        } primaryAction: {
            presentNewBot()
        }
        .accessibilityLabel(Text("New Bot"))
    }

    private func presentNewBot() {
        searchFocused = false
        dismissNovaKeyboard()
        editingBot = nil
        newBotInitiallyPrivate = false
        showBotEditor = true
    }

    private func presentNewRoom() {
        searchFocused = false
        dismissNovaKeyboard()
        showNewRoomSheet = true
    }

    func openInbox() {
        searchFocused = false
        dismissNovaKeyboard()
        navigationPath.append(HomeNavRoute.inbox)
    }

    private var hasHomeProfileMenu: Bool {
        #if DEBUG
        return true
        #else
        if #available(iOS 17.0, *) { return SyncV2Bootstrap.isEnabled }
        return false
        #endif
    }

    @ViewBuilder
    private var homeProfileMenu: some View {
        if #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled {
            Button { activeToolSheet = .syncMigrationDetail } label: {
                PsycheLabel("Sync Status", icon: .cloudSync)
            }
        }
        #if DEBUG
        Button(action: toggleDebugScreenAwake) {
            PsycheLabel("Keep Screen Awake", icon: keepScreenAwake ? .checkCircleFilled : .sun)
        }
        #endif
    }

    private func presentSettings() {
        searchFocused = false
        activeToolSheet = .settings
        dismissNovaKeyboard()
    }

    private func botTimestamp(_ bot: BotProfile) -> Date {
        if let session = activeBotSession(bot) {
            return session.updatedAt
        }
        return bot.updatedAt
    }

    @MainActor
    private func refreshRoomLastMessagePreviews() async {
        let updated: [String: String]
        if botRoomStore.rooms.isEmpty {
            updated = [:]
        } else {
            updated = await ChatStore.shared.latestRoomPreviews()
        }
        guard !Task.isCancelled, updated != roomLastMessagePreviews else { return }
        roomLastMessagePreviews = updated
    }

    #if DEBUG
    func toggleDebugScreenAwake() {
        keepScreenAwake.toggle()
        IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "debug menu")
    }
    #endif

    // MARK: - Bot Roster Helpers

    func botPreviewText(_ bot: BotProfile) -> String? {
        guard let session = activeBotSession(bot) else { return nil }
        guard let preview = session.lastMessage, !preview.isEmpty else { return nil }
        return preview
    }

    private func activeBotSession(_ bot: BotProfile) -> ChatSession? {
        guard let sessionId = bot.activeSessionId,
              let session = sessionsByIdCache[sessionId] ?? sessions.first(where: { $0.id == sessionId }),
              session.source == "bot",
              session.botId == bot.id,
              !session.isArchivedBotSegment else { return nil }
        return session
    }

    /// Open the Bot's current segment, creating Part 1 on first tap.
    func openBot(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.openOrCreateActiveSession(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: true)
        }
    }
}

// MARK: - ScrollView Body

private struct HomeBotListScrollBody: View {
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var activityTracker = SessionActivityTracker.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var roomOrchestrator = BotRoomOrchestrator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let didInitialLoad: Bool
    let isSearching: Bool
    let searchQuery: String
    let activeHomeFilter: HomeFilterKind?
    let roomLastMessagePreviews: [String: String]
    let sessions: [ChatSession]
    let topInset: CGFloat
    let bottomInset: CGFloat
    let botPreviewText: (BotProfile) -> String?
    let botTimestamp: (BotProfile) -> Date

    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onNewBot: (Bool) -> Void
    let onTogglePin: (BotProfile) -> Void
    let onDeleteBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onNewRoom: () -> Void
    let onToggleRoomPin: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onClearFilter: () -> Void

    private var mainBotProfile: BotProfile? {
        botStore.mainBot ?? botStore.bots.first(where: { $0.isMain })
    }

    private func sortedBots(_ list: [BotProfile]) -> [BotProfile] {
        list.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.isPinned && rhs.isPinned {
                let lPin = lhs.pinnedAt ?? .distantPast
                let rPin = rhs.pinnedAt ?? .distantPast
                if lPin != rPin { return lPin > rPin }
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private var secondaryBots: [BotProfile] {
        sortedBots(botStore.bots.filter { !$0.isMain && $0.id != BotProfile.defaultMainId })
    }

    private var starredRooms: [BotRoom] {
        botRoomStore.rooms
            .filter(\.isPinned)
            .sorted { lhs, rhs in
                let lPin = lhs.pinnedAt ?? .distantPast
                let rPin = rhs.pinnedAt ?? .distantPast
                if lPin != rPin { return lPin > rPin }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private var statusSnapshot: HomeStatusSnapshot {
        HomeStatusSnapshot.live(
            bots: botStore.bots,
            sessions: sessions,
            rooms: botRoomStore.rooms,
            tracker: activityTracker,
            approvals: approvalCenter,
            orchestrator: roomOrchestrator
        )
    }

    var body: some View {
        let snapshot = statusSnapshot
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let persistenceError = botStore.lastPersistenceError {
                    persistenceWarningBanner(persistenceError)
                }

                if isSearching {
                    searchResultsContent(snapshot: snapshot)
                } else {
                    homeContent(snapshot: snapshot)
                }
            }
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if didInitialLoad, isSearching, !hasAnySearchMatches(snapshot: snapshot) {
                Text("No matching bots or rooms")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .task {
            await botStore.rebootstrapIfEmpty()
            await botRoomStore.bootstrapIfNeeded()
        }
    }

    // MARK: - Home Content

    @ViewBuilder
    private func homeContent(snapshot: HomeStatusSnapshot) -> some View {
        let main = filteredMainBot(snapshot: snapshot)
        let stars = filteredStarredRooms(snapshot: snapshot)
        let bots = filteredSecondaryBots(snapshot: snapshot)
        let rooms = filteredRooms(snapshot: snapshot)
        let isFiltering = activeHomeFilter != nil

        if isFiltering && main == nil && stars.isEmpty && bots.isEmpty && rooms.isEmpty {
            filterEmptyCard
        } else if !isFiltering && mainBotProfile == nil && secondaryBots.isEmpty && botRoomStore.rooms.isEmpty {
            noBotsEmptyCard
        } else {
            HomeStarStrip(
                mainBot: main,
                starredRooms: stars,
                memberBots: { memberBots(for: $0) },
                statusForBot: { snapshot.status(for: $0) },
                onOpenBot: onOpenBot,
                onEditBot: onEditBot,
                onOpenRoom: onOpenRoom,
                onRoomSettings: onRoomSettings,
                onDeleteRoom: onDeleteRoom,
                onToggleRoomPin: onToggleRoomPin
            )

            ForEach(bots, id: \.id) { bot in
                botRow(bot, status: snapshot.status(for: bot), highlightQuery: nil)
            }

            roomsContent(rooms: rooms, showsEmptyState: !isFiltering)
        }
    }

    @ViewBuilder
    private func roomsContent(rooms: [BotRoom], showsEmptyState: Bool) -> some View {
        if !rooms.isEmpty || showsEmptyState {
            Text("Rooms")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
                .padding(.top, 12)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            if rooms.isEmpty {
                HomeEmptyCard(
                    icon: .chatBubbles,
                    title: "No Rooms Yet",
                    subtitle: "Bring multiple Bots together in a shared conversation room.",
                    buttonTitle: "Create a Multi-Bot Room",
                    action: { onNewRoom() }
                )
            } else {
                ForEach(rooms, id: \.id) { room in
                    roomRow(room, highlightQuery: nil)
                }
            }
        }
    }

    private var filterEmptyCard: some View {
        HomeEmptyCard(
            icon: .sliders,
            title: "No Matching Items",
            subtitle: "No bots or group chats match this filter.",
            buttonTitle: "Clear Filter",
            action: {
                withAnimation(PsycheMotion.resolved(.spring(response: 0.32, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                    onClearFilter()
                }
            }
        )
    }

    private var noBotsEmptyCard: some View {
        HomeEmptyCard(
            icon: .bot,
            title: "No Bots Yet",
            subtitle: "Create specialized Bots for coding, research, or private workflows.",
            buttonTitle: "Create a Bot",
            action: { onNewBot(false) }
        )
    }

    // MARK: - Search Content

    @ViewBuilder
    private func searchResultsContent(snapshot: HomeStatusSnapshot) -> some View {
        let bots = matchingSearchBots(snapshot: snapshot)
        let rooms = matchingSearchRooms(snapshot: snapshot)

        if !bots.isEmpty {
            searchSectionHeader("Bots")
            ForEach(bots, id: \.id) { bot in
                botRow(bot, status: snapshot.status(for: bot), highlightQuery: searchQuery)
            }
        }

        if !rooms.isEmpty {
            searchSectionHeader("Rooms")
            ForEach(rooms, id: \.id) { room in
                roomRow(room, highlightQuery: searchQuery)
            }
        }
    }

    private func searchSectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Filtering & Matching

    private func filteredMainBot(snapshot: HomeStatusSnapshot) -> BotProfile? {
        guard let main = mainBotProfile, snapshot.matches(bot: main, filter: activeHomeFilter) else { return nil }
        return main
    }

    private func filteredStarredRooms(snapshot: HomeStatusSnapshot) -> [BotRoom] {
        starredRooms.filter { snapshot.matches(room: $0, filter: activeHomeFilter) }
    }

    private func filteredSecondaryBots(snapshot: HomeStatusSnapshot) -> [BotProfile] {
        secondaryBots.filter { snapshot.matches(bot: $0, filter: activeHomeFilter) }
    }

    private func filteredRooms(snapshot: HomeStatusSnapshot) -> [BotRoom] {
        botRoomStore.rooms.filter { snapshot.matches(room: $0, filter: activeHomeFilter) }
    }

    private func matchingSearchBots(snapshot: HomeStatusSnapshot) -> [BotProfile] {
        let terms = SearchKeywords.terms(searchQuery)
        guard !terms.isEmpty else { return [] }
        return botStore.bots.filter { bot in
            snapshot.matches(bot: bot, filter: activeHomeFilter)
                && (SearchKeywords.firstHit(in: bot.name, terms: terms) != nil
                    || SearchKeywords.firstHit(in: bot.roleSummary, terms: terms) != nil)
        }
    }

    private func matchingSearchRooms(snapshot: HomeStatusSnapshot) -> [BotRoom] {
        let terms = SearchKeywords.terms(searchQuery)
        guard !terms.isEmpty else { return [] }
        return botRoomStore.rooms.filter { room in
            snapshot.matches(room: room, filter: activeHomeFilter)
                && (SearchKeywords.firstHit(in: room.name, terms: terms) != nil
                    || SearchKeywords.firstHit(in: room.topic, terms: terms) != nil)
        }
    }

    private func hasAnySearchMatches(snapshot: HomeStatusSnapshot) -> Bool {
        !matchingSearchBots(snapshot: snapshot).isEmpty
            || !matchingSearchRooms(snapshot: snapshot).isEmpty
    }

    // MARK: - Rows

    private func botRow(_ bot: BotProfile, status: HomeFilterKind, highlightQuery: String?) -> some View {
        HomeBotListRow(
            bot: bot,
            status: status,
            previewText: botPreviewText(bot),
            timestamp: botTimestamp(bot),
            highlightQuery: highlightQuery,
            onOpen: { onOpenBot(bot) },
            onEdit: { onEditBot(bot) },
            onTogglePin: { onTogglePin(bot) },
            onDelete: { onDeleteBot(bot) }
        )
    }

    private func roomRow(_ room: BotRoom, highlightQuery: String?) -> some View {
        HomeRoomListRow(
            room: room,
            memberBots: memberBots(for: room),
            lastPreview: roomLastMessagePreviews[room.id],
            highlightQuery: highlightQuery,
            onOpen: { onOpenRoom(room.id) },
            onTogglePin: { onToggleRoomPin(room) },
            onSettings: { onRoomSettings(room) },
            onDelete: { onDeleteRoom(room) }
        )
    }

    private func memberBots(for room: BotRoom) -> [BotProfile] {
        room.memberBotIds.compactMap { botStore.bot(id: $0) }
    }

    // MARK: - Persistence Banner

    private func persistenceWarningBanner(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
        return HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(systemName: "exclamationmark.triangle.fill", size: PsycheIconMetrics.compact)
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)

            Text(verbatim: message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(PsycheColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Retry") {
                Task { @MainActor in
                    await botStore.reload()
                    await botStore.rebootstrapIfEmpty()
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(PsycheColors.textAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(PsycheColors.textAccent.opacity(0.12)))
            .buttonStyle(.plain)

            Button {
                botStore.clearPersistenceError()
            } label: {
                PsycheIconView(systemName: "xmark", size: PsycheIconMetrics.badge)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(PsycheSettingsHairline.cardFill))
        .overlay {
            shape.strokeBorder(PsycheColors.statusWarningText.opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

// MARK: - Concentric Bottom Search Dock

private struct HomeBottomSearchDock: View {
    enum Layout {
        static let gap: CGFloat = 10
    }

    @Binding var searchText: String
    @Binding var externalFocused: Bool
    @FocusState private var fieldFocused: Bool
    let concentricEdgeInset: CGFloat
    let activeFilter: HomeFilterKind?
    let onSelectFilter: (HomeFilterKind?) -> Void
    let onOpenInbox: () -> Void
    let onDismissSearch: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEditingSearch = false

    private var isSearchExpanded: Bool {
        fieldFocused || isEditingSearch
    }

    var body: some View {
        GeometryReader { geo in
            dockRow(availableWidth: geo.size.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: HomeDockMetrics.pillHeight)
        .onChange(of: fieldFocused) { focused in
            externalFocused = focused
            isEditingSearch = focused || !searchText.isEmpty
        }
        .onChange(of: externalFocused) { focused in
            if fieldFocused != focused { fieldFocused = focused }
        }
    }

    /// Inbox circle + search capsule + filter circle. Collapsed, the side
    /// buttons flank the search capsule at a constant gap; when search expands
    /// the side buttons slide off their edges (fading out) and the search
    /// capsule fills the row, all under one animation.
    private func dockRow(availableWidth: CGFloat) -> some View {
        let horizontalInset = concentricEdgeInset
        let rowWidth = max(0, availableWidth - horizontalInset * 2)
        let sideSize = HomeDockMetrics.pillHeight
        let collapsedSearchWidth = max(0, rowWidth - sideSize * 2 - Layout.gap * 2)
        let searchWidth = isSearchExpanded ? rowWidth : collapsedSearchWidth

        return PsycheLiquidGlassContainer(spacing: Layout.gap) {
            ZStack(alignment: .leading) {
                // Removing the glass views also removes their material from
                // the shared GlassEffectContainer. Opacity alone leaves
                // slivers at the edges of the expanded field on iOS 26.
                if !isSearchExpanded {
                    inboxButton.transition(.move(edge: .leading).combined(with: .opacity))
                }

                searchCapsule
                    .frame(width: searchWidth, height: HomeDockMetrics.pillHeight)
                    .offset(x: isSearchExpanded ? 0 : sideSize + Layout.gap)

                if !isSearchExpanded {
                    filterMenu
                        .offset(x: rowWidth - sideSize)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: rowWidth, height: HomeDockMetrics.pillHeight, alignment: .leading)
            .animation(
                PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion),
                value: isSearchExpanded
            )
        }
        .padding(.horizontal, horizontalInset)
        .frame(maxWidth: .infinity)
    }

    private var inboxButton: some View {
        Button(action: onOpenInbox) {
            PsycheIconView(systemName: "tray", size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                .clipShape(Circle())
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Inbox"))
    }

    private var filterMenu: some View {
        Menu {
            Button {
                onSelectFilter(nil)
            } label: {
                if activeFilter == nil {
                    PsycheLabel("All Statuses", systemName: "checkmark")
                } else {
                    Text("All Statuses")
                }
            }
            Divider()
            ForEach(HomeFilterKind.allCases) { kind in
                Button {
                    onSelectFilter(kind)
                } label: {
                    if activeFilter == kind {
                        PsycheLabel(kind.title, systemName: "checkmark")
                    } else {
                        Text(kind.title)
                    }
                }
            }
        } label: {
            PsycheIconView(systemName: "line.3.horizontal.decrease", size: PsycheIconMetrics.action)
                .foregroundStyle(activeFilter != nil ? PsycheColors.interactivePrimaryLabel : PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                .clipShape(Circle())
                .modifier(PsycheFloatingGlassSurface(
                    shape: Circle(),
                    tint: activeFilter != nil ? PsycheColors.interactivePrimaryBg : nil,
                    interactive: true
                ))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Filter"))
    }

    private var searchCapsule: some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(systemName: "magnifyingglass", size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)
                .onTapGesture {
                    fieldFocused = true
                    isEditingSearch = true
                }

            TextField("Search", text: $searchText, onEditingChanged: { editing in
                if editing {
                    isEditingSearch = true
                } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !fieldFocused {
                    isEditingSearch = false
                }
            })
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(PsycheColors.textPrimary)
            .tint(PsycheColors.textAccent)
            .focused($fieldFocused)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("home.search")
            .submitLabel(.search)
            .autocorrectionDisabled()
            .onSubmit {
                fieldFocused = false
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isEditingSearch = false
                }
            }

            if isSearchExpanded || !searchText.isEmpty {
                Button(action: clearSearch) {
                    PsycheIconView(systemName: "xmark.circle.fill", size: PsycheIconMetrics.action)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("home.clear")
                .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, (isSearchExpanded || !searchText.isEmpty) ? 8 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(HomeDockGlassCapsule())
    }

    private func clearSearch() {
        onDismissSearch()
        fieldFocused = false
        isEditingSearch = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }
}

private struct HomeProfileMenu<Items: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let items: () -> Items
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.contextMenu(menuItems: items) }
        else { content }
    }
}
