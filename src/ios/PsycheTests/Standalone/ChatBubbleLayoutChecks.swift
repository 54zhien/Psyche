// Compile together with Views/DesignSystem/PsycheChatBubble.swift.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum ChatBubbleLayoutChecks {
    static func main() {
        precondition(UserMessageBubbleMetrics.tileSide(count: 1, isMedia: true) == 144)
        precondition(UserMessageBubbleMetrics.tileSide(count: 1, isMedia: false) == 64)
        precondition(UserMessageBubbleMetrics.tileSide(count: 2, isMedia: true) == 64)
        let size = CGSize(width: 132, height: 77)
        let single = BubbleNeighbors()
        let first = BubbleNeighbors(below: true)
        let middle = BubbleNeighbors(above: true, below: true)
        let last = BubbleNeighbors(above: true)
        precondition(single.radii(in: size, side: .incoming) == (20, 20, 20, 20))
        precondition(first.radii(in: size, side: .incoming) == (20, 20, 20, 6))
        precondition(middle.radii(in: size, side: .incoming) == (6, 20, 20, 6))
        precondition(last.radii(in: size, side: .incoming) == (6, 20, 20, 20))
        precondition(first.radii(in: size, side: .outgoing) == (20, 20, 6, 20))
        precondition(middle.radii(in: size, side: .outgoing) == (20, 6, 6, 20))
        precondition(last.radii(in: size, side: .outgoing) == (20, 6, 20, 20))
        precondition(single.radii(in: CGSize(width: 23, height: 40), side: .incoming).topLeft == 11.5)
        precondition(!first.showsAvatar && !middle.showsAvatar && last.showsAvatar && single.showsAvatar)

        let incoming: [Int: BubbleSide] = [1: .incoming, 2: .incoming, 3: .incoming, 4: .outgoing, 5: .outgoing]
        let pair = BubbleGroups(items: [1, 2]) { incoming[$0] }
        precondition(pair.neighbors == [1: first, 2: last])
        let triple = BubbleGroups(items: [1, 2, 3]) { incoming[$0] }
        precondition(triple.neighbors == [1: first, 2: middle, 3: last])
        precondition(Set(triple.changes(from: pair.neighbors)) == [2, 3])
        precondition(Set(pair.changes(from: triple.neighbors)) == [2, 3])
        let transcript = BubbleGroups(items: [1, 2, 3, 4, 5]) { incoming[$0] }
        precondition(transcript.joinedAfter == [0, 1, 3])
        precondition(transcript.neighbors[4] == first && transcript.neighbors[5] == last)
        precondition(transcript.changes(from: transcript.neighbors).isEmpty)

        // Tools, attachments and system notes have no sender in the grouping.
        let separated = BubbleGroups(items: [1, 0, 2]) { incoming[$0] }
        precondition(separated.joinedAfter.isEmpty && separated.neighbors.isEmpty)
        precondition(Set(separated.changes(from: pair.neighbors)) == [1, 2])
        let room: [String?] = ["A", "A", "B", "A", nil, "A", "A"]
        let members = BubbleGroups(items: Array(room.indices)) { room[$0] }
        precondition(members.joinedAfter == [0, 5])

        // The same proposal drives UIKit pre-measurement and live wrapping.
        for width: CGFloat in [320, 390, 430, 834, 1366] {
            let column = min(width, 900)
            let available = BotBubbleMetrics.textWidth(width, limit: 900)
            precondition(available == column - 2 * 16 - 42 - 8 - 24 - 2 * 14)
            precondition(BotBubbleMetrics.fittedWidth(available - 16, available: available) == available)
            precondition(BotBubbleMetrics.fittedWidth(47, available: available) == 47)
            precondition(BotBubbleMetrics.textWidth(column) == available)
            let user = UserMessageBubbleMetrics.textWidth(column, queued: false)
            let queued = UserMessageBubbleMetrics.textWidth(column, queued: true)
            precondition(user - queued == UserMessageBubbleMetrics.withdrawSize + UserMessageBubbleMetrics.withdrawSpacing)
        }
        precondition(BotBubbleMetrics.rowHeight(markdownHeight: 25) == 42)
        precondition(BotBubbleMetrics.rowHeight(markdownHeight: 93) == 103)
        print("Chat bubble layout and grouping checks passed.")
    }
}
