//
//  HomeBotListView.swift
//  Psyche - home screen (Bot roster, Multi-Bot rooms, concentric bottom dock)
//
//  Primary root view inside NavigationStack:
//  - Floating 44pt Liquid Glass top bar (Settings avatar + expandable Bot / Private / Rooms filter capsules)
//  - Apple iOS 26 .soft top & bottom scroll-edge hosts via PsycheEdgeFade
//  - Main Bot (Chief) hero card, pinned-first Bots, Multi-Bot Rooms, collapsible Active Side Threads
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

    private var hasAnyHomeSearchMatches: Bool {
        !matchingSearchBots.isEmpty
            || !matchingSearchRooms.isEmpty
            || !matchingSearchThreads.isEmpty
            || hasMatchingRemoteSessions
    }

    var homeBotListRoot: some View {
        let _ = noteRunningSessionIds(sidebarActivityTracker.resolvedBusySessionIds)
        return homeListContent
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .environment(\.defaultMinListRowHeight, 0)
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: HomeDockMetrics.topBarInsetHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                homeBottomDock
            }
            .modifier(PsycheTopScrollEdgeHostModifier(
                extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight,
                minimumTopBarHeight: HomeDockMetrics.topBarInsetHeight
            ))
            .modifier(PsycheHomeBottomScrollEdgeHostModifier(
                dockHeight: HomeDockMetrics.pillHeight,
                extraHeight: PsycheMetrics.Conversation.homeBottomFadeExtraHeight,
                isKeyboardVisible: novaKeyboard.isVisible
            ))
            .overlay(alignment: .top) {
                homeTopBar
            }
            .overlay {
                if didInitialLoad, isSearching, !hasAnyHomeSearchMatches, searchMatchedIds != nil {
                    Text("No matching bots, rooms, or threads")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .allowsHitTesting(false)
                }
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

    private var homeListContent: some View {
        List {
            if !isSearching {
                switch activeHomeFilter {
                case nil:
                    mainBotSection
                    secondaryBotsSection(bots: secondaryBots)

                    if !botRoomStore.rooms.isEmpty {
                        roomsSection
                    }

                    activeSideThreadsSection

                    if !remoteDeviceSessions.isEmpty {
                        remoteDeviceSessionSections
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
                    remoteDeviceSessionSections
                }
            }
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
        let mainIcon = mainBotProfile?.displayIcon ?? SoulStore.cachedMetadata.icon
        return Button {
            searchFocused = false
            dismissNovaKeyboard()
            activeToolSheet = .settings
        } label: {
            SoulIconView(icon: mainIcon, size: 28)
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
            PsycheIconView(isFilterBarExpanded ? .close : .sliders, size: isFilterBarExpanded ? 18 : 19)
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

    // MARK: - Main Bot Hero Card

    @ViewBuilder
    private var mainBotSection: some View {
        if let mainBot = mainBotProfile {
            HomeMainBotHeroCard(
                bot: mainBot,
                isActive: botIsRunning(mainBot),
                previewText: botPreviewText(mainBot),
                timestamp: botTimestamp(mainBot),
                sideThreadCount: botSideThreadCount(mainBot),
                onOpen: { openBot(mainBot) },
                onEdit: {
                    editingBot = mainBot
                    showBotEditor = true
                },
                onNewSideThread: { startNewBotSideThread(mainBot) },
                onShowThreads: { segmentsSheetBot = mainBot }
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Secondary & Private Bots Sections

    @ViewBuilder
    private func botListRows(_ bots: [BotProfile]) -> some View {
        ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
            HomeBotListRow(
                bot: bot,
                isActive: botIsRunning(bot),
                previewText: botPreviewText(bot),
                timestamp: botTimestamp(bot),
                sideThreadCount: botSideThreadCount(bot),
                segmentKind: homeSegmentKind(index: index, total: bots.count),
                onOpen: { openBot(bot) },
                onEdit: {
                    editingBot = bot
                    newBotInitiallyPrivate = false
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
    }

    @ViewBuilder
    private func secondaryBotsSection(bots: [BotProfile]) -> some View {
        if !bots.isEmpty {
            homeSectionHeader("Bots")
            botListRows(bots)
        } else if activeHomeFilter == .bots && mainBotProfile == nil {
            homeEmptyCard(
                icon: .bot,
                title: "No Additional Bots Yet",
                subtitle: "Create specialized Bots for coding, research, or private workflows.",
                buttonTitle: "Create a Bot"
            ) {
                editingBot = nil
                newBotInitiallyPrivate = false
                showBotEditor = true
            }
        }
    }

    @ViewBuilder
    private var privateBotsSection: some View {
        let bots = privateBots
        if !bots.isEmpty {
            homeSectionHeader("Private")
            botListRows(bots)
        } else {
            homeEmptyCard(
                icon: .lockFilled,
                title: "No Private Bots Yet",
                subtitle: "Private Bots keep isolated memory and files, never shared with other Bots or rooms.",
                buttonTitle: "Create a Private Bot"
            ) {
                editingBot = nil
                newBotInitiallyPrivate = true
                showBotEditor = true
            }
        }
    }

    // MARK: - Rooms Section

    @ViewBuilder
    private var roomsSection: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Text("Rooms")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .modifier(DrawerSectionLabelBadge())

            Spacer(minLength: 0)

            Button {
                searchFocused = false
                dismissNovaKeyboard()
                showNewRoomSheet = true
            } label: {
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
        .padding(.top, 12)
        .padding(.bottom, 6)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)

        let rooms = botRoomStore.rooms
        if rooms.isEmpty {
            if activeHomeFilter == .rooms {
                homeEmptyCard(
                    icon: .chatBubbles,
                    title: "No Rooms Yet",
                    subtitle: "Bring multiple Bots together in a shared conversation room.",
                    buttonTitle: "Create a Multi-Bot Room"
                ) {
                    showNewRoomSheet = true
                }
            }
        } else {
            ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                let members = room.memberBotIds.compactMap { botStore.bot(id: $0) }
                HomeRoomListRow(
                    room: room,
                    memberBots: members,
                    lastPreview: roomLastMessagePreviews[room.id],
                    segmentKind: homeSegmentKind(index: index, total: rooms.count),
                    onOpen: { openRoom(room.id) },
                    onDelete: {
                        Task { @MainActor in
                            await botRoomStore.deleteRoom(id: room.id)
                        }
                    }
                )
            }
        }
    }

    // MARK: - Active Side Threads Section

    @ViewBuilder
    private var activeSideThreadsSection: some View {
        let items = activeSideThreadsPreview
        if !items.isEmpty {
            Button {
                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                    sideThreadsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    PsycheIconView(.chatBubbles, size: 11)
                    Text("Active Side Threads")
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: "\(activeBotSideThreads.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PsycheColors.textTertiary)
                    Spacer(minLength: 0)
                    PsycheIconView(sideThreadsExpanded ? .chevronDown : .chevronRight, size: 11)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if sideThreadsExpanded {
                ForEach(Array(items.enumerated()), id: \.element.session.id) { index, item in
                    HomeActiveSideThreadRow(
                        bot: item.bot,
                        session: item.session,
                        isRunning: sessionIsRunning(item.session.id),
                        segmentKind: homeSegmentKind(index: index, total: items.count),
                        onOpen: { switchToSession(item.session.id, animated: true) },
                        onShowAllThreads: { segmentsSheetBot = item.bot }
                    )
                }
            }
        }
    }

    // MARK: - Search Results

    @ViewBuilder
    private var searchResultsSections: some View {
        let bots = matchingSearchBots
        let rooms = matchingSearchRooms
        let threads = matchingSearchThreads

        if !bots.isEmpty {
            homeSectionHeader("Bots")
            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                HomeBotListRow(
                    bot: bot,
                    isActive: botIsRunning(bot),
                    previewText: botPreviewText(bot),
                    timestamp: botTimestamp(bot),
                    sideThreadCount: botSideThreadCount(bot),
                    segmentKind: homeSegmentKind(index: index, total: bots.count),
                    highlightQuery: searchQuery,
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
        }

        if !rooms.isEmpty {
            homeSectionHeader("Rooms")
            ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                let members = room.memberBotIds.compactMap { botStore.bot(id: $0) }
                HomeRoomListRow(
                    room: room,
                    memberBots: members,
                    lastPreview: roomLastMessagePreviews[room.id],
                    segmentKind: homeSegmentKind(index: index, total: rooms.count),
                    highlightQuery: searchQuery,
                    onOpen: { openRoom(room.id) },
                    onDelete: {
                        Task { @MainActor in
                            await botRoomStore.deleteRoom(id: room.id)
                        }
                    }
                )
            }
        }

        if !threads.isEmpty {
            homeSectionHeader("Threads & Messages")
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
                    segmentKind: homeSegmentKind(index: index, total: threads.count)
                )
            }
        }
    }

    // MARK: - Concentric Bottom Dock

    private var homeBottomDock: some View {
        PsycheLiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !searchFocused {
                    Button {
                        searchFocused = false
                        dismissNovaKeyboard()
                        editingBot = nil
                        newBotInitiallyPrivate = false
                        showBotEditor = true
                    } label: {
                        HStack(spacing: 10) {
                            PsycheIconView(.plus, size: 20)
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
                    PsycheIconView(.search, size: 20)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .accessibilityHidden(true)

                    TextField("Search", text: $searchText)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .tint(HomeDockMetrics.psycheViolet)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onChange(of: searchText) { _ in scheduleSearch() }
                        .onSubmit { searchFocused = false }

                    if searchFocused || !searchText.isEmpty {
                        Button {
                            dismissSearch()
                        } label: {
                            PsycheIconView(.closeCircleFilled, size: 20)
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
                .padding(.trailing, (searchFocused || !searchText.isEmpty) ? 8 : 14)
                .frame(maxWidth: .infinity)
                .frame(height: HomeDockMetrics.pillHeight)
                .modifier(HomeDockGlassCapsule())
                .onTapGesture {
                    if !searchFocused {
                        searchFocused = true
                    }
                }
            }
        }
        .padding(.horizontal, concentricEdgeInset)
        .padding(.top, 6)
        .padding(.bottom, novaKeyboard.isVisible ? 12 : 0)
        .offset(y: novaKeyboard.isVisible ? 0 : max(0, PsycheDisplayGeometry.bottomSafeAreaInset - concentricEdgeInset))
        .animation(
            PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion),
            value: searchFocused
        )
        .animation(
            PsycheMotion.resolved(.spring(response: 0.34, dampingFraction: 0.86), reduceMotion: reduceMotion),
            value: novaKeyboard.isVisible
        )
    }

    // MARK: - Helpers

    private func homeSectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(PsycheColors.textSecondary)
            .modifier(DrawerSectionLabelBadge())
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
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
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func botTimestamp(_ bot: BotProfile) -> Date {
        if let sid = bot.activeSessionId,
           let session = sessionsByIdCache[sid] ?? sessions.first(where: { $0.id == sid }) {
            return session.updatedAt
        }
        return bot.updatedAt
    }

    private func homeSegmentKind(index: Int, total: Int) -> DrawerCardSegmentKind {
        if total <= 1 { return .lone }
        if index == 0 { return .top }
        if index >= total - 1 { return .bottom }
        return .middle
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
        .padding(.vertical, 4)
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
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onNewSideThread) {
                PsycheLabel("New Thread", icon: .chatAdd)
            }
            .tint(HomeDockMetrics.psycheViolet)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(action: onEdit) {
                PsycheLabel("Edit", icon: .pencil)
            }
            .tint(.gray)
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
    let segmentKind: DrawerCardSegmentKind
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
        HStack(spacing: PsycheSpacing.xs) {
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
                .padding(.leading, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
                .padding(.trailing, 4)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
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
            .padding(.trailing, PsycheMetrics.Sidebar.drawerCardMarginH + 12)
        }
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
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onTogglePin) {
                PsycheLabel(LocalizedStringKey(bot.isPinned ? "Unpin" : "Pin"), icon: bot.isPinned ? .pinOff : .pin)
            }
            .tint(.orange)
            Button(action: onNewSideThread) {
                PsycheLabel("New Thread", icon: .chatAdd)
            }
            .tint(HomeDockMetrics.psycheViolet)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !bot.isMain && bot.id != BotProfile.defaultMainId {
                Button(role: .destructive, action: onDelete) {
                    PsycheLabel("Delete", icon: .trash)
                }
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: false)
        )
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
    let segmentKind: DrawerCardSegmentKind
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
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
            .padding(.vertical, 8)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                PsycheLabel("Delete Room", icon: .trash)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onDelete) {
                PsycheLabel("Delete", icon: .trash)
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: false)
        )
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

// MARK: - Active Side Thread Row

private struct HomeActiveSideThreadRow: View {
    let bot: BotProfile
    let session: ChatSession
    let isRunning: Bool
    let segmentKind: DrawerCardSegmentKind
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
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
            .padding(.vertical, 7)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
        .contextMenu {
            Button(action: onOpen) {
                PsycheLabel("Open", icon: .arrowUpForwardApp)
            }
            Button(action: onShowAllThreads) {
                PsycheLabel("Side Threads", icon: .chatBubbles)
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: false)
        )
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
