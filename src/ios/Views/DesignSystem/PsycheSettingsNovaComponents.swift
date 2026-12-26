import SwiftUI
import UIKit

/// Outlined treatments for standalone controls and editors outside Settings.
enum PsycheSettingsHairline {
    static let strokeColor = Color(
        uiColor: PsycheUIColors.dynamic(
            light: 0x000000,
            lightAlpha: 0.10,
            dark: 0xFFFFFF,
            darkAlpha: 0.14
        )
    )

    static let dividerColor = Color(
        uiColor: PsycheUIColors.dynamic(
            light: 0x000000,
            lightAlpha: 0.14,
            dark: 0xFFFFFF,
            darkAlpha: 0.18
        )
    )

    static let cardFill = Color(
        uiColor: PsycheUIColors.dynamic(
            light: 0xFFFFFF,
            dark: 0x1F1F1F
        )
    )

    static let capsuleRadius: CGFloat = 27
}

/// Navigation hubs opt into icons. Controls below them default to text-first rows.
private struct PsycheSettingsShowsLeadingIconsKey: EnvironmentKey {
    static let defaultValue = false
}

/// Shared editors can also open outside Settings. Keep their original spacing.
private struct PsycheSettingsSectionGapKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var psycheSettingsSectionGap: CGFloat? {
        get { self[PsycheSettingsSectionGapKey.self] }
        set { self[PsycheSettingsSectionGapKey.self] = newValue }
    }

    var psycheSettingsShowsLeadingIcons: Bool {
        get { self[PsycheSettingsShowsLeadingIconsKey.self] }
        set { self[PsycheSettingsShowsLeadingIconsKey.self] = newValue }
    }
}

struct PsycheSettingsScrollPage<Content: View>: View {
    var bottomInset: CGFloat = PsycheSpacing.xxxl
    @ViewBuilder let content: () -> Content
    @Environment(\.psycheSettingsSectionGap) private var sectionGap

    var body: some View {
        let scroll = ScrollView {
            LazyVStack(alignment: .leading, spacing: sectionGap ?? 22) {
                content()
            }
            .padding(.horizontal, sectionGap == nil ? PsycheSpacing.lg : PsycheMetrics.Settings.pageInset)
            .padding(.top, PsycheSpacing.md)
            .padding(.bottom, bottomInset)
        }
        .background(PsycheSettingsCanvas())
        .scrollContentBackground(.hidden)
        .modifier(SettingsNavBarChromeModifier())

        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            scroll
                .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
        } else {
            scroll
        }
    }
}

/// Some tools also open from the terminal, outside the Settings stack.
struct PsycheSettingsCardGroup<Content: View>: View {
    @Environment(\.isPsycheSettings) private var settings
    let title: Text
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: settings ? 0 : PsycheSpacing.sm) {
            title.settingsNovaHeading()
                .padding(.bottom, settings ? PsycheSpacing.sm : 0)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PsycheSettingsRowSurface: ViewModifier {
    var field = false
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        if !settings {
            content
                .padding(.horizontal, PsycheSpacing.lg)
                .psycheSettingsCapsulePill()
        } else if field {
            content
                .padding(.horizontal, PsycheSpacing.mdPlus)
                .background(PsycheSettingsGold.recess, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            content
        }
    }
}

struct PsycheSettingsControlRow: ViewModifier {
    let minHeight: CGFloat
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        let compact = settings && minHeight == PsycheMetrics.Settings.rowMinHeight
        content
            .padding(.vertical, PsycheSpacing.sm)
            .font(PsycheTypography.bodyLarge)
            .frame(maxWidth: .infinity, minHeight: compact ? PsycheMetrics.Settings.compactRowHeight : minHeight,
                   alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct PsycheSettingsNovaSection<Content: View>: View {
    @Environment(\.isPsycheSettings) private var settings
    let title: LocalizedStringKey?
    let footer: LocalizedStringKey?
    @ViewBuilder let content: () -> Content

    init(
        _ title: LocalizedStringKey? = nil,
        footer: LocalizedStringKey? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .settingsNovaHeading()
                    .padding(.bottom, PsycheSpacing.sm)
            }

            let rows = VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if settings {
                rows
            } else {
                rows
                    .padding(.horizontal, PsycheSpacing.lg)
                    .psycheSettingsCapsulePill()
            }

            if let footer {
                Text(footer)
                    .settingsNovaFooter()
                    .padding(.top, settings ? PsycheSpacing.xxs : PsycheSpacing.sm)
            }
        }
    }
}

/// Outlined treatment for editors presented separately from Settings.
struct PsycheSettingsCapsulePillModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheSettingsHairline.capsuleRadius, style: .continuous)
        content
            .background(shape.fill(PsycheSettingsHairline.cardFill))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

extension View {
    func psycheSettingsCapsulePill() -> some View {
        modifier(PsycheSettingsCapsulePillModifier())
    }
}

/// The separator begins under the title, leaving the icon column clear.
struct PsycheSettingsNovaDivider: View {
    var leadingInset: CGFloat? = nil
    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons
    @Environment(\.isPsycheSettings) private var settings
    @Environment(\.displayScale) private var scale

