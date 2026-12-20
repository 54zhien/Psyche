//
//  BotSheetsModifier.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Every Bot-related presentation (editor sheet, segment history, delete
//  confirmation) plus the `/new-part` navigation notification, kept out of
//  ContentView.body so its type-checker budget is undisturbed — same pattern
//  as FolderAlertsModifier.
//

import SwiftUI

extension Notification.Name {
    /// Posted after `/new-part` creates a fresh Bot segment. `userInfo`:
    /// `["sessionId": <new ChatSession id>]`. ContentView listens here so the
    /// swap happens on iPhone and iPad alike.
    static let openBotSegmentSession = Notification.Name("PsycheOpenBotSegmentSession")
    /// Open the Main + Side Threads panel for a Bot (`userInfo: ["botId": botId]`).
    static let openBotThreadsSheet = Notification.Name("PsycheOpenBotThreadsSheet")
    /// Create and open a new parallel side thread for a Bot (`userInfo: ["botId": botId]`).
    static let createBotSideThread = Notification.Name("PsycheCreateBotSideThread")
}

struct BotSheetsModifier: ViewModifier {
    @Binding var isPresentingBotEditor: Bool
    @Binding var editingBot: BotProfile?
    @Binding var newBotInitiallyPrivate: Bool
    @Binding var segmentsSheetBot: BotProfile?
    @Binding var deletingBot: BotProfile?
    @ObservedObject var sideThreadPanel: SideThreadPanelCoordinator
    let sideThreadPage: SideThreadPanelPage?
    let keyboard: PsycheKeyboardObserver
    let onOpenSession: (String) -> Void
    var onSessionsChanged: () -> Void = {}
    var onBotDeleted: (BotProfile, Bool) -> Void = { _, _ in }
    /// Last-resort page lookup for a Bot chat when the cached session list has
    /// not caught up yet; lets the `…` menu's "New Side Thread" open the panel
    /// instead of failing silently with a nil context.
    var resolveSideThreadPage: (String) -> SideThreadPanelPage? = { _ in nil }

