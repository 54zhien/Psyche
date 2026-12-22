import SwiftUI

/// Floating Liquid Glass sheet surface used by transient panels layered above content: model pickers
/// beneath the composer and floating photo-library / camera sheets.
struct PsycheFloatingGlassSheetModifier<S: InsettableShape>: ViewModifier {
    /// Shape used for the glass surface, content clipping and hit testing.
    let shape: S
    /// Optional Liquid Glass tint.
    var tint: Color?
    /// Enables the native Liquid Glass interactive treatment.
    var interactive: Bool = false
    /// Draws the soft fallback drop shadow.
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
struct PsycheFloatingGlassSheet<Content: View>: View {
    let cornerRadius: CGFloat
    let contentPadding: CGFloat
    let tint: Color?
    let interactive: Bool
    let showsShadow: Bool
    @ViewBuilder let content: () -> Content

    /// Creates a floating glass sheet. - Parameters.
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
