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
            .environment(\.psycheThemePressed, configuration.isPressed)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

// MARK: - Theme Button State

private struct PsycheThemePressedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PsycheThemeSelectedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var psycheThemePressed: Bool {
        get { self[PsycheThemePressedKey.self] }
        set { self[PsycheThemePressedKey.self] = newValue }
    }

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

    /// Deep palace-gold label on porcelain glass; flips to white while pressed or selected.
    func psycheThemeLabel(isEnabled: Bool = true) -> some View {
        modifier(PsycheThemeLabelModifier(isEnabled: isEnabled))
    }
}

private struct PsycheThemeLabelModifier: ViewModifier {
    var isEnabled: Bool = true
    @Environment(\.psycheThemePressed) private var isPressed
    @Environment(\.psycheThemeSelected) private var isSelected

    func body(content: Content) -> some View {
        let active = isPressed || isSelected
        let color: Color
        if !isEnabled {
            color = active
                ? PsycheColors.interactiveSelectedLabel.opacity(0.55)
                : PsycheColors.interactivePrimaryLabel.opacity(0.45)
        } else {
            color = active ? PsycheColors.interactiveSelectedLabel : PsycheColors.interactivePrimaryLabel
        }
        return content.foregroundStyle(color)
    }
}

/// Shared porcelain-glass/gilded-gold theme button style. `isSelected` keeps
/// a chip in its selected (palace-gold glass + white) appearance; presses flip
/// the surface and label for the duration of the touch.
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
        let active = isSelected || configuration.isPressed
        configuration.label
            .foregroundStyle(active ? PsycheColors.interactiveSelectedLabel : PsycheColors.interactivePrimaryLabel)
            .background {
                PsycheCreamSurface(shape: shape, isActive: active)
            }
            .contentShape(shape)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

/// Unified Liquid Glass theme surface used by every theme button and
/// selectable chip. Idle renders warm jade-porcelain glass (#FAF8F3 → #EFECE3)
/// with a white specular top, porcelain rim, soft warm-grey lift, and a deep
/// palace-gold label. Pressed/selected swaps to gilded gold glass
/// (#F3D98B → #D8A83A → #B07F22) with a bright rim and white label.
struct PsycheCreamSurface<S: InsettableShape>: View {
    let shape: S
    var isActive: Bool? = nil

    @Environment(\.psycheThemePressed) private var isPressed
    @Environment(\.psycheThemeSelected) private var isSelected
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(shape: S, isActive: Bool? = nil) {
        self.shape = shape
        self.isActive = isActive
    }

    private var active: Bool { isActive ?? (isPressed || isSelected) }

    var body: some View {
        surfaceView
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
            shape
                .fill(Color.clear)
                .glassEffect(resolvedGlass, in: shape)
                .overlay { tintLayer }
                .overlay { specularLayer }
                .overlay { rimLayer }
        } else if reduceTransparency {
            ZStack {
                shape.fill(active ? PsycheColors.themeGoldDeep : PsycheColors.interactiveCreamTop)
                tintLayer
                specularLayer
                rimLayer
            }
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                tintLayer
                specularLayer
                rimLayer
            }
        }
    }

    @ViewBuilder
    private var tintLayer: some View {
        if active {
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: PsycheColors.themeGoldHighlight.opacity(0.55), location: 0.0),
                        .init(color: PsycheColors.interactiveSelectedBg.opacity(0.58), location: 0.26),
                        .init(color: PsycheColors.themeGoldDeep.opacity(0.88), location: 0.68),
                        .init(color: PsycheColors.themeGoldText.opacity(0.92), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        } else {
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: PsycheColors.interactiveCreamTop.opacity(0.86), location: 0.0),
                        .init(color: PsycheColors.interactiveCreamTop.opacity(0.74), location: 0.46),
                        .init(color: PsycheColors.interactiveCreamBottom.opacity(0.82), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
    }

    private var specularLayer: some View {
        shape.fill(
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(active ? 0.46 : 0.55), location: 0.0),
                    .init(color: Color.white.opacity(0.0), location: active ? 0.34 : 0.42),
                    .init(color: Color.white.opacity(0.0), location: 0.72),
                    .init(
                        color: (active ? PsycheColors.interactiveSelectedBorder : PsycheColors.interactiveCreamBorder)
                            .opacity(active ? 0.40 : 0.55),
                        location: 1.0
                    )
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .allowsHitTesting(false)
    }

    private var rimLayer: some View {
        shape.strokeBorder(
            LinearGradient(
                colors: active
                    ? [PsycheColors.themeGoldHighlight.opacity(0.95), PsycheColors.themeGoldDeep.opacity(0.72)]
                    : [Color.white.opacity(0.92), PsycheColors.interactiveCreamBorder.opacity(0.95)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: active ? 1 : 0.75
        )
        .allowsHitTesting(false)
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        let tint = active
            ? PsycheColors.themeGoldDeep.opacity(0.55)
            : PsycheColors.interactiveCreamTop.opacity(0.45)
        return Glass.regular.tint(tint).interactive()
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
            .environment(\.psycheThemePressed, configuration.isPressed)
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

/// Drop-in replacement for `.borderedProminent` that keeps the system
/// control-size rhythm while rendering the palace-gold-on-porcelain-glass treatment.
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
            .environment(\.psycheThemePressed, configuration.isPressed)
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