    func body(content: Content) -> some View {
        content
            // While the floating panel is open the main conversation is behind
            // an inert scrim; keep VoiceOver out of it as well.
            .accessibilityHidden(sideThreadPanel.isPanelVisible)
            .overlay {
                SideThreadPanelHost(
                    coordinator: sideThreadPanel,
                    pageContext: sideThreadPage,
                    keyboard: keyboard
                )
            }
            .sheet(isPresented: $isPresentingBotEditor, onDismiss: {
                editingBot = nil
                newBotInitiallyPrivate = false
            }) {
                BotEditorSheet(existingBot: editingBot, initialIsPrivate: newBotInitiallyPrivate) { _ in
                    editingBot = nil
                    newBotInitiallyPrivate = false
                }
            }
            .sheet(item: $segmentsSheetBot) { bot in
                BotSegmentsSheet(
                    bot: bot,
                    onOpenSegment: { segment in
                        // Main Thread / segment navigation keeps pushing as before.
                        segmentsSheetBot = nil
                        onOpenSession(segment.id)
                    },
                    onOpenSideThread: { thread in
                        segmentsSheetBot = nil
                        ensureSideThreadContext(for: bot.id)
                        sideThreadPanel.openSideThread(threadId: thread.id, botId: bot.id)
                    },
                    onCreateSideThread: {
                        segmentsSheetBot = nil
                        ensureSideThreadContext(for: bot.id)
                        Task { @MainActor in
                            if await sideThreadPanel.createAndOpenSideThread(botId: bot.id) {
                                onSessionsChanged()
                            }
                        }
                    }
                )
            }
            .confirmationDialog(
                "Delete Bot?",
                isPresented: Binding(
                    get: { deletingBot != nil },
                    set: { if !$0 { deletingBot = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let bot = deletingBot {
                    Button("Delete Bot and Chats", role: .destructive) {
                        delete(bot, deleteSessions: true)
                    }
                    Button("Remove Bot Only") {
                        delete(bot, deleteSessions: false)
                    }
                }
                Button("Cancel", role: .cancel) { deletingBot = nil }
            } message: {
                if let bot = deletingBot {
                    Text("Deleting \(bot.name) also deletes its conversation parts. Removing it keeps those sessions in Chats.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openBotSegmentSession)) { note in
                guard let sessionId = note.userInfo?["sessionId"] as? String else { return }
                onOpenSession(sessionId)
            }
            .onReceive(NotificationCenter.default.publisher(for: .openBotThreadsSheet)) { note in
                guard let botId = note.userInfo?["botId"] as? String,
                      let bot = BotStore.shared.bot(id: botId) else { return }
                segmentsSheetBot = bot
            }
            .onReceive(NotificationCenter.default.publisher(for: .createBotSideThread)) { note in
                guard let botId = note.userInfo?["botId"] as? String else { return }
                ensureSideThreadContext(for: botId)
                Task { @MainActor in
                    if await sideThreadPanel.createAndOpenSideThread(botId: botId) {
                        onSessionsChanged()
                    }
                }
            }
    }

    private func ensureSideThreadContext(for botId: String) {
        guard sideThreadPanel.context?.botId != botId,
              let page = sideThreadPage ?? resolveSideThreadPage(botId) else { return }
        sideThreadPanel.attach(page: page)
    }

    private func delete(_ bot: BotProfile, deleteSessions: Bool) {
        deletingBot = nil
        Task { @MainActor in
            await BotStore.shared.deleteBot(id: bot.id, deleteSessions: deleteSessions)
            onSessionsChanged()
            onBotDeleted(bot, deleteSessions)
        }
    }
}

extension ContentView {
    /// One-line presentation hook for `ContentView.body`.
    var botSheetsModifier: BotSheetsModifier {
        BotSheetsModifier(
            isPresentingBotEditor: $showBotEditor,
            editingBot: $editingBot,
            newBotInitiallyPrivate: $newBotInitiallyPrivate,
            segmentsSheetBot: $segmentsSheetBot,
            deletingBot: $deletingBot,
            sideThreadPanel: sideThreadPanel,
            sideThreadPage: sideThreadPanelPage,
            keyboard: novaKeyboard,
            onOpenSession: { sessionId in
                switchToSession(sessionId, animated: false)
                refreshSessionList()
            },
            onSessionsChanged: {
                refreshSessionList()
            },
            onBotDeleted: { deletedBot, deleteSessions in
                guard deleteSessions else { return }
                let activeRoute = navigationPath.isEmpty ? nil : currentStackSessionId
                let activeSid = activeRoute.flatMap { persistedSessionId(for: $0) }
                let wasViewingDeletedBot = activeSid == deletedBot.activeSessionId
                    || (activeSid.flatMap { sessionsByIdCache[$0]?.botId } == deletedBot.id)
                if wasViewingDeletedBot, !navigationPath.isEmpty {
                    navigationPath = NavigationPath()
                }
            },
            resolveSideThreadPage: { botId in
                resolveSideThreadPage(forBotId: botId)
            }
        )
    }

    /// The Bot conversation page currently on top of the stack, or nil for
    /// Home, rooms, remote sessions, draft routes, or non-Bot chats.
    var sideThreadPanelPage: SideThreadPanelPage? {
        guard !navigationPath.isEmpty,
              let route = currentStackSessionId,
              Self.remoteSessionRoute(route) == nil,
              !Self.isNewSessionId(route),
              let sid = persistedSessionId(for: route) else { return nil }
        let session = sessionsByIdCache[sid]
            ?? sessions.first(where: { $0.id == sid })
            ?? ChatStore.shared.getSession(sid)
        guard let session, !session.isChild, let botId = session.botId else { return nil }
        return SideThreadPanelPage(botId: botId, hostSessionId: sid)
    }

    /// Resolves the page context for a specific Bot when the derived route
    /// context is unavailable: reads the session straight from the store so a
    /// freshly opened Bot chat can still present its side-thread panel.
    func resolveSideThreadPage(forBotId botId: String) -> SideThreadPanelPage? {
        if let page = sideThreadPanelPage, page.botId == botId { return page }
        guard let route = currentStackSessionId,
              Self.remoteSessionRoute(route) == nil,
              !Self.isNewSessionId(route),
              let sid = persistedSessionId(for: route),
              let session = ChatStore.shared.getSession(sid),
              let sessionBotId = session.botId else { return nil }
        return SideThreadPanelPage(botId: sessionBotId, hostSessionId: sid)
    }
}
