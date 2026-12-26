//
//  ComposerSurface.swift
//  Psyche - chat page (AIChatView)
//
//  Surfaces of the composer and the floating buttons: FloatingCircleButtonSurface
//  (scroll / download buttons, also used by BrowserSheetView), the shared
//  single-capsule composer geometry + ComposerInputRowLayout + ComposerSurface
//  (used by AIChatView and BotRoomChatView). The "Swipe-to-Send Hint" note at the end documents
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

/// One geometry for direct chats, rooms, and the recording controls.
/// The resting capsule and the send button share a trailing arc center.
/// Keep the same corner radius when text grows above the control row.
enum PsycheComposerGeometry {
    static let baseHeight: CGFloat = 48
    static let cornerRadius: CGFloat = baseHeight / 2
    static let sendSize = CGSize(width: 46, height: 36)
    // Keep the button's right cap concentric with the field, including its
    // larger touch target. The same inset on all sides preserves both arcs.
    static let sendHitInset = (PsycheMetrics.Composer.buttonHitSize - sendSize.height) / 2
    static let sendHitWidth = sendSize.width + 2 * sendHitInset
    static let verticalPadding = (baseHeight - sendSize.height) / 2
    static let horizontalPadding = verticalPadding
    static let controlSpacing: CGFloat = PsycheMetrics.Composer.buttonSpacing
    static let raisedBottomSpacing: CGFloat = 12

    /// Allow one standard text line (including the caret) before growing.
    static let textTopInset: CGFloat = 13
    static let textBottomInset: CGFloat = 13
    /// [T-composer-zen-growth] Zen caps the editing capsule at 46% of the
    /// available height above the keyboard; beyond that the text scrolls inside.
    static let editingMaxHeightFraction: CGFloat = 0.46
    /// [T-composer-send-spring] Distance the mic (and edit-exit slot) sit left
    /// of the trailing edge while Send is shown. While Send is hidden those
    /// views carry `.offset(x: sendRevealShift)`, so Send reveals IN PLACE and
    /// the mic is elastically pushed left without an animatable layout.
    static let sendRevealShift: CGFloat = sendSize.width + controlSpacing

