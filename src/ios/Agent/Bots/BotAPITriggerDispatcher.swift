//
//  BotAPITriggerDispatcher.swift
//  Psyche
//

import Foundation

final class BotAPITriggerDispatcher: @unchecked Sendable {
    static let defaultReadyTimeout: TimeInterval = 15
    static let completedTTL: TimeInterval = BotAPIThreadStore.completedTTL
    static let activeTTL: TimeInterval = BotAPIThreadStore.activeTTL
    static let maxTrackedThreads = BotAPIThreadStore.maxTrackedThreads

    private struct ThreadKey: Hashable, Sendable {
        let botId: String
        let threadId: String
    }

    private struct SessionCacheEntry {
        let botId: String
        let threadId: String
        var reply: String?
        var updatedAt: Date?
        var isRunning: Bool
        var fetchedAt: Date
    }

    private let lock = NSLock()
    private let store: BotAPIThreadStore
    private let now: @Sendable () -> Date
    private let readyTimeout: TimeInterval

    /// Turns being driven by this dispatcher instance, including the phase while a turn is waiting for
    /// approval.
    private var inFlight: Set<ThreadKey> = []
    /// Persisted working/needsApproval records loaded from disk whose live status has not been verified
    /// against ChatStore/runtime yet.
    private var pendingValidation: Set<ThreadKey> = []
    /// Last known ChatStore snapshot for Bot sessions (UI-created sessions and dispatcher turns alike),
    /// readable synchronously by `threadStatus`.
    private var sessionCache: [ThreadKey: SessionCacheEntry] = [:]
    private var validatingKeys: Set<ThreadKey> = []
    private var refreshingThreadIds: Set<String> = []
    private var pendingRefreshThreadIds: Set<String> = []
    private var notificationObservers: [NSObjectProtocol] = []

    init(
        now: @escaping @Sendable () -> Date = { Date() },
        readyTimeout: TimeInterval = BotAPITriggerDispatcher.defaultReadyTimeout,
        store: BotAPIThreadStore? = nil
    ) {
        self.now = now
        self.readyTimeout = readyTimeout
        let resolvedStore = store ?? BotAPIThreadStore(now: now)
        self.store = resolvedStore

        var staleKeys: Set<ThreadKey> = []
        for record in resolvedStore.allRecords() where record.state.isActive {
            staleKeys.insert(ThreadKey(botId: record.botId, threadId: record.threadId))
        }
        self.pendingValidation = staleKeys

        installSessionObservers()

        Task { @MainActor [weak self] in
            await self?.warmSessionCache()
        }
    }

