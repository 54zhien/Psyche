import Combine
import SwiftUI
import Pow
import UIKit
import WebKit

//
//  ToolLiveSheet.swift
//  PsycheApp
//
//  Expandable live tool preview — the floating toolbar above the input
//  bar plus the full-screen sheet that shows tool arguments, streaming
//  shell output, file edits/writes, browser snapshots, memory edits and
//  image tools with full scrubbing and zoom. Extracted from
//  AIChatView.swift so the chat view can focus on message layout.
//

import Combine
import SwiftUI
import UIKit
import WebKit

/// Detects http(s) URLs in a line of shell output and returns an
/// AttributedString with each URL marked as a `.link` plus single
/// underline. Tapping one routes through the SwiftUI `\.openURL`
/// environment — callers override that to present PsycheLinkPreviewView.
///
/// Uses NSDataDetector (the same engine UITextView uses for its built-in
/// link detection) so it handles URLs with or without surrounding
/// punctuation, trailing commas, etc.
private let _shellURLDetector: NSDataDetector? = {
    try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}()

/// Maximum characters allowed on a single rendered line. CoreText's glyph
/// fallback loop is super-linear in line length, so one pathological line
/// (e.g. `cat`-ing a minified file or a binary) can hang the main thread
/// long enough to trip the 10s scene-update watchdog (0x8BADF00D).
private let _maxRenderedLineLength = 2000

/// Strips ANSI CSI/OSC escape sequences and replaces control characters
/// (except `\n` and `\t`) with U+FFFD. Also hard-wraps any line longer
/// than `_maxRenderedLineLength` so per-line layout stays bounded.
///
/// Shell tool output can legitimately contain ANSI color codes, NUL bytes,
/// partial UTF-8 and absurdly long single lines — feeding that directly
/// into `Text` / `NSAttributedString` can hang CoreText for many seconds.
func sanitizeForDisplay(_ text: String) -> String {
    guard !text.isEmpty else { return text }

    var out = String()
    out.reserveCapacity(text.count)
    var i = text.unicodeScalars.startIndex
    let end = text.unicodeScalars.endIndex
    let scalars = text.unicodeScalars

    while i < end {
        let s = scalars[i]
        let v = s.value

        // ANSI escape: ESC (0x1B) followed by either '[' (CSI) or ']' (OSC)
        // or a single-char sequence. Swallow the whole thing.
        if v == 0x1B {
            let next = scalars.index(after: i)
            if next < end {
                let n = scalars[next].value
                if n == 0x5B { // '[' — CSI: ESC [ ... final-byte (0x40..0x7E)
                    var j = scalars.index(after: next)
                    while j < end {
                        let c = scalars[j].value
                        j = scalars.index(after: j)
                        if c >= 0x40 && c <= 0x7E { break }
                    }
                    i = j
                    continue
                } else if n == 0x5D { // ']' — OSC: ESC ] ... BEL or ESC \
                    var j = scalars.index(after: next)
                    while j < end {
                        let c = scalars[j].value
                        if c == 0x07 { // BEL
                            j = scalars.index(after: j)
                            break
                        }
                        if c == 0x1B { // ESC — check for ST (ESC \)
                            let k = scalars.index(after: j)
                            if k < end && scalars[k].value == 0x5C {
                                j = scalars.index(after: k)
                                break
                            }
                        }
                        j = scalars.index(after: j)
                    }
                    i = j
                    continue
                } else {
                    // Two-char escape (e.g. ESC M, ESC =) — drop both.
                    i = scalars.index(after: next)
                    continue
                }
            }
            // Lone trailing ESC — drop.
            i = next
            continue
        }

        // Keep \n (0x0A) and \t (0x09); drop/replace other C0 and DEL.
        if (v < 0x20 && v != 0x0A && v != 0x09) || v == 0x7F {
            // Silently drop \r to avoid double line breaks from CRLF.
            if v != 0x0D {
                out.unicodeScalars.append(Unicode.Scalar(0xFFFD)!)
            }
            i = scalars.index(after: i)
            continue
        }

        // C1 control block (0x80..0x9F) — rare but CoreText fallback-heavy.
        if v >= 0x80 && v <= 0x9F {
            out.unicodeScalars.append(Unicode.Scalar(0xFFFD)!)
            i = scalars.index(after: i)
            continue
        }

        out.unicodeScalars.append(s)
        i = scalars.index(after: i)
    }

    // Hard-wrap any line longer than the cap. We measure in UTF-16 code
    // units (what CoreText ultimately consumes) to stay cheap and safe
    // against grapheme-cluster walks on huge strings.
    var needsWrap = false
    var run = 0
    for u in out.utf16 {
        if u == 0x0A {
            run = 0
        } else {
            run += 1
            if run > _maxRenderedLineLength { needsWrap = true; break }
        }
    }
    guard needsWrap else { return out }

    var wrapped = String()
    wrapped.reserveCapacity(out.count)
    for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.utf16.count <= _maxRenderedLineLength {
            wrapped.append(contentsOf: line)
        } else {
            // Break on grapheme boundaries so we don't split a cluster.
            var col = 0
            for ch in line {
                let w = ch.utf16.count
                if col + w > _maxRenderedLineLength {
                    wrapped.append("\n")
                    col = 0
                }
                wrapped.append(ch)
                col += w
            }
        }
        wrapped.append("\n")
    }
    if !out.hasSuffix("\n") { wrapped.removeLast() }
    return wrapped
}

