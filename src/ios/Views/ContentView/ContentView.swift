//
//  ContentView.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView - the app's root view: the session list (sidebar), navigation
//  into a chat, and the entry points to settings, tools and sync.
//
//  Map of the ContentView files
//  ============================
//
//    ContentView/ContentView.swift          this file: stored state (@State,
//        @ObservedObject, ...), the draft-session id helpers, and `body`
//        (navigation stack, sheets, onChange / onReceive wiring)
//    ContentView/HomeBotListView.swift      Primary Bot roster, rooms, search
//    ContentView/ContentView+<Concern>.swift  ContentView members by concern:
//        Layout             NavigationStack root & destinations
//        SessionList        homeListHost (Cmd-F search shortcut)
//        Navigation         selection helpers, new chat, open / switch session,
//                           quick-action and background navigation
//        RemoteSessions     sessions synced from other devices
//        PendingShare       share-extension handoff
//        Search             debounced search and focus helpers
//        SessionRefresh     session list refresh / debounce + ID cache rebuild
//        SessionActions     delete-elsewhere & teardown helpers
//    ContentView/Sidebar/   shared home surfaces & modifiers: BotSheetsModifier,
//        SessionRow, SyncStatusIndicators
//    ContentView/Sheets/    BotEditorSheet, SessionEditSheet
//    ContentView/Support/   MacOS27GlassWorkaround (also used by AIChatView)
//    Settings/SettingsSheet.swift, Settings/AppearanceSettingsView.swift
//                           the settings screen opened from the toolbar
//
//  Rules that keep this split working
//  ==================================
//
//  - Stored properties (@State, @ObservedObject, @AppStorage, ...) stay in this
//    file's struct body: Swift extensions cannot hold them. The ones only an
//    extension file uses sit at the end of the body, in their original order,
//    so the struct's layout is unchanged by the split. New state goes here too.
//  - Declarations used from another file are module-internal (they were
//    `private` while ContentView was one file); treat them as private to the
//    home screen. Types used by a single file stay `private` there.
//  - Loggers are file-private, one copy per file that logs (`shareLog`,
//    `draftLog`), matching the rest of the app.
//  - Add new behaviour to the ContentView+<Concern> file it belongs to, or start
//    a new one; do not grow `body` - it is already near the type-checker's
//    budget (see FolderAlertsModifier).
//  - Source-scanning tests (PsycheTests/Standalone) read every file under
//    Views/ContentView/ plus the two settings files, so code may move between
//    them freely.
//
//  History: until the split all of this was Views/ContentView.swift (~9.1k
//  lines). The code was moved verbatim; the differences are the repeated import
//  line, the per-file logger copies, the dropped `private` / `fileprivate`, the
//  relocated stored properties and the `extension ContentView { }` wrappers.
//

import SwiftUI

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

/// Sheets triggered from the toolbar menu, consolidated into a single `.sheet(item:)`.
enum ToolSheet: String, Identifiable {
    case settings
    case rootfsManagement
    case browser
    case browserManagement
    case syncMigrationDetail
    var id: String { rawValue }
}

struct ContentView: View {
    /// Prefix for draft session IDs.
    private static let newSessionPrefix = "__new__"

    /// Whether a session ID represents an unsaved draft session.
    static func isNewSessionId(_ id: String?) -> Bool {
        id?.hasPrefix(newSessionPrefix) == true
    }

    /// Generate a unique draft session ID.
    static func makeNewSessionId() -> String {
        "\(newSessionPrefix)\(UUID().uuidString)"
    }

    private static let groupSeparator = "__grp__"

    /// Generate a draft session ID that also carries a model group selection.
    static func makeNewSessionId(groupId: String) -> String {
        "\(newSessionPrefix)\(UUID().uuidString)\(groupSeparator)\(groupId)"
    }

