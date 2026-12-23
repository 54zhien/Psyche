import SwiftUI
import UIKit

/// Crisp visible hairline stroke and pure surface fills matching the outlined-capsule Settings design:
/// - Light mode: pure white canvas (#FFFFFF) + pure white capsule surface (#FFFFFF) + 1pt crisp hairline stroke
/// - Dark mode: pure black canvas (#000000) + elevated dark capsule surface (#1F1F1F) + 1pt crisp hairline stroke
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

/// Whether Settings rows should render their optional leading icon. Only the Settings root opts in;
/// secondary pages and deeper destinations inherit `false` and render clean text-first rows.
private struct PsycheSettingsShowsLeadingIconsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var psycheSettingsShowsLeadingIcons: Bool {
        get { self[PsycheSettingsShowsLeadingIconsKey.self] }
        set { self[PsycheSettingsShowsLeadingIconsKey.self] = newValue }
    }
}

/// Full-page ScrollView host for Nova Settings screens over a clean pure canvas (`bgCanvas`),
/// letting hairline-outlined 27pt capsule cards stand out cleanly with zero default SwiftUI `List` chrome.
struct PsycheSettingsScrollPage<Content: View>: View {
    var bottomInset: CGFloat = PsycheSpacing.xxxl
    @ViewBuilder let content: () -> Content

    var body: some View {
        let scroll = ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                content()
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, PsycheSpacing.md)
            .padding(.bottom, bottomInset)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .scrollContentBackground(.hidden)

        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            scroll
                .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
        } else {
            scroll
        }
    }
}

/// Outlined 28pt capsule card section (single-row = true full capsule pill; multi-row = capsule-ended outlined group).
struct PsycheSettingsNovaSection<Content: View>: View {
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
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
            }

            let shape = RoundedRectangle(cornerRadius: PsycheSettingsHairline.capsuleRadius, style: .continuous)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(PsycheSettingsHairline.cardFill))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }

            if let footer {
                Text(footer)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.top, PsycheSpacing.sm)
            }
        }
    }
}

/// Standalone capsule-pill stack for individual pill options separated by 12pt spacing.
struct PsycheSettingsCapsuleGroup<Content: View>: View {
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
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(spacing: 0) {
                content()
            }

            if let footer {
                Text(footer)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.top, PsycheSpacing.sm)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Wraps any single settings row as an individual 28pt capsule pill with a crisp 1pt hairline border.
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
    /// Renders a standalone settings row as a 28pt capsule pill with a crisp 1pt hairline stroke.
    func psycheSettingsCapsulePill() -> some View {
        modifier(PsycheSettingsCapsulePillModifier())
    }
}

/// Delicate 0.5pt hairline divider inside a multi-row outlined capsule section.
/// The default inset is 40pt when the current Settings page shows leading icons, and 0pt for text-first rows.
struct PsycheSettingsNovaDivider: View {
    var leadingInset: CGFloat? = nil
    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons

    var body: some View {
        Rectangle()
            .fill(PsycheSettingsHairline.dividerColor)
            .frame(height: 0.5)
            .padding(.leading, leadingInset ?? (showsLeadingIcons ? 40 : 0))
            .accessibilityHidden(true)
    }
}

/// Outlined-capsule Settings navigation row (56pt single-line, 70pt with subtitle).
/// Uses clean monochrome line icons (no colored square/circle background boxes) and a subtle disclosure chevron.
struct PsycheSettingsNovaNavRow<Destination: View, Trailing: View>: View {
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
        NavigationLink(destination: destination().environment(\.psycheSettingsShowsLeadingIcons, false)) {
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

/// Outlined-capsule Settings action/button row.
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

/// Outlined-capsule Settings toggle row (monochrome optional leading icon + right-aligned switch).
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

    var body: some View {
        HStack(spacing: 14) {
            if showsLeadingIcons, let systemImage {
                PsycheIconView(systemName: systemImage, size: PsycheIconMetrics.action)
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .frame(width: 26, height: 26, alignment: .center)
                    .accessibilityHidden(true)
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
            Toggle("", isOn: $isOn)
                .labelsHidden()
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

/// Shared layout body for outlined-capsule settings rows (monochrome line icon, airy 56pt/70pt row height, delicate chevron).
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
        if let icon { return PsycheIconView(icon, size: PsycheIconMetrics.action) }
        return systemImage.map { PsycheIconView(systemName: $0, size: PsycheIconMetrics.action) }
    }

    var body: some View {
        HStack(spacing: 14) {
            if showsLeadingIcons, let leadingIcon {
                leadingIcon
                    .foregroundStyle(
                        titleColor == PsycheColors.statusErrorText
                            ? PsycheColors.statusErrorText
                            : (tint?.color ?? PsycheColors.iconPrimary)
                    )
                    .frame(width: 26, height: 26, alignment: .center)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(titleColor)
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
                PsycheIconView(.chevronRight, size: 16)
                    .foregroundStyle(PsycheColors.iconDisclosure.opacity(0.75))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, subtitle == nil ? 16 : 14)
        .frame(
            maxWidth: .infinity,
            minHeight: subtitle == nil ? PsycheControlHeight.settingsRow : PsycheControlHeight.settingsNavMultiLine,
            alignment: .leading
        )
        .contentShape(Rectangle())
    }
}

/// Compact hero account/soul row usable inside the top outlined capsule card (avatar on left, label, trailing name + chevron).
struct PsycheSettingsProfileCard<Avatar: View, Destination: View>: View {
    let name: String
    let subtitle: String
    @ViewBuilder let avatar: () -> Avatar
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                avatar()
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())

                Text(name)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: PsycheSpacing.sm)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                }

                PsycheIconView(.chevronRight, size: 16)
                    .foregroundStyle(PsycheColors.iconDisclosure.opacity(0.75))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}
