//
//  WebPreviewSheet.swift
//  Psyche
//

import SwiftUI
import UIKit
import WebKit

// MARK: - Shared WebView Holder (reused across sheet ↔ fullscreen)

/// Owns a single WKWebView and publishes its navigation state.
final class WebViewHolder: NSObject, ObservableObject {
    let webView: WKWebView
    @Published var pageTitle: String = ""
    @Published var currentURL: String = ""
    @Published var isLoading: Bool = false
    /// Non-nil when the current navigation failed (DNS/host/offline/timeout/TLS).
    @Published var loadError: WebLoadError?

    private var observations: [NSKeyValueObservation] = []

    /// Keep the per-view `psyche://` handler alive with the configuration that registered it.
    private let psycheSchemeHandler: PsycheURLSchemeHandler

    /// Pending navigation request - deferred until `startIfNeeded()` is called by the hosting SwiftUI view
    /// in `.onAppear`.
    private var pendingURL: URL?
    private var pendingLocalFile: Bool = false
    private var didStart: Bool = false
    private var windowWaitRetries: Int = 0

    init(url: URL, localFile: Bool, sessionId: String? = nil) {
        let config = WKWebViewConfiguration()
        config.processPool = BrowserUseManager.sharedProcessPool
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.isElementFullscreenEnabled = true
        let handler = PsycheURLSchemeHandler(sessionId: sessionId)
        self.psycheSchemeHandler = handler
        config.setURLSchemeHandler(handler, forURLScheme: "psyche")

        config.userContentController.addUserScript(BrowserUseManager.printBridgeScript())

        if localFile {
            let prefs = config.preferences
            SafeKVCSetTrue.apply(prefs, key: "allowFileAccessFromFileURLs")
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.allowsBackForwardNavigationGestures = true

        super.init()

        webView.navigationDelegate = self

        webView.uiDelegate = self

        config.userContentController.add(
            WeakScriptMessageHandler(self),
            name: BrowserUseManager.printMessageHandlerName
        )

        if !localFile {
            let defaults = UserDefaults.standard
            let profile: UserAgentProfile = {
                if let raw = defaults.string(forKey: "BrowserUserAgentProfile"),
                   let p = UserAgentProfile(rawValue: raw) { return p }
                return .mobileSafari
            }()
            let ua: String? = {
                if profile == .custom {
                    let custom = defaults.string(forKey: "BrowserCustomUserAgentString") ?? ""
                    return custom.isEmpty ? nil : custom
                }
                return profile.userAgentString
            }()
            if let ua {
                webView.customUserAgent = ua
            }
        }

        observations = [
            webView.observe(\.title) { [weak self] wv, _ in
                DispatchQueue.main.async {
                    if let t = wv.title, !t.isEmpty { self?.pageTitle = t }
                }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                DispatchQueue.main.async {
                    self?.currentURL = wv.url?.absoluteString ?? ""
                }
            },
            webView.observe(\.isLoading) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.isLoading = wv.isLoading }
            }
        ]

        pendingURL = url
        pendingLocalFile = localFile
    }

    /// Start the deferred navigation.
    func startIfNeeded() {
        guard !didStart, let url = pendingURL else { return }
        if webView.window != nil {
            didStart = true
            performLoad(url: url)
            return
        }
        windowWaitRetries += 1
        if windowWaitRetries > 40 {
            didStart = true
            performLoad(url: url)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.startIfNeeded()
        }
    }

    private func performLoad(url: URL) {
        loadError = nil
        if pendingLocalFile {
            loadLocalFileBypassingCache(url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    /// Retry the URL that failed (or reload current).
    func retryFailedLoad() {
        loadError = nil
        if let failed = pendingURL {
            performLoad(url: failed)
        } else {
            webView.reload()
        }
    }

    /// Load a local file while bypassing WebKit's cache.
    private func loadLocalFileBypassingCache(_ url: URL) {
        let readAccess = url.deletingLastPathComponent()
        if #available(iOS 15.0, *) {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            webView.loadFileRequest(req, allowingReadAccessTo: readAccess)
        } else {
            webView.loadFileURL(url, allowingReadAccessTo: readAccess)
        }
    }

    func reload() { loadError = nil; webView.reload() }
    func stopLoading() { webView.stopLoading() }

    /// Toggle desktop-mode UA for this preview session only.
    func setDesktopMode(_ enabled: Bool) {
        if enabled {
            webView.customUserAgent = UserAgentProfile.desktopSafari.userAgentString
        } else {
            let defaults = UserDefaults.standard
            let profile: UserAgentProfile = {
                if let raw = defaults.string(forKey: "BrowserUserAgentProfile"),
                   let p = UserAgentProfile(rawValue: raw) { return p }
                return .mobileSafari
            }()
            if profile == .custom {
                let custom = defaults.string(forKey: "BrowserCustomUserAgentString") ?? ""
                webView.customUserAgent = custom.isEmpty ? nil : custom
            } else {
                webView.customUserAgent = profile.userAgentString
            }
        }
        webView.reload()
    }
}

// MARK: - window.print() bridge

extension WebViewHolder {
    /// Present the system print dialog for the current page.
    func printPage() {
        PrintHelper.printWebView(webView, jobName: pageTitle)
    }
}

extension WebViewHolder: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == BrowserUseManager.printMessageHandlerName else { return }
        printPage()
    }
}

