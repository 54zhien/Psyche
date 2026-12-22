//
//  ContentView+Navigation.swift
//  Psyche
//

import SwiftUI

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

// MARK: - [T-nav-stack-diag] Navigation diagnostics

/// Evidence for "starting a new chat while another session is running pulled that session onto the
/// navigation stack" (the bug 5d912c58f targeted; its mechanism was inferred from a log, never
/// reproduced).
// BEGIN NavDiag
@MainActor
enum NavDiag {
    private static let log = AppLogger(category: "NavDiag")
    /// The last path the app wrote (or deferred) - its ids bottom to top - and where from.
    private static var lastWrite: (ids: [String], caller: String, at: Date)?

    /// The path's elements, bottom to top (session / draft ids). nil when the path is not codable.
    static func ids(_ path: NavigationPath) -> [String]? {
        guard let codable = path.codable, let data = try? JSONEncoder().encode(codable),
              let flat = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        var out: [String] = []
        var i = 1
        while i < flat.count {
            let value = (try? JSONDecoder().decode(String.self, from: Data(flat[i].utf8))) ?? flat[i]
            out.append(value)
            i += 2
        }
        return out.reversed()
    }

    static func describe(_ path: NavigationPath) -> String {
        guard let ids = ids(path) else { return "<\(path.count) non-codable>" }
        return "[" + ids.joined(separator: ",") + "]"
    }

    /// Sessions running an agent loop right now (streaming / reasoning / tools).
    static func runningSessions() -> [String] {
        SessionActivityTracker.shared.activeSessions.sorted()
    }

    private static func short(_ ids: [String]) -> String {
        "[" + ids.map { String($0.prefix(8)) }.joined(separator: ",") + "]"
    }

    /// Running sessions on the stack that are not `target`.
    private static func strayRunning(_ ids: [String], target: String?) -> [String] {
        runningSessions().filter { $0 != target && ids.contains($0) }
    }

    /// A path write by the app. `outcome`: committed / deferred-background / flushed / discarded.
    static func write(event: String, target: String?, before: NavigationPath, after: NavigationPath,
                      animated: Bool, outcome: String, caller: String) {
        let afterIds = ids(after) ?? []
        if outcome != "discarded" { lastWrite = (afterIds, caller, Date()) }
        let stray = strayRunning(afterIds, target: target)
        let line = "[NavDiag] write event=\(event) caller=\(caller) target=\(target?.prefix(8) ?? "-") "
            + "animated=\(animated) outcome=\(outcome) before=\(describe(before)) after=\(describe(after)) "
            + "running=\(short(runningSessions()))"
        if stray.isEmpty {
            log.info(line)
        } else {
            log.warning("⚠️ " + line + " RUNNING-SESSION-NOT-TARGET-IN-STACK=\(short(stray))")
        }
    }

    /// Any change of the compact navigation path, whoever made it.
    static func observe(_ path: NavigationPath, currentTarget: String?) {
        let current = ids(path) ?? []
        let stray = strayRunning(current, target: currentTarget)
        let lastLabel = lastWrite.map { "\($0.caller)@\(String(format: "%.2f", Date().timeIntervalSince($0.at)))s" } ?? "-"
        let base = "[NavDiag] path-changed depth=\(path.count) path=\(describe(path)) target=\(currentTarget?.prefix(8) ?? "-") "
            + "running=\(short(runningSessions())) lastWrite=\(lastLabel)"
        var flags: [String] = []
        if !stray.isEmpty { flags.append("RUNNING-SESSION-NOT-TARGET-IN-STACK=\(short(stray))") }
        if let last = lastWrite {
            let isLastWrite = current == last.ids
            let isPop = current.count < last.ids.count && Array(last.ids.prefix(current.count)) == current
            if !isLastWrite && !isPop {
                flags.append("NOT-WRITTEN-BY-APP lastWritten=[\(last.ids.joined(separator: ","))]")
            }
        } else if !current.isEmpty {
            flags.append("NOT-WRITTEN-BY-APP lastWritten=none")
        }
        if flags.isEmpty {
            log.info(base)
        } else {
            log.warning("⚠️ " + base + " " + flags.joined(separator: " "))
        }
    }
}
// END NavDiag

extension ContentView {
    // MARK: - Selection Helpers

    /// Whether a session row should be highlighted as selected.
    func isSessionHighlighted(_ sessionId: String) -> Bool {
        if selectedSessionId == sessionId { return true }
        if let selId = selectedSessionId, Self.isNewSessionId(selId), sessionId == newSessionRealId { return true }
        return false
    }

    func fetchAlarmsIfNeeded() {
        guard #available(iOS 26.0, *), alarmkit_is_usable() else { return }
        _fetchAlarmsImpl()
    }

