import SwiftUI

struct PsycheSettingsIconBadge: View {
    let systemImage: String
    var tint: PsycheCategoryTint? = nil
    var outline: PsycheListIconBadge.Outline = .roundedSquare

    var body: some View {
        PsycheListIconBadge(systemImage: systemImage, tint: tint, outline: outline)
    }
}
