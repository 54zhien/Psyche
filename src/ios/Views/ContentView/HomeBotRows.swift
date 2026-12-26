//
//  HomeBotRows.swift
//  Psyche - flat Home list rows (Bots + multi-Bot rooms), long-press context
//  menus, and the shared empty-state card.
//

import SwiftUI

struct HomeConversationHeader: View {
    @ObservedObject var controls: HomeListControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 12) {
            Text("Recent Conversations")
                .font(.headline)
                .foregroundStyle(HomeGold.ink)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)

            LinearGradient(colors: [HomeGold.accent.opacity(0.7), HomeGold.accent.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 1 / displayScale)
                .accessibilityHidden(true)

            Menu {
                ForEach(HomeFilterKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { controls.filter == kind },
                        set: { enabled in controls.filter = enabled ? kind : nil }
                    ))
                    .accessibilityIdentifier("home.filter." + kind.rawValue)
                }
            } label: {
                HStack(spacing: 4) {
                    PsycheIconView(systemName: "slider.horizontal.3", size: 17)
                        .foregroundStyle(HomeGold.ink)
                    if controls.filter != nil {
                        Circle()
                            .fill(HomeGold.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 50, height: 32)
                .animation(PsycheMotion.resolved(.easeInOut(duration: 0.18), reduceMotion: reduceMotion),
                           value: controls.filter != nil)
                .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Filter"))
            .accessibilityValue(controls.filter.map { Text($0.title) } ?? Text(verbatim: ""))
            .accessibilityIdentifier("home.filter")
        }
        .frame(minHeight: 48)
        .padding(.horizontal, HomeDockMetrics.rowInset)
    }
}

struct HomeRowSeparator: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(HomeGold.rule)
            .frame(height: 1 / displayScale)
            .padding(.leading, HomeDockMetrics.rowAvatarSize + HomeDockMetrics.rowGap)
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Flat Row Shell

private struct HomeFlatRow<Avatar: View, MenuContent: View>: View {
    let title: String
    let subtitle: String
    let timestamp: Date
    let highlightQuery: String?
    @ViewBuilder let avatar: () -> Avatar
    @ViewBuilder let menu: () -> MenuContent
    let action: () -> Void

