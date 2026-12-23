import SwiftUI
import UIKit

struct BubbleNeighbors: Equatable {
    var above = false
    var below = false

    func shape(outgoing: Bool) -> UnevenRoundedRectangle {
        let upper: CGFloat = above ? 4 : 20
        let lower: CGFloat = below ? 4 : 20
        return UnevenRoundedRectangle(
            topLeadingRadius: outgoing ? 20 : upper, bottomLeadingRadius: outgoing ? 20 : lower,
            bottomTrailingRadius: outgoing ? lower : 20, topTrailingRadius: outgoing ? upper : 20,
            style: .continuous
        )
    }
}

struct UserBubbleSurface: ViewModifier {
    var neighbors = BubbleNeighbors()
    private static let fill = Color(uiColor: PsycheUIColors.dynamic(light: 0x000000, dark: 0x3A3A3C))

    func body(content: Content) -> some View {
        content.background(neighbors.shape(outgoing: true).fill(Self.fill))
    }
}

enum BotBubbleMetrics {
    static let horizontal: CGFloat = 18
    static let vertical: CGFloat = 14
    // SelectableMarkdownView already contributes four points per edge.
    static let outerVertical = vertical - 4
    static let rowMargin: CGFloat = 12
    static func textWidth(_ row: CGFloat, limit: CGFloat = 0) -> CGFloat {
        let bubble = row - 2 * rowMargin
        return max(1, (limit > 0 ? min(bubble, limit) : bubble) - 2 * horizontal)
    }
}
