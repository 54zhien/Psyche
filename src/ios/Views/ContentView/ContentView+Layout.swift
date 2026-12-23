import SwiftUI

enum HomeNavRoute: Hashable {
    case room(String)
    case inbox
}

enum HomeFilterKind: String, CaseIterable, Identifiable {
    case working
    case needsReply
    case paused
    case idle
    case failed
    case scheduled

    var id: String { rawValue }

    var portraitActivity: BloubActivity {
        switch self {
        case .working: .thinking
        case .needsReply: .notify
        case .paused: .sleep
        case .failed: .alert
        case .idle, .scheduled: .idle
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .working: "Working"
        case .needsReply: "Needs Reply"
        case .paused: "Paused"
        case .idle: "Idle"
        case .failed: "Failed Status"
        case .scheduled: "Scheduled"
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
                .navigationDestination(for: String.self) { id in
                    pushedSessionChat(id)
                        .id(id)
                }
                .navigationDestination(for: HomeNavRoute.self) { route in
                    homeNavDestination(route)
                }
        }
        .appFontScale()
    }

    private func pushedSessionChat(_ id: String) -> some View {
        sessionChat(id)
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
        case .room(let roomId):
            BotRoomChatView(roomId: roomId)
        case .inbox:
            HomeInboxView(
                sessions: sessions,
                onOpenBot: { botId in
                    guard let bot = botStore.bot(id: botId) else { return }
                    openBot(bot)
                },
                onOpenRoom: { roomId in
                    openRoom(roomId)
                },
                onOpenSession: { sessionId in
                    switchToSession(sessionId, animated: true)
                }
            )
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
                       initialGroupId: Self.extractGroupId(from: id))
        }
    }
}

/// Adds top and bottom scroll-edge effects to Nova tool destinations.
struct NovaBottomScrollEdgeHost: ViewModifier {
    let clearance: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
            .modifier(PsycheBottomScrollEdgeHost(clearance: clearance))
    }
}
