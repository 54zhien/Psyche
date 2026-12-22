import Combine
import Foundation
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Session Activity Tracker

/// Tracks which sessions are currently processing, so the home screen can display a spinner even when
/// the user navigates away from the chat.
@MainActor
final class SessionActivityTracker: ObservableObject {
    static let shared = SessionActivityTracker()
    /// Session IDs that are currently processing (streaming / running tools).
    @Published var activeSessions: Set<String> = [] {
        didSet { recomputeBusy() }
    }
    /// Maps a sidebar draft ID to its real session ID after ensureSession migrates from draft→real.
    @Published var draftAliases: [String: String] = [:]
    @Published var currentToolStatus: String = ""

    // MARK: [T-scheduled-active-session] Active conversations

    /// Conversations a scheduled follow-up keeps active between fires
    /// (`AgentJobRegistry.sessionsKeptActiveBySchedule`).
    @Published private(set) var scheduledSessions: Set<String> = []
    /// Conversations with sub agents running, pending or queued
    /// (`AgentJobRegistry.parentsWithActiveChildren`).
    @Published private(set) var delegatingSessions: Set<String> = []
    /// `activeSessions ∪ scheduledSessions ∪ delegatingSessions`.
    @Published private(set) var busySessions: Set<String> = []

    /// Pushed by `AgentJobRegistry.jobsDidChange()` after every job change.
    func setJobSessions(scheduled: Set<String>, delegating: Set<String>) {
        let scheduledChanged = scheduled != scheduledSessions
        if scheduledChanged {
            logger.info("⏰[Tracker] scheduledSessions \(scheduledSessions.count)→\(scheduled.count) ids=[\(scheduled.map { $0.prefix(8) }.joined(separator: ","))]")
            scheduledSessions = scheduled
        }
        if delegating != delegatingSessions { delegatingSessions = delegating }
        recomputeBusy()
        if scheduledChanged, !busySessions.isEmpty {
            BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "scheduledSessions")
        }
    }

    /// The conversations the Live Activity shows a card for: loops running now, and conversations waiting
    /// for their next scheduled run.
    var liveActivitySessions: Set<String> { activeSessions.union(scheduledSessions) }

    /// Last title seen per conversation.
    private(set) var knownTitles: [String: String] = [:]

    private func recomputeBusy() {
        let busy = activeSessions.union(scheduledSessions).union(delegatingSessions)
        guard busy != busySessions else { return }
        busySessions = busy
    }

    /// Is this conversation (or the draft standing in for it) active?
    func isBusy(_ sessionId: String) -> Bool {
        if busySessions.contains(sessionId) { return true }
        if let realId = draftAliases[sessionId], busySessions.contains(realId) { return true }
        return false
    }

    /// `isBusy` for a whole list at once: busy ids with draft aliases resolved in, like
    /// `resolvedActiveSessionIds`.
    var resolvedBusySessionIds: Set<String> {
        var out = busySessions
        for (draftId, realId) in draftAliases where busySessions.contains(realId) {
            out.insert(draftId)
        }
        return out
    }

    /// Per-session tool info for Live Activity carousel.
    struct SessionToolInfo {
        var title: String = ""
        var toolName: String = ""
        var toolStatus: String = ""
        var loopIteration: Int = 0
        /// When `toolName` last changed.
        var lastToolChange: Date = .distantPast
        /// Last time ANYTHING about this session's tool changed - the name or just the status line.
        var lastActivity: Date = .distantPast
    }
    @Published var sessionToolInfo: [String: SessionToolInfo] = [:]

    /// The SF Symbol for the most-recently-invoked tool across all active sessions (the session whose
    /// `toolName` changed last).
    func latestToolName() -> String? {
        let active = activeSessions
        return sessionToolInfo
            .filter { active.contains($0.key) && !$0.value.toolName.isEmpty }
            .max { $0.value.lastToolChange < $1.value.lastToolChange }?
            .value.toolName
    }
    private var lastLiveActivityPush: Date = .distantPast
    private static let liveActivityThrottleInterval: TimeInterval = 5.0
    private var throttledUpdateWorkItem: DispatchWorkItem?

    func updateToolInfo(sessionId: String, toolName: String, toolStatus: String) {
        var info = sessionToolInfo[sessionId] ?? SessionToolInfo()
        let nameChanged = info.toolName != toolName
        let statusChanged = info.toolStatus != toolStatus
        info.toolName = toolName
        info.toolStatus = toolStatus
        if nameChanged {
            info.lastToolChange = Date()
        }
        if nameChanged || statusChanged {
            info.lastActivity = Date()
        }
        sessionToolInfo[sessionId] = info
        guard nameChanged || statusChanged else { return }
        logger.info("[LiveActivity][toolInfo] sid=\(sessionId.prefix(8)) toolName=\(toolName) statusLen=\(toolStatus.count) nameChanged=\(nameChanged)")
        if nameChanged {
            throttledUpdateWorkItem?.cancel()
            throttledUpdateWorkItem = nil
            lastLiveActivityPush = Date()
            BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "toolNameChange")
        } else {
            let elapsed = Date().timeIntervalSince(lastLiveActivityPush)
            if elapsed >= Self.liveActivityThrottleInterval {
                throttledUpdateWorkItem?.cancel()
                throttledUpdateWorkItem = nil
                lastLiveActivityPush = Date()
                BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "toolStatusChange")
            } else if throttledUpdateWorkItem == nil {
                let delay = Self.liveActivityThrottleInterval - elapsed
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lastLiveActivityPush = Date()
                    self.throttledUpdateWorkItem = nil
                    BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "toolStatusThrottled")
                }
                throttledUpdateWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    func updateLoopIteration(_ sessionId: String, iteration: Int) {
        var info = sessionToolInfo[sessionId] ?? SessionToolInfo()
        info.loopIteration = iteration
        sessionToolInfo[sessionId] = info
    }

    func updateSessionTitle(_ sessionId: String, title: String) {
        knownTitles[sessionId] = title
        var info = sessionToolInfo[sessionId] ?? SessionToolInfo()
        guard info.title != title else { return }
        info.title = title
        sessionToolInfo[sessionId] = info
        BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "titleChange")
    }

    /// Thread-safe mirror of `activeSessions` + `draftAliases`, readable from non-MainActor contexts -
    /// notably the ChatStore actor's iCloud merge path.
    nonisolated(unsafe) private static let mirrorLock = NSLock()
    nonisolated(unsafe) private static var activeSessionsMirror: Set<String> = []
    nonisolated(unsafe) private static var draftAliasesMirror: [String: String] = [:]

    /// Non-MainActor query: is this session (or its draft alias) running locally?
    nonisolated static func isActiveThreadSafe(_ sessionId: String) -> Bool {
        mirrorLock.lock(); defer { mirrorLock.unlock() }
        if activeSessionsMirror.contains(sessionId) { return true }
        if let real = draftAliasesMirror[sessionId], activeSessionsMirror.contains(real) { return true }
        return false
    }

    private func syncMirror() {
        Self.mirrorLock.lock()
        Self.activeSessionsMirror = activeSessions
        Self.draftAliasesMirror = draftAliases
        Self.mirrorLock.unlock()
    }

    func setActive(_ sessionId: String, source: String = #function) {
        let wasPresent = activeSessions.contains(sessionId)
        activeSessions.insert(sessionId)
        syncMirror()
        logger.info("🟢[Tracker] setActive(\(sessionId.prefix(8))) src=\(source) wasPresent=\(wasPresent) now count=\(activeSessions.count) ids=[\(activeSessions.map { $0.prefix(8) }.joined(separator: ","))]")
    }

    func setInactive(_ sessionId: String, source: String = #function) {
        let wasPresent = activeSessions.contains(sessionId)
        activeSessions.remove(sessionId)
        sessionToolInfo.removeValue(forKey: sessionId)
        let orphanedAliases = draftAliases.filter { $0.value == sessionId }.map { $0.key }
        for draftKey in orphanedAliases {
            draftAliases.removeValue(forKey: draftKey)
        }
        syncMirror()
        logger.info("🔴[Tracker] setInactive(\(sessionId.prefix(8))) src=\(source) wasPresent=\(wasPresent) now count=\(activeSessions.count) ids=[\(activeSessions.map { $0.prefix(8) }.joined(separator: ","))] clearedAliases=\(orphanedAliases.count)")
    }

    /// Register an alias from a draft ID to its newly-minted real session ID.
    func setDraftAlias(draft draftId: String, real realId: String) {
        draftAliases[draftId] = realId
        syncMirror()
        logger.info("🔗[Tracker] setDraftAlias(\(draftId.prefix(8)) → \(realId.prefix(8)))")
    }

    func isActive(_ sessionId: String) -> Bool {
        if activeSessions.contains(sessionId) { return true }
        if let realId = draftAliases[sessionId],
           activeSessions.contains(realId) { return true }
        return false
    }

    /// `isActive` in aggregation-pass form: active ids with draft aliases resolved IN, so callers sweeping
    /// a whole list (the sidebar grouping) build this once and do plain hash lookups per member instead of
    /// entering.
    var resolvedActiveSessionIds: Set<String> {
        var out = activeSessions
        for (draftId, realId) in draftAliases where activeSessions.contains(realId) {
            out.insert(draftId)
        }
        return out
    }
}

