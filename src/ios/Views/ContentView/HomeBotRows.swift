//
//  HomeBotRows.swift
//  Psyche - flat Home list rows (Bots + multi-Bot rooms), long-press context
//  menus, and the shared empty-state card.
//

import SwiftUI

// MARK: - Flat Row Shell

/// Shared large-row layout for Bots and rooms: 88pt avatar, title + timestamp
/// on the first line, preview below. No card chrome, dividers, or badges.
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
            HStack(alignment: .center, spacing: 14) {
                avatar()

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        HomeHighlightedText(
                            text: title,
                            query: highlightQuery,
                            font: .system(size: fontSettings.scaledApp(17), weight: .semibold),
                            baseColor: PsycheColors.textPrimary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                        Spacer(minLength: 0)

                        Text(verbatim: HomeMessageFormatting.relativeDateImpl(timestamp))
                            .font(.system(size: fontSettings.scaledApp(12.5)))
                            .foregroundStyle(PsycheColors.textTertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    HomeHighlightedText(
                        text: subtitle,
                        query: highlightQuery,
                        font: .system(size: fontSettings.scaledApp(14)),
                        baseColor: PsycheColors.textSecondary
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu { menu() }
    }
}

private struct HomeHighlightedText: View {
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
    }

    private var avatar: some View {
        BloubAvatar(
            name: bot.name,
            size: HomeDockMetrics.botRowHeight, botID: bot.id,
            ringColor: PsycheColors.bgCanvas,
            ringWidth: HomeDockMetrics.avatarRingWidth(for: HomeDockMetrics.botRowHeight),
            activity: status.portraitActivity, live: status == .working || status == .needsReply
        )
            .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
            .frame(width: HomeDockMetrics.botRowHeight, height: HomeDockMetrics.botRowHeight)
            .overlay(alignment: .bottomTrailing) {
                if status == .working || status == .scheduled {
                    HomeBotRunningDot()
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Room Row

struct HomeRoomListRow: View {
    let room: BotRoom
    let motion: Namespace.ID
    let memberBots: [BotProfile]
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
                    size: HomeDockMetrics.botRowHeight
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
