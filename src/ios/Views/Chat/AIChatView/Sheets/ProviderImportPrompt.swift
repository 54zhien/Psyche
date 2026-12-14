//
//  ProviderImportPrompt.swift
//  Psyche - chat page (AIChatView)
//
//  Shared / opened Provider-export JSON: ProviderImportPromptModifier presents
//  ProviderImportSheet, which offers "Import as Provider" or "Add as Chat
//  Attachment".
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
//

import SwiftUI

// MARK: - Provider Import Prompt

/// Presents the import-vs-attach choice for a shared/opened Provider-export
/// JSON, plus a result alert. Extracted from AIChatView.body so the (already
/// large) body's type-checker stays cheap. [T-ios-json-open-provider-import-prompt]
struct ProviderImportPromptModifier: ViewModifier {
    @Binding var pending: AIChatView.PendingProviderImport?
    @Binding var result: String?
    /// Import the provider from JSON; returns the new instance label on success.
    let onImport: (String) -> String?
    /// Add the (temp-copied) file to the chat as an attachment.
    let onAttach: (URL) -> Void

    func body(content: Content) -> some View {
        content
            // [T-ios-provider-import-prompt-bottom-sheet] Use a real bottom
            // sheet, not .confirmationDialog. On iPad / regular width SwiftUI
            // renders .confirmationDialog (and a UIAlertController .actionSheet)
            // as a SOURCE-ANCHORED POPOVER; with no anchor it floats a centered
            // rounded card over the messages — the "not a system dialog" look
            // the user reported. A `.sheet` with detents is a genuine
            // bottom-pinned sheet on BOTH iPhone and iPad.
            .sheet(item: $pending) { item in
                ProviderImportSheet(
                    onImport: {
                        pending = nil
                        if let label = onImport(item.json) {
                            result = AppLocalized("Imported provider \"\(label)\".")
                        } else {
                            result = AppLocalized("Could not import this provider configuration.")
                        }
                        try? FileManager.default.removeItem(at: item.fileURL)
                    },
                    onAttach: {
                        pending = nil
                        onAttach(item.fileURL)
                    },
                    onCancel: {
                        try? FileManager.default.removeItem(at: item.fileURL)
                        pending = nil
                    }
                )
            }
            .alert(
                AppLocalized("Provider Import"),
                isPresented: Binding(
                    get: { result != nil },
                    set: { if !$0 { result = nil } }
                )
            ) {
                Button(AppLocalized("OK"), role: .cancel) { result = nil }
            } message: {
                Text(result ?? "")
            }
    }
}

// MARK: - Provider Import Bottom Sheet

/// Bottom sheet offering "Import as Provider" vs "Add as Chat Attachment" for a
/// shared/opened Provider-export JSON. A real sheet (not .confirmationDialog)
/// so it pins to the bottom on iPad too, instead of floating a centered popover
/// card. [T-ios-provider-import-prompt-bottom-sheet]
private struct ProviderImportSheet: View {
    let onImport: () -> Void
    let onAttach: () -> Void
    let onCancel: () -> Void

    /// Set once the user taps any explicit button, so the `.onDisappear`
    /// safety-cleanup only fires for a genuine swipe-to-dismiss (no choice).
    @State private var chose = false

    var body: some View {
        let badgeShape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        VStack(spacing: PsycheSpacing.xl) {
            VStack(spacing: PsycheSpacing.smPlus) {
                PsycheIconView(systemName: "doc.badge.gearshape", size: 24, fallbackWeight: .medium)
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)
                    .background(badgeShape.fill(PsycheColors.bgElevatedPrimary))
                    .clipShape(badgeShape)
                    .overlay {
                        badgeShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)
                    .padding(.top, PsycheSpacing.sm)
                Text(AppLocalized("Provider Configuration Detected"))
                    .font(PsycheTypography.titleLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(AppLocalized("This JSON file looks like an exported provider configuration. Import it as a new provider, or add it to the chat as a file attachment?"))
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: PsycheSpacing.smPlus) {
                Button(action: { chose = true; onImport() }) {
                    Text(AppLocalized("Import as Provider"))
                        .font(PsycheTypography.labelLarge)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())

                Button(action: { chose = true; onAttach() }) {
                    Text(AppLocalized("Add as Chat Attachment"))
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                        .padding(.horizontal, PsycheSpacing.lg)
                        .background(
                            RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                                .fill(PsycheColors.interactiveSecondaryBg)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                                .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                                .allowsHitTesting(false)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())

                Button(role: .cancel, action: { chose = true; onCancel() }) {
                    Text(AppLocalized("Cancel"))
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                        .contentShape(Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())
            }
        }
        .padding(PsycheSpacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PsycheColors.bgGrouped)
        .presentationDetents([.height(390), .medium])
        .presentationDragIndicator(.visible)
        // Swipe-to-dismiss without tapping a button still needs cleanup.
        .onDisappear { if !chose { onCancel() } }
    }
}
