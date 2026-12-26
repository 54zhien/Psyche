import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum BubbleSide {
    case incoming, outgoing
}

struct BubbleNeighbors: Equatable {
    var above = false
    var below = false
    var separatorDate: Date?
    var startsDay = false
    var botTime: Date?

    var showsAvatar: Bool { !below }

    func topSpacing(regular: CGFloat) -> CGFloat {
        if separatorDate != nil { return 0 }
        return above ? BotBubbleMetrics.joinedSpacing : regular
    }

    /// The corners touching the next message are on the sender's side.
    func radii(in size: CGSize, side: BubbleSide) -> (topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
        let outer = max(0, min(size.width / 2, size.height / 2, 20))
        let joined = min(outer, 6)
        let top = above ? joined : outer
        let bottom = below ? joined : outer
        return side == .incoming ? (top, outer, outer, bottom) : (outer, top, bottom, outer)
    }
}

/// The same time boundary controls the divider, corners, avatar and sender
/// heading. Untimed rows (e.g. usage footers) never restart the clock.
struct BubbleGroups<Item: Hashable> {
    private(set) var neighbors: [Item: BubbleNeighbors] = [:]
    private(set) var joinedAfter: Set<Int> = []

    init<Sender: Equatable>(
        items: [Item],
        time: (Item) -> (date: Date, isBot: Bool)? = { _ in nil },
        sender: (Item) -> Sender?
    ) {
        let calendar = Calendar.current
        var previousDate: Date?
        var previous: Sender?
        for (index, item) in items.enumerated() {
            let current = sender(item)
            let stamp = time(item)
            var row = BubbleNeighbors()
            if let date = stamp?.date {
                if let previousDate, calendar.isDate(date, inSameDayAs: previousDate) {
                    if abs(date.timeIntervalSince(previousDate)) > 5 * 60 { row.separatorDate = date }
                } else {
                    row.separatorDate = date
                    row.startsDay = true
                }
                previousDate = date
            }
            if let current, current == previous, row.separatorDate == nil {
                neighbors[items[index - 1], default: BubbleNeighbors()].below = true
                row.above = true
                joinedAfter.insert(index - 1)
            } else if let stamp, stamp.isBot {
                row.botTime = stamp.date
            }
            if row != BubbleNeighbors() { neighbors[item] = row }
            previous = current
        }
    }

    func changes(from old: [Item: BubbleNeighbors]) -> [Item] {
        var changed = neighbors.compactMap { item, group in old[item] != group ? item : nil }
        for item in old.keys where neighbors[item] == nil { changed.append(item) }
        return changed
    }
}

enum BotBubbleMetrics {
    static let horizontal: CGFloat = 14
    static let vertical: CGFloat = 9
    // SelectableMarkdownView already contributes four points per edge.
    static let outerVertical = vertical - 4
    static let rowMargin: CGFloat = 16
    static let avatarSize: CGFloat = 42
    static let avatarColumn = avatarSize + 8
    static let trailing: CGFloat = 24
    static let joinedSpacing: CGFloat = 2
    static let shortTextLimit = 200

    static func textWidth(_ row: CGFloat, limit: CGFloat = 0) -> CGFloat {
        let column = limit > 0 ? min(row, limit) : row
        return max(1, column - 2 * rowMargin - avatarColumn - trailing - 2 * horizontal)
    }

    /// Match full lines even if a trailing CJK glyph or word wrapped early.
    /// Short labels still fit their contents. Never narrow a measured paragraph.
    static func fittedWidth(_ measured: CGFloat, available: CGFloat) -> CGFloat {
        guard available.isFinite, available > 0 else { return measured }
        return measured >= available * 0.9 ? available : min(measured, available)
    }

    static func rowHeight(markdownHeight: CGFloat) -> CGFloat {
        max(avatarSize, markdownHeight + 2 * outerVertical)
    }
}

enum UserMessageBubbleMetrics {
    static let horizontalPadding = BotBubbleMetrics.horizontal
    static let verticalPadding = BotBubbleMetrics.vertical
    static let leading: CGFloat = 60
    static let withdrawSize: CGFloat = 24
    static let withdrawSpacing: CGFloat = 6

    /// A single photo or video grows from the 64pt draft chip. Document and
    /// multi-file messages keep the compact grid.
    static func tileSide(count: Int, isMedia: Bool) -> CGFloat {
        count == 1 && isMedia ? 144 : 64
    }

    static func contentWidth(_ row: CGFloat) -> CGFloat {
        max(1, row - 2 * BotBubbleMetrics.rowMargin - leading)
    }

