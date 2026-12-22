//
//  AlwaysOnController.swift
//  Psyche
//

import UIKit
import Combine

@MainActor
final class AlwaysOnController: ObservableObject {
    static let shared = AlwaysOnController()

    /// Seconds without a touch before the black screen; 0 (or unset) = Screen Saver off.
    static let idleSecondsKey = "alwaysOnIdleSeconds"
    /// What Settings offers, in seconds.
    static let idleChoices = [0, 30, 60, 120, 300]

    /// Idle time before the black screen, or nil when the Screen Saver is off.
    static var idleDelay: TimeInterval? {
        let seconds = UserDefaults.standard.integer(forKey: idleSecondsKey)
        return seconds > 0 ? TimeInterval(seconds) : nil
    }

    private let logger = AppLogger(category: "AlwaysOn")

    /// What the overlay shows, refreshed once a second while it is up.
    struct Snapshot: Equatable {
        var toolName = ""
        /// The model's tool_title for the running step (SessionActivityTracker stores it as `toolStatus`); ""
        /// before the first tool.
        var toolTitle = ""
        var sessionTitle = ""
        var runningSince: Date?
    }

    @Published private(set) var isShowing = false
    @Published private(set) var snapshot = Snapshot()
    /// Seconds since the overlay appeared; drives its 1 Hz redraw (elapsed time, pulse, drift every 15
    /// ticks).
    @Published private(set) var tick = 0
    /// Each title stays at least this long, so fast tool calls do not flicker.
    static let minTitleDuration: TimeInterval = 2
    private var lastTitleChange = Date.distantPast
    /// Per-chat override from the … menu, keyed like visibleKey (session id, or the draft id before the
    /// first send).
    @Published private(set) var sessionOverrides: [String: Bool] = [:] {
        didSet { Self.saveOverrides(sessionOverrides) }
    }
    static let sessionOverridesKey = "alwaysOn.sessionOverrides"
    /// Enough for every chat a user realistically toggles; keeps the saved dictionary bounded if chats come
    /// and go for years.
    static let maxSavedOverrides = 500
    /// The switch for the chat on screen, for its … menu checkmark.
    @Published private(set) var visibleEffective = false

    /// The chat "Use Screen Saver" is on for (its session or draft id), until the user switches it off or
    /// leaves the chat.
    @Published private(set) var screenSaverNowKey: String?
    /// The … menu row's checkmark, published only when it changes.
    @Published private(set) var visibleScreenSaverNow = false
    /// Idle time before going black again after the user taps out, when the menu forced the Screen Saver on
    /// while Settings has it Off.
    static let forcedIdleDelay: TimeInterval = 30

    /// Session id (or draft id before the first send) of the chat on screen.
    private(set) var visibleKey: String?

    private var lastActivity = Date()
    private var appInBackground = false
    private var appActive = true
    private var idleTask: Task<Void, Never>?
    /// The delay the pending idle timer was scheduled with, so a change in Settings (or turning the Screen
    /// Saver off) takes effect at once.
    private var scheduledDelay: TimeInterval?
    private var tickTimer: Timer?
    private var runStart: [String: Date] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private let monitor = UserActivityMonitor()
    private var started = false

    private init() {
        sessionOverrides = Self.loadOverrides()
    }

    private static func loadOverrides() -> [String: Bool] {
        (UserDefaults.standard.dictionary(forKey: sessionOverridesKey) as? [String: Bool]) ?? [:]
    }

    private static func saveOverrides(_ overrides: [String: Bool]) {
        var bounded = overrides
        if bounded.count > maxSavedOverrides {
            for key in bounded.keys.sorted().prefix(bounded.count - maxSavedOverrides) {
                bounded.removeValue(forKey: key)
            }
        }
        let stored = UserDefaults.standard.dictionary(forKey: sessionOverridesKey) as? [String: Bool]
        guard stored != bounded else { return }
        UserDefaults.standard.set(bounded, forKey: sessionOverridesKey)
    }

    /// The … menu's choice for this chat, looked up under its draft id and its real session id alike (the
    /// two name one chat around the first send).
    private func override(for key: String) -> Bool? {
        if let v = sessionOverrides[key] { return v }
        let aliases = SessionActivityTracker.shared.draftAliases
        if let real = aliases[key], let v = sessionOverrides[real] { return v }
        return sessionOverrides.first { aliases[$0.key] == key }?.value
    }

    // MARK: Switches

    /// The global switch: Keep Screen Awake.
    static var globalEnabled: Bool {
        UserDefaults.standard.bool(forKey: KeepScreenAwakeController.userDefaultsKey)
    }

    /// Screen Saver Now, else the per-chat override if there is one, else the global switch.
    func effective(for key: String?) -> Bool {
        guard let key else { return false }
        if isScreenSaverNow(key) { return true }
        return override(for: key) ?? Self.globalEnabled
    }

