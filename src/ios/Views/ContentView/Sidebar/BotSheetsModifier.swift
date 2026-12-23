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
}

struct BotSheetsModifier: ViewModifier {
    @Binding var isPresentingBotEditor: Bool
    @Binding var editingBot: BotProfile?
    @Binding var newBotInitiallyPrivate: Bool
    @Binding var deletingBot: BotProfile?
    let onOpenSession: (String) -> Void
    var onSessionsChanged: () -> Void = {}
    var onBotDeleted: (BotProfile, Bool) -> Void = { _, _ in }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresentingBotEditor, onDismiss: {
                editingBot = nil
                newBotInitiallyPrivate = false
            }) {
                BotEditorSheet(existingBot: editingBot, initialIsPrivate: newBotInitiallyPrivate) { _ in
                    editingBot = nil
                    newBotInitiallyPrivate = false
                }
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
            deletingBot: $deletingBot,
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
            }
        )
    }
}
