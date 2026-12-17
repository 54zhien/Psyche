import Combine
import SwiftUI
import UIKit
import WebKit

private struct ToolStatusBarSurface: ViewModifier {
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.15, alpha: 1) : UIColor.systemBackground }))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(UIColor.separator).opacity(0.3), lineWidth: 0.5)
                )
                .shadow(color: Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.08, alpha: 0.75) : UIColor(white: 0, alpha: 0.12) }), radius: 8, x: 0, y: 4)
        }
    }
}

struct ToolStatusBar: View {
    @ObservedObject var block: AssistantBlock
    let toolBlocks: [AssistantBlock]
    let displayedIdx: Int
    @Binding var expanded: Bool
    @Binding var selectedIdx: Int?
    /// [T-agent-manual-hold] Stamped when the user picks with the arrows, so
    /// the owner can expire the manual choice after a minute.
    @Binding var selectedAt: Date
    var leadingInset: CGFloat = 0

    var body: some View {
        let title = displayTitle
        HStack(spacing: 2) {
            HStack(spacing: 2) {
                statusIcon

                // [T-step-timestamp v2 aa8b1128] Inline HH:mm:ss prefix removed
                // — see ToolLiveSheet.sheetNavBar for the new "start +
                // elapsed" display, surfaced only inside the tapped-open
                // detail sheet so the always-visible status bar stays clean.

                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ChatColors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { expanded = true } }

                Spacer(minLength: 1)
            }
            // [T-tool-preview-longpress-close] Long-press toggles the preview
            // window — the only in-place way to bring it back once closed.
            // Only the status/title area carries the menu: the pager arrows
            // own a long-press of their own (jump to the end), and a menu over
            // them would fire on the same hold. The preview is an opaque card
            // because the bar's glass does not survive the lift snapshot.
            .contentShape(Rectangle())
            .contextMenu {
                Toggle(isOn: FloatingToolBar.toolPreviewBinding) {
                    PsycheLabel(AppLocalized("Tool Preview Window"), systemName: "rectangle.inset.topleft.filled")
                }
            } preview: {
                MessageContextMenuPreview(text: title)
            }

            if toolBlocks.count > 1 {
                HStack(spacing: 2) {
                    // [T-tool-pager-longpress] Tap steps one, long-press jumps
                    // to the end. A conversation routinely runs past a hundred
                    // tool calls (reported at 61/109), and reaching either end
                    // by tapping meant dozens of taps.
                    pagerButton(
                        glyph: "chevron.left",
                        enabled: displayedIdx > 0,
                        step: { move(to: (selectedIdx ?? displayedIdx) - 1) },
                        jump: { move(to: 0) })

                    // [T-tool-pager-label] The pager walks every tool block in
                    // the CONVERSATION — a browser, not a progress bar. A rule
                    // and a wrench glyph used to sit here saying so; both were
                    // dropped as visual noise (they cost width on a one-line
                    // bar and the glyph named nothing a reader could act on).
                    // The accessibility label is now the only place that
                    // spells out what the count means, so it has to stay.
                    Text("\(displayedIdx + 1)/\(toolBlocks.count)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ChatColors.secondaryText)
                        .accessibilityLabel(
                            AppLocalized("Tool call") + " \(displayedIdx + 1) / \(toolBlocks.count)")

                    pagerButton(
                        glyph: "chevron.right",
                        enabled: displayedIdx < toolBlocks.count - 1,
                        step: { move(to: (selectedIdx ?? displayedIdx) + 1) },
                        jump: { move(to: toolBlocks.count - 1) })
                }
            }
        }
        .padding(.leading, leadingInset > 0 ? leadingInset : 12)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .frame(minHeight: 38)
        .frame(maxWidth: .infinity)
        .modifier(ToolStatusBarSurface())
    }

    /// [T-tool-pager-longpress] The one place the pager's manual selection is
    /// written, so a step and a jump cannot drift apart.
    ///
    /// Clamped rather than guarded: every caller already computes an in-range
    /// target and the buttons are disabled at the ends, but a clamp here means
    /// no future caller can walk the index out of bounds.
    func move(to idx: Int) {
        guard !toolBlocks.isEmpty else { return }
        let target = min(max(idx, 0), toolBlocks.count - 1)
        guard target != displayedIdx else { return }
        withAnimation {
            selectedIdx = target
            // [T-agent-manual-hold] Stamping this is what suppresses auto-follow
            // for the next minute — a jump is a manual pick like any other, so
            // it must not skip the stamp or the bar would slide out from under
            // the user immediately after they arrived.
            selectedAt = Date()
        }
    }