    @ObservedObject private var fontSettings = FontSettings.shared

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: HomeDockMetrics.rowGap) {
                avatar()

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        HomeHighlightedText(
                            text: title,
                            query: highlightQuery,
                            font: .system(size: fontSettings.scaledApp(16), weight: .semibold),
                            baseColor: HomeGold.ink
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                        Spacer(minLength: 0)

                        Text(verbatim: HomeMessageFormatting.listTimestamp(timestamp))
                            .font(.system(size: fontSettings.scaledApp(12.5)))
                            .foregroundStyle(HomeGold.timestamp)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    HomeHighlightedText(
                        text: subtitle,
                        query: highlightQuery,
                        font: .system(size: fontSettings.scaledApp(14)),
                        baseColor: HomeGold.secondary
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu { menu() }
    }
}

struct HomeHighlightedText: View {
    let text: String
    let query: String?
    let font: Font
    let baseColor: Color

    var body: some View {
        if let query, !query.isEmpty,
           SearchKeywords.firstHit(in: text, terms: SearchKeywords.terms(query)) != nil {
            Text(HomeMessageFormatting.highlightedAttributedString(text: text, query: query, baseColor: baseColor))
                .font(font)
        } else {
            Text(verbatim: text)
                .font(font)
                .foregroundStyle(baseColor)
        }
    }
}

// MARK: - Bot Row

struct HomeBotListRow: View {
    let bot: BotProfile
    let motion: Namespace.ID
    let status: HomeFilterKind
    let previewText: String?
    let timestamp: Date
    var highlightQuery: String? = nil
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    private var subtitleText: String {
        if let previewText, !previewText.isEmpty { return previewText }
        let role = bot.roleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return role.isEmpty ? AppLocalized("Tap to chat") : role
    }

    private var canDelete: Bool {
        !bot.isMain && bot.id != BotProfile.defaultMainId
    }

    var body: some View {
        HomeFlatRow(
            title: bot.name,
            subtitle: subtitleText,
            timestamp: timestamp,
            highlightQuery: highlightQuery,
            avatar: { avatar },
            menu: {
                HomeBotContextMenu(
                    bot: bot,
                    onEdit: onEdit,
                    onTogglePin: canDelete ? onTogglePin : nil,
                    onDelete: canDelete ? onDelete : nil
                )
            },
            action: onOpen
        )
        .accessibilityIdentifier("home.bot." + bot.id)
    }

    private var avatar: some View {
        HomeBotPortrait(bot: bot, status: status, size: 36)
            .frame(width: HomeDockMetrics.rowAvatarSize, height: HomeDockMetrics.rowAvatarSize)
            .background { HomePortraitDisc(bot: bot) }
            .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
    }
}

// MARK: - Room Row

struct HomeRoomListRow: View {
    let room: BotRoom
    let motion: Namespace.ID
    let memberBots: [BotProfile]
    let statusForBot: (BotProfile) -> HomeFilterKind
    let lastPreview: String?
    var highlightQuery: String? = nil
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onSettings: () -> Void
    let onDelete: () -> Void

    private var subtitleText: String {
        if let lastPreview, !lastPreview.isEmpty { return lastPreview }
        let topic = room.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty { return topic }
        return AppLocalized("Tap to open room")
    }

    var body: some View {
        HomeFlatRow(
            title: room.name,
            subtitle: subtitleText,
            timestamp: room.updatedAt,
            highlightQuery: highlightQuery,
            avatar: {
                HomeRoomAvatarView(
                    room: room,
                    members: memberBots,
                    statusForBot: statusForBot,
                    size: HomeDockMetrics.rowAvatarSize
                )
                .matchedGeometryEffect(id: HomeChatItem.room(room).id, in: motion)
            },
            menu: {
                HomeRoomContextMenu(
                    room: room,
                    onTogglePin: onTogglePin,
                    onSettings: onSettings,
                    onDelete: onDelete
                )
            },
            action: onOpen
        )
    }
}

// MARK: - Context Menus

/// Long-press menu for a Bot. Marker rows are informational (disabled) so
/// Chief / Private / Pinned status stays available without
/// adding visual chrome to the flat row.
struct HomeBotContextMenu: View {
    @ObservedObject private var locks = SessionLockStore.shared
    let bot: BotProfile
    var onEdit: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    private var hasMarkers: Bool {
        bot.isMain || bot.isPrivate || bot.isPinned
    }

    var body: some View {
        if bot.isMain {
            infoItem("Chief", icon: .starFilled)
        }
        if bot.isPrivate {
            infoItem("Private", icon: .lockFilled)
        }
        if bot.isPinned {
            infoItem("Pinned", icon: .starFilled)
        }

        if hasMarkers {
            Divider()
        }

        if locks.globalEnabled, let sid = bot.activeSessionId, !sid.isEmpty {
            Button {
                Task { await locks.toggleProtection(sid) }
            } label: {
                PsycheLabel(locks.isLocked(sid) ? AppLocalized("Remove session lock") : AppLocalized("Lock this session"),
                            systemName: locks.isLocked(sid) ? "lock.open" : "lock")
            }
        }
        if let onEdit {
            Button(action: onEdit) {
                PsycheLabel("Edit Bot", icon: .pencil)
            }
        }
        if let onTogglePin {
            Button(action: onTogglePin) {
                PsycheLabel(
                    LocalizedStringKey(bot.isPinned ? "Unstar Bot" : "Star Bot"),
                    icon: bot.isPinned ? .starFilled : .star
                )
            }
        }
        if let onDelete {
            Divider()
            Button(role: .destructive, action: onDelete) {
                PsycheLabel("Delete Bot", icon: .trash)
            }
        }
    }

    private func infoItem(_ title: LocalizedStringKey, icon: PsycheIcon) -> some View {
        Button(action: {}) {
            PsycheLabel(title, icon: icon)
        }
        .disabled(true)
    }
}

/// Long-press menu for a group room, including the star toggle shown in the
/// top star area.
struct HomeRoomContextMenu: View {
    let room: BotRoom
    let onTogglePin: () -> Void
    let onSettings: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onTogglePin) {
            PsycheLabel(
                LocalizedStringKey(room.isPinned ? "Unstar Group Chat" : "Star Group Chat"),
                icon: room.isPinned ? .starFilled : .star
            )
        }
        Button(action: onSettings) {
            PsycheLabel("Room Settings", icon: .pencil)
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            PsycheLabel("Delete Room", icon: .trash)
        }
    }
}

