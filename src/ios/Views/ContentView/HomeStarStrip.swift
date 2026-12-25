import SwiftUI
import UIKit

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
            HomeBotPortrait(bot: bot, status: statusForBot(bot), size: HomeDockMetrics.starAvatarSize)
                .modifier(HomeStarBadgeModifier())
                .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
        }
        .accessibilityIdentifier("home.star." + bot.id)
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
                statusForBot: statusForBot,
                size: HomeDockMetrics.starAvatarSize
            )
            .matchedGeometryEffect(id: HomeChatItem.room(room).id, in: motion)
            .modifier(HomeStarBadgeModifier())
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
            VStack(spacing: 4) {
                avatar()
                Text(verbatim: title)
                    .font(.system(size: fontSettings.scaledApp(14), weight: .medium))
                    .foregroundStyle(PsycheColors.textSecondary)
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

/// Include the editable appearance in SwiftUI's inputs so an unchanged ID
/// still invalidates both the cached still image and the live portrait.
private struct HomeMotionAvatar: View {
    let bot: BotProfile
    let status: HomeFilterKind
    let size: CGFloat
    let roomID: String?
    @ObservedObject var work: BotWorkMotion
    var cutoutWidth: CGFloat = 0
    @ObservedObject private var rooms = BotRoomOrchestrator.shared

    private var activity: BloubActivity {
        if status == .needsReply { return .notify }
        if let room = rooms.portraitMotion(botID: bot.id, roomID: roomID) { return room }
        if work.phase != .idle && work.phase != .egg { return work.phase }
        return status.portraitActivity
    }

    var body: some View {
        let phase = activity
        BloubAvatar(name: bot.name, size: size, botID: bot.id,
                    ringColor: cutoutWidth > 0 ? .black : nil, ringWidth: cutoutWidth,
                    activity: phase, live: roomID == nil || phase != .idle,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
    }
}

struct HomeBotPortrait: View {
    let bot: BotProfile
    let status: HomeFilterKind
    let size: CGFloat
    @ObservedObject private var badges = SessionBadgeStore.shared

    private var unread: Bool {
        bot.activeSessionId.map { badges.hasUnread(for: $0) } ?? false
    }

    var body: some View {
        HomeMotionAvatar(bot: bot, status: status, size: size, roomID: nil, work: BotWorkMotion.home(for: bot))
            .overlay(alignment: .topLeading) {
                if unread {
                    Circle().fill(.white)
                        .frame(width: size * 0.17 + 5, height: size * 0.17 + 5)
                        .offset(x: size * 0.04, y: size * 0.04)
                        .blendMode(.destinationOut)
                }
            }
            .overlay(alignment: .topTrailing) {
                if status == .scheduled {
                    Circle().fill(.white)
                        .frame(width: 12, height: 12)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .overlay(alignment: .topLeading) {
                if unread {
                    Circle().fill(Color.blue)
                        .frame(width: size * 0.17, height: size * 0.17)
                        .padding(2.5)
                        .offset(x: size * 0.04, y: size * 0.04)
                        .accessibilityLabel(Text("Unread"))
                }
            }
            .overlay(alignment: .topTrailing) {
                if status == .scheduled { HomeBotRunningDot() }
            }
    }
}

/// The cutout exposes the real backdrop around the badge.
private struct HomeStarBadgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(.white)
                    .frame(width: 29, height: 29)
                    .offset(x: -2, y: -2)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .overlay(alignment: .bottomTrailing) { HomeStarBadge() }
    }
}

private struct HomeStarBadge: View {
    var body: some View {
        PsycheIconView(.starFilled, size: 12)
            .foregroundStyle(Color.white)
            .frame(width: 21, height: 21)
            .background(Color.orange, in: Circle())
            .padding(4)
            .offset(x: -2, y: -2)
            .accessibilityHidden(true)
    }
}

struct HomeRoomAvatarView: View {
    let room: BotRoom
    let members: [BotProfile]
    let statusForBot: (BotProfile) -> HomeFilterKind
    let size: CGFloat

    private var shown: [BotProfile] { Array(members.prefix(3)) }

    var body: some View {
        let count = members.count
        let side = size * (count == 1 ? 1 : count == 2 ? 0.66 : 0.55)
        ZStack {
            if count == 0 {
                if room.icon.isEmpty {
                    PsycheIconView(.group, size: size * 0.55)
                } else {
                    Text(verbatim: room.icon).font(.system(size: size * 0.48))
                }
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, bot in
                let status = statusForBot(bot)
                let work = BotWorkMotion.home(for: bot)
                let position = offset(i, count: count)
                // Stroke the same pose in points. Only its alpha cuts into the
                // preceding portraits, so the live backdrop shows through.
                if i > 0 {
                    HomeMotionAvatar(bot: bot, status: status, size: side, roomID: room.id, work: work,
                                     cutoutWidth: HomeDockMetrics.avatarRingWidth(for: side))
                        .offset(position)
                        .blendMode(.destinationOut)
                }
                HomeMotionAvatar(bot: bot, status: status, size: side, roomID: room.id, work: work)
                    .offset(position)
            }
            if count > 3 {
                overflow(count: count, side: side, knockout: true).blendMode(.destinationOut)
                overflow(count: count, side: side, knockout: false)
            }
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .accessibilityHidden(true)
    }

    private func overflow(count: Int, side: CGFloat, knockout: Bool) -> some View {
        HomeRoomOverflowLabel(count: count - 3, fontSize: size * 0.27, knockout: knockout)
            .frame(width: side, height: side)
            .offset(offset(3, count: count))
            .offset(y: size >= HomeDockMetrics.starAvatarSize ? -size * 0.10 : 0)
    }

    private func offset(_ i: Int, count: Int) -> CGSize {
        let d = size * 0.20
        switch count {
        case 1: return .zero
        case 2: return CGSize(width: i == 0 ? -d : d, height: i == 0 ? -d : d)
        case 3 where i == 2: return CGSize(width: 0, height: d)
        default: return CGSize(width: i.isMultiple(of: 2) ? -d : d, height: i < 2 ? -d : d)
        }
    }
}

/// The knockout is wider than the glyphs, leaving a clear gap in the portraits.
private struct HomeRoomOverflowLabel: View {
    let count: Int
    let fontSize: CGFloat
    let knockout: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let fill = PsycheUIColors.textSecondary.resolvedColor(with: traits)
        Canvas { context, bounds in
            let text = "+\(count)" as NSString
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            let size = text.size(withAttributes: [.font: font])
            // NSAttributedString expresses stroke width as a percentage of the font size.
            let stroke: CGFloat = 26
            let scale = min(1, bounds.width / (size.width + fontSize * stroke / 100))
            let origin = CGPoint(x: -size.width / 2, y: -size.height / 2)
            context.withCGContext { cg in
                cg.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                cg.scaleBy(x: scale, y: scale)
                cg.setLineJoin(.round)
                UIGraphicsPushContext(cg)
                defer { UIGraphicsPopContext() }
                if knockout {
                    text.draw(at: origin, withAttributes: [.font: font, .strokeColor: UIColor.white,
                                                            .strokeWidth: -stroke, .foregroundColor: UIColor.white])
                } else {
                    text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: fill])
                }
            }
        }
    }
}