/// Keeps the screen awake while any chat session is running a task, when the user has opted in via
/// Appearance Settings.
@MainActor
final class KeepScreenAwakeController {
    static let shared = KeepScreenAwakeController()

    static let userDefaultsKey = "keepScreenAwakeDuringTasks"

    private var activityCancellable: AnyCancellable?
    private var defaultsObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var lockHeld = false
    private var appInBackground = false

    private init() {}

    /// Wire up observers.
    func start() {
        activityCancellable = SessionActivityTracker.shared.$activeSessions
            .receive(on: DispatchQueue.main)
            .sink { _ in
                KeepScreenAwakeController.shared.refresh(reason: "tracker")
            }

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                KeepScreenAwakeController.shared.refresh(reason: "defaults")
            }
        }

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                KeepScreenAwakeController.shared.onScenePhaseChanged(background: true)
            }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                await Task.yield()
                KeepScreenAwakeController.shared.onScenePhaseChanged(background: false)
            }
        }

        refresh(reason: "start")
    }

    private func onScenePhaseChanged(background: Bool) {
        appInBackground = background
        refresh(reason: background ? "background" : "foreground")
        if !background { IdleTimerLease.reapply() }
    }

    /// Evaluate the desired idle-timer state and apply it when it differs from the current held state.
    func refresh(reason: String) {
        let enabled = UserDefaults.standard.bool(forKey: Self.userDefaultsKey)
        let sessionCount = SessionActivityTracker.shared.activeSessions
            .filter { !AlwaysOnController.shared.isOverriddenOff($0) }.count
        let hasRunningTask = sessionCount > 0
        let shouldHoldLock = enabled && hasRunningTask && !appInBackground

        guard shouldHoldLock != lockHeld else {
            logger.debug("[KeepScreen] noop reason=\(reason) sessions=\(sessionCount) enabled=\(enabled) bg=\(self.appInBackground) held=\(self.lockHeld)")
            return
        }
        IdleTimerLease.set(.keepScreenAwake, held: shouldHoldLock, reason: reason)
        lockHeld = shouldHoldLock
        logger.info("[KeepScreen] lease=\(shouldHoldLock) reason=\(reason) sessions=\(sessionCount) enabled=\(enabled) bg=\(self.appInBackground)")
    }
}

