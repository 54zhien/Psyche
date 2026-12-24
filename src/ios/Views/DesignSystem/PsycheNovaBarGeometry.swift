import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The same layout drives the visible slots, hit testing and the landing frame.
struct PsycheNovaBarGeometry: Equatable, Sendable {
    enum Drop: Equatable {
        case outside
        case full
        case insertion(Int, CGRect)
        case replacement(Int, CGRect)
    }

    static let spacing: CGFloat = 4
    private static let maximumSlotWidth: CGFloat = 80

    let bounds: CGRect
    let rightToLeft: Bool

    func slotWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        let available = bounds.width - Self.spacing * CGFloat(count - 1)
        return min(Self.maximumSlotWidth, max(0, available / CGFloat(count)))
    }

    func row(count: Int) -> CGRect {
        guard count > 0, !bounds.isEmpty else { return .zero }
        let width = slotWidth(count: count) * CGFloat(count) + Self.spacing * CGFloat(count - 1)
        return CGRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: bounds.height)
    }

    func slot(at index: Int, count: Int) -> CGRect {
        let row = row(count: count)
        guard !row.isEmpty, (0..<count).contains(index) else { return .zero }
        let physicalIndex = rightToLeft ? count - 1 - index : index
        let width = slotWidth(count: count)
        return CGRect(x: row.minX + CGFloat(physicalIndex) * (width + Self.spacing),
                      y: row.minY, width: width, height: row.height)
    }

    func nearestSlot(to x: CGFloat, count: Int) -> Int? {
        guard !bounds.isEmpty, count > 0 else { return nil }
        return (0..<count).min { abs(slot(at: $0, count: count).midX - x) <
            abs(slot(at: $1, count: count).midX - x) }
    }

    func drop(at point: CGPoint, pinnedCount: Int, sourceIndex: Int?, capacity: Int,
              previewing: Bool = false, allowsReplacement: Bool = false) -> Drop {
        guard !bounds.isEmpty else { return .outside }
        let fits = sourceIndex != nil || pinnedCount < capacity
        let restingCount = pinnedCount + 2
        let proposedCount = restingCount + (fits && sourceIndex == nil ? 1 : 0)
        let usableBounds = row(count: previewing ? proposedCount : restingCount)
        guard usableBounds.insetBy(dx: -8, dy: -14).contains(point) else { return .outside }
        if !fits {
            guard allowsReplacement, let slotIndex = nearestSlot(to: point.x, count: restingCount),
                  (1..<(restingCount - 1)).contains(slotIndex) else { return .full }
            return .replacement(slotIndex - 1, slot(at: slotIndex, count: restingCount))
        }

        // Ignore Home/More for insertion. Their halves resolve to the nearest
        // end of the customizable span, also when that span is mirrored.
        let candidate = (1..<(proposedCount - 1)).min {
            abs(slot(at: $0, count: proposedCount).midX - point.x) <
                abs(slot(at: $1, count: proposedCount).midX - point.x)
        }
        guard let candidate else { return .outside }
        return .insertion(candidate - 1, slot(at: candidate, count: proposedCount))
    }
}