// MARK: - Shared "More" menu

/// The "..." menu shared between the sheet and fullscreen previews.
struct WebPreviewMoreMenu: View {
    let url: URL
    @ObservedObject var holder: WebViewHolder
    let allowOpenInSafari: Bool
    @Binding var desktopMode: Bool
    @Binding var showShareSheet: Bool
    /// When non-nil, the menu shows an "Expand" entry that calls this.
    var onExpand: (() -> Void)? = nil
    /// Inverse of `onExpand` - fullscreen preview wires it up to return to the sheet presentation.
    var onCollapse: (() -> Void)? = nil
    /// Only the psyche:// HTML preview wires this up - it triggers the existing `WebAppAddToHomeSheet`
    /// flow.
    var onAddToHomeScreen: (() -> Void)? = nil

    var body: some View {
        Menu {
            if holder.isLoading {
                Button {
                    holder.stopLoading()
                } label: {
                    PsycheLabel(AppLocalized("Stop"), icon: .closeCircle)
                }
            } else {
                Button {
                    holder.reload()
                } label: {
                    PsycheLabel(AppLocalized("Reload"), icon: .refresh)
                }
            }
            if let onExpand {
                Button {
                    onExpand()
                } label: {
                    PsycheLabel(AppLocalized("Fullscreen"), icon: .expand)
                }
            }
            if let onCollapse {
                Button {
                    onCollapse()
                } label: {
                    PsycheLabel(AppLocalized("Exit Fullscreen"), icon: .collapse)
                }
            }
            if let onAddToHomeScreen {
                Button {
                    onAddToHomeScreen()
                } label: {
                    PsycheLabel(AppLocalized("Add to Home Screen"), systemName: "rectangle.stack.badge.plus")
                }
            }
            Button {
                desktopMode.toggle()
                holder.setDesktopMode(desktopMode)
            } label: {
                if desktopMode {
                    PsycheLabel(AppLocalized("Request Mobile Site"), icon: .phone)
                } else {
                    PsycheLabel(AppLocalized("Request Desktop Site"), icon: .monitor)
                }
            }
            if allowOpenInSafari {
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    PsycheLabel(AppLocalized("Open in Safari"), icon: .navOpenBrowser)
                }
            }
            Button {
                holder.printPage()
            } label: {
                PsycheLabel(AppLocalized("Print"), systemName: "printer")
            }
            Button {
                showShareSheet = true
            } label: {
                PsycheLabel(AppLocalized("Share"), icon: .share)
            }
            Button {
                UIPasteboard.general.string = url.absoluteString
            } label: {
                PsycheLabel(AppLocalized("Copy Link"), icon: .copy)
            }
        } label: {
            PsycheIconView(systemName: "ellipsis.circle")
        }
    }
}

// MARK: - Navigation delegate (scheme hand-off + error capture)

extension WebViewHolder: WKNavigationDelegate {
    /// Prevents non-http schemes from loading inside the webview.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "file"].contains(scheme) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if loadError != nil { loadError = nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        loadError = WebLoadError(error: error, failedURL: pendingURL)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = WebLoadError(error: error, failedURL: pendingURL)
    }
}

// MARK: - JS dialogs (alert / confirm / prompt)

/// Presents real system dialogs for the page's `alert()` / `confirm()` / `prompt()`.
extension WebViewHolder: WKUIDelegate {
    /// Single-shot wrapper around a WebKit completion handler.
    private final class DialogReply<T> {
        private let lock = NSLock()
        private var handler: ((T) -> Void)?
        init(_ handler: @escaping (T) -> Void) { self.handler = handler }
        func send(_ value: T) {
            lock.lock()
            let h = handler
            handler = nil
            lock.unlock()
            h?(value)
        }
    }

