import SwiftUI

struct PsycheSurfaceModifier: ViewModifier {
    var radius: CGFloat = PsycheRadius.surface

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(PsycheColors.bgElevatedPrimary))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }
}

struct PsycheAgentCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheMetrics.AgentCard.cornerRadius, style: .continuous)
        content
            .padding(PsycheMetrics.AgentCard.padding)
            .background(shape.fill(PsycheColors.bgPrimary))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                    .allowsHitTesting(false)
            }
    }
}

struct PsychePressableButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

// MARK: - Theme Button State

private struct PsycheThemeSelectedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var psycheThemeSelected: Bool {
        get { self[PsycheThemeSelectedKey.self] }
        set { self[PsycheThemeSelectedKey.self] = newValue }
    }
}

extension View {
    /// Marks a theme button/chip as selected (persistent gold surface).
    func psycheThemeSelected(_ isSelected: Bool) -> some View {
        environment(\.psycheThemeSelected, isSelected)
    }

    /// Solid electric-gold label on porcelain-white; flips to the dark gold
    /// selected label only when selected (never on press).
    func psycheThemeLabel(isEnabled: Bool = true) -> some View {
        modifier(PsycheThemeLabelModifier(isEnabled: isEnabled))
    }
}

private struct PsycheThemeLabelModifier: ViewModifier {
    var isEnabled: Bool = true
    @Environment(\.psycheThemeSelected) private var isSelected

    func body(content: Content) -> some View {
        let color: Color
        if !isEnabled {
            color = isSelected
                ? PsycheColors.interactiveSelectedLabel.opacity(0.55)
                : PsycheColors.interactivePrimaryLabel.opacity(0.45)
        } else {
            color = isSelected ? PsycheColors.interactiveSelectedLabel : PsycheColors.interactivePrimaryLabel
        }
        return content.foregroundStyle(color)
    }
}

/// Shared solid-white/electric-gold theme button style. `isSelected` keeps a
/// chip in its selected (flat electric-gold + dark label) appearance; presses
/// only use the existing opacity feedback without swapping the color.
struct PsycheThemeButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    var isSelected: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(shape: S, isSelected: Bool = false) {
        self.shape = shape
        self.isSelected = isSelected
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isSelected ? PsycheColors.interactiveSelectedLabel : PsycheColors.interactivePrimaryLabel)
            .background {
                PsycheCreamSurface(shape: shape, isActive: isSelected)
            }
            .contentShape(shape)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

/// Unified theme surface used by every theme button and selectable chip.
/// Keeps Apple's native interactive Liquid Glass on iOS 26, backed by an
/// opaque pure white (or selected electric gold) base so the surface stays
/// pure white in dark mode without custom gradients, highlights, or inner
/// shadows. Older OS / reduced-transparency fallbacks use the same flat base.
struct PsycheCreamSurface<S: InsettableShape>: View {
    let shape: S
    var isActive: Bool? = nil

    @Environment(\.psycheThemeSelected) private var isSelected
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(shape: S, isActive: Bool? = nil) {
        self.shape = shape
        self.isActive = isActive
    }

    private var active: Bool { isActive ?? isSelected }

    private var baseColor: Color {
        active ? PsycheColors.interactiveSelectedBg : PsycheColors.interactiveCreamTop
    }

    var body: some View {
        surfaceView
            .overlay { rimLayer }
            .shadow(
                color: active ? PsycheColors.interactiveSelectedShadow : PsycheColors.interactiveCreamShadow,
                radius: active ? 9 : 8,
                x: 0,
                y: active ? 4 : 3
            )
    }

    @ViewBuilder
    private var surfaceView: some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            ZStack {
                shape.fill(baseColor)
                shape.fill(Color.clear)
                    .glassEffect(.regular.interactive(), in: shape)
                    .environment(\.colorScheme, .light)
            }
        } else {
            shape.fill(baseColor)
        }
    }

    private var rimLayer: some View {
        shape
            .strokeBorder(
                active ? PsycheColors.themeGoldStroke : PsycheColors.interactiveCreamBorder,
                lineWidth: active ? 1 : 0.75
            )
            .allowsHitTesting(false)
    }
}

