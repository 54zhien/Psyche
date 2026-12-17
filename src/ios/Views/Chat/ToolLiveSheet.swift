import Combine
import SwiftUI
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

/// The floating toolbar: collapsed shows thumbnail + status bar + snapshot chips, expanded opens a full-screen live sheet.
struct FloatingToolBar: View {
    let toolBlocks: [AssistantBlock]
    var toolSnapshots: [ToolSnapshotItem] = []
    var browserPool: BrowserTabPool?
    var onBrowserTakeover: (() -> Void)?
    var onTakeoverDone: (() -> Void)?
    @State var selectedIdx: Int? = nil
    /// [T-agent-follow-change] Which sub agent the bar is following, and when
    /// it was last allowed to change.
    ///
    /// Sub agents run their own tool loops in parallel, and each step of each
    /// loop is a candidate to show. Following every one of them made the bar
    /// flick between three agents several times a second — unreadable, and
    /// nothing stayed up long enough to read. So a switch BETWEEN agents is
    /// rate-limited: once the bar moves to an agent it stays for
    /// `agentFollowWindow`, and whatever changed most recently when that
    /// window closes is what it moves to next. Updates from the agent it is
    /// already showing pass through immediately — that is the same agent's
    /// preview refreshing, not a switch.
    @State private var followedAgentId: UUID?
    @State private var followedAt: Date = .distantPast
    @State private var lastAgentActivity: [UUID: String] = [:]
    /// The most recent agent the window turned away, applied once it closes.
    @State private var pendingAgentId: UUID?
    private static let agentFollowWindow: TimeInterval = 5
    /// [T-agent-follow-expiry] How long the bar stays on a sub agent after its
    /// last activity before falling back to the newest tool.
    ///
    /// Following an agent is meant to show what it is doing NOW. Once it stops
    /// producing activity — because it finished, or because it is between
    /// turns — holding the bar there strands the preview on a task that is
    /// over while newer tools run underneath it. One minute is the cap on how
    /// long any single sub agent may hold the bar: long enough to read what it
    /// was doing, bounded so a quiet agent cannot own the preview.
    /// No timer backs this. The expiry is a comparison against `now` inside
    /// `displayedIdx`, so it cannot double-schedule, cannot leak, and has
    /// nothing to cancel — the state it reads (`followedAt`) has exactly one
    /// writer. The one edge it does have is the clock: `now` only advances
    /// while some agent runs (the TimelineView in `body`), so if the LAST
    /// agent finishes inside the window, the tick stops and the comparison
    /// freezes. `Self.isActive` in the same condition covers that — a
    /// finished agent fails the running check regardless of the clock, so the
    /// bar still falls through on the next repaint.
    private static let agentFocusExpiry: TimeInterval = 60

    /// [T-agent-manual-hold] When the user last picked a tool with the arrows.
    /// A manual choice suppresses auto-follow for `manualHoldSeconds` so the
    /// bar stops sliding out from under someone who is reading it; after that
    /// the automatic rule takes over again.
    @State var selectedAt: Date = .distantPast
    private static let manualHoldSeconds: TimeInterval = 60
    @State var expanded = false
    /// [T-agent-thumbnail-accent] The sub agent's currently running tool, when
    /// its tile was tapped. Presented as its own sheet so the child's block and
    /// browser pool are what the sheet sees.
    @State private var childToolTarget: ChildToolTarget?
    /// [T-agent-inner-tool-front] Observed so the bar redraws the moment a sub
    /// agent moves to a different tool.
    ///
    /// `sessionToolInfo` is @Published and updated by the child's own loop, so
    /// the preview follows the child's work by event rather than by polling —
    /// no timer, and no lag between the child switching tools and the tile
    /// showing it. (The 1 Hz TimelineView below stays: the 5-second hold rule
    /// is driven by elapsed time, which no event announces.)
    @ObservedObject private var activity = SessionActivityTracker.shared
    @AppStorage("toolPreviewEnabled") private var toolPreviewEnabled: Bool = true
    // [T-p2-agent-in-toolbar] A tool that just finished stays on top for a
    // few seconds so its result is seen, then the bar falls back to the
    // background agent block that is still running (kept `.running` by
    // HelperRunner's mirror), showing the user that work continues.
    //
    // Stateless on purpose: this view does not observe every block, so an
    // `onChange` keyed on block statuses missed the transition (device run
    // 19:56). The hold is derived from the finished block's own start time
    // + duration against a clock that ticks only while an agent is running.
    /// The clock the hold rule reads. Fed by a TimelineView while an agent
    /// runs (see `body`); a plain `Date()` otherwise. It used to be @State
    /// driven by a Timer publisher, but that publisher is a stored property
    /// recreated on every parent rebuild, so its ticks never reached the
    /// on-screen instance (device run 20:02: the log said held=1, the bar
    /// showed the agent).
    var now = Date()
    private static let holdSeconds: TimeInterval = 5