// MARK: - Empty State Card

struct HomeEmptyCard: View {
    let icon: PsycheIcon
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var buttonTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(icon, size: 28)
                .foregroundStyle(PsycheColors.iconAccent)
            Text(title)
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
            if let buttonTitle, let action {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .padding(.top, 4)
            }
        }
        .padding(PsycheSpacing.xl)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
                .fill(PsycheSettingsHairline.cardFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
                .strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
        .padding(.top, PsycheSpacing.sm)
    }
}

/// Scope asynchronous results to their query and lock state. Neither stale
/// hits nor previously unlocked snippets may flash when switching contexts.
private struct HistoryQuery: Hashable {
    let text: String
    let excluded: Set<String>
}

struct HomeHistoryResults: View {
    let query: String
    let hasNameMatches: Bool
    let onOpenHit: (ChatStore.HomeHit) -> Void
    @ObservedObject private var locks = SessionLockStore.shared
    @ObservedObject private var bots = BotStore.shared
    @ObservedObject private var rooms = BotRoomStore.shared
    @State private var completed: HistoryQuery?
    @State private var hits: [ChatStore.HomeHit] = []

    var body: some View {
        let key = HistoryQuery(text: query, excluded: locks.protectedSessionIds)
        let shown = completed == key ? hits.filter { title(for: $0) != nil } : []
        VStack(alignment: .leading, spacing: 0) {
            if !shown.isEmpty {
                Text("Chat history")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(shown) { hit in
                        historyRow(hit)
                    }
                }
            } else if !hasNameMatches, completed == key {
                Text("No matches")
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 44)
                    .accessibilityIdentifier("home.search.empty")
            } else if completed != key {
                // Keep a real row mounted in the lazy stack while the history
                // request runs, even when no bot name matches.
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
        }
        .task(id: key) {
            do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
            let matches = await ChatStore.shared.homeHistory(query: key.text, excluding: key.excluded)
            guard !Task.isCancelled else { return }
            hits = matches
            completed = key
        }
    }

    private func title(for hit: ChatStore.HomeHit) -> String? {
        switch hit.destination {
        case .bot(let id, _): bots.bot(id: id)?.name
        case .room(let id): rooms.room(id: id)?.name
        }
    }

    private func historyRow(_ hit: ChatStore.HomeHit) -> some View {
        Button {
            onOpenHit(hit)
        } label: {
            HStack(spacing: 12) {
                PsycheIconView(systemName: "bubble.left", size: 21)
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(PsycheSettingsHairline.strokeColor))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: title(for: hit) ?? "").font(.body.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text(verbatim: HomeMessageFormatting.listTimestamp(hit.date))
                            .font(.caption).foregroundStyle(PsycheColors.textTertiary)
                    }
                    HomeHighlightedText(text: hit.snippet, query: query, font: .subheadline,
                                        baseColor: PsycheColors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityIdentifier("home.history." + hit.id)
    }
}