// MARK: - Session Concurrency Manager

// BEGIN ConcurrencyLimits
/// Every concurrency cap of the agent runtime, in one place.
enum ConcurrencyLimits {
    static let shippingSessionSlots = 6
    static let shippingChildJobsPerParent = 3
    static let shippingQueuedDelegationsPerParent = 10
    static let shippingToolsPerTurn = 10

    #if DEBUG
    static var sessionSlots: Int { LoadTestLimits.sessionSlots ?? shippingSessionSlots }
    static var childJobsPerParent: Int { LoadTestLimits.childJobs ?? shippingChildJobsPerParent }
    static var queuedDelegationsPerParent: Int { LoadTestLimits.queuedDelegations ?? shippingQueuedDelegationsPerParent }
    static var toolsPerTurn: Int { LoadTestLimits.toolsPerTurn ?? shippingToolsPerTurn }
    #else
    static var sessionSlots: Int { shippingSessionSlots }
    static var childJobsPerParent: Int { shippingChildJobsPerParent }
    static var queuedDelegationsPerParent: Int { shippingQueuedDelegationsPerParent }
    static var toolsPerTurn: Int { shippingToolsPerTurn }
    #endif
}

#if DEBUG
/// DEBUG-only overrides of the hard concurrency limits, for the on-device load test
/// (debug.loadtest.setLimits). nil = the shipping value.
enum LoadTestLimits {
    /// ConcurrencyLimits.sessionSlots (shipping: 6).
    nonisolated(unsafe) static var sessionSlots: Int?
    /// ConcurrencyLimits.childJobsPerParent (shipping: 3 per parent).
    nonisolated(unsafe) static var childJobs: Int?
    /// ConcurrencyLimits.queuedDelegationsPerParent (shipping: 10 per parent).
    nonisolated(unsafe) static var queuedDelegations: Int?
    /// ConcurrencyLimits.toolsPerTurn (shipping: 10).
    nonisolated(unsafe) static var toolsPerTurn: Int?
}
#endif
// END ConcurrencyLimits

