import Combine
import SwiftUI
import UIKit
import WebKit

struct ToolPreviewThumbnail: View {
    @ObservedObject var block: AssistantBlock
    var snapshot: ToolSnapshotItem?
    var browserPool: BrowserTabPool?
    var onTap: () -> Void
    @State var browserSnapshot: UIImage?
    @State var snapshotTimer: Timer?
    @StateObject var resourceMonitor = SystemResourceMonitor()

    /// True while the SUB AGENT IS RUNNING A TOOL — any tool, not just the
    /// browser.
    ///
    /// Deliberately not "is a delegate block": an agent that is starting up or
    /// has finished needs no marking, and its own thumbnail is already
    /// unmistakable. What needs marking is a tile standing for work happening
    /// one level down — the tap goes to that child's tool, not to the parent's.
    /// Keyed on the child having a live tool at all, because the earlier
    /// `== "browser_use"` test left the glow off for every other tool the
    /// child runs (shell_execute, text, file_read …), which is most of them.
    private var isSubAgentTool: Bool {
        // Same question the preview asks: is this agent inside a tool right
        // now. One source of truth, so the ring and the content never disagree.
        guard case .delegateTool = block.kind else { return false }
        return liveChildToolBlock(childSessionId: block.helperChildSessionId) != nil
    }

    var isLive: Bool {
        if case .streaming = block.toolStatus { return true }
        if case .running = block.toolStatus { return true }
        return false
    }

