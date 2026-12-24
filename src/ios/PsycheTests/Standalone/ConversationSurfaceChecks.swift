import Foundation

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
        print("Address entry and room timeline checks passed")
    }
}
