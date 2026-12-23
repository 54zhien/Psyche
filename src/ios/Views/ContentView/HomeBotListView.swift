//
//  HomeBotListView.swift
//  Psyche - home screen (Bot roster, Multi-Bot rooms, concentric bottom dock)
//
//  Primary root view inside NavigationStack:
//  - Floating 44pt Liquid Glass top bar (settings gear + New Bot glass button)
//  - Apple iOS 26 .soft top & bottom scroll-edge hosts via PsycheEdgeFade
//  - ScrollView + LazyVStack with a top star strip (Main Bot + starred group
//    chats), one flat Bot list, flat Rooms list, and fallback empty states
//  - Instant search across Bots and Rooms
//  - Exact 56pt concentric Liquid Glass bottom dock (Inbox + morphing Search capsule + Filter menu)
//

import SwiftUI
import UIKit

enum HomeDockMetrics {
    static let pillHeight: CGFloat = 56
    static let topBarControlSize: CGFloat = 44
    static let topBarInsetHeight: CGFloat = 56
    static let botRowHeight: CGFloat = 72
    static let starAvatarSize: CGFloat = 84
    static let starTileWidth: CGFloat = 96
    static let starTileSpacing: CGFloat = 18
}

extension ContentView {
    @MainActor
    private var concentricEdgeInset: CGFloat {
        PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: HomeDockMetrics.pillHeight)
    }

    var homeBotListRoot: some View {
        // [T-home-dock-keyboard-ownership] The home root ignores the keyboard
        // edge unconditionally and the dock lifts itself by the measured
        // keyboard overlap. The ownership gate only controls whether keyboard
        // readings are accepted: while a chat is pushed on top and owns the
        // keyboard, home ignores those readings so its dock never rides the
        // chat keyboard or the interactive swipe-back gesture.
        let homeOwnsKeyboard = navigationPath.isEmpty && (searchFocused || homeKeyboardLatch)
        // [T-home-pop-glass-stability] The keyboard observer lives in
        // `HomeKeyboardBridge` (a tiny background child), not on ContentView:
        // while a chat owns the keyboard its hide burst must not re-render
        // home's Liquid Glass controls mid-pop. Only readings taken while home
        // itself owns the keyboard are stored, so a pushed chat's keyboard
        // never perturbs the dock's parameters.
        let reading = homeOwnsKeyboard ? homeKeyboardReading : .inactive
        let homeKeyboardVisible = reading.isVisible
        let homeKeyboardOverlap = reading.overlapHeight
        let scrollBottomInset = homeKeyboardVisible
            ? (homeKeyboardOverlap + HomeDockMetrics.pillHeight + 24)
            : (HomeDockMetrics.pillHeight + concentricEdgeInset + 20)
        // Home keeps the system navigation bar present but empty/transparent so
        // popping back from a chat never toggles the bar between visible and
        // hidden (that toggle shifted the chat toolbar buttons during the
        // interactive swipe-back). The root therefore ignores the container top
        // safe area — which now includes the bar — and insets its own floating
        // top bar by the status bar height.
        let topSafeArea = PsycheDisplayGeometry.topSafeAreaInset
        // Home always lays out against the full screen (it ignores the keyboard
        // edge too) and the dock/bottom fade lift themselves by the measured
        // keyboard overlap. Relying on SwiftUI's keyboard safe area shrinking an
        // `.overlay` GeometryReader did not move the dock on device, so the
        // offset is explicit and driven by `homeKeyboardReading`.
        let keyboardLift = homeKeyboardOverlap > 0
            ? homeKeyboardOverlap + HomeBottomSearchDock.Layout.keyboardClearance
            : 0
        let topFadeHeight = topSafeArea + HomeDockMetrics.topBarInsetHeight
            + PsycheMetrics.Conversation.topFadeExtraHeight
        let bottomFadeHeight = concentricEdgeInset + HomeDockMetrics.pillHeight
            + PsycheMetrics.Conversation.homeBottomFadeExtraHeight

        return HomeBotListScrollBody(
            didInitialLoad: didInitialLoad,
            isSearching: isSearching,
            searchQuery: searchQuery,
            activeHomeFilter: activeHomeFilter,
            roomLastMessagePreviews: roomLastMessagePreviews,
            sessions: sessions,
            topInset: topSafeArea + HomeDockMetrics.topBarInsetHeight + 4,
            bottomInset: scrollBottomInset,
            botIsRunning: { botIsRunning($0) },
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
        .modifier(PsycheTopScrollEdgeHostModifier(
            extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight,
            minimumTopBarHeight: HomeDockMetrics.topBarInsetHeight
        ))
        .modifier(PsycheHomeBottomScrollEdgeHostModifier(
            dockHeight: HomeDockMetrics.pillHeight,
            extraHeight: PsycheMetrics.Conversation.homeBottomFadeExtraHeight,
            isKeyboardVisible: homeKeyboardVisible,
            keyboardOverlapHeight: homeKeyboardOverlap
        ))
        // Deterministic edge fades. The iOS 26 system `.soft` scroll-edge host
        // is kept above, but on home its effect never reliably engages, so the
        // opaque-to-clear canvas gradient always draws underneath the floating
        // top bar and bottom dock.
        .overlay(alignment: .top) {
            PsycheEdgeFadeBar(direction: .top, height: topFadeHeight)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .overlay(alignment: .bottom) {
            PsycheEdgeFadeBar(direction: .bottom, height: bottomFadeHeight)
                .padding(.bottom, keyboardLift)
                .animation(
                    PsycheMotion.resolved(.easeOut(duration: reading.animationDuration), reduceMotion: reduceMotion),
                    value: keyboardLift
                )
        }
        .overlay(alignment: .bottom) {
            HomeBottomSearchDock(
                searchText: $searchText,
                externalFocused: $searchFocused,
                concentricEdgeInset: concentricEdgeInset,
                isKeyboardVisible: homeKeyboardVisible,
                keyboardOverlapHeight: homeKeyboardOverlap,
                keyboardWindowHeight: reading.windowHeight,
                keyboardAnimationDuration: reading.animationDuration,
                activeFilter: activeHomeFilter,
                onSelectFilter: { filter in
                    withAnimation(PsycheMotion.resolved(.spring(response: 0.3, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                        activeHomeFilter = filter
                    }
                },
                onOpenInbox: { openInbox() },
                onScheduleSearch: { scheduleSearch() },
                onDismissSearch: { dismissSearch() }
            )
        }
        .overlay(alignment: .top) {
            homeTopBar
                .padding(.top, topSafeArea)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .background(HomeKeyboardBridge(isActive: homeOwnsKeyboard) { reading in
            if homeKeyboardReading != reading {
                homeKeyboardReading = reading
            }
        })
        .background(HomeNavigationBarPassthrough(isActive: navigationPath.isEmpty))
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        // The dock and bottom fade lift by the measured keyboard overlap (see
        // `HomeBottomSearchDock.bottomInset`), so the keyboard safe area is
        // always ignored here. Keeping the safe area active only while home
        // owned the keyboard never moved the overlay GeometryReader on device.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onChange(of: searchFocused) { focused in
            homeKeyboardLatchRevision &+= 1
            if focused {
                homeKeyboardLatch = true
            } else {
                let revision = homeKeyboardLatchRevision
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, revision == homeKeyboardLatchRevision else { return }
                    homeKeyboardLatch = false
                }
            }
        }
        .onChange(of: navigationPath) { _ in
            // Leaving home for a pushed chat drops any lingering keyboard
            // ownership immediately: the chat's keyboard (or its dismissal)
            // must never lift the home dock.
            homeKeyboardLatchRevision &+= 1
            homeKeyboardLatch = false
        }
        .task(id: botRoomStore.rooms.map { "\($0.id):\($0.updatedAt.timeIntervalSince1970)" }) {
            await refreshRoomLastMessagePreviews()
        }
    }

    // MARK: - Top Bar

    private var homeTopBar: some View {
        PsycheLiquidGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                homeProfileButton
                Spacer(minLength: 0)
                homeNewBotButton
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
    }

    private var homeProfileButton: some View {
        Button {
            searchFocused = false
            dismissNovaKeyboard()
            activeToolSheet = .settings
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .clipShape(Circle())
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu { homeProfileMenu }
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
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .clipShape(Circle())
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        } primaryAction: {
            presentNewBot()
        }
        .buttonStyle(PsychePressableButtonStyle())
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

    @ViewBuilder
    private var homeProfileMenu: some View {
        if #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled {
            Button { activeToolSheet = .syncMigrationDetail } label: {
                PsycheLabel("Sync Status", icon: .cloudSync)
            }
        }
        Button { activeToolSheet = .rootfsManagement } label: {
            PsycheLabel("Rootfs Management", icon: .navStorage)
        }
        Button { activeToolSheet = .browserManagement } label: {
            PsycheLabel("Browser Settings", icon: .navBrowser)
        }
        #if DEBUG
        Button(action: toggleDebugScreenAwake) {
            PsycheLabel("Keep Screen Awake", icon: keepScreenAwake ? .checkCircleFilled : .sun)
        }
        #endif
    }

    private func botTimestamp(_ bot: BotProfile) -> Date {
        if let sid = bot.activeSessionId,
           let session = sessionsByIdCache[sid] ?? sessions.first(where: { $0.id == sid }) {
            return session.updatedAt
        }
        return bot.updatedAt
    }

    @MainActor
    private func refreshRoomLastMessagePreviews() async {
        let rooms = botRoomStore.rooms
        guard !rooms.isEmpty else {
            if !roomLastMessagePreviews.isEmpty { roomLastMessagePreviews = [:] }
            return
        }
        var updated: [String: String] = [:]
        for room in rooms {
            if let latest = await botRoomStore.messages(for: room.id, limit: 1).last {
                let text = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    updated[room.id] = latest.senderName.isEmpty ? text : "\(latest.senderName): \(text)"
                }
            }
        }
        roomLastMessagePreviews = updated
    }

    #if DEBUG
    func toggleDebugScreenAwake() {
        keepScreenAwake.toggle()
        IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "debug menu")
    }
    #endif

    // MARK: - Bot Roster Helpers

    func botIsRunning(_ bot: BotProfile) -> Bool {
        if let sessionId = bot.activeSessionId, sessionIsRunning(sessionId) {
            return true
        }
        return sessions.contains {
            $0.botId == bot.id && !$0.isArchivedBotSegment && sessionIsRunning($0.id)
        }
    }

    func botPreviewText(_ bot: BotProfile) -> String? {
        guard let sessionId = bot.activeSessionId else { return nil }
        let session = sessionsByIdCache[sessionId] ?? sessions.first { $0.id == sessionId }
        guard let preview = session?.lastMessage, !preview.isEmpty else { return nil }
        return preview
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

    let botIsRunning: (BotProfile) -> Bool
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
                isBotRunning: botIsRunning,
                onOpenBot: onOpenBot,
                onEditBot: onEditBot,
                onOpenRoom: onOpenRoom,
                onRoomSettings: onRoomSettings,
                onDeleteRoom: onDeleteRoom,
                onToggleRoomPin: onToggleRoomPin
            )

            ForEach(bots, id: \.id) { bot in
                botRow(bot, highlightQuery: nil)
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
                botRow(bot, highlightQuery: searchQuery)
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

    private func botRow(_ bot: BotProfile, highlightQuery: String?) -> some View {
        HomeBotListRow(
            bot: bot,
            isActive: botIsRunning(bot),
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
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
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
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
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
        static let keyboardClearance: CGFloat = 12
    }

    @Binding var searchText: String
    var externalFocused: FocusState<Bool>.Binding
    let concentricEdgeInset: CGFloat
    let isKeyboardVisible: Bool
    let keyboardOverlapHeight: CGFloat
    let keyboardWindowHeight: CGFloat
    let keyboardAnimationDuration: Double
    let activeFilter: HomeFilterKind?
    let onSelectFilter: (HomeFilterKind?) -> Void
    let onOpenInbox: () -> Void
    let onScheduleSearch: () -> Void
    let onDismissSearch: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEditingSearch = false

    private var isSearchExpanded: Bool {
        externalFocused.wrappedValue || isEditingSearch
    }

    var body: some View {
        GeometryReader { geo in
            let containerBottom = geo.frame(in: .global).maxY
            let inset = bottomInset(containerBottom: containerBottom)
            dockRow(availableWidth: geo.size.width)
                .padding(.bottom, inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(
                    PsycheMotion.resolved(.easeOut(duration: keyboardAnimationDuration), reduceMotion: reduceMotion),
                    value: inset
                )
        }
        // The TextField binds the parent's FocusState directly (no mirror
        // @FocusState here): mirroring a child FocusState into a FocusState
        // binding never updates the parent value or fires its onChange, so the
        // home root never learned the search field was focused and never let
        // the keyboard safe area lift the dock.
        .onChange(of: externalFocused.wrappedValue) { focused in
            if focused {
                isEditingSearch = true
            }
        }
        .onChange(of: isKeyboardVisible) { visible in
            if !visible && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                externalFocused.wrappedValue = false
                isEditingSearch = false
            }
        }
    }

    /// Distance between the dock's bottom edge and its container bottom. The
    /// home root ignores the keyboard edge, so the container bottom stays at
    /// the physical screen bottom and the measured keyboard overlap is the
    /// lift. At rest the dock keeps the concentric edge inset above the screen
    /// bottom.
    private func bottomInset(containerBottom: CGFloat) -> CGFloat {
        if keyboardOverlapHeight > 0 {
            return keyboardOverlapHeight + Layout.keyboardClearance
        }
        if isKeyboardVisible {
            // Keyboard is animating in/out; keep the resting inset until its
            // frame (and therefore the overlap) is known.
            return concentricEdgeInset
        }
        if keyboardWindowHeight > 0 && containerBottom > 0 {
            let distanceToWindowBottom = max(0, keyboardWindowHeight - containerBottom)
            return max(0, concentricEdgeInset - distanceToWindowBottom)
        }
        return concentricEdgeInset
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
                inboxButton
                    .offset(x: isSearchExpanded ? -(sideSize + Layout.gap) : 0)
                    .opacity(isSearchExpanded ? 0 : 1)
                    .allowsHitTesting(!isSearchExpanded)
                    .accessibilityHidden(isSearchExpanded)

                searchCapsule
                    .frame(width: searchWidth, height: HomeDockMetrics.pillHeight)
                    .offset(x: isSearchExpanded ? 0 : sideSize + Layout.gap)

                filterMenu
                    .offset(x: isSearchExpanded ? rowWidth : rowWidth - sideSize)
                    .opacity(isSearchExpanded ? 0 : 1)
                    .allowsHitTesting(!isSearchExpanded)
                    .accessibilityHidden(isSearchExpanded)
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
            Image(systemName: "tray")
                .font(.system(size: 19, weight: .medium))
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
                    Label("All Statuses", systemImage: "checkmark")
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
                        Label(kind.title, systemImage: "checkmark")
                    } else {
                        Text(kind.title)
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 19, weight: .medium))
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
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)
                .onTapGesture {
                    externalFocused.wrappedValue = true
                    isEditingSearch = true
                }

            TextField("Search", text: $searchText, onEditingChanged: { editing in
                if editing {
                    isEditingSearch = true
                } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !externalFocused.wrappedValue {
                    isEditingSearch = false
                }
            })
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(PsycheColors.textPrimary)
            .tint(PsycheColors.textAccent)
            .focused(externalFocused)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .onChange(of: searchText) { _ in onScheduleSearch() }
            .onSubmit {
                externalFocused.wrappedValue = false
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isEditingSearch = false
                }
            }

            if isSearchExpanded || !searchText.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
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
        externalFocused.wrappedValue = false
        isEditingSearch = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }
}