    var body: some View {
        Group {
            // [T-agent-thumbnail-json] An agent block always renders through
            // its own thumbnail: its tool_result is a JSON payload (and the
            // wait→background conversion persists one as a text snapshot),
            // which the generic text-snapshot branch below would print raw.
            if case .delegateTool = block.kind {
                // [T-agent-inner-tool-front] One preview per sub agent, whose
                // CONTENT follows its state: while it is inside a tool, show
                // that tool exactly as the parent's own tools are shown (the
                // live browser page for browser_use, snapshot/diff/text for the
                // rest); otherwise — starting, between tools, finished — its
                // own card. The agent shares the parent's browser pool, so the
                // live page needs nothing extra here.
                if let inner = liveChildToolBlock(childSessionId: block.helperChildSessionId) {
                    ToolPreviewThumbnail(block: inner.block, snapshot: inner.snapshot,
                                         browserPool: browserPool, onTap: onTap)
                } else {
                    HelperThumbnailView(block: block)
                }
            } else if case .userAskTool = block.kind {
                // [T-user-ask-thumbnail] Its own tile, ahead of the snapshot
                // branches: the persisted snapshot is the result JSON, and the
                // live content is the "Tool: user_ask" stream placeholder.
                UserAskSummaryView(block: block, compact: true)
            } else if let snapshot, let snapshotImage = loadSnapshotImage(snapshot) {
                Image(uiImage: snapshotImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 100, height: 65)
                    .clipped()
            } else if let snapshot, case .text = snapshot.snapshot.type, let text = snapshot.snapshot.text {
                if case .fileEditTool = block.kind {
                    diffPreview
                } else {
                    snapshotTextPreview(text)
                }
            } else {
                switch block.kind {
                case .browserTool:
                    browserPreview
                case .fileEditTool:
                    diffPreview
                default:
                    textPreview
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // [T-agent-thumbnail-accent] A sub agent's tile is marked as one
        // whatever it happens to be showing. The agent block's preview swaps to
        // the live browser page while the child is inside browser_use, and that
        // branch used to look exactly like the parent's own browser tool — same
        // frame, same neutral hairline — so the one tile whose tap goes
        // somewhere else was the one tile you could not identify.
        //
        // The gradient reaches in from the edges rather than tinting the whole
        // tile: the preview underneath is the content, and a flat wash over a
        // live page or a text snapshot would hurt legibility for no gain.
        .overlay {
            if isSubAgentTool {
                // A ring hugging the edge, not a wash over the tile: an inset
                // stroke blurred just enough to read as a glow. At ~6pt on a
                // 100x65 tile it covers about a tenth of the area and leaves
                // the preview underneath legible.
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(HelperAccent.color.opacity(0.55), lineWidth: 6)
                    .blur(radius: 4)
                    // The blur spreads past the corner radius; clip it back to
                    // the tile so the glow stays inside and the rounded corners
                    // are not smeared square.
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
            }
        }
        // The sub agent marker is the inner glow alone — the tile keeps the
        // same hairline every other tool has. A violet border on top of the
        // glow read as an alert rather than an accent.
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(UIColor.separator).opacity(0.4), lineWidth: 0.5)
        )
        .overlay(alignment: .bottom) {
            if isLive && isShell {
                Text("\(resourceMonitor.formattedCPU)  \(resourceMonitor.formattedMem(compact: true))")
                    .font(.system(size: 5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.6))
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 3)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onAppear {
            if isLive && isShell { resourceMonitor.start() }
        }
        .onDisappear { resourceMonitor.stop() }
        .onChange(of: isLive) { live in
            if live && isShell { resourceMonitor.start() } else { resourceMonitor.stop() }
        }
    }

    /// Text preview from snapshot data (persisted last N lines).
    private func snapshotTextPreview(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(previewHeader)
                .font(.system(size: 6, weight: .bold, design: isShell ? .monospaced : .default))
                .foregroundStyle(isShell ? .white : .white.opacity(0.45))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .padding(.bottom, 1)

            Text(lastLines(text, count: 12))
                .font(.system(size: 4, design: .monospaced))
                .foregroundStyle(accentColor.opacity(0.85))
                .lineLimit(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .padding(.bottom, 3)
        }
        .frame(width: 100, height: 65, alignment: .topLeading)
        .clipped()
        .background(Color(red: 0.12, green: 0.12, blue: 0.14))
    }

    /// Load image from a snapshot's mediaRef.
    private func loadSnapshotImage(_ item: ToolSnapshotItem) -> UIImage? {
        guard case .image = item.snapshot.type,
              let ref = item.snapshot.mediaRef else { return nil }
        let url = item.mediaResolver(ref)
        // Use cached thumbnail if available (200px max for 100pt @2x)
        let cacheKey = "thumb:\(url.path)"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            return cached
        }
        // Downsample synchronously on first access (small target = fast),
        // then cache for subsequent scrolls.
        guard let data = try? Data(contentsOf: url),
              let thumb = downsampleImageData(data, maxPixelSize: 200) else {
            return nil
        }
        NativeMediaImageCache.shared.set(thumb, for: cacheKey)
        return thumb
    }

    private var textPreview: some View {
        let displayText: String = {
            let isFileStreamKind: Bool = {
                if case .fileWriteTool = block.kind { return true }
                if case .fileEditTool = block.kind { return true }
                return false
            }()
            if isFileStreamKind, let liveContent = block.streamingFileContent, !liveContent.isEmpty {
                return liveContent
            }
            return block.content
        }()
        return VStack(alignment: .leading, spacing: 0) {
            Text(previewHeader)
                .font(.system(size: 6, weight: .bold, design: isShell ? .monospaced : .default))
                .foregroundStyle(isShell ? .white : .white.opacity(0.45))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .padding(.bottom, 1)

            Text(lastLines(displayText, count: 12))
                .font(.system(size: 4, design: .monospaced))
                .foregroundStyle(accentColor.opacity(0.85))
                .lineLimit(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .padding(.bottom, 3)
        }
        .frame(width: 100, height: 65, alignment: .topLeading)
        .clipped()
        .background(Color(red: 0.12, green: 0.12, blue: 0.14))
    }

    /// Diff-style mini preview for file_edit thumbnails.
    private var diffPreview: some View {
        let editStrings: (oldString: String, newString: String)? = {
            guard let json = block.toolInputArgs,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let old = dict["old_string"] as? String,
                  let new = dict["new_string"] as? String else { return nil }
            return (old, new)
        }()
        let oldText = editStrings?.oldString ?? block.streamingFileContent ?? ""
        let newText = editStrings?.newString ?? ""

        return VStack(alignment: .leading, spacing: 0) {
            Text(previewHeader)
                .font(.system(size: 6, weight: .bold))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .padding(.bottom, 1)

            if !oldText.isEmpty {
                Text(lastLines(oldText, count: 6).split(separator: "\n", omittingEmptySubsequences: false).map { "- " + $0 }.joined(separator: "\n"))
                    .font(.system(size: 4, design: .monospaced))
                    .foregroundStyle(Color(red: 1, green: 0.4, blue: 0.4).opacity(0.85))
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            if !newText.isEmpty {
                Text(lastLines(newText, count: 6).split(separator: "\n", omittingEmptySubsequences: false).map { "+ " + $0 }.joined(separator: "\n"))
                    .font(.system(size: 4, design: .monospaced))
                    .foregroundStyle(Color(red: 0.4, green: 1, blue: 0.4).opacity(0.85))
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
        .frame(width: 100, height: 65, alignment: .topLeading)
        .clipped()
        .background(Color(red: 0.12, green: 0.12, blue: 0.14))
    }

    private var browserPreview: some View {
        Group {
            if let img = browserSnapshot {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 100, height: 65)
                    .clipped()
            } else {
                ZStack {
                    Color(red: 0.12, green: 0.12, blue: 0.14)
                    PsycheIconView(systemName: "globe")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.2))
                }
                .frame(width: 100, height: 65)
            }
        }
        .onAppear {
            startBrowserTimer()
            loadThumbnailIfNeeded()
        }
        .onDisappear { stopBrowserTimer() }
        .onChange(of: block.imageFilePath) { _ in
            loadThumbnailIfNeeded()
        }
    }

    /// Load a small thumbnail for the tool capsule preview asynchronously.
    /// Downsample to 2x display size (200x130) to avoid GPU overdraw.
    private func loadThumbnailIfNeeded() {
        guard browserSnapshot == nil, let path = block.imageFilePath else { return }
        // Check cache first
        let cacheKey = "thumb:\(path)"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            browserSnapshot = cached
            return
        }
        Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
            // 200px = 100pt × 2x retina
            guard let thumb = downsampleImageData(data, maxPixelSize: 200) else { return }
            NativeMediaImageCache.shared.set(thumb, for: cacheKey)
            await MainActor.run {
                self.browserSnapshot = thumb
            }
        }
    }

