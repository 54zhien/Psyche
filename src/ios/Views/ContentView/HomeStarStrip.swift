//
//  HomeStarStrip.swift
//  Psyche - Home top star area (Main Bot + starred group chats)
//

import SwiftUI

/// Top-of-home star strip. The Main Bot is centered when it is the only
/// starred item; starred group chats sit to its right in a horizontal scroll.
struct HomeStarStrip: View {
    let mainBot: BotProfile?
    let starredRooms: [BotRoom]
    let memberBots: (BotRoom) -> [BotProfile]
    let isBotRunning: (BotProfile) -> Bool
    let sideThreadCount: (BotProfile) -> Int
    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onToggleRoomPin: (BotRoom) -> Void

    var body: some View {
        if mainBot == nil && starredRooms.isEmpty {
            EmptyView()
        } else if starredRooms.isEmpty, let mainBot {
            mainTile(mainBot)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: HomeDockMetrics.starTileSpacing) {
                    if let mainBot {
                        mainTile(mainBot)
                    }
                    ForEach(starredRooms, id: \.id) { room in
                        roomTile(room)
                    }
                }
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            }
            .padding(.vertical, 4)
        }
    }

    private func mainTile(_ bot: BotProfile) -> some View {
        HomeStarTile(
            title: bot.name,
            action: { onOpenBot(bot) }
        ) {
            HomeStarMainAvatar(
                bot: bot,
                isRunning: isBotRunning(bot),
                size: HomeDockMetrics.starAvatarSize
            )
        }
        .contextMenu {
            HomeBotContextMenu(
                bot: bot,
                sideThreadCount: sideThreadCount(bot),
                onEdit: { onEditBot(bot) }
            )
        }
    }

    private func roomTile(_ room: BotRoom) -> some View {
        HomeStarTile(
            title: room.name,
            action: { onOpenRoom(room.id) }
        ) {
            HomeRoomAvatarView(
                room: room,
                members: memberBots(room),
                size: HomeDockMetrics.starAvatarSize
            )
        }
        .contextMenu {
            HomeRoomContextMenu(
                room: room,
                onTogglePin: { onToggleRoomPin(room) },
                onSettings: { onRoomSettings(room) },
                onDelete: { onDeleteRoom(room) }
            )
        }
    }
}

// MARK: - Star Tile

private struct HomeStarTile<Avatar: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let avatar: () -> Avatar

    @ObservedObject private var fontSettings = FontSettings.shared

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                avatar()
                Text(verbatim: title)
                    .font(.system(size: fontSettings.scaledApp(13), weight: .semibold))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: HomeDockMetrics.starTileWidth)
            }
            .frame(width: HomeDockMetrics.starTileWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

// MARK: - Main Bot Avatar

private struct HomeStarMainAvatar: View {
    let bot: BotProfile
    let isRunning: Bool
    let size: CGFloat

    var body: some View {
        SoulIconView(icon: bot.displayIcon, size: size, botId: bot.id)
            .frame(width: size, height: size)
            .background(Circle().fill(PsycheColors.bgElevatedPrimary))
            .clipShape(Circle())
            .overlay(alignment: .bottomTrailing) {
                HomeStarBadge()
            }
            .overlay(alignment: .topTrailing) {
                if isRunning {
                    HomeBotRunningDot()
                        .offset(x: -8, y: 8)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct HomeStarBadge: View {
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Circle()
                .fill(PsycheColors.bgElevatedPrimary)
            Circle()
                .strokeBorder(PsycheColors.borderDefault, lineWidth: 1)
                .allowsHitTesting(false)
            PsycheIconView(.starFilled, size: size * 0.55)
                .foregroundStyle(PsycheColors.iconPrimary)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Composite Room Avatar

/// Composite avatar for a multi-Bot room: up to three member avatars fanned
/// horizontally with a `+N` overflow badge, falling back to the room icon when
/// no member profile can be resolved. Scales from 72pt list rows to 84pt stars.
struct HomeRoomAvatarView: View {
    let room: BotRoom
    let members: [BotProfile]
    let size: CGFloat

    private var shownMembers: [BotProfile] { Array(members.prefix(3)) }
    private var overflowCount: Int { max(0, members.count - shownMembers.count) }

    var body: some View {
        Group {
            if shownMembers.isEmpty {
                fallbackAvatar
            } else {
                memberCluster
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var fallbackAvatar: some View {
        SoulIconView(icon: room.icon.isEmpty ? "💬" : room.icon, size: size * 0.48)
            .frame(width: size, height: size)
            .background(Circle().fill(PsycheColors.bgListIcon))
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.borderListIcon, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    private var memberCluster: some View {
        let count = shownMembers.count
        let avatarSize = size * 0.62
        let step = count > 1 ? (size - avatarSize) / CGFloat(count - 1) : 0
        let clusterWidth = avatarSize + step * CGFloat(max(0, count - 1))
        return ZStack(alignment: .leading) {
            ForEach(Array(shownMembers.enumerated()), id: \.element.id) { index, bot in
                memberAvatar(bot, avatarSize: avatarSize)
                    .offset(x: CGFloat(index) * step, y: verticalOffset(index: index, count: count))
            }
        }
        .frame(width: clusterWidth, height: avatarSize, alignment: .topLeading)
        .frame(width: size, height: size, alignment: .center)
        .overlay(alignment: .bottomTrailing) {
            if overflowCount > 0 {
                overflowBadge
            }
        }
    }

    private func verticalOffset(index: Int, count: Int) -> CGFloat {
        guard count == 3 else { return 0 }
        return index == 1 ? -size * 0.10 : size * 0.05
    }

    private func memberAvatar(_ bot: BotProfile, avatarSize: CGFloat) -> some View {
        SoulIconView(icon: bot.displayIcon, size: avatarSize * 0.78, botId: bot.id)
            .frame(width: avatarSize, height: avatarSize)
            .background(Circle().fill(PsycheColors.bgElevatedPrimary))
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.bgCanvas, lineWidth: max(1.5, size * 0.022))
                    .allowsHitTesting(false)
            }
    }

    private var overflowBadge: some View {
        Text(verbatim: "+\(overflowCount)")
            .font(.system(size: max(9, size * 0.125), weight: .semibold))
            .foregroundStyle(PsycheColors.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, max(4, size * 0.07))
            .frame(minWidth: size * 0.27, minHeight: size * 0.27)
            .background(Capsule().fill(PsycheColors.bgElevatedPrimary))
            .overlay {
                Capsule()
                    .strokeBorder(PsycheColors.borderDefault, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}
