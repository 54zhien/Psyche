import SwiftUI
import UIKit

struct BubbleNeighbors: Equatable {
    var above = false
    var below = false

    func shape(outgoing: Bool) -> ChatBubbleShape { ChatBubbleShape() }
}

/// A single line has semicircular ends. Extra lines extend the straight
/// sides instead of scaling the entire corner with the message height.
struct ChatBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.height <= 48 ? rect.height * 0.5 : 17
        return Path(roundedRect: rect, cornerRadius: min(rect.width/2, radius), style: .circular)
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
    static let horizontal: CGFloat = 14
    static let vertical: CGFloat = 9
    // SelectableMarkdownView already contributes four points per edge.
    static let outerVertical = vertical - 4
    static let rowMargin: CGFloat = 12
    static func textWidth(_ row: CGFloat, limit: CGFloat = 0) -> CGFloat {
        let bubble = row - 2 * rowMargin
        return max(1, (limit > 0 ? min(bubble, limit) : bubble) - 2 * horizontal)
    }
}
