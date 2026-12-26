import SwiftUI

/// The navigation stack supplies a section gap only within Settings. Editors
/// launched from chat and bot creation keep their own surfaces and spacing.
extension EnvironmentValues {
    var isPsycheSettings: Bool { psycheSettingsSectionGap != nil }
}

enum PsycheSettingsGold {
    static let separator = HomeGold.rule.opacity(0.65)
    static let control = PsycheColors.glassButtonGold
    static let recess = Color(uiColor: PsycheUIColors.dynamic(light: 0x242421, lightAlpha: 0.055,
                                                            dark: 0xFFFFF6, darkAlpha: 0.075))
}

struct PsycheSettingsCanvas: View {
    @Environment(\.isPsycheSettings) private var settings

    var body: some View {
        (settings ? Color(uiColor: HomeGold.canvasUI) : PsycheColors.bgCanvas)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PsycheSettingsHeading: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        Group {
            if settings {
                HStack(spacing: PsycheSpacing.sm) {
                    Path { path in
                        for x in [CGFloat(1), 4.5, 8] {
                            path.move(to: CGPoint(x: x, y: 9))
                            path.addLine(to: CGPoint(x: x + 3, y: 1))
                        }
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                    .foregroundStyle(PsycheSettingsGold.control)
                    .frame(width: 12, height: 10)
                    .accessibilityHidden(true)
                    content
                        .font(PsycheTypography.sectionHeader.weight(.semibold))
                        .foregroundStyle(HomeGold.onGlass)
                        .layoutPriority(1)
                    LinearGradient(colors: [HomeGold.accent.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(height: 1 / scale)
                        .accessibilityHidden(true)
                }
            } else {
                content
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.lg)
            }
        }
        .textCase(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

struct PsycheSettingsNote: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        content
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(settings ? HomeGold.secondary : PsycheColors.textSecondary)
            .padding(.horizontal, settings ? 0 : PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsSwitchTint: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        content.tint(settings ? PsycheSettingsGold.control : Color.green)
    }
}

extension View {
    func settingsSwitchTint() -> some View { modifier(SettingsSwitchTint()) }
}

/// Small inset tile shared by navigation links and custom settings rows.
struct PsycheSettingsIconTile: ViewModifier {
    var destructive = false

    func body(content: Content) -> some View {
        let tile = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .foregroundStyle(destructive ? PsycheColors.statusErrorText : HomeGold.onGlass)
            .frame(width: PsycheMetrics.Settings.iconSize, height: PsycheMetrics.Settings.iconSize)
            .background(HomeGold.accent.opacity(0.15), in: tile)
            .accessibilityHidden(true)
    }
}

struct SettingsLeadingIcon: View {
    @Environment(\.isPsycheSettings) private var settings
    let systemImage: String
    var tint: PsycheCategoryTint? = nil

    var body: some View {
        if settings {
            PsycheIconView(systemName: systemImage, size: 17)
                .modifier(PsycheSettingsIconTile())
        } else {
            PsycheIconView(systemName: systemImage, size: PsycheIconMetrics.action)
                .foregroundStyle(tint?.color ?? PsycheColors.iconPrimary)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
        }
    }
}

typealias PsycheSettingsIconBadge = SettingsLeadingIcon
