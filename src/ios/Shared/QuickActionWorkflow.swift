//
//  QuickActionWorkflow.swift
//  Psyche
//

import Foundation
import SwiftUI

private let logger = AppLogger(category: "QuickActionWorkflow")

@MainActor
final class QuickActionWorkflow: ObservableObject {
    static let shared = QuickActionWorkflow()

    enum State: Equatable {
        case idle
        /// Router accepted the shortcut.
        case ensuringHome(ChatLaunchAction)
        case pendingDispatch(ChatLaunchAction)
        case waitingForChatMount(ChatLaunchAction, targetSessionId: String)
        case chatReady(ChatLaunchAction, targetSessionId: String)
        case coverPresenting(ChatLaunchAction, targetSessionId: String)
    }

    @Published private(set) var state: State = .idle {
        didSet { lastTransitionAt = Date() }
    }

    /// When `state` last changed.
    private(set) var lastTransitionAt = Date()

    /// Reset to idle only when the workflow has been sitting in a non-idle state for longer than `seconds`.
    @discardableResult
    func resetIfStale(olderThan seconds: TimeInterval, reason: String) -> Bool {
        if case .idle = state { return false }
        let age = Date().timeIntervalSince(lastTransitionAt)
        guard age > seconds else {
            logger.info("resetIfStale skipped — state=\(stateLabel) age=\(String(format: "%.1f", age))s ≤ \(seconds)s (live workflow)")
            return false
        }
        logger.warning("resetIfStale firing — state=\(stateLabel) age=\(String(format: "%.1f", age))s reason=\(reason)")
        reset(reason: reason)
        return true
    }

    private var retryCount = 0
    private let maxRetries = 2
    private let retryInterval: TimeInterval = 0.250
    private let ensureHomeTimeout: TimeInterval = 1.0
    private var ensureHomeToken: Int = 0

    private init() {}

    // MARK: - Public lifecycle

    /// Step 1 - Router received a shortcut tap.
    func start(_ action: ChatLaunchAction) {
        if case .idle = state {
            logger.info("start action=\(String(describing: action)) (clean)")
        } else {
            logger.info("start action=\(String(describing: action)) — clearing stale prevState=\(stateLabel)")
        }
        retryCount = 0
        state = .ensuringHome(action)
        scheduleEnsureHomeTimeout(action: action)
    }

    /// Step 1b - ContentView confirmed (or is at) the home / session list.
    func markHome() {
        guard case .ensuringHome(let action) = state else { return }
        logger.info("markHome action=\(String(describing: action)) — advancing to pendingDispatch")
        state = .pendingDispatch(action)
    }

    /// Step 2 - ContentView has decided which session id will carry the action.
    func attachTargetSession(_ id: String) {
        guard case .pendingDispatch(let action) = state else {
            logger.info("attachTargetSession id=\(id) ignored (state=\(stateLabel))")
            return
        }
        logger.info("attachTargetSession id=\(id) action=\(String(describing: action))")
        state = .waitingForChatMount(action, targetSessionId: id)
    }

    /// Step 3 - AIChatView's `.onChange(of: state)` (or its mount observer) calls this once it confirms
    /// `vm.sessionId == target` AND the view is visible.
    func markChatReady(sessionId: String) {
        guard case .waitingForChatMount(let action, let targetId) = state else { return }
        guard sessionId == targetId else {
            logger.info("markChatReady sid=\(sessionId) ≠ target=\(targetId); ignoring")
            return
        }
        logger.info("markChatReady action=\(String(describing: action)) target=\(targetId) attempt=\(retryCount + 1)/\(maxRetries + 1)")
        state = .chatReady(action, targetSessionId: targetId)
        scheduleRetryIfNeeded(action: action, targetId: targetId)
    }