    /// Extract the group ID embedded in a draft session ID, if present.
    static func extractGroupId(from id: String) -> String? {
        guard let range = id.range(of: groupSeparator) else { return nil }
        let groupId = String(id[range.upperBound...])
        return groupId.isEmpty ? nil : groupId
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @EnvironmentObject var shareCoordinator: ShareCoordinator
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    /// Subscribe to the router so changes to its `@Published` fields are observed by SwiftUI - without
    /// this, `onChange(of: router.newChatTrigger)` reads a static value and never fires after the view
    /// mounts.
    @ObservedObject private var quickActionRouter = QuickActionRouter.shared
    @ObservedObject var sidebarActivityTracker = SessionActivityTracker.shared
    /// WP-5: the Bot roster and multi-Bot rooms shown on Home.
    @ObservedObject var botStore = BotStore.shared
    @ObservedObject var botRoomStore = BotRoomStore.shared
    /// Is this conversation busy, by the same rule the composer uses (`AIChatView.isBusy`)?
    @State private var runningSessionIds: Set<String> = []

    /// Publish the running-id set computed by the groups pass.
    func noteRunningSessionIds(_ ids: Set<String>) {
        guard ids != runningSessionIds else { return }
        DispatchQueue.main.async { runningSessionIds = ids }
    }

    func sessionIsRunning(_ id: String) -> Bool {
        runningSessionIds.contains(id)
    }

    @State var sessions: [ChatSession] = []
    @State var showBotEditor = false
    @State var editingBot: BotProfile? = nil
    @State var newBotInitiallyPrivate: Bool = false
    @State var deletingBot: BotProfile? = nil
    @State var activeHomeFilter: HomeFilterKind? = nil
    @State var showNewRoomSheet: Bool = false
    @State var roomSettingsRoom: BotRoom? = nil
    @State var roomLastMessagePreviews: [String: String] = [:]
    /// id → ChatSession lookup backing the home rows.
    @State var sessionsByIdCache: [String: ChatSession] = [:]
    @State var remoteDeviceSessions: [(device: SyncDevice, sessions: [ChatSession])] = []
    @State var showTerminal = false
    @State var showAlarmList = false
    @State var hasAlarms = false
    @State var activeToolSheet: ToolSheet?
    #if DEBUG
    @State var keepScreenAwake = false
    #endif
    @StateObject private var browserPool = BrowserTabPool()
    @State var selectedSessionId: String?
    /// Coalesces the delayed outgoing-session preview refresh so rapid session switching schedules one
    /// trailing listSessions() (after the incoming load settles) instead of stacking full scans onto the
    /// serialized ChatStore.
    @State var outgoingPreviewRefreshWork: DispatchWorkItem?
    @State var sessionRefreshInFlight = false
    @State var sessionRefreshPending = false
    /// When the last refresh FINISHED.
    @State var lastRefreshFinishedAt: Date?
    /// When the one outstanding cooldown run is due, or nil if none is pending; overlapping notifications
    /// coalesce onto it rather than stacking.
    @State var sessionRefreshCooldownDeadline: Date?
    /// Whether the initial session load has completed.
    @State var didInitialLoad = false

    /// Transient banner shown after a Force Sync action runs.
    @State var forceSyncToast: String? = nil

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    @State var searchText = ""
    /// Session IDs that matched the current search query (nil = no active filter).
    @State var searchMatchedIds: Set<String>?
    /// Per-session matched-content snippet for sessions whose match was on message body rather than title -
    /// surfaced in the row's subtitle slot in place of the generic `lastMessage` preview.
    @State var searchMatchSnippets: [String: String] = [:]
    @State var searchTask: Task<Void, Never>?
    /// The query as the search ran it - the rows highlight this, so a trailing space in the field does not
    /// stop the highlight.
    var searchQuery: String { searchText.trimmingCharacters(in: .whitespaces) }

    /// Keyboard reading for home's dock, updated only while home itself owns the keyboard by
    /// `HomeKeyboardBridge`.
    @State var homeKeyboardReading = HomeKeyboardReading.inactive
    /// True only while the home screen itself owns the keyboard: the inline search field is focused (or
    /// just lost focus, kept for one keyboard-hide beat so the system avoidance animates the dock back down
    /// in sync).
    @State var homeKeyboardLatch = false
    @State var homeKeyboardLatchRevision = 0
    /// Navigation path for stack (compact) layout.
    @State var navigationPath = NavigationPath()
    /// The visible compact conversation, either the Nova root or a pushed chat.
    @State var currentStackSessionId: String?
    /// Outgoing pushed destination used to suspend its VM during a stack change.
    @State var previousStackSessionId: String?
    /// The real session ID after the displayed draft session is persisted.
    @State var newSessionRealId: String?
    /// The draft ID that owns the current new-session view.
    @State var activeDraftId: String?

    /// Last `QuickActionRouter.newChatTrigger` value the implementation've already routed.
    @State private var consumedQuickActionTrigger: Int = 0

    /// Set when `handleNewChatRequest()` had to pop the iPhone NavigationStack before it could open the new
    /// draft session.
    @State var pendingNewChatAfterPop: Bool = false
    /// Pre-computed session id for the pending pop+open dance, so the id the implementation hand to
    /// `QuickActionWorkflow.attachTargetSession` here matches the one `openSession` will use after the pop
    /// commits.
    @State var pendingNewChatTargetId: String? = nil

    /// A `navigationPath` write that arrived while the app was not active, held back until it is.
    @State var pendingBackgroundNavigation: (path: NavigationPath, deferredAt: Date)?

    /// How long a deferred push stays valid.
    static let pendingBackgroundNavigationTTL: TimeInterval = 90

    private var settingsPresentation: Binding<Bool> {
        Binding(
            get: { activeToolSheet == .settings },
            set: { isPresented in
                if !isPresented, activeToolSheet == .settings {
                    activeToolSheet = nil
                }
            }
        )
    }

    private var toolSheetPresentation: Binding<ToolSheet?> {
        Binding(
            get: { activeToolSheet == .settings ? nil : activeToolSheet },
            set: { newValue in
                if newValue != nil || activeToolSheet != .settings {
                    activeToolSheet = newValue
                }
            }
        )
    }

    private var contentWithToolPresentations: some View {
        homeNavigationLayout
        .overlay(alignment: .top) {
            if let toast = forceSyncToast {
                ForceSyncToastBanner(text: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 8)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: forceSyncToast)
        .onReceive(NotificationCenter.default.publisher(for: .sessionsDeletedElsewhere), perform: handleSessionsDeletedElsewhere)
        .onReceive(NotificationCenter.default.publisher(for: .newChatRequested)) { _ in
            handleNewChatRequest()
        }
        .onChange(of: quickActionRouter.newChatTrigger) { newValue in
            guard newValue != consumedQuickActionTrigger else { return }
            consumedQuickActionTrigger = newValue
            handleNewChatRequest()
        }
        .onReceive(QuickActionWorkflow.shared.$state) { newState in
            if case .pendingDispatch = newState {
                // @Published sends before storing the new state.
                DispatchQueue.main.async { openSessionForPendingQuickAction() }
            }
        }
        .onAppear {
            if quickActionRouter.newChatTrigger != consumedQuickActionTrigger {
                consumedQuickActionTrigger = quickActionRouter.newChatTrigger
                DispatchQueue.main.async {
                    handleNewChatRequest()
                }
            }
            if UserDefaults.standard.string(forKey: "pendingSettingsReopen") != nil {
                DispatchQueue.main.async {
                    activeToolSheet = .settings
                }
            }
            DispatchQueue.main.async {
                flushPendingBackgroundNavigation()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionDidCreate)) { note in
            guard let newId = note.object as? String else { return }
            let noteDraftId = note.userInfo?["draftId"] as? String
            let shouldNavigate = note.userInfo?["navigate"] as? Bool == true
            Task { @MainActor in
                handlePersistedDraft(newId, draftId: noteDraftId)
                if shouldNavigate { switchToSession(newId) }
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .sessionDidUpdate)
                .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
        ) { _ in
            Task { @MainActor in
                refreshSessionList()
            }
        }
        .task(id: sessionRefreshCooldownDeadline) {
            guard let deadline = sessionRefreshCooldownDeadline else { return }
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            while ChatScrollActivity.isMoving, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(ChatScrollActivity.quietInterval * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            sessionRefreshCooldownDeadline = nil
            refreshSessionList()
        }
        .onReceive(NotificationCenter.default.publisher(for: .moveInputToSession)) { note in
            guard let targetId = (note.userInfo as? [String: String])?["targetId"] else { return }
            guard selectedSessionId != targetId && newSessionRealId != targetId else { return }
            switchToSession(targetId)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSessionFromIntent)) { note in
            guard let sessionId = (note.userInfo as? [String: String])?["sessionId"] else { return }
            NotificationNavigationStore.shared.markHandled()
            guard selectedSessionId != sessionId && newSessionRealId != sessionId else { return }
            switchToSession(sessionId)
        }
        .fullScreenCover(isPresented: $showTerminal) {
            NavigationStack {
                ISHTerminalView(showCloseButton: true)
            }
            .preferredColorScheme(.dark)
        }
        .onChange(of: activeToolSheet) { sheet in
            CrashBreadcrumbs.record(sheet == nil ? "sheet.hide" : "sheet.show", detail: sheet?.rawValue ?? "")
            CrashBreadcrumbs.setSlot("sheet", value: sheet?.rawValue ?? "none")
        }
        .onChange(of: showTerminal) { shown in
            CrashBreadcrumbs.record(shown ? "sheet.show" : "sheet.hide", detail: "terminal")
            CrashBreadcrumbs.setSlot("sheet", value: shown ? "terminal" : "none")
        }
        .sheet(isPresented: $showAlarmList, onDismiss: { fetchAlarmsIfNeeded() }) {
            AlarmListView()
        }
        .fullScreenCover(isPresented: settingsPresentation) {
            SettingsSheet(showTerminal: $showTerminal)
        }
        .sheet(item: toolSheetPresentation) { sheet in
            switch sheet {
            case .settings:
                EmptyView()
            case .rootfsManagement:
                NavigationStack {
                    RootfsManagementView()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { activeToolSheet = nil }
                            }
                        }
                }
            case .browser:
                BrowserSheetView(pool: browserPool)
            case .browserManagement:
                NavigationStack {
                    BrowserManagementView(pool: browserPool)
                }
            case .syncMigrationDetail:
                NavigationStack {
                    SyncMigrationDetailView()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { activeToolSheet = nil }
                            }
                        }
                }
            }
        }
    }

    var body: some View {
        contentWithToolPresentations
        .onReceive(NotificationCenter.default.publisher(for: .dismissAllImmersivePresentations)) { _ in
            if activeToolSheet != nil { activeToolSheet = nil }
            if showTerminal { showTerminal = false }
        }
        .modifier(botSheetsModifier)
        .sheet(isPresented: $showNewRoomSheet) {
            QuickNewRoomSheet { createdRoom in
                openRoom(createdRoom.id)
            }
        }
        .sheet(item: $roomSettingsRoom) { room in
            BotRoomSettingsSheet(room: room) {
                roomSettingsRoom = nil
            }
        }
        .task {
            await botStore.bootstrapIfNeeded()
            await botRoomStore.bootstrapIfNeeded()
            sessions = await ChatStore.shared.listSessions().filter { !$0.isChild }
            ViewModelCache.noteSessionsLoaded(sessions)
            let shareAlreadyHandled = shareCoordinator.bufferVersion > 0
            let workflowActive: Bool = {
                if case .idle = QuickActionWorkflow.shared.state { return false }
                return true
            }()
            let quickActionPending = quickActionRouter.newChatTrigger != consumedQuickActionTrigger || workflowActive
            shareLog.info("[Share] .task: hasPendingShare=\(shareCoordinator.hasPendingShare) sessions=\(sessions.count) bufferVersion=\(shareCoordinator.bufferVersion) shareAlreadyHandled=\(shareAlreadyHandled) quickActionPending=\(quickActionPending) workflowActive=\(workflowActive)")

            if let notificationTarget = NotificationNavigationStore.shared.takePending() {
                shareLog.info("[Share] .task: notification tap target=\(notificationTarget.prefix(8)) — overriding launch default")
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { openSession(notificationTarget) }
            } else if let sid = deepLink.pendingSessionId, !sid.isEmpty {
                openSession(sid)
                deepLink.pendingSessionId = nil
            } else if NotificationNavigationStore.shared.handledRecently {
                shareLog.info("[Share] .task: notification navigation just handled — skipping launch default")
            } else if quickActionPending {
                shareLog.info("[Share] .task: quick action pending — deferring launch to QuickActionRouter")
            } else if shareAlreadyHandled {
                shareLog.info("[Share] .task: share already handled by onChange — skipping launch default")
            } else if shareCoordinator.hasPendingShare {
                shareLog.info("[Share] .task: processing pending share")
                processPendingShare()
                shareLog.info("[Share] .task: buffer stored, bufferVersion=\(shareCoordinator.bufferVersion) buffer=\(shareCoordinator.pendingShareBuffer != nil)")
                let mainBotId = botStore.mainBot?.id ?? BotProfile.defaultMainId
                if let targetSession = await botStore.openOrCreateActiveSession(for: mainBotId) {
                    sessions = await ChatStore.shared.listSessions().filter { !$0.isChild }
                    ViewModelCache.noteSessionsLoaded(sessions)
                    shareCoordinator.setBufferTarget(targetSession.id)
                    shareLog.info("[Share] .task: cold launch — opening Main Bot session \(targetSession.id.prefix(16)) for share")
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) { openSession(targetSession.id) }
                }
            } else if CrashReporter.shared.shouldBypassSessionRestore {
                CrashReporter.shared.clearCrashLoopFlag()
                shareLog.warning("[Share] .task: crash-loop detected — skipping session restore, staying on Home")
            }
            didInitialLoad = true
            fetchAlarmsIfNeeded()
            await refreshRemoteDeviceSessions()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidFetchChanges)) { _ in
            Task { @MainActor in
                refreshSessionList()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatStoreDidReopen)) { _ in
            Task { @MainActor in
                await botStore.rebootstrapIfEmpty()
                await botRoomStore.reload()
                refreshSessionList()
            }
        }
        .onChange(of: sessions) { _ in
            rebuildSessionsByIdCache()
        }
        .onChange(of: selectedSessionId) { newValue in
            CrashBreadcrumbs.record("nav.select", detail: newValue.map { CrashBreadcrumbs.hash8($0) } ?? "none")
            AlwaysOnController.shared.chatSelectionChanged(to: newValue)
        }
        .onChange(of: navigationPath) { _ in
            CrashBreadcrumbs.record("nav", detail: "depth=\(navigationPath.count)")
            HangDetector.mark("nav depth=\(navigationPath.count)")
            NavDiag.observe(navigationPath, currentTarget: currentStackSessionId)
            if navigationPath.count > 1 {
                let ids = navigationPath.codable
                    .flatMap { try? JSONEncoder().encode($0) }
                    .map { String(decoding: $0, as: UTF8.self) } ?? "?"
                shareLog.warning("[NavStack] depth=\(navigationPath.count) top=\(currentStackSessionId ?? "nil") path=\(ids)")
            }
            let top = NavDiag.ids(navigationPath)?.last
            let outgoing = previousStackSessionId
            previousStackSessionId = top
            if let outgoing, outgoing != top {
                suspendNovaSessionForTransition(persistedSessionId(for: outgoing))
            }
            if let top {
                novaChatAppeared(top, isPushed: true)
            } else if navigationPath.isEmpty {
                AIChatViewModel.activeSessionId = nil
                AlwaysOnController.shared.chatSelectionChanged(to: nil)
                currentStackSessionId = nil
                selectedSessionId = nil
                dismissNovaKeyboard()
                scheduleOutgoingPreviewRefresh()
                if case .ensuringHome = QuickActionWorkflow.shared.state {
                    QuickActionWorkflow.shared.markHome()
                }
            }
            fetchAlarmsIfNeeded()
        }
        .onChange(of: shareCoordinator.hasPendingShare) { hasPending in
            if hasPending {
                let hadRecord = SharedContainerStore.loadPendingShare() != nil
                processPendingShare()
                if hadRecord {
                    if let foreground = foregroundShareSessionId, !Self.isNewSessionId(foreground) {
                        shareCoordinator.setBufferTarget(foreground)
                        shareLog.info("[Share] onChange: routing share into the foreground session \(foreground.prefix(16)) (no navigation needed)")
                    } else {
                        let mainBotId = botStore.mainBot?.id ?? BotProfile.defaultMainId
                        Task { @MainActor in
                            if let targetSession = await botStore.openOrCreateActiveSession(for: mainBotId) {
                                sessions = await ChatStore.shared.listSessions().filter { !$0.isChild }
                                ViewModelCache.noteSessionsLoaded(sessions)
                                shareCoordinator.setBufferTarget(targetSession.id)
                                shareLog.info("[Share] onChange: no real Bot session on screen — opening Main Bot session \(targetSession.id.prefix(16)) for share")
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) { openSession(targetSession.id) }
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: deepLink.showEnvironmentVariables) { show in
            if show {
                activeToolSheet = .settings
            }
        }
        .onChange(of: deepLink.showPermissions) { show in
            if show {
                activeToolSheet = .settings
            }
        }
        .onChange(of: deepLink.showAlarmList) { show in
            if show {
                showAlarmList = true
                deepLink.showAlarmList = false
            }
        }
        .onChange(of: deepLink.pendingSettingsTarget) { target in
            guard target != nil else { return }
            if activeToolSheet != .settings {
                activeToolSheet = .settings
            }
        }
        .onChange(of: deepLink.pendingRootfsManagement) { pending in
            if pending {
                activeToolSheet = .rootfsManagement
                deepLink.pendingRootfsManagement = false
            }
        }
        .onChange(of: deepLink.pendingSessionId) { sid in
            guard let sid, !sid.isEmpty else { return }
            openSession(sid)
            deepLink.pendingSessionId = nil
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { @MainActor in
                    await Task.yield()
                    guard scenePhase == .active else { return }
                    flushPendingBackgroundNavigation()
                    fetchAlarmsIfNeeded()
                    if #available(iOS 17.0, *) {
                        SyncCore.shared.isAppInBackground = false
                        Task { await MigrationEngine.shared.resumeIfSuspended(trigger: "foreground") }
                    }
                    #if DEBUG
                    IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "active")
                    #endif
                    if !searchFocused, navigationPath.isEmpty, selectedSessionId == nil {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil, from: nil, for: nil)
                    }
                }
            } else {
                if #available(iOS 17.0, *) {
                    SyncCore.shared.isAppInBackground = (phase != .active)
                }
            }
        }
    }

    // MARK: Stored state used by the extension files

    let syncLog = AppLogger(category: "RemoteSync")

    @FocusState var searchFocused: Bool
}
