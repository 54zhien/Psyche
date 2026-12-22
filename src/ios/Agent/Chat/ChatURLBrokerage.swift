import AVFoundation
import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Speech Finished Delegate

/// Restarts silent audio keep-alive after TTS finishes speaking, so the background audio session stays
/// active between utterances.
final class SpeechFinishedDelegate: NSObject, AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            let mgr = BackgroundKeepAliveManager.shared
            if mgr.backgroundSpeakEnabled && mgr.isActive {
                mgr.evaluateSilentAudioFromDelegate()
            }
        }
    }
}

// MARK: - Psyche URL Capture Broker

/// Shared broker for URLs captured from shell tool stdout via the OSC PsycheOpenURL marker (emitted by
/// /usr/local/bin/psyche-open).
@MainActor
final class PsycheOpenURLBroker: ObservableObject {
    static let shared = PsycheOpenURLBroker()
    @Published var pendingURL: URL?
    /// True while `ToolLiveSheet` is on-screen.
    @Published var toolSheetVisible: Bool = false
    /// True while the full-screen interactive iSH terminal (`ISHTerminalView` under `.fullScreenCover`) is
    /// on-screen.
    @Published var terminalVisible: Bool = false
    private init() {}

    func offer(_ url: URL) { pendingURL = url }
    func consume() { pendingURL = nil }

    /// Schemes that `psyche-open` may emit and that the host knows how to route. `http`/`https`/`about` →
    /// WKWebView preview, `psyche` → built-in file preview via `handlePsycheURLTap`.
    nonisolated static func isSupportedScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return s == "http" || s == "https" || s == "about" || s == "psyche"
    }

    /// True for schemes that render as an in-chat WKWebView (safariURL / ToolLiveSheet.linkPreviewURL).
    nonisolated static func isWebScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return s == "http" || s == "https" || s == "about"
    }
}

// MARK: - Psyche URL Marker Parser

/// Recognises the OSC 1337 `PsycheOpenURL` escape sequence emitted by the rootfs shim at
/// `/usr/local/bin/psyche-open` (see default_mount).
enum PsycheURLMarker {
    /// ESC ] 1337 ; PsycheOpenURL = ...
    static let pattern = "\u{1B}\\]1337;PsycheOpenURL=([^\u{07}\u{1B}]*)(?:\u{07}|\u{1B}\\\\)"

    /// Returns (cleaned text with markers removed, captured URL strings).
    static func extract(from text: String) -> (cleaned: String, urls: [String]) {
        guard text.contains("PsycheOpenURL="),
              let regex = try? NSRegularExpression(pattern: pattern) else {
            return (text, [])
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: text, range: range)
        guard !matches.isEmpty else { return (text, []) }

        var urls: [String] = []
        var cleaned = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                cleaned += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            if m.numberOfRanges >= 2 {
                let urlRange = m.range(at: 1)
                if urlRange.location != NSNotFound {
                    urls.append(ns.substring(with: urlRange))
                }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            cleaned += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return (cleaned, urls)
    }
}