    static func textWidth(_ row: CGFloat, queued: Bool) -> CGFloat {
        let button = queued ? withdrawSize + withdrawSpacing : 0
        return max(1, contentWidth(row) - 2 * horizontalPadding - button)
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
import Combine
import SwiftUI
import UIKit

extension BubbleNeighbors {
    // Also used by the collection view's exact first-display height seeds.
    static let separatorHeight: CGFloat = 36
    static let botHeadingHeight: CGFloat = 24

    var headingHeight: CGFloat {
        (separatorDate == nil ? 0 : Self.separatorHeight) + (botTime == nil ? 0 : Self.botHeadingHeight)
    }
}

private enum ChatClock {
    static func time(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// A calendar day, not a rolling interval of 24 hours. Returning nil for
    /// today keeps the clock alone in both lists and transcripts.
    static func day(_ date: Date, now: Date) -> String? {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day
        if days == 0 { return nil }
        if days == 1 { return AppLocalized("Yesterday") }
        let language = UserDefaults.standard.string(forKey: "appLanguage") ?? ""
        let locale = language.isEmpty ? Locale.current : Locale(identifier: language)
        let style = Date.FormatStyle(locale: locale, calendar: calendar)
        if let days, (2..<7).contains(days) {
            return date.formatted(style.weekday(.wide))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(style.month(.abbreviated).day())
        }
        return date.formatted(style.year().month(.abbreviated).day())
    }
}

struct ConversationTimestamp: View {
    enum Placement {
        case list
        case divider(startsDay: Bool)
        case heading
    }

    let date: Date
    var placement: Placement = .list
    @State private var now = Date()

    private var label: String {
        switch placement {
        case .list:
            return ChatClock.day(date, now: now) ?? ChatClock.time(date)
        case .divider(startsDay: true):
            if let day = ChatClock.day(date, now: now) {
                return day + " " + ChatClock.time(date)
            }
            return ChatClock.time(date)
        case .divider(startsDay: false), .heading:
            return ChatClock.time(date)
        }
    }

    var body: some View {
        Text(verbatim: label)
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityLabel(Text(date.formatted(date: .long, time: .shortened)))
            .onAppear {
                if !Calendar.current.isDateInToday(now) { now = Date() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
                .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification))) { _ in
                now = Date()
            }
    }
}

struct ChatTimeDivider: ViewModifier {
    let neighbors: BubbleNeighbors

    @ViewBuilder
    func body(content: Content) -> some View {
        if let date = neighbors.separatorDate {
            VStack(spacing: 0) {
                ConversationTimestamp(date: date, placement: .divider(startsDay: neighbors.startsDay))
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .frame(height: BubbleNeighbors.separatorHeight)
                content
            }
        } else {
            content
        }
    }
}

struct BotMessageHeading: View {
    let name: String
    let neighbors: BubbleNeighbors

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.xsPlus) {
            Text(verbatim: name)
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textPrimary)
            // A separator immediately above the heading already shows this time.
            if let time = neighbors.botTime, neighbors.separatorDate == nil {
                ConversationTimestamp(date: time, placement: .heading)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.leading, BotBubbleMetrics.horizontal)
        .frame(height: BubbleNeighbors.botHeadingHeight, alignment: .topLeading)
    }
}

struct ChatBubbleShape: Shape {
    var side: BubbleSide = .incoming
    var neighbors = BubbleNeighbors()

    func path(in rect: CGRect) -> Path {
        let corners = neighbors.radii(in: rect.size, side: side)
        let tl = CGPoint(x: rect.minX, y: rect.minY)
        let tr = CGPoint(x: rect.maxX, y: rect.minY)
        let br = CGPoint(x: rect.maxX, y: rect.maxY)
        let bl = CGPoint(x: rect.minX, y: rect.maxY)
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addArc(tangent1End: tr, tangent2End: br, radius: corners.topRight)
        path.addArc(tangent1End: br, tangent2End: bl, radius: corners.bottomRight)
        path.addArc(tangent1End: bl, tangent2End: tl, radius: corners.bottomLeft)
        path.addArc(tangent1End: tl, tangent2End: tr, radius: corners.topLeft)
        path.closeSubpath()
        return path
    }
}

/// Text reports the width of the longest *rendered* line, which may be
/// narrower than the column even for wrapped messages. Normalize only the
/// outside background boundary. The child keeps the original wrap proposal.
struct BubbleTextLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = BotBubbleMetrics.fittedWidth(size.width, available: proposal.width ?? size.width)
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: proposal.width ?? bounds.width, height: nil))
    }
}

struct UserBubbleSurface: ViewModifier {
    var neighbors = BubbleNeighbors()
    private static let fill = Color(uiColor: PsycheUIColors.dynamic(light: 0x000000, dark: 0x3A3A3C))

    func body(content: Content) -> some View {
        content.background(ChatBubbleShape(side: .outgoing, neighbors: neighbors).fill(Self.fill))
    }
}

/// Every incoming message reserves the same column. The avatar is an overlay
/// so an append, delete or reuse cannot change the proposal sent to the text.
struct BotBubbleColumn<Avatar: View>: ViewModifier {
    let neighbors: BubbleNeighbors
    @ViewBuilder var avatar: () -> Avatar

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity,
                   minHeight: BotBubbleMetrics.avatarSize, alignment: .bottomLeading)
            .padding(.leading, BotBubbleMetrics.avatarColumn)
            .padding(.trailing, BotBubbleMetrics.trailing)
            .overlay(alignment: .bottomLeading) {
                if neighbors.showsAvatar { avatar() }
            }
    }
}
#endif