// MARK: - Home Keyboard Bridge

/// Observes the software keyboard off to the side so home's Liquid Glass
/// controls never re-render on keyboard frame bursts (a pushed chat's keyboard
/// includes). Reports a new reading only while home itself owns the keyboard;
/// otherwise it keeps reporting `.inactive` and never mutates home state.
private struct HomeKeyboardBridge: View {
    let isActive: Bool
    let onUpdate: (HomeKeyboardReading) -> Void
    @StateObject private var keyboard = PsycheKeyboardObserver()

    var body: some View {
        let reading = isActive ? keyboard.reading : HomeKeyboardReading.inactive
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: reading) { newValue in
                onUpdate(newValue)
            }
    }
}

// MARK: - Home Navigation Bar Passthrough

/// Keeps Home's transparent, item-less navigation bar from swallowing touches
/// meant for the floating top bar that sits in the same vertical band.
///
/// The bar itself must stay present (not `.toolbar(.hidden)`): hiding it on the
/// stack root while a pushed chat shows it makes iOS 26/27 animate the bar's
/// contents leftward when the chat is swiped back. While Home is the top page
/// this disables interaction on the bar, any wrapper around it, and sibling
/// navigation chrome, restoring the previous values as soon as a chat is
/// pushed, the view leaves the window, or the bar belongs to another
/// controller.
private struct HomeNavigationBarPassthrough: UIViewRepresentable {
    let isActive: Bool

