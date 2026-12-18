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

/// Warm ivory primary-action surface: a subtle cream gradient, a fine gold
/// rim, and a soft warm shadow so it stays distinct on white/light canvases.
struct PsycheCreamSurface<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape
            .fill(
                LinearGradient(
                    colors: [PsycheColors.interactiveCreamTop, PsycheColors.interactiveCreamBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                shape.strokeBorder(PsycheColors.interactiveCreamBorder, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .shadow(color: PsycheColors.interactiveCreamShadow, radius: 4, x: 0, y: 2)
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
            .foregroundStyle(PsycheColors.interactivePrimaryLabel)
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
/// control-size rhythm while rendering the gold-on-cream primary treatment.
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
            .foregroundStyle(PsycheColors.interactivePrimaryLabel)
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
