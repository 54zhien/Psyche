import SwiftUI

/// The navigation stack supplies a section gap only within Settings. Editors
/// launched from chat and bot creation keep their own surfaces and spacing.
extension EnvironmentValues {
    var isPsycheSettings: Bool { psycheSettingsSectionGap != nil }
}

enum PsycheSettingsPalette {
    static let separator = PsycheSettingsHairline.dividerColor
    static let recess = Color(uiColor: PsycheUIColors.dynamic(light: 0x242424, lightAlpha: 0.055,
                                                            dark: 0xFFFFFF, darkAlpha: 0.075))
}

struct PsycheSettingsCanvas: View {
    var body: some View {
        PsycheColors.bgCanvas
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PsycheSettingsHeading: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        Group {
            if settings {
                content
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .layoutPriority(1)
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
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, settings ? 0 : PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsSwitchTint: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        if settings {
            content
        } else {
            content.tint(.green)
        }
    }
}

extension View {
    func settingsSwitchTint() -> some View { modifier(SettingsSwitchTint()) }
}

struct SettingsLeadingIcon: View {
    let systemImage: String
    var tint: PsycheCategoryTint? = nil
    @Environment(\.isPsycheSettings) private var settings

    var body: some View {
        PsycheIconView(systemName: systemImage, size: settings ? 20 : PsycheIconMetrics.action)
            .foregroundStyle(settings ? PsycheColors.iconPrimary : (tint?.color ?? PsycheColors.iconPrimary))
            .frame(width: PsycheMetrics.Settings.iconSize, height: PsycheMetrics.Settings.iconSize)
            .accessibilityHidden(true)
    }
}

typealias PsycheSettingsIconBadge = SettingsLeadingIcon