    func makeUIView(context: Context) -> HomeNavigationBarPassthroughView {
        let view = HomeNavigationBarPassthroughView()
        view.setHomeActive(isActive)
        return view
    }

    func updateUIView(_ uiView: HomeNavigationBarPassthroughView, context: Context) {
        uiView.setHomeActive(isActive)
    }
}

final class HomeNavigationBarPassthroughView: UIView {
    private weak var bar: UINavigationBar?
    private var savedInteractions: [(view: UIView, enabled: Bool)] = []
    private var isHomeActive = false

    func setHomeActive(_ active: Bool) {
        guard isHomeActive != active else {
            applyToBar()
            return
        }
        isHomeActive = active
        applyToBar()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyToBar()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            restoreBar()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyToBar()
    }

    private func applyToBar() {
        guard window != nil, let navigation = findNavigationController() else {
            restoreBar()
            return
        }
        let navigationBar = navigation.navigationBar
        if bar !== navigationBar {
            restoreBar()
            bar = navigationBar
        }
        guard isHomeActive, !navigation.isNavigationBarHidden else {
            restoreBar()
            return
        }
        let targets = chromeTargets(navigation: navigation, bar: navigationBar)
        // Drop targets that are no longer chrome (e.g. a rebuilt bar wrapper).
        let stale = savedInteractions.filter { entry in
            !targets.contains { $0 === entry.view }
        }
        for entry in stale where entry.view.isUserInteractionEnabled != entry.enabled {
            entry.view.isUserInteractionEnabled = entry.enabled
        }
        savedInteractions.removeAll { entry in stale.contains { $0.view === entry.view } }
        // On home the navigation bar is intentionally empty and transparent; it
        // exists only so pushed chats keep a stable nav bar during the pop
        // gesture. Its UIKit chrome (the bar, any wrapper container around it,
        // and any sibling chrome view above the page) must not eat touches
        // meant for the floating top bar's settings / new-bot buttons.
        for view in targets {
            if !savedInteractions.contains(where: { $0.view === view }) {
                savedInteractions.append((view: view, enabled: view.isUserInteractionEnabled))
            }
            if view.isUserInteractionEnabled {
                view.isUserInteractionEnabled = false
            }
        }
    }

