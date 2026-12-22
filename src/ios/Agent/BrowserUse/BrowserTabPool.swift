import Foundation
import UIKit
import WebKit
import Combine
import os.log

private let logger = AppLogger(category: "BrowserTabPool")

@MainActor
final class BrowserTabPool: ObservableObject {
    static let maxTabs = 3

    #if DEBUG
    /// Debug-only weak reference for the debug server to access the active pool.
    static weak var debugInstance: BrowserTabPool?
    #endif

    /// How long an idle tab survives before its WKWebView is destroyed (seconds).
    static let idleTimeout: TimeInterval = 15 * 60  // 15 minutes

    /// How often to check for idle tabs (seconds).
    private static let idleCheckInterval: TimeInterval = 60

    struct Tab: Identifiable {
        let id: Int
        let manager: BrowserUseManager
        /// True while a browser action is executing on this tab AND through a 15-second grace window after it
        /// completes.
        var inUse: Bool = false
        /// Outstanding Task that will flip `inUse` back to false at the end of the current grace window.
        var graceExpiryTask: Task<Void, Never>? = nil
        /// When this tab was last actively used (action executed or released).
        var lastActivityDate: Date = Date()
    }

    /// Grace window kept after each action completes - see `Tab.inUse`.
    static let postActionGraceSeconds: TimeInterval = 15

    /// URLs saved from evicted tabs, keyed by tab ID, for restoration on next use.
    private var savedURLs: [Int: String] = [:]

    /// Tab IDs that the registry preempted while still inUse.
    private var preemptedTabIds: Set<Int> = []

    // MARK: - Per-tab serialization (T-browser-use-per-tab-serial-ios)

    /// Tail of each tab id's serial chain.
    private var tabSerialChains: [Int: (token: UInt64, task: Task<Void, Never>)] = [:]
    private var nextSerialToken: UInt64 = 0

    /// Psyche#245.
    private var inFlightAborts: [Int: (token: UInt64, abort: () -> Void)] = [:]

    /// Max time a browser_use call waits to acquire a tab id's serial slot, i.e. for the in-flight
    /// operation on that same tab to finish.
    private static let serialWaitTimeout: TimeInterval = 20

    @Published var tabs: [Tab] = []
    /// tab id → owner session id (the agent that opened / last drove it).
    private(set) var tabOwner: [Int: String] = [:]
    /// owner session id → the tab it acted on most recently.
    private var lastTabByOwner: [String: Int] = [:]

    /// The tab an implicit-tab action from `owner` should default to.
    // MARK: Ownership (T-browser-agent-isolation)

    /// Tabs an agent may open at once; the chat itself keeps `maxTabs`.
    static let agentTabQuota = 2
    /// Absolute pool ceiling while agents run (the registry's global cap and memory-pressure reclaim still
    /// apply on top).
    static let maxTabsWithAgents = 6

    /// The chat that owns this pool, or a human (nil) - full access.
    private func isPrivileged(_ owner: String?) -> Bool {
        owner == nil || owner == sessionId
    }

    private func agentOwners() -> Set<String> {
        Set(tabOwner.values).subtracting([sessionId ?? ""])
    }

    /// Pool ceiling right now: 3 alone, +2 per active agent, capped at 6.
    func effectiveMaxTabs(requestingOwner: String?) -> Int {
        var owners = agentOwners()
        if let o = requestingOwner, !isPrivileged(o) { owners.insert(o) }
        return owners.isEmpty ? Self.maxTabs : min(Self.maxTabs + Self.agentTabQuota * owners.count, Self.maxTabsWithAgents)
    }

    /// True when `owner` (an agent) may act on `tabId`.
    private func mayUse(tabId: Int, owner: String?) -> Bool {
        if isPrivileged(owner) { return true }
        return tabOwner[tabId] == owner
    }

    private func notYourTabError(_ tabId: Int, owner: String) -> BrowserActionResult {
        let mine = tabIds(ownedBy: owner)
        let hint = mine.isEmpty ? "open one with action: new_tab" : "use your own tab id(s) \(mine.map(String.init).joined(separator: ", ")) or action: new_tab"
        return .error("Tab \(tabId) belongs to another agent or to the main chat and cannot be used from here — \(hint). list_tabs shows only your tabs.")
    }

    /// Close every tab an agent owns and forget its bookkeeping.
    func releaseTabs(owner: String) {
        let mine = tabIds(ownedBy: owner)
        for id in mine { _ = closeTab(id: id) }
        lastTabByOwner.removeValue(forKey: owner)
        if !mine.isEmpty { logger.info("[agent] released \(mine.count) tab(s) of owner \(owner.prefix(8))") }
    }

