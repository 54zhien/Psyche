//
//  ComposerSurface.swift
//  Psyche - chat page (AIChatView)
//
//  Surfaces of the composer and the floating buttons: FloatingCircleButtonSurface
//  (scroll / download buttons, also used by BrowserSheetView), the shared
//  single-capsule composer geometry + ComposerInputRowLayout + ComposerSurface
//  (used by AIChatView and BotRoomChatView) and ComposerContextGlow
//  (context-usage glow). The "Swipe-to-Send Hint" note at the end documents
//  SwipeToSendHint, which lives in ChatInputBar.swift.
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Composer Geometry

/// Geometry of the unified single-capsule composer shared by the main chat and
/// group chat rooms.
///
/// One capsule (no detached leading/trailing halves) rests at `baseHeight`
/// (64 pt) with a 32 pt corner radius. When edge-to-edge, the outer inset is
/// `concentricEdgeInset(forCapsuleHeight: baseHeight)` so the capsule's corner
/// circle centers coincide with the physical display corner circle centers.
/// The corner radius stays fixed at 32 while the capsule grows multiline so
/// the corner curve never jumps or changes shape mid-edit.
///
/// The send ellipse is concentric with the capsule's trailing cap: both are
/// vertically centred, and the ellipse's 12 pt trailing inset equals
/// `cornerRadius - sendSize.height / 2` (32 - 20) = `(baseHeight - 40) / 2`,
/// so the capsule's right-edge arc centre and the ellipse's arc centre are
/// the same point.
enum PsycheComposerGeometry {
    static let baseHeight: CGFloat = 64
    static let cornerRadius: CGFloat = baseHeight / 2
    static let horizontalPadding: CGFloat = 12
    /// Also the send ellipse's trailing inset: 32 - 20 = 12, concentric with
    /// the capsule's trailing cap. Keep `horizontalPadding` equal to
    /// `cornerRadius - sendSize.height / 2`.
    static let verticalPadding: CGFloat = (baseHeight - sendSize.height) / 2
    static let controlSpacing: CGFloat = PsycheMetrics.Composer.buttonSpacing
    /// Horizontal ellipse (wider than tall) for the send/queue/stop control.
    static let sendSize = CGSize(width: 68, height: 40)
    /// Distance kept above the keyboard when raised (unchanged from before).
    static let raisedBottomSpacing: CGFloat = 12

    /// Single capsule outline: constant radius, continuous vertical growth.
    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
    }

    /// Outer margins around the capsule.
    ///
    /// - Edge-to-edge (phone): horizontal inset is the concentric inset for the
    ///   resting capsule (16 fallback on Home-button devices, max(12, R - 32)
    ///   on Face ID screens). At rest the bottom inset is the same distance
    ///   from the physical screen bottom; with the keyboard raised it is the
    ///   fixed `raisedBottomSpacing` above the keyboard instead.
    /// - Full-width on regular width (iPad): 16 pt side margins, 8 pt bottom
    ///   at rest, 12 pt when raised.
    /// - Widths away from the screen edge (regular width / non-phone): rests at
    ///   `outerMarginH` / `outerMarginBottom`.
    @MainActor
    static func outerInsets(edgeToEdge: Bool, raised: Bool) -> EdgeInsets {
        let horizontal: CGFloat
        if edgeToEdge {
            horizontal = PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: baseHeight)
        } else {
            horizontal = PsycheMetrics.Composer.outerMarginH
        }
        let bottom: CGFloat
        if raised {
            bottom = raisedBottomSpacing
        } else if edgeToEdge {
            bottom = horizontal - PsycheDisplayGeometry.bottomSafeAreaInset
        } else {
            bottom = PsycheMetrics.Composer.outerMarginBottom
        }
        return EdgeInsets(top: 0, leading: horizontal, bottom: bottom, trailing: horizontal)
    }
}