    @available(iOS 26.0, *)
    private func _fetchAlarmsImpl() {
        AlarmOffloadBridge.listAlarms { arr, _ in
            DispatchQueue.main.async {
                hasAlarms = (arr?.count ?? 0) > 0
            }
        }
    }

    // MARK: - Navigation Helper

    private func resolvedTargetBotId() -> String {
        let activeRoute = navigationPath.isEmpty ? nil : currentStackSessionId
        let activeSid = activeRoute.flatMap { persistedSessionId(for: $0) }
        return activeSid
            .flatMap { sid in sessionsByIdCache[sid]?.botId ?? sessions.first(where: { $0.id == sid })?.botId }
            ?? botStore.mainBot?.id
            ?? BotProfile.defaultMainId
    }

    /// Open the active/Main Bot's current session, or let the shortcut workflow first unwind any pushed
    /// destination before dispatching.
    func handleNewChatRequest() {
        pendingNewChatAfterPop = false
        pendingNewChatTargetId = nil
        let workflowEnsuringHome: Bool = {
            if case .ensuringHome = QuickActionWorkflow.shared.state { return true }
            return false
        }()
        if workflowEnsuringHome {
            popToHomeForQuickAction()
            return
        }
        let targetBotId = resolvedTargetBotId()
        Task { @MainActor in
            let session = await botStore.openOrCreateActiveSession(for: targetBotId)
            guard let session else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            if case .pendingDispatch = QuickActionWorkflow.shared.state {
                QuickActionWorkflow.shared.attachTargetSession(session.id)
            }
        }
    }

    /// Drive the quick-action workflow's `ensuringHome → pendingDispatch → waitingForChatMount` sequence.
    private func popToHomeForQuickAction() {
        pendingBackgroundNavigation = nil
        let alreadyHome = navigationPath.isEmpty
        if alreadyHome {
            QuickActionWorkflow.shared.markHome()
            return
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            navigationPath = NavigationPath()
        }
    }

    /// React to workflow state advancing past ensuringHome.
    func openSessionForPendingQuickAction() {
        guard case .pendingDispatch = QuickActionWorkflow.shared.state else { return }
        let targetBotId = resolvedTargetBotId()
        Task { @MainActor in
            let session = await botStore.openOrCreateActiveSession(for: targetBotId)
            guard let session else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            if case .pendingDispatch = QuickActionWorkflow.shared.state {
                QuickActionWorkflow.shared.attachTargetSession(session.id)
            }
        }
    }

    /// Coalesce compact route requests during background execution and apply the newest request once
    /// visible.
    private func commitNavigationPath(_ newPath: NavigationPath, animated: Bool = false,
                                      target: String? = nil,
                                      file: String = #fileID, line: Int = #line) {
        let caller = "\((file as NSString).lastPathComponent):\(line)"
        let appState = UIApplication.shared.applicationState
        if appState == .background {
            pendingBackgroundNavigation = (newPath, Date())
            shareLog.info("🔄SESSION deferring nav commit — app backgrounded (count=\(newPath.count))")
            NavDiag.write(event: "commit", target: target, before: navigationPath, after: newPath,
                          animated: animated, outcome: "deferred-background", caller: caller)
            return
        }
        pendingBackgroundNavigation = nil
        let target = target ?? NavDiag.ids(newPath)?.last
        NavDiag.write(event: "commit", target: target, before: navigationPath, after: newPath,
                      animated: animated, outcome: "committed", caller: caller)
        if animated {
            navigationPath = newPath
            if let target { activateNovaSession(target) }
            return
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            navigationPath = newPath
            if let target { activateNovaSession(target) }
        }
    }

    // BEGIN NavPushAnimationRule
    /// Whether a `switchToSession` may animate.
    static func shouldAnimateSessionPush(requested: Bool, pathIsEmpty: Bool,
                                         hasPendingBackgroundNavigation: Bool,
                                         appIsActive: Bool) -> Bool {
        requested && pathIsEmpty && !hasPendingBackgroundNavigation && appIsActive
    }
    // END NavPushAnimationRule

