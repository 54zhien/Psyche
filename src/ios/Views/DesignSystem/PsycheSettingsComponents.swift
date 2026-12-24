import SwiftUI

/// A plain Keyline glyph. Rows with leading icons combine its width with
/// their horizontal gap when aligning headings and footnotes.
struct SettingsLeadingIcon: View {
    static let textInset: CGFloat = 26 + PsycheSpacing.md
    let systemImage: String
    var tint: PsycheCategoryTint? = nil

    var body: some View {
        PsycheIconView(systemName: systemImage, size: PsycheIconMetrics.action)
            .foregroundStyle(tint?.color ?? PsycheColors.iconPrimary)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}

typealias PsycheSettingsIconBadge = SettingsLeadingIcon