/// Horizontal row inside the unified capsule, shared by the main chat composer
/// and room composers.
///
/// Five fixed slots, left to right:
/// `[leading (+), field, center (edit-exit), trailing (mic), send]`.
/// A slot rendered as a zero-size placeholder (`Color.clear.frame(width: 0,
/// height: 0)`) is skipped and adds no spacing, so a host with fewer controls
/// (the room composer has only the field and send) gets a clean field row.
///
/// Sizing & reveal:
/// - The capsule height is `max(minHeight, tallestContent + 2 * verticalPadding)`,
///   so the field grows multiline while the controls stay vertically centered.
/// - `sendReveal` (0...1, animatable) reserves `send.width + spacing` on the
///   trailing side so the trailing control (mic) is pushed left and the field
///   narrows. The send control itself never slides: it always sits at its
///   final slot (`trailing inset = horizontalPadding`, concentric with the
///   capsule cap) and the view fades/scales it in place. The spring may
///   overshoot past 1 slightly (and undershoot below 0 on the way back), which
///   is what gives the mic its elastic push-and-settle rather than a hard stop.
///   When `sendReveal` is 0 the trailing side of the field extends to the
///   capsule's right padding.
struct ComposerInputRowLayout: Layout, Animatable {
    var sendReveal: CGFloat
    var spacing: CGFloat = PsycheComposerGeometry.controlSpacing
    var horizontalPadding: CGFloat = PsycheComposerGeometry.horizontalPadding
    var verticalPadding: CGFloat = PsycheComposerGeometry.verticalPadding
    var minHeight: CGFloat = PsycheComposerGeometry.baseHeight

    var animatableData: CGFloat {
        get { sendReveal }
        set { sendReveal = newValue }
    }

    private struct RowFrames {
        var leading: CGRect
        var field: CGRect
        var center: CGRect
        var trailing: CGRect
        var send: CGRect
        var height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            width = 320
        }
        let frames = resolvedFrames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = resolvedFrames(width: bounds.width, subviews: subviews)
        let placements: [CGRect] = [frames.leading, frames.field, frames.center, frames.trailing, frames.send]
        for (view, frame) in zip(subviews, placements) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func resolvedFrames(width: CGFloat, subviews: Subviews) -> RowFrames {
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let centerSize = subviews[2].sizeThatFits(.unspecified)
        let trailingSize = subviews[3].sizeThatFits(.unspecified)
        let sendSize = subviews[4].sizeThatFits(.unspecified)

        // Allow a little spring overshoot past the endpoints: the mic/field
        // overshoot left slightly on the way in (the elastic "q弹" push) and
        // snap back to rest. Clamped so a wild release can never invert layout.
        let reveal = min(1.06, max(-0.04, sendReveal))
        let leadingW = leadingSize.width > 0.5 ? leadingSize.width : 0
        let centerW = centerSize.width > 0.5 ? centerSize.width : 0
        let trailingW = trailingSize.width > 0.5 ? trailingSize.width : 0
        let sendW = sendSize.width > 0.5 ? sendSize.width : 0

        // Left side: leading control (when present) is pinned to the capsule's
        // horizontal padding; the field begins after it plus one control gap.
        let fieldX = horizontalPadding + (leadingW > 0 ? leadingW + spacing : 0)

        // Right side: anchor from the trailing edge inward, reserving room for
        // the send ellipse in proportion to the reveal progress so the trailing
        // control (mic) and the field shift smoothly left as Send appears.
        let sendReserve = reveal * (sendW > 0 ? sendW + spacing : 0)
        let trailingEdge = width - horizontalPadding - sendReserve
        let trailingX = trailingEdge - trailingW
        let centerEdge = trailingW > 0 ? trailingX - spacing : trailingEdge
        let centerX = centerEdge - centerW
        let fieldRight = centerW > 0 ? centerX - spacing : centerEdge
        let fieldWidth = max(0, fieldRight - fieldX)

        let fieldSize = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        let tallest = max(fieldSize.height,
                          leadingSize.height, centerSize.height,
                          trailingSize.height, sendSize.height)
        let height = max(minHeight, tallest + 2 * verticalPadding)

        // Send stays at its final slot the whole time (concentric with the
        // capsule's trailing cap); only its opacity/scale animate in place, so
        // it never slides in from outside the clipped edge.
        let sendX = width - horizontalPadding - sendW

        return RowFrames(
            leading: CGRect(
                x: horizontalPadding,
                y: (height - leadingSize.height) / 2,
                width: leadingSize.width,
                height: leadingSize.height
            ),
            field: CGRect(
                x: fieldX,
                y: (height - fieldSize.height) / 2,
                width: fieldWidth,
                height: fieldSize.height
            ),
            center: CGRect(
                x: centerX,
                y: (height - centerSize.height) / 2,
                width: centerSize.width,
                height: centerSize.height
            ),
            trailing: CGRect(
                x: trailingX,
                y: (height - trailingSize.height) / 2,
                width: trailingSize.width,
                height: trailingSize.height
            ),
            send: CGRect(
                x: sendX,
                y: (height - sendSize.height) / 2,
                width: sendSize.width,
                height: sendSize.height
            ),
            height: height
        )
    }
}

