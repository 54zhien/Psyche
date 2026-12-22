//
//  ComposerSurface.swift
//  Psyche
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

/// Geometry of the unified single-capsule composer shared by the main chat and group chat rooms.
enum PsycheComposerGeometry {
    static let baseHeight: CGFloat = 64
    static let cornerRadius: CGFloat = baseHeight / 2
    static let horizontalPadding: CGFloat = 12
    /// Also the send ellipse's trailing inset: 32 - 20 = 12, concentric with the capsule's trailing cap.
    static let verticalPadding: CGFloat = (baseHeight - sendSize.height) / 2
    static let controlSpacing: CGFloat = PsycheMetrics.Composer.buttonSpacing
    /// Horizontal ellipse (wider than tall) for the send/queue/stop control.
    static let sendSize = CGSize(width: 68, height: 40)
    /// Distance kept above the keyboard when raised (unchanged from before).
    static let raisedBottomSpacing: CGFloat = 12
    /// Top/bottom insets of the multiline text block.
    static let textTopInset: CGFloat = 21
    static let textBottomInset: CGFloat = 22
    /// the reference implementation caps the editing capsule at 46% of the available height above the
    /// keyboard; beyond that the text scrolls inside.
    static let editingMaxHeightFraction: CGFloat = 0.46
    /// Distance the mic (and edit-exit slot) sit left of the trailing edge while Send is shown.
    static let sendRevealShift: CGFloat = sendSize.width + controlSpacing

    /// Single capsule outline: constant radius, continuous vertical growth.
    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
    }

    /// Outer margins around the capsule.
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

/// Horizontal row inside the unified capsule, shared by the main chat composer and room composers.
struct ComposerInputRowLayout: Layout {
    var showsSend: Bool = true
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

        let fieldX = horizontalPadding + (leadingW > 0 ? leadingW + spacing : 0)

        let sendReserve = sendW > 0 ? sendW + spacing : 0
        let trailingX = width - horizontalPadding - sendReserve - trailingW
        let centerEdge = trailingW > 0 ? trailingX - spacing : width - horizontalPadding - sendReserve
        let centerX = centerEdge - centerW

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
        let height = max(minHeight, textTopInset + fieldSize.height + textBottomInset)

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
                y: textTopInset,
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

/// Circular surface for the small floating buttons over the message list (scroll up / down, browser
/// downloads).
struct FloatingCircleButtonSurface: ViewModifier {
    var legacyLightOpacity: Double = 0.92
    var legacyStrokeOpacity: Double = 0.35
    var legacyShadowOpacity: Double = 0.18
    var legacyShadowRadius: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme

    /// Glyph style for icons on this surface.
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

/// Inner glow along the composer's own wall when the context window is filling up: amber from 70%, red
/// from 80%.
struct ComposerContextGlow: View {
    let tier: ContextUsage.Tier
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    /// Must match ComposerSurface's shape exactly: it is the stroke path and the clip that keeps the glow
    /// inside the wall.
    private var shape: RoundedRectangle {
        PsycheComposerGeometry.shape
    }
    private var color: Color {
        tier == .critical ? Color(UIColor.systemRed) : Color(UIColor.systemOrange)
    }
    /// Overall visibility of the glow.
    private var baseOpacity: Double {
        let dark = colorScheme == .dark
        switch tier {
        case .normal: return 0
        case .warning: return dark ? 0.20 : 0.26
        case .critical: return dark ? 0.16 : 0.22
        }
    }

    var body: some View {
        ZStack {
            if tier != .normal {
                shape
                    .stroke(color, lineWidth: 13)
                    .blur(radius: 7)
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

/// Floating "send arrow + Release to send" hint shown while the user is dragging the input bar upward.