    private func chromeTargets(navigation: UINavigationController, bar: UINavigationBar) -> [UIView] {
        var targets: [UIView] = [bar]
        var ancestor = bar.superview
        while let view = ancestor, view !== navigation.view, view.isDescendant(of: navigation.view) {
            targets.append(view)
            ancestor = view.superview
        }
        if let pageHost = topLevelSubview(containing: self, in: navigation.view) {
            for sibling in navigation.view.subviews where sibling !== pageHost {
                if !targets.contains(where: { $0 === sibling }) {
                    targets.append(sibling)
                }
            }
        }
        return targets
    }

    private func topLevelSubview(containing view: UIView, in root: UIView) -> UIView? {
        guard view.isDescendant(of: root) else { return nil }
        var current: UIView = view
        while let parent = current.superview, parent !== root {
            current = parent
        }
        return current.superview === root ? current : nil
    }

    private func restoreBar() {
        for entry in savedInteractions where entry.view.isUserInteractionEnabled != entry.enabled {
            entry.view.isUserInteractionEnabled = entry.enabled
        }
        savedInteractions.removeAll()
    }

    private func findNavigationController() -> UINavigationController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let navigation = current as? UINavigationController {
                return navigation
            }
            if let controller = current as? UIViewController,
               let navigation = controller.navigationController {
                return navigation
            }
            responder = current.next
        }
        if let root = window?.rootViewController {
            return findNavigation(containing: self, in: root)
        }
        return nil
    }

    private func findNavigation(containing view: UIView, in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController,
           view.isDescendant(of: navigation.view) {
            return navigation
        }
        for child in controller.children {
            if let found = findNavigation(containing: view, in: child) {
                return found
            }
        }
        if let presented = controller.presentedViewController,
           let found = findNavigation(containing: view, in: presented) {
            return found
        }
        return nil
    }
}
