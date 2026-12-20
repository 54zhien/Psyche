import SwiftUI

/// Floating Liquid Glass sheet surface used by transient panels layered above content:
/// model pickers beneath the composer, floating photo-library / camera sheets, and side-thread
/// panels in a horizontal carousel.
///
/// Surface behavior:
/// - iOS 26, outside `MacOS27GlassWorkaround.isActive`, Reduce Transparency off: native
///   `glassEffect(_:in:)` in `shape`, optionally tinted and/or interactive.
/// - Reduce Transparency on: an opaque elevated fill (`tint` or `bgElevatedPrimary`) with the
///   same hairline border and soft shadow.
/// - Earlier iOS or the macOS 27 glass workaround: `.ultraThinMaterial` (plus an optional tint
///   wash) with a dark-mode-aware hairline border and soft shadow.
///
/// Geometry invariant: the glass/fill, hairline border and shadow are all drawn inside `shape`,
/// and the content is clipped to `shape`. There is no rectangular background layer, so a caller
/// can animate the sheet's frame, height or corner radius freely without ever flashing square
/// corners. Hit testing is restricted to `shape` via `contentShape`.
struct PsycheFloatingGlassSheetModifier<S: InsettableShape>: ViewModifier {
    /// Shape used for the glass surface, content clipping and hit testing. Pass a continuous
    /// `RoundedRectangle` for the standard sheet look.
    let shape: S
    /// Optional Liquid Glass tint. Also used as the opaque fill under Reduce Transparency and
    /// as a light wash on the material fallback.
    var tint: Color?
    /// Enables the native Liquid Glass interactive treatment. Ignored on fallback surfaces.
    var interactive: Bool = false
    /// Draws the soft fallback drop shadow. Native Liquid Glass supplies its own system shadow,
    /// so this is ignored on iOS 26.
    var showsShadow: Bool = true

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .clipShape(shape)
                .glassEffect(resolvedGlass, in: shape)
                .contentShape(shape)
        } else if reduceTransparency {
            content
                .clipShape(shape)
                .background {
                    shape.fill(tint ?? PsycheColors.bgElevatedPrimary)
                        .shadow(color: shadowColor, radius: 18, y: 8)
                }
                .overlay {
                    shape.strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        } else {
            content
                .clipShape(shape)
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.24 : 0.18))
                        }
                    }
                    .shadow(color: shadowColor, radius: 18, y: 8)
                }
                .overlay {
                    shape.strokeBorder(hairline, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        }
    }

    private var hairline: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    private var shadowColor: Color {
        guard showsShadow else { return .clear }
        return Color.black.opacity(colorScheme == .dark ? 0.32 : 0.14)
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        return interactive ? base.interactive() : base
    }
}

/// A self-contained floating Liquid Glass sheet with a continuous rounded-rectangle shape.
///
/// Use this when SwiftUI owns the sheet's layout — a floating photo-library sheet sized to a
/// height fraction, a camera preview sheet, or a model picker beneath the composer. Content is
/// clipped to the rounded shape; the glass/material is drawn only inside that shape.
///
/// ```swift
/// PsycheFloatingGlassSheet(cornerRadius: PsycheRadius.card, contentPadding: PsycheSpacing.lg) {
///     ModelPickerList(...)
/// }
/// ```
///
/// When the caller drives the sheet's frame/height itself (a drag-expanding sheet or a
/// horizontally scrolling side-thread carousel), size the content directly and apply
/// `.psycheFloatingGlassSheet(cornerRadius:)` instead; both paths share the same surface and
/// invariants.
struct PsycheFloatingGlassSheet<Content: View>: View {
    let cornerRadius: CGFloat
    let contentPadding: CGFloat
    let tint: Color?
    let interactive: Bool
    let showsShadow: Bool
    @ViewBuilder let content: () -> Content

    /// Creates a floating glass sheet.
    /// - Parameters:
    ///   - cornerRadius: Continuous rounded-rectangle corner radius. Animating it animates the
    ///     sheet shape without exposing square corners.
    ///   - contentPadding: Inset applied around `content` inside the sheet. Defaults to `0`,
    ///     letting media (camera preview, photo grid) fill the sheet edge-to-edge.
    ///   - tint: Optional tint applied to the glass/fill.
    ///   - interactive: Enables the native Liquid Glass interactive treatment (iOS 26 only).
    ///   - showsShadow: Shows the fallback drop shadow (ignored on native iOS 26 glass).
    ///   - content: Sheet content, clipped to the rounded rectangle.
    init(
        cornerRadius: CGFloat = PsycheRadius.card,
        contentPadding: CGFloat = 0,
        tint: Color? = nil,
        interactive: Bool = false,
        showsShadow: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.contentPadding = contentPadding
        self.tint = tint
        self.interactive = interactive
        self.showsShadow = showsShadow
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .padding(contentPadding)
            .modifier(
                PsycheFloatingGlassSheetModifier(
                    shape: shape,
                    tint: tint,
                    interactive: interactive,
                    showsShadow: showsShadow
                )
            )
    }
}

extension View {
    /// Applies the floating Liquid Glass sheet surface in `shape` to this view.
    ///
    /// Use when the caller drives the sheet's geometry itself (drag-expanding sheet beneath the
    /// composer, fixed-height-fraction photo sheet, camera preview sheet, or horizontal
    /// side-thread panels): the view keeps its own frame and animation, while the glass/fill,
    /// hairline border, shadow, content clipping and hit shape are all restricted to `shape`.
    ///
    /// - Parameters:
    ///   - shape: Shape for the glass surface, content clipping and hit testing. Typically a
    ///     continuous `RoundedRectangle`.
    ///   - tint: Optional tint for the glass/fill.
    ///   - interactive: Enables the native Liquid Glass interactive treatment (iOS 26 only).
    ///   - showsShadow: Shows the fallback drop shadow (ignored on native iOS 26 glass).
    func psycheFloatingGlassSheet<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        showsShadow: Bool = true
    ) -> some View {
        modifier(
            PsycheFloatingGlassSheetModifier(
                shape: shape,
                tint: tint,
                interactive: interactive,
                showsShadow: showsShadow
            )
        )
    }

    /// Continuous rounded-rectangle convenience for
    /// ``psycheFloatingGlassSheet(in:tint:interactive:showsShadow:)``.
    func psycheFloatingGlassSheet(
        cornerRadius: CGFloat = PsycheRadius.card,
        tint: Color? = nil,
        interactive: Bool = false,
        showsShadow: Bool = true
    ) -> some View {
        psycheFloatingGlassSheet(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: tint,
            interactive: interactive,
            showsShadow: showsShadow
        )
    }
}