func attributedShellLine(_ text: String) -> AttributedString {
    // Build the AttributedString from an NSAttributedString so we can use
    // absolute NSRange offsets from NSDataDetector directly. This avoids
    // ambiguity when the same URL appears twice in the same line.
    let text = sanitizeForDisplay(text)
    guard !text.isEmpty else { return AttributedString(text) }
    guard let detector = _shellURLDetector else { return AttributedString(text) }
    let ns = text as NSString
    let matches = detector.matches(in: text, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return AttributedString(text) }

    let mutable = NSMutableAttributedString(string: text)
    for m in matches {
        guard let url = m.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { continue }
        // NSDataDetector fabricates http:// for bare domains like "github.com/foo",
        // which matches path fragments in shell output (e.g. "/Users/.../github.com/Psyche/...").
        // Require the matched substring itself to begin with an explicit http:// or https:// scheme.
        let matched = ns.substring(with: m.range)
        let lower = matched.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { continue }
        mutable.addAttributes([
            .link: url,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .foregroundColor: UIColor.cyan,
        ], range: m.range)
    }
    return AttributedString(mutable)
}

/// [T-ios-tool-sheet-watchdog] Shared tuning for lazily-revealed tool output.
/// One source of truth for the sheet's own textContent window and the
/// LazyRevealChunks component below — the two must agree on chunk size.
fileprivate enum LazyRenderTuning {
    /// Lines per chunk — must match chunkedLines' default.
    static let chunkLines = 40
    /// Initial reveal: ~200 lines = 5 chunks.
    static let initialChunks = 5
    /// Each subsequent batch: 200 more lines = 5 chunks.
    static let batchChunks = 5
    /// Byte cap for the initial reveal — clamps the initial chunk count so a
    /// few very long lines (< 200 lines but > 10KB) still load incrementally.
    static let initialByteCap = 10 * 1024

    /// Initial number of chunks to reveal: min(initialChunks, count), further
    /// clamped so the revealed text stays under `initialByteCap`.
    static func initialRevealCount(_ chunks: [(id: Int, text: String)]) -> Int {
        guard !chunks.isEmpty else { return 0 }
        var count = 0
        var bytes = 0
        for chunk in chunks.prefix(initialChunks) {
            bytes += chunk.text.utf8.count
            count += 1
            if bytes >= initialByteCap { break }
        }
        return max(1, count)
    }
}

