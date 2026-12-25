//
//  UnifiedModelPickerChrome.swift
//  PsycheApp (split from UnifiedModelPicker.swift)
//

import SwiftUI

// MARK: - Settings-style chrome

/// Where a row sits inside its outlined Settings card, so each row can draw
/// only its share of the 27pt capsule outline.
enum SettingsCardPosition {
    case only, first, middle, last
}

/// The composer sheet's panel material is drawn by the system (the iOS 26
/// floating Liquid Glass sheet), so its List must stay transparent rather than
/// paint a second, square canvas over the panel's rounded corners.
struct ModelPickerCanvasChrome: ViewModifier {
    let settings: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .listStyle(.grouped)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
        } else {
            content.psycheGroupedListCanvas()
        }
    }
}

/// Rows use the Settings page's outlined capsule surface: pure card fill with a
/// crisp hairline edge. The fill/stroke is drawn per row with only the outer
/// edges of the section, so the card keeps its shape while the List stays lazy.
private struct ModelPickerRowChrome: ViewModifier {
    let settings: Bool
    var position: SettingsCardPosition = .only

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .listRowInsets(EdgeInsets(top: PsycheSpacing.md, leading: 2 * PsycheSpacing.lg,
                                         bottom: PsycheSpacing.md, trailing: 2 * PsycheSpacing.lg))
                .listRowBackground(SettingsCardRowBackground(position: position)
                    .padding(.horizontal, PsycheSpacing.lg))
                .listRowSeparatorTint(PsycheSettingsHairline.dividerColor)
        } else {
            content.psycheGroupedRow()
        }
    }
}

/// One row's contribution to a Settings card. First/last rows round the outer
/// corners; middle rows draw only the left and right hairline edges.
private struct SettingsCardRowBackground: View {
    let position: SettingsCardPosition

    var body: some View {
        GeometryReader { proxy in
            let rect = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 0.5, dy: 0.5)
            let radius = min(PsycheSettingsHairline.capsuleRadius,
                             min(rect.width, rect.height) / 2)
            ZStack {
                fillPath(in: rect, radius: radius)
                    .fill(PsycheSettingsHairline.cardFill)
                strokePath(in: rect, radius: radius)
                    .stroke(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
            }
        }
    }

    private func fillPath(in rect: CGRect, radius: CGFloat) -> Path {
        switch position {
        case .only:
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        case .first:
            return UnevenRoundedRectangle(topLeadingRadius: radius,
                                          bottomLeadingRadius: 0,
                                          bottomTrailingRadius: 0,
                                          topTrailingRadius: radius,
                                          style: .continuous).path(in: rect)
        case .middle:
            return Path(rect)
        case .last:
            return UnevenRoundedRectangle(topLeadingRadius: 0,
                                          bottomLeadingRadius: radius,
                                          bottomTrailingRadius: radius,
                                          topTrailingRadius: 0,
                                          style: .continuous).path(in: rect)
        }
    }

    private func strokePath(in rect: CGRect, radius: CGFloat) -> Path {
        guard position != .only else {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
        var path = Path()
        let minX = rect.minX, maxX = rect.maxX
        let minY = rect.minY, maxY = rect.maxY
        let drawsTop = position == .first
        let drawsBottom = position == .last
        let drawsSides = position == .middle

        if drawsTop {
            path.move(to: CGPoint(x: minX, y: maxY))
            path.addLine(to: CGPoint(x: minX, y: minY + radius))
            path.addQuadCurve(to: CGPoint(x: minX + radius, y: minY),
                              control: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: maxX - radius, y: minY))
            path.addQuadCurve(to: CGPoint(x: maxX, y: minY + radius),
                              control: CGPoint(x: maxX, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: maxY))
        } else if drawsBottom {
            path.move(to: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: minX, y: maxY - radius))
            path.addQuadCurve(to: CGPoint(x: minX + radius, y: maxY),
                              control: CGPoint(x: minX, y: maxY))
            path.addLine(to: CGPoint(x: maxX - radius, y: maxY))
            path.addQuadCurve(to: CGPoint(x: maxX, y: maxY - radius),
                              control: CGPoint(x: maxX, y: maxY))
            path.addLine(to: CGPoint(x: maxX, y: minY))
        } else if drawsSides {
            path.move(to: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: minX, y: maxY))
            path.move(to: CGPoint(x: maxX, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: maxY))
        }
        return path
    }
}

private struct ModelPickerSectionHeaderChrome: ViewModifier {
    let settings: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .settingsNovaHeading()
                .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: PsycheSpacing.lg,
                                          bottom: PsycheSpacing.md, trailing: PsycheSpacing.lg))
                .listRowSeparator(.hidden)
        } else {
            content
                .font(PsycheTypography.bodyLarge)
                .textCase(nil)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

extension View {
    func modelPickerRow(settings: Bool,
                        position: SettingsCardPosition = .only) -> some View {
        modifier(ModelPickerRowChrome(settings: settings, position: position))
    }

    @ViewBuilder
    func modelPickerNote(settings: Bool) -> some View {
        if settings {
            settingsSectionFooter()
        } else {
            psycheGroupedRow()
        }
    }

    func modelPickerSectionHeader(settings: Bool) -> some View {
        modifier(ModelPickerSectionHeaderChrome(settings: settings))
    }
}