/// Circular surface for the small floating buttons over the message list
/// (scroll up / down, browser downloads).
///
/// iOS 26+: interactive Liquid Glass circle, matching the glass nav-bar
/// buttons. No hand-rolled stroke or shadow — the material draws its own edge
/// and lift, and stacking the old ones reads as a dark halo (FAB finding).
/// `contentShape(Circle())` is required: `.glassEffect` draws a material but
/// contributes no hit-testable shape, so without it only the glyph's pixels
/// would take taps (see [T-fab-glass-contextmenu-regression]).
///
/// Below iOS 26 the original disc is kept byte-for-byte. The light-mode
/// defaults are the [T-ios-scrollbtn-invisible-lightmode] values: a
/// half-transparent white disc was invisible over plain reply text, so the
/// fill is near-opaque with a readable border and shadow. Callers with their
/// own historical values pass them in.
struct FloatingCircleButtonSurface: ViewModifier {
    var legacyLightOpacity: Double = 0.92
    var legacyStrokeOpacity: Double = 0.35
    var legacyShadowOpacity: Double = 0.18
    var legacyShadowRadius: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme

    /// Glyph style for icons on this surface. Inside a default-styled Button
    /// both resolve against the button tint (accent): `.secondary` is a faded
    /// accent that washes out against the glass material, `.primary` is the
    /// full-strength accent, which stays readable (verified on device).
    /// Sub-26 keeps the original `.secondary` over its opaque disc.
    static var glyphStyle: HierarchicalShapeStyle {
        if #available(iOS 26.0, *) { return .primary }
        return .secondary
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            content
                .background {
                    Color(.systemBackground)
                        .opacity(colorScheme == .dark ? 0.8 : legacyLightOpacity)
                        .clipShape(Circle())
                }
                .overlay(Circle().stroke(Color.gray.opacity(legacyStrokeOpacity), lineWidth: 0.5))
                .shadow(color: .black.opacity(legacyShadowOpacity), radius: legacyShadowRadius, y: 2)
        }
    }
}

/// Background + shadow for the composer's single unified capsule.
///
/// **[T-popup-white-patch 7a0e3d62] — the invariant both branches must keep.**
/// The fill is painted INSIDE a rounded shape, never as a rectangular
/// `.background(color)` + `.clipShape(...)` pair. With that older pairing the
/// host CALayer carried a rectangular backing colour which the system
/// text-selection / edit-menu pop animation snapshotted *before* SwiftUI's mask
/// applied, flashing a square of colour around the rounded corners mid-animation.
/// Filling the shape directly leaves the host layer's `backgroundColor` at
/// `.clear`, so the snapshot is already rounded. `clipShape` is still applied so
/// child views (text view, attachment grid) are clipped to the same capsule.
///
/// `glassEffect(in:)` composites the material into the shape it is given, for
/// the same reason: it does not set a rectangular layer background, so it
/// preserves the invariant rather than reintroducing the bug. Verified on device
/// by long-pressing composer text to raise the edit menu — see the task notes.
///
/// Liquid Glass draws its own edge and shadow. The opaque surface keeps a
/// border and lift on earlier systems and when Reduce Transparency is enabled.
struct ComposerSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = PsycheComposerGeometry.shape
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .clipShape(shape)
                .glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background {
                    if !reduceTransparency && !MacOS27GlassWorkaround.isActive {
                        shape.fill(.ultraThinMaterial)
                            .overlay { shape.fill(PsycheColors.bgElevatedPrimary.opacity(0.55)) }
                    } else {
                        shape.fill(PsycheColors.bgElevatedPrimary)
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.stroke(PsycheColors.borderInput, lineWidth: 2 * PsycheSpacing.px)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
                .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 2)
        }
    }
}