/// [T-ios-tool-sheet-watchdog] Self-contained lazily-revealed chunk list with
/// a "Load more / Load all" footer.
///
/// Several render paths in this sheet (generic text snapshot, browser result
/// with and without screenshot, file/memory editor cards, JS script card,
/// diff halves) used to hand the COMPLETE tool output to Text in one pass. A
/// ~50KB mixed-script result then spends >10s inside CoreText glyph encoding
/// and per-run font fallback on the main thread, and FrontBoard kills the app
/// with 0x8BADF00D — five such .ips were captured on 2026-08-30 alone. The
/// textContent path already had a reveal window (`revealedChunkCount`) but
/// none of its siblings did. This view packages the same window so every path
/// can share it; reveal state lives here, so several cards inside one sheet
/// never fight over a single counter.
///
/// `resetKey` must change when the displayed block changes (pass `block.id`)
/// so next/prev navigation re-collapses to the initial window.
struct LazyRevealChunks<ChunkView: View>: View {
    let chunks: [(id: Int, text: String)]
    let resetKey: UUID
    @ViewBuilder let chunkView: (String) -> ChunkView

    @State var revealed: Int = 0
    @State private var revealedFor: UUID?

    var body: some View {
        Group {
            ForEach(Array(chunks.prefix(max(revealed, 1))), id: \.id) { chunk in
                chunkView(chunk.text)
            }
            if revealed < chunks.count {
                footer
            }
        }
        .onAppear { resetIfNeeded() }
        .onChange(of: resetKey) { _ in resetIfNeeded() }
    }

    private func resetIfNeeded() {
        guard revealedFor != resetKey else { return }
        revealedFor = resetKey
        revealed = LazyRenderTuning.initialRevealCount(chunks)
    }

    var footer: some View {
        let remaining = chunks.count - revealed
        let nextBatch = min(LazyRenderTuning.batchChunks, remaining)
        return HStack(spacing: 16) {
            Button {
                revealed = min(revealed + LazyRenderTuning.batchChunks, chunks.count)
            } label: {
                PsycheLabel("Load more (\(nextBatch * LazyRenderTuning.chunkLines) lines)", icon: .chevronDown, iconSize: 13)
                    .font(.system(size: 13, weight: .medium))
            }
            Button {
                revealed = chunks.count
            } label: {
                Text("Load all")
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        // Auto-load when the footer scrolls into view so the user can just
        // keep scrolling to reveal more without tapping.
        .onAppear {
            revealed = min(revealed + LazyRenderTuning.batchChunks, chunks.count)
        }
    }
}

/// Tappable URL capsule that copies to clipboard and shows a brief "Copied" tooltip.
struct CopyableURLCapsule: View {
    let url: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCopied = false

    var body: some View {
        Text(showCopied ? "Copied!" : url)
            .font(.system(size: 12, weight: showCopied ? .semibold : .regular))
            .foregroundStyle(showCopied ? Color.white : Color(white: 0.35))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(showCopied ? Color.green : Color(white: 0.85))
            .clipShape(Capsule())
            .changeEffect(.shine, value: showCopied, isEnabled: showCopied && !reduceMotion)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showCopied)
            .onTapGesture {
                UIPasteboard.general.string = url
                showCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    showCopied = false
                }
            }
    }
}

/// Full-screen live sheet — layout with a nav bar, live content, and bottom status/navigation.
struct ToolLiveSheet: View {
    let toolBlocks: [AssistantBlock]
    @State var currentIdx: Int
    var toolSnapshots: [ToolSnapshotItem] = []
    var browserPool: BrowserTabPool?
    var onBrowserTakeover: (() -> Void)?
    var onTakeoverDone: (() -> Void)?
    @Environment(\.dismiss) var dismiss
    @Environment(\.chatSessionId) var sessionId

