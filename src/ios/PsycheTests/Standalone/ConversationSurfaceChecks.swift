import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum ConversationSurfaceChecks {
    static func main() {
        for query in ["哔哩哔哩", "Swift UI", "C++ & iOS #1", "x+y", "bilibili"] {
            let url = BrowserAddress.searchURL(query)!
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            precondition(url.scheme == "https" && components.queryItems?.first(where: { $0.name == "q" })?.value == query)
            precondition(!url.absoluteString.contains("+"))
        }
        precondition(BrowserAddress.navigationURL(" bilibili.com/video?a=2 ")?.absoluteString == "https://bilibili.com/video?a=2")
        precondition(BrowserAddress.navigationURL("https://例子.中国/页面")?.query == nil)
        precondition(BrowserAddress.navigationURL("localhost:8080")?.port == 8080)
        precondition(BrowserAddress.navigationURL("http://127.0.0.1:9000")?.scheme == "http")
        precondition(BrowserAddress.navigationURL("intranet")?.host == "intranet")
        precondition(BrowserAddress.navigationURL("  ") == nil)
        precondition(BrowserAddress.navigationURL("private project notes") == nil)
        precondition(BrowserAddress.navigationURL("javascript:alert(1)") == nil)
        precondition(BrowserAddress.navigationURL("file:///etc/hosts") == nil)
        precondition(BrowserAddress.searchURL("file:///etc/hosts") == nil)
        precondition(BrowserAddress.searchURL("  ") == nil)

        // Keyboard height, growing content and the composer all change the
        // actual bottom; a reader who scrolled up retains their anchor.
        var state = RoomScrollPosition()
        precondition(state.destination(height: 800, content: 1200, top: 56, bottom: 92) == 492)
        precondition(state.destination(height: 480, content: 1200, top: 56, bottom: 92) == 812)
        precondition(state.destination(height: 480, content: 1300, top: 56, bottom: 152) == 972)
        state.userMoved(distanceFromBottom: 350)
        precondition(state.destination(height: 480, content: 1500, top: 56, bottom: 152) == nil)
        state.showHistoryTarget()
        precondition(!state.followsBottom)
        state.userMoved(distanceFromBottom: 0)
        precondition(state.destination(height: 800, content: 100, top: 56, bottom: 92) == -56)
        precondition(state.destination(height: 800, content: 1500, top: 56, bottom: 92) == 792)
        // A jump advances continuously, adapts to changing content, and honors Reduce Motion.
        var motion = ConversationJumpMotion(distance: 1800, viewport: 600, reduceMotion: false)
        let duration = motion.duration
        precondition(duration > 0 && duration <= 1.4)
        let first = motion.advance(from: 0, to: 1800, elapsed: duration * 0.25)
        let second = motion.advance(from: first, to: 2200, elapsed: duration * 0.50)
        precondition(first > 0 && first < second && second < 2200 && !motion.isFinished)
        precondition(motion.advance(from: second, to: 2300, elapsed: duration) == 2300 && motion.isFinished)
        var reduced = ConversationJumpMotion(distance: 900, viewport: 600, reduceMotion: true)
        precondition(reduced.duration == 0 && reduced.advance(from: 0, to: 900, elapsed: 0) == 900)
        var reverse = ConversationJumpMotion(distance: 900, viewport: 600, reduceMotion: false)
        let reverseStep = reverse.advance(from: 900, to: 0, elapsed: reverse.duration * 0.5)
        precondition(reverseStep > 0 && reverseStep < 900)

        // Both chrome bands end a small, fixed distance beyond their actual controls.
        precondition(ConversationChromeGeometry.overlap == 12)
        precondition(ConversationChromeGeometry.composerBlurExtra(composerInset: 8) == 20)
        // Text follows one continuous path. Media grows from its own thumbnail.
        // A moving destination is sampled every frame.
        let field = CGRect(x: 30, y: 470, width: 35, height: 20)
        let bubble = CGRect(x: 310, y: 150, width: 35, height: 20)
        let tile = CGRect(x: 16, y: 382, width: 64, height: 64)
        let media = CGRect(x: 160, y: 50, width: 196, height: 196)
        let start = ConversationSendMotion(elapsed: 0)
        precondition(start.frame(from: field, to: bubble) == field && start.reveal == 0)
        let early = ConversationSendMotion(elapsed: 0.06)
        let floating = early.frame(from: field, to: bubble)
        precondition(floating.minX > field.minX && floating.minX < bubble.minX)
        precondition(floating.minY < field.minY && floating.minY > bubble.minY && early.reveal == 0)
        let xProgress = (floating.minX - field.minX) / (bubble.minX - field.minX)
        let yProgress = (floating.minY - field.minY) / (bubble.minY - field.minY)
        precondition(abs(xProgress - yProgress) < 0.0001)
        let midway = ConversationSendMotion(elapsed: 0.17)
        let growing = midway.frame(from: tile, to: media)
        precondition(growing.width > tile.width && growing.width < media.width)
        precondition(growing.minX > tile.minX && growing.minY < tile.minY)
        let late = ConversationSendMotion(elapsed: 0.27)
        precondition(late.reveal > 0 && late.reveal < 1)
        let end = ConversationSendMotion(elapsed: 0.55)
        let moved = media.offsetBy(dx: 0, dy: 32)
        precondition(end.frame(from: tile, to: moved) == moved && end.reveal == 1)
        precondition(end.finished && !midway.finished)
        var previous = field
        var previousReveal = 0.0
        for frame in 1...60 {
            let motion = ConversationSendMotion(elapsed: Double(frame) / 120)
            let next = motion.frame(from: field, to: bubble)
            precondition(next.minX >= previous.minX && next.minY <= previous.minY)
            precondition(next.minX <= bubble.minX && next.minY >= bubble.minY)
            precondition(motion.reveal >= previousReveal && motion.reveal <= 1)
            previous = next
            previousReveal = motion.reveal
        }
        precondition(previous == bubble && previousReveal == 1)
        let halfway = ConversationSendMotion(elapsed: ConversationSendMotion.duration / 2)
        precondition(abs(halfway.frame(from: field, to: bubble).minX - 170) < 0.0001)
        precondition(ConversationSendMotion(elapsed: -1).frame(from: field, to: bubble) == field)
        print("Address entry, room timeline and send motion checks passed")
    }
}
