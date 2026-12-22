import ActivityKit
import Foundation
import UIKit
import os.log

private let logger = AppLogger(category: "LiveActivity")

@MainActor
final class AgentLiveActivityManager {
    /// relevanceScore on every content the implementation send.
    nonisolated static let relevanceScoreKey = "bka.laRelevanceScore"
    nonisolated static var relevanceScore: Double {
        (UserDefaults.standard.object(forKey: relevanceScoreKey) as? Double) ?? 100
    }

    static let shared = AgentLiveActivityManager()
    private init() {}

    private var currentActivity: Any?
    private var startTime: Date?

    /// Read-only view of the current task's start time, so Privacy Mode notifications can report elapsed
    /// duration ("1 task completed · 2m 15s") without introducing separate time tracking.
    var taskStartTime: Date? { startTime }
    private var carouselIndex: Int = 0
    private var updateCount: Int = 0
    /// Toggled on every Live Activity refresh to alternate the Dynamic Island minimal icon between the
    /// latest-tool icon and the session-count badge.
    private var minimalShowsTool: Bool = false
    private var lastPushedState: Any?
    private var lastPushDate: Date = .distantPast
    private var pendingState: Any?
    private var pendingPushWorkItem: DispatchWorkItem?

    private var lastRenewDate: Date = .distantPast
    private static let minRenewInterval: TimeInterval = 5.0

    /// When a renew ends the old activity but the restart fails because the app slipped to the background
    /// mid-renew ("Target is not foreground").
    private var pendingStartState: Any?

    /// True after `finishActivity()` flips the Live Activity to its completed resting state but leaves it
    /// on screen.
    private var awaitingDismissal = false
    private var isFinishing = false

