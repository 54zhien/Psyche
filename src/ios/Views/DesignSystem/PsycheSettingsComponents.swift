import SwiftUI

/// The glyph occupies the same leading edge as a text-only setting.
struct SettingsLeadingIcon: View {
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
