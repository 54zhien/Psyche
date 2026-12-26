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

struct PsycheSecondaryActionStyle: ButtonStyle {
    var destructive = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(destructive ? PsycheColors.statusErrorText : PsycheColors.textPrimary)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .background(destructive ? PsycheColors.statusErrorBg : PsycheColors.interactiveSecondaryBg, in: Capsule())
            .contentShape(Capsule())
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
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
            .background(shape.fill(PsycheColors.interactivePrimaryBg))
            .clipShape(shape)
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
    let systemImage: String
    var tint: PsycheCategoryTint? = nil

    var body: some View {
        SettingsLeadingIcon(systemImage: systemImage, tint: tint)
            .accessibilityHidden(true)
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

/// The glass stays clear around the solid face, including on older systems.
struct PsycheGlassButtonFill<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.inset(by: 3)
            .fill(PsycheColors.glassButtonGold)
            .allowsHitTesting(false)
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