    /// Step 4 - fullScreenCover (or analogous overlay) content successfully appeared.
    func markCoverPresented() {
        guard case .chatReady(let action, let sid) = state else {
            logger.info("markCoverPresented ignored (state=\(stateLabel))")
            return
        }
        logger.info("markCoverPresented action=\(String(describing: action)) sid=\(sid) — workflow complete")
        state = .coverPresenting(action, targetSessionId: sid)
        retryCount = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            if case .coverPresenting = self.state {
                self.state = .idle
            }
        }
    }

    /// Manual abort (e.g. user backgrounds the app before cover shows, or the `newChat` shortcut fires
    /// which has no follow-up action).
    func reset(reason: String) {
        logger.info("reset reason=\(reason) prevState=\(stateLabel)")
        state = .idle
        retryCount = 0
    }

    // MARK: - Timers

    /// If ContentView never calls `markHome()` (e.g. the navigation state is wedged), force-advance after a
    /// grace period so the workflow does not strand the user.
    private func scheduleEnsureHomeTimeout(action: ChatLaunchAction) {
        ensureHomeToken &+= 1
        let token = ensureHomeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + ensureHomeTimeout) { [weak self] in
            guard let self else { return }
            guard self.ensureHomeToken == token else { return }
            guard case .ensuringHome(let curAction) = self.state, curAction == action else { return }
            logger.warning("ensureHome timeout (\(self.ensureHomeTimeout)s) — forcing advance to pendingDispatch")
            self.state = .pendingDispatch(action)
        }
    }

    // MARK: - Retry

    private func scheduleRetryIfNeeded(action: ChatLaunchAction, targetId: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval) { [weak self] in
            guard let self else { return }
            guard case .chatReady(let curAction, let curTarget) = self.state,
                  curAction == action, curTarget == targetId else { return }
            guard self.retryCount < self.maxRetries else {
                logger.warning("retry exhausted (\(self.maxRetries) attempts) — giving up; action=\(String(describing: action)) target=\(targetId)")
                self.reset(reason: "retry exhausted")
                return
            }
            self.retryCount += 1
            logger.info("retry #\(self.retryCount) — demoting to waitingForChatMount")
            self.state = .waitingForChatMount(action, targetSessionId: targetId)
        }
    }

    // MARK: - SwiftUI bridge

    /// Convenience accessor for the modifier below.
    var statePublisher: Published<State>.Publisher { $state }

    // MARK: - Debug

    private var stateLabel: String {
        switch state {
        case .idle: return "idle"
        case .ensuringHome(let a): return "ensuringHome(\(a))"
        case .pendingDispatch(let a): return "pendingDispatch(\(a))"
        case .waitingForChatMount(let a, let s): return "waitingForChatMount(\(a),sid=\(s))"
        case .chatReady(let a, let s): return "chatReady(\(a),sid=\(s))"
        case .coverPresenting(let a, let s): return "coverPresenting(\(a),sid=\(s))"
        }
    }
}

// MARK: - SwiftUI integration

/// Attached to each AIChatView to observe workflow state without inflating the view's body expression.
struct QuickActionObserverModifier: ViewModifier {
    let sessionId: String?
    let isVisible: Bool
    let onWaitingMatch: () -> Void
    let onChatReady: (ChatLaunchAction) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(QuickActionWorkflow.shared.statePublisher, perform: handleState)
            .onChange(of: isVisible) { visible in
                if visible { onWaitingMatch() }
            }
            .onChange(of: sessionId) { _ in
                onWaitingMatch()
            }
    }

    private func handleState(_ newState: QuickActionWorkflow.State) {
        // NOTE: don't gate on captured `isVisible` here — modifier
        // struct closures may hold a stale snapshot from a previous
        // body evaluation. The view-side closures re-read the live
        // @State (`isChatViewVisible`) themselves before acting.
        switch newState {
        case .waitingForChatMount(_, let target):
            if sessionId == target { onWaitingMatch() }
        case .chatReady(let action, let target):
            if sessionId == target { onChatReady(action) }
        default:
            break
        }
    }
}

extension View {
    /// Returns `AnyView` rather than a structural `ModifiedContent<Self, …>` so the modifier's three nested
    /// modifiers (onReceive + two onChange) do not deepen the caller's generic chain.
    func observingQuickActions(modifier: QuickActionObserverModifier) -> some View {
        AnyView(self.modifier(modifier))
    }
}
