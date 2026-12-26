import SwiftUI

enum HomeNavRoute: Hashable {
    case room(String)
    case historyRoom(room: String, message: String)
    case newRoom
    case settings
}

struct HistorySessionTarget: Equatable {
    let session: String
    let message: String
}

enum HomeFilterKind: String, CaseIterable, Identifiable {
    case needsReply
    case working
    case failed
    case scheduled
    case idle

    var id: String { rawValue }

    var portraitActivity: BloubActivity {
        switch self {
        case .working: .thinking
        case .needsReply: .notify
        case .failed: .alert
        case .scheduled: .sleep
        case .idle: .idle
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .working: "In progress"
        case .needsReply: "Needs your reply"
        case .idle: "Idle"
        case .failed: "Needs attention"
        case .scheduled: "Scheduled tasks"
        }
    }
}

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

extension ContentView {
    // Apply app font scaling inside the unified NavigationStack hosting boundary.
    var homeNavigationLayout: some View {
        NavigationStack(path: $navigationPath) {
            homeListHost
                .onChange(of: navigationPath.count) { _ in
                    if !navigationPath.isEmpty { showHomeInbox = false }
                }
                .navigationDestination(for: String.self) { id in
                    pushedSessionChat(id)
                        .id(id)
                }
                .navigationDestination(for: HomeNavRoute.self) { route in
                    homeNavDestination(route)
                }
        }
        .sheet(isPresented: $showHomeInbox, onDismiss: navigateFromInbox) {
            HomeInboxPresentation(sessions: sessions) { target in
                pendingInboxTarget = target
                showHomeInbox = false
            }
            .appFontScale()
        }
        .appFontScale()
        .overlay {
            PsycheLaunchHandoff(isHome: navigationPath.isEmpty)
        }
    }

    private func navigateFromInbox() {
        guard let target = pendingInboxTarget else { return }
        pendingInboxTarget = nil
        guard navigationPath.isEmpty else { return }
        switch target {
        case .bot(let id):
            if let bot = botStore.bot(id: id) { openBot(bot) }
        case .room(let id):
            openRoom(id)
        case .session(let id):
            switchToSession(id, animated: true)
        }
    }

    private func pushedSessionChat(_ id: String) -> some View {
        sessionChat(id)
            .id(historySessionTarget?.session == id ? id + ":" + (historySessionTarget?.message ?? "") : id)
            .environment(\.novaNewChatAction, { startNewNovaChat() })
            .onAppear {
                novaChatAppeared(id, isPushed: true)
                shareLog.info("🔄SESSION stackNav APPEAR id=\(id)")
                HangDetector.mark("chat appear")
            }
            .onDisappear {
                shareLog.info("🔄SESSION stackNav DISAPPEAR id=\(id)")
                HangDetector.mark("chat disappear")
            }
    }

    @ViewBuilder
    private func homeNavDestination(_ route: HomeNavRoute) -> some View {
        switch route {
        case .settings:
            SettingsSheet(showTerminal: $showTerminal, browserPool: browserPool, navPath: $navigationPath) {
                homeProfileMenu
            }
        case .newRoom:
            RoomMemberPicker { room in
                navigationPath = NavigationPath([HomeNavRoute.room(room.id)])
            }
        case .room(let roomId):
            BotRoomChatView(roomId: roomId)
        case .historyRoom(let room, let message):
            BotRoomChatView(roomId: room, historyMessageId: message)
                .id(room + ":" + message)
        }
    }

    @ViewBuilder
    private func sessionChat(_ id: String) -> some View {
        if let remote = Self.remoteSessionRoute(id) {
            AIChatView(sessionId: remote.sessionId, remoteDeviceId: remote.deviceId)
        } else {
            // The host's .id remains the draft route after persistence, so
            // the existing StateObject stays mounted. Pass the real ID so a
            // later appearance can recover the same VM from the cache.
            AIChatView(sessionId: persistedSessionId(for: id),
                       draftId: Self.isNewSessionId(id) ? id : nil,
                       historyMessageId: historySessionTarget?.session == id ? historySessionTarget?.message : nil)
        }
    }
}