    deinit {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func installSessionObservers() {
        let center = NotificationCenter.default
        let handler: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let threadId = notification.object as? String, !threadId.isEmpty else { return }
            self?.scheduleSessionRefresh(threadId: threadId)
        }
        let deletionHandler: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let ids = notification.userInfo?["ids"] as? [String] else { return }
            for id in ids where !id.isEmpty {
                self?.scheduleSessionRefresh(threadId: id)
            }
        }
        notificationObservers = [
            center.addObserver(forName: .sessionDidCreate, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionDidUpdate, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionAgentLoopDidEnd, object: nil, queue: nil, using: handler),
            center.addObserver(forName: .sessionsDeletedElsewhere, object: nil, queue: nil, using: deletionHandler)
        ]
    }

    // MARK: - BotThreadStatusProvider

    /// Looks up the latest known state for a Bot thread.
    func threadStatus(botId: String, threadId: String) -> BotThreadState? {
        guard !botId.isEmpty, !threadId.isEmpty else { return nil }
        let key = ThreadKey(botId: botId, threadId: threadId)
        let trackerActive = SessionActivityTracker.isActiveThreadSafe(threadId)
        let currentTime = now()
        var validationToSchedule: ThreadKey?
        var refreshThread = false
        var outcome: BotThreadState?

        lock.lock()
        let inFlightNow = inFlight.contains(key)
        let cached = sessionCache[key]
        let record = store.record(botId: botId, threadId: threadId)

        if let record {
            switch record.state {
            case .completed(let reply):
                if inFlightNow {
                    outcome = .working
                } else if trackerActive || cached?.isRunning == true {
                    refreshThread = true
                    outcome = .working
                } else if let cached {
                    outcome = .completed(reply: cached.reply ?? reply)
                    if currentTime.timeIntervalSince(cached.fetchedAt) > 5 {
                        refreshThread = true
                    }
                } else {
                    outcome = .completed(reply: reply)
                }
            case .working:
                if inFlightNow || trackerActive {
                    outcome = .working
                } else if pendingValidation.contains(key) {
                    validationToSchedule = key
                } else if let cached, cached.isRunning {
                    outcome = .working
                    refreshThread = true
                } else {
                    pendingValidation.insert(key)
                    validationToSchedule = key
                }
            case .needsApproval:
                if inFlightNow {
                    outcome = .needsApproval
                } else if trackerActive {
                    outcome = .working
                } else if pendingValidation.contains(key) {
                    validationToSchedule = key
                } else if let cached, cached.isRunning {
                    outcome = .needsApproval
                    refreshThread = true
                } else {
                    pendingValidation.insert(key)
                    validationToSchedule = key
                }
            }
        }

        if outcome == nil {
            if let cached {
                let running = inFlightNow || trackerActive || cached.isRunning
                let reply = cached.reply ?? ""
                outcome = running ? .working : .completed(reply: reply)
                if !inFlightNow && !trackerActive {
                    let age = currentTime.timeIntervalSince(cached.fetchedAt)
                    if cached.isRunning || age > 5 {
                        refreshThread = true
                    }
                }
            } else if !inFlightNow && !trackerActive {
                refreshThread = true
            }
        }
        lock.unlock()

        if let validationToSchedule {
            scheduleValidationIfNeeded(for: validationToSchedule)
        }
        if refreshThread {
            scheduleSessionRefresh(threadId: threadId)
        }
        return outcome
    }

    // MARK: - BotTriggerDispatcher

    /// Synchronous bridge.
    func dispatch(_ dispatch: BotTriggerDispatch) -> BotTriggerOutcome {
        let waiter = TurnWaiter()
        Task { @MainActor [weak self] in
            await self?.perform(dispatch, waiter: waiter)
        }

        guard let ready = waiter.waitReady(timeout: readyTimeout) else {
            return .failed(reason: "Timed out preparing Bot turn")
        }
        if !ready.willComplete {
            return ready.outcome
        }
        guard case .working(let threadId) = ready.outcome else {
            return ready.outcome
        }

        let waitMs = max(0, dispatch.waitMilliseconds)
        if waitMs == 0 {
            return .working(threadId: threadId)
        }
        let deadline = Date().addingTimeInterval(Double(waitMs) / 1000)
        let remaining = max(0, deadline.timeIntervalSinceNow)
        if let done = waiter.waitDone(timeout: remaining) {
            return done
        }
        return .working(threadId: threadId)
    }

    // MARK: - MainActor work

    @MainActor
    private func perform(_ dispatch: BotTriggerDispatch, waiter: TurnWaiter) async {
        guard let profile = await resolveBot(id: dispatch.botId) else {
            _ = waiter.resolveReady(.failed(reason: "Bot not found"), willComplete: false)
            return
        }
        if BotPausePolicy.isPaused(profile) {
            _ = waiter.resolveReady(.failed(reason: "Bot is paused"), willComplete: false)
            return
        }

        let thread: ChatSession
        if let requestedThreadId = dispatch.threadId, !requestedThreadId.isEmpty {
            let threads = await BotStore.shared.listThreads(for: profile.id, includeArchived: true)
            guard let existing = threads.first(where: { $0.id == requestedThreadId }) else {
                _ = waiter.resolveReady(.failed(reason: "Unknown thread"), willComplete: false)
                return
            }
            thread = existing
        } else {
            guard let active = await BotStore.shared.openOrCreateActiveSession(for: profile.id) else {
                _ = waiter.resolveReady(.failed(reason: "No session available"), willComplete: false)
                return
            }
            thread = active
        }

        if waiter.isAbandoned {
            return
        }

        var stagedImageURL: URL?
        if let image = dispatch.image {
            switch BotAPIImageStaging.stage(image, botId: profile.id) {
            case .failure(let error):
                _ = waiter.resolveReady(.failed(reason: "invalid_image: \(error)"), willComplete: false)
                return
            case .success(let url):
                stagedImageURL = url
            }
        }
        defer {
            if let stagedImageURL {
                BotAPIImageStaging.cleanup(stagedImageURL)
            }
        }

        let key = ThreadKey(botId: profile.id, threadId: thread.id)
        if let busy = reserveTurn(key: key) {
            _ = waiter.resolveReady(busy, willComplete: false)
            return
        }

        let runtime: any BotRuntime
        if let registered = BotRuntimeRegistry.shared.runtime(for: profile.executionTarget) {
            runtime = registered
        } else {
            runtime = LocalSwiftBotRuntime.shared
        }

        let request = BotTurnRequest(
            botId: profile.id,
            sessionId: thread.id,
            prompt: dispatch.prompt,
            initiator: .person,
            attachments: stagedImageURL.map { [$0] } ?? []
        )
        let stream = runtime.sendTurn(request)
        let accepted = waiter.resolveReady(.working(threadId: thread.id), willComplete: true)
        guard accepted else {
            runtime.cancel(sessionId: thread.id)
            removeTurn(key: key)
            return
        }

        let sessionId = thread.id
        let approvalMonitor = Task { @MainActor [weak self] in
            var wasPending = false
            while !Task.isCancelled {
                let pending = !BotApprovalCenter.shared.pendingApprovals(inSession: sessionId).isEmpty
                if pending != wasPending {
                    wasPending = pending
                    guard let self else { return }
                    if pending {
                        self.markNeedsApproval(key: key)
                        waiter.resolveDone(.needsApproval(threadId: sessionId))
                    } else {
                        self.resumeWorking(key: key)
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 200_000_000)
                } catch {
                    break
                }
            }
        }

        var finalText: String?
        var failureReason: String?
        for await event in stream {
            switch event {
            case .completed(let text):
                finalText = text
            case .failed(let message):
                failureReason = message
            case .cancelled:
                if failureReason == nil {
                    failureReason = "Turn cancelled"
                }
            case .started, .textDelta, .toolActivity:
                break
            }
        }
        approvalMonitor.cancel()

        if let finalText {
            completeTurn(key: key, reply: finalText)
            waiter.resolveDone(.completed(reply: finalText, threadId: thread.id))
        } else {
            removeTurn(key: key)
            let reason = failureReason ?? "Bot did not return a reply"
            AppLogger(category: "BotAPI").warning("Bot API turn failed for bot \(profile.id): \(reason)")
            waiter.resolveDone(.failed(reason: reason))
        }
    }

    @MainActor
    private func resolveBot(id: String) async -> BotProfile? {
        if let cached = BotStore.shared.bot(id: id) {
            return cached
        }
        if let fromChat = await ChatStore.shared.getBot(id) {
            return fromChat
        }
        await BotStore.shared.reload()
        if let reloaded = BotStore.shared.bot(id: id) {
            return reloaded
        }
        return await ChatStore.shared.getBot(id)
    }

    // MARK: - ChatStore session fallback / warm cache

    /// Populates the fallback cache for every Bot session in ChatStore and verifies any persisted active
    /// records left over from a previous launch.
    @MainActor
    private func warmSessionCache() async {
        let sessions = await ChatStore.shared.listSessions()
        for session in sessions where session.botId != nil {
            await applySessionSnapshot(session)
        }

        lock.lock()
        let knownKeys = Set(sessions.compactMap { session -> ThreadKey? in
            guard let botId = session.botId, !botId.isEmpty else { return nil }
            return ThreadKey(botId: botId, threadId: session.id)
        })
        let obsoleteKeys = sessionCache.keys.filter { !knownKeys.contains($0) }
        for key in obsoleteKeys {
            sessionCache.removeValue(forKey: key)
        }
        let keysToValidate = Array(pendingValidation)
        lock.unlock()

        for key in keysToValidate {
            scheduleValidationIfNeeded(for: key)
        }
    }

    /// Reads one persisted active record back from ChatStore/runtime.
    @MainActor
    private func validateStaleRecord(_ key: ThreadKey) async {
        defer {
            lock.lock()
            validatingKeys.remove(key)
            lock.unlock()
        }

        let runningAtStart = isSessionRunningOnMain(botId: key.botId, threadId: key.threadId)
        lock.lock()
        let inFlightAtStart = inFlight.contains(key)
        let stillPending = pendingValidation.contains(key)
        if inFlightAtStart || runningAtStart || !stillPending {
            pendingValidation.remove(key)
            lock.unlock()
            return
        }
        lock.unlock()

        let session = await ChatStore.shared.getSession(key.threadId)
        let matchingSession: ChatSession? = (session?.botId == key.botId) ? session : nil
        let reply: String?
        if let matchingSession {
            let messages = await ChatStore.shared.loadMessages(sessionId: matchingSession.id)
            reply = Self.lastAssistantReply(in: messages)
        } else {
            reply = nil
        }

        let runningAfter = isSessionRunningOnMain(botId: key.botId, threadId: key.threadId)
        let fetchedAt = now()

        lock.lock()
        if inFlight.contains(key) {
            pendingValidation.remove(key)
            lock.unlock()
            return
        }
        if runningAfter {
            let state = store.state(botId: key.botId, threadId: key.threadId)
            if state == .needsApproval {
                _ = store.setState(botId: key.botId, threadId: key.threadId, state: .working)
            }
            pendingValidation.remove(key)
            lock.unlock()
            return
        }
        if let matchingSession {
            _ = store.setState(
                botId: key.botId,
                threadId: key.threadId,
                state: .completed(reply: reply ?? "")
            )
            sessionCache[key] = SessionCacheEntry(
                botId: key.botId,
                threadId: key.threadId,
                reply: reply,
                updatedAt: matchingSession.updatedAt,
                isRunning: false,
                fetchedAt: fetchedAt
            )
        } else {
            _ = store.remove(botId: key.botId, threadId: key.threadId)
            sessionCache.removeValue(forKey: key)
        }
        pendingValidation.remove(key)
        lock.unlock()
    }

    private func scheduleValidationIfNeeded(for key: ThreadKey) {
        lock.lock()
        guard pendingValidation.contains(key),
              !inFlight.contains(key),
              !validatingKeys.contains(key) else {
            lock.unlock()
            return
        }
        validatingKeys.insert(key)
        lock.unlock()
        Task { @MainActor [weak self] in
            await self?.validateStaleRecord(key)
        }
    }

    /// Coalesces refresh requests for one threadId on the MainActor.
    private func scheduleSessionRefresh(threadId: String) {
        guard !threadId.isEmpty else { return }
        lock.lock()
        if refreshingThreadIds.contains(threadId) {
            pendingRefreshThreadIds.insert(threadId)
            lock.unlock()
            return
        }
        refreshingThreadIds.insert(threadId)
        lock.unlock()
        Task { @MainActor [weak self] in
            await self?.refreshSessionFromChatStore(threadId: threadId)
        }
    }

    @MainActor
    private func refreshSessionFromChatStore(threadId: String) async {
        while true {
            await refreshOnceFromChatStore(threadId: threadId)
            lock.lock()
            refreshingThreadIds.remove(threadId)
            if pendingRefreshThreadIds.remove(threadId) != nil {
                refreshingThreadIds.insert(threadId)
                lock.unlock()
                continue
            }
            lock.unlock()
            return
        }
    }

    @MainActor
    private func refreshOnceFromChatStore(threadId: String) async {
        let session = await ChatStore.shared.getSession(threadId)
        guard let session else {
            forgetThread(threadId: threadId)
            return
        }
        await applySessionSnapshot(session)
    }

    @MainActor
    private func applySessionSnapshot(_ session: ChatSession) async {
        guard let botId = session.botId, !botId.isEmpty else {
            forgetThread(threadId: session.id)
            return
        }
        let key = ThreadKey(botId: botId, threadId: session.id)
        let snapshotStartedAt = now()
        let running = isSessionRunningOnMain(botId: botId, threadId: session.id)
        let messages = await ChatStore.shared.loadMessages(sessionId: session.id)
        let reply = Self.lastAssistantReply(in: messages)
        let fetchedAt = now()

        lock.lock()
        let record = store.record(botId: botId, threadId: session.id)
        let hasInFlight = inFlight.contains(key)
        if !hasInFlight, let record, record.updatedAt > snapshotStartedAt {
            pendingValidation.remove(key)
            lock.unlock()
            return
        }
        sessionCache[key] = SessionCacheEntry(
            botId: botId,
            threadId: session.id,
            reply: reply,
            updatedAt: session.updatedAt,
            isRunning: running,
            fetchedAt: fetchedAt
        )
        if !hasInFlight && !running {
            if record?.state.isActive == true {
                _ = store.setState(
                    botId: botId,
                    threadId: session.id,
                    state: .completed(reply: reply ?? "")
                )
            } else if let existing = record,
                      case .completed(let existingReply) = existing.state,
                      existingReply != (reply ?? "") {
                _ = store.setState(
                    botId: botId,
                    threadId: session.id,
                    state: .completed(reply: reply ?? "")
                )
            }
        }
        pendingValidation.remove(key)
        lock.unlock()
    }

    /// Called when ChatStore no longer has the session (or the row is not a Bot session): drop cached
    /// fallbacks and any non-live persisted record so `threadStatus` returns nil (router 404).
    private func forgetThread(threadId: String) {
        lock.lock()
        let cacheKeys = sessionCache.keys.filter { $0.threadId == threadId }
        for key in cacheKeys {
            sessionCache.removeValue(forKey: key)
        }
        lock.unlock()

        let records = store.allRecords().filter { $0.threadId == threadId }
        for record in records {
            let key = ThreadKey(botId: record.botId, threadId: record.threadId)
            lock.lock()
            let live = inFlight.contains(key) || SessionActivityTracker.isActiveThreadSafe(threadId)
            if !live {
                pendingValidation.remove(key)
            }
            lock.unlock()
            if !live {
                _ = store.remove(botId: record.botId, threadId: record.threadId)
            }
        }
    }

    @MainActor
    private func isSessionRunningOnMain(botId: String, threadId: String) -> Bool {
        if SessionActivityTracker.shared.activeSessions.contains(threadId) {
            return true
        }
        let runtime: any BotRuntime
        if let profile = BotStore.shared.bot(id: botId),
           let registered = BotRuntimeRegistry.shared.runtime(for: profile.executionTarget) {
            runtime = registered
        } else {
            runtime = LocalSwiftBotRuntime.shared
        }
        return runtime.isRunning(sessionId: threadId)
    }

    private static func lastAssistantReply(in messages: [RawMessage]) -> String? {
        guard let last = messages.last(where: { $0.role == .assistant && !$0.isInternalBridge }) else {
            return nil
        }
        let text = last.parts.compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }.joined()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }

    // MARK: - Thread records

    /// Reserves `key` as `.working`.
    private func reserveTurn(key: ThreadKey) -> BotTriggerOutcome? {
        lock.lock()
        defer { lock.unlock() }
        if let record = store.record(botId: key.botId, threadId: key.threadId) {
            let tracking = SessionActivityTracker.isActiveThreadSafe(key.threadId)
            let isPendingValidation = pendingValidation.contains(key)
            let verifiedRunning = inFlight.contains(key)
                || tracking
                || !isPendingValidation
            if record.state.isActive && verifiedRunning {
                switch record.state {
                case .working:
                    return .working(threadId: key.threadId)
                case .needsApproval:
                    if isPendingValidation && !inFlight.contains(key) {
                        return .working(threadId: key.threadId)
                    }
                    return .needsApproval(threadId: key.threadId)
                case .completed:
                    break
                }
            }
        }
        inFlight.insert(key)
        pendingValidation.remove(key)
        _ = store.setState(botId: key.botId, threadId: key.threadId, state: .working)
        return nil
    }

    private func markNeedsApproval(key: ThreadKey) {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight.contains(key) else { return }
        _ = store.setState(botId: key.botId, threadId: key.threadId, state: .needsApproval)
    }

    private func resumeWorking(key: ThreadKey) {
        lock.lock()
        defer { lock.unlock() }
        guard inFlight.contains(key) else { return }
        _ = store.setState(botId: key.botId, threadId: key.threadId, state: .working)
    }

    private func completeTurn(key: ThreadKey, reply: String) {
        let timestamp = now()
        lock.lock()
        defer { lock.unlock() }
        inFlight.remove(key)
        pendingValidation.remove(key)
        _ = store.setState(
            botId: key.botId,
            threadId: key.threadId,
            state: .completed(reply: reply)
        )
        sessionCache[key] = SessionCacheEntry(
            botId: key.botId,
            threadId: key.threadId,
            reply: reply,
            updatedAt: timestamp,
            isRunning: false,
            fetchedAt: timestamp
        )
    }

    private func removeTurn(key: ThreadKey) {
        lock.lock()
        defer { lock.unlock() }
        inFlight.remove(key)
        pendingValidation.remove(key)
        _ = store.remove(botId: key.botId, threadId: key.threadId)
    }
}