    func startBrowserTimer() {
        takeBrowserSnapshot()
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            takeBrowserSnapshot()
        }
        snapshotTimer = timer
    }

    func stopBrowserTimer() {
        snapshotTimer?.invalidate()
        snapshotTimer = nil
    }

    func takeBrowserSnapshot() {
        guard let manager = browserPool?.activeManager else { return }
        Task { @MainActor in
            let config = WKSnapshotConfiguration()
            if let img = try? await manager.webView.takeSnapshot(configuration: config) {
                browserSnapshot = img
            }
        }
    }

    private var previewHeader: String {
        switch block.kind {
        case .shellTool(let cmd): return cmd.isEmpty ? "$ shell" : "$ \(cmd)"
        case .fileReadTool(let p):
            let name = (p as NSString).lastPathComponent
            return (!p.isEmpty && name != "/" && name.contains(".")) ? name : AppLocalized("Read file")
        case .fileWriteTool(let p):
            let name = (p as NSString).lastPathComponent
            return (!p.isEmpty && name != "/" && name.contains(".")) ? name : AppLocalized("Write file")
        case .fileEditTool(let p):
            let name = (p as NSString).lastPathComponent
            return (!p.isEmpty && name != "/" && name.contains(".")) ? name : AppLocalized("Edit file")
        case .browserTool(let a): return a
        case .readImageTool(let p):
            let name = (p as NSString).lastPathComponent
            return (!p.isEmpty && name != "/" && name.contains(".")) ? name : AppLocalized("Read image")
        case .memoryTool(let a): return a
        case .userAskTool: return AppLocalized("Question for you")
        default: return ""
        }
    }

    private var isShell: Bool {
        if case .shellTool = block.kind { return true }
        return false
    }

    var accentColor: Color {
        switch block.kind {
        case .shellTool: return .green
        case .fileReadTool: return .cyan
        case .fileWriteTool: return .blue
        case .fileEditTool: return .orange
        case .browserTool: return .blue
        case .readImageTool: return .purple
        case .memoryTool: return .pink
        case .delegateTool: return HelperAccent.color
        case .userAskTool: return .accentColor
        case .info: return .secondary
        case .text: return .primary
        case .thinking: return .blue
        }
    }

    private func lastLines(_ text: String, count: Int) -> String {
        let lines = text.components(separatedBy: "\n")
        return lines.suffix(count).joined(separator: "\n")
    }
}

/// Bottom status bar: status icon + description + counter + expand chevron.
/// Background for the collapsed floating tool-status bar.
///
/// iOS 26+: Liquid Glass. This bar floats over the live message list, so the
/// material has real, moving content to sample — the case glass is actually for,
/// and the opposite of `FolderSurface`, which had to fall back to a sampled
/// constant precisely because it had nothing but flat list background behind it.
///
/// The hairline stroke and the hand-rolled shadow are both dropped on the glass
/// path: the material renders its own edge and shadow, and stacking the old ones
/// on top reads as a dark halo plus a doubled border (same finding as the FAB and
/// composer conversions). Sub-26 keeps the original fill + stroke + shadow
/// byte-for-byte.
///
/// The bar's content (status icon, title, pager) is *inside* the modified view,
/// not `.overlay`-ed on it — `.glassEffect` composites the material above the
/// view it modifies, so an overlay would be painted under the glass and vanish.
/// That was the FAB regression; keeping the content as the modifier's `content`
/// is what avoids it here.