    private static func isActive(_ b: AssistantBlock) -> Bool {
        if case .streaming = b.toolStatus { return true }
        if case .running = b.toolStatus { return true }
        return false
    }

    /// [T-toolbar-published-read-uaf] Plain-value snapshot of the block fields
    /// this bar's layout math needs.
    ///
    /// Reading a `@Published` property goes through `Published.access`, which
    /// messages the ENCLOSING ObservableObject to register the dependency —
    /// `objc_msgSend` on `objectWillChange`. `AssistantBlock` is a `final
    /// class`, so when the agent loop drops a block (blocks are removed and
    /// reassigned in ~100 places across AIChatViewModel, none of them actor
    /// isolated) that publisher can be gone while this body is mid-evaluation,
    /// and the message lands on a freed object — the crash was inside
    /// `Published.access` → `objc_msgSend` → `objc_class::isInitialized`, with
    /// a garbage isa, reached from `runningAgentIdx`.
    ///
    /// Reading each field ONCE into a struct, before any of the index math
    /// runs, means the derivation below touches no publisher at all. It also
    /// makes the math consistent: it previously re-read `kind`/`toolStatus`
    /// several times per body pass and could see them change mid-computation.
    private struct BlockFacts {
        let id: UUID
        let isAgent: Bool
        let isActive: Bool
        let toolStartTime: Date?
        let toolDuration: TimeInterval?
        let helperChildSessionId: String?
    }

    /// Snapshot taken once per body evaluation. Cheap — a handful of scalar
    /// reads per block, no allocation beyond the array itself.
    private var blockFacts: [BlockFacts] {
        toolBlocks.map { b in
            let kind = b.kind
            let status = b.toolStatus
            let isActive: Bool = {
                if case .streaming = status { return true }
                if case .running = status { return true }
                return false
            }()
            var isAgent = false
            if case .delegateTool = kind { isAgent = true }
            return BlockFacts(
                id: b.id,
                isAgent: isAgent,
                isActive: isActive,
                toolStartTime: b.toolStartTime,
                toolDuration: b.toolDuration,
                helperChildSessionId: b.helperChildSessionId
            )
        }
    }

    /// Index of the last agent block that is still running, if any.
    private var runningAgentIdx: Int? { runningAgentIdx(in: blockFacts) }

    /// [T-composer-typing-lag] `facts:` variants let one body pass share a
    /// single snapshot. Each `blockFacts` walks every tool block of the session
    /// and reads several `@Published` fields; the bar used to take 3–5 such
    /// snapshots per render, and it re-renders with its parent on every
    /// keystroke (iOS 16 trace: FloatingToolBar 6.8% of the main thread while
    /// typing, `Published.subscript.getter` 5.1%).
    private func runningAgentIdx(in facts: [BlockFacts]) -> Int? {
        facts.lastIndex { $0.isAgent && $0.isActive }
    }

    /// The most recently finished non-agent tool whose completion is less
    /// than `holdSeconds` old — only meaningful while an agent still runs.
    private func recentlyFinishedIdx(in facts: [BlockFacts]) -> Int? {
        guard facts.contains(where: { $0.isAgent && $0.isActive }) else { return nil }
        return facts.indices.last { i in
            let b = facts[i]
            guard !b.isActive, let start = b.toolStartTime, let dur = b.toolDuration else { return false }
            return now.timeIntervalSince(start.addingTimeInterval(dur)) < Self.holdSeconds
        }
    }

    var displayedIdx: Int { displayedIdx(in: blockFacts) }