/// [T-ios-context-usage-hint] Inner glow along the composer's own wall when the
/// context window is filling up: amber from 70%, red from 80%.
///
/// One layer, clipped by the composer's shape so nothing escapes the outline
/// (the acceptance criterion from the on-device review): a 13 pt stroke
/// blurred 7 pt. Half of it and its blur spill lie outside the wall; the clip
/// discards them, so only a soft inward fade survives. There is deliberately
/// NO crisp outline stroke any more — the 00462a9d build had one and the user
/// read the ring as a heavy border; the light should feel like it is in the
/// wall, not drawn on it.
///
/// Blending is what the previous version got wrong. `.screen` over a
/// near-white light-mode surface has almost no colouring power — the
/// 87188e3b build was invisible in light mode, within ~2 RGB steps of the
/// background. So light mode now uses `.normal` (real tint on the pale
/// wall) at a visibly higher opacity; dark mode keeps `.plusLighter`, which
/// adds light and never darkens the material. Warning is amber
/// (systemOrange) rather than systemYellow, which washes out on light
/// surfaces.
///
/// Only opacity ever animates (critical-tier breathing, compositor-side; off
/// under Reduce Motion). No `drawingGroup`, no per-frame re-blur.
/// `allowsHitTesting(false)`; the view's frame equals the composer's, so the
/// contentShape, tap target and geometry observers are untouched. Mounted as
/// an `.overlay` above the material so the Liquid Glass backdrop sampler
/// never sees it.
struct ComposerContextGlow: View {
    let tier: ContextUsage.Tier
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    /// Must match ComposerSurface's shape exactly: it is the stroke path and
    /// the clip that keeps the glow inside the wall.
    private var shape: RoundedRectangle {
        PsycheComposerGeometry.shape
    }
    private var color: Color {
        tier == .critical ? Color(UIColor.systemRed) : Color(UIColor.systemOrange)
    }
    /// Overall visibility of the glow. Light mode needs more: a normal-blend
    /// tint on a pale wall reads weaker than additive light on a dark one.
    /// Brought down ~30% from 00462a9d ("looks a bit heavy").
    private var baseOpacity: Double {
        let dark = colorScheme == .dark
        switch tier {
        case .normal: return 0
        case .warning: return dark ? 0.20 : 0.26
        // Critical sits only a step above warning on purpose: on device the
        // 0.26 / 0.34 red still read as heavy ("a little lighter").
        case .critical: return dark ? 0.16 : 0.22
        }
    }

    var body: some View {
        ZStack {
            // Inserted/removed rather than held at opacity 0: an invisible
            // blurred layer would still be composited whenever the composer
            // re-renders.
            if tier != .normal {
                // Diffuse inner glow only: soft falloff from the wall inward.
                shape
                    .stroke(color, lineWidth: 13)
                    .blur(radius: 7)
                    // The clip is what makes this an INNER glow: the stroke's
                    // outer half and the blur spill are discarded.
                    .clipShape(shape)
                .blendMode(colorScheme == .dark ? .plusLighter : .normal)
                .opacity(breathing ? baseOpacity * 0.6 : baseOpacity)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.35), value: tier)
        .onAppear { updateBreathing() }
        .onChange(of: tier) { _ in updateBreathing() }
        .onChange(of: reduceMotion) { _ in updateBreathing() }
    }

    private func updateBreathing() {
        if tier == .critical && !reduceMotion {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                breathing = true
            }
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { breathing = false }
        }
    }
}

// Split the space between neighboring controls and extend vertically to 44 pt.
struct ComposerControlHitShape: Shape {
    static func bounds(in rect: CGRect) -> CGRect {
        let horizontal = min(
            max(0, PsycheMetrics.Composer.buttonHitSize - rect.width),
            PsycheMetrics.Composer.buttonSpacing
        ) / 2
        let vertical = max(0, PsycheMetrics.Composer.buttonHitSize - rect.height) / 2
        return rect.insetBy(dx: -horizontal, dy: -vertical)
    }

    func path(in rect: CGRect) -> Path {
        Path(Self.bounds(in: rect))
    }
}

struct ComposerSecondaryControlSurface: ViewModifier {
    var isActive = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isActive ? PsycheCategoryTint.blue.color : PsycheColors.iconPrimary)
            .frame(width: PsycheMetrics.Composer.buttonVisualSize, height: PsycheMetrics.Composer.buttonVisualSize)
            .contentShape(ComposerControlHitShape())
    }
}

// MARK: - Swipe-to-Send Hint

/// Floating "send arrow + Release to send" hint shown while the user is
/// dragging the input bar upward. Extracted out of `inputBar` because
/// inlining `.overlay { HStack { … } .offset(…).animation(…) }` deepens
/// SwiftUI's already-fragile generic chain on `inputBar.body` and crashes
/// the runtime type-metadata decoder via deep recursion
/// (`swift_getTypeByMangledName...`). Keeping the overlay as a single named
/// struct lets the parent's generic signature collapse to one slot.
///
/// - `progress` 0...1: drag distance as a fraction of the send threshold.
///   Arrow opacity = `min(1, progress * 1.4)`. Capsule opacity ramps in
///   over `[0.4, 0.8]` so it reaches full opacity exactly at the arming
///   fraction (`kSendSwipeArmFraction = 0.8`), where the haptic tick
///   fires and lifting the finger sends.
/// - `armFraction`: the threshold at which release fires send. Drives the
///   spring "pop" animation so the visual confirmation matches behavior.
/// - `location`: live fingertip position in the input bar's coordinate
///   space. The hint sits ~60pt above the finger (about one thumb-tip).
