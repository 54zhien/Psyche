import SwiftUI

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

extension ContentView {
    // Apply app font scaling inside each column's hosting boundary.
    var splitLayout: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sessionList(useNavigationLinks: false)
                .appFontScale()
        } detail: {
            novaPageHost { destination in
                switch destination {
                case .home: detailView
                case .more: novaExploreNavigation(isWide: true)
                case .tool(let tool): novaTool(tool, isWide: true)
                }
            }
            .appFontScale()
        }
    }

    private var novaToolScrollEdgeClearance: CGFloat {
        // Preserve the existing tool-page scroll-edge layout independently of chat.
        !novaKeyboard.isVisible && !isSelecting && navigationPath.isEmpty
            ? PsycheNovaTabBar.totalClearance : 0
    }

    private var novaSidebarHasUnread: Bool {
        let visibleRoute = isWideLayout ? selectedSessionId : currentStackSessionId
        let activeId = novaDestination == .home ? visibleRoute.flatMap { persistedSessionId(for: $0) } : nil
        return sidebarBadgeStore.unreadSessionIds.contains { $0 != activeId }
    }

    var stackLayout: some View {
        PsycheSidebarDrawer(
            isOpen: $isNovaDrawerOpen,
            edgeDragEnabled: !isSelecting && navigationPath.isEmpty
                && (novaDestination != .more || novaExplorePath.isEmpty),
            canStartEdgeDrag: { true }
        ) {
            novaPageHost { destination in
                novaDestinationContent(destination)
                    .accessibilityHidden(isNovaDrawerOpen)
            }
        } drawer: {
            novaDrawer
        }
    }

    private func novaPageHost<Content: View>(
        @ViewBuilder content: @escaping (PsycheNovaDestination) -> Content
    ) -> some View {
        PsycheNovaRouteHost(destination: $novaDestination) { destination in
            content(destination)
                .environment(\.novaSidebarHasUnread, novaSidebarHasUnread)
        }
    }

    @ViewBuilder
    private func novaDestinationContent(_ destination: PsycheNovaDestination) -> some View {
        switch destination {
        case .home:
            NavigationStack(path: $navigationPath) {
                novaHostedChat(novaActiveSessionId)
                    .id(novaActiveSessionId)
                    .navigationDestination(for: String.self) { id in
                        novaHostedChat(id, isPushed: true)
                            .id(id)
                    }
            }
        case .more:
            novaExploreNavigation(isWide: false)
        case .tool(let tool):
            NavigationStack { novaTool(tool, isWide: false) }
        }
    }

    private func novaHostedChat(_ id: String, isPushed: Bool = false) -> some View {
        sessionChat(id)
            .environment(\.isNovaHostedChat, !isPushed)
            .environment(\.openNovaDrawer, isPushed ? nil : { openNovaDrawer() })
            .environment(\.novaNewChatAction, { startNewNovaChat() })
            .onAppear {
                novaChatAppeared(id, isPushed: isPushed)
                shareLog.info("🔄SESSION stackNav APPEAR id=\(id)")
                HangDetector.mark("chat appear")
            }
            .onDisappear {
                shareLog.info("🔄SESSION stackNav DISAPPEAR id=\(id)")
                HangDetector.mark("chat disappear")
            }
    }

    private func novaExploreNavigation(isWide: Bool) -> some View {
        NavigationStack(path: $novaExplorePath) {
            NovaExploreView(
                tabStore: novaTabStore,
                bottomClearance: novaToolScrollEdgeClearance,
                isWide: isWide,
                transitionNamespace: novaExploreTransition,
                onOpenDrawer: isWide ? { columnVisibility = .all } : openNovaDrawer,
                onSelectTool: openExploreTool,
                onOpenSettings: { activeToolSheet = .settings }
            )
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PsycheNovaPinnedTool.self) { tool in
                if #available(iOS 18.0, *), !reduceMotion {
                    novaTool(tool, isWide: isWide)
                        .navigationTransition(.zoom(sourceID: tool.rawValue, in: novaExploreTransition))
                } else {
                    novaTool(tool, isWide: isWide)
                }
            }
        }
    }

    private func openExploreTool(_ tool: PsycheNovaPinnedTool) {
        switch tool {
        case .terminal, .browser:
            selectNovaDestination(.tool(tool))
        case .alarms where alarmkit_is_usable():
            selectNovaDestination(.tool(tool))
        default:
            novaExplorePath.append(tool)
        }
    }

    private func novaTool(_ tool: PsycheNovaPinnedTool, isWide: Bool) -> some View {
        let clearance = novaToolScrollEdgeClearance
        return Group {
            if tool == .files {
                NovaFilesTabView(bottomClearance: clearance)
            } else {
                novaToolContent(tool)
                    .modifier(NovaBottomScrollEdgeHost(clearance: clearance))
            }
        }
        .modifier(NovaDestinationToolbar(onOpenDrawer: isWide ? nil : openNovaDrawer))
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
    private var detailView: some View {
        if let id = selectedSessionId {
            sessionChat(id)
                .id(id)
                .onAppear {
                    let localId = Self.remoteSessionRoute(id) == nil ? persistedSessionId(for: id) : nil
                    AIChatViewModel.activeSessionId = localId
                    if let localId { SessionBadgeStore.shared.remove(.unread, for: localId) }
                    AlwaysOnController.shared.chatSelectionChanged(to: id)
                    draftLog.info("🔑DRAFT detailView APPEAR id=\(id) effectiveId=\(localId ?? "nil") isDraft=\(Self.isNewSessionId(id))")
                }
                .onDisappear {
                    draftLog.info("🔑DRAFT detailView DISAPPEAR id=\(id)")
                }
        } else {
            VStack(spacing: PsycheSpacing.md) {
                PsycheListIconBadge(systemImage: "bubble.left.and.bubble.right", tint: .neutral)
                Text("No Bot Selected")
                    .font(PsycheTypography.titleLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text("Select a Bot or create a new one")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            .multilineTextAlignment(.center)
            .padding(PsycheSpacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PsycheColors.bgCanvas)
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

private struct PsycheNovaRouteHost<Page: View>: View {
    @Binding var destination: PsycheNovaDestination
    @ViewBuilder let page: (PsycheNovaDestination) -> Page

    var body: some View {
        page(destination).id(destination)
    }
}

private struct NovaDestinationToolbar: ViewModifier {
    let onOpenDrawer: (() -> Void)?

    func body(content: Content) -> some View {
        content.toolbar {
            if let onOpenDrawer {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onOpenDrawer) {
                        PsycheDrawerGlyph(size: 23)
                    }
                    .modifier(PsycheDrawerAccessibility())
                }
            }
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
