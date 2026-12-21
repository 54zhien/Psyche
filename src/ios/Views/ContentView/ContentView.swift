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
//        SessionRow, SidebarSurfaces, SyncStatusIndicators
//    ContentView/Sheets/    BotEditorSheet, BotSegmentsSheet, SessionEditSheet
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
    /// Prefix for draft session IDs. Each new chat gets a unique suffix
    /// so SwiftUI's `.id()` correctly destroys old views and creates new ones.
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
    /// Subscribe to the router so changes to its `@Published` fields are
    /// observed by SwiftUI — without this, `onChange(of: router.newChatTrigger)`
    /// reads a static value and never fires after the view mounts. Quick
    /// Actions that arrive before this view's `.onReceive(.newChatRequested)`
    /// publisher is attached (typical cold-launch race) would otherwise be
    /// dropped.
    @ObservedObject private var quickActionRouter = QuickActionRouter.shared
    // [T-ios-ipad-sidebar-running-indicator-stale] Observe the activity /
    // concurrency trackers AT THE LIST LEVEL too (SessionRow already observes
    // them, but the #584 id-list ForEach reuses an already-materialized cell
    // for the running session and swallows the row's @ObservedObject change
    // when only the running flag flips — id list & resolved ChatSession value
    // are unchanged). Observing here re-evaluates the list body when
    // activeSessions / suspended flips, which regenerates each row's composite
    // diff key (see sessionRowKeys) so the ForEach can't skip re-materializing
    // the row whose running state changed.
    @ObservedObject var sidebarActivityTracker = SessionActivityTracker.shared
    /// WP-5: the Bot roster and multi-Bot rooms shown on Home.
    @ObservedObject var botStore = BotStore.shared
    @ObservedObject var botRoomStore = BotRoomStore.shared
    /// [T-sidebar-subagent-running] Is this conversation busy, by the same
    /// rule the composer uses (`AIChatView.isBusy`)?
    ///
    /// `SessionActivityTracker` only knows about a session's OWN agent loop.
    /// When a turn delegates to background sub agents the parent's loop ends
    /// while they work, so the row went back to looking idle even though the
    /// composer still showed Stop and results were still on their way. The two
    /// surfaces have to answer this the same way.
    /// [T-ios-listsessions-perf] Every session id currently running work, as
    /// ONE set built per body pass.
    ///
    /// This used to be two calls per row per body pass —
    /// `SessionActivityTracker.isActive(id)` plus
    /// `AgentJobRegistry.hasActiveChildren(parent: id)`, the latter of which
    /// scans the job registry for a matching parent. The CPU Profiler trace
    /// measured 8.4 G cycles in that pair alone (inside 28.6 G of total
    /// `erasedSessionRow` work), because the cost is O(rows x registry) on a
    /// path that re-runs whenever ANY tracked activity ticks.
    ///
    /// Both underlying properties are already materialised sets — the folder
    /// header aggregate in `sidebarGroups` computes exactly this union — so
    /// gathering them once per pass and letting each row do a hash lookup
    /// makes the row side O(1) and the pass O(rows + registry).
    ///
    /// Held as @State rather than recomputed per row: the two ForEach bodies
    /// that build rows would each pay the union again, which is the cost this
    /// removes. `sidebarGroups` already builds the same union for its folder
    /// aggregates and publishes it here (see `noteRunningSessionIds`), so the
    /// set costs nothing extra to maintain.
    @State private var runningSessionIds: Set<String> = []

    /// Publish the running-id set computed by the groups pass. Assigns only on
    /// a real change: Set == is O(n) but the sets are small, and an
    /// unconditional write would invalidate the sidebar on every activity tick
    /// even when nothing started or stopped.
    func noteRunningSessionIds(_ ids: Set<String>) {
        guard ids != runningSessionIds else { return }
        DispatchQueue.main.async { runningSessionIds = ids }
    }

    func sessionIsRunning(_ id: String) -> Bool {
        runningSessionIds.contains(id)
    }

    @State var sessions: [ChatSession] = []
    // WP-5 Bot presentations. The sheets themselves live in
    // BotSheetsModifier so ContentView.body keeps its type-check budget.
    @State var showBotEditor = false
    @State var editingBot: BotProfile? = nil
    @State var newBotInitiallyPrivate: Bool = false
    @State var segmentsSheetBot: BotProfile? = nil
    @State var deletingBot: BotProfile? = nil
    @State var activeHomeFilter: HomeFilterKind? = nil
    @State var isFilterBarExpanded: Bool = false
    @State var showNewRoomSheet: Bool = false
    @State var roomSettingsRoom: BotRoom? = nil
    @State var roomLastMessagePreviews: [String: String] = [:]
    /// [T-ios-session-list-equatable-jank] id → ChatSession lookup backing the
    /// home rows. Held in @State so reading it costs nothing per frame.
    @State var sessionsByIdCache: [String: ChatSession] = [:]
    @State var remoteDeviceSessions: [(device: SyncDevice, sessions: [ChatSession])] = []
    // showSettings consolidated into activeToolSheet (.settings)
    @State var showTerminal = false
    @State var showAlarmList = false
    @State var hasAlarms = false
    @State var activeToolSheet: ToolSheet?
    #if DEBUG
    // [debug] Keep the screen awake (disable the idle/auto-lock timer) while the
    // app is in the foreground. Memory-only on purpose — NOT persisted, so it
    // resets to off on every app launch. iOS automatically clears
    // `isIdleTimerDisabled` when the app leaves the foreground, so this is
    // re-applied on scenePhase == .active below; "foreground only" falls out for
    // free. Toggled from the DEBUG-only menu item in the Home settings menu.
    @State var keepScreenAwake = false
    #endif
    @StateObject private var browserPool = BrowserTabPool()
    @State var selectedSessionId: String?
    /// [T-ios-session-coldload-listsessions-block] Coalesces the delayed
    /// outgoing-session preview refresh so rapid session switching schedules
    /// one trailing listSessions() (after the incoming load settles) instead
    /// of stacking full scans onto the serialized ChatStore actor.
    @State var outgoingPreviewRefreshWork: DispatchWorkItem?
    // [T-ios-listsessions-refresh-coalesce] Serialize session-list refreshes so
    // the ~12 refresh call sites never run listSessions() concurrently. A second
    // request that lands while one is in flight sets `pending` and is served by a
    // single trailing run — instead of each site spawning its own Task and
    // assigning its own array snapshot (the memgraph showed 3 live [ChatSession]
    // arrays from concurrent refreshes). Combined with the ChatStore-side cache
    // (T-ios-listsessions-cache), a clean refresh now returns the same cached
    // array, so this mainly prevents redundant Task churn.
    @State var sessionRefreshInFlight = false
    @State var sessionRefreshPending = false
    /// [T-ios-listsessions-perf] When the last refresh FINISHED. The cooldown
    /// is measured from completion, not from the notification that triggered
    /// it — see `SessionRefreshScheduler`.
    @State var lastRefreshFinishedAt: Date?
    /// When the one outstanding cooldown run is due, or nil if none is
    /// pending; overlapping notifications coalesce onto it rather than
    /// stacking. A `Date` driving `.task(id:)` rather than a stored
    /// `DispatchWorkItem`: a work item held in @State keeps a heap closure
    /// that captures this whole view struct, which is the exact pattern
    /// behind the objectdestroy.NNTm use-after-free cluster (a stale
    /// ContentView copy destroyed during graph teardown — see
    /// [T-ios-crash-contextmenu-uaf]). `.task` is owned by the view graph
    /// and cancelled with it.
    @State var sessionRefreshCooldownDeadline: Date?
    /// Whether the initial session load has completed.
    @State var didInitialLoad = false

    /// Transient banner shown after a Force Sync action runs.
    @State var forceSyncToast: String? = nil

    // Search
    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    @State var searchText = ""
    /// Session IDs that matched the current search query (nil = no active filter).
    @State var searchMatchedIds: Set<String>?
    /// Per-session matched-content snippet for sessions whose match was on
    /// message body rather than title — surfaced in the row's subtitle slot
    /// in place of the generic `lastMessage` preview. Empty when no active
    /// search or for title-only matches. Mirrors Android
    /// `SessionListViewModel.searchSnippets` (commit 545d585).
    /// T-search-highlight 8edb74f2.
    @State var searchMatchSnippets: [String: String] = [:]
    @State var searchTask: Task<Void, Never>?
    /// The query as the search ran it — the rows highlight this, so a
    /// trailing space in the field does not stop the highlight.
    var searchQuery: String { searchText.trimmingCharacters(in: .whitespaces) }

    /// [T-home-pop-glass-stability] Keyboard reading for home's dock, updated
    /// only while home itself owns the keyboard by `HomeKeyboardBridge`.
    @State var homeKeyboardReading = HomeKeyboardReading.inactive
    /// [T-home-dock-keyboard-ownership] True only while the home screen itself
    /// owns the keyboard: the inline search field is focused (or just lost
    /// focus, kept for one keyboard-hide beat so the system avoidance animates
    /// the dock back down in sync). While a chat is pushed on top — even with
    /// its keyboard raised — home ignores the keyboard safe area, so its dock
    /// neither floats up under the chat nor follows the finger during an
    /// interactive swipe-back.
    @State var homeKeyboardLatch = false
    @State var homeKeyboardLatchRevision = 0
    /// Floating side-thread panel state, hosted above the Bot conversation page.
    @StateObject var sideThreadPanel = SideThreadPanelCoordinator()
    /// Navigation path for stack (compact) layout.
    @State var navigationPath = NavigationPath()
    /// The visible compact conversation, either the Nova root or a pushed chat.
    @State var currentStackSessionId: String?
    /// Outgoing pushed destination used to suspend its VM during a stack change.
    @State var previousStackSessionId: String?
    /// The real session ID after the displayed draft session is persisted.
    /// While set, the AIChatView for this session stays alive even though
    /// selectedSessionId may still be a draft ID.
    @State var newSessionRealId: String?
    /// The draft ID that owns the current new-session view.
    /// Used to redirect back when the user taps the real session row.
    @State var activeDraftId: String?

    /// Last `QuickActionRouter.newChatTrigger` value we've already routed.
    /// SwiftUI's `onChange` fires for transitions, not for initial values,
    /// so we use this to decide whether `onAppear` (or `onChange`) still
    /// owes a `handleNewChatRequest()` call.
    @State private var consumedQuickActionTrigger: Int = 0

    /// Set when `handleNewChatRequest()` had to pop the iPhone
    /// NavigationStack before it could open the new draft session.
    /// `onChange(of: navigationPath.count == 0)` watches this and
    /// dispatches the new-draft open once the pop has fully settled.
    @State var pendingNewChatAfterPop: Bool = false
    /// Pre-computed session id for the pending pop+open dance, so the
    /// id we hand to `QuickActionWorkflow.attachTargetSession` here
    /// matches the one `openSession` will use after the pop commits.
    @State var pendingNewChatTargetId: String? = nil

    /// [T-ios-bg-nav-push-watchdog] A `navigationPath` write that arrived while
    /// the app was NOT active, held back until it is.
    ///
    /// Four `.ips` reports (1.12(16) 03:58 + 04:09, 1.13(1) 19:28 + 20:04, all
    /// `WatchdogVisibility: Background`) share one main-thread stack:
    ///
    ///     NavigationStackCoordinator.update(to:from:navigationController:…)
    ///     → UIKitNavigationController.pushViewController(_:animated:)
    ///     → -[UINavigationController _immediatelyApplyViewControllers:…]
    ///     → -[UINavigationBar _redisplayItems]
    ///     → -[UIView(Hierarchy) layoutBelowIfNeeded]      ← synchronous, whole tree
    ///
    /// `_immediatelyApplyViewControllers` is the non-animated branch: it runs
    /// the pushed screen's ENTIRE first layout pass inline, with no yield point.
    /// The screen being pushed is always `AIChatView` (the sole
    /// `navigationDestination` below) — the heaviest view in the app — so that
    /// pass costs hundreds of ms even on a good day.
    ///
    /// The reports' CPU statistics show the main thread pinned at ~100% of one
    /// core for the whole window (10.230s of application CPU inside a 10.00s
    /// scene-update allowance; 5.309 / 5.643 / 5.517s inside the 5.0s
    /// terminate allowance — the "17% CPU" line is percent-of-six-cores). No
    /// other thread holds a lock; SwiftUI's AsyncRenderer is itself parked on
    /// `_MovableLockLock` waiting for the ViewGraph lock main holds. So this is
    /// a compute-bound main-thread stall, not a deadlock.
    ///
    /// While the agent loop runs backgrounded (`beginBackgroundTask("AgentLoop")`
    /// + silent-audio keep-alive), notification / deep-link / QuickAction /
    /// share routes can all still write `navigationPath`. Backgrounded, that
    /// push renders nothing a user can see, yet spends its full layout cost
    /// inside the 5s termination or 10s scene-update budget — and the process
    /// gets SIGKILL'd. (The 03:58 report's `procExitAbsTime` lines up exactly
    /// with the 04:09 report's `procLaunch`: killed, relaunched, and killed
    /// again 11 minutes later on the same path.)
    ///
    /// Deferring costs nothing: the destination is offscreen either way, and
    /// on foreground return the same layout runs with a full frame budget
    /// instead of against a watchdog clock.
    ///
    /// Carries the deferral instant so a stale request can be dropped rather
    /// than flushed — see `pendingBackgroundNavigationTTL`.
    @State var pendingBackgroundNavigation: (path: NavigationPath, deferredAt: Date)?

    /// [T-ios-bg-nav-push-watchdog] How long a deferred push stays valid.
    ///
    /// The gate above answers "don't push while backgrounded"; this answers
    /// "…but for how long is that push still what the user wants?". A push
    /// deferred at 02:00 by a background agent-loop notification is not a
    /// destination the user asked for when they open the app at 09:00 to
    /// glance at the session list — flushing it would yank them into an
    /// unrelated session with no action of theirs behind it. That is a
    /// navigation-semantics bug, not a crash, but it is the direct cost of the
    /// deferral this mechanism introduced, so it belongs here.
    ///
    /// 90s: the case worth honouring is "user taps a notification / deep link,
    /// app foregrounds, push lands" — that round trip is seconds, and even a
    /// slow cold launch with a rootfs warm-up stays well inside a minute.
    /// Anything older is the app having sat suspended, where the reopen is far
    /// more likely to be the user's own intent than a reply to that stale
    /// request. Deliberately much tighter than the 15-minute "latest session is
    /// stale, open a new one instead" heuristic further down: that one picks
    /// between two reasonable destinations, whereas this one decides whether to
    /// override where the user just chose to be.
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
        // [T-storage-session-cache] Sessions deleted from Settings › Storage:
        // drop them from the list now and close the conversation if it is one
        // of them, as deleting from the sidebar does. Settings is a sheet, so
        // on iPhone that conversation can be open underneath it.
        .onReceive(NotificationCenter.default.publisher(for: .sessionsDeletedElsewhere), perform: handleSessionsDeletedElsewhere)
        .onReceive(NotificationCenter.default.publisher(for: .newChatRequested)) { _ in
            handleNewChatRequest()
        }
        // Cold-launch belt-and-braces: a Home Screen Quick Action that
        // fires before `.onReceive(.newChatRequested)` is attached
        // (WindowGroup still mounting) would otherwise be lost. The
        // router bumps `newChatTrigger` whenever it handles a shortcut.
        //
        // `quickActionRouter` is an `@ObservedObject`, so SwiftUI re-runs
        // body on every bump and `onChange` actually fires. The
        // `consumedQuickActionTrigger` state below tracks the last value
        // we've already routed — on cold launch the router might bump to
        // 1 (or higher, if the user invokes shortcuts multiple times
        // before the WindowGroup mounts) BEFORE our `.onAppear` runs;
        // we therefore also check the initial value on appear and route
        // any unconsumed bumps then.
        .onChange(of: quickActionRouter.newChatTrigger) { newValue in
            guard newValue != consumedQuickActionTrigger else { return }
            consumedQuickActionTrigger = newValue
            handleNewChatRequest()
        }
        .onReceive(QuickActionWorkflow.shared.$state) { newState in
            // Workflow advanced to pendingDispatch (either same-runloop
            // because we were already home, or after markHome fired
            // from a navigation change). Open the new session now.
            if case .pendingDispatch = newState {
                // @Published sends before storing the new state.
                DispatchQueue.main.async { openSessionForPendingQuickAction() }
            }
        }
        .onAppear {
            if quickActionRouter.newChatTrigger != consumedQuickActionTrigger {
                consumedQuickActionTrigger = quickActionRouter.newChatTrigger
                // Defer one runloop so the NavigationStack body has a
                // chance to attach `$navigationPath` before we append to
                // it — otherwise the append on a freshly-mounted stack
                // can be lost.
                DispatchQueue.main.async {
                    handleNewChatRequest()
                }
            }
            // The Appearance language picker wrote "pendingSettingsReopen"
            // right before changing appLanguage, which forced the root
            // `.id(appLanguage)` rebuild that just dropped + re-mounted us.
            // Reopen the Settings sheet so the user lands back where they
            // were instead of stranded on the chat list. SettingsSheet's
            // own onAppear pushes the saved destination onto its navPath.
            if UserDefaults.standard.string(forKey: "pendingSettingsReopen") != nil {
                DispatchQueue.main.async {
                    activeToolSheet = .settings
                }
            }
            // [T-ios-bg-nav-push-watchdog] Backstop for the scenePhase flush.
            // `.onChange(of: scenePhase)` only fires on a TRANSITION, so a
            // deferral that happened before this view mounted — a cold launch
            // straight into the background, or a root remount (the
            // `.id(appLanguage)` rebuild above) — would leave the push stranded
            // with no later transition to release it. Deferred one runloop for
            // the same reason the quick-action path above is: the
            // NavigationStack must have attached `$navigationPath` first.
            DispatchQueue.main.async {
                flushPendingBackgroundNavigation()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionDidCreate)) { note in
            guard let newId = note.object as? String else { return }
            let noteDraftId = note.userInfo?["draftId"] as? String
            let shouldNavigate = note.userInfo?["navigate"] as? Bool == true
            // [T-ios-state-publish-offmain-crash] The store can post off-main.
            Task { @MainActor in
                handlePersistedDraft(newId, draftId: noteDraftId)
                if shouldNavigate { switchToSession(newId) }
            }
        }
        .onReceive(
            // Throttle (not debounce): session-list updates are infrequent (one
            // per agent tool round, seconds apart), but a long multi-tool task
            // emits a steady stream of them. `.debounce` was reset by every new
            // event, so during a continuously-running task the list NEVER
            // refreshed until the task fully stopped — the row stayed on its
            // stale preview ("No messages yet") the whole time. `.throttle`
            // fires the first event right away and then at most once per second,
            // so the preview keeps up with each tool round without thrashing
            // `listSessions`.
            NotificationCenter.default.publisher(for: .sessionDidUpdate)
            // [T-ios-listsessions-perf] This 1 s window is now only a cheap
            // pre-filter on the notification storm; the real floor on refresh
            // frequency is the completion-measured cooldown in
            // refreshSessionList (SessionRefreshScheduler).
                .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
        ) { _ in
            // [T-ios-state-publish-offmain-crash] force main-thread @State write
            Task { @MainActor in
                refreshSessionList()
            }
        }
        // [T-ios-listsessions-perf] The refresh cooldown timer. See
        // `sessionRefreshCooldownDeadline` for why this is a task keyed on a
        // Date rather than a stored DispatchWorkItem.
        .task(id: sessionRefreshCooldownDeadline) {
            guard let deadline = sessionRefreshCooldownDeadline else { return }
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            // [T-scroll-sync-defer] Clearing the deadline is itself a state
            // change that re-evaluates the home list; wait out a fling first.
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
        // [T-crash-breadcrumbs] Toolbar sheets and the terminal cover: which
        // one is up (an enum name), and when it goes away.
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
        // Something else is taking over the screen (an incoming share, a
        // WebApp deep link, a `.psychebak` opened from Files). iOS will not
        // present a second sheet from the same root while one is up, so a tool
        // sheet left open here silently swallows the new presentation — which
        // is exactly how opening a backup while sitting in Settings did
        // nothing at all. Clearing it lets the incoming content surface.
        // [T-applock-cover-bypass] Also tear down this view's own
        // fullScreenCovers, not just the tool sheet: the app-level lock posts
        // this notification the moment it engages, and a Settings / terminal
        // cover left up would sit above AppLockOverlay with live controls.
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
            // Seed / load the Bot roster and multi-Bot rooms before painting Home.
            await botStore.bootstrapIfNeeded()
            await botRoomStore.bootstrapIfNeeded()
            // [T-p1-delegate-task] Hidden child sessions never reach Home;
            // they are entered from their parent's helper block.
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
            // Stay on the Home Bot List on normal cold launch.
            didInitialLoad = true
            fetchAlarmsIfNeeded()
            await refreshRemoteDeviceSessions()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidFetchChanges)) { _ in
            // [T-ios-state-publish-offmain-crash] cloud-sync fetch fires off-main;
            // force the @State write onto the main thread.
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
        // [T-ios-session-list-equatable-jank] Keep the id→session lookup cache
        // in sync with `sessions`. Rebuilding here (on actual list mutation)
        // instead of per body-eval is what removes the per-frame Dictionary.==
        // / ChatSession.== diff from the scroll transaction.
        .onChange(of: sessions) { _ in
            rebuildSessionsByIdCache()
        }
        .onChange(of: selectedSessionId) { newValue in
            CrashBreadcrumbs.record("nav.select", detail: newValue.map { CrashBreadcrumbs.hash8($0) } ?? "none")
            AlwaysOnController.shared.chatSelectionChanged(to: newValue)
        }
        .onChange(of: navigationPath) { _ in
            // [T-crash-breadcrumbs] Record the depth above the Home root.
            CrashBreadcrumbs.record("nav", detail: "depth=\(navigationPath.count)")
            HangDetector.mark("nav depth=\(navigationPath.count)")
            // [T-nav-stack-diag] Every change, with the running sessions and
            // whether the app itself wrote this path (see NavDiag).
            NavDiag.observe(navigationPath, currentTarget: currentStackSessionId)
            // [T-nav-ghost-row-link] Record unexpected nested chat routes.
            if navigationPath.count > 1 {
                let ids = navigationPath.codable
                    .flatMap { try? JSONEncoder().encode($0) }
                    .map { String(decoding: $0, as: UTF8.self) } ?? "?"
                shareLog.warning("[NavStack] depth=\(navigationPath.count) top=\(currentStackSessionId ?? "nil") path=\(ids)")
            }
            let top = NavDiag.ids(navigationPath)?.last
            let outgoing = previousStackSessionId
            previousStackSessionId = top
            // [T-ios-stacknav-transition-attributegraph-race] Pause the
            // outgoing publisher while its hosting view is being removed.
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
        // Open the SettingsSheet whenever a deep link sets a settings
        // target. SettingsSheet itself reads `deepLink.pendingSettingsTarget`
        // in onAppear/onChange to push the right destination, then clears it.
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
            // Switch to the requested session if it exists in the loaded
            // list. If not loaded yet (cold launch with deep link), set
            // it now — the session-load path will pick it up once the
            // list refresh completes.
            openSession(sid)
            deepLink.pendingSessionId = nil
        }
        .onChange(of: scenePhase) { phase in
            // [T-ios-scenephase-active-sigkill] Defer ALL .active work off the
            // synchronous callback. Writing @Published (SyncCore.isAppInBackground)
            // here triggers objectWillChange → SwiftUI view invalidation in the
            // same runloop tick as the foreground view-graph re-evaluation → SIGTRAP.
            if phase == .active {
                Task { @MainActor in
                    await Task.yield()
                    // Guard against rapid bg→fg→bg: if scenePhase already
                    // changed back, skip the stale .active work.
                    guard scenePhase == .active else { return }
                    // [T-ios-bg-nav-push-watchdog] Commit any push that arrived
                    // while backgrounded. Runs here — after the `Task.yield()`
                    // that keeps .active work off the synchronous callback — so
                    // the pushed screen's first layout pass lands on its own
                    // runloop turn with a full frame budget, never inside the
                    // foreground-transition tick.
                    flushPendingBackgroundNavigation()
                    fetchAlarmsIfNeeded()
                    if #available(iOS 17.0, *) {
                        SyncCore.shared.isAppInBackground = false
                        // [T-icloud-migration-keeps-going] A migration that
                        // suspended (no progress for a window, or left
                        // suspended by an older build) picks up again on
                        // foreground instead of waiting for a cold launch.
                        // No-op unless suspended and idle.
                        Task { await MigrationEngine.shared.resumeIfSuspended(trigger: "foreground") }
                    }
                    #if DEBUG
                    IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "active")
                    #endif
                    // [T-home-fab-keyboard-inset] Defense-in-depth behind the
                    // structural .ignoresSafeArea immunity on the session lists:
                    // on foreground return with the HOME screen actually showing
                    // (no pushed chat on compact, no selected session on split —
                    // a split chat column may legitimately hold composer focus)
                    // and the inline search bar not focused, no responder is
                    // legitimate. Resign whatever UIKit resurrected during the
                    // background snapshot pass so its stale keyboard inset can't
                    // inflate the window's bottom safe area.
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
    //
    // Swift extensions cannot declare stored properties, so the state the
    // ContentView+*.swift files need is declared here, in the order it had
    // when ContentView was a single file.

    // Used by ContentView+RemoteSessions.swift.
    let syncLog = AppLogger(category: "RemoteSync")

    // Search field focus (shared with HomeBotListView).
    @FocusState var searchFocused: Bool
}