    private func preferredTab(for owner: String?) -> Int? {
        guard let owner, let id = lastTabByOwner[owner], tabs.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Tabs currently attributed to `owner`.
    func tabIds(ownedBy owner: String) -> [Int] {
        tabOwner.compactMap { (id, tabOwnerId) in
            (tabOwnerId == owner && tabs.contains(where: { $0.id == id })) ? id : nil
        }.sorted()
    }

    /// Forget ownership bookkeeping for a tab leaving the pool (closed, evicted, preempted or rebuilt).
    private func forgetOwnership(of id: Int) {
        tabOwner.removeValue(forKey: id)
        for (o, t) in lastTabByOwner where t == id { lastTabByOwner.removeValue(forKey: o) }
    }

    @Published var selectedTabId: Int = 0 {
        didSet { rebindLoadingObservation() }
    }
    /// The GLOBAL default profile (Browser Settings / psyche-config), as this pool last read it from
    /// UserDefaults.
    @Published var userAgentProfile: UserAgentProfile = .mobileSafari
    @Published var customUserAgentString: String = ""

    /// Global custom viewport.
    @Published var customViewportWidth: Int = 0
    @Published var customViewportHeight: Int = 0

    /// Per-session viewport override set via the `set_viewport` action.
    @Published private(set) var sessionViewportWidth: Int = 0
    @Published private(set) var sessionViewportHeight: Int = 0

    // MARK: - UA Defaults Keys
    private static let uaProfileKey = "BrowserUserAgentProfile"
    private static let uaCustomStringKey = "BrowserCustomUserAgentString"

    // MARK: - Viewport Defaults Keys (global)
    private static let viewportWidthKey = "BrowserCustomViewportWidth"
    private static let viewportHeightKey = "BrowserCustomViewportHeight"

    /// Session ID for disk persistence.
    var sessionId: String? {
        didSet {
            if let sessionId, sessionId != oldValue {
                loadPersistedURLs()
            }
        }
    }

    /// Timer that periodically evicts idle tabs.
    private var idleTimer: Timer?
    private var loadingObservation: AnyCancellable?

    /// Whether the active tab's webview is currently loading a page.
    @Published var isBrowserLoading: Bool = false

    /// Whether the agent is actively executing a browser action on any tab.
    var isAgentBrowsing: Bool {
        tabs.contains { $0.inUse }
    }

    /// The manager for the currently selected UI tab.
    var activeManager: BrowserUseManager? {
        tabs.first { $0.id == selectedTabId }?.manager
    }

    /// True when any tab is mid-navigation - used by the per-tool-call stop button to decide whether there
    /// is a browser load worth cancelling.
    var hasLoadingTab: Bool {
        tabs.contains { $0.manager.isLoading }
    }

    /// Stop in-flight page loads on every tab.
    @discardableResult
    func stopAllLoading() -> Int {
        var stopped = 0
        for tab in tabs where tab.manager.isLoading {
            tab.manager.stopLoading()
            stopped += 1
        }
        return stopped
    }

    init() {
        syncGlobalDefaultsFromStore()
        startIdleTimer()
        BrowserTabPoolRegistry.shared.register(self)
        #if DEBUG
        Self.debugInstance = self
        #endif
    }

    deinit {
        idleTimer?.invalidate()
    }

    /// Re-subscribe to the active manager's `isLoading` so `isBrowserLoading` stays in sync.
    private func rebindLoadingObservation() {
        loadingObservation?.cancel()
        guard let mgr = activeManager else {
            isBrowserLoading = false
            return
        }
        isBrowserLoading = mgr.isLoading
        loadingObservation = mgr.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in
                self?.isBrowserLoading = loading
            }
    }

    // MARK: - Tab Lifecycle

    /// Acquire or create a tab for agent use.
    func acquireTab() -> Int {
        if let idx = tabs.firstIndex(where: { $0.id == 0 }) {
            tabs[idx].inUse = true
            tabs[idx].lastActivityDate = Date()
            return 0
        }
        BrowserTabPoolRegistry.shared.requestSlot(for: self)
        let manager = makeManager()
        let tab = Tab(id: 0, manager: manager, inUse: true)
        tabs.append(tab)
        selectedTabId = 0
        restoreSavedURL(for: 0, manager: manager)
        logger.info("Created tab 0")
        return 0
    }

    /// Ensure tab 0 exists for UI display without marking it as agent-busy.
    func ensureTabForUI() {
        if !tabs.contains(where: { $0.id == 0 }) {
            guard BrowserTabPoolRegistry.shared.requestSlot(for: self) else {
                logger.info("Skipping UI prefetch tab — global cap reached and no idle siblings to evict")
                return
            }
            let manager = makeManager()
            let tab = Tab(id: 0, manager: manager, inUse: false)
            tabs.append(tab)
            selectedTabId = 0
            restoreSavedURL(for: 0, manager: manager)
            logger.info("Created tab 0 for UI")
        }
    }

    /// Create a new tab (up to maxTabs).
    func newTab(url: String? = nil, owner: String? = nil) -> BrowserActionResult {
        if let owner, !isPrivileged(owner) {
            let mine = tabIds(ownedBy: owner)
            if mine.count >= Self.agentTabQuota {
                return .error("You already have \(mine.count) tab(s) (limit \(Self.agentTabQuota) per agent). Reuse tab id(s) \(mine.map(String.init).joined(separator: ", ")) — navigate them to the next page — or close_tab one of yours first.")
            }
        }
        let ceiling = effectiveMaxTabs(requestingOwner: owner)
        guard tabs.count < ceiling else {
            return isPrivileged(owner)
                ? .error("Maximum of \(ceiling) tabs reached. Close a tab first with close_tab.")
                : .error("The browser is at its tab limit right now (\(ceiling)). Reuse one of your own tabs, or close_tab one of yours and retry.")
        }
        guard BrowserTabPoolRegistry.shared.requestSlot(for: self) else {
            return .error("Browser memory cap reached across all sessions (\(BrowserTabPoolRegistry.globalTabCap) tabs). Close a tab here or in another session first.")
        }
        let nextId = (tabs.map(\.id).max() ?? -1) + 1
        tabOwner.removeValue(forKey: nextId)
        for (o, t) in lastTabByOwner where t == nextId { lastTabByOwner.removeValue(forKey: o) }
        let manager = makeManager()
        let tab = Tab(id: nextId, manager: manager, inUse: true)
        tabs.append(tab)
        selectedTabId = nextId
        if let owner { tabOwner[nextId] = owner; lastTabByOwner[owner] = nextId }
        let trimmedUrl = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let loadUrl = trimmedUrl, !loadUrl.isEmpty {
            manager.loadURL(loadUrl)
        } else {
            restoreSavedURL(for: nextId, manager: manager)
        }
        logger.info("Created new tab \(nextId), total: \(self.tabs.count)")
        let urlSuffix = (trimmedUrl?.isEmpty == false) ? " at \(trimmedUrl!)" : ""
        return BrowserActionResult(
            text: "Opened new tab \(nextId)\(urlSuffix). You now have \(tabs.count) tab(s). Use tab_id: \(nextId) to target this tab.",
            tabId: nextId)
    }

    /// Open a URL in a new tab, or in the current tab if at max capacity.
    func openURL(_ url: URL) {
        if tabs.count < Self.maxTabs {
            _ = newTab()
            activeManager?.loadURL(url.absoluteString)
        } else {
            touchActivity()
            activeManager?.loadURL(url.absoluteString)
        }
    }

