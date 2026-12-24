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

    var showsAvatar: Bool { !below }

    /// The corners touching the next message are on the sender's side.
    func radii(in size: CGSize, side: BubbleSide) -> (topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
        let outer = max(0, min(size.width / 2, size.height / 2, 20))
        let joined = min(outer, 6)
        let top = above ? joined : outer
        let bottom = below ? joined : outer
        return side == .incoming ? (top, outer, outer, bottom) : (outer, top, bottom, outer)
    }
}

/// Both message IDs and individual Markdown blocks are stable diffable items.
/// Keep the grouping independent of height. A new tail only changes the shape
/// and avatar of the old tail, never its text column or its scroll position.
struct BubbleGroups<Item: Hashable> {
    private(set) var neighbors: [Item: BubbleNeighbors] = [:]
    private(set) var joinedAfter: Set<Int> = []

    init<Sender: Equatable>(items: [Item], sender: (Item) -> Sender?) {
        var previous: Sender?
        for (index, item) in items.enumerated() {
            let current = sender(item)
            if let current, current == previous {
                neighbors[items[index - 1], default: BubbleNeighbors()].below = true
                neighbors[item, default: BubbleNeighbors()].above = true
                joinedAfter.insert(index - 1)
            }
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
import SwiftUI
import UIKit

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