    /// [T-tool-pager-longpress] One pager arrow: tap steps, long-press jumps to
    /// that end.
    ///
    /// Raw gestures on the glyph rather than a `Button` + `simultaneousGesture`.
    /// A Button's own tap and an attached long press both fire on a long hold,
    /// so the jump would land with a stray one-step move on top of it;
    /// `onTapGesture` and `onLongPressGesture` on the same view are mutually
    /// exclusive — the tap only completes if the press ends before the
    /// long-press threshold.
    ///
    /// The trade of losing `Button` is that `.disabled` no longer suppresses
    /// input for us (it gates Buttons and controls, not bare gesture
    /// modifiers), so `enabled` is checked INSIDE both handlers. That is the
    /// out-of-range guard: at either end the arrow is inert, not clamping to
    /// where it already sits. `move(to:)` clamps as well, so the index cannot
    /// go out of bounds even if this check were ever dropped.
    @ViewBuilder
    private func pagerButton(glyph: String,
                             enabled: Bool,
                             step: @escaping () -> Void,
                             jump: @escaping () -> Void) -> some View {
        PsycheIconView(systemName: glyph, size: 10, fallbackWeight: .semibold)
            .foregroundStyle(enabled ? ChatColors.primaryText : ChatColors.tertiaryText)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { step() } }
            .onLongPressGesture(minimumDuration: 0.4) {
                guard enabled else { return }
                // Light, matching the codebase's other confirmatory long-press
                // (FileBrowserView's copy-path). The jump moves the bar a long
                // way with no travel to watch, so the tick is what tells the
                // user it took.
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                jump()
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityRespondsToUserInteraction(enabled)
    }

    @ViewBuilder
    var statusIcon: some View {
        switch block.toolStatus {
        case .streaming, .running:
            ProgressView()
                .scaleEffect(0.6)
                .frame(width: 16, height: 16)
        case .success:
            PsycheIconView(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.green)
        case .failed:
            PsycheIconView(.closeCircleFilled, size: 15)
                .foregroundStyle(.red)
        case .cancelled:
            PsycheIconView(.stopCircleFilled, size: 15)
                .foregroundStyle(.yellow)
        case nil:
            EmptyView()
        }
    }

    private var displayTitle: String {
        if let s = block.toolSummary, !s.isEmpty { return s }
        return block.toolDescription
    }
}

// MARK: - Step Timestamp Formatter

/// [T-step-timestamp aa8b1128] Shared HH:mm:ss formatter for the "this
/// step started at..." annotation that lives on every tool capsule and
/// on the bottom Tool Status Bar. Single static instance so we don't
/// pay the DateFormatter alloc on every recompose. Locale-independent
/// numeric format ("posix" + HH:mm:ss) so a CJK locale renders the same
/// glyphs as an English locale.
enum PsycheStepTimestampFormatter {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }

    /// [T-step-timestamp v2 aa8b1128] Short "elapsed-or-final duration"
    /// label for the tool detail header. Format:
    ///   < 60s   → "3s"
    ///   < 1h    → "2m30s" (drops the seconds suffix when seconds == 0)
    ///   ≥ 1h    → "1h12m"
    /// When `stillRunning` is true the result is suffixed "…" so the
    /// header reads "12s…" while the tool is in flight.
    /// Negative values clamp to 0; non-finite values render as "0s".
    static func duration(seconds: TimeInterval, stillRunning: Bool = false) -> String {
        let safe = (seconds.isFinite && seconds > 0) ? seconds : 0
        let totalSecs = Int(safe.rounded())
        let base: String
        if totalSecs < 60 {
            base = "\(totalSecs)s"
        } else if totalSecs < 3600 {
            let m = totalSecs / 60
            let s = totalSecs % 60
            base = s == 0 ? "\(m)m" : "\(m)m\(s)s"
        } else {
            let h = totalSecs / 3600
            let m = (totalSecs % 3600) / 60
            base = m == 0 ? "\(h)h" : "\(h)h\(m)m"
        }
        return stillRunning ? "\(base)…" : base
    }
}

/// [T-agent-thumbnail-accent] A sub agent's live tool, addressed by the child
/// session it belongs to. `Identifiable` on the block's id so `.sheet(item:)`
/// re-presents when the child moves on to a different tool.
struct ChildToolTarget: Identifiable {
    let sessionId: String
    let block: AssistantBlock
    var id: String { block.toolUseId ?? block.id.uuidString }
}