    var body: some View {
        let textInset = settings ? PsycheMetrics.Settings.lineInset : 40
        Rectangle()
            .fill(settings ? PsycheSettingsGold.separator : PsycheSettingsHairline.dividerColor)
            .frame(height: settings ? 1 / scale : 0.5)
            .padding(.leading, leadingInset ?? (showsLeadingIcons ? textInset : 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PsycheSettingsNovaNavRow<Destination: View, Trailing: View>: View {
    @Environment(\.psycheSettingsSectionGap) private var sectionGap
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let icon: PsycheIcon?
    let tint: PsycheCategoryTint?
    let showsDisclosure: Bool
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        showsDisclosure: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.icon = icon
        self.tint = tint
        self.showsDisclosure = showsDisclosure
        self.trailing = trailing
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()
            .environment(\.psycheSettingsShowsLeadingIcons, false)
            .environment(\.psycheSettingsSectionGap, sectionGap)) {
            PsycheSettingsNovaRowContent(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                tint: tint,
                icon: icon,
                showsDisclosure: showsDisclosure,
                trailing: trailing
            )
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

extension PsycheSettingsNovaNavRow where Trailing == EmptyView {
    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        showsDisclosure: Bool = true,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.init(
            title,
            subtitle: subtitle,
            systemImage: systemImage,
            icon: icon,
            tint: tint,
            showsDisclosure: showsDisclosure,
            trailing: { EmptyView() },
            destination: destination
        )
    }
}

struct PsycheSettingsNovaActionRow<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let icon: PsycheIcon?
    let tint: PsycheCategoryTint?
    let isDestructive: Bool
    let showsDisclosure: Bool
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        isDestructive: Bool = false,
        showsDisclosure: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.icon = icon
        self.tint = tint
        self.isDestructive = isDestructive
        self.showsDisclosure = showsDisclosure
        self.action = action
        self.trailing = trailing
    }

    var body: some View {
        Button(action: action) {
            PsycheSettingsNovaRowContent(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                tint: isDestructive ? .red : tint,
                icon: icon,
                titleColor: isDestructive ? PsycheColors.statusErrorText : PsycheColors.textPrimary,
                showsDisclosure: showsDisclosure,
                trailing: trailing
            )
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

extension PsycheSettingsNovaActionRow where Trailing == EmptyView {
    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        isDestructive: Bool = false,
        showsDisclosure: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(
            title,
            subtitle: subtitle,
            systemImage: systemImage,
            icon: icon,
            tint: tint,
            isDestructive: isDestructive,
            showsDisclosure: showsDisclosure,
            action: action,
            trailing: { EmptyView() }
        )
    }
}

struct PsycheSettingsNovaToggleRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let tint: PsycheCategoryTint?
    @Binding var isOn: Bool

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        tint: PsycheCategoryTint? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self._isOn = isOn
    }

    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons
    @Environment(\.isPsycheSettings) private var settings

    var body: some View {
        HStack(spacing: settings ? PsycheMetrics.Settings.iconSpacing : 14) {
            if showsLeadingIcons, let systemImage {
                SettingsLeadingIcon(systemImage: systemImage)
            }
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .settingsSwitchTint()
        }
        .padding(.vertical, 12)
        .frame(
            maxWidth: .infinity,
            minHeight: subtitle == nil ? PsycheControlHeight.settingsToggle : PsycheControlHeight.settingsNavMultiLine,
            alignment: .leading
        )
        .contentShape(Rectangle())
    }
}

struct PsycheSettingsNovaRowContent<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let tint: PsycheCategoryTint?
    var icon: PsycheIcon?
    var titleColor: Color
    var showsDisclosure: Bool
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons
    @Environment(\.isPsycheSettings) private var settings

    init(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        tint: PsycheCategoryTint? = nil,
        icon: PsycheIcon? = nil,
        titleColor: Color = PsycheColors.textPrimary,
        showsDisclosure: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.icon = icon
        self.titleColor = titleColor
        self.showsDisclosure = showsDisclosure
        self.trailing = trailing
    }

    private var leadingIcon: PsycheIconView? {
        let size: CGFloat = settings ? 17 : PsycheIconMetrics.action
        if let icon { return PsycheIconView(icon, size: size) }
        return systemImage.map { PsycheIconView(systemName: $0, size: size) }
    }

    var body: some View {
        let destructive = titleColor == PsycheColors.statusErrorText
        let rowHeight = settings ? PsycheMetrics.Settings.compactRowHeight : PsycheControlHeight.settingsRow
        HStack(spacing: settings ? PsycheMetrics.Settings.iconSpacing : 14) {
            if showsLeadingIcons, let leadingIcon {
                if settings {
                    leadingIcon.modifier(PsycheSettingsIconTile(destructive: destructive))
                } else {
                    leadingIcon
                        .foregroundStyle(destructive ? PsycheColors.statusErrorText : (tint?.color ?? PsycheColors.iconPrimary))
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(settings && titleColor == PsycheColors.textPrimary ? HomeGold.ink : titleColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            trailing()
            if showsDisclosure {
                PsycheIconView(.chevronRight, size: settings ? 14 : 16)
                    .foregroundStyle(settings ? HomeGold.timestamp.opacity(0.82) : PsycheColors.iconDisclosure.opacity(0.75))
                    .flipsForRightToLeftLayoutDirection(true)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, settings ? 10 : (subtitle == nil ? 16 : 14))
        .frame(
            maxWidth: .infinity,
            minHeight: subtitle == nil ? rowHeight : PsycheControlHeight.settingsNavMultiLine,
            alignment: .leading
        )
        .contentShape(Rectangle())
    }
}
