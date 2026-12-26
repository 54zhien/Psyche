import SwiftUI

/// Floating Liquid Glass sheet surface used by transient panels layered above content:
/// model pickers beneath the composer and floating photo-library or camera sheets.
///
/// Shares the system glass surface and clips the content to the same shape.
struct PsycheFloatingGlassSheetModifier<S: InsettableShape>: ViewModifier {
    /// Shape used for the glass surface, content clipping and hit testing. Pass a continuous
    /// `RoundedRectangle` for the standard sheet look.
    let shape: S
    /// Enables the native Liquid Glass interactive treatment. Ignored on fallback surfaces.
    var interactive: Bool = false

    func body(content: Content) -> some View {
        content
            .clipShape(shape)
            .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: interactive))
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
/// When the caller drives the sheet's size, apply
/// `.psycheFloatingGlassSheet(cornerRadius:)` instead; both paths share the same surface and
/// invariants.
struct PsycheFloatingGlassSheet<Content: View>: View {
    let cornerRadius: CGFloat
    let contentPadding: CGFloat
    let interactive: Bool
    @ViewBuilder let content: () -> Content

    /// Creates a floating glass sheet.
    /// - Parameters:
    ///   - cornerRadius: Continuous rounded-rectangle corner radius. Animating it animates the
    ///     sheet shape without exposing square corners.
    ///   - contentPadding: Inset applied around `content` inside the sheet. Defaults to `0`,
    ///     letting media (camera preview, photo grid) fill the sheet edge-to-edge.
    ///   - interactive: Enables the native Liquid Glass interactive treatment (iOS 26 only).
    ///   - content: Sheet content, clipped to the rounded rectangle.
    init(
        cornerRadius: CGFloat = PsycheRadius.card,
        contentPadding: CGFloat = 0,
        interactive: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.contentPadding = contentPadding
        self.interactive = interactive
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .padding(contentPadding)
            .modifier(
                PsycheFloatingGlassSheetModifier(
                    shape: shape,
                    interactive: interactive
                )
            )
    }
}

extension View {
    /// Applies the floating Liquid Glass sheet surface in `shape` to this view.
    ///
    /// Keeps the caller's frame and animation while clipping the surface and hit shape.
    ///
    /// - Parameters:
    ///   - shape: Shape for the glass surface, content clipping and hit testing. Typically a
    ///     continuous `RoundedRectangle`.
    ///   - interactive: Enables the native Liquid Glass interactive treatment (iOS 26 only).
    func psycheFloatingGlassSheet<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        modifier(
            PsycheFloatingGlassSheetModifier(
                shape: shape,
                interactive: interactive
            )
        )
    }

    /// Continuous rounded-rectangle convenience for
    /// ``psycheFloatingGlassSheet(in:interactive:)``.
    func psycheFloatingGlassSheet(
        cornerRadius: CGFloat = PsycheRadius.card,
        interactive: Bool = false
    ) -> some View {
        psycheFloatingGlassSheet(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            interactive: interactive
        )
    }
}