    func displayedIdx(in facts: [BlockFacts]) -> Int {
        // [T-agent-manual-hold] A manual pick wins outright, but only for a
        // minute. Previously it won forever: once the user touched an arrow
        // the bar never auto-followed again for the life of the view, which
        // silently disabled the whole live preview. Expiring it keeps both
        // halves — read in peace now, live updates later.
        if let idx = selectedIdx, idx < toolBlocks.count,
           now.timeIntervalSince(selectedAt) < Self.manualHoldSeconds {
            return idx
        }
        // [T-agent-inner-tool-front] Live work a level down outranks the
        // 5-second hold. That hold exists so a tool THIS conversation just
        // finished is seen before a background agent takes the bar back
        // (8f09afa45); it was never meant to sit on top of an agent that is
        // mid-tool right now — and because it only skips `isActive` blocks, a
        // just-finished AGENT triggered it too and hid a sibling doing real
        // work. Ordering it after this rule keeps both behaviours.
        //
        // [T-agent-follow-change] Whichever sub agent just changed activity is
        // what the bar shows. Resolved from the block id each time rather than
        // held as an index, so a delegation arriving mid-run cannot re-point
        // the bar at someone else.
        //
        // [T-agent-follow-release] …but only while that agent is still running.
        // `followedAgentId` was previously honoured for as long as the block
        // existed, and nothing ever cleared it, so the FIRST agent the bar
        // followed held the bar for the life of the view: a finished agent
        // outranked a tool running right now, and the three fallbacks below
        // became unreachable. Reported as a failed agent ("no deliverable")
        // sitting on the bar for minutes while the pager counted up around it —
        // the count grows because new tool blocks keep being appended to the
        // session while this pointer stays frozen on the dead one.
        //
        // The staleness check belongs HERE rather than only in the 1 Hz tick:
        // that tick runs only while some agent is running, so when the LAST
        // agent finishes it stops firing — which is exactly the reported case.
        // `tickFollow` still drops the id so the state does not linger, but
        // this guard is what makes the bar correct the moment it repaints.
        // [T-agent-follow-expiry] Two conditions now, not one: the followed
        // agent must still be running AND have moved within the last 15s.
        // "Still running" alone was not enough — an agent that is alive but
        // idle (between turns, or waiting on a long tool) kept the bar on a
        // preview that had stopped changing, which is the same stranding the
        // running-check was added to fix, one state further along.
        // [T-toolbar-published-read-uaf] Same snapshot as above — no
        // `@Published` reads inside the index math.
        if let followed = followedAgentId,
           let idx = facts.firstIndex(where: { $0.id == followed }),
           facts[idx].isActive,
           now.timeIntervalSince(followedAt) < Self.agentFocusExpiry {
            return idx
        }
        if let held = recentlyFinishedIdx(in: facts) { return held }
        if let activeIdx = facts.lastIndex(where: { $0.isActive }) { return activeIdx }
        // [T-agent-follow-expiry] Nothing running: the NEWEST block wins.
        //
        // This used to land on the last SUB AGENT instead, so that reopening a
        // chat with three finished agents did not point at a plain tool nobody
        // was looking at. But it also meant that when a fan-out ended, the bar
        // stayed on the last agent for good — the reported "preview and index
        // stuck on the final sub agent after the task finished". The newest
        // block is the honest answer to "what happened last" in both cases,
        // and after a fan-out the agents ARE the newest blocks, so the reason
        // the old rule existed is satisfied without pinning.
        return toolBlocks.count - 1
    }

    private var displayedIsAgent: Bool {
        guard let block = displayedBlock else { return false }
        if case .delegateTool = block.kind { return true }
        return false
    }

    /// [T-toolbar-published-read-uaf] Optional, and bounds-checked.
    ///
    /// `displayedIdx` ends with `toolBlocks.count - 1`, which is **-1** for an
    /// empty array — an out-of-bounds trap. The bar is only built when
    /// `allToolBlocks` is non-empty, but that check happens in the parent's
    /// body, one SwiftUI evaluation earlier: the agent loop can clear the
    /// blocks in between (`messages[i].blocks = …` / `removeAll` run from many
    /// non-isolated sites), and a `selectedIdx` captured before a truncation is
    /// stale in the same way.
    private var displayedBlock: AssistantBlock? {
        let idx = displayedIdx
        guard toolBlocks.indices.contains(idx) else { return nil }
        return toolBlocks[idx]
    }

    private static let thumbnailWidth: CGFloat = 100

    /// The snapshot corresponding to the currently displayed tool block, matched by ID.
    private var displayedSnapshot: ToolSnapshotItem? {
        guard let blockId = displayedBlock?.toolUseId else { return nil }
        return toolSnapshots.first(where: { $0.id == blockId })
    }

