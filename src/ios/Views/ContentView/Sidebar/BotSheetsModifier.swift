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
    @Binding var segmentsSheetBot: BotProfile?
    @Binding var deletingBot: BotProfile?
    let onOpenSession: (String) -> Void
    var onSessionsChanged: () -> Void = {}
    var onBotDeleted: (BotProfile, Bool) -> Void = { _, _ in }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresentingBotEditor, onDismiss: {
                editingBot = nil
            }) {
                BotEditorSheet(existingBot: editingBot) { _ in
                    editingBot = nil
                }
            }
            .sheet(item: $segmentsSheetBot) { bot in
                BotSegmentsSheet(
                    bot: bot,
                    onOpenSegment: { segment in
                        segmentsSheetBot = nil
                        onOpenSession(segment.id)
                    },
                    onCreateSideThread: {
                        segmentsSheetBot = nil
                        Task { @MainActor in
                            guard let session = await BotStore.shared.createSideThread(for: bot.id) else {
                                return
                            }
                            onSessionsChanged()
                            onOpenSession(session.id)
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
                Task { @MainActor in
                    guard let session = await BotStore.shared.createSideThread(for: botId) else {
                        return
                    }
                    onSessionsChanged()
                    onOpenSession(session.id)
                }
            }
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
            segmentsSheetBot: $segmentsSheetBot,
            deletingBot: $deletingBot,
            onOpenSession: { sessionId in
                switchToSession(sessionId, animated: false)
                closeNovaDrawer()
                refreshSessionList()
            },
            onSessionsChanged: {
                refreshSessionList()
            },
            onBotDeleted: { deletedBot, deleteSessions in
                guard deleteSessions else { return }
                let activeRoute = isWideLayout
                    ? selectedSessionId
                    : (navigationPath.isEmpty ? novaActiveSessionId : currentStackSessionId)
                let activeSid = activeRoute.flatMap { persistedSessionId(for: $0) }
                let wasViewingDeletedBot = activeSid == deletedBot.activeSessionId
                    || (activeSid.flatMap { sessionsByIdCache[$0]?.botId } == deletedBot.id)
                if wasViewingDeletedBot, let mainBot = botStore.mainBot {
                    openBot(mainBot)
                }
            }
        )
    }
}
