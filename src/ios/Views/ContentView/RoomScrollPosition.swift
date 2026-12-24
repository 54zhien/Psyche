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