    /// [T-sub-agents-resume] True for an agent block whose run the app lost —
    /// the payload still says "running" but no job is alive to back it.
    func isInterruptedAgent(_ b: AssistantBlock) -> Bool {
        guard case .delegateTool = b.kind else { return false }
        if case .finished(let status, _, _, _, _, _, _, _) = HelperBlockInfo.parse(b).phase {
            return status == "interrupted"
        }
        return false
    }

    @Environment(\.scenePhase) var scenePhase
    @State var browserSnapshot: (blockID: UUID, image: UIImage)?
    @AppStorage(TerminalEntry.unlockedKey) var terminalUnlocked = false
    @State var showTerminal = false

    @State var navCopyDone = false
    /// Incremented when the current block publishes changes, forcing SwiftUI to re-render.
    @State private var blockUpdateTick = 0
    /// Unified secondary-sheet state. A single `.sheet(item:)` routes both the
    /// browser takeover and the tapped-URL link preview through one modifier,
    /// sidestepping SwiftUI's "only one .sheet per view" limitation when
    /// ToolLiveSheet is itself hosted inside a sheet.
    @State var activeSheet: ActiveSecondarySheet?
    /// The sheet that was last presented through `activeSheet`, remembered so
    /// `onDismiss` (which runs after `activeSheet` is already nil) can tell
    /// which one closed. [T-agent-transcript-halfsheet]
    @State private var lastPresentedSheet: ActiveSecondarySheet?

    /// Describes which secondary sheet is currently presented on top of
    /// ToolLiveSheet. Cases are mutually exclusive by construction — each is
    /// opened by a different, single tap.
    enum ActiveSecondarySheet: Identifiable {
        case takeoverBrowser
        case linkPreview(URL)
        /// [T-agent-transcript-halfsheet] The agent's live conversation,
        /// stacked on top of this tool sheet so closing it comes back here.
        case agentTranscript(HelperSheetTarget)

        var id: String {
            switch self {
            case .takeoverBrowser: return "takeoverBrowser"
            case .linkPreview(let url): return "linkPreview:\(url.absoluteString)"
            case .agentTranscript(let t): return "agentTranscript:\(t.id)"
            }
        }
    }
    @StateObject var resourceMonitor = SystemResourceMonitor()

    /// [T-ios-tool-result-lazy-render] Number of 40-line chunks currently
    /// revealed in the non-live (detail) text view. Large tool results
    /// (e.g. a big memory_get / file read) used to render every chunk eagerly
    /// inside a plain VStack+ForEach — a ScrollView does NOT virtualize a
    /// VStack, so all N Text views laid out at once and the sheet janked on
    /// open. We now reveal an initial batch (~200 lines / 10KB, whichever is
    /// fewer) and append `lazyRenderBatchChunks` more each time the user
    /// reaches the bottom or taps "Load more". Reset to the initial batch
    /// whenever the displayed block changes. Live streaming output is
    /// unaffected (it already caps via liveChunkedLines).
    @State var revealedChunkCount: Int = 0
    /// The block id `revealedChunkCount` was last initialized for, so switching
    /// blocks (next/prev tool) re-collapses to the initial batch.
    @State var revealedForBlockId: UUID?

    /// Aliases into the shared tuning (see LazyRenderTuning) so the sheet's
    /// own textContent window and LazyRevealChunks can never drift apart.
    static let lazyRenderChunkLines = LazyRenderTuning.chunkLines
    static let lazyRenderInitialChunks = LazyRenderTuning.initialChunks
    static let lazyRenderBatchChunks = LazyRenderTuning.batchChunks
    static let lazyRenderInitialByteCap = LazyRenderTuning.initialByteCap