    /// [T-agent-follow-change] Each sub agent's current activity, keyed by its
    /// block id. Per-agent rather than one combined string, so the handler can
    /// tell WHICH agent moved — a combined one only says that something did.
    private var agentActivity: [UUID: String] {
        var out: [UUID: String] = [:]
        // [T-toolbar-published-read-uaf] Snapshot, not live `@Published` reads.
        for b in blockFacts {
            guard b.isAgent, let child = b.helperChildSessionId,
                  let info = activity.sessionToolInfo[child] else { continue }
            out[b.id] = "\(info.toolName):\(info.toolStatus)"
        }
        return out
    }

    /// Flattened for `onChange`, which needs an Equatable value.
    private var agentActivityStamp: String {
        agentActivity.map { "\($0.key):\($0.value)" }.sorted().joined(separator: "|")
    }

    /// [T-agent-follow-change] Point the bar at whichever sub agent just moved,
    /// subject to the 5-second window. Called on every activity change.
    private func followLatestAgent() {
        let current = agentActivity
        var moved: [UUID] = []
        for (id, act) in current where lastAgentActivity[id] != act {
            moved.append(id)
            lastAgentActivity[id] = act
        }
        guard let latest = moved.last else { return }
        // The agent already on the bar refreshing itself is not a switch — it
        // is that agent's own preview updating, which the tile does anyway.
        if latest == followedAgentId { return }
        let waited = Date().timeIntervalSince(followedAt)
        guard followedAgentId == nil || waited >= Self.agentFollowWindow else {
            // Held back. Remember it and re-check when the window closes: a
            // busy agent may not produce another event for a while, and
            // without this the bar could sit on a stale agent long after the
            // window expired.
            pendingAgentId = latest
            return
        }
        // [T-agent-follow-flash] A switch has to be worth a second of the
        // user's attention. Two sub agents of the same fan-out routinely carry
        // the SAME title — the model names them after the shared job, and the
        // bar shows that title — so moving between them repainted an
        // identical-looking bar every few seconds: on screen a one-second
        // flash with nothing to read, and no way to tell it apart from a
        // rendering glitch. Measured: two children alternating produced three
        // "switches" in six seconds, all rendering the same string.
        //
        // Compare what the user will actually SEE, not the identity behind it.
        // Same title means stay put; the tile keeps live-updating either way,
        // so nothing is lost by not moving the pointer.
        let currentTitle = followedAgentId.flatMap { id in
            toolBlocks.first { $0.id == id }?.toolSummary
        }
        let nextTitle = toolBlocks.first { $0.id == latest }?.toolSummary
        if let currentTitle, let nextTitle, currentTitle == nextTitle { return }
        followedAgentId = latest
        followedAt = Date()
        pendingAgentId = nil
    }

    /// [T-agent-follow-change] One second of follow bookkeeping: pick up any
    /// activity change since the last tick, then release a deferred switch
    /// whose window has closed. Ordered this way so a change arriving during
    /// the window is recorded before the release reads `pendingAgentId`.
    private func tickFollow() {
        dropStaleFollow()
        followLatestAgent()
        releaseDeferredFollow()
    }

    /// [T-agent-follow-release] Forget an agent that has stopped running (or
    /// whose block is gone), so the bar is free to follow someone else.
    ///
    /// Without this the id survives as `@State` for the life of the view and
    /// keeps winning in `displayedIdx`. Also clears a deferred switch that has
    /// gone stale while it waited out the window — releasing it later would
    /// point the bar at an agent that finished in the meantime.
    private func dropStaleFollow() {
        let stillRunning: (UUID) -> Bool = { id in
            guard let idx = toolBlocks.firstIndex(where: { $0.id == id }) else { return false }
            return Self.isActive(toolBlocks[idx])
        }
        if let followed = followedAgentId, !stillRunning(followed) {
            followedAgentId = nil
        }
        if let pending = pendingAgentId, !stillRunning(pending) {
            pendingAgentId = nil
        }
    }

    /// Release a switch the window deferred.
    private func releaseDeferredFollow() {
        guard let pending = pendingAgentId,
              Date().timeIntervalSince(followedAt) >= Self.agentFollowWindow else { return }
        let currentTitle = followedAgentId.flatMap { id in
            toolBlocks.first { $0.id == id }?.toolSummary
        }
        let nextTitle = toolBlocks.first { $0.id == pending }?.toolSummary
        // Same rule as the immediate path: a deferred switch that would look
        // identical is not worth taking when the window finally opens.
        if let currentTitle, let nextTitle, currentTitle == nextTitle {
            pendingAgentId = nil
            return
        }
        followedAgentId = pending
        followedAt = Date()
        pendingAgentId = nil
    }