// MARK: - TurnWaiter

/// Coordinates the synchronous `dispatch` caller with the MainActor task.
private final class TurnWaiter: @unchecked Sendable {
    struct ReadyResult {
        let outcome: BotTriggerOutcome
        let willComplete: Bool
    }

    private let lock = NSLock()
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let doneSemaphore = DispatchSemaphore(value: 0)

    private var readyOutcome: BotTriggerOutcome?
    private var readyWillComplete = false
    private var doneOutcome: BotTriggerOutcome?
    private var abandoned = false

    var isAbandoned: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandoned
    }

    /// Returns false when the caller already timed out / the result was set.
    @discardableResult
    func resolveReady(_ outcome: BotTriggerOutcome, willComplete: Bool) -> Bool {
        lock.lock()
        guard !abandoned, readyOutcome == nil else {
            lock.unlock()
            return false
        }
        readyOutcome = outcome
        readyWillComplete = willComplete
        lock.unlock()
        readySemaphore.signal()
        return true
    }

    func resolveDone(_ outcome: BotTriggerOutcome) {
        lock.lock()
        guard !abandoned, doneOutcome == nil else {
            lock.unlock()
            return
        }
        doneOutcome = outcome
        lock.unlock()
        doneSemaphore.signal()
    }

    func waitReady(timeout: TimeInterval) -> ReadyResult? {
        if readySemaphore.wait(timeout: .now() + max(0, timeout)) != .success {
            abandon()
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        guard let readyOutcome else { return nil }
        return ReadyResult(outcome: readyOutcome, willComplete: readyWillComplete)
    }

    func waitDone(timeout: TimeInterval) -> BotTriggerOutcome? {
        if doneSemaphore.wait(timeout: .now() + max(0, timeout)) != .success {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return doneOutcome
    }

    private func abandon() {
        lock.lock()
        abandoned = true
        lock.unlock()
    }
}