// BEGIN SessionSlots
/// What `SessionConcurrencyManager.acquire` handed out.
struct SessionSlotLease: Equatable {
    let sessionId: String
    let holdsSlot: Bool
}

/// Limits the number of sessions actively running LLM requests.
@MainActor
final class SessionConcurrencyManager: ObservableObject {
    static let shared = SessionConcurrencyManager()

    var maxConcurrent: Int { ConcurrencyLimits.sessionSlots }

    @Published private(set) var runningSessions: Set<String> = []
    @Published private(set) var suspendedSessions: [String] = []
    private var waiters: [(id: String, continuation: CheckedContinuation<Void, Never>)] = []

    /// The only way in.
    func acquire(sessionId: String, exempt: Bool) async throws -> SessionSlotLease {
        if exempt { return SessionSlotLease(sessionId: sessionId, holdsSlot: false) }
        try await acquireSlot(sessionId: sessionId)
        return SessionSlotLease(sessionId: sessionId, holdsSlot: true)
    }

    /// Give back what `acquire` handed out.
    func release(_ lease: SessionSlotLease) {
        guard lease.holdsSlot else { return }
        releaseSlot(sessionId: lease.sessionId)
    }

    /// Acquire a processing slot.
    private func acquireSlot(sessionId: String) async throws {
        if runningSessions.count < maxConcurrent {
            runningSessions.insert(sessionId)
            return
        }

        suspendedSessions.append(sessionId)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append((id: sessionId, continuation: continuation))
        }
        try Task.checkCancellation()
        runningSessions.insert(sessionId)
    }

    /// Release a processing slot and resume the next waiting session (FIFO).
    private func releaseSlot(sessionId: String) {
        runningSessions.remove(sessionId)
        resumeNextWaiter()
    }

    /// Cancel a suspended session's wait so cancellation can propagate.
    func cancelWait(sessionId: String) {
        suspendedSessions.removeAll { $0 == sessionId }
        if let idx = waiters.firstIndex(where: { $0.id == sessionId }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume()
        }
    }

    /// Whether a session is currently suspended waiting for a slot.
    func isSuspended(_ sessionId: String) -> Bool {
        suspendedSessions.contains(sessionId)
    }

    private func resumeNextWaiter() {
        guard !waiters.isEmpty else { return }
        let next = waiters.removeFirst()
        suspendedSessions.removeAll { $0 == next.id }
        next.continuation.resume()
    }
}

