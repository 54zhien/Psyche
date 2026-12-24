#!/usr/bin/env swift
// Exercise the exact range, interaction and layout-search rules used by the iOS list.
// Run with swift ChatScrollGeometryTests.swift on macOS or Linux.
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
func read(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}
let list = "Agent/MessageList/"
let coordinator = list + "CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+"
let layout = try read(list + "MessageListLayout.swift")
let scroll = try read(coordinator + "Scroll.swift")
let delegate = try read(coordinator + "ScrollViewDelegate.swift")
let messages = try read("Views/Chat/AIChatView/AIChatView+MessagesArea.swift")
guard let start = layout.range(of: "// BEGIN ChatScrollGeometry"),
      let end = layout.range(of: "// END ChatScrollGeometry") else {
    fatalError("missing ChatScrollGeometry")
}
let implementation = String(layout[start.upperBound..<end.lowerBound])
let scenario = #"""
let short = ChatScrollGeometry(content: 210, viewport: 800, insetTop: 96, insetBottom: 100)
precondition(short.top == -96 && short.bottom == -96)
precondition(short.nearBottom(offset: -180, wasNear: false), "short conversation never needs a jump button")
let partial = ChatScrollGeometry(content: 660, viewport: 800, insetTop: 96, insetBottom: 100)
precondition(partial.bottom == -40 && partial.distance(from: -96) == 56, "the last row can require scrolling to a negative offset")
precondition(!partial.nearBottom(offset: -96, wasNear: true))
precondition(partial.nearBottom(offset: -40, wasNear: false))
let full = ChatScrollGeometry(content: 5_000, viewport: 800, insetTop: 96, insetBottom: 100)
let keyboard = ChatScrollGeometry(content: 5_000, viewport: 480, insetTop: 96, insetBottom: 100)
precondition(full.bottom == 4300 && keyboard.bottom == full.bottom + 320)
precondition(full.distance(from: 4500) == 0 && full.nearBottom(offset: 4500, wasNear: false), "bottom bounce")
precondition(full.nearBottom(offset: 4284, wasNear: false))
precondition(!full.nearBottom(offset: 4280, wasNear: false))
precondition(full.nearBottom(offset: 4280, wasNear: true))
precondition(!full.nearBottom(offset: 4267, wasNear: true))
precondition(full.restoring(offset: 900, before: 910, after: 840) == 830, "anchor follows shrink above viewport")
precondition(full.restoring(offset: -50, before: 100, after: 0) == -96)
precondition(full.restoring(offset: 4490, before: nil, after: nil) == 4300)
precondition(ChatScrollGeometry.firstVisible(count: 0, minY: 0) { _ in fatalError() } == 0)
let heights: [CGFloat] = [40, 40, 102, 180]
for y in [-1, 0, 40, 41, 102, 103, 180, 999] {
    let expected = heights.firstIndex { $0 >= CGFloat(y) } ?? heights.count
    precondition(ChatScrollGeometry.firstVisible(count: heights.count, minY: CGFloat(y)) { heights[$0] } == expected)
}
var probes = 0
let first = ChatScrollGeometry.firstVisible(count: 100_000, minY: 3_999_997) { index in
    probes += 1
    return CGFloat(index + 1) * 40
}
precondition(first == 99_999 && probes <= 17, "late history must not scan every earlier row")
print("Passed chat range, keyboard resize, bounce, hysteresis, anchoring and binary row lookup")
"""#
// Drive the real jump, interruption and post-gesture methods with a minimal
// scroll view. Feed explicit timer/delegate events instead of sleeping.
guard let geometryStart = scroll.range(of: "func geometry(_ cv:"),
      let geometryEnd = scroll.range(of: "/// [T-voice-viewport-context]"),
      let jumpStart = scroll.range(of: "func cancelBottomJump()"),
      let settleStart = delegate.range(of: "func settleAfterInteraction(") else {
    fatalError("missing scroll actions")
}
let actions = #"""
enum UIAccessibility { static let isReduceMotionEnabled = false }
enum UIView { static func performWithoutAnimation(_ apply: () -> Void) { apply() } }
final class UICollectionView {
    let adjustedContentInset: (top: CGFloat, bottom: CGFloat) = (96, 100)
    var bounds = CGRect(x: 0, y: 0, width: 380, height: 800)
    var contentSize = CGSize(width: 380, height: 5000)
    var contentOffset = CGPoint.zero
    var isTracking = false, isDragging = false, isDecelerating = false
    var layer: UICollectionView { self }
    var visibleCells: [Int] = [], indexPathsForVisibleItems: [Int] = []
    func removeAnimation(forKey: String) {}
    func setContentOffset(_ value: CGPoint, animated: Bool) { contentOffset = value }
    func layoutIfNeeded() {}
}
typealias UIScrollView = UICollectionView
final class Layout {
    var deferSelfSizing = false, suppressContentOffsetAdjustment = false
    let deferredHeightCount = 0, frame = CGRect.zero
    func applyDeferredHeights() {}
    func invalidateLayout() {}
    func layoutAttributesForItem(at: Int) -> Layout? { nil }
}
final class Host {
    var collectionView: UICollectionView? = UICollectionView()
    var messageListLayout: Layout? = Layout()
    var isNearBottom = false
    func setStreamingUIUpdatesSuspended(_ paused: Bool) {}
    func consumeDeferredCorrectionIfNeeded() {}
}
final class Coordinator {
    let viewController: Host? = Host()
    var vm: Host? { viewController }
    enum Mode { case autoScrolling, userBrowsing }
    var scrollMode = Mode.userBrowsing
    var pendingScrollWork: DispatchWorkItem?, idleSettleTimer: Timer?
    var transcriptHidden = false, isAnimatingScrollToBottom = false, pendingJumpToBottom = false
    var isFlushing = false, hasPendingSnapshot = false, jumpGeneration = 0
    let reacquireAutoScrollThreshold: CGFloat = 4
    static func forEachMarkdownTextView(in: Int, _ visit: (Host) -> Void) {}
    func flushPendingSnapshotIfNeeded(caller: String) {}
    func absorbPendingComposerShrink(caller: String) {}
    func updateBottomInset() {}
    func scheduleCoalescedScroll() {}
    \#(scroll[geometryStart.lowerBound..<geometryEnd.lowerBound])
    \#(scroll[jumpStart.lowerBound...])
extension Coordinator {
    \#(delegate[settleStart.lowerBound...])

let action = Coordinator()
let cv = action.viewController!.collectionView!
cv.isTracking = true
action.jumpToLatest()
precondition(action.pendingJumpToBottom && cv.contentOffset.y == 0)
let waiting = action.idleSettleTimer!
cv.isTracking = false // no drag or deceleration callback
waiting.fire()
precondition(cv.contentOffset.y == 4300 && action.vm!.isNearBottom)
precondition(!action.pendingJumpToBottom && action.idleSettleTimer == nil)
cv.contentOffset.y = 3200
action.jumpToLatest()
precondition(action.isAnimatingScrollToBottom)
cv.contentSize.height += 50
action.finishBottomAnimation()
precondition(cv.contentOffset.y == 4350, "target changed during animation")
cv.contentOffset.y = 80
cv.isDecelerating = true
action.viewController!.messageListLayout!.deferSelfSizing = true
action.jumpToLatest()
cv.isDecelerating = false // UIKit cancelled momentum, no didEndDecelerating
action.idleSettleTimer!.fire()
precondition(cv.contentOffset.y == 4350 && action.viewController!.messageListLayout!.deferSelfSizing == false)
cv.contentOffset.y = 100
cv.isDragging = true
action.jumpToLatest()
action.idleSettleTimer!.fire()
precondition(cv.contentOffset.y == 100 && action.idleSettleTimer == nil, "no polling while dragging")
cv.isDragging = false
action.settleAfterInteraction(cv)
precondition(cv.contentOffset.y == 4350)
cv.contentOffset.y = 125
cv.isTracking = true
action.jumpToLatest()
let interrupted = action.idleSettleTimer!
action.cancelBottomJump()
cv.isTracking = false
interrupted.fire()
precondition(cv.contentOffset.y == 125 && !action.pendingJumpToBottom)
cv.isTracking = true
action.jumpToLatest()
let leaving = action.idleSettleTimer!
action.transcriptVisibilityChanged(false)
cv.isTracking = false
leaving.fire()
action.jumpToLatest()
precondition(cv.contentOffset.y == 125 && action.idleSettleTimer == nil)
print("Passed jump, interrupted tracking, cancelled momentum, drag, page exit and changing target")
"""#
let file = FileManager.default.temporaryDirectory.appendingPathComponent("ScrollGeometry-\(UUID()).swift")
defer { try? FileManager.default.removeItem(at: file) }
try ("import Foundation\n" + implementation + "\n" + scenario + "\n" + actions).write(to: file, atomically: true, encoding: .utf8)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
process.arguments = ["swift", file.path]
try process.run()
process.waitUntilExit()
precondition(process.terminationStatus == 0)
precondition(scroll.contains("cv.isTracking || cv.isDragging || cv.isDecelerating"))
precondition(delegate.contains("cancelBottomJump()") && delegate.contains("layout.deferredHeightCount > 0"))
precondition(delegate.contains("geometry(cv).restoring(") && layout.contains("ChatScrollGeometry.firstVisible("))
precondition(messages.contains(".arrowDown") && messages.contains("jumpButtonInset"))
print("Passed chat interaction wiring")