    /// Apply a navigation change that was held back while backgrounded.
    func flushPendingBackgroundNavigation() {
        guard let pending = pendingBackgroundNavigation else { return }
        guard UIApplication.shared.applicationState != .background else { return }
        pendingBackgroundNavigation = nil
        let age = Date().timeIntervalSince(pending.deferredAt)
        guard age <= Self.pendingBackgroundNavigationTTL else {
            shareLog.info("🔄SESSION discarding deferred nav commit — stale (age=\(Int(age))s > \(Int(Self.pendingBackgroundNavigationTTL))s, count=\(pending.path.count))")
            NavDiag.write(event: "flush", target: nil, before: navigationPath, after: pending.path,
                          animated: false, outcome: "discarded", caller: "flushPendingBackgroundNavigation")
            return
        }
        shareLog.info("🔄SESSION flushing deferred nav commit (count=\(pending.path.count) age=\(Int(age))s)")
        let target = NavDiag.ids(pending.path)?.last
        let path = pending.path
        NavDiag.write(event: "flush", target: target, before: navigationPath, after: path,
                      animated: false, outcome: "flushed", caller: "flushPendingBackgroundNavigation")
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            navigationPath = path
            if let target { activateNovaSession(target) }
        }
    }

    /// Push or replace the displayed conversation onto the unified NavigationStack.
    func switchToSession(_ id: String, animated: Bool = false,
                         file: String = #fileID, line: Int = #line) {
        searchFocused = false
        let animate = Self.shouldAnimateSessionPush(
            requested: animated,
            pathIsEmpty: navigationPath.isEmpty,
            hasPendingBackgroundNavigation: pendingBackgroundNavigation != nil,
            appIsActive: UIApplication.shared.applicationState == .active)
        commitNavigationPath(NavigationPath([id]), animated: animate, target: id, file: file, line: line)
    }

    func openRoom(_ roomId: String) {
        searchFocused = false
        navigationPath.append(HomeNavRoute.room(roomId))
    }

    func dismissNovaKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func startNewNovaChat() {
        let botId = resolvedTargetBotId()
        Task { @MainActor in
            let session = await botStore.openOrCreateActiveSession(for: botId)
            guard let session else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
        }
    }

    private func activateNovaSession(_ id: String) {
        let route = draftRoute(for: id)
        if let outgoing = currentStackSessionId, outgoing != route {
            let outgoingPersisted = persistedSessionId(for: outgoing)
            suspendNovaSessionForTransition(outgoingPersisted)
            if outgoingPersisted != nil { scheduleOutgoingPreviewRefresh() }
            clearDraftTracking()
        }
        currentStackSessionId = route
        selectedSessionId = route
        clearNovaUnread(route)
    }

    private func draftRoute(for id: String) -> String {
        if id == newSessionRealId, let activeDraftId { return activeDraftId }
        return id
    }

    private func clearDraftTracking() {
        newSessionRealId = nil
        activeDraftId = nil
    }

    func persistedSessionId(for route: String) -> String? {
        if let remote = Self.remoteSessionRoute(route) { return remote.sessionId }
        if Self.isNewSessionId(route) { return route == activeDraftId ? newSessionRealId : nil }
        return route
    }

    func handlePersistedDraft(_ sessionId: String, draftId: String?) {
        let route = currentStackSessionId ?? selectedSessionId
        if let draftId, Self.isNewSessionId(draftId), draftId == route {
            newSessionRealId = sessionId
            activeDraftId = draftId
            SessionBadgeStore.shared.remove(.unread, for: sessionId)
            draftLog.info("🔑DRAFT sessionDidCreate ACCEPTED newSessionRealId=\(sessionId) activeDraftId=\(draftId)")
        }
        refreshSessionList()
    }

    func novaChatAppeared(_ id: String, isPushed: Bool = false) {
        guard isPushed || !navigationPath.isEmpty else { return }
        currentStackSessionId = id
        selectedSessionId = id
        clearNovaUnread(id)
        let localId = Self.remoteSessionRoute(id) == nil ? persistedSessionId(for: id) : nil
        AIChatViewModel.activeSessionId = localId
        AlwaysOnController.shared.chatSelectionChanged(to: id)
    }

    func suspendNovaSessionForTransition(_ id: String?) {
        guard let id, let vm = ViewModelCache.shared.get(for: id) else { return }
        vm.setSuspendedForTransition(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak vm] in
            vm?.setSuspendedForTransition(false)
        }
    }

    private func clearNovaUnread(_ id: String) {
        SessionBadgeStore.shared.remove(.unread, for: persistedSessionId(for: id) ?? id)
    }

    static func remoteSessionRoute(_ id: String) -> (deviceId: String, sessionId: String)? {
        guard id.hasPrefix("remote:") else { return nil }
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return (String(parts[1]), String(parts[2]))
    }

    /// Opens a session onto the unified NavigationStack.
    func openSession(_ id: String, file: String = #fileID, line: Int = #line) {
        draftLog.info("🔑DRAFT openSession id=\(id) prevSel=\(selectedSessionId ?? "nil") prevReal=\(newSessionRealId ?? "nil") prevDraft=\(activeDraftId ?? "nil")")
        searchFocused = false
        commitNavigationPath(NavigationPath([id]), target: id, file: file, line: line)
    }
}
