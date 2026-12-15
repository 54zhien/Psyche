//
//  HomeBotListView.swift
//  Psyche - home screen (Bot roster, Multi-Bot rooms, concentric bottom dock)
//
//  Primary root view inside NavigationStack:
//  - Floating 44pt Liquid Glass top bar (Settings gearshape + expandable Bot / Private / Rooms filter capsules)
//  - Apple iOS 26 .soft top & bottom scroll-edge hosts via PsycheEdgeFade
//  - ScrollView + LazyVStack with Main Bot (Chief) hero card, grouped secondary Bots,
//    Multi-Bot Rooms, collapsible Active Side Threads, and fallback empty state
//  - Instant grouped search across Bots, Rooms, and Threads
//  - Exact 56pt concentric Liquid Glass bottom dock (+ New Bot in Psyche Violet + morphing Search capsule)
//

import SwiftUI

private enum HomeDockMetrics {
    static let pillHeight: CGFloat = 56
    static let topBarControlSize: CGFloat = 44
    static let topBarInsetHeight: CGFloat = 56
    static let psycheViolet = Color(red: 0.45, green: 0.34, blue: 0.96)
}

extension ContentView {
    @MainActor
    private var concentricEdgeInset: CGFloat {
        PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: HomeDockMetrics.pillHeight)
    }

    private var activeSideThreadsPreview: [(bot: BotProfile, session: ChatSession)] {
        activeBotSideThreads
            .sorted { lhs, rhs in
                let lRun = sessionIsRunning(lhs.session.id)
                let rRun = sessionIsRunning(rhs.session.id)
                if lRun != rRun { return lRun }
                return lhs.session.updatedAt > rhs.session.updatedAt
            }
            .prefix(5)
            .map { $0 }
    }

    var homeBotListRoot: some View {
        let _ = noteRunningSessionIds(sidebarActivityTracker.resolvedBusySessionIds)
        let scrollBottomInset = novaKeyboard.isVisible
            ? (novaKeyboard.overlapHeight + HomeDockMetrics.pillHeight + 24)
            : (HomeDockMetrics.pillHeight + concentricEdgeInset + 20)

        return ZStack(alignment: .bottom) {
            HomeBotListScrollBody(
                didInitialLoad: didInitialLoad,
                isSearching: isSearching,
                searchQuery: searchQuery,
                searchMatchedIds: searchMatchedIds,
                activeHomeFilter: activeHomeFilter,
                activeSideThreadsPreview: activeSideThreadsPreview,
                totalActiveSideThreadCount: activeBotSideThreads.count,
                searchMatchSnippets: searchMatchSnippets,
                roomLastMessagePreviews: roomLastMessagePreviews,
                remoteDeviceSessions: remoteDeviceSessions,
                sessions: sessions,
                sideThreadsExpanded: $sideThreadsExpanded,
                topInset: HomeDockMetrics.topBarInsetHeight + 4,
                bottomInset: scrollBottomInset,
                botIsRunning: { botIsRunning($0) },
                botPreviewText: { botPreviewText($0) },
                botTimestamp: { botTimestamp($0) },
                botSideThreadCount: { botSideThreadCount($0) },
                sessionIsRunning: { sessionIsRunning($0) },
                isSessionHighlighted: { isSessionHighlighted($0) },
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
                onNewSideThread: { startNewBotSideThread($0) },
                onShowThreads: { segmentsSheetBot = $0 },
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
                onDeleteRoom: { room in
                    Task { @MainActor in
                        await botRoomStore.deleteRoom(id: room.id)
                    }
                },
                onOpenThread: { sid in
                    switchToSession(sid, animated: true)
                },
                onArchiveThread: { session, bot in
                    Task { @MainActor in
                        if await botStore.archiveThread(sessionId: session.id, botId: bot.id) {
                            refreshSessionList()
                        }
                    }
                },
                onOpenRemoteSession: { route in
                    switchToSession(route)
                },
                onForkRemoteSession: { sessionId, deviceId in
                    Task { @MainActor in
                        if let forked = await SessionForkManager.shared.forkSession(
                            remoteSessionId: sessionId, remoteDeviceId: deviceId
                        ) {
                            refreshSessionList()
                            switchToSession(forked.id)
                        }
                    }
                }
            )
            .modifier(PsycheTopScrollEdgeHostModifier(
                extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight,
                minimumTopBarHeight: HomeDockMetrics.topBarInsetHeight
            ))
            .modifier(PsycheHomeBottomScrollEdgeHostModifier(
                dockHeight: HomeDockMetrics.pillHeight,
                extraHeight: PsycheMetrics.Conversation.homeBottomFadeExtraHeight,
                isKeyboardVisible: novaKeyboard.isVisible,
                keyboardOverlapHeight: novaKeyboard.overlapHeight
            ))

            HomeBottomSearchDock(
                searchText: $searchText,
                externalFocused: $searchFocused,
                concentricEdgeInset: concentricEdgeInset,
                isKeyboardVisible: novaKeyboard.isVisible,
                keyboardOverlapHeight: novaKeyboard.overlapHeight,
                keyboardTopY: novaKeyboard.keyboardTopY,
                keyboardWindowHeight: novaKeyboard.windowHeight,
                keyboardAnimationDuration: novaKeyboard.animationDuration,
                onNewBot: {
                    searchFocused = false
                    dismissNovaKeyboard()
                    editingBot = nil
                    newBotInitiallyPrivate = false
                    showBotEditor = true
                },
                onScheduleSearch: { scheduleSearch() },
                onDismissSearch: { dismissSearch() }
            )
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .top) {
            homeTopBar
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: searchFocused) { focused in
            if focused, isFilterBarExpanded {
                withAnimation(PsycheMotion.resolved(.spring(response: 0.32, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                    isFilterBarExpanded = false
                }
            }
        }
        .task(id: botRoomStore.rooms.map { "\($0.id):\($0.updatedAt.timeIntervalSince1970)" }) {
            await refreshRoomLastMessagePreviews()
        }
    }

    // MARK: - Top Bar

    private var homeTopBar: some View {
        PsycheLiquidGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                if !isFilterBarExpanded {
                    homeProfileButton
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .move(edge: .leading).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)
                                )
                        )

                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        ForEach(HomeFilterKind.allCases) { kind in
                            homeFilterCapsule(kind)
                        }
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity)
                            )
                    )
                }

                homeFilterToggleButton
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .animation(
            PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion),
            value: isFilterBarExpanded
        )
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

    private func homeFilterCapsule(_ kind: HomeFilterKind) -> some View {
        let isSelected = activeHomeFilter == kind
        return Button {
            withAnimation(PsycheMotion.resolved(.spring(response: 0.3, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                activeHomeFilter = isSelected ? nil : kind
            }
        } label: {
            Text(kind.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isSelected ? .white : PsycheColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 15)
                .frame(height: HomeDockMetrics.topBarControlSize)
                .modifier(PsycheFloatingGlassSurface(
                    shape: Capsule(),
                    tint: isSelected ? HomeDockMetrics.psycheViolet : nil,
                    interactive: true
                ))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var homeFilterToggleButton: some View {
        let isActiveCollapsed = !isFilterBarExpanded && activeHomeFilter != nil
        return Button {
            withAnimation(PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion)) {
                isFilterBarExpanded.toggle()
            }
        } label: {
            Image(systemName: isFilterBarExpanded ? "xmark" : "line.3.horizontal.decrease")
                .font(.system(size: isFilterBarExpanded ? 18 : 19, weight: .medium))
                .foregroundStyle(isActiveCollapsed ? .white : PsycheColors.iconPrimary)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .modifier(PsycheFloatingGlassSurface(
                    shape: Circle(),
                    tint: isActiveCollapsed ? HomeDockMetrics.psycheViolet : nil,
                    interactive: true
                ))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(isFilterBarExpanded ? "Close" : "Filter"))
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

    // MARK: - Bot Roster & Side Thread Helpers

    func botIsRunning(_ bot: BotProfile) -> Bool {
        if let sessionId = bot.activeSessionId, sessionIsRunning(sessionId) {
            return true
        }
        return sessions.contains {
            $0.botId == bot.id && !$0.isArchivedBotSegment && sessionIsRunning($0.id)
        }
    }

    var activeBotSideThreads: [(bot: BotProfile, session: ChatSession)] {
        botStore.bots.flatMap { bot in
            botOpenSideThreads(bot).map { (bot: bot, session: $0) }
        }
    }

    func botOpenSideThreads(_ bot: BotProfile) -> [ChatSession] {
        let openSessions = sessions.filter {
            $0.botId == bot.id
                && !$0.isArchivedBotSegment
                && $0.source != "scheduled"
                && $0.source != "room"
        }
        let mainId = botStore.resolvedMainThreadId(for: bot.id, segments: openSessions) ?? bot.activeSessionId
        return openSessions.filter { $0.id != mainId }
    }

    func botSideThreadCount(_ bot: BotProfile) -> Int {
        botOpenSideThreads(bot).count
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

    /// Open a new parallel side thread under `bot` without archiving Main.
    func startNewBotSideThread(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.createSideThread(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
        }
    }
}

// MARK: - ScrollView Body

private struct HomeBotListScrollBody: View {
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let didInitialLoad: Bool
    let isSearching: Bool
    let searchQuery: String
    let searchMatchedIds: Set<String>?
    let activeHomeFilter: HomeFilterKind?
    let activeSideThreadsPreview: [(bot: BotProfile, session: ChatSession)]
    let totalActiveSideThreadCount: Int
    let searchMatchSnippets: [String: String]
    let roomLastMessagePreviews: [String: String]
    let remoteDeviceSessions: [(device: SyncDevice, sessions: [ChatSession])]
    let sessions: [ChatSession]
    @Binding var sideThreadsExpanded: Bool
    let topInset: CGFloat
    let bottomInset: CGFloat

    let botIsRunning: (BotProfile) -> Bool
    let botPreviewText: (BotProfile) -> String?
    let botTimestamp: (BotProfile) -> Date
    let botSideThreadCount: (BotProfile) -> Int
    let sessionIsRunning: (String) -> Bool
    let isSessionHighlighted: (String) -> Bool

    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onNewBot: (Bool) -> Void
    let onNewSideThread: (BotProfile) -> Void
    let onShowThreads: (BotProfile) -> Void
    let onTogglePin: (BotProfile) -> Void
    let onDeleteBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onNewRoom: () -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onOpenThread: (String) -> Void
    let onArchiveThread: (ChatSession, BotProfile) -> Void
    let onOpenRemoteSession: (String) -> Void
    let onForkRemoteSession: (String, String) -> Void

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

    private var privateBots: [BotProfile] {
        sortedBots(botStore.bots.filter(\.isPrivate))
    }

    private var matchingSearchBots: [BotProfile] {
        let terms = SearchKeywords.terms(searchQuery)
        guard !terms.isEmpty else { return [] }
        return botStore.bots.filter { bot in
            SearchKeywords.firstHit(in: bot.name, terms: terms) != nil
                || SearchKeywords.firstHit(in: bot.roleSummary, terms: terms) != nil
        }
    }

    private var matchingSearchRooms: [BotRoom] {
        let terms = SearchKeywords.terms(searchQuery)
        guard !terms.isEmpty else { return [] }
        return botRoomStore.rooms.filter { room in
            SearchKeywords.firstHit(in: room.name, terms: terms) != nil
                || SearchKeywords.firstHit(in: room.topic, terms: terms) != nil
        }
    }

    private var matchingSearchThreads: [ChatSession] {
        guard let matchedIds = searchMatchedIds else { return [] }
        return sessions.filter {
            $0.botId != nil && !$0.isArchivedBotSegment && matchedIds.contains($0.id)
        }
    }

    private var matchingRemoteDevices: [(device: SyncDevice, sessions: [ChatSession])] {
        let terms = isSearching ? SearchKeywords.terms(searchQuery) : []
        return remoteDeviceSessions.compactMap { entry in
            let matching = entry.sessions.filter { session in
                guard !terms.isEmpty else { return true }
                return SearchKeywords.firstHit(in: session.title ?? "", terms: terms) != nil
                    || SearchKeywords.firstHit(in: session.lastMessage ?? "", terms: terms) != nil
            }
            return matching.isEmpty ? nil : (entry.device, matching)
        }
    }

    private var hasAnyMatches: Bool {
        !matchingSearchBots.isEmpty
            || !matchingSearchRooms.isEmpty
            || !matchingSearchThreads.isEmpty
            || !matchingRemoteDevices.isEmpty
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let persistenceError = botStore.lastPersistenceError {
                    persistenceWarningBanner(persistenceError)
                }

                if !isSearching {
                    switch activeHomeFilter {
                    case nil:
                        if mainBotProfile == nil && secondaryBots.isEmpty && botRoomStore.rooms.isEmpty {
                            homeEmptyCard(
                                icon: .bot,
                                title: "No Bots Yet",
                                subtitle: "Create specialized Bots for coding, research, or private workflows.",
                                buttonTitle: "Create a Bot"
                            ) {
                                onNewBot(false)
                            }
                        } else {
                            mainBotSection
                            secondaryBotsSection(bots: secondaryBots)

                            if !botRoomStore.rooms.isEmpty {
                                roomsSection
                            }

                            activeSideThreadsSection

                            if !remoteDeviceSessions.isEmpty {
                                remoteSessionsSection
                            }
                        }

                    case .bots:
                        mainBotSection
                        secondaryBotsSection(bots: secondaryBots.filter { !$0.isPrivate })

                    case .privateBots:
                        privateBotsSection

                    case .rooms:
                        roomsSection
                    }
                } else {
                    searchResultsSections
                    if !remoteDeviceSessions.isEmpty {
                        remoteSessionsSection
                    }
                }
            }
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if didInitialLoad, isSearching, !hasAnyMatches, searchMatchedIds != nil {
                Text("No matching bots, rooms, or threads")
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

    // MARK: - Sections

    @ViewBuilder
    private var mainBotSection: some View {
        if let mainBot = mainBotProfile {
            HomeMainBotHeroCard(
                bot: mainBot,
                isActive: botIsRunning(mainBot),
                previewText: botPreviewText(mainBot),
                timestamp: botTimestamp(mainBot),
                sideThreadCount: botSideThreadCount(mainBot),
                onOpen: { onOpenBot(mainBot) },
                onEdit: { onEditBot(mainBot) },
                onNewSideThread: { onNewSideThread(mainBot) },
                onShowThreads: { onShowThreads(mainBot) }
            )
        }
    }

    @ViewBuilder
    private func secondaryBotsSection(bots: [BotProfile]) -> some View {
        if !bots.isEmpty {
            homeSectionHeader("Bots")
            botGroupedCard(bots, highlightQuery: nil)
        } else if activeHomeFilter == .bots && mainBotProfile == nil {
            homeEmptyCard(
                icon: .bot,
                title: "No Additional Bots Yet",
                subtitle: "Create specialized Bots for coding, research, or private workflows.",
                buttonTitle: "Create a Bot"
            ) {
                onNewBot(false)
            }
        }
    }

    @ViewBuilder
    private var privateBotsSection: some View {
        if !privateBots.isEmpty {
            homeSectionHeader("Private")
            botGroupedCard(privateBots, highlightQuery: nil)
        } else {
            homeEmptyCard(
                icon: .lockFilled,
                title: "No Private Bots Yet",
                subtitle: "Private Bots keep isolated memory and files, never shared with other Bots or rooms.",
                buttonTitle: "Create a Private Bot"
            ) {
                onNewBot(true)
            }
        }
    }

    private func botGroupedCard(_ bots: [BotProfile], highlightQuery: String?) -> some View {
        HomeGroupedCard {
            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                if index > 0 {
                    HomeCardDivider(leadingInset: 68)
                }
                HomeBotListRow(
                    bot: bot,
                    isActive: botIsRunning(bot),
                    previewText: botPreviewText(bot),
                    timestamp: botTimestamp(bot),
                    sideThreadCount: botSideThreadCount(bot),
                    highlightQuery: highlightQuery,
                    onOpen: { onOpenBot(bot) },
                    onEdit: { onEditBot(bot) },
                    onNewSideThread: { onNewSideThread(bot) },
                    onShowThreads: { onShowThreads(bot) },
                    onTogglePin: { onTogglePin(bot) },
                    onDelete: { onDeleteBot(bot) }
                )
            }
        }
    }

    @ViewBuilder
    private var roomsSection: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Text("Rooms")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .modifier(DrawerSectionLabelBadge())

            Spacer(minLength: 0)

            Button(action: onNewRoom) {
                HStack(spacing: 4) {
                    PsycheIconView(.plus, size: 11)
                    Text("New Room")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(HomeDockMetrics.psycheViolet)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.12)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, 4)
        .accessibilityAddTraits(.isHeader)

        let rooms = botRoomStore.rooms
        if rooms.isEmpty {
            if activeHomeFilter == .rooms {
                homeEmptyCard(
                    icon: .chatBubbles,
                    title: "No Rooms Yet",
                    subtitle: "Bring multiple Bots together in a shared conversation room.",
                    buttonTitle: "Create a Multi-Bot Room"
                ) {
                    onNewRoom()
                }
            }
        } else {
            roomGroupedCard(rooms, highlightQuery: nil)
        }
    }

    private func roomGroupedCard(_ rooms: [BotRoom], highlightQuery: String?) -> some View {
        HomeGroupedCard {
            ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                if index > 0 {
                    HomeCardDivider(leadingInset: 68)
                }
                let members = room.memberBotIds.compactMap { botStore.bot(id: $0) }
                HomeRoomListRow(
                    room: room,
                    memberBots: members,
                    lastPreview: roomLastMessagePreviews[room.id],
                    highlightQuery: highlightQuery,
                    onOpen: { onOpenRoom(room.id) },
                    onDelete: { onDeleteRoom(room) }
                )
            }
        }
    }

    @ViewBuilder
    private var activeSideThreadsSection: some View {
        if !activeSideThreadsPreview.isEmpty {
            Button {
                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                    sideThreadsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    PsycheIconView(.chatBubbles, size: 11)
                    Text("Active Side Threads")
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: "\(totalActiveSideThreadCount)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PsycheColors.textTertiary)
                    Spacer(minLength: 0)
                    PsycheIconView(sideThreadsExpanded ? .chevronDown : .chevronRight, size: 11)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
                .padding(.top, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)

            if sideThreadsExpanded {
                HomeGroupedCard {
                    ForEach(Array(activeSideThreadsPreview.enumerated()), id: \.element.session.id) { index, item in
                        if index > 0 {
                            HomeCardDivider(leadingInset: 54)
                        }
                        HomeActiveSideThreadRow(
                            bot: item.bot,
                            session: item.session,
                            isRunning: sessionIsRunning(item.session.id),
                            onOpen: { onOpenThread(item.session.id) },
                            onShowAllThreads: { onShowThreads(item.bot) }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        if !matchingSearchBots.isEmpty {
            homeSectionHeader("Bots")
            botGroupedCard(matchingSearchBots, highlightQuery: searchQuery)
        }

        if !matchingSearchRooms.isEmpty {
            homeSectionHeader("Rooms")
            roomGroupedCard(matchingSearchRooms, highlightQuery: searchQuery)
        }

        if !matchingSearchThreads.isEmpty {
            homeSectionHeader("Threads & Messages")
            HomeGroupedCard {
                ForEach(Array(matchingSearchThreads.enumerated()), id: \.element.id) { index, thread in
                    if index > 0 {
                        HomeCardDivider(leadingInset: 54)
                    }
                    let ownerBot = thread.botId.flatMap { botStore.bot(id: $0) }
                    let mainId = ownerBot.flatMap { bot in
                        botStore.resolvedMainThreadId(
                            for: bot.id,
                            segments: sessions.filter { $0.botId == bot.id }
                        ) ?? bot.activeSessionId
                    }
                    HomeSearchThreadRow(
                        bot: ownerBot,
                        session: thread,
                        isMainThread: thread.id == mainId,
                        isActive: sessionIsRunning(thread.id),
                        highlightQuery: searchQuery,
                        matchSnippet: searchMatchSnippets[thread.id],
                        onOpen: { onOpenThread(thread.id) },
                        onShowAllThreads: ownerBot.map { owner in { onShowThreads(owner) } },
                        onArchive: (thread.id != mainId && ownerBot != nil)
                            ? { onArchiveThread(thread, ownerBot!) }
                            : nil
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var remoteSessionsSection: some View {
        ForEach(matchingRemoteDevices, id: \.device.id) { entry in
            PsycheLabel(entry.device.deviceName, icon: .phone, iconSize: 13)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .modifier(DrawerSectionLabelBadge())
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

            HomeGroupedCard {
                ForEach(Array(entry.sessions.enumerated()), id: \.element.id) { index, session in
                    if index > 0 {
                        HomeCardDivider(leadingInset: 54)
                    }
                    let route = "remote:\(entry.device.id):\(session.id)"
                    let highlighted = isSessionHighlighted(route)
                    Button {
                        onOpenRemoteSession(route)
                    } label: {
                        RemoteSessionRow(
                            session: session,
                            isHighlighted: highlighted,
                            isFrameless: true
                        )
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .accessibilityAddTraits(highlighted ? .isSelected : [])
                    .contextMenu {
                        Button {
                            onForkRemoteSession(session.id, entry.device.id)
                        } label: {
                            PsycheLabel("Fork Session", icon: .routeSplit)
                        }
                    }
                }
            }
        }
    }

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
            .foregroundStyle(HomeDockMetrics.psycheViolet)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.12)))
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
    }

    private func homeSectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(PsycheColors.textSecondary)
            .modifier(DrawerSectionLabelBadge())
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func homeEmptyCard(
        icon: PsycheIcon,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        buttonTitle: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(icon, size: 28)
                .foregroundStyle(HomeDockMetrics.psycheViolet)
            Text(title)
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
            Text(subtitle)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
            Button(action: action) {
                Text(buttonTitle)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(HomeDockMetrics.psycheViolet, in: Capsule())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .padding(.top, 4)
        }
        .padding(PsycheSpacing.xl)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
                .fill(PsycheSettingsHairline.cardFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
                .strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, PsycheSpacing.sm)
    }
}

// MARK: - Concentric Bottom Search Dock

private struct HomeBottomSearchDock: View {
    @Binding var searchText: String
    var externalFocused: FocusState<Bool>.Binding
    let concentricEdgeInset: CGFloat
    let isKeyboardVisible: Bool
    let keyboardOverlapHeight: CGFloat
    let keyboardTopY: CGFloat?
    let keyboardWindowHeight: CGFloat
    let keyboardAnimationDuration: Double
    let onNewBot: () -> Void
    let onScheduleSearch: () -> Void
    let onDismissSearch: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var localFocused: Bool
    @State private var isEditingSearch = false
    @State private var containerBottomGlobalY: CGFloat = 0

    private var isSearchExpanded: Bool {
        localFocused || isEditingSearch
    }

    private var bottomDockPadding: CGFloat {
        if isKeyboardVisible || keyboardOverlapHeight > 0 {
            if let kbTop = keyboardTopY, containerBottomGlobalY > 0 {
                // Exact remaining overlap between this dock's bottom edge and live keyboard top.
                // Works identically whether an ancestor shrank for the keyboard (overlap == 0 -> 12pt)
                // or extended to the physical screen edge (overlap == kbHeight -> kbHeight + 12pt).
                return max(0, containerBottomGlobalY - kbTop) + 12
            }
            return keyboardOverlapHeight + 12
        }
        if keyboardWindowHeight > 0 && containerBottomGlobalY > 0 {
            let distFromPhysicalBottom = max(0, keyboardWindowHeight - containerBottomGlobalY)
            return max(0, concentricEdgeInset - distFromPhysicalBottom)
        }
        return concentricEdgeInset
    }

    var body: some View {
        PsycheLiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !isSearchExpanded {
                    Button(action: onNewBot) {
                        HStack(spacing: 10) {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .semibold))
                                .accessibilityHidden(true)
                            Text("New Bot")
                                .font(.system(size: 19, weight: .semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .frame(height: HomeDockMetrics.pillHeight)
                        .modifier(HomeNewBotGlassCapsule())
                    }
                    .layoutPriority(1)
                    .buttonStyle(PsychePressableButtonStyle())
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .leading).combined(with: .opacity)
                    )
                }

                HStack(spacing: PsycheSpacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .accessibilityHidden(true)
                        .onTapGesture {
                            localFocused = true
                            isEditingSearch = true
                        }

                    TextField("Search", text: $searchText, onEditingChanged: { editing in
                        if editing {
                            isEditingSearch = true
                        } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !localFocused {
                            isEditingSearch = false
                        }
                    })
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .tint(HomeDockMetrics.psycheViolet)
                    .focused($localFocused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onChange(of: searchText) { _ in onScheduleSearch() }
                    .onSubmit {
                        localFocused = false
                        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            isEditingSearch = false
                        }
                    }

                    if isSearchExpanded || !searchText.isEmpty {
                        Button {
                            onDismissSearch()
                            localFocused = false
                            isEditingSearch = false
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil
                            )
                        } label: {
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
                .frame(maxWidth: .infinity)
                .frame(height: HomeDockMetrics.pillHeight)
                .modifier(HomeDockGlassCapsule())
            }
        }
        .padding(.horizontal, concentricEdgeInset)
        .padding(.top, 6)
        .padding(.bottom, bottomDockPadding)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let maxY = geo.frame(in: .global).maxY
                        if abs(containerBottomGlobalY - maxY) > 0.5 {
                            containerBottomGlobalY = maxY
                        }
                    }
                    .onChange(of: geo.frame(in: .global).maxY) { maxY in
                        if abs(containerBottomGlobalY - maxY) > 0.5 {
                            containerBottomGlobalY = maxY
                        }
                    }
            }
            .allowsHitTesting(false)
        }
        .animation(
            PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion),
            value: isSearchExpanded
        )
        .animation(
            PsycheMotion.resolved(.easeOut(duration: keyboardAnimationDuration), reduceMotion: reduceMotion),
            value: keyboardOverlapHeight
        )
        .animation(
            PsycheMotion.resolved(.easeOut(duration: keyboardAnimationDuration), reduceMotion: reduceMotion),
            value: isKeyboardVisible
        )
        .onChange(of: localFocused) { focused in
            if externalFocused.wrappedValue != focused {
                externalFocused.wrappedValue = focused
            }
            if focused {
                isEditingSearch = true
            }
        }
        .onChange(of: externalFocused.wrappedValue) { focused in
            if localFocused != focused {
                localFocused = focused
            }
            if focused {
                isEditingSearch = true
            }
        }
        .onChange(of: isKeyboardVisible) { visible in
            if !visible && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                localFocused = false
                isEditingSearch = false
            }
        }
    }
}

// MARK: - Grouped Card Surface & Dividers

private struct HomeGroupedCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(spacing: 0) {
            content()
        }
        .background(shape.fill(PsycheSettingsHairline.cardFill))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
    }
}

private struct HomeCardDivider: View {
    var leadingInset: CGFloat = 68

    var body: some View {
        Rectangle()
            .fill(PsycheSettingsHairline.dividerColor)
            .frame(height: PsycheSpacing.px)
            .padding(.leading, leadingInset)
            .padding(.trailing, 14)
    }
}

// MARK: - Main Bot Hero Card

private struct HomeMainBotHeroCard: View {
    let bot: BotProfile
    let isActive: Bool
    let previewText: String?
    let timestamp: Date
    let sideThreadCount: Int
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onNewSideThread: () -> Void
    let onShowThreads: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    private var subtitleText: String {
        if let previewText, !previewText.isEmpty { return previewText }
        let role = bot.roleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return role.isEmpty ? AppLocalized("Tap to chat") : role
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        HStack(spacing: PsycheSpacing.md) {
            Button(action: onOpen) {
                HStack(spacing: PsycheSpacing.md) {
                    heroAvatar

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: bot.name)
                                .font(.system(size: fontSettings.scaledApp(16.5), weight: .semibold))
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)

                            Text("Chief")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(HomeDockMetrics.psycheViolet)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.14)))
                                .fixedSize()
                        }

                        Text(verbatim: subtitleText)
                            .font(.system(size: fontSettings.scaledApp(13.5)))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .trailing, spacing: 5) {
                Text(verbatim: SessionRow.relativeDateImpl(timestamp))
                    .font(.system(size: fontSettings.scaledApp(11.5)))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)

                if sideThreadCount > 0 {
                    Button(action: onShowThreads) {
                        HStack(spacing: 3) {
                            PsycheIconView(.chatBubbles, size: 10)
                            Text(verbatim: "\(sideThreadCount)")
                                .font(.system(size: fontSettings.scaledApp(11), weight: .semibold))
                        }
                        .foregroundStyle(HomeDockMetrics.psycheViolet)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.12)))
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Side Threads (\(sideThreadCount))"))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            shape.fill(PsycheSettingsHairline.cardFill)
                .shadow(color: HomeDockMetrics.psycheViolet.opacity(0.08), radius: 12, y: 4)
        }
        .overlay {
            shape.strokeBorder(HomeDockMetrics.psycheViolet.opacity(0.24), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .contextMenu {
            Button(action: onEdit) {
                PsycheLabel("Edit Bot", icon: .pencil)
            }
            Button(action: onNewSideThread) {
                PsycheLabel("New Side Thread", icon: .chatAdd)
            }
            Button(action: onShowThreads) {
                PsycheLabel("Side Threads", icon: .chatBubbles)
            }
        }
    }

    private var heroAvatar: some View {
        SoulIconView(icon: bot.displayIcon, size: 34)
            .frame(width: 44, height: 44)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(HomeDockMetrics.psycheViolet.opacity(0.10))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isActive ? PsycheColors.connectionReady : HomeDockMetrics.psycheViolet.opacity(0.22),
                        lineWidth: isActive ? 1.5 : PsycheSpacing.px
                    )
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if isActive {
                    HomeBotRunningDot()
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Secondary Bot Row

private struct HomeBotListRow: View {
    let bot: BotProfile
    let isActive: Bool
    let previewText: String?
    let timestamp: Date
    let sideThreadCount: Int
    var highlightQuery: String? = nil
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
        HStack(spacing: PsycheSpacing.sm) {
            Button(action: onOpen) {
                HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
                    avatarView

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            highlightedTitle
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)

                            if bot.isMain {
                                Text("Chief")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(HomeDockMetrics.psycheViolet)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.14)))
                                    .fixedSize()
                            }
                            if bot.isPrivate {
                                PsycheIconView(.lockFilled, size: 10)
                                    .foregroundStyle(PsycheColors.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            if bot.isPinned {
                                PsycheIconView(.pinFilled, size: 10)
                                    .foregroundStyle(PsycheColors.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            if !bot.executionTarget.isLocal {
                                PsycheIconView(.monitor, size: 11)
                                    .foregroundStyle(PsycheColors.textTertiary)
                                    .accessibilityHidden(true)
                            }
                        }

                        highlightedSubtitle
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Text(verbatim: SessionRow.relativeDateImpl(timestamp))
                    .font(.system(size: fontSettings.scaledApp(11.5)))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)

                if sideThreadCount > 0 {
                    Button(action: onShowThreads) {
                        HStack(spacing: 3) {
                            PsycheIconView(.chatBubbles, size: 10)
                            Text(verbatim: "\(sideThreadCount)")
                                .font(.system(size: fontSettings.scaledApp(11), weight: .semibold))
                        }
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(PsycheColors.bgTertiary))
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Side Threads (\(sideThreadCount))"))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onEdit) {
                PsycheLabel("Edit Bot", icon: .pencil)
            }
            Button(action: onNewSideThread) {
                PsycheLabel("New Side Thread", icon: .chatAdd)
            }
            Button(action: onShowThreads) {
                PsycheLabel("Side Threads", icon: .chatBubbles)
            }
            Button(action: onTogglePin) {
                PsycheLabel(LocalizedStringKey(bot.isPinned ? "Unpin" : "Pin"), icon: bot.isPinned ? .pinOff : .pin)
            }
            if !bot.isMain && bot.id != BotProfile.defaultMainId {
                Divider()
                Button(role: .destructive, action: onDelete) {
                    PsycheLabel("Delete Bot", icon: .trash)
                }
            }
        }
    }

    private var avatarView: some View {
        SoulIconView(icon: bot.displayIcon, size: 30)
            .frame(width: 42, height: 42)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(PsycheColors.bgListIcon)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if isActive {
                    HomeBotRunningDot()
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var highlightedTitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(15.5), weight: .semibold)
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: bot.name, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: bot.name, query: query, baseColor: PsycheColors.textPrimary))
                .font(font)
        } else {
            Text(verbatim: bot.name)
                .font(font)
                .foregroundStyle(PsycheColors.textPrimary)
        }
    }

    @ViewBuilder
    private var highlightedSubtitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(13))
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: subtitleText, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: subtitleText, query: query, baseColor: PsycheColors.textSecondary))
                .font(font)
        } else {
            Text(verbatim: subtitleText)
                .font(font)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

// MARK: - Room Row

private struct HomeRoomListRow: View {
    let room: BotRoom
    let memberBots: [BotProfile]
    let lastPreview: String?
    var highlightQuery: String? = nil
    let onOpen: () -> Void
    let onDelete: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    private var subtitleText: String {
        if let lastPreview, !lastPreview.isEmpty { return lastPreview }
        let topic = room.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty { return topic }
        return AppLocalized("Tap to open room")
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
                stackedAvatars

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        highlightedTitle
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)

                        Text("\(room.memberBotIds.count) bots")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(PsycheColors.bgTertiary))
                            .fixedSize()
                    }

                    highlightedSubtitle
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: SessionRow.relativeDateImpl(room.updatedAt))
                    .font(.system(size: fontSettings.scaledApp(11.5)))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                PsycheLabel("Delete Room", icon: .trash)
            }
        }
    }

    private var stackedAvatars: some View {
        let avatars = Array(memberBots.prefix(3))
        return ZStack(alignment: .leading) {
            if avatars.isEmpty {
                SoulIconView(icon: room.icon.isEmpty ? "💬" : room.icon, size: 24)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(PsycheColors.bgListIcon)
                    )
            } else {
                ForEach(Array(avatars.enumerated()), id: \.element.id) { idx, bot in
                    SoulIconView(icon: bot.displayIcon, size: 20)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(PsycheColors.bgElevatedPrimary))
                        .clipShape(Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(PsycheColors.bgCanvas, lineWidth: 1.5)
                                .allowsHitTesting(false)
                        }
                        .offset(x: CGFloat(idx) * 11, y: idx == 1 ? -4 : (idx == 2 ? 4 : 0))
                }
            }
        }
        .frame(width: avatars.count > 1 ? 48 : 40, height: 40, alignment: .leading)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var highlightedTitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(15.5), weight: .semibold)
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: room.name, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: room.name, query: query, baseColor: PsycheColors.textPrimary))
                .font(font)
        } else {
            Text(verbatim: room.name)
                .font(font)
                .foregroundStyle(PsycheColors.textPrimary)
        }
    }

    @ViewBuilder
    private var highlightedSubtitle: some View {
        let font = Font.system(size: fontSettings.scaledApp(13))
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: subtitleText, terms: SearchKeywords.terms(query)) != nil {
            Text(SessionRow.highlightedAttributedString(text: subtitleText, query: query, baseColor: PsycheColors.textSecondary))
                .font(font)
        } else {
            Text(verbatim: subtitleText)
                .font(font)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

// MARK: - Active Side Thread & Search Thread Rows

private struct HomeActiveSideThreadRow: View {
    let bot: BotProfile
    let session: ChatSession
    let isRunning: Bool
    let onOpen: () -> Void
    let onShowAllThreads: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    private var threadTitle: String {
        let trimmed = session.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if session.effectiveSegmentIndex > 1 {
            return AppLocalized("Side Thread · Part \(session.effectiveSegmentIndex)")
        }
        return AppLocalized("Side Thread")
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
                SoulIconView(icon: bot.displayIcon, size: 18)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PsycheColors.bgListIcon))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(bot.name) · \(threadTitle)")
                        .font(.system(size: fontSettings.scaledApp(14), weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let last = session.lastMessage, !last.isEmpty {
                        Text(verbatim: last)
                            .font(.system(size: fontSettings.scaledApp(12.5)))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isRunning {
                    ProgressView()
                        .controlSize(.small)
                        .tint(PsycheColors.connectionReady)
                }

                Text(verbatim: SessionRow.relativeDateImpl(session.updatedAt))
                    .font(.system(size: fontSettings.scaledApp(11.5)))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu {
            Button(action: onOpen) {
                PsycheLabel("Open", icon: .arrowUpForwardApp)
            }
            Button(action: onShowAllThreads) {
                PsycheLabel("Side Threads", icon: .chatBubbles)
            }
        }
    }
}

private struct HomeSearchThreadRow: View {
    let bot: BotProfile?
    let session: ChatSession
    let isMainThread: Bool
    let isActive: Bool
    let highlightQuery: String?
    let matchSnippet: String?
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
                        HomeBotRunningDot()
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
                                .foregroundStyle(HomeDockMetrics.psycheViolet)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(HomeDockMetrics.psycheViolet.opacity(0.12)))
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
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu {
            Button(action: onOpen) {
                PsycheLabel("Open", icon: .arrowUpForwardApp)
            }
            if let onShowAllThreads {
                Button(action: onShowAllThreads) {
                    PsycheLabel("Side Threads", icon: .chatBubbles)
                }
            }
            if let onArchive {
                Divider()
                Button(role: .destructive, action: onArchive) {
                    PsycheLabel("Archive Thread", icon: .archiveBox)
                }
            }
        }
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

// MARK: - Quick Room Creation Sheet

struct QuickNewRoomSheet: View {
    let onCreated: (BotRoom) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared

    @State private var name = ""
    @State private var topic = ""
    @State private var selectedBotIds: Set<String> = []
    @State private var errorMessage: String?
    @State private var isCreating = false

    private var eligibleBots: [BotProfile] {
        botStore.bots.filter { !$0.isPrivate }
    }

    private var hasPrivateBots: Bool {
        botStore.bots.contains(where: \.isPrivate)
    }

    private var canCreate: Bool {
        BotRoomValidator.validateRoomName(name) != nil && !selectedBotIds.isEmpty && !isCreating
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Room Details") {
                    TextField("Room name", text: $name)
                    TextField("Topic (optional)", text: $topic)
                }

                Section {
                    ForEach(eligibleBots) { bot in
                        let isSelected = selectedBotIds.contains(bot.id)
                        Button {
                            if isSelected {
                                selectedBotIds.remove(bot.id)
                            } else {
                                selectedBotIds.insert(bot.id)
                            }
                        } label: {
                            HStack(spacing: PsycheSpacing.smPlus) {
                                SoulIconView(icon: bot.displayIcon, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: bot.name)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                    if !bot.roleSummary.isEmpty {
                                        Text(verbatim: bot.roleSummary)
                                            .font(.caption)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                PsycheIconView(isSelected ? .checkCircleFilled : .circle, size: 20)
                                    .foregroundStyle(isSelected ? HomeDockMetrics.psycheViolet : PsycheColors.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Members")
                } footer: {
                    if hasPrivateBots {
                        Text("Private Bots are excluded because they remain isolated from group rooms.")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("New Room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await createRoom() }
                    }
                    .disabled(!canCreate)
                }
            }
            .onAppear {
                if selectedBotIds.isEmpty {
                    selectedBotIds = Set(eligibleBots.prefix(2).map(\.id))
                }
            }
        }
    }

    private func createRoom() async {
        guard canCreate else { return }
        isCreating = true
        defer { isCreating = false }
        let orderedIds = eligibleBots.filter { selectedBotIds.contains($0.id) }.map(\.id)
        let result = await botRoomStore.createRoom(
            name: name,
            topic: topic,
            memberBotIds: orderedIds
        )
        switch result {
        case .success(let room):
            dismiss()
            onCreated(room)
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}

// MARK: - Dock Surfaces & Running Indicator

private struct HomeBotRunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.connectionReady)
            .frame(width: 9, height: 9)
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.bgCanvas, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .scaleEffect(pulsing ? 1.18 : 0.92)
            .opacity(pulsing ? 0.85 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}

private struct HomeDockGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(PsycheColors.borderDefault, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        }
    }
}

private struct HomeNewBotGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.tint(HomeDockMetrics.psycheViolet).interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(HomeDockMetrics.psycheViolet, in: Capsule())
                .shadow(color: HomeDockMetrics.psycheViolet.opacity(0.28), radius: 10, y: 4)
                .contentShape(Capsule())
        }
    }
}
