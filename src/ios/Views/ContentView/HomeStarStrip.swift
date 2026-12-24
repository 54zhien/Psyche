import SwiftUI

struct HomeStarStrip: View {
    let items: [HomeChatItem]
    let motion: Namespace.ID
    let memberBots: (BotRoom) -> [BotProfile]
    let statusForBot: (BotProfile) -> HomeFilterKind
    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onToggleBotPin: (BotProfile) -> Void
    let onDeleteBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onToggleRoomPin: (BotRoom) -> Void
    @State private var page = 0
    @ScaledMetric(relativeTo: .footnote) private var labelHeight: CGFloat = 22

    var body: some View {
        GeometryReader { proxy in
            let gap = HomeDockMetrics.starTileSpacing
            let capacity = max(1, Int((proxy.size.width - 20 + gap) / (HomeDockMetrics.starTileWidth + gap)))
            let count = (items.count + capacity - 1) / capacity
            let ids = items.map(\.id)
            Group {
                if count <= 1 {
                    tiles(items[...])
                } else {
                    VStack(spacing: 4) {
                        TabView(selection: $page) {
                            ForEach(0..<count, id: \.self) { index in
                                tiles(items.dropFirst(index * capacity).prefix(capacity)).tag(index)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        HStack(spacing: 5) {
                            ForEach(0..<count, id: \.self) { index in
                                Circle()
                                    .fill(index == page ? PsycheColors.textPrimary : PsycheColors.borderDefault)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
            .onChange(of: count) { total in page = min(page, max(0, total - 1)) }
            .onChange(of: ids) { [previous = ids] current in
                let existing = Set(previous)
                if let added = current.firstIndex(where: { !existing.contains($0) }) {
                    page = added / capacity
                } else {
                    page = min(page, max(0, count - 1))
                }
            }
        }
        .frame(height: HomeDockMetrics.starAvatarSize + labelHeight + 24)
    }

    private func tiles(_ items: ArraySlice<HomeChatItem>) -> some View {
        HStack(alignment: .top, spacing: HomeDockMetrics.starTileSpacing) {
            ForEach(items) { item in
                switch item {
                case .bot(let bot): botTile(bot)
                case .room(let room): roomTile(room)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func botTile(_ bot: BotProfile) -> some View {
        let main = bot.isMain || bot.id == BotProfile.defaultMainId
        return HomeStarTile(title: bot.name, action: { onOpenBot(bot) }) {
            HomeStarBotAvatar(bot: bot, status: statusForBot(bot), size: HomeDockMetrics.starAvatarSize)
                .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
        }
        .contextMenu {
            HomeBotContextMenu(
                bot: bot,
                onEdit: { onEditBot(bot) },
                onTogglePin: main ? nil : { onToggleBotPin(bot) },
                onDelete: main ? nil : { onDeleteBot(bot) }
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
            .matchedGeometryEffect(id: HomeChatItem.room(room).id, in: motion)
            .overlay(alignment: .bottomLeading) {
                HomeStarBadge().offset(x: 9, y: -6)
            }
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

// MARK: - Starred Bot Avatar

private struct HomeStarBotAvatar: View {
    let bot: BotProfile
    let status: HomeFilterKind
    let size: CGFloat

    var body: some View {
        BloubAvatar(
            name: bot.name,
            size: size, botID: bot.id,
            ringColor: PsycheColors.bgCanvas,
            ringWidth: HomeDockMetrics.avatarRingWidth(for: size),
            activity: status.portraitActivity, live: status == .working || status == .needsReply
        )
            .overlay(alignment: .bottomTrailing) {
                HomeStarBadge().offset(x: -10, y: -9)
            }
            .overlay(alignment: .topTrailing) {
                if status == .working || status == .scheduled {
                    HomeBotRunningDot()
                        .offset(x: -8, y: 8)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct HomeStarBadge: View {
    var body: some View {
        PsycheIconView(.starFilled, size: 22)
            .foregroundStyle(.yellow)
            .background {
                PsycheKeylineIconView(assetName: "keyline_star_border", size: 31)
                    .foregroundStyle(PsycheColors.bgCanvas)
            }
            .frame(width: 31, height: 31)
            .accessibilityHidden(true)
    }
}

// MARK: - Composite Room Avatar

/// Composite avatar for a multi-Bot room: up to three member avatars stacked
/// left-to-right with an app-background ring so each overlaps the previous
/// one (later members on top), plus a `+N` overflow badge, falling back to the
/// room icon when no member profile can be resolved. Scales from 88pt list
/// rows to 104pt stars.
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
        Group {
            if room.icon.isEmpty {
                PsycheIconView(.group, size: size * 0.48)
            } else {
                Text(verbatim: room.icon).font(.system(size: size * 0.48))
            }
        }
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
        let avatarSize = size * 0.68
        let step = count > 1 ? (size - avatarSize) / CGFloat(count - 1) : 0
        let clusterWidth = avatarSize + step * CGFloat(max(0, count - 1))
        return ZStack(alignment: .leading) {
            ForEach(Array(shownMembers.enumerated()), id: \.element.id) { index, bot in
                memberAvatar(bot, avatarSize: avatarSize)
                    .offset(x: CGFloat(index) * step, y: verticalOffset(index: index, count: count))
                    .zIndex(Double(index))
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
        BloubAvatar(
            name: bot.name,
            size: avatarSize, botID: bot.id,
            ringColor: PsycheColors.bgCanvas,
            ringWidth: HomeDockMetrics.avatarRingWidth(for: avatarSize),
            activity: .idle, live: false
        )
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