// END SessionSlots

// MARK: - ViewModel Cache

/// Caches AIChatViewModel instances by session ID so re-entering a session reuses the same (possibly
/// still-running) ViewModel instead of creating a new one.
@MainActor
final class ViewModelCache {
    static let shared = ViewModelCache()

    /// Which LRU pool a cached VM belongs to.
    enum PoolKind: String {
        /// A conversation the user opens directly.
        case normal
        /// A sub agent / helper run.
        case child
    }

    private var cache: [String: AIChatViewModel] = [:]

    /// Pool membership per session id.
    private var poolKinds: [String: PoolKind] = [:]

    /// Session IDs in least-recently-used → most-recently-used order.
    private var lruOrder: [String] = []

    /// Soft cap on cached ViewModels.
    static let normalIdleHeadroom = 4
    static var softCap: Int { ConcurrencyLimits.sessionSlots + normalIdleHeadroom }

    /// Separate cap for child (sub agent) VMs.
    static let childSoftCap: Int = 10

    init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.evictOnMemoryWarning() }
        }
    }
    /// Session IDs whose underlying SQLite rows were mutated by an inbound iCloud merge while the user was
    /// not on that session's chat screen.
    private var staleSessionIds: Set<String> = []

    /// Get an existing ViewModel for the session, or create and cache a new one.
    func getOrCreate(for sessionId: String, kind: PoolKind = .normal) -> (vm: AIChatViewModel, isNew: Bool) {
        if poolKinds[sessionId] == nil, cache[sessionId] == nil,
           kind == .child || Self.isChildJobSession(sessionId) {
            poolKinds[sessionId] = .child
        }
        if let existing = cache[sessionId] {
            touch(sessionId)
            logger.info("🔄SESSION ViewModelCache HIT session=\(sessionId) vm=\(existing.vmInstanceId) isProcessing=\(existing.isProcessing)")
            return (existing, false)
        }
        let vm = AIChatViewModel()
        vm.sessionId = sessionId
        cache[sessionId] = vm
        touch(sessionId)
        staleSessionIds.remove(sessionId)
        let isStillActive = SessionActivityTracker.shared.activeSessions.contains(sessionId)
        logger.info("🔄SESSION ViewModelCache MISS session=\(sessionId) vm=\(vm.vmInstanceId) — created new, trackerActive=\(isStillActive)")
        if isStillActive {
            logger.warning("[BlocksLost] ViewModelCache MISS for tracker-active session \(sessionId.prefix(8)) — agent loop running on a different VM; new VM will pick up results via detachedLoopEnd notification")
        }
        evictIfOverCap(keeping: sessionId)
        return (vm, true)
    }

    /// Returns true if the given session was marked stale by an inbound iCloud merge since the cached VM
    /// last loaded, and consumes the flag in the same call so a single reload pays off the debt.
    func consumeStaleFlag(sessionId: String) -> Bool {
        staleSessionIds.remove(sessionId) != nil
    }

    /// Mark a cached session as having stale messages (e.g. iCloud merged new MessageV2 rows into SQLite).
    func markStale(sessionId: String) {
        guard cache[sessionId] != nil else { return }
        staleSessionIds.insert(sessionId)
    }

    /// Get an existing cached ViewModel without creating a new one.
    func get(for sessionId: String) -> AIChatViewModel? {
        if cache[sessionId] != nil { touch(sessionId) }
        return cache[sessionId]
    }

    /// Remove a session's ViewModel from the cache (e.g. on session delete).
    func remove(sessionId: String) {
        lruOrder.removeAll { $0 == sessionId }
        poolKinds.removeValue(forKey: sessionId)
        if let removed = cache.removeValue(forKey: sessionId) {
            removed.cancel()
            logger.info("🔄SESSION ViewModelCache REMOVE session=\(sessionId) vm=\(removed.vmInstanceId)")
        }
    }

    /// Create a fresh (uncached) ViewModel for draft sessions (nil sessionId).
    func createDraft() -> AIChatViewModel {
        let vm = AIChatViewModel()
        logger.info("🔄SESSION ViewModelCache createDraft vm=\(vm.vmInstanceId)")
        return vm
    }

    // MARK: - Unsent new chats [Psyche#433]

    /// New chats the user left with something typed but never sent, keyed by the model group the chat was
    /// opened for ("" = none).
    private var parkedNewChats = ParkedDrafts<AIChatViewModel>()

    /// The clock the parking slots read.
    var parkedDraftClock: () -> Date = { Date() }

    // BEGIN ParkedDrafts
    /// Slots for unsent drafts, one per key, each with the time it was parked.
    struct ParkedDrafts<Value: AnyObject> {
        /// How long a parked draft stays available, counted from parking.
        static var lifetime: TimeInterval { 15 * 60 }

        private var slots: [String: (value: Value, parkedAt: Date)] = [:]

        var count: Int { slots.count }

        /// Put `value` in `key`'s slot, stamped `now`.
        mutating func park(_ value: Value, key: String, now: Date) {
            purgeExpired(now: now)
            slots[key] = (value, now)
        }

        /// Empty `key`'s slot if it holds `value` (or nothing): a draft the user cleared before leaving must
        /// not come back, and must not evict another chat's draft.
        mutating func clear(key: String, ifHolding value: Value, now: Date) {
            purgeExpired(now: now)
            if let held = slots[key]?.value, held !== value { return }
            slots[key] = nil
        }

        /// The draft parked for `key`, removed so it backs at most one view. nil when there is none or it is
        /// older than `lifetime` - an expired one is dropped here, along with every other expired slot.
        mutating func take(key: String, now: Date) -> Value? {
            purgeExpired(now: now)
            return slots.removeValue(forKey: key)?.value
        }

        /// Forget `value` wherever it is parked (it is on screen again).
        mutating func remove(_ value: Value, now: Date) {
            purgeExpired(now: now)
            for (key, slot) in slots where slot.value === value { slots[key] = nil }
        }

        /// Drop every slot parked more than `lifetime` ago.
        @discardableResult
        mutating func purgeExpired(now: Date) -> Int {
            let expired = slots.filter { now.timeIntervalSince($0.value.parkedAt) > Self.lifetime }.map(\.key)
            for key in expired { slots[key] = nil }
            return expired.count
        }
    }
    // END ParkedDrafts

    /// Park `vm` if it is a never-sent new chat holding text or attachments.
    func parkNewChatIfUnsent(_ vm: AIChatViewModel, groupId: String?) {
        guard vm.sessionId == nil, vm.remoteDeviceId == nil, !vm.isProcessing else { return }
        let key = groupId ?? ""
        let now = parkedDraftClock()
        if vm.hasUnsentDraft {
            parkedNewChats.park(vm, key: key, now: now)
            logger.info("🔄SESSION ViewModelCache parkNewChat vm=\(vm.vmInstanceId) group=\(key.isEmpty ? "-" : key) keptFor=\(Int(ParkedDrafts<AIChatViewModel>.lifetime))s")
        } else {
            parkedNewChats.clear(key: key, ifHolding: vm, now: now)
        }
    }

    /// The parked new chat for `groupId`, removed from the slot so it can only ever back one view. nil once
    /// it has been parked for longer than `ParkedDrafts.lifetime`.
    func takeParkedNewChat(groupId: String?) -> AIChatViewModel? {
        let before = parkedNewChats.count
        guard let vm = parkedNewChats.take(key: groupId ?? "", now: parkedDraftClock()) else {
            if parkedNewChats.count < before {
                logger.info("🔄SESSION ViewModelCache takeParkedNewChat — \(before - parkedNewChats.count) expired draft(s) dropped")
            }
            return nil
        }
        logger.info("🔄SESSION ViewModelCache takeParkedNewChat vm=\(vm.vmInstanceId)")
        return vm
    }

    /// Back on screen (e.g. a page pushed over the new chat was popped): it is in use again, so another new
    /// chat must not take it.
    func unparkNewChat(_ vm: AIChatViewModel) {
        parkedNewChats.remove(vm, now: parkedDraftClock())
    }

    /// Move a draft ViewModel into the cache once its session ID is assigned.
    func cacheDraft(_ vm: AIChatViewModel, sessionId: String) {
        cache[sessionId] = vm
        touch(sessionId)
        logger.info("🔄SESSION ViewModelCache cacheDraft session=\(sessionId) vm=\(vm.vmInstanceId)")
        evictIfOverCap(keeping: sessionId)
    }

    // MARK: - LRU eviction

    /// Whether `sessionId` is the session of a child job (delegate_task or scheduled child-of-current) the
    /// registry knows.
    static func isChildJobSession(_ sessionId: String) -> Bool {
        AgentJobRegistry.shared.jobs.values.contains { $0.target.isChildOfCurrent && $0.runSessionId == sessionId }
    }

    /// Sessions shown somewhere other than the main chat screen (which `AIChatViewModel.activeSessionId`
    /// covers) - today the sub agent transcript sheet.
    private var onScreenClaims: [String: Int] = [:]

    func setOnScreen(_ sessionId: String, _ visible: Bool) {
        let n = (onScreenClaims[sessionId] ?? 0) + (visible ? 1 : -1)
        onScreenClaims[sessionId] = n > 0 ? n : nil
    }

    /// True while some surface shows `sessionId`.
    func isOnScreen(_ sessionId: String) -> Bool {
        onScreenClaims[sessionId] != nil || sessionId == AIChatViewModel.activeSessionId
    }

    /// Pool sizes for diagnostics and tests: (normal, child) cached vm counts.
    var poolCounts: (normal: Int, child: Int) {
        let child = cache.keys.filter { poolKind($0) == .child }.count
        return (cache.count - child, child)
    }

    /// Mark a session as most-recently-used.
    private func touch(_ sessionId: String) {
        lruOrder.removeAll { $0 == sessionId }
        lruOrder.append(sessionId)
    }

    /// Evict least-recently-used, non-processing VMs down to `softCap`.
    private func isEvictable(_ sessionId: String, _ vm: AIChatViewModel) -> Bool {
        if vm.isProcessing { return false }
        if isOnScreen(sessionId) { return false }
        if SessionActivityTracker.shared.activeSessions.contains(sessionId) { return false }
        if AgentJobRegistry.shared.hasActiveChildren(parent: sessionId) { return false }
        return true
    }

    /// Each pool is swept against its OWN cap, so a burst of sub agents can no longer evict the
    /// conversations the user is working in (and vice versa).
    private func evictIfOverCap(keeping: String? = nil) {
        evictPool(.normal, cap: Self.softCap, keeping: keeping)
        evictPool(.child, cap: Self.childSoftCap, keeping: keeping)
    }

    private func poolKind(_ sessionId: String) -> PoolKind {
        poolKinds[sessionId] ?? .normal
    }

    private func evictPool(_ kind: PoolKind, cap: Int, keeping: String? = nil) {
        let members = lruOrder.filter { poolKind($0) == kind && cache[$0] != nil }
        guard members.count > cap else { return }
        var overflow = members.count - cap
        for sessionId in members where overflow > 0 {
            guard sessionId != keeping, let vm = cache[sessionId], isEvictable(sessionId, vm) else { continue }
            evict(sessionId, vm: vm, reason: "over \(kind.rawValue)Cap(\(cap))")
            overflow -= 1
        }
    }

    /// On a memory warning, drop every evictable cached VM (and its messages / agentHistory /
    /// parsed-markdown trees).
    private func evictOnMemoryWarning() {
        let victims = cache.filter { isEvictable($0.key, $0.value) }
        for (sessionId, vm) in victims {
            evict(sessionId, vm: vm, reason: "memory warning")
        }
        let renderers = SelectableMarkdownView.dropAllRenderers()
        logger.info("🔄SESSION ViewModelCache memory-warning evicted \(victims.count) VM(s), \(self.cache.count) remain, dropped \(renderers) renderer(s)")
    }

    /// Evicting is a RELEASE, never a cancel.
    private func evict(_ sessionId: String, vm: AIChatViewModel, reason: String) {
        vm.releaseForEviction()
        cache.removeValue(forKey: sessionId)
        poolKinds.removeValue(forKey: sessionId)
        lruOrder.removeAll { $0 == sessionId }
        staleSessionIds.remove(sessionId)
        logger.info("🔄SESSION ViewModelCache EVICT session=\(sessionId) vm=\(vm.vmInstanceId) (\(reason))")
    }

    // MARK: - Background UI Suspension

    /// Suspend streaming UI updates on ALL cached VMs that are actively processing.
    func suspendAllStreamingUI() {
        for (_, vm) in cache where vm.isProcessing {
            vm.setStreamingUIUpdatesSuspended(true)
        }
    }

    /// Suspend every streaming vm across a WHOLE-TREE re-mount, then resume after `seconds`.
    func suspendAllForTreeRemount(resumeAfter seconds: TimeInterval = 0.4) {
        var suspended: [AIChatViewModel] = []
        for (_, vm) in cache where vm.isProcessing {
            vm.setSuspendedForTransition(true)
            suspended.append(vm)
        }
        guard !suspended.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            for vm in suspended { vm.setSuspendedForTransition(false) }
        }
    }

    /// Resume streaming UI updates on ALL cached VMs, flushing any chunks that accumulated while
    /// backgrounded.
    func resumeAllStreamingUI() {
        var cleared = 0
        for (_, vm) in cache where vm.streamingUIUpdatesSuspended {
            vm.setStreamingUIUpdatesSuspended(false)
            cleared += 1
        }
        if cleared > 0 {
            logger.info("[SuspendState] resumeAllStreamingUI cleared \(cleared) suspended VM(s)")
            for (sid, vm) in cache where vm.isProcessing {
                NotificationCenter.default.post(name: .sessionDidUpdate, object: sid)
            }
        }
    }

    // MARK: - Pending Transfer

    /// Stash for input content being moved to another session.
    struct PendingTransfer {
        let targetId: String
        let inputText: String
        let attachments: [InputAttachment]
        let createdAt: Date

        /// A transfer that was never consumed this long after being staged has missed its navigation; it must
        /// not ambush a later session.
        static let staleAfter: TimeInterval = 30

        var isStale: Bool { Date().timeIntervalSince(createdAt) > Self.staleAfter }

        init(targetId: String, inputText: String, attachments: [InputAttachment]) {
            self.targetId = targetId
            self.inputText = inputText
            self.attachments = attachments
            self.createdAt = Date()
        }
    }

    /// Set by MoveToSessionSheet, consumed by AIChatView on appear - but only by the view whose session id
    /// matches `targetId`.
    static var pendingTransfer: PendingTransfer?

    // MARK: - Move-to seed  [T-ios-moveto-seed]

    /// The most recent session list any surface has loaded, kept so the "Move to…" sheet can paint
    /// populated on its first frame instead of waiting on the ChatStore actor.
    private(set) static var recentSessionsSeed: [ChatSession] = []

    /// Record a freshly-loaded list as the seed.
    static func noteSessionsLoaded(_ sessions: [ChatSession]) {
        let visible = sessions.filter { !$0.isChild }
        guard !visible.isEmpty else { return }
        recentSessionsSeed = Array(visible.prefix(MoveToSeedLimit))
    }

    /// Cap on the stored seed.
    static let MoveToSeedLimit = 50

    /// Drop a staged transfer, deleting any attachment files it still owns so a discarded move does not
    /// leak cache entries.
    static func discardPendingTransfer(reason: String) {
        guard let transfer = pendingTransfer else { return }
        pendingTransfer = nil
        for a in transfer.attachments {
            try? FileManager.default.removeItem(at: a.cacheURL)
        }
        logger.info("[MoveTo] Discarded pending transfer for target=\(transfer.targetId) reason=\(reason)")
    }
}