    /// Create a new tab using a pre-built WKWebViewConfiguration (for window.open / OAuth popups).
    @discardableResult
    func openWithConfiguration(_ configuration: WKWebViewConfiguration, url: URL?) -> WKWebView? {
        guard tabs.count < Self.maxTabs else {
            if let url {
                activeManager?.loadURL(url.absoluteString)
            }
            return nil
        }
        guard BrowserTabPoolRegistry.shared.requestSlot(for: self) else {
            logger.info("Suppressing window.open popup — global tab cap reached")
            if let url {
                activeManager?.loadURL(url.absoluteString)
            }
            return nil
        }
        let nextId = (tabs.map(\.id).max() ?? -1) + 1
        syncGlobalDefaultsFromStore()
        let ua = resolvedUserAgentString()
        let vp = resolvedViewportSize()
        let manager = BrowserUseManager(profile: userAgentProfile, customString: ua,
                                        configuration: configuration,
                                        viewportWidth: vp.width, viewportHeight: vp.height)
        wireManager(manager)
        let tab = Tab(id: nextId, manager: manager, inUse: false)
        tabs.append(tab)
        selectedTabId = nextId
        logger.info("Created popup tab \(nextId) via window.open, total: \(self.tabs.count)")
        return manager.webView
    }

    /// Close the tab that owns the given WKWebView (called when window.close() fires).
    func closeWebView(_ webView: WKWebView) {
        if let tab = tabs.first(where: { $0.manager.webView === webView }) {
            _ = closeTab(id: tab.id)
        }
    }

    /// Close a specific tab and remove its WKWebView.
    func closeTab(id: Int) -> BrowserActionResult {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else {
            return .error("No tab with id \(id)")
        }
        savedURLs.removeValue(forKey: id)
        tabs.remove(at: idx)
        forgetOwnership(of: id)
        logger.info("Closed tab \(id), remaining: \(self.tabs.count)")

        if selectedTabId == id {
            selectedTabId = tabs.first?.id ?? 0
        }

        persistURLs()
        return BrowserActionResult(text: "Closed tab \(id). \(tabs.count) tab(s) remaining.")
    }

    /// List all open tabs with their URLs and titles.
    func listTabs(owner: String? = nil) -> BrowserActionResult {
        let visible = isPrivileged(owner) ? tabs : tabs.filter { tabOwner[$0.id] == owner }
        if visible.isEmpty {
            return BrowserActionResult(text: isPrivileged(owner)
                ? "No tabs open."
                : "You have no tabs yet (limit \(Self.agentTabQuota) per agent). Open one with action: new_tab, or just navigate.")
        }
        var lines: [String] = [isPrivileged(owner) ? "Open tabs:" : "Your tabs (\(visible.count)/\(Self.agentTabQuota)):"]
        for tab in visible {
            let url = tab.manager.currentURL.isEmpty ? "(blank)" : tab.manager.currentURL
            let title = tab.manager.pageTitle.isEmpty ? "(untitled)" : tab.manager.pageTitle
            let marker = isPrivileged(owner) && tab.id == selectedTabId ? " *" : ""
            let ownerTag = isPrivileged(owner)
                ? (tabOwner[tab.id].flatMap { $0 == sessionId ? nil : " [agent \($0.prefix(8))]" } ?? "")
                : ""
            lines.append("  Tab \(tab.id): \(title) — \(url)\(marker)\(ownerTag)")
        }
        return BrowserActionResult(text: lines.joined(separator: "\n"))
    }

    /// Acquire the serial slot for `tabId`, waiting at most `serialWaitTimeout` for the previous operation
    /// on that tab to finish.
    private func acquireSerialSlot(tabId: Int) async -> (() -> Void)? {
        let predecessor = tabSerialChains[tabId]?.task

        let token = nextSerialToken
        nextSerialToken &+= 1

        final class GateBox: @unchecked Sendable {
            private var lock = os_unfair_lock()
            private var resume: (() -> Void)?
            private var preFired = false

            /// Called by `release()`.
            func signal() {
                os_unfair_lock_lock(&lock)
                if let r = resume {
                    resume = nil
                    os_unfair_lock_unlock(&lock)
                    r()
                } else {
                    preFired = true
                    os_unfair_lock_unlock(&lock)
                }
            }

            /// Called from the gate Task once `withCheckedContinuation` hands it the resume closure.
            func install(_ r: @escaping () -> Void) {
                os_unfair_lock_lock(&lock)
                if preFired {
                    os_unfair_lock_unlock(&lock)
                    r()
                } else {
                    resume = r
                    os_unfair_lock_unlock(&lock)
                }
            }
        }
        let gateBox = GateBox()
        let gate = Task<Void, Never> {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                gateBox.install { cont.resume() }
            }
        }
        tabSerialChains[tabId] = (token, gate)

        var released = false
        let release: () -> Void = { [weak self] in
            guard !released else { return }
            released = true
            gateBox.signal()
            Task { @MainActor in
                guard let self else { return }
                if self.tabSerialChains[tabId]?.token == token {
                    self.tabSerialChains.removeValue(forKey: tabId)
                }
            }
        }

        guard let predecessor else {
            return release
        }

