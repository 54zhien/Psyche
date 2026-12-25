//
//  FloatingMediaControls.swift
//  Psyche - shared controls for the photo-library and camera bottom sheets
//
//  Every floating button, capsule and tag drawn over the media sheets uses
//  Apple's native Liquid Glass on iOS 26 (`glassEffect(.regular.interactive(),
//  in:)`, outside `MacOS27GlassWorkaround.isActive` and with Reduce
//  Transparency off). Older systems / the workaround use `.ultraThinMaterial`
//  with a hairline border and soft shadow; Reduce Transparency switches to an
//  opaque elevated fill. The camera's `.onMedia` style adds a dark wash to the
//  material fallback (and an opaque black fill under Reduce Transparency) so
//  white glyphs stay legible over the live preview.
//

import SwiftUI

/// Visual treatment for controls floating over the media sheets.
enum FloatingGlassControlStyle: Equatable {
    /// Glass control resting on the photo-library sheet surface.
    case standard
    /// Tinted primary action (Add, Open Settings); falls back to the solid
    /// primary capsule on earlier systems, matching the home dock CTA.
    case prominent
    /// White-glyph control floating over the live camera preview.
    case onMedia

    var foregroundColor: Color {
        switch self {
        case .standard: return PsycheColors.textPrimary
        case .prominent: return PsycheColors.glassButtonLabel
        case .onMedia: return .white
        }
    }

    /// Soft drop shadow keeping glyphs readable over bright camera frames.
    var glyphShadowColor: Color {
        self == .onMedia ? Color.black.opacity(0.35) : .clear
    }
}

struct FloatingGlassControlModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var style: FloatingGlassControlStyle = .standard
    var interactive: Bool = true

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(resolvedGlass, in: shape)
                .contentShape(shape)
        } else if style == .prominent {
            content
                .background {
                    shape.fill(PsycheColors.glassButtonGold)
                        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                }
                .contentShape(shape)
        } else if reduceTransparency {
            content
                .background { shape.fill(opaqueFill) }
                .overlay {
                    shape.strokeBorder(opaqueBorder, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let wash = fallbackWash {
                            shape.fill(wash)
                        }
                    }
                    .shadow(color: fallbackShadow, radius: 10, y: 3)
                }
                .overlay {
                    shape.strokeBorder(hairline, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        }
    }

    private var opaqueFill: Color {
        style == .onMedia ? .black : PsycheColors.bgElevatedPrimary
    }

    private var opaqueBorder: Color {
        style == .onMedia ? Color.white.opacity(0.22) : PsycheColors.borderDefault
    }

    private var fallbackWash: Color? {
        style == .onMedia ? Color.black.opacity(colorScheme == .dark ? 0.34 : 0.26) : nil
    }

    private var hairline: Color {
        if style == .onMedia {
            return Color.white.opacity(0.28)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    private var fallbackShadow: Color {
        if style == .onMedia {
            return Color.black.opacity(colorScheme == .dark ? 0.40 : 0.24)
        }
        return Color.black.opacity(colorScheme == .dark ? 0.32 : 0.14)
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        switch style {
        case .prominent:
            let base: Glass = .regular.tint(PsycheColors.glassButtonGold)
            return interactive ? base.interactive() : base
        case .standard, .onMedia:
            return interactive ? .regular.tint(PsycheColors.glassButtonTint).interactive() : .regular
        }
    }
}

extension View {
    /// Applies the shared floating Liquid Glass button/capsule/tag surface in `shape`.
    func floatingGlassControl<S: InsettableShape>(
        in shape: S,
        style: FloatingGlassControlStyle = .standard,
        interactive: Bool = true
    ) -> some View {
        modifier(FloatingGlassControlModifier(shape: shape, style: style, interactive: interactive))
    }
}

/// Small horizontal grabber centered on the top edge of a bottom-attached sheet.
struct FloatingSheetGrabber: View {
    enum Style: Equatable {
        case surface
        case onMedia
    }

    var style: Style = .surface

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(style == .onMedia ? 0.92 : 0.88))
            .frame(width: 38, height: 5)
            .overlay {
                if style == .surface {
                    Capsule()
                        .strokeBorder(Color.black.opacity(0.16), lineWidth: 0.5)
                }
            }
            .shadow(color: Color.black.opacity(style == .onMedia ? 0.38 : 0.28), radius: 2, y: 1)
            .accessibilityHidden(true)
    }
}