    init(toolBlocks: [AssistantBlock], initialIdx: Int, toolSnapshots: [ToolSnapshotItem] = [], browserPool: BrowserTabPool?,
         onBrowserTakeover: (() -> Void)? = nil, onTakeoverDone: (() -> Void)? = nil) {
        self.toolBlocks = toolBlocks
        self._currentIdx = State(initialValue: initialIdx)
        self.toolSnapshots = toolSnapshots
        self.browserPool = browserPool
        self.onBrowserTakeover = onBrowserTakeover
        self.onTakeoverDone = onTakeoverDone
    }

    /// Get snapshot for the current block (matched by toolUseId).
    ///
    /// [T-ios-toollivesheet-newest-snapshot] `last`, not `first`: the array can
    /// hold several snapshots for one tool_use id (a re-run, or a tool that
    /// snapshots more than once), and they are appended in order. Taking the
    /// first handed back the OLDEST — so when a tool finished and the view
    /// switched from live output to the snapshot, the content could visibly
    /// revert to an earlier run.
    var currentSnapshot: ToolSnapshotItem? {
        guard let blockId = block.toolUseId else { return nil }
        return toolSnapshots.last(where: { $0.id == blockId })
    }

    var block: AssistantBlock {
        let idx = min(currentIdx, toolBlocks.count - 1)
        guard idx >= 0 else { return AssistantBlock(kind: .text, content: "") }
        return toolBlocks[idx]
    }

    var isLive: Bool {
        guard !toolBlocks.isEmpty else { return false }
        if case .streaming = block.toolStatus { return true }
        if case .running = block.toolStatus { return true }
        return false
    }