    private func isScreenSaverNow(_ key: String?) -> Bool {
        guard let key, let now = screenSaverNowKey else { return false }
        if key == now { return true }
        let aliases = SessionActivityTracker.shared.draftAliases
        return aliases[key] == now || aliases[now] == key
    }

    /// Idle time for the chat on screen: Settings' Screen Saver, forced on (never Off) while Screen Saver
    /// Now is on for it.
    private var visibleIdleDelay: TimeInterval? {
        if isScreenSaverNow(visibleKey) { return Self.idleDelay ?? Self.forcedIdleDelay }
        return Self.idleDelay
    }

    // MARK: Screen Saver Now (… menu)

    /// "Use Screen Saver" chosen (or unchecked) in the chat's … menu.
    func setScreenSaverNow(_ on: Bool, for key: String) {
        guard on else {
            clearScreenSaverNow(reason: "menu off")
            return
        }
        screenSaverNowKey = key
        logger.info("[AlwaysOn] screen saver now ON \(key.prefix(8)) running=\(SessionActivityTracker.shared.isActive(key))")
        refresh(reason: "screen saver now")
        KeepScreenAwakeController.shared.refresh(reason: "screen saver now")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            let c = AlwaysOnController.shared
            guard c.screenSaverNowKey == key, c.isScreenSaverNow(c.visibleKey) else { return }
            c.showNow()
        }
    }

    private func clearScreenSaverNow(reason: String) {
        guard screenSaverNowKey != nil else { return }
        screenSaverNowKey = nil
        logger.info("[AlwaysOn] screen saver now OFF reason=\(reason)")
        refresh(reason: "screen saver now off")
        KeepScreenAwakeController.shared.refresh(reason: "screen saver now off")
    }

    private func showNow() {
        guard isArmed, appActive, !isShowing else { return }
        if let blocker {
            logger.info("[AlwaysOn] screen saver now: not showing yet (\(blocker)), idle timer takes over")
            return
        }
        idleTask?.cancel()
        idleTask = nil
        show()
    }

    func setSessionOverride(_ on: Bool, for key: String) {
        sessionOverrides[key] = on
        logger.info("[AlwaysOn] override \(key.prefix(8))=\(on)")
        if !on, isScreenSaverNow(key) { clearScreenSaverNow(reason: "this chat off") }
        refresh(reason: "override")
        KeepScreenAwakeController.shared.refresh(reason: "override")
    }

    /// Switched off for this chat from its … menu (session or draft id).
    func isOverriddenOff(_ sessionId: String) -> Bool {
        if isScreenSaverNow(sessionId) { return false }
        return override(for: sessionId) == false
    }

    /// The selected chat changed (or the stack popped to the list, `key` nil).
    func chatSelectionChanged(to key: String?) {
        if screenSaverNowKey != nil, !isScreenSaverNow(key) {
            clearScreenSaverNow(reason: "left chat")
        }
    }

    // MARK: Chat on screen (AIChatView)

    func chatAppeared(key: String?) {
        visibleKey = key
        lastActivity = Date()
        refresh(reason: "appear")
    }

    func chatDisappeared(key: String?) {
        guard visibleKey == key else { return }
        visibleKey = nil
        refresh(reason: "disappear")
    }

    /// A draft got its real session id on the first send: keep its override and its place on screen.
    func chatKeyChanged(from old: String?, to new: String) {
        if let old, old != new, let value = sessionOverrides.removeValue(forKey: old) {
            sessionOverrides[new] = value
        }
        if let old, old != new, screenSaverNowKey == old { screenSaverNowKey = new }
        if visibleKey == old || visibleKey == nil { visibleKey = new }
        refresh(reason: "key change")
    }

    // MARK: Activity

    /// Any touch, keystroke or keyboard change; also the tap that closes the overlay.
    func userActivity() {
        lastActivity = Date()
        if isShowing { hide(reason: "activity") }
        if isArmed { scheduleIdle() }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        SessionActivityTracker.shared.$activeSessions
            .receive(on: DispatchQueue.main)
            .sink { _ in AlwaysOnController.shared.refresh(reason: "tracker") }
            .store(in: &cancellables)
        SessionLockStore.shared.$appIsLocked
            .receive(on: DispatchQueue.main)
            .sink { _ in AlwaysOnController.shared.refresh(reason: "app lock") }
            .store(in: &cancellables)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AlwaysOnController.shared.refresh(reason: "defaults") }
        })
        observers.append(center.addObserver(forName: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AlwaysOnController.shared.refresh(reason: "voiceover") }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let c = AlwaysOnController.shared
                c.appInBackground = true
                c.refresh(reason: "background")
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let c = AlwaysOnController.shared
                c.appActive = false
                c.idleTask?.cancel()
                c.idleTask = nil
                if c.isShowing { c.hide(reason: "resign active") }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                await Task.yield()
                let c = AlwaysOnController.shared
                c.appActive = true
                c.appInBackground = false
                c.lastActivity = Date()
                c.refresh(reason: "active")
            }
        })
        monitor.start { AlwaysOnController.shared.userActivity() }
        AlwaysOnWindowPresenter.shared.start()
        refresh(reason: "start")
    }

    // MARK: State

    private var runningKey: String? {
        guard let key = visibleKey, SessionActivityTracker.shared.isActive(key) else { return nil }
        return key
    }

    /// Conditions for holding the screen on (step `armed`).
    private var isArmed: Bool {
        !ProcessInfo.processInfo.isiOSAppOnMac
            && !UIAccessibility.isVoiceOverRunning
            && !appInBackground
            && !SessionLockStore.shared.appIsLocked
            && effective(for: visibleKey)
            && runningKey != nil
    }

    /// Something the user must see or is doing that a black screen would hide.
    private var blocker: String? {
        if SpeechRecognitionManager.shared.state == .recording { return "dictation" }
        if Self.alertIsPresented() { return "alert" }
        return nil
    }

    func refresh(reason: String) {
        let nowVisible = isScreenSaverNow(visibleKey)
        if nowVisible != visibleScreenSaverNow { visibleScreenSaverNow = nowVisible }
        let visible = effective(for: visibleKey)
        if visible != visibleEffective { visibleEffective = visible }
        let armed = isArmed
        IdleTimerLease.set(.alwaysOn, held: armed, reason: reason)
        if let key = runningKey {
            if runStart[key] == nil { runStart[key] = Date() }
        }
        runStart = runStart.filter { SessionActivityTracker.shared.isActive($0.key) }
        guard armed else {
            idleTask?.cancel()
            idleTask = nil
            if isShowing { hide(reason: reason) }
            return
        }
        let idle = visibleIdleDelay
        if idle != scheduledDelay {
            idleTask?.cancel()
            idleTask = nil
            scheduledDelay = idle
        }
        guard idle != nil else {
            if isShowing { hide(reason: "screen saver off") }
            return
        }
        if !isShowing, idleTask == nil { scheduleIdle() }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        idleTask = nil
        guard let idle = visibleIdleDelay else { return }   // Screen Saver off
        scheduledDelay = idle
        let delay = max(0, lastActivity.addingTimeInterval(idle).timeIntervalSinceNow)
        idleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            AlwaysOnController.shared.idleTimerFired()
        }
    }

    private func idleTimerFired() {
        idleTask = nil
        guard isArmed, appActive, !isShowing, let idle = visibleIdleDelay else { return }
        guard Date().timeIntervalSince(lastActivity) >= idle - 0.05 else { scheduleIdle(); return }
        if let blocker {
            logger.info("[AlwaysOn] not showing: \(blocker)")
            lastActivity = Date()
            scheduleIdle()
            return
        }
        show()
    }

    private func show() {
        tick = 0
        lastTitleChange = .distantPast
        updateSnapshot()
        isShowing = true
        logger.info("[AlwaysOn] show sid=\(visibleKey?.prefix(8) ?? "nil") idle=\(Int(visibleIdleDelay ?? 0))s now=\(isScreenSaverNow(visibleKey))")
        tickTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { AlwaysOnController.shared.onTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func hide(reason: String) {
        tickTimer?.invalidate()
        tickTimer = nil
        isShowing = false
        logger.info("[AlwaysOn] hide reason=\(reason)")
    }

    private func onTick() {
        guard isShowing else { return }
        if let blocker {
            // An alert appeared under the overlay: get out of its way.
            hide(reason: blocker)
            lastActivity = Date()
            if isArmed { scheduleIdle() }
            return
        }
        tick += 1
        updateSnapshot()
    }

    private func updateSnapshot() {
        guard let key = visibleKey else { return }
        let tracker = SessionActivityTracker.shared
        let realId = tracker.draftAliases[key] ?? key
        let info = tracker.sessionToolInfo[realId]
        var next = Snapshot(toolName: info?.toolName ?? "",
                            toolTitle: info?.toolStatus ?? "",
                            sessionTitle: info?.title ?? "",
                            runningSince: runStart[key])
        if next.toolName != snapshot.toolName || next.toolTitle != snapshot.toolTitle {
            if Date().timeIntervalSince(lastTitleChange) < Self.minTitleDuration {
                next.toolName = snapshot.toolName
                next.toolTitle = snapshot.toolTitle
            } else {
                lastTitleChange = Date()
            }
        }
        if next != snapshot { snapshot = next }
    }

    /// A UIAlertController (SwiftUI .alert / .confirmationDialog included) on any foreground window's
    /// presentation chain.
    private static func alertIsPresented() -> Bool {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.activationState == .foregroundActive {
            for window in scene.windows where !(window is AlwaysOnExcludedWindow) {
                var vc = window.rootViewController?.presentedViewController
                while let current = vc {
                    if current is UIAlertController { return true }
                    vc = current.presentedViewController
                }
            }
        }
        return false
    }
}
