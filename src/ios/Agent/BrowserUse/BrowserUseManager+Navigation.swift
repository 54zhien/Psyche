import Foundation
import WebKit
import UIKit
import os.log

@MainActor
extension BrowserUseManager {
    // MARK: - Navigate

    func navigate(to urlString: String?) async throws -> BrowserActionResult {
        let navStart = CFAbsoluteTimeGetCurrent()

        guard let urlString, !urlString.isEmpty else {
            return .error("Missing 'url' parameter")
        }

        // Support bare domains like "google.com" → "https://google.com"
        var normalized = urlString
        if !normalized.contains("://") {
            normalized = "https://\(normalized)"
        }

        guard let url = URL(string: normalized) else {
            return .error("Invalid URL: \(urlString)")
        }

        // Only allow HTTP(S) and psyche:// schemes for direct navigation
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "psyche"].contains(scheme) {
            return .error("Cannot navigate to \(scheme):// URLs. Only http://, https://, and psyche:// are supported.")
        }

        browserUseLogger.info("[NavTiming] load_start url=\(url.absoluteString.prefix(100))")

        // Record the visit so this domain's cookie backup stays alive (keeps
        // it out of the 30-day retention sweep in CookieBackupStore).
        if scheme == "http" || scheme == "https" {
            CookieBackupStore.shared.noteVisit(url: url)
        }

        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.navigationTimeout)
        lastRequestedURL = url          // [T-ios-webview-error-ui]
        loadError = nil                 // clear any prior failure overlay
        webView.load(request)
        isLoading = true

        // Wait for navigation to complete
        // [T-browser-navigate-timeout-reports-success-ios] GH#234. Track whether
        // we left the wait via the delegate or via the timeout, so the RESULT can
        // say so. Previously the timeout resumed and navigate returned a normal
        // BrowserActionResult (success defaults to true), so a frozen renderer
        // reported `ok: true` while the DOM never updated — the caller then ran
        // execute_js against the OLD page with no signal anything was wrong. The
        // only trace was a log line the CLI user never sees.
        var timedOut = false

        // [T-browser-navigate-timeout-gcd-ios] GCD wall-clock timer, not
        // Task.sleep. Same reason documented on evaluateJavaScriptBounded: a
        // Task timer is stretched several-fold by background CPU throttling
        // (a 10s bound measured firing at ~42s on device), which would let this
        // 30s nav bound overrun the pool's 60s serial wait and even the CLI's
        // 90s ceiling — reintroducing the pile-up this fix exists to prevent.
        let navTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        navTimer.schedule(deadline: .now() + Self.navigationTimeout)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navigationContinuation = continuation

            navTimer.setEventHandler {
                Task { @MainActor in
                    if let cont = self.navigationContinuation {
                        self.navigationContinuation = nil
                        self.isLoading = false
                        timedOut = true
                        cont.resume()  // Don't fail on timeout, page may be partially loaded
                        // [T-browser-bg-stuck-diag] Distinguish the two ways navigate
                        // leaves the wait: this WARN = timed out (didFinish/didFail
                        // never came — network stall or the load never completed);
                        // absence of it = the delegate fired normally.
                        browserUseLogger.warning("[NavTiming] navigate_TIMEOUT after \(Int(Self.navigationTimeout))s — no didFinish/didFail; url=\(url.absoluteString.prefix(80))")
                    }
                }
            }
            navTimer.resume()
        }
        navTimer.cancel()

        let navDoneMs = Int((CFAbsoluteTimeGetCurrent() - navStart) * 1000)
        browserUseLogger.info("[NavTiming] wait_returned elapsed=\(navDoneMs)ms url=\(url.absoluteString.prefix(100))")

        currentURL = webView.url?.absoluteString ?? normalized
        pageTitle = webView.title ?? ""
        isLoading = false

        let meta = await navigationMetadata()
        let totalMs = Int((CFAbsoluteTimeGetCurrent() - navStart) * 1000)
        browserUseLogger.info("[NavTiming] total elapsed=\(totalMs)ms url=\(url.absoluteString.prefix(100))")
        // [T-browser-navigate-timeout-reports-success-ios] Report the timeout to
        // the CALLER, not just the log. The page may still be partially usable,
        // so this stays a non-error result carrying the metadata — but it now
        // says the load did not complete, so a script can decide whether to
        // retry or re-read rather than silently operating on a stale DOM.
        if timedOut {
            return BrowserActionResult(text: "Navigation did not complete within \(Int(Self.navigationTimeout))s — the page may be partially loaded or the renderer may be stalled. Content below reflects the current (possibly stale) state.\n\n\(meta)")
        }
        return BrowserActionResult(text: meta)
    }

    // MARK: - Screenshot

    /// Directory for saving browser screenshots.
    static let screenshotsDir: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("browser_screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Max captured page height in CSS pixels — guards against runaway memory
    /// allocation for infinite-scroll or pathologically tall pages. 32768 px ×
    /// 1280 px wide × 4 bytes (ARGB) ≈ 160 MB raw bitmap; JPEG-80 keeps the
    /// output file much smaller, but the in-memory snapshot is the limit.
    private static let fullPageMaxHeight: CGFloat = 32_768

    func screenshot(fullPage: Bool = false) async throws -> BrowserActionResult {
        let ssStart = CFAbsoluteTimeGetCurrent()
        browserUseLogger.info("[ScreenshotTiming] enter fullPage=\(fullPage)")
        // If the webView's current bounds don't match the intended viewport
        // (e.g. the browser sheet is open and the WKWebView was stretched to
        // fill the sheet frame), the page's visual viewport is whatever the
        // container decided — so `takeSnapshot` only captures that cropped
        // region. Re-apply the configured viewport to the frame for the
        // duration of the snapshot so the snapshot covers the full intended
        // layout area, then restore.
        let viewportSize = CGSize(width: CGFloat(currentViewport.width),
                                  height: CGFloat(currentViewport.height))
        let savedFrame = webView.frame

        // Resolve target capture height: viewport height (default) or
        // scrollHeight (full_page). Width is always the viewport width.
        var originalPageHeight: CGFloat = 0
        var truncated = false
        var captureHeight = viewportSize.height
        if fullPage {
            if let h = try? await webView.evaluateJavaScript(
                "Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)"
            ) as? NSNumber, h.doubleValue > 0 {
                originalPageHeight = CGFloat(h.doubleValue)
                captureHeight = max(viewportSize.height, originalPageHeight)
                if captureHeight > Self.fullPageMaxHeight {
                    captureHeight = Self.fullPageMaxHeight
                    truncated = true
                }
            } else {
                browserUseLogger.warning("full_page screenshot: scrollHeight unavailable; falling back to viewport height")
            }
        }

        let targetSize = CGSize(width: viewportSize.width, height: captureHeight)
        let shouldResize = abs(savedFrame.size.width - targetSize.width) > 0.5 ||
                           abs(savedFrame.size.height - targetSize.height) > 0.5
        if shouldResize {
            webView.frame = CGRect(origin: savedFrame.origin, size: targetSize)
            webView.setNeedsLayout()
            webView.layoutIfNeeded()
            // Let the page re-flow at the new visual viewport before snapshotting.
            try? await Task.sleep(nanoseconds: 120_000_000) // 120ms
        }
        defer {
            if shouldResize {
                // Restore to the configured viewport + force reflow rather
                // than blindly reverting to savedFrame (which may be a
                // sheet-polluted width). (T-ios-browser-sheet-viewport-pollution)
                restoreViewportFrame()
            }
        }

        // For full_page, force any `loading="lazy"` images to load eagerly and
        // wait two RAFs so IntersectionObserver-driven decoders kick in before
        // the snapshot. Best-effort; ignore failures.
        if fullPage {
            let lazyEager = """
            (async () => {
              const imgs = document.querySelectorAll('img[loading="lazy"]');
              imgs.forEach(i => { i.loading = 'eager'; });
              await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
              return imgs.length;
            })()
            """
            _ = try? await webView.evaluateJavaScript(lazyEager)
            // Extra settle window for image decode after eager flip.
            try? await Task.sleep(nanoseconds: 250_000_000) // 250ms
        }

        let config = WKSnapshotConfiguration()
        config.rect = CGRect(origin: .zero, size: targetSize)
        let takeSnapStart = CFAbsoluteTimeGetCurrent()
        let image = try await webView.takeSnapshot(configuration: config)
        let takeSnapMs = Int((CFAbsoluteTimeGetCurrent() - takeSnapStart) * 1000)
        browserUseLogger.info("[ScreenshotTiming] takeSnapshot elapsed=\(takeSnapMs)ms")
        lastScreenshot = image

        guard let jpegData = Self.screenshotJPEGData(image) else {
            return .error("Failed to encode screenshot as JPEG")
        }

        // Save to disk
        let filename = "screenshot_\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
        let fileURL = Self.screenshotsDir.appendingPathComponent(filename)
        try jpegData.write(to: fileURL)

        let base64 = jpegData.base64EncodedString()
        let size = image.size
        let totalSsMs = Int((CFAbsoluteTimeGetCurrent() - ssStart) * 1000)
        browserUseLogger.info("[ScreenshotTiming] total elapsed=\(totalSsMs)ms \(Int(size.width))x\(Int(size.height)) \(jpegData.count) bytes fullPage=\(fullPage) truncated=\(truncated)")

        let meta = await viewportMetadata(
            imageSize: size,
            fileSize: jpegData.count,
            fullPage: fullPage,
            truncated: truncated,
            originalHeight: Int(originalPageHeight)
        )

        return BrowserActionResult(
            text: meta,
            base64Image: base64,
            imageFilePath: fileURL.path
        )
    }

    /// Collect viewport and page metadata for screenshot results.
    // [T-image-seams] Moved verbatim out of screenshot() / viewportMetadata() so
    // tests run the exact encoder setting and metadata line. No behaviour change.

    /// The JPEG the screenshot action returns and writes.
    nonisolated static func screenshotJPEGData(_ image: UIImage) -> Data? {
        image.jpegData(compressionQuality: 0.8)
    }

    /// The `Image:` line of the screenshot metadata. `imageSize` is whatever the
    /// caller passes — today the snapshot's `UIImage.size`, i.e. points (P-i9).
    nonisolated static func screenshotImageLine(imageSize: CGSize, fileSize: Int) -> String {
        "  Image: \(Int(imageSize.width))x\(Int(imageSize.height)) (\(fileSize / 1024)KB)"
    }

    private func viewportMetadata(
        imageSize: CGSize,
        fileSize: Int,
        fullPage: Bool = false,
        truncated: Bool = false,
        originalHeight: Int = 0
    ) async -> String {
        let vp = currentViewport
        let url = webView.url?.absoluteString ?? currentURL
        let title = webView.title ?? pageTitle

        // Get scroll position and page dimensions via JS
        var scrollX = 0, scrollY = 0, pageW = 0, pageH = 0
        if let js = try? await webView.evaluateJavaScript(
            "JSON.stringify({sx:window.scrollX,sy:window.scrollY,pw:document.documentElement.scrollWidth,ph:document.documentElement.scrollHeight})"
        ) as? String,
           let data = js.data(using: .utf8),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            scrollX = info["sx"] as? Int ?? 0
            scrollY = info["sy"] as? Int ?? 0
            pageW = info["pw"] as? Int ?? 0
            pageH = info["ph"] as? Int ?? 0
        }

        var lines: [String] = []
        lines.append("Screenshot captured")
        lines.append("  URL: \(url)")
        if !title.isEmpty { lines.append("  Title: \(title)") }
        lines.append(Self.screenshotImageLine(imageSize: imageSize, fileSize: fileSize))
        lines.append("  Viewport: \(vp.width)x\(vp.height)")
        if pageW > 0 || pageH > 0 {
            lines.append("  Page size: \(pageW)x\(pageH)")
        }
        lines.append("  Scroll position: (\(scrollX), \(scrollY))")
        if fullPage {
            lines.append("  Full page: true")
            if truncated && originalHeight > 0 {
                lines.append("  Truncated: true (original height \(originalHeight)px capped at \(Int(Self.fullPageMaxHeight))px)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Click

    func click(selector: String?, x: Int?, y: Int?) async throws -> BrowserActionResult {
        let js: String
        if let selector {
            js = BrowserUseJS.click(selector: selector)
        } else if let x, let y {
            js = BrowserUseJS.clickCoordinate(x: x, y: y)
        } else {
            return .error("click requires 'selector' or 'coordinate_x'/'coordinate_y'")
        }
        return try await evaluateAndReturn(js)
    }

    // MARK: - Type

    func type(selector: String?, text: String?) async throws -> BrowserActionResult {
        guard let selector else { return .error("type requires 'selector'") }
        guard let text else { return .error("type requires 'text'") }
        let result = try await evaluateAndReturn(BrowserUseJS.type(selector: selector, text: text))
        // [T-ios-webview-phantom-keyboard] The type just focused a web input,
        // raising a remote keyboard on this offscreen webView. Release it so it
        // doesn't leave a window-wide phantom keyboard placeholder that SwiftUI's
        // avoidance reserves (black gap below the composer / home FAB on all
        // screens until the user toggles a real keyboard).
        releaseWebViewKeyboard()
        return result
    }

    // MARK: - Get Text

    func getText(selector: String?) async throws -> BrowserActionResult {
        let js = BrowserUseJS.getText(selector: selector)
        do {
            let raw = try await webView.evaluateJavaScript(js)
            if let str = raw as? String,
               let data = str.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let debug = json["debug"] as? [String: Any] {
                    print("[getText] ===== DEBUG =====")
                    print("[getText] readyState: \(debug["readyState"] ?? "?")")
                    print("[getText] url: \(debug["url"] ?? "?")")
                    print("[getText] title: \(debug["title"] ?? "?")")
                    print("[getText] innerTextLength: \(debug["innerTextLength"] ?? "?")")
                    print("[getText] textContentLength: \(debug["textContentLength"] ?? "?")")
                    print("[getText] scrollHeight: \(debug["scrollHeight"] ?? "?"), viewportHeight: \(debug["viewportHeight"] ?? "?")")
                    print("[getText] domElementCount: \(debug["domElementCount"] ?? "?")")
                    print("[getText] visible/hidden sample: \(debug["visibleSample"] ?? "?")/\(debug["hiddenSample"] ?? "?")")
                    print("[getText] innerText preview: \(debug["innerTextPreview"] ?? "")")
                    print("[getText] textContent preview: \(debug["textContentPreview"] ?? "")")
                    print("[getText] ===================")
                }
                if let error = json["error"] as? String {
                    return .error(error)
                }
                return BrowserActionResult(text: Self.formatJSONResult(json))
            }
            return BrowserActionResult(text: String(describing: raw ?? "null"))
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    // MARK: - Get Readable

    func getReadable() async throws -> BrowserActionResult {
        let js = BrowserUseJS.getReadable()
        do {
            let raw = try await webView.evaluateJavaScript(js)
            if let str = raw as? String,
               let data = str.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let debug = json["debug"] {
                    print("[getReadable] debug: \(debug)")
                }
                if let error = json["error"] as? String {
                    return .error(error)
                }
                return BrowserActionResult(text: Self.formatJSONResult(json))
            }
            return BrowserActionResult(text: String(describing: raw ?? "null"))
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    // MARK: - Scroll

    func scroll(selector: String?, direction: BrowserActionInput.ScrollDirection?, amount: Int?) async throws -> BrowserActionResult {
        let dir = direction ?? .down
        let px = amount ?? 500
        let js = BrowserUseJS.scroll(direction: dir, amount: px, selector: selector)
        do {
            let raw = try await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .page)
            if let str = raw as? String,
               let data = str.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = json["error"] as? String {
                    return .error(error)
                }
                return BrowserActionResult(text: Self.formatJSONResult(json))
            }
            return BrowserActionResult(text: String(describing: raw ?? "null"))
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    // MARK: - Scroll And Collect

    func scrollAndCollect(selector: String?, direction: BrowserActionInput.ScrollDirection?, amount: Int?, scrollCount: Int?, itemSelector: String?) async throws -> BrowserActionResult {
        let dir = direction ?? .down
        let px = amount ?? 500
        let count = min(scrollCount ?? 10, 20)
        let js = BrowserUseJS.scrollAndCollect(direction: dir, amount: px, scrollCount: count, selector: selector, itemSelector: itemSelector)
        do {
            let raw = try await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .page)
            if let str = raw as? String,
               let data = str.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = json["error"] as? String {
                    return .error(error)
                }
                return BrowserActionResult(text: Self.formatScrollAndCollectResult(json))
            }
            return BrowserActionResult(text: String(describing: raw ?? "null"))
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    /// Format scroll_and_collect result as numbered items with metadata header.
    private static func formatScrollAndCollectResult(_ json: [String: Any]) -> String {
        let collected = json["itemsCollected"] as? Int ?? 0
        let totalSeen = json["totalItemsSeen"] as? Int ?? 0
        let steps = json["scrollSteps"] as? Int ?? 0
        let scrollPos = json["scrollPosition"] as? Int ?? 0
        let selector = json["itemSelector"] as? String ?? "?"

        var lines: [String] = []
        lines.append("Collected \(collected) unique items (\(totalSeen) total seen) over \(steps) scroll steps")
        lines.append("  Item selector: \(selector)")
        lines.append("  Final scroll position: \(scrollPos)")
        lines.append("")

        if let items = json["items"] as? [String] {
            for (i, item) in items.enumerated() {
                // Compact: replace excessive newlines
                let compact = item.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                lines.append("[\(i + 1)] \(compact)")
            }
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Get Page Info

    func getPageInfo() async throws -> BrowserActionResult {
        return try await evaluateAndReturn(BrowserUseJS.getPageInfo())
    }
}
