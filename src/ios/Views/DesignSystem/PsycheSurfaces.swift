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

    /// Electric-gold label on porcelain glass; flips to the dark gold selected
    /// label only when selected (never on press).
    func psycheThemeLabel(isEnabled: Bool = true) -> some View {
        modifier(PsycheThemeLabelModifier(isEnabled: isEnabled))
    }

    /// Thin dark-gold outline that keeps #F5DC1C foregrounds crisp and legible
    /// on white porcelain glass and system backgrounds.
    func psycheGoldOutline(_ isActive: Bool = true, opacity: Double = 1) -> some View {
        modifier(PsycheGoldOutlineModifier(isActive: isActive, opacity: opacity))
    }
}

private struct PsycheGoldOutlineModifier: ViewModifier {
    let isActive: Bool
    let opacity: Double

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            content
                .shadow(color: PsycheColors.themeGoldStroke.opacity(opacity), radius: 0, x: 0.55, y: 0.55)
                .shadow(color: PsycheColors.themeGoldStroke.opacity(opacity), radius: 0, x: -0.55, y: -0.55)
        } else {
            content
        }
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
        return content
            .foregroundStyle(color)
            .psycheGoldOutline(!isSelected, opacity: isEnabled ? 1 : 0.45)
    }
}

/// Shared porcelain-glass/electric-gold theme button style. `isSelected` keeps
/// a chip in its selected (electric-gold glass + dark label) appearance; presses
/// use the default interactive glass response without swapping the color.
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
            .psycheGoldOutline(!isSelected)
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

/// Unified Liquid Glass theme surface used by every theme button and
/// selectable chip. Idle uses Apple's default interactive glass with a very
/// white porcelain overlay (#FFFFFF → #F7F7F5, #E7E7E4 rim, white 70%
/// highlight, neutral light-grey shadow) and an electric-gold outlined label.
/// Selected swaps to the electric-gold surface (#F5DC1C) with a thin dark-gold
/// outline (#7A5F00) and dark selected label.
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
                .glassEffect(.regular.interactive(), in: shape)
                .overlay { tintLayer }
                .overlay { specularLayer }
                .overlay { rimLayer }
        } else if reduceTransparency {
            ZStack {
                shape.fill(active ? PsycheColors.interactiveSelectedBg : PsycheColors.interactiveCreamTop)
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
                        .init(color: PsycheColors.themeGoldHighlight.opacity(0.95), location: 0.0),
                        .init(color: PsycheColors.themeGold.opacity(0.96), location: 0.26),
                        .init(color: PsycheColors.themeGold.opacity(0.98), location: 0.64),
                        .init(color: PsycheColors.themeGoldDeep.opacity(0.96), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        } else {
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: PsycheColors.interactiveCreamTop.opacity(0.88), location: 0.0),
                        .init(color: PsycheColors.interactiveCreamTop.opacity(0.82), location: 0.48),
                        .init(color: PsycheColors.interactiveCreamBottom.opacity(0.88), location: 1.0)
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
                    .init(color: Color.white.opacity(active ? 0.52 : 0.70), location: 0.0),
                    .init(color: Color.white.opacity(0.0), location: active ? 0.34 : 0.42),
                    .init(color: Color.white.opacity(0.0), location: 0.72),
                    .init(
                        color: (active ? PsycheColors.themeGoldStroke : PsycheColors.interactiveCreamBorder)
                            .opacity(active ? 0.30 : 0.45),
                        location: 1.0
                    )
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var rimLayer: some View {
        if active {
            shape.strokeBorder(PsycheColors.themeGoldStroke, lineWidth: 1)
                .allowsHitTesting(false)
        } else {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.88), PsycheColors.interactiveCreamBorder],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.75
            )
            .allowsHitTesting(false)
        }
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