    /// The controller to present from: the one actually hosting this webview, walked up to its topmost
    /// presented descendant.
    private func dialogPresenter() -> UIViewController? {
        var responder: UIResponder? = webView
        var owner: UIViewController?
        while let r = responder {
            if let vc = r as? UIViewController { owner = vc; break }
            responder = r.next
        }
        if owner == nil {
            owner = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first?.rootViewController
        }
        guard var top = owner else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// Dialog title: the page title when there is one, else the host.
    private var dialogTitle: String {
        if !pageTitle.isEmpty { return pageTitle }
        if let host = webView.url?.host, !host.isEmpty { return host }
        return ""
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let reply = DialogReply<Void> { completionHandler() }
        guard let presenter = dialogPresenter() else { reply.send(()); return }

        let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            reply.send(())
        })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let reply = DialogReply<Bool>(completionHandler)
        guard let presenter = dialogPresenter() else { reply.send(false); return }

        let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            reply.send(false)
        })
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            reply.send(true)
        })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let reply = DialogReply<String?>(completionHandler)
        guard let presenter = dialogPresenter() else { reply.send(nil); return }

        let alert = UIAlertController(title: dialogTitle, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            reply.send(nil)
        })
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak alert] _ in
            reply.send(alert?.textFields?.first?.text ?? "")
        })
        presenter.present(alert, animated: true)
    }
}

/// Thin representable that places an existing WKWebView into SwiftUI without re-creating it.
struct ReusableWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Sheet dismiss arbitration (gesture layer, synchronous)

/// Arbitrates the system sheet's interactive-dismiss pan against the WKWebView's page content AT THE
/// GESTURE RECOGNITION LAYER - synchronously, in the same runloop, with no SwiftUI round-trip.
final class SheetDismissArbiter: NSObject, UIGestureRecognizerDelegate {
    private weak var webView: WKWebView?
    private weak var dismissPan: UIPanGestureRecognizer?
    private weak var originalDelegate: UIGestureRecognizerDelegate?
    private var retries = 0

    func attach(to webView: WKWebView) {
        self.webView = webView
        installIfPossible()
    }

    func detach() {
        if let dismissPan, dismissPan.delegate === self {
            dismissPan.delegate = originalDelegate
        }
        dismissPan = nil
        originalDelegate = nil
        webView = nil
        retries = 0
    }

    /// The sheet's dismiss pan only exists once the presentation is on-window.
    private func installIfPossible() {
        guard dismissPan == nil, let webView else { return }
        if let pan = Self.findSheetDismissPan(from: webView) {
            originalDelegate = pan.delegate
            pan.delegate = self
            dismissPan = pan
            return
        }
        retries += 1
        if retries > 40 { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.installIfPossible()
        }
    }

    /// Walk from the web view up to the window, collecting pan recognizers on ancestor views, and pick the
    /// one owned by the sheet presentation machinery.
    private static func findSheetDismissPan(from webView: WKWebView) -> UIPanGestureRecognizer? {
        let scrollPan = webView.scrollView.panGestureRecognizer
        var node: UIView? = webView.superview
        while let view = node {
            let hostName = String(describing: type(of: view))
            for gr in view.gestureRecognizers ?? [] {
                guard let pan = gr as? UIPanGestureRecognizer, pan !== scrollPan else { continue }
                let delegateName = pan.delegate.map { String(describing: type(of: $0)) } ?? ""
                let panDesc = pan.description
                let looksSheet =
                    delegateName.contains("Sheet") || delegateName.contains("Dismiss")
                    || panDesc.contains("Sheet") || panDesc.contains("Dismiss")
                    || hostName.contains("Sheet") || hostName.contains("Dimming")
                if looksSheet { return pan }
            }
            node = view.superview
        }
        return nil
    }

    // MARK: UIGestureRecognizerDelegate (chained to originalDelegate)

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === dismissPan, let webView {
            let loc = gestureRecognizer.location(in: webView)
            if webView.bounds.contains(loc) {
                return false
            }
        }
        if let originalDelegate,
           originalDelegate.responds(to: #selector(UIGestureRecognizerDelegate.gestureRecognizerShouldBegin(_:))) {
            return originalDelegate.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRecognizeSimultaneouslyWith: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRequireFailureOf: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: other) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
    }
}

/// Installs a `SheetDismissArbiter` on the shared WKWebView's sheet dismiss pan.
struct WebViewDismissArbiterGate: UIViewRepresentable {
    let webView: WKWebView

    func makeCoordinator() -> SheetDismissArbiter { SheetDismissArbiter() }

    func makeUIView(context: Context) -> UIView {
        context.coordinator.attach(to: webView)
        return UIView(frame: .zero)
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.attach(to: webView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: SheetDismissArbiter) {
        coordinator.detach()
    }
}

// MARK: - Safari-style Full-Screen Web Preview

/// Pure immersive fullscreen preview - no chrome at all.
struct PsycheSafariView: View {
    @StateObject private var holder: WebViewHolder
    let shareURL: URL
    let isLocalFile: Bool
    let onCollapse: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0

