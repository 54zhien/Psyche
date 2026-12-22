import Foundation
import WebKit
import UIKit
import os.log

// MARK: - WeakScriptMessageHandler

/// Forwards script messages to a target without retaining it.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - WKScriptMessageHandler (window.print bridge)

extension BrowserUseManager: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        guard message.name == Self.printMessageHandlerName else { return }
        presentPrintDialog()
    }
}

// MARK: - PsycheURLSchemeHandler

/// Handles `psyche://` URLs in WKWebView by resolving them to local files.
final class PsycheURLSchemeHandler: NSObject, WKURLSchemeHandler {
    let browserUseLogger = AppLogger(category: "PsycheScheme")

    /// The session this handler may read. `nil` means "no session scope": only explicitly whitelisted
    /// global hosts would resolve, and this handler has none - an unbound handler serves nothing.
    let lock = NSLock()
    private var _sessionId: String?
    var sessionId: String? {
        get { lock.lock(); defer { lock.unlock() }; return _sessionId }
        set { lock.lock(); _sessionId = newValue; lock.unlock() }
    }

    /// Browser tabs learn their session after construction (BrowserTabPool wires `sessionIdProvider`), so
    /// the handler asks this every request.
    var sessionIdProvider: (() -> String?)?

    init(sessionId: String? = nil) {
        self._sessionId = sessionId
        super.init()
    }

    func setSessionIdProvider(_ provider: @escaping () -> String?) {
        lock.lock(); sessionIdProvider = provider; lock.unlock()
    }

    private func currentSessionId() -> String? {
        lock.lock(); let provider = sessionIdProvider; lock.unlock()
        return provider?() ?? sessionId
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let url = urlSchemeTask.request.url!
        browserUseLogger.info("[PsycheScheme] start \(url.absoluteString)")

        guard let sessionId = currentSessionId(),
              let fileURL = AIChatViewModel.resolvePsycheURL(
                url,
                sessionId: sessionId,
                allowActiveSessionFallback: false,
                allowGlobalDirs: false,
                allowCrossSessionFallback: false
              ) else {
            browserUseLogger.warning("[PsycheScheme] not found in scope: \(url.absoluteString)")
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            browserUseLogger.warning("[PsycheScheme] read failed: \(fileURL.path)")
            urlSchemeTask.didFailWithError(URLError(.cannotOpenFile))
            return
        }

        let mimeType = Self.mimeType(for: fileURL.pathExtension)
        let contentType = mimeType.hasPrefix("text/") ? "\(mimeType); charset=utf-8" : mimeType
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": contentType,
                "Content-Length": "\(data.count)"
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
        browserUseLogger.info("[PsycheScheme] served \(url.absoluteString) → \(fileURL.lastPathComponent) (\(data.count) bytes, \(mimeType))")
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html"
        case "css":         return "text/css"
        case "js":          return "application/javascript"
        case "json":        return "application/json"
        case "xml":         return "application/xml"
        case "svg":         return "image/svg+xml"
        case "png":         return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif":         return "image/gif"
        case "webp":        return "image/webp"
        case "ico":         return "image/x-icon"
        case "pdf":         return "application/pdf"
        case "mp3":         return "audio/mpeg"
        case "mp4":         return "video/mp4"
        case "webm":        return "video/webm"
        case "woff":        return "font/woff"
        case "woff2":       return "font/woff2"
        case "ttf":         return "font/ttf"
        case "txt", "log":  return "text/plain"
        case "md":          return "text/markdown"
        case "csv":         return "text/csv"
        case "wasm":        return "application/wasm"
        default:            return "application/octet-stream"
        }
    }
}

// MARK: - BrowserDownloadCenter

/// Session-scoped registry of native browser (WKDownload) file downloads.
@MainActor
final class BrowserDownloadCenter: ObservableObject {

    static let shared = BrowserDownloadCenter()

    enum DownloadState: Equatable {
        case downloading
        case completed(sizeText: String)
        case failed(reason: String)
    }

    struct Entry: Identifiable {
        let id: UUID
        let sessionId: String
        let filename: String
        /// The WKDownload's own NSProgress - KVO-observable for live UI.
        let progress: Progress
        var state: DownloadState
        /// When the download started - the panel lists newest first.
        let startedAt: Date
        /// The user has viewed this entry in the downloads panel.
        var seen: Bool = false
        /// Cancels the underlying WKDownload (wired by BrowserUseManager).
        let onCancel: (() -> Void)?
    }

    @Published private(set) var entries: [Entry] = []

    /// Agent-facing event lines not yet delivered in a browser_use tool result, per session.
    private var pendingAgentEvents: [String: [(filename: String, line: String)]] = [:]

    func downloads(for sessionId: String) -> [Entry] {
        entries.filter { $0.sessionId == sessionId }
    }

