import Foundation
import WebKit
import UIKit
import os.log

private let logger = AppLogger(category: "BrowserUseManager")

// MARK: - WKNavigationDelegate

extension BrowserUseManager: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.isLoading = false
            self.loadError = nil
            self.currentURL = webView.url?.absoluteString ?? self.currentURL
            self.pageTitle = webView.title ?? ""
            self.canGoBack = webView.canGoBack
            self.canGoForward = webView.canGoForward

            BrowserHistoryStore.shared.record(url: self.currentURL, title: self.pageTitle)

            if let cont = self.navigationContinuation {
                self.navigationContinuation = nil
                cont.resume()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.isLoading = false
            self.loadError = WebLoadError(error: error, failedURL: self.lastRequestedURL)
            logger.error("Navigation failed: \(error.localizedDescription)")

            if let cont = self.navigationContinuation {
                self.navigationContinuation = nil
                cont.resume(throwing: error)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.isLoading = false
            self.loadError = WebLoadError(error: error, failedURL: self.lastRequestedURL)
            logger.error("Provisional navigation failed: \(error.localizedDescription)")

            if let cont = self.navigationContinuation {
                self.navigationContinuation = nil
                cont.resume(throwing: error)
            }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let allowedSchemes: Set<String> = ["http", "https", "about", "blob", "psyche"]

        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }

        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           !allowedSchemes.contains(scheme) {
            decisionHandler(.cancel, preferences)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLoading = false
                self.currentURL = webView.url?.absoluteString ?? self.currentURL
                if let cont = self.navigationContinuation {
                    self.navigationContinuation = nil
                    cont.resume(throwing: URLError(.unsupportedURL, userInfo: [
                        NSLocalizedDescriptionKey: "Blocked navigation to \(scheme):// — only http(s) and psyche:// are allowed in the browser."
                    ]))
                }
            }
            return
        }

        let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

        let mode: WKWebpagePreferences.ContentMode = MainActor.assumeIsolated {
            let profile = self.currentProfile
            let vp = self.currentViewport
            let wantsDesktop = (profile == .desktopSafari) || (vp.width >= 1024)
            return wantsDesktop ? .desktop : .mobile
        }
        preferences.preferredContentMode = mode
        decisionHandler(allowWithoutAppLink, preferences)
    }

    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
           disposition.contains("attachment") {
            decisionHandler(.download)
            return
        }
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    nonisolated func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        MainActor.assumeIsolated { self.attachDownload(download) }
    }

    nonisolated func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        MainActor.assumeIsolated { self.attachDownload(download) }
    }

    /// Adopt a WKDownload: become its delegate, keep it alive, and unblock any pending navigate()
    /// continuation (the "navigation" turned into a download).
    private func attachDownload(_ download: WKDownload) {
        download.delegate = self
        inflightDownloads[ObjectIdentifier(download)] = download
        isLoading = false
        if let cont = navigationContinuation {
            navigationContinuation = nil
            cont.resume()
        }
    }

    /// The WebContent process backing this tab was killed by the system (jetsam under memory pressure is
    /// the usual cause, and a backgrounded app is a prime target).
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            let url = self.currentURL.isEmpty ? nil : self.currentURL
            let tabId = self.tabIdProvider?()
            BrowserResourceMonitor.shared.webContentProcessDidTerminate(tabId: tabId, url: url)

            self.isLoading = false
            let error = NSError(
                domain: "BrowserUse",
                code: -3001,
                userInfo: [NSLocalizedDescriptionKey:
                    "The browser's web content process was terminated by the system "
                    + "(likely out of memory, or suspended in the background). Retry the action."]
            )
            self.loadError = WebLoadError(error: error, failedURL: self.lastRequestedURL)
            if let cont = self.navigationContinuation {
                self.navigationContinuation = nil
                cont.resume(throwing: error)
            }
        }
    }
}

// MARK: - WKDownloadDelegate

