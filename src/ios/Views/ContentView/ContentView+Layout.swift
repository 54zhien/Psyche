import SwiftUI

enum HomeNavRoute: Hashable {
    case explore
    case tool(PsycheNovaPinnedTool)
    case room(String)
}

enum HomeFilterTab: String, CaseIterable, Identifiable {
    case all, bots, rooms

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .bots: "Bots"
        case .rooms: "Rooms"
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
        case .explore:
            NovaExploreView(
                tabStore: novaTabStore,
                bottomClearance: 0,
                isWide: isWideLayout,
                transitionNamespace: novaExploreTransition,
                onSelectTool: openExploreTool,
                onOpenSettings: { activeToolSheet = .settings }
            )
        case .tool(let tool):
            if #available(iOS 18.0, *), !reduceMotion {
                novaTool(tool, isWide: isWideLayout)
                    .navigationTransition(.zoom(sourceID: tool.rawValue, in: novaExploreTransition))
            } else {
                novaTool(tool, isWide: isWideLayout)
            }
        case .room(let roomId):
            BotRoomPlaceholderView(roomId: roomId)
        }
    }

    private func novaTool(_ tool: PsycheNovaPinnedTool, isWide: Bool) -> some View {
        Group {
            if tool == .files {
                NovaFilesTabView(bottomClearance: 0)
            } else {
                novaToolContent(tool)
                    .modifier(NovaBottomScrollEdgeHost(clearance: 0))
            }
        }
    }

    @ViewBuilder
    private func novaToolContent(_ tool: PsycheNovaPinnedTool) -> some View {
        switch tool {
        case .skills: SkillsManagementView()
        case .mcp: MCPIntegrationsView()
        case .agentTools: ToolsSettingsView()
        case .subAgents: HelperSettingsView(showsRunActivity: true)
        case .soul: SoulSettingsView(botId: botStore.mainBot?.id ?? BotProfile.defaultMainId)
        case .memory: MemoryManagementView()
        case .providers: ProviderInstancesView()
        case .usage: UsageStatsView()
        case .alarms:
            Text("Alarms are unavailable on this device.")
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
                .padding(PsycheSpacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PsycheColors.bgCanvas)
                .navigationTitle(tool.title)
        case .files, .terminal, .browser:
            EmptyView()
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

/// Temporary placeholder for Multi-Bot Room Chat (replaced in Step 4 by full BotRoomChatView).
struct BotRoomPlaceholderView: View {
    let roomId: String

    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var botStore = BotStore.shared

    private var room: BotRoom? {
        botRoomStore.room(id: roomId)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.lg) {
                if let room {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                        HStack(spacing: PsycheSpacing.sm) {
                            if !room.icon.isEmpty {
                                SoulIconView(icon: room.icon, size: 32)
                            }
                            Text(verbatim: room.name)
                                .font(PsycheTypography.headlineSmall)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }

                        if !room.topic.isEmpty {
                            Text(verbatim: room.topic)
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                        Text("Members (\(room.memberBotIds.count))")
                            .font(PsycheTypography.labelLarge)
                            .foregroundStyle(PsycheColors.textSecondary)

                        ForEach(room.memberBotIds, id: \.self) { botId in
                            let member = botStore.bot(id: botId)
                            HStack(spacing: PsycheSpacing.smPlus) {
                                SoulIconView(icon: member?.displayIcon ?? "🤖", size: 28)
                                    .frame(width: 34, height: 34)
                                    .background(PsycheColors.bgListIcon, in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: member?.name ?? botId)
                                        .font(PsycheTypography.titleSmall)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                    if let role = member?.roleSummary, !role.isEmpty {
                                        Text(verbatim: role)
                                            .font(PsycheTypography.bodySmall)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(PsycheSpacing.md)
                            .modifier(PsycheSurfaceModifier(radius: PsycheRadius.surface))
                        }
                    }
                } else {
                    Text("Room not found")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .padding(PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
        .navigationTitle(room?.name ?? AppLocalized("Room"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
