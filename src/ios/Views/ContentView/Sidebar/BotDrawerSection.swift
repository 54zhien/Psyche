//
//  BotDrawerSection.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  The Bot roster in the sidebar: one Liquid Glass row per Bot plus the
//  compact "Bots" section header used by both the iPhone drawer and the
//  iPad split list. Rows mirror SessionRow's geometry (30pt identity tile,
//  two text lines, trailing status slot) and use the same drawer card
//  surfaces as Pinned / date-grouped chats.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

/// One Bot in the sidebar roster. Tapping opens (or creates) its active
/// segment; the context menu owns every destructive / lifecycle action.
struct BotDrawerRow: View {
    let bot: BotProfile
    /// A segment of this Bot is currently running an agent loop.
    let isActive: Bool
    let isHighlighted: Bool
    let previewText: String?
    let sideThreadCount: Int
    let segmentKind: DrawerCardSegmentKind
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onNewSideThread: () -> Void
    let onShowThreads: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    private var subtitleText: String {
        if let previewText, !previewText.isEmpty { return previewText }
        let role = bot.roleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return role.isEmpty ? AppLocalized("Tap to chat") : role
    }

    var body: some View {
        Button(action: onOpen) {
            rowContent
        }
        .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
        .contextMenu { contextMenu }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            DrawerGlassRowBackground(kind: segmentKind, isHighlighted: isHighlighted)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: bot.name))
        .accessibilityValue(Text(verbatim: subtitleText))
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : [.isButton])
    }

    private var rowContent: some View {
        HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
            botIcon

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: 5) {
                    Text(verbatim: bot.name)
                        .font(.system(size: fontSettings.scaledApp(15), weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if bot.isMain { mainBadge }
                    if bot.isPrivate {
                        PsycheIconView(systemName: "lock.shield.fill", size: 10)
                            .foregroundStyle(PsycheColors.textTertiary)
                            .accessibilityHidden(true)
                    }
                    if bot.isPinned {
                        PsycheIconView(systemName: "pin.fill", size: 10)
                            .foregroundStyle(PsycheColors.textTertiary)
                            .accessibilityHidden(true)
                    }
                }

                Text(verbatim: subtitleText)
                    .font(.system(size: fontSettings.scaledApp(13)))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if sideThreadCount > 0 {
                HStack(spacing: 3) {
                    PsycheIconView(systemName: "bubble.left.and.bubble.right", size: 10.5)
                    Text(verbatim: "\(sideThreadCount)")
                        .font(.system(size: fontSettings.scaledApp(11), weight: .semibold))
                }
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(PsycheColors.bgTertiary))
                .fixedSize()
                .accessibilityHidden(true)
            }

            if !bot.executionTarget.isLocal {
                // Phase 3 slot: a Bot running on a remote Windows/macOS host.
                PsycheIconView(systemName: "desktopcomputer", size: 12)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
        .padding(.vertical, 6)
        .frame(minHeight: PsycheMetrics.Sidebar.drawerRowMinHeight)
        .contentShape(Rectangle())
    }

    private var botIcon: some View {
        SoulIconView(icon: bot.displayIcon, size: 30)
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .fill(PsycheColors.bgListIcon)
            )
            .overlay {
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if isActive {
                    BotRunningDot()
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private var mainBadge: some View {
        Text("Main")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(PsycheColors.textAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(PsycheColors.textAccent.opacity(0.14)))
            .fixedSize()
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button { onEdit() } label: {
            Label("Edit Bot", systemImage: "pencil")
        }
        Button { onNewSideThread() } label: {
            Label("New Side Thread", systemImage: "plus.bubble")
        }
        Button { onShowThreads() } label: {
            Label("Side Threads", systemImage: "bubble.left.and.bubble.right")
        }
        Button { onTogglePin() } label: {
            Label(bot.isPinned ? "Unpin" : "Pin",
                  systemImage: bot.isPinned ? "pin.slash" : "pin")
        }
        if !bot.isMain && bot.id != BotProfile.defaultMainId {
            Divider()
            Button(role: .destructive) { onDelete() } label: {
                Label("Delete Bot", systemImage: "trash")
            }
        }
    }
}

/// Small pulsing success dot layered over the Bot icon while its active
/// segment runs. Reduce Motion keeps the dot static.
private struct BotRunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.statusSuccessText)
            .frame(width: 8, height: 8)
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.bgElevatedPrimary, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .scaleEffect(pulsing ? 1.15 : 0.92)
            .opacity(pulsing ? 0.86 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}

extension ContentView {
    /// "Bots" — the compact roster that sits between the Nova navigation
    /// island and Pinned. Rendered by both list layouts; hidden while
    /// selecting or searching so the result list stays a chat list.
    @ViewBuilder
    var novaBotsSection: some View {
        if botStore.hasBootstrapped {
            botSectionHeaderRow

            let bots = botStore.bots
            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                botDrawerRow(bot, segmentKind: botSegmentKind(index: index, total: bots.count))
            }

            Color.clear
                .frame(height: 8)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .modifier(SelectionDisabledIfAvailable())
        }
    }

    private var botSectionHeaderRow: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Text("Bots")
                .font(.system(size: 12.5, weight: .semibold))
                .modifier(DrawerSectionLabelBadge())

            Spacer(minLength: 0)

            Button {
                editingBot = nil
                showBotEditor = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(PsycheColors.bgListIcon))
                    .overlay {
                        Circle()
                            .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Bot"))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .modifier(SelectionDisabledIfAvailable())
    }

    private func botDrawerRow(_ bot: BotProfile,
                              segmentKind: DrawerCardSegmentKind) -> BotDrawerRow {
        BotDrawerRow(
            bot: bot,
            isActive: botIsRunning(bot),
            isHighlighted: botIsHighlighted(bot),
            previewText: botPreviewText(bot),
            sideThreadCount: botSideThreadCount(bot),
            segmentKind: segmentKind,
            onOpen: { openBot(bot) },
            onEdit: {
                editingBot = bot
                showBotEditor = true
            },
            onNewSideThread: { startNewBotSideThread(bot) },
            onShowThreads: { segmentsSheetBot = bot },
            onTogglePin: {
                Task { @MainActor in
                    await botStore.togglePin(botId: bot.id)
                }
            },
            onDelete: { deletingBot = bot }
        )
    }

    private func botIsRunning(_ bot: BotProfile) -> Bool {
        if let sessionId = bot.activeSessionId, sessionIsRunning(sessionId) {
            return true
        }
        return sessions.contains {
            $0.botId == bot.id && !$0.isArchivedBotSegment && sessionIsRunning($0.id)
        }
    }

    private func botIsHighlighted(_ bot: BotProfile) -> Bool {
        guard novaDestination == .home else { return false }
        let activeRoute: String? = isWideLayout
            ? selectedSessionId
            : (navigationPath.isEmpty ? novaActiveSessionId : currentStackSessionId)
        guard let activeId = activeRoute.flatMap({ persistedSessionId(for: $0) }) else {
            return false
        }
        if sessionsByIdCache[activeId]?.botId == bot.id {
            return true
        }
        return bot.activeSessionId == activeId
    }

    private func botSideThreadCount(_ bot: BotProfile) -> Int {
        let openSessions = sessions.filter {
            $0.botId == bot.id && !$0.isArchivedBotSegment && $0.source != "scheduled"
        }
        let mainId = botStore.resolvedMainThreadId(for: bot.id, segments: openSessions) ?? bot.activeSessionId
        return openSessions.filter { $0.id != mainId }.count
    }

    private func botPreviewText(_ bot: BotProfile) -> String? {
        guard let sessionId = bot.activeSessionId else { return nil }
        let session = sessionsByIdCache[sessionId] ?? sessions.first { $0.id == sessionId }
        guard let preview = session?.lastMessage, !preview.isEmpty else { return nil }
        return preview
    }

    private func botSegmentKind(index: Int, total: Int) -> DrawerCardSegmentKind {
        if total <= 1 { return .lone }
        if index == 0 { return .top }
        if index >= total - 1 { return .bottom }
        return .middle
    }

    /// Open the Bot's current segment, creating Part 1 on first tap.
    func openBot(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.openOrCreateActiveSession(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }

    /// `/new-part` equivalent from the row's context menu.
    func startNewBotPart(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.startNewSegment(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }

    /// Open a new parallel side thread under `bot` without archiving Main.
    func startNewBotSideThread(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.createSideThread(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: false)
            closeNovaDrawer()
        }
    }
}
