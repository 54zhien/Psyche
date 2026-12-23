import SwiftUI
import UIKit

struct PsycheSettingsSectionHeader: View {
    let title: LocalizedStringKey
    var disclosure: (() -> Void)? = nil

    @ScaledMetric(relativeTo: .footnote) private var fontSize = PsycheMetrics.Settings.sectionHeaderFontSize
    @ScaledMetric(relativeTo: .footnote) private var lineHeight = PsycheMetrics.Settings.sectionHeaderLineHeight
    @ScaledMetric(relativeTo: .footnote) private var disclosureSize = PsycheMetrics.Settings.disclosureSize

    init(title: LocalizedStringKey, disclosure: (() -> Void)? = nil) {
        self.title = title
        self.disclosure = disclosure
    }

    var body: some View {
        Group {
            if let disclosure {
                Button(action: disclosure) {
                    label
                }
                .buttonStyle(PsychePressableButtonStyle())
            } else {
                label
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var label: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Text(title)
                .font(PsycheTypography.sectionHeader)
                .foregroundStyle(PsycheColors.textSecondary)
                .lineSpacing(max(0, lineHeight - UIFont.systemFont(ofSize: fontSize).lineHeight))

            if disclosure != nil {
                PsycheIconView(systemName: "chevron.forward", size: PsycheIconMetrics.compact)
                    .font(.system(size: disclosureSize, weight: .semibold))
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: lineHeight, alignment: .leading)
        .padding(.top, PsycheMetrics.Settings.sectionHeaderTopSpacing)
        .padding(.bottom, PsycheMetrics.Settings.sectionHeaderBottomSpacing)
        .padding(.horizontal, PsycheMetrics.Settings.sectionHeaderPaddingH)
        .contentShape(Rectangle())
    }
}

struct PsycheSettingsCardGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheMetrics.Settings.sectionRadius, style: .continuous)
        VStack(spacing: 0) {
            content
        }
        .background(shape.fill(PsycheColors.bgGroupedSurface))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
    }
}

struct PsycheSettingsRowSurface: ViewModifier {
    var minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, PsycheMetrics.Settings.rowPaddingH)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
            .listRowSeparator(.hidden)
            .listRowBackground(PsycheColors.bgGroupedSurface)
    }
}

struct PsycheSettingsIconBadge: View {
    let systemImage: String
    var tint: PsycheCategoryTint? = nil
    var outline: PsycheListIconBadge.Outline = .roundedSquare

    var body: some View {
        PsycheListIconBadge(systemImage: systemImage, tint: tint, outline: outline)
    }
}