    var body: some View {
        let facts = blockFacts
        Group {
            if runningAgentIdx(in: facts) != nil {
                // 1 Hz re-evaluation while any agent runs. This tick is also
                // what drives the follow decision — see below. Each tick takes
                // a fresh snapshot: block states move between ticks.
                TimelineView(.periodic(from: Date(), by: 1)) { ctx in
                    collapsedBar(now: ctx.date)
                        .onChange(of: ctx.date) { _ in tickFollow() }
                }
            } else {
                collapsedBar(now: Date(), facts: facts)
            }
        }
        // [T-agent-follow-change] The follow decision is driven by the 1 Hz
        // tick above, NOT by `onChange(of: agentActivityStamp)`.
        //
        // `onChange` compares its value only when the body it is attached to
        // is re-evaluated. This view observes the tracker, but the part of the
        // body that reads `sessionToolInfo` sits inside the TimelineView
        // closure, so SwiftUI had no reason to re-evaluate the OUTER body when
        // a child changed tools — and the comparison never happened. On device
        // that showed up starkly: two agents produced ~20 activity changes over
        // 92 seconds and `[follow]` fired exactly once. Meanwhile the tile kept
        // redrawing (it reads the tracker directly), so the preview text moved
        // while the choice of agent stood still — "the preview I just switched
        // to gets overwritten by another agent's summary".
        //
        // The tick already runs exactly when it matters (only while an agent is
        // running) and is immune to how SwiftUI schedules re-evaluation, so a
        // change can be missed for at most one second.
        .onAppear { lastAgentActivity = agentActivity }
        .sheet(isPresented: $expanded) {
            // [T-agent-tool-sheet-unified] An agent block is a tool like any
            // other: the same ToolLiveSheet (HelperDetailCard inside), which
            // links on to the full-screen transcript page.
            ToolLiveSheet(
                toolBlocks: toolBlocks,
                initialIdx: displayedIdx,
                toolSnapshots: toolSnapshots,
                browserPool: browserPool,
                onBrowserTakeover: onBrowserTakeover,
                onTakeoverDone: onTakeoverDone
            )
        }
        .sheet(item: $childToolTarget) { target in
            // The sub agent shares the parent's browser pool by design, so the
            // live page and its takeover control work unchanged here.
            ToolLiveSheet(
                toolBlocks: [target.block],
                initialIdx: 0,
                toolSnapshots: toolSnapshots,
                browserPool: browserPool,
                onBrowserTakeover: onBrowserTakeover,
                onTakeoverDone: onTakeoverDone
            )
            .environment(\.chatSessionId, target.sessionId)
        }
    }

    /// [T-agent-thumbnail-accent] A tile showing a tool the SUB AGENT is
    /// running opens that tool's live sheet — the child's browser page with its
    /// takeover control — instead of the parent's tool sheet.
    ///
    /// The tile is already displaying the child's work, so opening the parent's
    /// sheet showed a different tool than the one just tapped. The child's
    /// blocks live in its own view model, which is why this reaches through
    /// ViewModelCache rather than using `toolBlocks`.
    private func openTool(_ block: AssistantBlock) {
        guard case .delegateTool = block.kind else {
            withAnimation { expanded = true }
            return
        }
        let log = AppLogger(category: "ToolLiveSheet")
        guard let childId = block.helperChildSessionId else {
            log.info("[agent-tap] no childId — opening the agent sheet")
            withAnimation { expanded = true }
            return
        }
        guard let childVM = ViewModelCache.shared.get(for: childId) else {
            log.info("[agent-tap] child \(childId.prefix(8)) has no live VM — opening the agent sheet")
            withAnimation { expanded = true }
            return
        }
        guard let live = liveChildToolBlock(childSessionId: childId) else {
            // Between tools, starting up, or finished: the agent's own sheet is
            // the right destination then — there is no tool to show.
            log.info("[agent-tap] child \(childId.prefix(8)) has no running tool — opening the agent sheet")
            withAnimation { expanded = true }
            return
        }
        log.info("[agent-tap] child \(childId.prefix(8)) running a tool — opening its live view")
        childToolTarget = ChildToolTarget(sessionId: childId, block: live.block)
    }

}

