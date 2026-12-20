//
//  SideThreadPanelCoordinator.swift
//  Psyche - side-thread floating panel
//
//  Owns the state for the floating side-thread panel on a Bot conversation
//  page: which Bot page owns it, the ordered open side threads, selection,
//  lazy-loaded pages, visibility, and mutations (create / rename / archive).
//  The SwiftUI host renders this state and forwards user gestures back here.
//

import Combine
import Foundation
import SwiftUI

private let sideThreadLog = AppLogger(category: "SideThreads")

// MARK: - Embedded chat environment

private struct ChatPanelEmbeddedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// True while an `AIChatView` is hosted inside a floating side-thread
    /// panel. The chat drops its opaque canvas so the panel's glass shows
    /// through; everything else about the chat stays unchanged.
    var chatPanelEmbedded: Bool {
        get { self[ChatPanelEmbeddedKey.self] }
        set { self[ChatPanelEmbeddedKey.self] = newValue }
    }
}

// MARK: - Page context

/// The Bot conversation page that currently owns the side-thread panel.
struct SideThreadPanelPage: Equatable {
    let botId: String
    /// Persisted session id of the page's main chat, used to restore the
    /// foreground session when the panel hides or the page goes away.
    let hostSessionId: String
}

// MARK: - Shared helpers

@MainActor
enum SideThreadPanelDisplay {
    static func title(for thread: ChatSession) -> String {
        let trimmed = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if thread.effectiveSegmentIndex > 1 {
            return String(format: AppLocalized("Side Thread · Part %lld"), Int64(thread.effectiveSegmentIndex))
        }
        return AppLocalized("Side Thread")
    }
}

@MainActor
enum SideThreadActivity {
    /// Whether archiving this side thread would interrupt work in flight.
    /// Mirrors the running/busy signals used by the chat page and Bot runtime.
    static func isBusy(sessionId: String) -> Bool {
        if let vm = ViewModelCache.shared.get(for: sessionId),
           vm.isProcessing || vm.isCompacting {
            return true
        }
        if SessionActivityTracker.shared.isBusy(sessionId) {
            return true
        }
        if LocalSwiftBotRuntime.shared.isRunning(sessionId: sessionId) {
            return true
        }
        if AgentJobRegistry.shared.hasActiveChildren(parent: sessionId) {
            return true
        }
        return false
    }

    /// Stops any in-flight work for a side thread before it is archived.
    /// Shared by the floating panel and the Bot threads sheet so both archive
    /// paths leave nothing running for a removed thread.
    static func stopRuntime(sessionId: String) {
        if let vm = ViewModelCache.shared.get(for: sessionId) {
            // `stopByUser()` runs the full Stop path (turn, sub agents, timers,
            // queued delegations) when a VM is cached for the thread.
            vm.stopByUser()
            return
        }
        LocalSwiftBotRuntime.shared.cancel(sessionId: sessionId)
        // A background thread can be busy through scheduled timers or
        // delegated sub agents without a cached VM; stop those directly so
        // archiving does not leave work running for a removed thread.
        let registry = AgentJobRegistry.shared
        registry.dropQueuedDelegations(parent: sessionId, reason: "side thread archived")
        registry.cancelAll(parent: sessionId, reason: "side thread archived", silent: true)
        _ = registry.cancelScheduled(createdBy: sessionId, reason: "side thread archived")
    }
}

// MARK: - Coordinator

@MainActor
final class SideThreadPanelCoordinator: ObservableObject {
    @Published private(set) var context: SideThreadPanelPage?
    /// Open (non-archived) side threads in store order: newest segment first.
    @Published private(set) var threads: [ChatSession] = []
    @Published private(set) var selectedThreadId: String?
    @Published private(set) var isPanelVisible = false
    /// Side threads whose chat views are currently mounted. Grows lazily as
    /// the selected page and its immediate neighbors, never all at once.
    @Published private(set) var loadedThreadIds: Set<String> = []
    @Published private(set) var archivingThreadIds: Set<String> = []

