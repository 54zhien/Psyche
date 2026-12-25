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
    static let botRowHeight: CGFloat = 54
    static let starAvatarSize: CGFloat = 94
    static let starTileWidth: CGFloat = 98
    static let starTileSpacing: CGFloat = 10

    static func avatarRingWidth(for size: CGFloat) -> CGFloat {
        max(2, min(4, size * 0.09))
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
            controls: homeControls,
            roomLastMessagePreviews: roomLastMessagePreviews,
            sessions: sessions,
            topInset: topHeight,
            bottomInset: max(homeDockClearance, restingInset + HomeDockMetrics.pillHeight) + 34,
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
            onToggleRoomPin: { room in
                Task { @MainActor in
                    await botRoomStore.togglePin(roomId: room.id)
                }
            },
            onDeleteRoom: { deletingRoom = $0 },
            onRoomSettings: { room in
                searchFocused = false
                dismissNovaKeyboard()
                roomSettingsRoom = room
            },
            onOpenSession: { switchToSession($0, animated: true) },
            onOpenHistory: { hit in
                searchFocused = false
                switch hit.destination {
                case .bot(_, let session):
                    openHistorySession(session, message: hit.messageId)
                case .room(let id):
                    navigationPath.append(HomeNavRoute.historyRoom(room: id, message: hit.messageId))
                }
            }
        )
        .overlay(alignment: .top) {
            HomeTopFade(height: topHeight)
        }
        .overlay {
            HomeDockHost(
                height: HomeDockMetrics.pillHeight,
                restingInset: restingInset,
                isHome: navigationPath.isEmpty,
                focused: searchFocused,
                clearance: $homeDockClearance,
                dock: HomeBottomSearchDock(
                    controls: homeControls,
                    externalFocused: $searchFocused,
                    concentricEdgeInset: restingInset,
                    onOpenInbox: { openInbox() },
                    onDismissSearch: { dismissSearch() }
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            PsycheGoldBackdrop(page: .home)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .overlay(alignment: .top) {
            HStack {
                homeProfileButton
                Spacer()
                homeNewBotButton
            }
            .padding(.horizontal, 16)
            .frame(height: HomeDockMetrics.topBarInsetHeight)
            .padding(.top, topSafeArea)
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: botRoomStore.revision) {
            await refreshRoomLastMessagePreviews()
        }
        .alert("Delete Room?", isPresented: Binding(
            get: { deletingRoom != nil }, set: { if !$0 { deletingRoom = nil } }
        ), presenting: deletingRoom) { room in
            Button("Delete", role: .destructive) {
                Task {
                    if !(await botRoomStore.deleteRoom(id: room.id)) {
                        PsycheToast.show(AppLocalized("Couldn't delete the room."), duration: 2.4,
                                         systemImage: "exclamationmark.triangle.fill")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { room in
            Text("This permanently deletes \"\(room.name)\" and its room messages.")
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
        .buttonStyle(.plain)
        .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        .accessibilityIdentifier("home.settings")
        .accessibilityLabel(Text("Settings"))
    }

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
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
        .accessibilityIdentifier("home.create")
        .accessibilityLabel(Text("Create"))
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
        homeControls.searchText = ""
        navigationPath.append(HomeNavRoute.newRoom)
    }

    func openInbox() {
        searchFocused = false
        dismissNovaKeyboard()
        navigationPath.append(HomeNavRoute.inbox)
    }

    @ViewBuilder
    var homeProfileMenu: some View {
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

    func presentSettings() {
        searchFocused = false
        dismissNovaKeyboard()
        activeToolSheet = nil
        navigationPath = NavigationPath([HomeNavRoute.settings])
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
        guard let preview = session.lastMessage, !preview.isEmpty,
              !preview.hasPrefix("<psyche-peer-"), !preview.hasPrefix("[From @"),
              !preview.hasPrefix("Your downstream requests have settled."),
              !preview.hasPrefix("A teammate you are waiting on stopped on a question for ") else { return nil }
        return preview
    }

    private func activeBotSession(_ bot: BotProfile) -> ChatSession? {
        guard let sessionId = bot.activeSessionId,
              let session = sessionsByIdCache[sessionId],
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
    @ObservedObject private var asks = UserAskCenter.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var roomOrchestrator = BotRoomOrchestrator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let didInitialLoad: Bool
    @ObservedObject var controls: HomeListControls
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
    let onToggleRoomPin: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onOpenSession: (String) -> Void
    var onOpenHistory: (ChatStore.HomeHit) -> Void = { _ in }

    @Namespace private var avatarMotion
    @ObservedObject private var locks = SessionLockStore.shared
    @State private var routineRevision = 0
    @State private var routineBotIDs = Set<String>()
    @State private var routineRoomIDs = Set<String>()
    @State private var persistedFailures = Set<String>()

    private var statusSnapshot: HomeStatusSnapshot {
        HomeStatusSnapshot.live(
            bots: botStore.bots,
            sessions: sessions,
            rooms: botRoomStore.rooms,
            tracker: activityTracker,
            approvals: approvalCenter,
            orchestrator: roomOrchestrator,
            routineBotIDs: routineBotIDs,
            routineRoomIDs: routineRoomIDs,
            failedSessionIDs: persistedFailures,
            pendingAsks: Set(asks.asks.values.filter { $0.state == .pending }.map(\.sessionId))
        )
    }

    var body: some View {
        let searchQuery = controls.query
        let isSearching = !searchQuery.isEmpty
        let activeHomeFilter = controls.filter
        let snapshot = statusSnapshot
        let result = HomeRoster(
            bots: botStore.bots, rooms: botRoomStore.rooms,
            snapshot: snapshot, filter: activeHomeFilter,
            search: isSearching ? searchQuery : nil, timestamp: botTimestamp
        )
        // Keep UIScrollView (and the keyboard it interacts with) mounted
        // across the first character. Replacing the scroll view here
        // resigns the dock's first responder in the middle of input.
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let persistenceError = botStore.lastPersistenceError {
                        persistenceWarningBanner(persistenceError)
                    }
                    if !isSearching && result.isEmpty && activeHomeFilter == nil {
                        if didInitialLoad { noBotsEmptyCard }
                    } else {
                        if !result.stars.isEmpty {
                            HomeStarStrip(
                                items: result.stars,
                                motion: avatarMotion,
                                memberBots: memberBots,
                                statusForBot: { snapshot.status(for: $0) },
                                onOpenBot: onOpenBot, onEditBot: onEditBot,
                                onToggleBotPin: onTogglePin, onDeleteBot: onDeleteBot,
                                onOpenRoom: onOpenRoom, onRoomSettings: onRoomSettings,
                                onDeleteRoom: onDeleteRoom, onToggleRoomPin: onToggleRoomPin
                            )
                            .zIndex(1)
                        }
                        if result.rows.isEmpty, activeHomeFilter != nil, !isSearching {
                            Text("Nothing here yet")
                                .foregroundStyle(PsycheColors.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                                .accessibilityIdentifier("home.filter.empty")
                        }
                        ForEach(result.rows) { item in
                            switch item {
                            case .bot(let bot):
                                botRow(bot, status: snapshot.status(for: bot), highlightQuery: isSearching ? searchQuery : nil)
                            case .room(let room):
                                roomRow(room, snapshot: snapshot, highlightQuery: isSearching ? searchQuery : nil)
                            }
                        }
                    }
                    if isSearching {
                        HomeHistoryResults(query: searchQuery, hasNameMatches: !result.rows.isEmpty,
                                           onOpenHit: onOpenHistory)
                    }
                }
                .padding(.top, topInset + (result.stars.isEmpty ? 0 : 6))
                .padding(.bottom, bottomInset)
                .id("home.roster.start")
                // Store writes complete asynchronously. Animate the observed change,
                // keeping streaming previews and status changes out of this transaction.
                .animation(PsycheMotion.resolved(.spring(response: 0.36, dampingFraction: 0.86),
                                                 reduceMotion: reduceMotion), value: result.stars.map(\.id))
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(isSearching ? .never : .interactively)
            .onChange(of: searchQuery) { _ in
                reader.scrollTo("home.roster.start", anchor: .top)
            }
            .onChange(of: activeHomeFilter) { _ in
                reader.scrollTo("home.roster.start", anchor: .top)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .botRoutinesDidChange).receive(on: RunLoop.main)) { _ in
            routineRevision &+= 1
        }
        .task(id: routineRevision) {
            let routines = await BotAppServices.shared.routineEngine.listRoutines()
            guard !Task.isCancelled else { return }
            let enabled = routines.filter { $0.enabled && $0.pause == nil }
            routineBotIDs = Set(enabled.map(\.botId))
            routineRoomIDs = Set(enabled.compactMap(\.target.roomId) + enabled.compactMap(\.deliverToRoomId))
        }
        .task(id: sessions.lazy.map(\.updatedAt).max()) {
            let failures = await ChatStore.shared.loadLatestSessionErrors()
            guard !Task.isCancelled else { return }
            persistedFailures = Set(failures.map(\.sessionId))
        }
        .task {
            await botStore.rebootstrapIfEmpty()
            await botRoomStore.bootstrapIfNeeded()
        }
    }

    private var noBotsEmptyCard: some View {
        HomeEmptyCard(
            icon: .bot,
            title: "Create your first Bot",
            subtitle: "Give your Bot a name and choose a model to start chatting.",
            buttonTitle: "Create a Bot",
            action: { onNewBot(false) }
        )
    }

    // MARK: - Rows

    private func botRow(_ bot: BotProfile, status: HomeFilterKind, highlightQuery: String?) -> some View {
        HomeBotListRow(
            bot: bot, motion: avatarMotion,
            status: status,
            previewText: bot.activeSessionId.map { locks.protectedSessionIds.contains($0) } == true ? nil : botPreviewText(bot),
            timestamp: botTimestamp(bot),
            highlightQuery: highlightQuery,
            onOpen: { onOpenBot(bot) },
            onEdit: { onEditBot(bot) },
            onTogglePin: { onTogglePin(bot) },
            onDelete: { onDeleteBot(bot) }
        )
    }

    private func roomRow(_ room: BotRoom, snapshot: HomeStatusSnapshot, highlightQuery: String?) -> some View {
        HomeRoomListRow(
            room: room, motion: avatarMotion,
            memberBots: memberBots(for: room),
            statusForBot: { snapshot.status(for: $0) },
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

    @ObservedObject var controls: HomeListControls
    @Binding var externalFocused: Bool
    @FocusState private var fieldFocused: Bool
    let concentricEdgeInset: CGFloat
    let onOpenInbox: () -> Void
    let onDismissSearch: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isSearchExpanded: Bool {
        fieldFocused || !controls.searchText.isEmpty
    }

    var body: some View {
        GeometryReader { geo in
            dockRow(availableWidth: geo.size.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: HomeDockMetrics.pillHeight)
        .onChange(of: fieldFocused) { focused in
            externalFocused = focused
        }
        .onChange(of: externalFocused) { focused in
            if fieldFocused != focused { fieldFocused = focused }
        }
    }
    private func dockRow(availableWidth: CGFloat) -> some View {
        let horizontalInset = concentricEdgeInset
        let rowWidth = max(0, availableWidth - horizontalInset * 2)
        let sideSize = HomeDockMetrics.pillHeight
        let collapsedSearchWidth = max(0, rowWidth - sideSize * 2 - Layout.gap * 2)
        let searchWidth = isSearchExpanded ? rowWidth : collapsedSearchWidth

        return ZStack {
            HStack(spacing: 0) {
                inboxButton
                Spacer(minLength: 0)
                filterMenu
            }
            .opacity(isSearchExpanded ? 0 : 1)
            .allowsHitTesting(!isSearchExpanded)
            .accessibilityHidden(isSearchExpanded)
            .animation(PsycheMotion.resolved(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                       value: isSearchExpanded)

            searchCapsule
                .frame(width: searchWidth, height: HomeDockMetrics.pillHeight)
                .animation(PsycheMotion.resolved(.easeInOut(duration: 0.24), reduceMotion: reduceMotion),
                           value: isSearchExpanded)
        }
        .frame(width: rowWidth, height: HomeDockMetrics.pillHeight)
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
        .accessibilityIdentifier("home.inbox")
    }

    private var filterMenu: some View {
        Menu {
            ForEach(HomeFilterKind.allCases) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { controls.filter == kind },
                    set: { enabled in controls.filter = enabled ? kind : nil }
                ))
                .accessibilityIdentifier("home.filter." + kind.rawValue)
            }
        } label: {
            // Leave the outer 3 pt of glass exposed. Animate only the inner
            // fill so UIKit keeps the same glass snapshot as the menu closes.
            ZStack {
                Circle()
                    .inset(by: 3)
                    .fill(PsycheColors.interactivePrimaryBg)
                    .opacity(controls.filter == nil ? 0 : 0.94)
                PsycheIconView(systemName: "line.3.horizontal.decrease", size: PsycheIconMetrics.action)
                    .foregroundStyle(controls.filter != nil ? PsycheColors.interactivePrimaryLabel : PsycheColors.iconPrimary)
            }
            .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
            .animation(PsycheMotion.resolved(.easeInOut(duration: 0.18), reduceMotion: reduceMotion),
                       value: controls.filter != nil)
            .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Filter"))
        .accessibilityValue(controls.filter.map { Text($0.title) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("home.filter")
    }

    private var searchCapsule: some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(systemName: "magnifyingglass", size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)
                .onTapGesture {
                    fieldFocused = true
                }

            TextField("Search", text: $controls.searchText)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(PsycheColors.textPrimary)
            .tint(PsycheColors.textAccent)
            .focused($fieldFocused)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("home.search")
            .submitLabel(.search)
            .autocorrectionDisabled()
            .onSubmit { fieldFocused = false }

            if isSearchExpanded {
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
        .padding(.trailing, isSearchExpanded ? 8 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(HomeDockGlassCapsule())
    }

    private func clearSearch() {
        onDismissSearch()
        fieldFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }
}