        let waited = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask { await predecessor.value; return true }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.serialWaitTimeout * 1_000_000_000))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        if waited {
            return release
        } else {
            logger.warning("[SerialDiag] tab \(tabId): serial-wait timed out after \(Int(Self.serialWaitTimeout))s — chaining own gate behind predecessor, returning open-new-tab guidance")
            released = true
            Task { @MainActor [weak self] in
                await predecessor.value
                gateBox.signal()
                guard let self else { return }
                if self.tabSerialChains[tabId]?.token == token {
                    self.tabSerialChains.removeValue(forKey: tabId)
                }
            }
            return nil
        }
    }

    /// Execute a browser action on the specified tab (or default tab 0).
    func execute(
        action input: BrowserActionInput,
        singleTab: Bool = false,
        owner: String? = nil
    ) async throws -> BrowserActionResult {
        let diagId = BrowserResourceMonitor.shared.actionWillStart(
            action: input.action.rawValue,
            url: input.url,
            tabId: input.tabId
        )
        do {
            let result = try await executeInner(action: input, singleTab: singleTab, owner: owner)
            BrowserResourceMonitor.shared.actionDidFinish(
                diagId,
                success: result.success,
                error: result.success ? nil : result.text
            )
            return result
        } catch {
            BrowserResourceMonitor.shared.actionDidFinish(
                diagId,
                success: false,
                error: "throw: \(error.localizedDescription)"
            )
            throw error
        }
    }

    private func executeInner(
        action input: BrowserActionInput,
        singleTab: Bool,
        owner: String?
    ) async throws -> BrowserActionResult {
        let poolStart = CFAbsoluteTimeGetCurrent()
        let implicitDefault = preferredTab(for: owner) ?? selectedTabId
        logger.info("[PoolTiming] enter action=\(input.action.rawValue) tab_id=\(input.tabId.map(String.init) ?? "nil") singleTab=\(singleTab)")

        switch input.action {
        case .newTab:
            return newTab(url: input.url, owner: owner)
        case .closeTab:
            let tabId = input.tabId ?? implicitDefault
            if let owner, !mayUse(tabId: tabId, owner: owner) { return notYourTabError(tabId, owner: owner) }
            return closeTab(id: tabId)
        case .listTabs:
            return listTabs(owner: owner)
        default:
            break
        }

        if input.action == .setUserAgent, input.userAgent == nil {
            return .error(UserAgentProfile.invalidArgumentMessage(raw: input.userAgentRaw))
        }

        // Determine which tab to target.
        // Always go through ensureDefaultTab() when no tabs exist, even if
        // the model explicitly sends tab_id: 0 (which makes input.tabId non-nil).
        //
        // `explicitTabId`: did the model pin a specific tab? When it did NOT and
        // two such calls run concurrently (TaskGroup), both would otherwise land
        // on the SAME default tab and stomp / serialize-into-a-near-deadlock.
        // For an implicit-tab content action, if the default tab is already busy
        // with a sibling op AND we can still open another tab, give this call its
        // own fresh tab so the two navigates run in parallel and produce two tabs
        // (T-browser-use-per-tab-serial-ios — user's "should create two tabs, not
        // deadlock"). Only same explicit tab_id gets serialized below.
        let explicitTabId = input.tabId != nil
        let isOpenPageAction = (input.action == .navigate)
        let targetId: Int
        var reusedTabSwitch: (tabId: Int, oldURL: String)? = nil
        if let requestedId = input.tabId, tabs.contains(where: { $0.id == requestedId }) {
            if let owner, !mayUse(tabId: requestedId, owner: owner) {
                return notYourTabError(requestedId, owner: owner)
            }
            targetId = requestedId
        } else if let requestedId = input.tabId, !tabs.isEmpty || requestedId != 0 {
            if preemptedTabIds.remove(requestedId) != nil {
                return .error("Browser tab \(requestedId) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
            }
            return .error("No tab with id \(requestedId). Use list_tabs to see open tabs.")
        } else if let owner, !isPrivileged(owner), !explicitTabId {
            if let own = preferredTab(for: owner), mayUse(tabId: own, owner: owner) {
                targetId = own
            } else if let free = tabs.first(where: { !$0.inUse && tabOwner[$0.id] == owner }) {
                targetId = free.id
            } else {
                let created = newTab(url: nil, owner: owner)
                guard let id = created.tabId else { return created }
                targetId = id
            }
        } else if !isOpenPageAction {
            let probe = input.tabId ?? implicitDefault
            if preemptedTabIds.remove(probe) != nil {
                return .error("Browser tab \(probe) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
            }
            targetId = tabs.contains(where: { $0.id == implicitDefault })
                ? implicitDefault
                : ensureDefaultTab()
        } else {
            let probe = input.tabId ?? 0
            if preemptedTabIds.remove(probe) != nil {
                return .error("Browser tab \(probe) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
            }
            if singleTab {
                targetId = tabs.contains(where: { $0.id == implicitDefault })
                    ? implicitDefault
                    : ensureDefaultTab()
            } else if !explicitTabId {
                if let freeTab = tabs.first(where: { t in
                    !t.inUse && (owner == nil || tabOwner[t.id] == nil || tabOwner[t.id] == owner)
                }) {
                    targetId = freeTab.id
                    let oldURL = freeTab.manager.currentURL
                    if !oldURL.isEmpty, oldURL != "about:blank",
                       let newURL = input.url, oldURL != newURL {
                        reusedTabSwitch = (tabId: freeTab.id, oldURL: oldURL)
                    }
                } else if tabs.count < effectiveMaxTabs(requestingOwner: owner),
                          BrowserTabPoolRegistry.shared.requestSlot(for: self) {
                    let nextId = (tabs.map(\.id).max() ?? -1) + 1
                    let manager = makeManager()
                    tabs.append(Tab(id: nextId, manager: manager, inUse: true))
                    restoreSavedURL(for: nextId, manager: manager)
                    logger.info("[SerialDiag] implicit-tab action — all existing tabs inUse (action/grace), fanned out to fresh tab \(nextId)")
                    targetId = nextId
                } else {
                    targetId = ensureDefaultTab()
                }
            } else {
                targetId = ensureDefaultTab()
            }
        }
        if let owner, !isPrivileged(owner), let tabOwnerId = tabOwner[targetId], tabOwnerId != owner {
            return notYourTabError(targetId, owner: owner)
        }
        if preemptedTabIds.remove(targetId) != nil {
            return .error("Browser tab \(targetId) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
        }
        guard let idx = tabs.firstIndex(where: { $0.id == targetId }) else {
            return .error("No tab with id \(targetId). Use list_tabs to see open tabs.")
        }

        let tabResolvedMs = Int((CFAbsoluteTimeGetCurrent() - poolStart) * 1000)
        logger.info("[PoolTiming] tab_resolved elapsed=\(tabResolvedMs)ms targetId=\(targetId) action=\(input.action.rawValue)")

        tabs[idx].inUse = true
        tabs[idx].graceExpiryTask?.cancel()
        tabs[idx].graceExpiryTask = nil
        tabs[idx].lastActivityDate = Date()
        if isPrivileged(owner) { selectedTabId = targetId }
        if let owner {
            lastTabByOwner[owner] = targetId
            if tabOwner[targetId] == nil { tabOwner[targetId] = owner }
        }
        defer {
            if let i = tabs.firstIndex(where: { $0.id == targetId }) {
                tabs[i].lastActivityDate = Date()
                armPostActionGrace(tabId: targetId)
            }
        }

        if input.action == .setViewport {
            if input.viewportReset == true {
                resetSessionViewport()
                let vp = resolvedViewportSize()
                return BrowserActionResult(
                    text: "Viewport reset to default (\(vp.width)x\(vp.height))"
                )
            }
            guard let w = input.viewportWidth, let h = input.viewportHeight,
                  w > 0, h > 0 else {
                return .error("set_viewport requires positive viewport_width and viewport_height, or reset=true")
            }
            setSessionViewport(width: w, height: h)
            return BrowserActionResult(
                text: "Viewport set to \(w)x\(h) for this session"
            )
        }

        let serialWaitStart = CFAbsoluteTimeGetCurrent()
        guard let releaseSerialSlot = await acquireSerialSlot(tabId: targetId) else {
            let serialWaitMs = Int((CFAbsoluteTimeGetCurrent() - serialWaitStart) * 1000)
            logger.info("[PoolTiming] serial_slot_timeout elapsed=\(serialWaitMs)ms tab=\(targetId) action=\(input.action.rawValue)")
            return .error(AppLocalized("Multiple actions are operating on browser tab \(targetId) at the same time and it could not be acquired in time. Open a new tab (action: new_tab, or pass a different tab_id) and retry this action there so it can run in parallel."))
        }
        let serialAcquiredMs = Int((CFAbsoluteTimeGetCurrent() - serialWaitStart) * 1000)
        if serialAcquiredMs > 100 {
            logger.info("[PoolTiming] serial_slot_waited elapsed=\(serialAcquiredMs)ms tab=\(targetId)")
        }
        defer { releaseSerialSlot() }

        guard let liveIdx = tabs.firstIndex(where: { $0.id == targetId }) else {
            return .error("No tab with id \(targetId). Use list_tabs to see open tabs.")
        }

        let manager = tabs[liveIdx].manager

        if input.action == .setUserAgent, let profile = input.userAgent {
            return setUserAgent(profile, onTab: targetId, manager: manager)
        }
        let managerStart = CFAbsoluteTimeGetCurrent()
        logger.info("[PoolTiming] manager_execute_start elapsed=\(Int((managerStart - poolStart) * 1000))ms tab=\(targetId) action=\(input.action.rawValue)")
        let result: BrowserActionResult
        do {
            var r = try await withDeadOnTimeout(
                targetId: targetId,
                action: input.action.rawValue,
                url: input.url ?? manager.currentURL
            ) {
                try await manager.execute(action: input, callerSessionId: owner ?? self.sessionId)
            }
            let managerMs = Int((CFAbsoluteTimeGetCurrent() - managerStart) * 1000)
            logger.info("[PoolTiming] manager_execute_done elapsed=\(managerMs)ms tab=\(targetId) action=\(input.action.rawValue)")
            if preemptedTabIds.remove(targetId) != nil {
                return .error("Browser tab \(targetId) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
            }
            let pageURL = manager.webView.url?.absoluteString ?? manager.currentURL
            if !pageURL.isEmpty {
                r.pageURL = pageURL
            }
            if let sw = reusedTabSwitch, sw.tabId == targetId, r.success {
                r.text = "[Note] Reused existing tab \(targetId): it previously showed \(sw.oldURL) and has now been navigated to the new URL. Any earlier content on tab \(targetId) is gone; use tab_id \(targetId) to operate on THIS page.\n" + r.text
            }
            if let dialogReport = manager.drainInterceptedDialogReport() {
                r.text = dialogReport + r.text
            }
            result = Self.stampTabId(r, targetId: targetId)
        } catch let dead as ActionDeadTimeout {
            let elapsed = Int(CFAbsoluteTimeGetCurrent() - managerStart)
            let deadTabDialogReport = manager.drainInterceptedDialogReport()
            let (newId, deadURL) = rebuildDeadTab(oldId: targetId)
            logger.warning("[PoolTiming] action_DEAD elapsed=\(elapsed)s tab=\(targetId) action=\(input.action.rawValue) abortedByCaller=\(dead.abortedByCaller) → rebuilt as tab \(newId)")
            let urlPart = deadURL.isEmpty ? "" : " while on \(deadURL)"
            let ranFor = dead.abortedByCaller ? elapsed : Int(Self.actionDeadTimeout)
            var msg = "Browser tab \(targetId) became unresponsive: the '\(input.action.rawValue)' action ran for over \(ranFor)s without completing\(urlPart) — its web page most likely wedged (an infinite script, a never-completing navigation, or a background-suspended renderer). The tab could not be recovered and was closed. A fresh tab (id \(newId)) has been opened for you. To continue, retry on tab_id \(newId)"
            if !deadURL.isEmpty { msg += " (e.g. navigate it to \(deadURL) again, or take a different approach if that page keeps hanging)" }
            msg += "."
            var r = BrowserActionResult(text: deadTabDialogReport.map { $0 + msg } ?? msg,
                                        success: false, tabId: newId)
            r.pageURL = deadURL.isEmpty ? nil : deadURL
            return r
        } catch {
            if preemptedTabIds.remove(targetId) != nil {
                return .error("Browser tab \(targetId) was reclaimed under memory pressure (another session needed the slot). Please retry — the page URL has been saved and will be restored.")
            }
            throw error
        }
        persistURLs()
        let totalMs = Int((CFAbsoluteTimeGetCurrent() - poolStart) * 1000)
        logger.info("[PoolTiming] total elapsed=\(totalMs)ms tab=\(targetId) action=\(input.action.rawValue) success=\(result.success)")
        return result
    }

    /// Hard ceiling for a single browser action.
    #if DEBUG
    /// Test override so device tests can trip the dead-tab path without waiting the full 300s.
    static var actionDeadTimeoutOverride: TimeInterval?
    static var actionDeadTimeout: TimeInterval { actionDeadTimeoutOverride ?? 300 }
    #else
    static let actionDeadTimeout: TimeInterval = 300
    #endif

    /// Thrown internally by `withDeadOnTimeout` when the wall clock elapses, or when the action is aborted
    /// from outside (`abortedByCaller`: the awaiting task was cancelled, or `abortAndRebuildTab` fired).
    private struct ActionDeadTimeout: Error {
        var abortedByCaller = false
    }

    /// One-shot race arbiter: exactly one of {operation completes, timer fires} resumes the awaiting
    /// continuation; the other's `finish` is dropped.
    private final class RaceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var cont: CheckedContinuation<BrowserActionResult, Error>?
        private var pending: Result<BrowserActionResult, Error>?
        var onFinish: (() -> Void)?

        func attach(_ c: CheckedContinuation<BrowserActionResult, Error>) {
            lock.lock()
            if let p = pending {
                lock.unlock(); c.resume(with: p); return
            }
            cont = c
            lock.unlock()
        }

        func finish(_ result: Result<BrowserActionResult, Error>) {
            lock.lock()
            if done { lock.unlock(); return }
            done = true
            let c = cont; cont = nil
            if c == nil { pending = result }
            let cleanup = onFinish; onFinish = nil
            lock.unlock()
            cleanup?()
            c?.resume(with: result)
        }
    }

    /// Run `operation` with a wall-clock deadline.
    private func withDeadOnTimeout(
        targetId: Int,
        action: String,
        url: String,
        _ operation: @escaping () async throws -> BrowserActionResult
    ) async throws -> BrowserActionResult {
        let start = CFAbsoluteTimeGetCurrent()
        let deadline = Self.actionDeadTimeout
        logger.info("[DeadTimeout] armed deadline=\(Int(deadline))s tab=\(targetId) action=\(action)")
        try Task.checkCancellation()
        let box = RaceBox()
        let opTask = Task {
            do { let r = try await operation(); box.finish(.success(r)) }
            catch { box.finish(.failure(error)) }
        }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + deadline)
        timer.setEventHandler {
            logger.warning("[DeadTimeout] FIRED tab=\(targetId) action=\(action)")
            box.finish(.failure(ActionDeadTimeout()))
        }
        timer.resume()
        box.onFinish = { timer.cancel(); opTask.cancel() }

        let abortToken = nextSerialToken
        nextSerialToken &+= 1
        let abort: @Sendable () -> Void = {
            logger.warning("[DeadTimeout] ABORTED by caller tab=\(targetId) action=\(action)")
            box.finish(.failure(ActionDeadTimeout(abortedByCaller: true)))
        }
        inFlightAborts[targetId] = (abortToken, abort)
        defer {
            if inFlightAborts[targetId]?.token == abortToken {
                inFlightAborts.removeValue(forKey: targetId)
            }
        }

        let raced: BrowserActionResult = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                box.attach(cont)
            }
        } onCancel: {
            abort()
        }
        return raced
    }

    /// Psyche#245.
    @discardableResult
    func abortAndRebuildTab(tabId: Int) -> Bool {
        guard let entry = inFlightAborts[tabId] else {
            logger.info("[DeadTimeout] abortAndRebuildTab tab=\(tabId): no action in flight — tab left as is")
            return false
        }
        entry.abort()
        return true
    }

    /// Drop a wedged tab and open a fresh replacement.
    private func rebuildDeadTab(oldId: Int) -> (newId: Int, deadURL: String) {
        let deadURL = tabs.first(where: { $0.id == oldId })?.manager.currentURL ?? ""
        let owner = tabOwner[oldId]
        tabs.removeAll { $0.id == oldId }
        tabOwner.removeValue(forKey: oldId)
        for (o, t) in lastTabByOwner where t == oldId { lastTabByOwner.removeValue(forKey: o) }
        if selectedTabId == oldId { selectedTabId = tabs.first?.id ?? 0 }

        let r = newTab(url: nil, owner: owner)
        let newId = r.tabId ?? selectedTabId
        if r.tabId != nil, let i = tabs.firstIndex(where: { $0.id == newId }) {
            tabs[i].inUse = false
        }
        logger.warning("[PoolTiming] tab_rebuilt oldTab=\(oldId) newTab=\(newId) deadURL=\(deadURL.prefix(60)) — dead tab dropped, fresh WebContent opened")
        return (newId, deadURL)
    }

    /// Release all tabs (called when isProcessing → false).
    func releaseAllTabs() {
        let now = Date()
        for i in tabs.indices {
            tabs[i].graceExpiryTask?.cancel()
            tabs[i].graceExpiryTask = nil
            tabs[i].inUse = false
            tabs[i].lastActivityDate = now
        }
        persistURLs()
        logger.info("Released all tabs (\(self.tabs.count) total)")
    }

    /// Stamp `targetId` onto a tab-contextual result so the Agent can see exactly which tab it just
    /// operated on, with no need to guess for follow-up reads/scrolls.
    private static func stampTabId(_ result: BrowserActionResult, targetId: Int) -> BrowserActionResult {
        var r = result
        r.tabId = targetId
        if !r.text.contains("tab_id:") {
            let needsNewline = !r.text.isEmpty && !r.text.hasSuffix("\n")
            r.text = r.text + (needsNewline ? "\n" : "") + "  tab_id: \(targetId)"
        }
        return r
    }

    /// Arm a 15-second grace window during which `inUse` stays true for `tabId`.
    private func armPostActionGrace(tabId: Int) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabId }) else { return }
        tabs[idx].graceExpiryTask?.cancel()
        let graceNs = UInt64(Self.postActionGraceSeconds * 1_000_000_000)
        tabs[idx].graceExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: graceNs)
            guard !Task.isCancelled, let self else { return }
            if let i = self.tabs.firstIndex(where: { $0.id == tabId }) {
                self.tabs[i].inUse = false
                self.tabs[i].graceExpiryTask = nil
            }
        }
    }

    /// Touch the activity timestamp for the selected tab (called by UI interactions).
    func touchActivity() {
        if let idx = tabs.firstIndex(where: { $0.id == selectedTabId }) {
            tabs[idx].lastActivityDate = Date()
        }
    }

    // MARK: - Idle Eviction

    private func startIdleTimer() {
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evictIdleTabs()
            }
        }
    }

    /// Remove tabs that have been idle (not in use) for longer than `idleTimeout`.
    private func evictIdleTabs() {
        let now = Date()
        var evictedIds: [Int] = []
        tabs.removeAll { tab in
            guard !tab.inUse else { return false }
            let idle = now.timeIntervalSince(tab.lastActivityDate)
            if idle >= Self.idleTimeout {
                let url = tab.manager.currentURL
                if !url.isEmpty {
                    savedURLs[tab.id] = url
                }
                logger.info("Evicting idle tab \(tab.id) (idle \(String(format: "%.0f", idle))s, url=\(url.prefix(60)))")
                evictedIds.append(tab.id)
                return true
            }
            return false
        }
        let evicted = evictedIds.count
        for id in evictedIds { forgetOwnership(of: id) }
        if evicted > 0 {
            if !tabs.contains(where: { $0.id == selectedTabId }) {
                selectedTabId = tabs.first?.id ?? 0
            }
            persistURLs()
            logger.info("Evicted \(evicted) idle tab(s), \(self.tabs.count) remaining")
        }
    }

    // MARK: - Registry-driven Eviction

    /// Evict a specific tab on behalf of the registry (cross-pool reclaim).
    func evictTabForRegistry(id: Int) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[idx]
        guard !tab.inUse else { return } // safety net
        let url = tab.manager.currentURL
        if !url.isEmpty {
            savedURLs[id] = url
        }
        tabs.remove(at: idx)
        forgetOwnership(of: id)
        if selectedTabId == id {
            selectedTabId = tabs.first?.id ?? 0
        }
        persistURLs()
        logger.info("Evicted tab \(id) at registry request (url=\(url.prefix(60)))")
    }

    /// Preempt an in-use tab on behalf of the registry.
    func preemptTabForRegistry(id: Int) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[idx]
        let url = tab.manager.currentURL
        if !url.isEmpty {
            savedURLs[id] = url
        }
        tab.manager.stopLoading()
        tabs.remove(at: idx)
        forgetOwnership(of: id)
        preemptedTabIds.insert(id)
        if selectedTabId == id {
            selectedTabId = tabs.first?.id ?? 0
        }
        persistURLs()
        logger.info("Preempted in-use tab \(id) at registry request (url=\(url.prefix(60)))")
    }

    /// Evict all non-inUse tabs in response to a memory warning.
    func evictAllIdleForMemoryWarning() -> Int {
        var evictedIds: [Int] = []
        tabs.removeAll { tab in
            guard !tab.inUse else { return false }
            let url = tab.manager.currentURL
            if !url.isEmpty {
                savedURLs[tab.id] = url
            }
            evictedIds.append(tab.id)
            return true
        }
        let evicted = evictedIds.count
        for id in evictedIds { forgetOwnership(of: id) }
        if evicted > 0 {
            if !tabs.contains(where: { $0.id == selectedTabId }) {
                selectedTabId = tabs.first?.id ?? 0
            }
            persistURLs()
        }
        return evicted
    }

    // MARK: - Private

    /// Create a BrowserUseManager wired to this pool.
    private func makeManager() -> BrowserUseManager {
        syncGlobalDefaultsFromStore()
        let ua = resolvedUserAgentString()
        let vp = resolvedViewportSize()
        let manager = BrowserUseManager(profile: userAgentProfile, customString: ua,
                                        viewportWidth: vp.width, viewportHeight: vp.height)
        wireManager(manager)
        return manager
    }

    /// Wire a manager's handlers to this pool (window.open, window.close, downloads).
    private func wireManager(_ manager: BrowserUseManager) {
        manager.newWindowHandler = { [weak self] configuration, url in
            self?.openWithConfiguration(configuration, url: url)
        }
        manager.closeHandler = { [weak self] webView in
            self?.closeWebView(webView)
        }
        manager.sessionIdProvider = { [weak self] in self?.sessionId }
        manager.tabIdProvider = { [weak self, weak manager] in
            guard let self, let manager else { return nil }
            return self.tabs.first(where: { $0.manager === manager })?.id
        }
    }

    /// The effective UA string for the current profile.
    func resolvedUserAgentString() -> String? {
        if userAgentProfile == .custom {
            return customUserAgentString.isEmpty ? nil : customUserAgentString
        }
        return userAgentProfile.userAgentString
    }

    /// Resolved viewport for new WKWebViews and `desktopViewportScript` width.
    func resolvedViewportSize() -> (width: Int, height: Int) {
        resolvedViewportSize(for: userAgentProfile)
    }

    /// The same priority for a tab whose own profile is `profile` - a tab can differ from the global
    /// default after `set_user_agent`, or because the default changed after the tab was opened.
    func resolvedViewportSize(for profile: UserAgentProfile) -> (width: Int, height: Int) {
        if sessionViewportWidth > 0 && sessionViewportHeight > 0 {
            return (sessionViewportWidth, sessionViewportHeight)
        }
        if customViewportWidth > 0 && customViewportHeight > 0 {
            return (customViewportWidth, customViewportHeight)
        }
        return profile.viewportSize
    }

    /// Bring this pool's copy of the GLOBAL browser defaults (UA profile, custom UA string, global custom
    /// viewport) up to what UserDefaults holds now.
    func syncGlobalDefaultsFromStore() {
        let defaults = UserDefaults.standard
        let profile = defaults.string(forKey: Self.uaProfileKey).flatMap(UserAgentProfile.init) ?? .mobileSafari
        let custom = defaults.string(forKey: Self.uaCustomStringKey) ?? ""
        let width = defaults.integer(forKey: Self.viewportWidthKey)
        let height = defaults.integer(forKey: Self.viewportHeightKey)
        if userAgentProfile != profile { userAgentProfile = profile }
        if customUserAgentString != custom { customUserAgentString = custom }
        if customViewportWidth != width { customViewportWidth = width }
        if customViewportHeight != height { customViewportHeight = height }
    }

    /// Whether a custom viewport (global or session) is currently active.
    func hasCustomViewport() -> Bool {
        return (sessionViewportWidth > 0 && sessionViewportHeight > 0)
            || (customViewportWidth > 0 && customViewportHeight > 0)
    }

    /// Set the global custom viewport (Browser Settings).
    func setGlobalViewport(width: Int, height: Int) {
        customViewportWidth = max(0, width)
        customViewportHeight = max(0, height)
        UserDefaults.standard.set(customViewportWidth, forKey: Self.viewportWidthKey)
        UserDefaults.standard.set(customViewportHeight, forKey: Self.viewportHeightKey)
    }

    /// Set a session-scoped viewport override.
    func setSessionViewport(width: Int, height: Int) {
        sessionViewportWidth = max(0, width)
        sessionViewportHeight = max(0, height)
        applyViewportToAllTabs()
        persistURLs()
    }

    /// Clear the session viewport override so tabs fall back to the global setting.
    func resetSessionViewport() {
        sessionViewportWidth = 0
        sessionViewportHeight = 0
        applyViewportToAllTabs()
        persistURLs()
    }

    /// Re-apply the session viewport (set or just cleared) to every live tab.
    private func applyViewportToAllTabs() {
        syncGlobalDefaultsFromStore()
        for tab in tabs {
            let profile = tab.manager.currentProfile
            let vp = resolvedViewportSize(for: profile)
            tab.manager.setViewport(width: vp.width, height: vp.height,
                                    profile: profile, customUA: tab.manager.effectiveUserAgent)
        }
    }

    /// Browser Settings: make `profile` the global default and persist it.
    func setUserAgentProfile(_ profile: UserAgentProfile) {
        userAgentProfile = profile
        UserDefaults.standard.set(profile.rawValue, forKey: Self.uaProfileKey)
        UserDefaults.standard.set(customUserAgentString, forKey: Self.uaCustomStringKey)
    }

    /// `set_user_agent`: switch ONE tab to `profile`.
    private func setUserAgent(_ profile: UserAgentProfile, onTab tabId: Int,
                              manager: BrowserUseManager) -> BrowserActionResult {
        syncGlobalDefaultsFromStore()
        let ua: String?
        if profile == .custom {
            guard !customUserAgentString.isEmpty else {
                return .error("set_user_agent: no custom user agent is set in Browser Settings. Use desktop_safari or mobile_safari. Nothing was changed.")
            }
            ua = customUserAgentString
        } else {
            ua = profile.userAgentString
        }
        let vp = resolvedViewportSize(for: profile)
        manager.setViewport(width: vp.width, height: vp.height, profile: profile, customUA: ua)
        objectWillChange.send()
        logger.info("set_user_agent tab=\(tabId) profile=\(profile.rawValue) viewport=\(vp.width)x\(vp.height) globalDefault=\(self.userAgentProfile.rawValue)")
        return BrowserActionResult(
            text: "Tab \(tabId) switched to \(profile.rawValue) (\(vp.width)x\(vp.height)). This tab only, and temporary: other tabs keep their own profile, new tabs use the Browser Settings default (\(userAgentProfile.rawValue)), and this tab returns to that default if it is rebuilt.",
            tabId: tabId)
    }

    /// Restore a previously saved URL into a newly created tab.
    private func restoreSavedURL(for tabId: Int, manager: BrowserUseManager) {
        if let url = savedURLs.removeValue(forKey: tabId) {
            logger.info("Restoring saved URL for tab \(tabId): \(url.prefix(60))")
            manager.loadURL(url)
            persistURLs()
        }
    }

    /// Ensure tab 0 exists and return its ID.
    private func ensureDefaultTab() -> Int {
        if tabs.contains(where: { $0.id == 0 }) {
            return 0
        }
        return acquireTab()
    }

    // MARK: - Disk Persistence

    /// On-disk model for saved tab URLs.
    private struct PersistedTabs: Codable {
        var tabURLs: [Int: String]
        var selectedTabId: Int
        /// Session-scoped viewport override. nil = no override, fall back to global.
        var sessionViewportWidth: Int?
        var sessionViewportHeight: Int?
    }

    nonisolated private static func storeURL(for sessionId: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PsycheChat/browser_tabs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(sessionId).json")
    }

    /// Collect all known URLs (live tabs + savedURLs) and write to disk.
    private func persistURLs() {
        guard let sessionId else { return }
        var allURLs = savedURLs
        for tab in tabs {
            let url = tab.manager.currentURL
            if !url.isEmpty {
                allURLs[tab.id] = url
            }
        }
        let hasSessionViewport = sessionViewportWidth > 0 && sessionViewportHeight > 0
        guard !allURLs.isEmpty || hasSessionViewport else {
            let url = Self.storeURL(for: sessionId)
            try? FileManager.default.removeItem(at: url)
            return
        }
        let data = PersistedTabs(
            tabURLs: allURLs,
            selectedTabId: selectedTabId,
            sessionViewportWidth: hasSessionViewport ? sessionViewportWidth : nil,
            sessionViewportHeight: hasSessionViewport ? sessionViewportHeight : nil
        )
        do {
            let encoded = try JSONEncoder().encode(data)
            try encoded.write(to: Self.storeURL(for: sessionId), options: .atomic)
            logger.info("Persisted \(allURLs.count) tab URL(s) for session \(sessionId.prefix(8))")
        } catch {
            logger.error("Failed to persist tab URLs: \(error.localizedDescription)")
        }
    }

    /// Load persisted tab URLs into savedURLs for lazy restoration.
    private func loadPersistedURLs() {
        guard let sessionId else { return }
        let url = Self.storeURL(for: sessionId)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let persisted = try JSONDecoder().decode(PersistedTabs.self, from: data)
            let liveIds = Set(tabs.map(\.id))
            for (tabId, tabURL) in persisted.tabURLs where !liveIds.contains(tabId) {
                savedURLs[tabId] = tabURL
            }
            if !tabs.contains(where: { $0.id == persisted.selectedTabId }) {
                selectedTabId = persisted.selectedTabId
            }
            if let w = persisted.sessionViewportWidth, let h = persisted.sessionViewportHeight,
               w > 0, h > 0 {
                sessionViewportWidth = w
                sessionViewportHeight = h
                if !tabs.isEmpty {
                    applyViewportToAllTabs()
                }
            }
            logger.info("Loaded \(persisted.tabURLs.count) persisted tab URL(s) for session \(sessionId.prefix(8))")
        } catch {
            logger.error("Failed to load persisted tab URLs: \(error.localizedDescription)")
        }
    }

    /// Delete persisted tab data for a session (called on session delete).
    nonisolated static func deletePersistedData(for sessionId: String) {
        let url = storeURL(for: sessionId)
        try? FileManager.default.removeItem(at: url)
    }
}