    /// Floating-button badge: in-flight downloads plus terminal entries the user hasn't viewed in the panel
    /// yet. 0 ⇒ the button is hidden.
    func badgeCount(for sessionId: String) -> Int {
        downloads(for: sessionId).filter { $0.state == .downloading || !$0.seen }.count
    }

    func began(sessionId: String, filename: String, progress: Progress,
               onCancel: (() -> Void)? = nil) -> UUID {
        let id = UUID()
        entries.append(Entry(id: id, sessionId: sessionId, filename: filename,
                             progress: progress, state: .downloading,
                             startedAt: Date(), onCancel: onCancel))
        queueAgentEvent(sessionId: sessionId, filename: filename,
                        line: "\(filename): download started → saving to psyche://workspace/\(filename)")
        return id
    }

    func finished(id: UUID, sizeText: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].state = .completed(sizeText: sizeText)
        entries[idx].seen = false
        let e = entries[idx]
        queueAgentEvent(sessionId: e.sessionId, filename: e.filename,
                        line: "\(e.filename): download COMPLETED (\(sizeText)) → psyche://workspace/\(e.filename) (shell path: /var/psyche/workspace/\(e.filename))")
    }

    func failed(id: UUID, reason: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].state = .failed(reason: reason)
        entries[idx].seen = false
        let e = entries[idx]
        queueAgentEvent(sessionId: e.sessionId, filename: e.filename,
                        line: "\(e.filename): download FAILED — \(reason)")
    }

    /// User-initiated cancel from the downloads panel.
    func cancel(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }),
              entries[idx].state == .downloading else { return }
        entries[idx].onCancel?()
        entries[idx].state = .failed(reason: AppLocalized("Cancelled", comment: "Download cancelled by user"))
        entries[idx].seen = true
        let e = entries[idx]
        queueAgentEvent(sessionId: e.sessionId, filename: e.filename,
                        line: "\(e.filename): download CANCELLED by the user — the partial file was removed. Do not assume this file exists.")
    }

    func dismiss(id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Panel-open: everything currently listed has been viewed (clears the badge).
    func markAllSeen(for sessionId: String) {
        for idx in entries.indices where entries[idx].sessionId == sessionId {
            entries[idx].seen = true
        }
    }

    /// Panel "Clear" action: removes every finished record (completed AND failed); in-flight downloads are
    /// untouched.
    func clearFinished(for sessionId: String) {
        entries.removeAll { $0.sessionId == sessionId && $0.state != .downloading }
    }

    /// Consumes queued events and snapshots in-flight progress into a block the browser_use tool result
    /// appends for the LLM.
    func agentReport(for sessionId: String) -> String? {
        let events = pendingAgentEvents.removeValue(forKey: sessionId) ?? []
        let inflight = downloads(for: sessionId).filter { $0.state == .downloading }
        let inflightNames = Set(inflight.map(\.filename))

        var lines: [String] = inflight.map { e in
            let p = e.progress
            let pct = p.totalUnitCount > 0 ? "\(Int(p.fractionCompleted * 100))%" : "…"
            let done = ByteCountFormatter.string(fromByteCount: p.completedUnitCount, countStyle: .file)
            let total = p.totalUnitCount > 0
                ? ByteCountFormatter.string(fromByteCount: p.totalUnitCount, countStyle: .file) : "?"
            return "\(e.filename): downloading \(pct) (\(done) / \(total)) → saving to psyche://workspace/\(e.filename)"
        }
        lines += events.filter { !inflightNames.contains($0.filename) }.map(\.line)
        guard !lines.isEmpty else { return nil }

        return "[browser_downloads] The browser is handling file download(s) NATIVELY "
            + "(triggered by page navigation/click, saved into this session's workspace):\n"
            + lines.map { "- \($0)" }.joined(separator: "\n")
            + "\nDo NOT re-download these files with curl/wget in shell_execute. "
            + "Completed files are already fully saved at the given path; for in-progress "
            + "downloads, wait and check again (e.g. via a later browser_use call or "
            + "shell `ls -l /var/psyche/workspace/`) instead of downloading in parallel."
    }

    private func queueAgentEvent(sessionId: String, filename: String, line: String) {
        var list = pendingAgentEvents[sessionId] ?? []
        list.removeAll { $0.filename == filename }
        list.append((filename: filename, line: line))
        pendingAgentEvents[sessionId] = list
    }
}

// MARK: - Middle-truncation helper

extension String {
    /// Head…tail truncation for long filenames in space-constrained text (chat notices, logs) - mirrors the
    /// Files-app look where the extension stays visible: "com.tigerbrokers.stock-9.5.8.1-APK4….8.1.apk".
    func middleTruncated(head: Int = 22, tail: Int = 10) -> String {
        guard count > head + tail + 1 else { return self }
        return "\(prefix(head))…\(suffix(tail))"
    }
}
