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
        print("Address entry and room timeline checks passed")
    }
}