    /// Last side thread the user explicitly opened or swiped to, per Bot.
    /// Survives page exits so returning to a Bot restores the right thread.
    private var recentThreadIdByBot: [String: String] = [:]

    private var refreshTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private var refreshToken = UUID()
    private var createToken: UUID?
    /// Current page plus one neighbor on each side, with two extra slots kept
    /// for recently visited pages. Pages with a draft or running work are
    /// never evicted.
    private let maxLoadedPageCount = 5

    // MARK: Derived state

    var threadIDs: [String] { threads.map(\.id) }

    var selectedIndex: Int? {
        guard let id = selectedThreadId else { return nil }
        return threads.firstIndex(where: { $0.id == id })
    }

    // MARK: Page context lifecycle

    /// ContentView-driven page-context sync (`.task(id: sideThreadPanelPage)`).
    /// The root ContentView — not the window-hosted panel view — owns this
    /// signal, so the context is attached the moment a Bot chat is on screen,
    /// independent of whether the host view has appeared yet.
    func syncPageContext(_ page: SideThreadPanelPage?) {
        guard let page else {
            if context != nil {
                sideThreadLog.info("[SideThreads] syncPageContext(nil) — detaching bot=\(self.context?.botId.prefix(8) ?? "nil")")
                attach(page: nil)
            }
            return
        }
        if let context, context.botId == page.botId {
            // Same Bot: keep the loaded thread list. Adopt a real host
            // session id if we attached earlier from an inferred placeholder.
            if context.hostSessionId.isEmpty, !page.hostSessionId.isEmpty {
                self.context = page
            }
            return
        }
        attach(page: page)
    }

    /// Resolve and attach a page context straight from the store for an
    /// explicit entry point (trailing-menu "New Side Thread", the Bot threads
    /// sheet). Never no-ops just because ContentView's derived route context
    /// was momentarily unavailable.
    @discardableResult
    func ensureContext(for botId: String) async -> Bool {
        if let context, context.botId == botId { return true }
        let all = await BotStore.shared.listThreads(for: botId, includeArchived: true)
        if let context, context.botId == botId { return true }
        let mainId = BotStore.shared.resolvedMainThreadId(for: botId, segments: all)
        let hostId = mainId ?? all.first?.id ?? ""
        sideThreadLog.info("[SideThreads] ensureContext bot=\(botId.prefix(8)) rows=\(all.count) host=\(hostId.prefix(8))")
        attach(page: SideThreadPanelPage(botId: botId, hostSessionId: hostId))
        let open = Self.openSideThreads(from: all, botId: botId)
        if !open.isEmpty {
            applyThreads(open)
        }
        return true
    }

    /// Called by `syncPageContext` when the owning Bot conversation page
    /// changes.
    func attach(page: SideThreadPanelPage?) {
        if page == context { return }

        let oldIds = knownSideThreadIds()
        refreshTask?.cancel()
        refreshTask = nil
        openTask?.cancel()
        openTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        refreshToken = UUID()
        createToken = nil

        context = page
        threads = []
        selectedThreadId = nil
        loadedThreadIds = []
        archivingThreadIds = []
        isPanelVisible = false

        restoreForegroundOwner(oldSideThreadIds: oldIds, newHostSessionId: page?.hostSessionId)
        if page != nil {
            refreshThreads()
        }
    }

    /// `.botsDidChange` handler. Skips refreshes triggered by our own
    /// mutations; those paths reconcile from their own authoritative fetch.
    func handleBotsDidChange() {
        guard context != nil else { return }
        if createToken != nil || !archivingThreadIds.isEmpty { return }
        refreshThreads()
    }

    // MARK: Loading