extension View {
    /// Puts a `PsycheCreamSurface` behind the receiver using `shape`.
    func psycheCreamSurface<S: InsettableShape>(in shape: S) -> some View {
        background { PsycheCreamSurface(shape: shape) }
    }
}

struct PsychePrimaryCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
        configuration.label
            .psycheThemeLabel()
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.smPlus)
            .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
            .background { PsycheCreamSurface(shape: shape) }
            .contentShape(shape)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

/// Drop-in replacement for `.borderedProminent` that keeps the system
/// control-size rhythm while rendering the electric-gold-on-porcelain-glass treatment.
struct PsycheCreamProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlSize) private var controlSize

    private var isCompact: Bool { controlSize == .small || controlSize == .mini }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: isCompact ? PsycheRadius.sm : PsycheRadius.control,
            style: .continuous
        )
        configuration.label
            .psycheThemeLabel()
            .padding(.horizontal, isCompact ? PsycheSpacing.smPlus : PsycheSpacing.md)
            .padding(.vertical, isCompact ? PsycheSpacing.xs : PsycheSpacing.sm)
            .background { PsycheCreamSurface(shape: shape) }
            .contentShape(shape)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

private struct PsychePressFeedback: ViewModifier {
    let isPressed: Bool
    let isEnabled: Bool
    let reduceMotion: Bool

    private var opacity: Double {
        guard isEnabled else { return PsycheMotion.disabledOpacity }
        return isPressed ? PsycheMotion.pressedOpacity : 1
    }

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .animation(PsycheMotion.resolved(.easeOut(duration: 0.12), reduceMotion: reduceMotion), value: isPressed)
    }
}

struct PsycheListIconBadge: View {
    enum Outline {
        case roundedSquare, circle
    }

    let systemImage: String
    var tint: PsycheCategoryTint? = nil
    var outline: Outline = .roundedSquare

    var body: some View {
        Group {
            switch outline {
            case .roundedSquare:
                badge(in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
            case .circle:
                badge(in: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    private func badge<S: InsettableShape>(in shape: S) -> some View {
        PsycheIconView(systemName: systemImage, size: 14, fallbackWeight: .semibold)
            .foregroundStyle(tint?.color ?? PsycheColors.iconPrimary)
            .frame(width: PsycheMetrics.Sidebar.iconSize, height: PsycheMetrics.Sidebar.iconSize)
            .background(shape.fill(PsycheColors.bgListIcon))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }
}

struct PsycheProgressBar: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(progress: Double) {
        self.progress = progress
    }

    private var fraction: Double { progress.isNaN ? 0 : min(max(progress, 0), 1) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheMetrics.AgentCard.progressRadius, style: .continuous)
        GeometryReader { geometry in
            let fillWidth = fraction > 0
                ? max(PsycheMetrics.AgentCard.progressHeight, geometry.size.width * CGFloat(fraction))
                : 0
            shape.fill(PsycheColors.interactiveProgressFill)
                .frame(width: min(fillWidth, geometry.size.width), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion), value: fraction)
        }
        .frame(height: PsycheMetrics.AgentCard.progressHeight)
        .background(shape.fill(PsycheColors.bgProgressTrack))
        .background {
            if reduceTransparency {
                shape.fill(PsycheColors.bgPrimary)
            }
        }
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

/// Groups sibling `.glassEffect` surfaces inside Apple's `GlassEffectContainer`
/// so neighboring glass bulbs coalesce dynamically when dragged within `spacing`
/// while remaining cleanly separated at larger resting distances.
struct PsycheLiquidGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

struct PsycheFloatingGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var interactive: Bool = true

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(resolvedGlass, in: shape)
                .contentShape(shape)
        } else if reduceTransparency {
            content
                .background(tint ?? PsycheColors.bgElevatedPrimary, in: shape)
                .overlay {
                    shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.24 : 0.18))
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10),
                        lineWidth: PsycheSpacing.px
                    )
                    .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 8, y: 2)
                .contentShape(shape)
        }
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        return interactive ? base.interactive() : base
    }
}
