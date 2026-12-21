import Foundation
import WebKit
import UIKit
import os.log

import Foundation
import WebKit
import UIKit
import os.log

let browserUseLogger = AppLogger(category: "BrowserUse")

@MainActor
final class BrowserUseManager: NSObject, ObservableObject {

    // MARK: - Published State

    @Published var currentURL: String = ""
    @Published var pageTitle: String = ""
    @Published var isLoading: Bool = false
    /// [T-ios-webview-error-ui] Non-nil when the last navigation failed
    /// (DNS/host/offline/timeout/TLS). Drives a Safari-style error overlay in
    /// BrowserSheetView so an agent-driven navigation failure isn't a blank
    /// page. The error is still thrown to the agent via navigate() as before.
    @Published var loadError: WebLoadError?
    /// Last URL handed to `navigate()`, so the error overlay's Retry and the
    /// WebLoadError copy can reference the exact address that failed.
    var lastRequestedURL: URL?
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var lastScreenshot: UIImage?

    // MARK: - Internal

    var webView: WKWebView
    var navigationContinuation: CheckedContinuation<Void, Error>?
    @Published var currentProfile: UserAgentProfile = .mobileSafari

    /// Called when a page requests a new window (target="_blank" / window.open).
    /// The pool creates a new tab using the provided configuration to share the session.
    /// Returns the new WKWebView so the opener retains a reference (window.opener).
    var newWindowHandler: ((_ configuration: WKWebViewConfiguration, _ url: URL?) -> WKWebView?)?

    /// Called when a child window calls window.close() — the pool should close this tab.
    var closeHandler: ((_ webView: WKWebView) -> Void)?

    // MARK: - Downloads

    /// BrowserDownloadCenter entry ids for this tab's in-flight WKDownloads.
    /// [T-browser-download-ux] Download state now lives in the session-scoped
    /// center (drives the chat's floating banner + the agent-facing report),
    /// not in per-tab published state.
    var downloadCenterIds: [ObjectIdentifier: UUID] = [:]

    /// True while this tab has WKDownloads that have started but not yet
    /// finished/failed. Used by the tool-result path to detect a download
    /// that was triggered by the action it is currently reporting on.
    var hasInflightDownloads: Bool { !inflightDownloads.isEmpty }

    /// Returns the chat session id owning this browser — wired by BrowserTabPool.
    /// Downloads are saved into that session's /var/psyche/workspace/ directory.
    var sessionIdProvider: (() -> String?)?

    /// Returns this tab's pool id — wired by BrowserTabPool. Diagnostics only,
    /// so WebContent-process death can be attributed to a tab. [BrowserToolDiag]
    var tabIdProvider: (() -> Int?)?

    /// [T-ios-js-dialogs-256] JS dialogs this tab intercepted but did not show.
    /// Drained into the next tool result so the model learns the page tried to
    /// open one. Per-tab because the manager is per-tab; in-memory only, like
    /// the other diagnostics on this class.
    var pendingDialogEvents: [InterceptedDialog] = []

    /// A single `alert()` / `confirm()` / `prompt()` the agent browser answered
    /// with a default instead of showing.
    struct InterceptedDialog {
        enum Kind: String { case alert, confirm, prompt }
        let kind: Kind
        let message: String
        let defaultText: String?
        let pageURL: String?
        /// The value handed back to the page, rendered for the model.
        let defaultResponse: String
    }

    /// Cap on retained dialog records. A page can call `alert()` in a loop, and
    /// this queue only drains when a tool result is produced — without a bound
    /// an adversarial (or merely buggy) page could grow it without limit. Once
    /// full the OLDEST are dropped and the drained report says how many, which
    /// keeps the most recent dialogs (the ones the agent is likely acting on).
    static let maxPendingDialogEvents = 20

    /// Number of records discarded because the queue was full, since last drain.
    var droppedDialogEvents = 0

    /// Destination host URLs of in-flight downloads keyed by download identity.
    var downloadDestinations: [ObjectIdentifier: URL] = [:]

    /// Keeps in-flight WKDownload objects alive (delegate is weak on WKDownload).
    var inflightDownloads: [ObjectIdentifier: WKDownload] = [:]

