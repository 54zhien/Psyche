import Foundation

struct RoomScrollPosition {
    private(set) var followsBottom = true

    mutating func userMoved(distanceFromBottom: CGFloat) {
        followsBottom = distanceFromBottom <= 18
    }

    mutating func showHistoryTarget() {
        followsBottom = false
    }

    func destination(height: CGFloat, content: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat? {
        followsBottom ? max(-top, content + bottom - height) : nil
    }
}

/// Shared timing for direct and room conversations. Each frame uses the current
/// destination so that keyboard, composer and message height changes can retarget it.
struct ConversationJumpMotion {
    let duration: TimeInterval
    private var progress: CGFloat = 0

    init(distance: CGFloat, viewport: CGFloat, reduceMotion: Bool) {
        if reduceMotion || abs(distance) < 1 {
            duration = 0
        } else {
            let screens = Double(abs(distance) / max(viewport, 1))
            duration = min(1.35, max(0.30, 0.32 + screens * 0.13))
        }
    }

    var isFinished: Bool { progress >= 1 }

    mutating func advance(from offset: CGFloat, to destination: CGFloat, elapsed: TimeInterval) -> CGFloat {
        guard duration > 0 else {
            progress = 1
            return destination
        }
        let t = min(1, max(0, CGFloat(elapsed / duration)))
        let next = max(progress, t * t * (3 - 2 * t))
        guard next < 1 else {
            progress = 1
            return destination
        }
        let fraction = (next - progress) / (1 - progress)
        progress = next
        return offset + (destination - offset) * fraction
    }
}

enum ConversationChromeGeometry {
    /// The fade extends only this far past the measured header or composer.
    static let overlap: CGFloat = 12

    static func composerBlurExtra(composerInset: CGFloat) -> CGFloat {
        max(0, composerInset) + overlap
    }
}