    @State private var showShareSheet: Bool = false

    init(url: URL, localFile: Bool, sessionId: String? = nil, onCollapse: (() -> Void)? = nil) {
        _holder = StateObject(wrappedValue: WebViewHolder(url: url, localFile: localFile, sessionId: sessionId))
        self.shareURL = url
        self.isLocalFile = localFile
        self.onCollapse = onCollapse
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ReusableWebView(webView: holder.webView)
                .onAppear {
                    holder.startIfNeeded()
                    holder.webView.scrollView.contentInsetAdjustmentBehavior = .never
                    holder.webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
                }
                .onDisappear {
                    holder.webView.scrollView.contentInsetAdjustmentBehavior = .automatic
                    holder.webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = true
                }
                .ignoresSafeArea()

            if let err = holder.loadError {
                WebLoadErrorOverlay(error: err) { holder.retryFailedLoad() }
                    .ignoresSafeArea()
            }

            menuButton
                .padding(.trailing, 18)
                .padding(.bottom, 18)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .sheet(isPresented: $showShareSheet) {
            PsycheShareSheet(url: shareURL)
        }
    }

    @ViewBuilder
    private var menuButton: some View {
        Menu {
            if onCollapse != nil {
                Button {
                    exitFullscreen(returnToSheet: true)
                } label: {
                    PsycheLabel(AppLocalized("Exit Fullscreen"), icon: .collapse)
                }
            }
            Button {
                reload()
            } label: {
                PsycheLabel(AppLocalized("Reload"), icon: .refresh)
            }
            Button {
                holder.printPage()
            } label: {
                PsycheLabel(AppLocalized("Print"), icon: .printer)
            }
            Button {
                showShareSheet = true
            } label: {
                PsycheLabel(AppLocalized("Share"), icon: .share)
            }
            Divider()
            Button(role: .destructive) {
                exitFullscreen(returnToSheet: false)
            } label: {
                PsycheLabel(AppLocalized("Close"), icon: .close)
            }
        } label: {
            PsycheIconView(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
        }
        .accessibilityLabel("More")
    }

    private func reload() {
        if let url = holder.webView.url ?? URL(string: shareURL.absoluteString) {
            if isLocalFile && url.isFileURL {
                if #available(iOS 15.0, *) {
                    var req = URLRequest(url: url)
                    req.cachePolicy = .reloadIgnoringLocalCacheData
                    holder.webView.loadFileRequest(req, allowingReadAccessTo: url.deletingLastPathComponent())
                } else {
                    holder.webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                }
            } else {
                holder.webView.reload()
            }
        }
    }

    private func exitFullscreen(returnToSheet: Bool) {
        if returnToSheet, let onCollapse {
            onCollapse()
        } else {
            dismiss()
        }
    }
}

// MARK: - Sheet Link Preview

struct PsycheLinkPreviewView: View {
    let url: URL
    let browserPool: BrowserTabPool?
    var onExpand: ((WebViewHolder) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @StateObject private var holder: WebViewHolder
    @State private var showShareSheet = false
    @State private var desktopMode: Bool = false

    init(url: URL, browserPool: BrowserTabPool?, sessionId: String? = nil, onExpand: ((WebViewHolder) -> Void)? = nil) {
        self.url = url
        self.browserPool = browserPool
        self.onExpand = onExpand
        _holder = StateObject(wrappedValue: WebViewHolder(url: url, localFile: false, sessionId: sessionId))
    }

    var body: some View {
        NavigationStack {
            ReusableWebView(webView: holder.webView)
                .background(
                    WebViewDismissArbiterGate(webView: holder.webView)
                        .frame(width: 0, height: 0)
                )
                .overlay {
                    if let err = holder.loadError {
                        WebLoadErrorOverlay(error: err) { holder.retryFailedLoad() }
                    }
                }
                .onAppear { holder.startIfNeeded() }
                .ignoresSafeArea(.keyboard)
                .navigationTitle(holder.pageTitle.isEmpty ? (url.host ?? url.absoluteString) : holder.pageTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            PsycheIconView(systemName: "xmark")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        WebPreviewMoreMenu(
                            url: url,
                            holder: holder,
                            allowOpenInSafari: true,
                            desktopMode: $desktopMode,
                            showShareSheet: $showShareSheet,
                            onExpand: { onExpand?(holder) }
                        )
                    }
                }
        }
        .presentationDetents([.large])
        .modifier(WideSheetSizingModifier())
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .sheet(isPresented: $showShareSheet) {
            PsycheShareSheet(url: url)
        }
    }
}