    private static let isActivityKitAvailable: Bool = {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac {
            return false
        }
        guard #available(iOS 16.2, *) else { return false }
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard #available(iOS 17.0, *) else {
                logger.info("[LiveActivity][probe] unavailable: iPad on iPadOS 16.x")
                return false
            }
        }
        guard let handle = dlopen("/System/Library/Frameworks/ActivityKit.framework/ActivityKit", RTLD_LAZY) else {
            logger.info("[LiveActivity][probe] unavailable: dlopen failed")
            return false
        }
        guard dlsym(handle, "$s11ActivityKit0A0CMn") != nil else {
            logger.info("[LiveActivity][probe] unavailable: Activity descriptor symbol missing")
            return false
        }
        return true
        #endif
    }()

    /// Shared "can this device show Live Activities at all" check - the same hardened runtime probe the
    /// manager gates every ActivityKit call on.
    static var isLiveActivitySupported: Bool { isActivityKitAvailable }

    func cleanupStaleActivities(source: String = "?") {
        guard Self.isActivityKitAvailable else {
            logger.info("[LiveActivity][cleanup src=\(source)] skipped: ActivityKit unavailable")
            return
        }
        if #available(iOS 16.2, *) {
            _cleanupStaleActivities(source: source)
        }
    }

    /// User preference gate (Settings → Background → Live Activity, default ON).
    private static var isUserEnabled: Bool {
        (UserDefaults.standard.object(forKey: "liveActivityEnabled") as? Bool) ?? true
    }

    func startActivity(sessions: [LiveSessionSnapshot]) {
        guard Self.isActivityKitAvailable, Self.isUserEnabled else { return }
        if #available(iOS 16.2, *) {
            _startActivity(sessions: sessions)
        }
    }

    func updateActivity(sessions: [LiveSessionSnapshot]) {
        guard Self.isActivityKitAvailable, Self.isUserEnabled else { return }
        if #available(iOS 16.2, *) {
            _updateActivity(sessions: sessions)
        }
    }

    func endActivity() {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            _endActivity()
        }
    }

    /// Mark a single session as completed while other sessions are still running.
    func markSessionCompleted(sessionId: String, lastMessage: String) {
        guard Self.isActivityKitAvailable, Self.isUserEnabled else { return }
        if #available(iOS 16.2, *) {
            _markSessionCompleted(sessionId: sessionId, lastMessage: lastMessage)
        }
    }

    /// Soft-finish: when the last task ends, DON'T tear the Live Activity down.
    func finishActivity(lastMessages: [String: String] = [:]) async {
        guard Self.isActivityKitAvailable else { return }
        guard Self.isUserEnabled else {
            if #available(iOS 16.2, *) { _endActivity() }
            return
        }
        if #available(iOS 16.2, *) {
            await _finishActivity(lastMessages: lastMessages)
        }
    }

    /// Called when a session is deleted.
    func handleSessionDeleted(_ sessionId: String) {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            _handleSessionDeleted(sessionId)
        }
    }

    /// Called on foreground return.
    func dismissFinishedActivityOnForeground() {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            let completedState = (lastPushedState as? AgentActivityAttributes.ContentState)?.allCompleted == true
            guard awaitingDismissal || completedState else { return }
            logger.info("[LiveActivity][finish] foreground return — dismissing completed activity (awaitingDismissal=\(awaitingDismissal) completedState=\(completedState))")
            _endActivity()
            let remaining = SessionActivityTracker.shared.liveActivitySessions
            if !remaining.isEmpty {
                logger.info("[LiveActivity][finish] \(remaining.count) session(s) still active after dismiss — restarting activity")
                BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "postDismissRecovery")
            }
        }
    }

    // MARK: - Audio state (T-ios-live-activity-audio-toggle)

    /// Current audio state read from the app's global player.
    struct AudioState {
        var isPlaying: Bool
        var isLoaded: Bool
        var title: String
    }

    static func currentAudioState() -> AudioState {
        let v = VoiceOutputState.shared
        return AudioState(isPlaying: !v.speechPaused, isLoaded: v.isReadingAloud, title: "")
    }

    /// True when a reply is being read aloud (playing or paused) - the condition, alongside active
    /// sessions, that should keep a Live Activity on screen.
    static func isAudioActive() -> Bool {
        VoiceOutputState.shared.isReadingAloud
    }

    /// Drive a Live Activity update purely from an audio-state change.
    static let userAudioToggleSource = "liveActivityToggle"

    func audioStateChanged(source: String) {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            _audioStateChanged(source: source)
        }
    }

    @available(iOS 16.2, *)
    private func _audioStateChanged(source: String) {
        let bypassRateLimit = (source == Self.userAudioToggleSource)
        let audio = Self.currentAudioState()
        let sessions = SessionActivityTracker.shared.liveActivitySessions
        logger.info("[LiveActivity][audio] src=\(source) isPlaying=\(audio.isPlaying) isLoaded=\(audio.isLoaded) sessions=\(sessions.count) hasActivity=\(self.currentActivity != nil)")

        if !audio.isLoaded && sessions.isEmpty {
            if currentActivity != nil && !awaitingDismissal {
                logger.info("[LiveActivity][audio] audio stopped + no sessions — ending activity")
                _endActivity()
            }
            return
        }

        if currentActivity == nil {
            _startActivity(sessions: BackgroundKeepAliveManager.shared.buildLiveSessionSnapshots())
        } else {
            _updateActivity(
                sessions: BackgroundKeepAliveManager.shared.buildLiveSessionSnapshots(),
                bypassRateLimit: bypassRateLimit
            )
        }
    }

    static func currentSoulName() -> String {
        let name = SoulStore.cachedMetadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Psyche" : name
    }

    /// SF Symbol for the most-recently-invoked tool across all active sessions, for the Dynamic Island
    /// minimal icon's "latest tool" frame.
    static func latestToolIcon() -> String {
        guard let toolName = SessionActivityTracker.shared.latestToolName() else { return "" }
        return sfSymbol(forTool: toolName)
    }

    // MARK: - Tool icon mapping

    static func sfSymbol(forTool toolName: String) -> String {
        switch toolName {
        case "browser", "browser_use":          return "globe"
        case "shell", "shell_execute":          return "terminal"
        case "file_read":                       return "doc.text"
        case "file_write":                      return "doc.text.fill"
        case "file_edit":                       return "pencil.line"
        case "read_image":                      return "photo"
        case "memory":                          return "brain.head.profile"
        case "text":                            return "bubble.left"
        case "thinking":                        return "lightbulb.max"
        case "code_interpret":                  return "chevron.left.forwardslash.chevron.right"
        default:                                return "ellipsis.circle"
        }
    }

    static func displayName(forTool toolName: String) -> String {
        switch toolName {
        case "browser", "browser_use":          return "Browser"
        case "shell", "shell_execute":          return "Shell"
        case "file_read":                       return "Read File"
        case "file_write":                      return "Write File"
        case "file_edit":                       return "Edit File"
        case "read_image":                      return "Read Image"
        case "memory":                          return "Memory"
        case "text":                            return "Responding"
        case "thinking":                        return "Thinking"
        case "code_interpret":                  return "Code"
        default:                                return "Working"
        }
    }

    // MARK: - @available implementations

    @available(iOS 16.2, *)
    private func _cleanupStaleActivities(source: String = "?") {
        if source.contains("scenePhase.active") {
            resumePendingStartIfNeeded()
        }
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let stale = Activity<AgentActivityAttributes>.activities
        let staleIds = stale.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][cleanup src=\(source)] enabled=\(enabled) currentActivity.id=\(currentId) systemActivities.count=\(stale.count) systemIds=[\(staleIds)]")

        if currentActivity != nil {
            if awaitingDismissal {
                logger.info("[LiveActivity][cleanup src=\(source)] skip renew: awaitingDismissal — will be dismissed momentarily")
                return
            }
            let sinceLastRenew = Date().timeIntervalSince(lastRenewDate)
            if source.contains("scenePhase.active"),
               !stale.isEmpty,
               let prev = lastPushedState as? AgentActivityAttributes.ContentState,
               !prev.sessions.isEmpty,
               sinceLastRenew >= Self.minRenewInterval {
                let liveIds = SessionActivityTracker.shared.liveActivitySessions
                for sid in completedSessionSnapshots.keys where !liveIds.contains(sid) {
                    completedSessionSnapshots.removeValue(forKey: sid)
                }
                let filteredSessions = prev.sessions.filter { s in
                    liveIds.contains(s.sessionId) || completedSessionSnapshots[s.sessionId] != nil
                }
                guard !filteredSessions.isEmpty else {
                    logger.info("[LiveActivity][cleanup src=\(source)] skip renew: all \(prev.sessions.count) prev session(s) stale vs tracker (liveIds=\(liveIds.count), completed=\(self.completedSessionSnapshots.count))")
                    return
                }
                let liveCount = filteredSessions.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) }
                logger.info("[LiveActivity][cleanup src=\(source)] renewing on foreground return to refresh budget (last renew \(Int(sinceLastRenew))s ago, systemActivities=\(stale.count), sessions \(prev.sessions.count)→\(filteredSessions.count) live=\(liveCount))")
                let state = AgentActivityAttributes.ContentState(
                    activeSessionCount: liveCount,
                    sessions: filteredSessions,
                    carouselIndex: carouselIndex < filteredSessions.count ? carouselIndex : 0,
                    soulName: Self.currentSoulName(),
                    latestToolIcon: prev.latestToolIcon,
                    minimalShowsTool: prev.minimalShowsTool
                )
                renewActivity(with: state)
            } else {
                logger.info("[LiveActivity][cleanup src=\(source)] skip: currentActivity is not nil — assuming this process owns it")
            }
            return
        }
        guard !stale.isEmpty else {
            logger.info("[LiveActivity][cleanup src=\(source)] nothing to clean: systemActivities is empty")
            return
        }
        logger.info("[LiveActivity][cleanup src=\(source)] ending \(stale.count) stale activity(ies) from previous session")
        let finalState = AgentActivityAttributes.ContentState(
            activeSessionCount: 0,
            sessions: [],
            carouselIndex: 0,
            soulName: ""
        )
        let finalContent = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)
        for activity in stale {
            let id = activity.id
            Task {
                await activity.end(finalContent, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][cleanup src=\(source)] ended stale id=\(id)")
                }
            }
        }
    }

    @available(iOS 16.2, *)
    private func _startActivity(sessions: [LiveSessionSnapshot]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            logger.info("[LiveActivity][start] skipped: Activities not enabled in Settings")
            return
        }
        awaitingDismissal = false
        isFinishing = false

        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let stale = Activity<AgentActivityAttributes>.activities
        let staleIds = stale.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][start] pre: currentActivity.id=\(currentId) systemActivities.count=\(stale.count) systemIds=[\(staleIds)] sessions=\(sessions.count)")

        if !stale.isEmpty {
            logger.info("[LiveActivity][start] cleaning up \(stale.count) stale activity(ies) before start: [\(staleIds)]")
            let finalState = AgentActivityAttributes.ContentState(
                activeSessionCount: 0,
                sessions: [],
                carouselIndex: 0,
                soulName: ""
            )
            let finalContent = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)
            for old in stale {
                let id = old.id
                Task {
                    await old.end(finalContent, dismissalPolicy: .immediate)
                    await MainActor.run {
                        logger.info("[LiveActivity][start] cleanup ended id=\(id)")
                    }
                }
            }
        }

        carouselIndex = 0
        lastPushedState = nil
        lastPushDate = .distantPast
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        lastRenewDate = Date()
        let now = Date()
        minimalShowsTool = false

        let liveIds = SessionActivityTracker.shared.liveActivitySessions
        let filteredInput = sessions.filter { liveIds.contains($0.sessionId) }
        let activeSids = Set(filteredInput.map { $0.sessionId })
        for s in filteredInput where s.isScheduledWait {
            completedSessionSnapshots.removeValue(forKey: s.sessionId)
        }
        var merged = filteredInput
        for (sid, snap) in completedSessionSnapshots where !activeSids.contains(sid) {
            merged.append(snap)
        }
        let liveCount = merged.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) }

        for sid in completedSessionSnapshots.keys where !liveIds.contains(sid) {
            completedSessionSnapshots.removeValue(forKey: sid)
        }

        let state = withAudioState(AgentActivityAttributes.ContentState(
            activeSessionCount: liveCount,
            sessions: merged,
            carouselIndex: 0,
            soulName: Self.currentSoulName(),
            latestToolIcon: Self.latestToolIcon(),
            minimalShowsTool: minimalShowsTool
        ))
        let attributes = AgentActivityAttributes(startDate: now)
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            startTime = now
            lastPushedState = state
            lastPushDate = now
            logger.info("[LiveActivity][start] Started activity id=\(activity.id) sessions=\(sessions.count) audioLoaded=\(state.isAudioLoaded)")
        } catch {
            logger.error("[LiveActivity][start] Failed to start: \(error.localizedDescription)")
        }
    }

    /// Per-session completed state, keyed by session ID.
    private var completedSessionSnapshots: [String: LiveSessionSnapshot] = [:]

    /// Session IDs the user has deleted.
    private var deletedSessionIds: Set<String> = []

    @available(iOS 16.2, *)
    private func _handleSessionDeleted(_ sessionId: String) {
        deletedSessionIds.insert(sessionId)
        completedSessionSnapshots.removeValue(forKey: sessionId)

        let system = Activity<AgentActivityAttributes>.activities
        guard currentActivity != nil || !system.isEmpty else {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — no activity on screen, nothing to clean")
            return
        }

        let shown = (lastPushedState as? AgentActivityAttributes.ContentState)?.sessions ?? []
        let remainingShown = shown.filter { $0.sessionId != sessionId }
        let remainingActive = SessionActivityTracker.shared.liveActivitySessions.subtracting([sessionId])

        if !remainingActive.isEmpty {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — \(remainingActive.count) session(s) still active, updating in place")
            BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "sessionDeleted")
            return
        }

        if remainingShown.isEmpty && completedSessionSnapshots.isEmpty {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — no sessions remain, ending activity immediately")
            _endActivity()
            return
        }

        guard shown.count != remainingShown.count else {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — not displayed in activity, no-op")
            return
        }

        guard let activity = currentActivity as? Activity<AgentActivityAttributes>,
              let prev = lastPushedState as? AgentActivityAttributes.ContentState else { return }
        logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — trimming soft-finished activity to \(remainingShown.count) session(s)")
        let state = AgentActivityAttributes.ContentState(
            activeSessionCount: remainingShown.count,
            sessions: remainingShown,
            carouselIndex: 0,
            soulName: prev.soulName,
            latestToolIcon: prev.latestToolIcon,
            minimalShowsTool: false,
            allCompleted: prev.allCompleted
        )
        carouselIndex = 0
        pushState(state, activity: activity)
    }

    @available(iOS 16.2, *)
    private func _markSessionCompleted(sessionId: String, lastMessage: String) {
        guard !deletedSessionIds.contains(sessionId) else {
            logger.info("[LiveActivity][markCompleted] sid=\(sessionId.prefix(8)) — session was deleted, skipping")
            return
        }
        let prev = (lastPushedState as? AgentActivityAttributes.ContentState)?
            .sessions.first { $0.sessionId == sessionId }
        var snap = prev ?? LiveSessionSnapshot(
            sessionId: sessionId, title: AppLocalized("Agent Task"),
            toolIcon: "checkmark.circle.fill", toolStatus: "", loopIteration: 0
        )
        snap.isCompleted = true
        snap.scheduledWaiting = nil
        snap.nextRunAt = nil
        snap.runCounter = nil
        snap.toolIcon = "checkmark.circle.fill"
        snap.toolStatus = AppLocalized("Completed")
        snap.lastMessage = Self.collapseLastMessage(lastMessage)
        completedSessionSnapshots[sessionId] = snap
        logger.info("[LiveActivity][markCompleted] sid=\(sessionId.prefix(8)) — other sessions still active, updating in-place")
        BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "sessionCompleted")
    }

    @available(iOS 16.2, *)
    /// Parameter bypassRateLimit: skip the 3s/5s push throttle.
    private func _updateActivity(sessions: [LiveSessionSnapshot], bypassRateLimit: Bool = false) {
        if currentActivity == nil, !sessions.isEmpty || Self.isAudioActive() {
            logger.info("[LiveActivity][update] currentActivity is nil but sessions=\(sessions.count) audioActive=\(Self.isAudioActive()) — restarting")
            _startActivity(sessions: sessions)
            return
        }
        guard let activity = currentActivity as? Activity<AgentActivityAttributes> else {
            let systemCount = Activity<AgentActivityAttributes>.activities.count
            logger.info("[LiveActivity][update] skipped: currentActivity is nil but systemActivities.count=\(systemCount)")
            return
        }

        let liveIds = SessionActivityTracker.shared.liveActivitySessions
        let filteredInput = sessions.filter { liveIds.contains($0.sessionId) }
        let activeSids = Set(filteredInput.map { $0.sessionId })
        for s in filteredInput where s.isScheduledWait {
            completedSessionSnapshots.removeValue(forKey: s.sessionId)
        }
        var mergedSessions: [LiveSessionSnapshot] = filteredInput.map { s in
            guard let snap = completedSessionSnapshots[s.sessionId] else { return s }
            return snap
        }
        for (sid, snap) in completedSessionSnapshots where !activeSids.contains(sid) {
            mergedSessions.append(snap)
        }
        let liveCount = mergedSessions.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) }

        for sid in completedSessionSnapshots.keys where !liveIds.contains(sid) {
            completedSessionSnapshots.removeValue(forKey: sid)
        }

        if mergedSessions.count > 1 {
            carouselIndex = (carouselIndex + 1) % mergedSessions.count
        } else {
            carouselIndex = 0
        }
        let toolIcon = Self.latestToolIcon()
        minimalShowsTool = toolIcon.isEmpty ? false : !minimalShowsTool

        let state = withAudioState(AgentActivityAttributes.ContentState(
            activeSessionCount: liveCount,
            sessions: mergedSessions,
            carouselIndex: carouselIndex,
            soulName: Self.currentSoulName(),
            latestToolIcon: toolIcon,
            minimalShowsTool: minimalShowsTool
        ))

        if let prev = lastPushedState as? AgentActivityAttributes.ContentState, prev == state {
            logger.info("[LiveActivity][update] #\(self.updateCount) DEDUP-SKIP (state unchanged)")
            return
        }

        let isBackground = UIApplication.shared.applicationState != .active
        let minInterval: TimeInterval = isBackground ? 5.0 : 3.0
        let elapsed = Date().timeIntervalSince(lastPushDate)

        if elapsed < minInterval, !bypassRateLimit {
            pendingState = state
            if pendingPushWorkItem == nil {
                let delay = minInterval - elapsed
                logger.info("[LiveActivity][update] #\(self.updateCount) RATE-LIMIT defer \(String(format: "%.1f", delay))s (bg=\(isBackground))")
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingPushWorkItem = nil
                    guard let pending = self.pendingState as? AgentActivityAttributes.ContentState else { return }
                    self.pendingState = nil
                    self.pushState(pending, activity: activity)
                }
                pendingPushWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
            return
        }

        if bypassRateLimit, elapsed < minInterval {
            logger.info("[LiveActivity][update] #\(self.updateCount) RATE-LIMIT BYPASS (user audio toggle, elapsed=\(String(format: "%.1f", elapsed))s < \(String(format: "%.1f", minInterval))s)")
        }
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        pushState(state, activity: activity)
    }

    /// Overlay the current audio state onto a ContentState right before it is pushed/requested, so every
    /// live/running state (start, update, renew, delete-trim) carries fresh audio fields without editing
    /// each construction site.
    @available(iOS 16.2, *)
    private func withAudioState(_ state: AgentActivityAttributes.ContentState) -> AgentActivityAttributes.ContentState {
        let audio = Self.currentAudioState()
        var s = state
        s.isAudioPlaying = audio.isPlaying
        s.isAudioLoaded = audio.isLoaded
        s.audioTitle = audio.title
        return withPrivacyRedaction(s)
    }

    /// Data-layer redaction: strip every conversation-derived field (session title / tool status / tool
    /// icon / last message) right before the state is pushed.
    @available(iOS 16.2, *)
    private func withPrivacyRedaction(_ state: AgentActivityAttributes.ContentState) -> AgentActivityAttributes.ContentState {
        guard BackgroundKeepAliveManager.shared.liveActivityPrivacyMode else { return state }
        var s = state
        s.privacyMode = true
        s.latestToolIcon = s.allCompleted ? "checkmark.circle.fill" : Self.privacyNeutralIcon
        s.minimalShowsTool = false
        s.sessions = s.sessions.map { snap in
            var redacted = snap
            redacted.title = Self.privacyTaskTitle
            redacted.toolStatus = snap.isCompleted ? "" : Self.privacyWorkingStatus
            redacted.toolIcon = snap.isCompleted ? "checkmark.circle.fill" : Self.privacyNeutralIcon
            redacted.lastMessage = snap.isCompleted ? Self.privacyCompletedStatus : ""
            return redacted
        }
        return s
    }

    /// Neutral placeholders used by Privacy Mode.
    private static var privacyTaskTitle: String { AppLocalized("Agent Task") }
    private static var privacyWorkingStatus: String { AppLocalized("Working…") }
    private static var privacyCompletedStatus: String { AppLocalized("Completed") }
    private static let privacyNeutralIcon = "circle.dashed"

    @available(iOS 16.2, *)
    private func pushState(_ rawState: AgentActivityAttributes.ContentState, activity: Activity<AgentActivityAttributes>) {
        let state = withAudioState(rawState)
        lastPushedState = state
        lastPushDate = Date()
        updateCount += 1
        let count = updateCount
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)
        logger.info("[LiveActivity][push] #\(count) active=\(state.activeSessionCount) sessions=\(state.sessions.count) \(BackgroundKeepAliveManager.shared.liveActivityPushDiag)")
        let t0 = Date()
        Task {
            await activity.update(content)
            logger.info("[LiveActivity][push] #\(count) activity.update() returned in \(Int(Date().timeIntervalSince(t0) * 1000))ms activityState=\(String(describing: activity.activityState))")
        }
    }

    /// Re-create the Live Activity so it is the NEWEST system activity - testing whether the Dynamic
    /// Island's main slot goes to whichever started last.
    func restartForIslandPriority(reason: String) {
        guard #available(iOS 16.2, *) else { return }
        restartForIslandPriorityImpl(reason: reason)
    }

    @available(iOS 16.2, *)
    private func restartForIslandPriorityImpl(reason: String) {
        let appState = UIApplication.shared.applicationState
        guard appState != .background else {
            logger.info("[LiveActivity][islandRestart] skip (\(reason)) - app in background")
            return
        }
        guard let old = currentActivity as? Activity<AgentActivityAttributes>,
              let state = lastPushedState as? AgentActivityAttributes.ContentState else {
            logger.info("[LiveActivity][islandRestart] skip (\(reason)) - no activity / state yet")
            return
        }
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)
        do {
            let fresh = try Activity.request(
                attributes: AgentActivityAttributes(startDate: startTime ?? Date()),
                content: content,
                pushType: nil
            )
            currentActivity = fresh
            lastRenewDate = Date()
            lastPushDate = Date()
            updateCount += 1
            logger.info("[LiveActivity][islandRestart] (\(reason)) new id=\(fresh.id) appState=\(appState.rawValue) - ending old id=\(old.id)")
            Task {
                await old.end(content, dismissalPolicy: .immediate)
                logger.info("[LiveActivity][islandRestart] old id=\(old.id) ended")
            }
        } catch {
            logger.error("[LiveActivity][islandRestart] (\(reason)) request failed, keeping the old one: \(error.localizedDescription)")
        }
    }

    @available(iOS 16.2, *)
    private func renewActivity(with state: AgentActivityAttributes.ContentState, isRetry: Bool = false) {
        guard let oldActivity = currentActivity as? Activity<AgentActivityAttributes> else { return }

        guard UIApplication.shared.applicationState == .active else {
            pendingStartState = state
            if !isRetry {
                logger.info("[LiveActivity][renew] skip: app not foreground (state=\(UIApplication.shared.applicationState.rawValue)) — keeping old id=\(oldActivity.id), scheduling retry")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    guard UIApplication.shared.applicationState == .active else { return }
                    guard self.currentActivity != nil else { return }
                    guard !self.awaitingDismissal else { return }
                    guard self.pendingStartState != nil else { return }
                    self.renewActivity(with: state, isRetry: true)
                }
            } else {
                logger.info("[LiveActivity][renew] retry also skipped (state=\(UIApplication.shared.applicationState.rawValue)) — pendingStartState set for foreground recovery")
            }
            return
        }

        let oldId = oldActivity.id
        let sinceLastRenew = Int(Date().timeIntervalSince(lastRenewDate))
        logger.info("[LiveActivity][renew] ending old id=\(oldId) after \(sinceLastRenew)s to reset budget")

        currentActivity = nil
        let finalContent = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)

        Task {
            await oldActivity.end(finalContent, dismissalPolicy: .immediate)
            logger.info("[LiveActivity][renew] old id=\(oldId) ended")

            let attributes = AgentActivityAttributes(startDate: self.startTime ?? Date())
            let content = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)
            do {
                let newActivity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                self.currentActivity = newActivity
                self.lastRenewDate = Date()
                self.lastPushedState = state
                self.lastPushDate = Date()
                self.updateCount += 1
                self.pendingStartState = nil
                logger.info("[LiveActivity][renew] new id=\(newActivity.id) budget reset OK")
            } catch {
                self.pendingStartState = state
                logger.error("[LiveActivity][renew] Failed to restart: \(error.localizedDescription) — pendingStart set for foreground recovery")
            }
        }
    }

    /// Re-start a Live Activity that a renew ended but couldn't restart (background race).
    @available(iOS 16.2, *)
    private func resumePendingStartIfNeeded() {
        guard let state = pendingStartState as? AgentActivityAttributes.ContentState else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard Self.isActivityKitAvailable, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard currentActivity == nil, !state.sessions.isEmpty else {
            pendingStartState = nil
            return
        }
        let attributes = AgentActivityAttributes(startDate: startTime ?? Date())
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)
        do {
            let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            currentActivity = activity
            lastRenewDate = Date()
            lastPushedState = state
            lastPushDate = Date()
            updateCount += 1
            pendingStartState = nil
            logger.info("[LiveActivity][renew] pendingStart recovered on foreground — new id=\(activity.id)")
        } catch {
            logger.error("[LiveActivity][renew] pendingStart recovery still failed: \(error.localizedDescription)")
        }
    }

    @available(iOS 16.2, *)
    private func _finishActivity(lastMessages provided: [String: String] = [:]) async {
        guard !isFinishing else {
            logger.info("[LiveActivity][finish] already finishing — skip duplicate call")
            return
        }
        isFinishing = true
        defer { isFinishing = false }

        guard let activity = currentActivity as? Activity<AgentActivityAttributes> else {
            logger.info("[LiveActivity][finish] no current activity — falling back to end")
            _endActivity()
            return
        }
        guard let running = lastPushedState as? AgentActivityAttributes.ContentState,
              !running.sessions.isEmpty else {
            logger.info("[LiveActivity][finish] no running snapshot — ending instead")
            _endActivity()
            return
        }

        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil

        let runningSessions = running.sessions.filter { !deletedSessionIds.contains($0.sessionId) }
        guard !runningSessions.isEmpty else {
            logger.info("[LiveActivity][finish] all sessions deleted — ending instead of soft-finish")
            _endActivity()
            return
        }
        awaitingDismissal = true

        let soul = Self.currentSoulName()
        var resolvedMessages: [String: String] = [:]
        for s in runningSessions {
            let raw: String
            if let msg = provided[s.sessionId], !msg.isEmpty {
                raw = msg
            } else {
                raw = await ChatStore.shared.getSession(s.sessionId)?.lastMessage ?? ""
            }
            resolvedMessages[s.sessionId] = Self.collapseLastMessage(raw)
        }
        let completedSessions = runningSessions.map { s -> LiveSessionSnapshot in
            var c = s
            c.isCompleted = true
            c.toolStatus = AppLocalized("Completed")
            c.scheduledWaiting = nil
            c.nextRunAt = nil
            c.runCounter = nil
            c.lastMessage = resolvedMessages[s.sessionId] ?? ""
            return c
        }
        var finishedRaw = AgentActivityAttributes.ContentState(
            activeSessionCount: completedSessions.count,
            sessions: completedSessions,
            carouselIndex: 0,
            soulName: soul,
            latestToolIcon: "checkmark.circle.fill",
            minimalShowsTool: false,
            allCompleted: true
        )
        finishedRaw.finishedAt = Date()
        let finished = withAudioState(finishedRaw)
        guard self.awaitingDismissal,
              self.currentActivity as? Activity<AgentActivityAttributes> != nil else {
            logger.info("[LiveActivity][finish] dropped completed push — activity already dismissed")
            return
        }
        let content = ActivityContent(state: finished, staleDate: nil, relevanceScore: Self.relevanceScore)
        await activity.update(content)
        self.lastPushedState = finished
        self.lastPushDate = Date()
        logger.info("[LiveActivity][finish] activity id=\(activity.id) flipped to completed (\(completedSessions.count) session(s)) — awaiting foreground dismissal")
    }

    /// Collapse a stored last-message body to a single trimmed line, capped.
    private static func collapseLastMessage(_ raw: String) -> String {
        if RawMessage.isInternalBridgeText(raw) {
            return AppLocalized("Task interrupted by a new message")
        }
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(120))
    }

    @available(iOS 16.2, *)
    private func _endActivity() {
        awaitingDismissal = false
        isFinishing = false
        lastPushedState = nil
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        completedSessionSnapshots = [:]
        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let finalState = AgentActivityAttributes.ContentState(
            activeSessionCount: 0,
            sessions: [],
            carouselIndex: 0,
            soulName: ""
        )
        let content = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)

        let all = Activity<AgentActivityAttributes>.activities
        let allIds = all.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][end] currentActivity.id=\(currentId) systemActivities.count=\(all.count) systemIds=[\(allIds)]")
        for activity in all {
            let id = activity.id
            Task {
                await activity.end(content, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][end] ended id=\(id)")
                }
            }
        }

        if let current = currentActivity as? Activity<AgentActivityAttributes>,
           !all.contains(where: { $0.id == current.id }) {
            let id = current.id
            logger.warning("[LiveActivity][end] currentActivity id=\(id) missing from systemActivities — ending directly")
            Task {
                await current.end(content, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][end] orphan currentActivity ended id=\(id)")
                }
            }
        }

        currentActivity = nil
        startTime = nil
        carouselIndex = 0
    }
}
