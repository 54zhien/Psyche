//
//  UnifiedModelPickerChrome.swift
//  PsycheApp (split from UnifiedModelPicker.swift)
//

import SwiftUI

// MARK: - Settings-style chrome

/// Settings pickers share the Settings canvas. Composer pickers retain their
/// existing system material and grouped styling.
struct ModelPickerCanvasChrome: ViewModifier {
    let settings: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .psycheSettingsFlatListCanvas()
                .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
        } else {
            content.psycheGroupedListCanvas()
        }
    }
}

/// Use the same divided rows as the other Settings lists.
private struct ModelPickerRowChrome: ViewModifier {
    let settings: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .settingsNovaListCardRow()
        } else {
            content.psycheGroupedRow()
        }
    }
}

private struct ModelPickerSectionHeaderChrome: ViewModifier {
    let settings: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if settings {
            content
                .settingsSectionHeading()
        } else {
            content
                .font(PsycheTypography.bodyLarge)
                .textCase(nil)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

extension View {
    func modelPickerRow(settings: Bool) -> some View {
        modifier(ModelPickerRowChrome(settings: settings))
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
