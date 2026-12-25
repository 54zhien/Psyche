import SwiftUI

/// Shared with the session's drill-down pages. Keep native list navigation,
/// search, swipe actions, context menus and switches inside the outlined rows.
extension View {
    func sessionMenuCanvas() -> some View {
        listStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 12)
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
    }

    func sessionMenuRow() -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheSettingsHairline.capsuleRadius, style: .continuous)
        return self
            .frame(minHeight: 38)
            .listRowInsets(EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18))
            .listRowSeparator(.hidden)
            .listSectionSeparator(.hidden)
            .listRowBackground(
                shape.fill(PsycheSettingsHairline.cardFill)
                    .overlay(shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px))
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            )
    }
}