    func refreshThreads() {
        guard let context else { return }
        let botId = context.botId
        let token = UUID()
        refreshToken = token
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            let all = await BotStore.shared.listThreads(for: botId, includeArchived: true)
            guard !Task.isCancelled, let self else { return }
            guard self.context?.botId == botId, self.refreshToken == token else { return }
            let open = Self.openSideThreads(from: all, botId: botId)
            self.applyThreads(open)
        }
    }

    private static func openSideThreads(from all: [ChatSession], botId: String) -> [ChatSession] {
        let mainId = BotStore.shared.resolvedMainThreadId(for: botId, segments: all)
        return all.filter { !$0.isArchivedBotSegment && $0.id != mainId }
    }

    private func applyThreads(_ newThreads: [ChatSession]) {
        let oldThreads = threads
        let oldSelectedId = selectedThreadId
        let oldSelectedIndex = oldSelectedId.flatMap { id in
            oldThreads.firstIndex(where: { $0.id == id })
        }
        let knownBefore = knownSideThreadIds()

        if newThreads != oldThreads {
            threads = newThreads
        }
        let ids = Set(newThreads.map(\.id))
        loadedThreadIds = loadedThreadIds.intersection(ids)
        archivingThreadIds = archivingThreadIds.intersection(ids)

        guard !newThreads.isEmpty else {
            let hadSideOwner = selectedThreadId != nil || !knownBefore.isEmpty
            selectedThreadId = nil
            loadedThreadIds = []
            if isPanelVisible { isPanelVisible = false }
            if hadSideOwner {
                restoreForegroundOwner(oldSideThreadIds: knownBefore, newHostSessionId: context?.hostSessionId)
            }
            return
        }

        let recentId = context.flatMap { recentThreadIdByBot[$0.botId] }
        let resolvedSelectedId: String
        if !isPanelVisible {
            if let recentId, ids.contains(recentId) {
                resolvedSelectedId = recentId
            } else {
                resolvedSelectedId = newThreads[0].id
            }
        } else if let oldSelectedId, ids.contains(oldSelectedId) {
            resolvedSelectedId = oldSelectedId
        } else if let recentId, ids.contains(recentId) {
            resolvedSelectedId = recentId
        } else if let oldSelectedIndex {
            let idx = min(max(oldSelectedIndex, 0), newThreads.count - 1)
            resolvedSelectedId = newThreads[idx].id
        } else {
            resolvedSelectedId = newThreads[0].id
        }

        if selectedThreadId != resolvedSelectedId {
            selectedThreadId = resolvedSelectedId
        }
        if isPanelVisible, let idx = selectedIndex {
            ensureLoadedWindow(center: idx)
        }
        reconcileForegroundOwner()
    }

    // MARK: Lazy page loading

    /// Mount the selected page immediately; neighbors are added either after
    /// the open animation settles (`includeNeighbors == false` path) or when
    /// the pager actually moves toward them, so opening the panel never has to
    /// instantiate three full `AIChatView`s in the same frame.
    func ensureLoadedWindow(center: Int, includeNeighbors: Bool = true) {
        guard isPanelVisible, !threads.isEmpty else { return }
        let clamped = min(max(center, 0), threads.count - 1)
        var desired = loadedThreadIds
        let offsets = includeNeighbors ? -1...1 : 0...0
        for offset in offsets {
            let idx = clamped + offset
            if threads.indices.contains(idx) {
                desired.insert(threads[idx].id)
            }
        }

        if desired.count > maxLoadedPageCount {
            let centerId = threads[clamped].id
            let removable = desired
                .filter { id in
                    guard id != centerId,
                          let idx = threads.firstIndex(where: { $0.id == id }),
                          abs(idx - clamped) > 1 else { return false }
                    return !mustKeepLoaded(id)
                }
                .sorted { lhs, rhs in
                    let li = threads.firstIndex(where: { $0.id == lhs }) ?? clamped
                    let ri = threads.firstIndex(where: { $0.id == rhs }) ?? clamped
                    let ld = abs(li - clamped)
                    let rd = abs(ri - clamped)
                    if ld != rd { return ld > rd }
                    return li < ri
                }
            for id in removable {
                if desired.count <= maxLoadedPageCount { break }
                desired.remove(id)
            }
        }

        if desired != loadedThreadIds {
            loadedThreadIds = desired
            scheduleForegroundReconcile()
        }
    }

    /// Mount exactly the page at `index` (used while the pager drags toward a
    /// neighbor that has not been preloaded yet).
    func ensureLoadedPage(at index: Int) {
        guard isPanelVisible, threads.indices.contains(index) else { return }
        let id = threads[index].id
        guard !loadedThreadIds.contains(id) else { return }
        loadedThreadIds.insert(id)
    }

    /// Preload the selected page's neighbors once the panel has finished
    /// presenting, off the open-animation frames.
    private func scheduleNeighborPreload(center: Int) {
        preloadTask?.cancel()
        preloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.isPanelVisible else { return }
            let current = self.selectedIndex ?? center
            self.ensureLoadedWindow(center: current, includeNeighbors: true)
        }
    }

    private func mustKeepLoaded(_ threadId: String) -> Bool {
        if let vm = ViewModelCache.shared.get(for: threadId) {
            if vm.isProcessing || vm.isCompacting { return true }
            if !vm.inputText.isEmpty || !vm.attachments.isEmpty { return true }
        }
        if SessionActivityTracker.shared.isBusy(threadId) { return true }
        if AgentJobRegistry.shared.hasActiveChildren(parent: threadId) { return true }
        return false
    }

    // MARK: Opening and closing

    /// Capsule tap: restore the most recently used side thread, or the newest
    /// one when this Bot has no recorded selection.
    func showPanel() {
        guard let context, !threads.isEmpty else {
            sideThreadLog.info("[SideThreads] showPanel ignored — context=\(self.context == nil ? "nil" : "set") threads=\(self.threads.count)")
            return
        }
        let targetIndex: Int
        if let recent = recentThreadIdByBot[context.botId],
           let idx = threads.firstIndex(where: { $0.id == recent }) {
            targetIndex = idx
        } else if let selected = selectedThreadId,
                  let idx = threads.firstIndex(where: { $0.id == selected }) {
            targetIndex = idx
        } else {
            targetIndex = 0
        }
        presentThread(at: targetIndex)
    }

    /// Close button: hide the panel while keeping its mounted chat views
    /// alive so running work and unsent drafts continue in the background.
    func hidePanel() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        reconcileForegroundOwner()
    }

    /// Open an existing open side thread from the BotSegmentsSheet list.
    /// Self-resolving: when no page context is attached yet (or it belongs to
    /// another Bot), the context is attached from the store first, so tapping
    /// a side-thread row can never silently do nothing.
    func openSideThread(threadId: String, botId: String) async {
        if await ensureContext(for: botId) == false {
            sideThreadLog.warning("[SideThreads] openSideThread ignored — no context for bot=\(botId.prefix(8))")
            return
        }
        guard context?.botId == botId else {
            sideThreadLog.warning("[SideThreads] openSideThread ignored — context bot mismatch requested=\(botId.prefix(8)) current=\(self.context?.botId.prefix(8) ?? "nil")")
            return
        }
        if let idx = threads.firstIndex(where: { $0.id == threadId }) {
            presentThread(at: idx)
            return
        }
        openTask?.cancel()
        openTask = Task { @MainActor [weak self] in
            let all = await BotStore.shared.listThreads(for: botId, includeArchived: true)
            guard !Task.isCancelled, let self, self.context?.botId == botId else { return }
            let open = Self.openSideThreads(from: all, botId: botId)
            self.applyThreads(open)
            guard let idx = self.threads.firstIndex(where: { $0.id == threadId }) else {
                sideThreadLog.warning("[SideThreads] openSideThread — thread \(threadId.prefix(8)) not in open list (rows=\(all.count) open=\(open.count))")
                return
            }
            self.presentThread(at: idx)
        }
    }

    /// Create a new side thread and open it in the panel immediately.
    @discardableResult
    func createAndOpenSideThread(botId: String) async -> Bool {
        if await ensureContext(for: botId) == false {
            sideThreadLog.warning("[SideThreads] createAndOpenSideThread ignored — no context for bot=\(botId.prefix(8))")
            return false
        }
        guard context?.botId == botId else { return false }
        guard createToken == nil else { return false }
        let token = UUID()
        createToken = token
        defer {
            if createToken == token { createToken = nil }
        }

        guard let session = await BotStore.shared.createSideThread(for: botId) else {
            if self.context?.botId == botId { refreshThreads() }
            return false
        }
        guard self.context?.botId == botId else { return true }

        var newThreads = threads.filter { $0.id != session.id }
        newThreads.insert(session, at: 0)
        applyThreads(newThreads)
        if let idx = threads.firstIndex(where: { $0.id == session.id }) {
            presentThread(at: idx)
        }
        return true
    }

    private func presentThread(at index: Int) {
        guard threads.indices.contains(index) else { return }
        let id = threads[index].id
        if let botId = context?.botId {
            recentThreadIdByBot[botId] = id
        }
        if selectedThreadId != id {
            selectedThreadId = id
        }
        if !isPanelVisible {
            isPanelVisible = true
        }
        ensureLoadedWindow(center: index, includeNeighbors: false)
        scheduleNeighborPreload(center: index)
        reconcileForegroundOwner()
        scheduleForegroundReconcile()
    }

    /// Selection changed by a horizontal pager snap / flick.
    func selectThread(at index: Int) {
        guard threads.indices.contains(index) else { return }
        let id = threads[index].id
        if let botId = context?.botId {
            recentThreadIdByBot[botId] = id
        }
        if selectedThreadId != id {
            selectedThreadId = id
        }
        guard isPanelVisible else { return }
        ensureLoadedWindow(center: index)
        reconcileForegroundOwner()
    }

    // MARK: Rename

    func renameSideThread(threadId: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let context else { return }
        guard let idx = threads.firstIndex(where: { $0.id == threadId }) else { return }
        if threads[idx].title != trimmed {
            var updated = threads
            updated[idx].title = trimmed
            threads = updated
        }
        await BotStore.shared.renameThread(sessionId: threadId, title: trimmed)
        guard self.context == context else { return }
        refreshThreads()
    }

    // MARK: Archive

    /// Archive without stopping; caller has already decided no work is running.
    @discardableResult
    func archiveSideThread(threadId: String) async -> Bool {
        guard let context, threads.contains(where: { $0.id == threadId }) else { return false }
        guard archivingThreadIds.insert(threadId).inserted else { return false }
        defer { archivingThreadIds.remove(threadId) }

        let previousIndex = threads.firstIndex(where: { $0.id == threadId }) ?? 0
        let requestedContext = context
        let archived = await BotStore.shared.archiveThread(sessionId: threadId, botId: context.botId)
        guard self.context == requestedContext else { return archived }

        if archived {
            refreshTask?.cancel()
            refreshTask = nil
            refreshToken = UUID()
            let all = await BotStore.shared.listThreads(for: context.botId, includeArchived: true)
            guard self.context == requestedContext else { return archived }
            let open = Self.openSideThreads(from: all, botId: context.botId)
            applyArchivedThreads(open, archivedId: threadId, previousIndex: previousIndex)
            ViewModelCache.shared.remove(sessionId: threadId)
            return true
        }
        refreshThreads()
        return false
    }

    /// Running-thread confirmation path: stop the current turn first, then
    /// archive the thread.
    @discardableResult
    func stopAndArchiveSideThread(threadId: String) async -> Bool {
        SideThreadActivity.stopRuntime(sessionId: threadId)
        return await archiveSideThread(threadId: threadId)
    }

    private func applyArchivedThreads(_ open: [ChatSession], archivedId: String, previousIndex: Int) {
        let knownBefore = knownSideThreadIds()
        let oldSelected = selectedThreadId
        let wasSelected = oldSelected == archivedId
        let newThreads = open.filter { $0.id != archivedId }
        let remainingIds = Set(newThreads.map(\.id))

        loadedThreadIds.remove(archivedId)
        loadedThreadIds = loadedThreadIds.intersection(remainingIds)
        if let botId = context?.botId, recentThreadIdByBot[botId] == archivedId {
            recentThreadIdByBot.removeValue(forKey: botId)
        }

        let newSelected: String?
        if let oldSelected, oldSelected != archivedId, remainingIds.contains(oldSelected) {
            newSelected = oldSelected
        } else if newThreads.isEmpty {
            newSelected = nil
        } else {
            let idx = min(max(previousIndex, 0), newThreads.count - 1)
            newSelected = newThreads[idx].id
        }

        threads = newThreads
        if selectedThreadId != newSelected {
            selectedThreadId = newSelected
        }

        if newThreads.isEmpty {
            isPanelVisible = false
            loadedThreadIds = []
            restoreForegroundOwner(oldSideThreadIds: knownBefore, newHostSessionId: context?.hostSessionId)
        } else {
            if let newSelected {
                if let botId = context?.botId, (wasSelected || recentThreadIdByBot[botId] == nil) {
                    recentThreadIdByBot[botId] = newSelected
                }
                if isPanelVisible, let idx = newThreads.firstIndex(where: { $0.id == newSelected }) {
                    ensureLoadedWindow(center: idx)
                }
            }
            reconcileForegroundOwner()
            scheduleForegroundReconcile()
        }
    }

    // MARK: Foreground ownership

    /// Point `AIChatViewModel.activeSessionId` and Always On at the right chat:
    /// the selected side thread while the panel is visible, otherwise the
    /// owning Bot page. Only touches values owned by the panel's threads so a
    /// concurrent navigation to another page is never overwritten.
    func reconcileForegroundOwner() {
        guard let context else { return }
        if isPanelVisible, let selected = selectedThreadId, threads.contains(where: { $0.id == selected }) {
            if AIChatViewModel.activeSessionId != selected {
                AIChatViewModel.activeSessionId = selected
            }
            if AlwaysOnController.shared.visibleKey != selected {
                AlwaysOnController.shared.chatAppeared(key: selected)
            }
        } else {
            let host = context.hostSessionId
            if let active = AIChatViewModel.activeSessionId, isKnownSideThreadId(active) {
                AIChatViewModel.activeSessionId = host
            }
            if let visible = AlwaysOnController.shared.visibleKey, isKnownSideThreadId(visible) {
                AlwaysOnController.shared.chatAppeared(key: host)
            }
        }
    }

    func scheduleForegroundReconcile() {
        DispatchQueue.main.async { [weak self] in
            self?.reconcileForegroundOwner()
        }
    }

    private func knownSideThreadIds() -> Set<String> {
        var ids = Set(threads.map(\.id))
        ids.formUnion(loadedThreadIds)
        ids.formUnion(archivingThreadIds)
        if let selectedThreadId { ids.insert(selectedThreadId) }
        return ids
    }

    private func isKnownSideThreadId(_ id: String) -> Bool {
        if selectedThreadId == id || loadedThreadIds.contains(id) || archivingThreadIds.contains(id) {
            return true
        }
        return threads.contains(where: { $0.id == id })
    }

    private func restoreForegroundOwner(oldSideThreadIds: Set<String>, newHostSessionId: String?) {
        guard !oldSideThreadIds.isEmpty else { return }
        if let active = AIChatViewModel.activeSessionId, oldSideThreadIds.contains(active) {
            AIChatViewModel.activeSessionId = newHostSessionId
        }
        if let visible = AlwaysOnController.shared.visibleKey, oldSideThreadIds.contains(visible) {
            AlwaysOnController.shared.chatDisappeared(key: visible)
            if let newHostSessionId {
                AlwaysOnController.shared.chatAppeared(key: newHostSessionId)
            }
        }
    }
}