/// [T-agent-inner-tool-front] The tool block a sub agent is executing right
/// now, or nil when it is between tools / starting / finished.
///
/// Scans newest-first: `.reversed()` on `messages` alone still walks each
/// message's blocks forward, which would return the FIRST active block of the
/// newest message rather than the one the agent is on now.
@MainActor
func liveChildToolBlock(childSessionId: String?) -> (block: AssistantBlock, snapshot: ToolSnapshotItem?)? {
    guard let childSessionId, let vm = ViewModelCache.shared.get(for: childSessionId) else { return nil }
    for msg in vm.messages.reversed() {
        for b in msg.blocks.reversed() where b.toolStatus != nil {
            switch b.toolStatus {
            case .streaming, .running:
                // The child's own snapshots — the parent's array is keyed by
                // the parent's tool ids and would never match.
                return (b, vm.toolSnapshots.first { $0.id == b.toolUseId })
            default: continue
            }
        }
    }
    return nil
}

extension FloatingToolBar {
    /// The collapsed bar, evaluated against an explicit clock.
    ///
    /// [T-toolbar-collapsed-bounds] Bounds-checked like `displayedBlock`: the
    /// parent only builds the bar for a non-empty list, but that check is one
    /// SwiftUI evaluation earlier, and the agent loop can clear the blocks in
    /// between. An out-of-range index renders nothing instead of trapping.
    fileprivate func collapsedBar(now: Date) -> some View {
        collapsedBar(now: now, facts: blockFacts)
    }

    private func collapsedBar(now: Date, facts: [BlockFacts]) -> some View {
        var copy = self
        copy.now = now
        let idx = copy.displayedIdx(in: facts)
        return Group {
            if copy.toolBlocks.indices.contains(idx) {
                collapsedBarContent(block: copy.toolBlocks[idx], idx: idx)
            }
        }
    }

    private func collapsedBarContent(block: AssistantBlock, idx: Int) -> some View {
        ZStack(alignment: .bottomLeading) {
            ToolStatusBar(
                block: block,
                toolBlocks: toolBlocks,
                displayedIdx: idx,
                expanded: $expanded,
                selectedIdx: $selectedIdx,
                selectedAt: $selectedAt,
                leadingInset: toolPreviewEnabled ? Self.thumbnailWidth + 18 : 0
            )

            if toolPreviewEnabled {
                ToolPreviewThumbnail(
                    block: block,
                    snapshot: toolSnapshots.first(where: { $0.id == block.toolUseId }),
                    browserPool: browserPool,
                    onTap: { openTool(block) }
                )
                // [T-tool-preview-longpress-close] Long-press offers to turn the
                // preview off. Mounted here, not inside ToolPreviewThumbnail,
                // because that view renders itself again for a sub agent's
                // inner tool and the menus would nest.
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
                .contextMenu {
                    Button(role: .destructive) {
                        Self.closeToolPreview()
                    } label: {
                        PsycheLabel(AppLocalized("Close Preview Window"), icon: .eyeSlash)
                    }
                }
                .offset(x: 10)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: idx)
    }

    /// Turns the preview off and says where to turn it back on. Static and
    /// writing UserDefaults directly, so the menu action captures no view
    /// (see [T-ios-crash-objectdestroy-composer-uaf]); every
    /// `@AppStorage("toolPreviewEnabled")` reader refreshes from the store.
    /// Menu toggle for the status bar's long-press. Read when the menu opens,
    /// so the checkmark always matches the setting; turning it off goes
    /// through `closeToolPreview()` for the same where-to-re-enable toast.
    static var toolPreviewBinding: Binding<Bool> {
        Binding(
            get: { (UserDefaults.standard.object(forKey: "toolPreviewEnabled") as? Bool) ?? true },
            set: { on in
                if on { UserDefaults.standard.set(true, forKey: "toolPreviewEnabled") } else { closeToolPreview() }
            })
    }

    static func closeToolPreview() {
        UserDefaults.standard.set(false, forKey: "toolPreviewEnabled")
        PsycheToast.show(AppLocalized("Preview window closed. You can turn it back on in Settings > Appearance."),
                        duration: 3.2, systemImage: "eye.slash")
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

    @State var browserSnapshot: UIImage?
    @State var snapshotTimer: Timer?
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
            startBrowserTimer()
            if isLive && isCurrentShell { resourceMonitor.start() }
            PsycheOpenURLBroker.shared.toolSheetVisible = true
        }
        .onDisappear {
            stopBrowserTimer()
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
