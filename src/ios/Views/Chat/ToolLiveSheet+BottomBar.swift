import Combine
import SwiftUI
import UIKit
import WebKit

extension ToolLiveSheet {
    // MARK: - Bottom bar: tool status + navigation

    var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()

            // Tool info row
            HStack(spacing: 8) {
                statusIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(toolTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ChatColors.primaryText)
                        .lineLimit(1)
                    Text(toolSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(ChatColors.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                // [T-step-timestamp v3-fix aa8b1128] Trailing column in the
                // detail-view bottom bar: duration on top, the step's
                // HH:mm:ss start time on a smaller / lighter line right
                // beneath it. This is where the user goes to inspect a
                // single step, so the timestamp lives here instead of on
                // every pill in the message list.
                let dur = block.toolDuration ?? currentSnapshot?.snapshot.duration
                if dur != nil || block.toolStartTime != nil {
                    VStack(alignment: .trailing, spacing: 1) {
                        if let dur {
                            Text(Self.formatDuration(dur))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ChatColors.tertiaryText)
                        }
                        if let started = block.toolStartTime {
                            Text(PsycheStepTimestampFormatter.string(from: started))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(ChatColors.tertiaryText.opacity(0.75))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // Navigation row: |< ... Live ... >|
            HStack {
                Button {
                    if currentIdx > 0 { withAnimation { currentIdx -= 1 } }
                } label: {
                    PsycheIconView(systemName: "backward.end.fill", size: 18)
                        .foregroundStyle(currentIdx > 0 ? ChatColors.primaryText : ChatColors.tertiaryText)
                }
                .disabled(currentIdx <= 0)

                Spacer()

                if isLive {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                        Text("Live")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ChatColors.primaryText)
                    }
                } else {
                    Text("\(currentIdx + 1) / \(toolBlocks.count)")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(ChatColors.secondaryText)
                }

                Spacer()

                Button {
                    if currentIdx < toolBlocks.count - 1 { withAnimation { currentIdx += 1 } }
                } label: {
                    PsycheIconView(systemName: "forward.end.fill", size: 18)
                        .foregroundStyle(currentIdx < toolBlocks.count - 1 ? ChatColors.primaryText : ChatColors.tertiaryText)
                }
                .disabled(currentIdx >= toolBlocks.count - 1)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .background(Color(UIColor.systemBackground))
    }

    // MARK: - Helpers

    @ViewBuilder
    var statusIcon: some View {
        switch block.toolStatus {
        case .streaming, .running:
            ProgressView()
                .scaleEffect(0.7)
                .frame(width: 20, height: 20)
        case .success:
            PsycheIconView(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.green)
        case .failed:
            PsycheIconView(.closeCircleFilled, size: 18)
                .foregroundStyle(.red)
        case .cancelled:
            PsycheIconView(.stopCircleFilled, size: 18)
                .foregroundStyle(.yellow)
        case nil:
            EmptyView()
        }
    }

    private var toolTitle: String {
        switch block.kind {
        case .shellTool: return "Psyche is using Shell"
        case .fileReadTool: return "Psyche is reading File"
        case .fileWriteTool: return "Psyche is using Editor"
        case .fileEditTool: return "Psyche is editing File"
        case .browserTool: return "Psyche is using Browser"
        case .readImageTool: return "Psyche is reading Image"
        case .memoryTool: return "Psyche is using Memory"
        case .delegateTool: return "Psyche is using an Agent"
        case .userAskTool: return "Psyche is asking you"
        case .info: return "Psyche"
        case .text: return "Psyche"
        case .thinking: return "Psyche"
        }
    }

    private var toolSubtitle: String {
        let raw = if let s = block.toolSummary, !s.isEmpty { s } else { block.toolDescription }
        return raw.replacingOccurrences(of: "\n", with: " ")
    }

    var contentHeader: String {
        switch block.kind {
        case .shellTool(let cmd): return cmd
        case .fileReadTool(let p): return (p as NSString).lastPathComponent
        case .fileWriteTool(let p): return (p as NSString).lastPathComponent
        case .fileEditTool(let p): return (p as NSString).lastPathComponent
        case .browserTool(let a): return a
        case .readImageTool(let p): return (p as NSString).lastPathComponent
        case .memoryTool(let a): return a
        default: return ""
        }
    }

    var accentColor: Color {
        switch block.kind {
        case .shellTool: return .green
        case .fileReadTool: return .primary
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

    private static func formatDuration(_ dur: TimeInterval) -> String {
        if dur < 1 { return String(format: "%.1fs", dur) }
        if dur < 60 { return String(format: "%.0fs", dur) }
        let mins = Int(dur) / 60
        let secs = Int(dur) % 60
        return "\(mins)m \(secs)s"
    }

    // MARK: - Browser snapshot timer

    func startBrowserTimer() {
        guard case .browserTool = block.kind else { return }
        takeBrowserSnapshot()
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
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
}