    /// Single capsule outline: constant radius, continuous vertical growth.
    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
    }

    /// Rest against the display corners. Above the keyboard, expand to the
    /// safe width with the same small side inset as the home search field.
    @MainActor
    static func outerInsets(edgeToEdge: Bool, raised: Bool) -> EdgeInsets {
        let horizontal: CGFloat
        if raised {
            horizontal = PsycheMetrics.Composer.raisedMarginH
        } else if edgeToEdge {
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

/// Only this outer margin reads the keyboard motion. The field keeps its
/// identity, text selection and glass surface throughout an interactive drag.
struct ComposerDockWidth: ViewModifier {
    let edgeToEdge: Bool
    let panelPresented: Bool
    let followsKeyboard: Bool
    @State private var lift: CGFloat = 0

    func body(content: Content) -> some View {
        let resting = PsycheComposerGeometry.outerInsets(edgeToEdge: edgeToEdge, raised: false).leading
        let raised = PsycheMetrics.Composer.raisedMarginH
        let progress: CGFloat = panelPresented ? 1 : (followsKeyboard ? lift : 0)
        content
            .padding(.horizontal, resting + (raised - resting) * progress)
            .background {
                PsycheKeyboardLift(fraction: $lift)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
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
/// - Static layout, NOT `Animatable`: the send-reveal motion is carried by the
///   mic's and overlaid button's own `.offset` / `.opacity` / `.scaleEffect`
///   transitions. An animatable layout re-ran `sizeThatFits` (TextKit
///   `ensureLayout`) and re-placed every subview on every spring frame, which
///   is what made the send-button animation visibly janky.
/// - Zen-style growth: the text block is pinned to the capsule top at
///   `textTopInset`, the controls ride the bottom rail at the capsule's lower
///   corner-arc centers (`height - cornerRadius`), and the capsule height is
///   `max(minHeight, textTopInset + field.height + textBottomInset)` — one
///   line stays at the resting height, every extra line grows the capsule
///   by one line height (no re-centering jump), capped by the text view's
///   `maxHeight` (46% of the space above the keyboard) after which it scrolls.
/// - `showsSend` picks the field width for the current state. The send control
///   always sits at its final slot (`trailing inset = horizontalPadding`,
///   concentric with the capsule cap) and the view fades/scales in place; the
///   mic/edit-exit views keep their final layout frames and are offset right
///   by `sendRevealShift` while Send is hidden.
struct ComposerInputRowLayout: Layout {
    var showsSend: Bool = true
    /// Expanded text uses the full width above a separate control row.
    var expanded: Bool = false
    var spacing: CGFloat = PsycheComposerGeometry.controlSpacing
    var horizontalPadding: CGFloat = PsycheComposerGeometry.horizontalPadding
    var textTopInset: CGFloat = PsycheComposerGeometry.textTopInset
    var textBottomInset: CGFloat = PsycheComposerGeometry.textBottomInset
    var minHeight: CGFloat = PsycheComposerGeometry.baseHeight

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

        let leadingW = leadingSize.width > 0.5 ? leadingSize.width : 0
        let centerW = centerSize.width > 0.5 ? centerSize.width : 0
        let trailingW = trailingSize.width > 0.5 ? trailingSize.width : 0
        let sendW = sendSize.width > 0.5 ? sendSize.width : 0

        if expanded {
            // Expanded text starts above the controls, clear of both curved corners.
            let fieldInset = max(horizontalPadding, PsycheSpacing.mdPlus)
            let fieldWidth = max(0, width - 2 * fieldInset)
            let fieldSize = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
            let controlsHeight = max(PsycheComposerGeometry.sendSize.height,
                                     max(leadingSize.height, max(centerSize.height, trailingSize.height)))
            let top = PsycheSpacing.md
            let gap = PsycheSpacing.sm
            let bottom = PsycheComposerGeometry.verticalPadding
            let height = max(minHeight + 32, top + fieldSize.height + gap + controlsHeight + bottom)
            let controlsY = height - bottom - controlsHeight / 2
            let sendX = width - horizontalPadding - sendW
            // Both composer hosts already shift the mic and center controls
            // into the vacant send slot. Reserve that slot exactly once.
            let slot = sendW > 0 ? sendW + spacing : 0
            let trailingX = width - horizontalPadding - slot - trailingW
            let centerX = (trailingW > 0 ? trailingX - spacing : width - horizontalPadding - slot) - centerW
            return RowFrames(
                leading: CGRect(x: horizontalPadding, y: controlsY - leadingSize.height / 2,
                                width: leadingSize.width, height: leadingSize.height),
                field: CGRect(x: fieldInset, y: top, width: fieldWidth, height: fieldSize.height),
                center: CGRect(x: centerX, y: controlsY - centerSize.height / 2,
                               width: centerSize.width, height: centerSize.height),
                trailing: CGRect(x: trailingX, y: controlsY - trailingSize.height / 2,
                                 width: trailingSize.width, height: trailingSize.height),
                send: CGRect(x: sendX, y: controlsY - sendSize.height / 2,
                             width: sendSize.width, height: sendSize.height),
                height: height
            )
        }

        // Left side: leading control (when present) is pinned to the capsule's
        // horizontal padding; the field begins after it plus one control gap.
        let fieldX = horizontalPadding + (leadingW > 0 ? leadingW + spacing : 0)

        // Final (Send shown) frames of the mic / edit-exit slots. While Send is
        // hidden the views carry `.offset(x: sendRevealShift)` themselves, so
        // the layout never changes during the spring and nothing re-measures.
        let sendReserve = sendW > 0 ? sendW + spacing : 0
        let trailingX = width - horizontalPadding - sendReserve - trailingW
        let centerEdge = trailingW > 0 ? trailingX - spacing : width - horizontalPadding - sendReserve
        let centerX = centerEdge - centerW

        // Field width for the CURRENT state: when Send is hidden the mic /
        // edit-exit are visually pushed to the trailing edge, so the field
        // extends up to their on-screen position.
        let hiddenShift = (!showsSend && sendW > 0) ? PsycheComposerGeometry.sendRevealShift : 0
        let fieldRight: CGFloat
        if centerW > 0 {
            fieldRight = centerX + hiddenShift - spacing
        } else if trailingW > 0 {
            fieldRight = trailingX + hiddenShift - spacing
        } else {
            fieldRight = width - horizontalPadding - (showsSend ? sendReserve : 0)
        }
        let fieldWidth = max(0, fieldRight - fieldX)

        let fieldSize = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        // An inline mention can be taller than the send glyph. Give it
        // the full usable line height so it doesn't trigger a second row.
        let fitsInline = fieldSize.height <= minHeight - 2 * PsycheSpacing.xs
        let height = fitsInline ? minHeight : max(minHeight, textTopInset + fieldSize.height + textBottomInset)
        let fieldTop = fitsInline ? floor((height - fieldSize.height) / 2) : textTopInset

        // Anchor the controls to the lower arc as the text grows upward.
        let controlCenterY = height - PsycheComposerGeometry.cornerRadius
        let sendX = width - horizontalPadding - sendW

        return RowFrames(
            leading: CGRect(
                x: horizontalPadding,
                y: controlCenterY - leadingSize.height / 2,
                width: leadingSize.width,
                height: leadingSize.height
            ),
            field: CGRect(
                x: fieldX,
                y: fieldTop,
                width: fieldWidth,
                height: fieldSize.height
            ),
            center: CGRect(
                x: centerX,
                y: controlCenterY - centerSize.height / 2,
                width: centerSize.width,
                height: centerSize.height
            ),
            trailing: CGRect(
                x: trailingX,
                y: controlCenterY - trailingSize.height / 2,
                width: trailingSize.width,
                height: trailingSize.height
            ),
            send: CGRect(
                x: sendX,
                y: controlCenterY - sendSize.height / 2,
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
/// Earlier systems use a plain material or an opaque accessibility fallback.
struct FloatingCircleButtonSurface: ViewModifier {
    /// Glyph style for icons on this surface. Inside a default-styled Button
    /// both resolve against the button tint (accent): `.secondary` is a faded
    /// accent that washes out against the glass material, `.primary` is the
    /// full-strength accent, which stays readable (verified on device).
    /// Earlier systems keep the secondary glyph over system material.
    static var glyphStyle: HierarchicalShapeStyle {
        if #available(iOS 26.0, *) { return .primary }
        return .secondary
    }

    func body(content: Content) -> some View {
        content.modifier(PsycheFloatingGlassSurface(shape: Circle()))
    }
}

/// The composer's single unified capsule.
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
/// Use the system material without additional decoration.
struct ComposerSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = PsycheComposerGeometry.shape
        PsycheLiquidGlassContainer(spacing: 0) {
            content
                .clipShape(shape)
                .modifier(PsycheFloatingGlassSurface(shape: shape))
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