extension BrowserUseManager: WKDownloadDelegate {
    nonisolated func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        Task { @MainActor in
            guard let sid = self.sessionIdProvider?(), !sid.isEmpty else {
                logger.warning("Download rejected — no session id to resolve a destination")
                self.inflightDownloads.removeValue(forKey: ObjectIdentifier(download))
                completionHandler(nil)
                return
            }
            let dir = AIChatViewModel.psycheWorkspacePersistentDir(for: sid)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            var name = suggestedFilename.isEmpty ? "download" : suggestedFilename
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var dest = dir.appendingPathComponent(name)
            var counter = 1
            while FileManager.default.fileExists(atPath: dest.path) {
                name = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
                dest = dir.appendingPathComponent(name)
                counter += 1
            }

            let key = ObjectIdentifier(download)
            self.downloadDestinations[key] = dest
            self.downloadCenterIds[key] = BrowserDownloadCenter.shared.began(
                sessionId: sid, filename: name, progress: download.progress,
                onCancel: { [weak self, weak download] in
                    guard let self, let download else { return }
                    self.cancelDownload(download)
                })
            logger.info("⬇️ Download started: \(name) → session \(sid.prefix(8)) workspace")
            completionHandler(dest)
        }
    }

    nonisolated func downloadDidFinish(_ download: WKDownload) {
        Task { @MainActor in
            let key = ObjectIdentifier(download)
            self.inflightDownloads.removeValue(forKey: key)
            guard let dest = self.downloadDestinations.removeValue(forKey: key) else { return }
            let name = dest.lastPathComponent
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
            let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            if let entryId = self.downloadCenterIds.removeValue(forKey: key) {
                BrowserDownloadCenter.shared.finished(id: entryId, sizeText: sizeText)
            }
            logger.info("✅ Download finished: \(name) (\(sizeText))")
            if let sid = self.sessionIdProvider?(), !sid.isEmpty {
                self.notifySessionChat(
                    sid: sid,
                    text: "Downloaded \(name.middleTruncated()) (\(sizeText))",
                    icon: "checkmark.circle"
                )
            }
        }
    }

    nonisolated func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        Task { @MainActor in
            let key = ObjectIdentifier(download)
            self.inflightDownloads.removeValue(forKey: key)
            let dest = self.downloadDestinations.removeValue(forKey: key)
            let name = dest?.lastPathComponent ?? "file"
            if let entryId = self.downloadCenterIds.removeValue(forKey: key) {
                BrowserDownloadCenter.shared.failed(id: entryId, reason: error.localizedDescription)
            }
            if let dest { try? FileManager.default.removeItem(at: dest) }
            logger.error("Download failed: \(name) — \(error.localizedDescription)")
            if let sid = self.sessionIdProvider?(), !sid.isEmpty {
                self.notifySessionChat(sid: sid, text: "Download failed: \(name.middleTruncated()) — \(error.localizedDescription)", icon: "xmark.circle")
            }
        }
    }

    /// Post an ephemeral system-info notice into the owning session's chat.
    private func notifySessionChat(sid: String, text: String, icon: String) {
        ViewModelCache.shared.get(for: sid)?.appendSystemInfo(text, icon: icon)
    }

    /// User-initiated cancel (downloads panel).
    private func cancelDownload(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        inflightDownloads.removeValue(forKey: key)
        downloadCenterIds.removeValue(forKey: key)
        let dest = downloadDestinations.removeValue(forKey: key)
        download.cancel { _ in }
        if let dest {
            try? FileManager.default.removeItem(at: dest)
            logger.info("🛑 Download cancelled by user: \(dest.lastPathComponent) — partial file removed")
        }
    }
}

// MARK: - Intercepted JS dialogs (agent browser)

extension BrowserUseManager {
    /// Record a dialog that was answered with a default instead of shown.
    fileprivate func recordInterceptedDialog(kind: InterceptedDialog.Kind,
                                             message: String,
                                             defaultText: String?,
                                             defaultResponse: String) {
        if pendingDialogEvents.count >= Self.maxPendingDialogEvents {
            pendingDialogEvents.removeFirst()
            droppedDialogEvents += 1
        }
        pendingDialogEvents.append(InterceptedDialog(
            kind: kind,
            message: message,
            defaultText: defaultText,
            pageURL: currentURL.isEmpty ? nil : currentURL,
            defaultResponse: defaultResponse
        ))
        logger.info("[JSDialog] intercepted \(kind.rawValue) on \(self.currentURL) — answered \(defaultResponse)")
    }

    /// Drain the queue into a block of text for the model, or nil if empty.
    func drainInterceptedDialogReport() -> String? {
        guard !pendingDialogEvents.isEmpty else { return nil }
        let events = pendingDialogEvents
        let dropped = droppedDialogEvents
        pendingDialogEvents.removeAll()
        droppedDialogEvents = 0

        var lines: [String] = []
        for e in events {
            var line = "- \(e.kind.rawValue)(): \"\(e.message)\""
            if let d = e.defaultText, !d.isEmpty { line += " [default text: \"\(d)\"]" }
            if let u = e.pageURL { line += " on \(u)" }
            line += " — page received `\(e.defaultResponse)`"
            lines.append(line)
        }
        if dropped > 0 {
            lines.append("- (\(dropped) earlier dialog\(dropped == 1 ? "" : "s") dropped; only the most recent \(Self.maxPendingDialogEvents) are kept)")
        }

        let plural = events.count == 1 ? "a dialog" : "\(events.count) dialogs"
        return """
        [Browser Dialog Intercepted] The page tried to show \(plural), which was \
        NOT shown to the user — this is headless automation and cannot wait for \
        human input. The page was given the default response shown below and \
        continued running.
        \(lines.joined(separator: "\n"))
        If you need a different outcome, use execute_js to drive the page's \
        DOM/JS state directly instead of relying on native dialogs (for example \
        override window.confirm before triggering the action).

        [Original tool result below]

        """ + "\n"   // blank line so the original result starts cleanly below
    }
}

// MARK: - WKUIDelegate (target="_blank" / window.open)

extension BrowserUseManager: WKUIDelegate {
    /// Called on main thread by WebKit when window.open() / target="_blank" is triggered.
    @MainActor
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let url = navigationAction.request.url
        if let handler = self.newWindowHandler {
            return handler(configuration, url)
        }
        webView.load(navigationAction.request)
        return nil
    }

    nonisolated func webViewDidClose(_ webView: WKWebView) {
        Task { @MainActor in
            self.closeHandler?(webView)
        }
    }

    // MARK: JS dialogs — intercepted, never presented

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        recordInterceptedDialog(kind: .alert, message: message,
                                defaultText: nil, defaultResponse: "(dismissed)")
        completionHandler()
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        recordInterceptedDialog(kind: .confirm, message: message,
                                defaultText: nil, defaultResponse: "false")
        completionHandler(false)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        recordInterceptedDialog(kind: .prompt, message: prompt,
                                defaultText: defaultText, defaultResponse: "null")
        completionHandler(nil)
    }
}

