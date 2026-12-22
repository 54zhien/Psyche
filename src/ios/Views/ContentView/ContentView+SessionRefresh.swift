//
//  ContentView+SessionRefresh.swift
//  Psyche
//

import SwiftUI

extension ContentView {
    /// Refresh the session list to pick up any preview change in the session the user just left, but only
    /// AFTER the incoming session's loadSession() has claimed and released the ChatStore actor for its DB
    /// reads.
    func scheduleOutgoingPreviewRefresh() {
        outgoingPreviewRefreshWork?.cancel()
        let work = DispatchWorkItem {
            refreshSessionList()
        }
        outgoingPreviewRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Single serialized entry point for refreshing `sessions` from the store.
    @MainActor
    func refreshSessionList() {
        if ChatScrollActivity.isMoving {
            ChatScrollActivity.runWhenStill("home.refreshSessionList") { refreshSessionList() }
            return
        }
        guard !sessionRefreshInFlight else {
            sessionRefreshPending = true
            return
        }

        let now = Date()
        switch SessionRefreshScheduler.decide(now: now, lastFinishedAt: lastRefreshFinishedAt) {
        case .runNow:
            break
        case .defer(let delay):
            guard sessionRefreshCooldownDeadline == nil else { return }
            sessionRefreshCooldownDeadline = Date().addingTimeInterval(delay)
            return
        }

        sessionRefreshInFlight = true
        Task(priority: .utility) { @MainActor in
            sessions = await ChatStore.shared.listSessions().filter { !$0.isChild }
            ViewModelCache.noteSessionsLoaded(sessions)
            sessionRefreshInFlight = false
            lastRefreshFinishedAt = Date()
            if sessionRefreshPending {
                sessionRefreshPending = false
                refreshSessionList()
            }
        }
    }

    /// Rebuild the id→ChatSession cache.
    func rebuildSessionsByIdCache() {
        sessionsByIdCache = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}
