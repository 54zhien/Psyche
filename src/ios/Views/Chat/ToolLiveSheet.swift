import Combine
import SwiftUI
import UIKit
import WebKit


import Combine
import SwiftUI
import UIKit
import WebKit

/// Detects http(s) URLs in a line of shell output and returns an AttributedString with each URL marked
/// as a `.link` plus single underline.
private let _shellURLDetector: NSDataDetector? = {
    try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}()

/// Maximum characters allowed on a single rendered line.
private let _maxRenderedLineLength = 2000

/// Strips ANSI CSI/OSC escape sequences and replaces control characters (except `\n` and `\t`) with
/// U+FFFD.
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

        if v == 0x1B {
            let next = scalars.index(after: i)
            if next < end {
                let n = scalars[next].value
                if n == 0x5B {
                    var j = scalars.index(after: next)
                    while j < end {
                        let c = scalars[j].value
                        j = scalars.index(after: j)
                        if c >= 0x40 && c <= 0x7E { break }
                    }
                    i = j
                    continue
                } else if n == 0x5D {
                    var j = scalars.index(after: next)
                    while j < end {
                        let c = scalars[j].value
                        if c == 0x07 {
                            j = scalars.index(after: j)
                            break
                        }
                        if c == 0x1B {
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
                    i = scalars.index(after: next)
                    continue
                }
            }
            i = next
            continue
        }

        if (v < 0x20 && v != 0x0A && v != 0x09) || v == 0x7F {
            if v != 0x0D {
                out.unicodeScalars.append(Unicode.Scalar(0xFFFD)!)
            }
            i = scalars.index(after: i)
            continue
        }

        if v >= 0x80 && v <= 0x9F {
            out.unicodeScalars.append(Unicode.Scalar(0xFFFD)!)
            i = scalars.index(after: i)
            continue
        }

        out.unicodeScalars.append(s)
        i = scalars.index(after: i)
    }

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

/// Shared tuning for lazily-revealed tool output.
fileprivate enum LazyRenderTuning {
    /// Lines per chunk - must match chunkedLines' default.
    static let chunkLines = 40
    /// Initial reveal: ~200 lines = 5 chunks.
    static let initialChunks = 5
    /// Each subsequent batch: 200 more lines = 5 chunks.
    static let batchChunks = 5
    /// Byte cap for the initial reveal - clamps the initial chunk count so a few very long lines (< 200
    /// lines but > 10KB) still load incrementally.
    static let initialByteCap = 10 * 1024

    /// Initial number of chunks to reveal: min(initialChunks, count), further clamped so the revealed text
    /// stays under `initialByteCap`.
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

/// Self-contained lazily-revealed chunk list with a "Load more / Load all" footer.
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
        .onAppear {
            revealed = min(revealed + LazyRenderTuning.batchChunks, chunks.count)
        }
    }
}

/// Tappable URL capsule that copies to clipboard and shows a brief "Copied" tooltip.
struct CopyableURLCapsule: View {
    let url: String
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
            .animation(.easeInOut(duration: 0.2), value: showCopied)
            .onTapGesture {
                UIPasteboard.general.string = url
                showCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    showCopied = false
                }
            }
    }
}

/// Full-screen live sheet - layout with a nav bar, live content, and bottom status/navigation.
struct ToolLiveSheet: View {
    let toolBlocks: [AssistantBlock]
    @State var currentIdx: Int
    var toolSnapshots: [ToolSnapshotItem] = []
    var browserPool: BrowserTabPool?
    var onBrowserTakeover: (() -> Void)?
    var onTakeoverDone: (() -> Void)?
    @Environment(\.dismiss) var dismiss
    @Environment(\.chatSessionId) var sessionId

    /// True for an agent block whose run the app lost - the payload still says "running" but no job is
    /// alive to back it.
    func isInterruptedAgent(_ b: AssistantBlock) -> Bool {
        guard case .delegateTool = b.kind else { return false }
        if case .finished(let status, _, _, _, _, _, _, _) = HelperBlockInfo.parse(b).phase {
            return status == "interrupted"
        }
        return false
    }

    @State var browserSnapshot: UIImage?
    @State var snapshotTimer: Timer?
    @State var showTerminal = false

    @State var navCopyDone = false
    /// Incremented when the current block publishes changes, forcing SwiftUI to re-render.
    @State private var blockUpdateTick = 0
    /// Unified secondary-sheet state.
    @State var activeSheet: ActiveSecondarySheet?
    /// The sheet that was last presented through `activeSheet`, remembered so `onDismiss` (which runs after
    /// `activeSheet` is already nil) can tell which one closed.
    @State private var lastPresentedSheet: ActiveSecondarySheet?

    /// Describes which secondary sheet is currently presented on top of ToolLiveSheet.
    enum ActiveSecondarySheet: Identifiable {
        case takeoverBrowser
        case linkPreview(URL)
        /// The agent's live conversation, stacked on top of this tool sheet so closing it comes back here.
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

    /// Number of 40-line chunks currently revealed in the non-live (detail) text view.
    @State var revealedChunkCount: Int = 0
    /// The block id `revealedChunkCount` was last initialized for, so switching blocks (next/prev tool)
    /// re-collapses to the initial batch.
    @State var revealedForBlockId: UUID?

    /// Aliases into the shared tuning (see LazyRenderTuning) so the sheet's own textContent window and
    /// LazyRevealChunks can never drift apart.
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

    /// duration for the current block.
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
            sheetNavBar

            Divider().foregroundStyle(Color(white: 0.2))

            let _ = blockUpdateTick
            liveContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
        .onAppear {
            startBrowserTimer()
            if isLive && isCurrentShell { resourceMonitor.start() }
            PsycheOpenURLBroker.shared.toolSheetVisible = true
        }
        .onDisappear {
            stopBrowserTimer()
            resourceMonitor.stop()
            PsycheOpenURLBroker.shared.toolSheetVisible = false
        }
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
        .environment(\.openURL, OpenURLAction { url in
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                activeSheet = .linkPreview(url)
                return .handled
            }
            return .systemAction
        })
        .sheet(item: $activeSheet, onDismiss: {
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
            AppLogger(category: "ToolLiveSheet").info("[agent] nested sheet → \(activeSheet.map { String(describing: $0).prefix(40) } ?? "none")")
        }
    }

    private var isCurrentShell: Bool {
        if case .shellTool = block.kind { return true }
        return false
    }
}