    /// [T-step-timestamp v2 aa8b1128] Human-readable elapsed-or-final
    /// duration for the current block. Pulls block.toolDuration when the
    /// tool has finished (set in runStreamProcessing on tool result),
    /// otherwise computes live elapsed from `started`. Format matches
    /// the cross-platform contract:
    ///   < 60s        → "3s"
    ///   60-3600s     → "2m30s"
    ///   ≥ 3600s      → "1h12m"
    /// While still running the live value is suffixed "…".
    private func durationLabel(started: Date) -> String {
        let secs: TimeInterval
        let stillRunning: Bool
        if let dur = block.toolDuration {
            secs = dur
            stillRunning = false
        } else {
            secs = max(0, Date().timeIntervalSince(started))
            stillRunning = isLive
        }
        return PsycheStepTimestampFormatter.duration(seconds: secs, stillRunning: stillRunning)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top nav bar
            sheetNavBar

            Divider().foregroundStyle(Color(white: 0.2))

            // Content area — `blockUpdateTick` dependency ensures live refresh
            let _ = blockUpdateTick
            liveContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom bar: tool info + navigation
            bottomBar
        }
        // On iPad `.sheet` is presented as a form sheet that sizes itself to
        // the content's ideal size. The inner VStack has no intrinsic height
        // (liveContent uses `maxHeight: .infinity`), so without an explicit
        // size the form sheet clamps to a default and clips the nav / bottom
        // bars. Pin the body to the full form sheet bounds so SwiftUI can
        // distribute space between the fixed chrome and the flexible content.
        // On iPhone `.infinity` just fills the sheet detent as before.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
        .onAppear {
            if isLive && isCurrentShell { resourceMonitor.start() }
            PsycheOpenURLBroker.shared.toolSheetVisible = true
        }
        .onDisappear {
            resourceMonitor.stop()
            PsycheOpenURLBroker.shared.toolSheetVisible = false
        }
        // Auto-present an in-app browser preview when a shell tool emits an
        // OSC PsycheOpenURL marker while this sheet is visible.
        //
        // Only intercepts http/https/about: URLs — `psyche://` chat-resource
        // previews (images, markdown, QuickLook, ...) are left for
        // AIChatView to handle since this sheet cannot host file previews.
        //
        // `.dropFirst()` skips the current value that `@Published` delivers
        // to new subscribers on first attach — without it, opening the
        // sheet after a previous OSC capture would immediately re-present
        // a stale URL.
        .onReceive(PsycheOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            guard PsycheOpenURLBroker.isWebScheme(url.scheme) else { return }
            activeSheet = .linkPreview(url)
            PsycheOpenURLBroker.shared.consume()
        }
        .onChange(of: isLive) { live in
            if live && isCurrentShell { resourceMonitor.start() } else { resourceMonitor.stop() }
        }
        .onReceive(block.objectWillChange) { _ in
            blockUpdateTick += 1
        }
        .presentationDragIndicator(.hidden)
        // Tapping a URL in shell output (underlined via attributedShellLine)
        // routes through `activeSheet` so it shares one `.sheet(item:)`
        // modifier with the browser takeover below.
        .environment(\.openURL, OpenURLAction { url in
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                activeSheet = .linkPreview(url)
                return .handled
            }
            return .systemAction
        })
        // Unified secondary-sheet presentation. SwiftUI only reliably presents
        // one `.sheet` per view, and ToolLiveSheet is itself hosted inside a
        // sheet — so we collapse the browser takeover and the URL preview
        // into a single `.sheet(item:)` driven by `activeSheet`. The two
        // cases are mutually exclusive by construction (takeover = button tap,
        // link preview = URL tap).
        .sheet(item: $activeSheet, onDismiss: {
            // [T-agent-transcript-halfsheet] `onTakeoverDone` resumes a paused
            // browser-takeover continuation in the agent loop. It must not fire
            // when the agent transcript closes — nothing was taken over, and
            // resuming would release a continuation that belongs to a real
            // takeover. The link preview keeps its existing behaviour.
            let closed = lastPresentedSheet
            lastPresentedSheet = nil
            if case .agentTranscript = closed { return }
            onTakeoverDone?()
        }) { sheet in
            switch sheet {
            case .takeoverBrowser:
                if let pool = browserPool {
                    BrowserSheetView(pool: pool, isAgentBusy: false)
                }
            case .linkPreview(let url):
                PsycheLinkPreviewView(url: url, browserPool: browserPool, sessionId: sessionId)
            case .agentTranscript(let target):
                HelperTranscriptPage(target: target)
                    .helperTranscriptSheetStyle()
            }
        }
        .onChange(of: activeSheet?.id) { _ in
            if let s = activeSheet { lastPresentedSheet = s }
            // [T-agent-transcript-diag] Pairs with HelperTranscriptPage's
            // appear/load lines: a field report of "tapped, screen dimmed,
            // nothing appeared" needs to show which step never happened.
            AppLogger(category: "ToolLiveSheet").info("[agent] nested sheet → \(activeSheet.map { String(describing: $0).prefix(40) } ?? "none")")
        }
    }

    private var isCurrentShell: Bool {
        if case .shellTool = block.kind { return true }
        return false
    }
}

/// Tool updates and elapsed-time ticks can rebuild a sheet repeatedly.
/// Read once for the current URL, and never show the previous step's data.
struct ToolFilePreview<Value, Content: View>: View {
    let url: URL?
    let read: (URL) async -> Value?
    @ViewBuilder let content: (Value?) -> Content
    @State private var loaded: (url: URL, value: Value?)?

    var body: some View {
        Group {
            if let url {
                if let loaded, loaded.url == url {
                    content(loaded.value)
                } else {
                    ProgressView()
                }
            } else {
                content(nil)
            }
        }
        .task(id: url) {
            guard let url else { loaded = nil; return }
            guard loaded?.url != url else { return }
            let value = await read(url)
            guard !Task.isCancelled else { return }
            loaded = (url, value)
        }
    }
}

// Nonisolated async reads run off the UI actor. Only an explicit Copy
// action needs a full-resolution bitmap.
enum ToolPreviewFile {
    static func image(_ url: URL) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return downsampleImageFile(url)
    }

    static func text(_ url: URL) async -> String? {
        guard !Task.isCancelled else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