    static let navigationTimeout: TimeInterval = 30

    /// [T-browser-executejs-unbounded-ios] GH#234. Wall-clock bound on a single
    /// `execute_js`. Deliberately BELOW BrowserTabPool.serialWaitTimeout (60s):
    /// the timeout ladder must be innermost-shortest, so a wedged script releases
    /// the tab's serial slot *before* the next caller's 60s wait expires. With the
    /// old unbounded call the ordering was inverted (action ∞ / slot 60s / CLI
    /// 90s), which is what let a single stuck script stall every later call.
    /// 45s still comfortably clears the slowest legitimate scripts — the in-tree
    /// bounded JS paths use 10s, and navigation itself only allows 30s.
    static let executeJSTimeout: TimeInterval = 45

    /// [T-browser-executejs-unbounded-ios] Bound on the shared read-action JS
    /// helper (`evaluateAndReturn`: get_page_info and friends). Much shorter
    /// than `executeJSTimeout` because these are fixed, self-contained,
    /// synchronous scripts that take milliseconds on a healthy page — the only
    /// way one runs long is a JS main thread pinned by someone else, and in that
    /// case failing fast with a clear message beats blocking the caller. Matches
    /// the 10s already used by the other bounded eval in this file.
    static let readActionTimeout: TimeInterval = 10

    /// Shared process pool so all tabs share cookies/sessions (needed for OAuth flows).
    nonisolated(unsafe) static let sharedProcessPool = WKProcessPool()

    // MARK: - Init

    /// Current effective viewport. Defaults track the UA profile; the pool
    /// rebuilds the webView via `setViewport(...)` when a custom size is set.
    var currentViewport: (width: Int, height: Int) = (390, 844)

    /// [T-ios-psycheurl-cross-session-isolation] This tab's `psyche://` handler.
    /// Reused across viewport/UA rebuilds so the scope survives a webView swap.
    let psycheSchemeHandler: PsycheURLSchemeHandler

    init(profile: UserAgentProfile = .mobileSafari, customString: String? = nil,
         viewportWidth: Int? = nil, viewportHeight: Int? = nil) {
        self.currentProfile = profile
        let vp = Self.resolveViewport(profile: profile, width: viewportWidth, height: viewportHeight)
        self.currentViewport = vp
        let handler = Self.makePsycheSchemeHandler()
        self.psycheSchemeHandler = handler
        self.webView = Self.makeWebView(profile: profile, customString: customString,
                                        viewportWidth: vp.width, viewportHeight: vp.height,
                                        psycheHandler: handler)
        super.init()
        handler.setSessionIdProvider { [weak self] in self?.sessionIdProvider?() }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        registerPrintHandler(on: webView)
    }

    /// The user-agent string this tab's page requests are sent with. Lets the
    /// pool rebuild the tab at another viewport without changing its UA.
    var effectiveUserAgent: String? { webView.customUserAgent }

