import SwiftUI
import UIKit
import WebKit

private let webAppWebLogger = AppLogger(category: "WebAppWeb")

/// Fullscreen, immersive WKWebView host that renders one WebAppShortcut.
final class WebAppWebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let shortcut: WebAppShortcut
    private let resolved: WebAppPathResolver.Resolved
    private var webView: WKWebView!
    private var dismissEdgeRecognizer: UIScreenEdgePanGestureRecognizer!

    init(shortcut: WebAppShortcut, resolved: WebAppPathResolver.Resolved) {
        self.shortcut = shortcut
        self.resolved = resolved
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let cfg = WKWebViewConfiguration()
        if #available(iOS 17.0, *) {
            cfg.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: shortcut.id) ?? UUID())
        } else {
            cfg.websiteDataStore = .default()
        }
        cfg.suppressesIncrementalRendering = false
        cfg.allowsInlineMediaPlayback = true
        if #available(iOS 14.0, *) {
            cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        }

        let wv = WKWebView(frame: view.bounds, configuration: cfg)
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        wv.allowsBackForwardNavigationGestures = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: view.topAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        webView = wv

        let r = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgePanned(_:)))
        r.edges = .left
        view.addGestureRecognizer(r)
        dismissEdgeRecognizer = r

        installMenuButton()

        webAppWebLogger.info("loading shortcut id=\(shortcut.id.prefix(8)) scope=\(shortcut.pathScope.rawValue) htmlURL=\(resolved.htmlURL.lastPathComponent) readRoot=\(resolved.readAccessRoot.lastPathComponent)")
        webView.loadFileURL(resolved.htmlURL, allowingReadAccessTo: resolved.readAccessRoot)
    }

    @objc private func edgePanned(_ r: UIScreenEdgePanGestureRecognizer) {
        guard r.state == .recognized else { return }
        dismiss(animated: true)
    }

    // MARK: - Floating menu

    private func installMenuButton() {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.3
        container.layer.shadowRadius = 12
        container.layer.shadowOffset = CGSize(width: 0, height: 4)

        let bg = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.isUserInteractionEnabled = false
        bg.layer.cornerRadius = 22
        bg.layer.masksToBounds = true
        bg.layer.borderWidth = 0.5
        bg.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor

        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        let glyph = PsycheIcon.ellipsis.uiImage(pointSize: 20)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        button.setImage(glyph, for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.adjustsImageWhenHighlighted = false
        button.accessibilityLabel = NSLocalizedString("More", comment: "")
        button.backgroundColor = .clear
        button.menu = makeMenu()
        button.showsMenuAsPrimaryAction = true

        container.addSubview(bg)
        container.addSubview(button)
        view.addSubview(container)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 44),
            container.heightAnchor.constraint(equalToConstant: 44),
            container.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -18),
            container.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),

            bg.topAnchor.constraint(equalTo: container.topAnchor),
            bg.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bg.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            button.topAnchor.constraint(equalTo: container.topAnchor),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    private func makeMenu() -> UIMenu {
        let reload = UIAction(title: NSLocalizedString("Reload", comment: ""),
                              image: PsycheIcon.refresh.uiImage()) { [weak self] _ in
            self?.reload()
        }
        let share = UIAction(title: NSLocalizedString("Share", comment: ""),
                             image: PsycheIcon.share.uiImage()) { [weak self] _ in
            self?.share()
        }
        let close = UIAction(title: NSLocalizedString("Close", comment: ""),
                             image: PsycheIcon.close.uiImage(),
                             attributes: .destructive) { [weak self] _ in
            self?.dismiss(animated: true)
        }
        return UIMenu(children: [reload, share, close])
    }

    private func reload() {
        if resolved.htmlURL.isFileURL {
            webView.loadFileURL(resolved.htmlURL,
                                allowingReadAccessTo: resolved.readAccessRoot)
        } else {
            webView.reload()
        }
    }

    private func share() {
        let sheet = UIActivityViewController(activityItems: [resolved.htmlURL],
                                             applicationActivities: nil)
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.maxX - 40,
                                    y: view.bounds.maxY - 40,
                                    width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if scheme == "file" {
            let target = url.standardizedFileURL.path
            let root = resolved.readAccessRoot.standardizedFileURL.path
            if target.hasPrefix(root + "/") || target == root || target.hasPrefix(root) {
                decisionHandler(.allow)
                return
            }
            webAppWebLogger.warning("blocking file:// nav outside scope target=\(target) root=\(root)")
            decisionHandler(.cancel)
            return
        }
        webAppWebLogger.info("blocking external nav scheme=\(scheme) url=\(url.absoluteString.prefix(120))")
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webAppWebLogger.error("didFail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webAppWebLogger.error("didFailProvisional: \(error.localizedDescription)")
    }

    // MARK: - WKUIDelegate

    /// Block window.open / target="_blank" - they would route to the host browser.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        return nil
    }
}

// MARK: - SwiftUI Bridge

/// SwiftUI wrapper presented full-screen.
struct WebAppWebViewScreen: UIViewControllerRepresentable {
    let shortcut: WebAppShortcut
    let resolved: WebAppPathResolver.Resolved

    func makeUIViewController(context: Context) -> WebAppWebViewController {
        WebAppWebViewController(shortcut: shortcut, resolved: resolved)
    }

    func updateUIViewController(_ uiViewController: WebAppWebViewController, context: Context) {
    }
}