    /// Init with a pre-built configuration (used for window.open popups that share the opener's session).
    init(profile: UserAgentProfile, customString: String?, configuration: WKWebViewConfiguration,
         viewportWidth: Int? = nil, viewportHeight: Int? = nil) {
        self.currentProfile = profile
        let vp = Self.resolveViewport(profile: profile, width: viewportWidth, height: viewportHeight)
        self.currentViewport = vp
        // The passed configuration already carries the opener's handler, so
        // this instance only needs a placeholder (it is never registered).
        self.psycheSchemeHandler = Self.makePsycheSchemeHandler()
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: vp.width, height: vp.height), configuration: configuration)
        wv.customUserAgent = Self.resolveUA(profile: profile, customString: customString)
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        registerPrintHandler(on: webView)
    }

    private static func resolveViewport(profile: UserAgentProfile,
                                        width: Int?, height: Int?) -> (width: Int, height: Int) {
        if let w = width, let h = height, w > 0, h > 0 {
            return (w, h)
        }
        return profile.viewportSize
    }

    // MARK: - WebView Factory

    /// [T-ios-psycheurl-cross-session-isolation] `psyche://` must be served by a
    /// handler bound to the tab's owning session. Each tab builds its own
    /// handler; there is deliberately no process-wide shared instance (one
    /// shared handler had no session context and resolved across every chat).
    static func makePsycheSchemeHandler() -> PsycheURLSchemeHandler { PsycheURLSchemeHandler() }

    private static func resolveUA(profile: UserAgentProfile, customString: String?) -> String {
        if let custom = customString, !custom.isEmpty {
            return custom
        }
        return profile.userAgentString ?? UserAgentProfile.mobileSafari.userAgentString!
    }

    static func makeWebView(profile: UserAgentProfile,
                                    customString: String? = nil,
                                    viewportWidth: Int? = nil,
                                    viewportHeight: Int? = nil,
                                    psycheHandler: PsycheURLSchemeHandler) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.processPool = sharedProcessPool
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.setURLSchemeHandler(psycheHandler, forURLScheme: "psyche")

        // Bridge JS window.print() to the native iOS print dialog. Injected on
        // every page (psyche:// and external http/https) at document start so a
        // print button works even if it fires before the page finishes loading.
        config.userContentController.addUserScript(printBridgeScript())

        let vp = resolveViewport(profile: profile, width: viewportWidth, height: viewportHeight)

        // Force a fixed CSS viewport width when:
        //   - the profile is desktop (original behavior), OR
        //   - the caller supplied a custom viewport (so pages lay out at the
        //     requested width instead of the container-derived size).
        let hasCustom = (viewportWidth ?? 0) > 0 && (viewportHeight ?? 0) > 0
        let wantsDesktop = (profile == .desktopSafari) || (hasCustom && vp.width >= 1024)
        if profile == .desktopSafari || hasCustom {
            config.userContentController.addUserScript(desktopViewportScript(width: vp.width))
        }
        // preferredContentMode is what WebKit actually uses to decide
        // mobile-vs-desktop layout (UA string + viewport meta-injection alone
        // are not enough — many sites still negotiate by content mode and the
        // WebKit-default device-width media query). Set the default here so
        // the very first navigation honors it; the navigation delegate
        // overrides per-request as well.
        config.defaultWebpagePreferences.preferredContentMode = wantsDesktop ? .desktop : .mobile

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: vp.width, height: vp.height), configuration: config)
        webView.customUserAgent = resolveUA(profile: profile, customString: customString)
        webView.allowsBackForwardNavigationGestures = true
        return webView
    }

    /// Force a desktop-width viewport by replacing any `<meta name="viewport">` tag
    /// with a fixed-width one. Injected at document start so the page's layout engine
    /// reads the desktop width before first paint.
    private static func desktopViewportScript(width: Int) -> WKUserScript {
        let js = """
        (function() {
            var w = \(width);
            function apply() {
                var metas = document.querySelectorAll('meta[name="viewport"]');
                metas.forEach(function(m) { m.parentNode.removeChild(m); });
                var m = document.createElement('meta');
                m.name = 'viewport';
                m.content = 'width=' + w + ', initial-scale=1.0, user-scalable=yes';
                (document.head || document.documentElement).appendChild(m);
            }
            apply();
            document.addEventListener('DOMContentLoaded', apply);
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    // MARK: - Print Support

    nonisolated static let printMessageHandlerName = "psychePrint"

    /// Override `window.print()` to message the native side so we can present the
    /// iOS system print dialog (WKWebView ignores `window.print()` by default).
    /// Shared with `WebViewHolder` (in-chat preview) so both bridges behave identically.
    /// `nonisolated` so non-main-actor callers (WebViewHolder.init) can reuse it.
    nonisolated static func printBridgeScript() -> WKUserScript {
        let js = """
        (function() {
            window.print = function() {
                try {
                    window.webkit.messageHandlers.\(printMessageHandlerName).postMessage(null);
                } catch (e) {}
            };
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// Register (idempotently) the print message handler on a web view's content controller.
    /// Uses a weak proxy so the content controller doesn't retain the manager
    /// (controller → self → webView → configuration → controller would leak).
    private func registerPrintHandler(on webView: WKWebView) {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.printMessageHandlerName)
        controller.add(WeakScriptMessageHandler(self), name: Self.printMessageHandlerName)
    }

    /// Present the iOS system print dialog for the current page contents.
    func presentPrintDialog() {
        let printController = UIPrintInteractionController.shared
        let printInfo = UIPrintInfo.printInfo()
        printInfo.outputType = .general
        printInfo.jobName = pageTitle.isEmpty ? "Psyche" : pageTitle
        printController.printInfo = printInfo
        printController.printFormatter = webView.viewPrintFormatter()
        printController.present(animated: true) { _, completed, error in
            if let error = error {
                browserUseLogger.error("Print dialog failed: \(error.localizedDescription)")
            } else {
                browserUseLogger.info("Print dialog completed=\(completed)")
            }
        }
    }

    // MARK: - Execute Action

    /// Actions that visually change the page — after these we wait for DOM to settle
    /// and attach a DOM-change summary (plus a snapshot for UI preview).
    private static let visualChangeActions: Set<BrowserAction> = [
        .navigate, .click, .scroll, .scrollAndCollect, .hover, .type
    ]

    func execute(action input: BrowserActionInput, callerSessionId: String? = nil) async throws -> BrowserActionResult {
        let mgrStart = CFAbsoluteTimeGetCurrent()
        browserUseLogger.info("[MgrTiming] enter action=\(input.action.rawValue)")
        // Backup + re-inject cookies (throttled to once per 60s) so login
        // cookies survive WebKit ITP's site-data wipes. Runs before the
        // action so a restored cookie is already in place for a navigate.
        await CookieBackupStore.shared.syncIfNeeded()
        var result: BrowserActionResult
        switch input.action {
        case .navigate:
            result = try await navigate(to: input.url)
        case .screenshot:
            return try await screenshot(fullPage: input.fullPage ?? false) // already produces a screenshot
        case .click:
            result = try await click(selector: input.selector, x: input.coordinateX, y: input.coordinateY)
        case .type:
            result = try await type(selector: input.selector, text: input.text)
        case .getText:
            return try await getText(selector: input.selector)
        case .scroll:
            result = try await scroll(selector: input.selector, direction: input.direction, amount: input.amount)
        case .scrollAndCollect:
            result = try await scrollAndCollect(selector: input.selector, direction: input.direction, amount: input.amount, scrollCount: input.scrollCount, itemSelector: input.itemSelector)
        case .getPageInfo:
            return try await getPageInfo()
        case .executeJS:
            return try await executeJS(script: input.script)
        case .findElements:
            return try await findElements(selector: input.selector)
        case .hover:
            result = try await hover(selector: input.selector)
        case .getReadable:
            return try await getReadable()
        case .setUserAgent:
            // Normally answered by BrowserTabPool before it gets here; kept
            // exhaustive, and equally unwilling to guess a profile.
            guard let profile = input.userAgent else {
                return .error(UserAgentProfile.invalidArgumentMessage(raw: input.userAgentRaw))
            }
            return setUserAgent(profile: profile)
        case .setViewport:
            // Routed by BrowserTabPool.execute — pool mutates all tabs; this
            // path only hits if execute is called directly on a detached manager.
            return .error("set_viewport must be routed through BrowserTabPool")
        case .getBackbone:
            return try await getBackbone(maxDepth: input.maxDepth)
        case .fetch:
            return try await fetch(url: input.url)
        case .newTab, .closeTab, .listTabs:
            return .error("Tab management actions must be routed through BrowserTabPool")
        case .getCookies:
            return await getCookies(keywords: input.keywords, fuzzy: input.fuzzy ?? true,
                                    callerSessionId: callerSessionId)
        case .setCookies:
            return await setCookies(input.cookies)
        case .waitForDomStable:
            return try await waitForDomStable(timeout: input.timeout)
        }

        let actionMs = Int((CFAbsoluteTimeGetCurrent() - mgrStart) * 1000)
        browserUseLogger.info("[MgrTiming] action_done elapsed=\(actionMs)ms action=\(input.action.rawValue)")

        // After visual-change actions: wait for DOM to settle, append change summary,
        // and take a snapshot for UI preview (not sent to model).
        if result.success, Self.visualChangeActions.contains(input.action) {
            let settleStart = CFAbsoluteTimeGetCurrent()
            result = await waitForDomSettleAndSnapshot(result: result)
            let settleMs = Int((CFAbsoluteTimeGetCurrent() - settleStart) * 1000)
            browserUseLogger.info("[MgrTiming] dom_settle_snapshot elapsed=\(settleMs)ms action=\(input.action.rawValue)")
        }
        let totalMs = Int((CFAbsoluteTimeGetCurrent() - mgrStart) * 1000)
        browserUseLogger.info("[MgrTiming] total elapsed=\(totalMs)ms action=\(input.action.rawValue)")
        return result
    }

    /// Wait for DOM mutations to settle after a visual-change action, then append a
    /// concise change summary to the result text and take a snapshot for UI preview.
    /// The DOM summary IS sent to the model (appended to text); the snapshot is NOT
    /// (only imageFilePath is set, no base64Image).
    private func waitForDomSettleAndSnapshot(result: BrowserActionResult) async -> BrowserActionResult {
        let prevURL = webView.url
        let settleStart = CFAbsoluteTimeGetCurrent()
        // 1. Install MutationObserver and collect a DOM change summary
        let domSummary = await collectDomChangeSummary(timeout: 5.0)
        let domMs = Int((CFAbsoluteTimeGetCurrent() - settleStart) * 1000)
        browserUseLogger.info("[SettleTiming] dom_summary elapsed=\(domMs)ms")

        // 2. Take snapshot for UI preview (DOM is now stable, better screenshot)
        //    Match the frame-resize approach in `screenshot()` so custom
        //    viewports render at their intended size even when the browser
        //    sheet is stretching the WKWebView to fill a different container.
        let snapStart = CFAbsoluteTimeGetCurrent()
        var snapshotPath: String? = nil
        let targetSize = CGSize(width: CGFloat(currentViewport.width),
                                height: CGFloat(currentViewport.height))
        let savedFrame = webView.frame
        let shouldResize = abs(savedFrame.size.width - targetSize.width) > 0.5 ||
                           abs(savedFrame.size.height - targetSize.height) > 0.5
        if shouldResize {
            webView.frame = CGRect(origin: savedFrame.origin, size: targetSize)
            webView.setNeedsLayout()
            webView.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        do {
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(origin: .zero, size: targetSize)
            let image = try await webView.takeSnapshot(configuration: config)
            lastScreenshot = image
            if let jpegData = image.jpegData(compressionQuality: 0.7) {
                let filename = "snapshot_\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
                let fileURL = Self.screenshotsDir.appendingPathComponent(filename)
                try jpegData.write(to: fileURL)
                snapshotPath = fileURL.path
            }
        } catch {
            browserUseLogger.warning("Post-action snapshot failed: \(error.localizedDescription)")
        }
        if shouldResize {
            // Restore to the configured viewport (not necessarily savedFrame,
            // which may itself be a sheet-polluted 620 width) and force a
            // reflow so the page is left laid out at the intended width.
            // (T-ios-browser-sheet-viewport-pollution)
            restoreViewportFrame()
        }

        let snapMs = Int((CFAbsoluteTimeGetCurrent() - snapStart) * 1000)
        browserUseLogger.info("[SettleTiming] snapshot elapsed=\(snapMs)ms")

        // 3. Append DOM summary to result text
        var text = result.text
        if !domSummary.isEmpty {
            text += "\n" + domSummary
        }

        // 4. Detect URL change (ignore hash-only changes)
        let newURL = webView.url
        if let prev = prevURL, let cur = newURL {
            let prevNoHash = prev.absoluteString.components(separatedBy: "#").first ?? prev.absoluteString
            let curNoHash = cur.absoluteString.components(separatedBy: "#").first ?? cur.absoluteString
            if prevNoHash != curNoHash {
                text += "\n[URL Changed] Page navigated: \(prev.absoluteString) -> \(cur.absoluteString). Take a screenshot to see the current state before continuing."
            }
        }

        return BrowserActionResult(
            text: text,
            success: result.success,
            base64Image: result.base64Image,
            imageFilePath: snapshotPath ?? result.imageFilePath
        )
    }

    /// Observe DOM mutations for up to `timeout` seconds, settling when mutation
    /// count gradient is stable (non-increasing) for 3 consecutive 0.5s intervals.
    /// Returns a concise text summary of what changed: added/removed element counts,
    /// URL changes, and notable new text content.
    private func collectDomChangeSummary(timeout: Double) async -> String {
        let setupJS = """
        window.__postActionDom = {
            mutations: 0,
            addedTags: {},
            removedCount: 0,
            textChanges: 0,
            attrChanges: 0,
            newTexts: [],
            urlBefore: location.href,
            titleBefore: document.title
        };
        var d = window.__postActionDom;
        window.__postActionObserver = new MutationObserver(function(muts) {
            for (var i = 0; i < muts.length; i++) {
                var m = muts[i];
                d.mutations++;
                if (m.type === 'childList') {
                    for (var j = 0; j < m.addedNodes.length; j++) {
                        var n = m.addedNodes[j];
                        if (n.nodeType === 1) {
                            var tag = n.tagName;
                            d.addedTags[tag] = (d.addedTags[tag] || 0) + 1;
                            var txt = (n.innerText || '').trim();
                            if (txt.length > 5 && txt.length < 200 && d.newTexts.length < 5) {
                                d.newTexts.push(txt.substring(0, 100));
                            }
                        }
                    }
                    d.removedCount += m.removedNodes.length;
                } else if (m.type === 'characterData') {
                    d.textChanges++;
                } else if (m.type === 'attributes') {
                    d.attrChanges++;
                }
            }
        });
        window.__postActionObserver.observe(document.documentElement, {
            childList: true, subtree: true, attributes: true, characterData: true
        });
        return 'ok';
        """
        _ = try? await webView.callAsyncJavaScript(setupJS, arguments: [:], contentWorld: .page)

        // Poll until stable: read cumulative mutation count each interval,
        // compute delta (new mutations since last poll). When delta is
        // non-increasing for 3 consecutive intervals, consider it stable.
        let pollNs: UInt64 = 500_000_000
        let stableNeeded = 3
        var lastTotal = 0
        var lastDelta = Int.max
        var stableRuns = 0
        let startTime = CFAbsoluteTimeGetCurrent()

        while true {
            try? await Task.sleep(nanoseconds: pollNs)
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            if elapsed >= timeout { break }

            let countResult = try? await webView.callAsyncJavaScript(
                "return window.__postActionDom ? window.__postActionDom.mutations : 0;",
                arguments: [:], contentWorld: .page
            )
            let total: Int
            if let n = countResult as? Int { total = n }
            else if let n = countResult as? Double { total = Int(n) }
            else { break } // page context lost

            let delta = total - lastTotal
            if delta <= lastDelta {
                stableRuns += 1
            } else {
                stableRuns = 0
            }
            lastTotal = total
            lastDelta = delta

            if stableRuns >= stableNeeded { break }
        }

        // Read the summary
        let readJS = """
        if (window.__postActionObserver) {
            window.__postActionObserver.disconnect();
            window.__postActionObserver = null;
        }
        var d = window.__postActionDom || {};
        return JSON.stringify({
            mutations: d.mutations || 0,
            addedTags: d.addedTags || {},
            removedCount: d.removedCount || 0,
            textChanges: d.textChanges || 0,
            attrChanges: d.attrChanges || 0,
            newTexts: d.newTexts || [],
            urlChanged: (location.href !== (d.urlBefore || '')),
            urlNow: location.href,
            titleNow: document.title
        });
        """
        guard let jsonStr = try? await webView.callAsyncJavaScript(readJS, arguments: [:], contentWorld: .page) as? String,
              let jsonData = jsonStr.data(using: .utf8),
              let info = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return ""
        }

        // Build concise summary
        let mutations = info["mutations"] as? Int ?? 0
        if mutations == 0 { return "DOM: no changes detected" }

        var parts: [String] = []

        // URL change
        if info["urlChanged"] as? Bool == true, let urlNow = info["urlNow"] as? String {
            parts.append("navigated to \(urlNow)")
        }

        // Added elements
        if let tags = info["addedTags"] as? [String: Int], !tags.isEmpty {
            let sorted = tags.sorted { $0.value > $1.value }.prefix(5)
            let tagStr = sorted.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            parts.append("added: \(tagStr)")
        }

        // Removed
        let removed = info["removedCount"] as? Int ?? 0
        if removed > 0 { parts.append("\(removed) nodes removed") }

        // Attribute/text changes
        let attr = info["attrChanges"] as? Int ?? 0
        let text = info["textChanges"] as? Int ?? 0
        if attr > 0 || text > 0 {
            var changeParts: [String] = []
            if attr > 0 { changeParts.append("\(attr) attr") }
            if text > 0 { changeParts.append("\(text) text") }
            parts.append("\(changeParts.joined(separator: "+")) updates")
        }

        // New text content preview
        if let newTexts = info["newTexts"] as? [String], !newTexts.isEmpty {
            let preview = newTexts.prefix(3).joined(separator: " | ")
            parts.append("new content: \(preview)")
        }

        // Title
        if let title = info["titleNow"] as? String, !title.isEmpty {
            parts.append("title: \(title)")
        }

        return "DOM: \(mutations) mutations — \(parts.joined(separator: "; "))"
    }

    /// Enrich navigate result with viewport metadata (no image data, just info text).
    /// Error thrown when a bounded `evaluateJavaScript` overruns its deadline.
    struct JSEvalTimeout: Error {}

    /// Run `evaluateJavaScript` with a wall-clock deadline.
    ///
    /// `WKWebView.evaluateJavaScript` has NO timeout of its own: if the
    /// WebContent JS main thread is pinned (a busy page, an infinite loop, or a
    /// script blocked on a stalled sub-resource) the call never returns and the
    /// awaiting Task hangs forever. This is a prime suspect for the backgrounded
    /// browser hang — the app itself stays alive (audio keep-alive), so nothing
    /// external unblocks it. Racing the eval against `Task.sleep` bounds it;
    /// whichever finishes first wins. [T-browser-bg-stuck-diag]
    ///
    /// The timer is a `DispatchSourceTimer`, NOT `Task.sleep`. This matters and
    /// was proven on device: with `Task.sleep` a 10s bound fired at ~42s while
    /// backgrounded, because the Swift-concurrency scheduler is CPU-throttled in
    /// the background (the app is kept alive by silent audio, so it is not
    /// suspended — but it IS throttled, which stretches Task timers). A GCD timer
    /// on a background queue is wall-clock and keeps firing on time regardless.
    func evaluateJavaScriptBounded(_ js: String, timeout: TimeInterval = 10) async throws -> Any? {
        // Bridge WKWebView's completion-handler API to a continuation, and race
        // it against a wall-clock GCD timer. The first to resume the continuation
        // wins; the loser's resume is dropped via the `done` flag (a continuation
        // must resume exactly once).
        let box = ContinuationBox()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { box.finish(.failure(JSEvalTimeout())) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Any?, Error>) in
            box.cont = cont
            box.onFinish = { timer.cancel() }
            timer.resume()
            self.webView.evaluateJavaScript(js) { value, error in
                if let error { box.finish(.failure(error)) }
                else { box.finish(.success(value)) }
            }
        }
    }

    /// `callAsyncJavaScript` counterpart of `evaluateJavaScriptBounded`.
    ///
    /// [T-browser-executejs-unbounded-ios] Same wall-clock-deadline construction,
    /// same rationale, same GCD-timer-not-Task.sleep reasoning as the sibling
    /// above — but wrapping `callAsyncJavaScript`, which `execute_js` needs for
    /// its `await` / top-level-`return` semantics and its automatic promise
    /// resolution. The promise resolution is precisely the extra hang mode:
    /// `evaluateJavaScript` returns as soon as the expression yields (a pending
    /// promise resolves to an opaque object), whereas `callAsyncJavaScript`
    /// keeps waiting until the promise settles, which it may never do.
    ///
    /// Note the timeout only unblocks OUR await — WebKit keeps running the
    /// script. That is acceptable and matches `evaluateJavaScriptBounded`: it
    /// frees the serial slot so unrelated actions proceed, and a genuinely
    /// wedged WebContent is still caught by the pool's dead-tab ceiling, which
    /// replaces the whole WKWebView.
    func callAsyncJavaScriptBounded(_ js: String, timeout: TimeInterval) async throws -> Any? {
        let box = ContinuationBox()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { box.finish(.failure(JSEvalTimeout())) }
        // The completion-handler overload of `callAsyncJavaScript` requires an
        // explicit `completionHandler:` label and still collides with the async
        // one during overload resolution, so drive the async overload from a
        // detached task and funnel both outcomes through the same one-shot box.
        // On timeout this task is abandoned (WebKit keeps running the script) —
        // identical to how `withDeadOnTimeout` abandons its wedged operation,
        // and for the same reason: a call parked on a WebKit callback that never
        // fires cannot honour cooperative cancellation.
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Any?, Error>) in
            box.cont = cont
            let evalTask = Task { @MainActor in
                do {
                    let value = try await self.webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .page)
                    box.finish(.success(value))
                } catch {
                    box.finish(.failure(error))
                }
            }
            box.onFinish = { timer.cancel(); evalTask.cancel() }
            timer.resume()
        }
    }

    /// One-shot guard so exactly one of {eval-completion, timeout} resumes the
    /// continuation. `@unchecked Sendable` + a lock because the two racers land
    /// on different threads (WebKit callback thread vs the detached timer).
    private final class ContinuationBox: @unchecked Sendable {
        let lock = NSLock()
        var done = false
        var cont: CheckedContinuation<Any?, Error>?
        /// Cleanup run once, on the winning side (used to cancel the GCD timer
        /// when the eval completes, or drop nothing when the timer itself fires).
        var onFinish: (() -> Void)?
        func finish(_ result: Result<Any?, Error>) {
            lock.lock()
            if done { lock.unlock(); return }
            done = true
            let c = cont; cont = nil
            let cleanup = onFinish; onFinish = nil
            lock.unlock()
            cleanup?()
            switch result {
            case .success(let v): c?.resume(returning: v)
            case .failure(let e): c?.resume(throwing: e)
            }
        }
    }

    func navigationMetadata() async -> String {
        let vp = currentViewport
        let url = webView.url?.absoluteString ?? currentURL
        let title = webView.title ?? pageTitle

        // [T-browser-bg-stuck-diag] Instrument + bound this JS eval. It runs at
        // the tail of EVERY navigate, and an un-timed evaluateJavaScript here is
        // the concrete point where a navigate whose page pins the JS thread hangs
        // forever (the app is alive, so nothing else rescues it).
        let metaStart = CFAbsoluteTimeGetCurrent()
        browserUseLogger.info("[NavMeta] evalJS_start url=\(url.prefix(80))")
        var scrollX = 0, scrollY = 0, pageW = 0, pageH = 0
        do {
            if let js = try await evaluateJavaScriptBounded(
                "JSON.stringify({sx:window.scrollX,sy:window.scrollY,pw:document.documentElement.scrollWidth,ph:document.documentElement.scrollHeight})",
                timeout: 10
            ) as? String,
               let data = js.data(using: .utf8),
               let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                scrollX = info["sx"] as? Int ?? 0
                scrollY = info["sy"] as? Int ?? 0
                pageW = info["pw"] as? Int ?? 0
                pageH = info["ph"] as? Int ?? 0
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - metaStart) * 1000)
            browserUseLogger.info("[NavMeta] evalJS_done elapsed=\(ms)ms url=\(url.prefix(80))")
        } catch is JSEvalTimeout {
            let ms = Int((CFAbsoluteTimeGetCurrent() - metaStart) * 1000)
            browserUseLogger.warning("[NavMeta] evalJS_TIMEOUT elapsed=\(ms)ms url=\(url.prefix(80)) — WebContent JS thread pinned; returning metadata without scroll/size. This is the backgrounded-hang chokepoint.")
        } catch {
            browserUseLogger.warning("[NavMeta] evalJS_error \(error.localizedDescription) url=\(url.prefix(80))")
        }

        var lines: [String] = []
        lines.append("Navigated to \(url)")
        if !title.isEmpty { lines.append("  Title: \(title)") }
        lines.append("  Viewport: \(vp.width)x\(vp.height)")
        if pageW > 0 || pageH > 0 {
            lines.append("  Page size: \(pageW)x\(pageH)")
        }
        lines.append("  Scroll position: (\(scrollX), \(scrollY))")
        return lines.joined(separator: "\n")
    }
}
