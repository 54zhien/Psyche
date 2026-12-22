import SwiftUI

// MARK: - Shadow Voice Provider detail [T-mimo-shadow-voice]

struct ShadowVoiceProviderDetailView: View {
    let instanceId: String
    @ObservedObject private var store = ProviderConfigStore.shared
    @State private var quickTestEntry: ModelEntry?

    private var instance: ProviderInstance? { store.instance(for: instanceId) }
    private var shadow: ProviderConfigStore.ShadowVoiceProvider? {
        store.shadowVoiceProviders().first { $0.instanceId == instanceId }
    }

    var body: some View {
        List {
            Section {
                LabeledContent {
                    Text(instance?.label ?? "—")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                } label: {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "key.fill", tint: .blue)
                        Text("Credential from", comment: "Shadow voice credential label")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                    }
                }
                .psycheSettingsFlatRow()
                if let base = instance?.effectiveCustomBaseURL {
                    LabeledContent {
                        Text(base)
                            .font(PsycheTypography.code)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } label: {
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheSettingsIconBadge(systemImage: "link", tint: .blue)
                            Text("Endpoint", comment: "Shadow voice endpoint label")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                    }
                    .psycheSettingsFlatRow()
                }
            } footer: {
                Text("This voice service shares the API key and endpoint of its provider. To change them, edit that provider.",
                     comment: "Shadow voice provenance note")
            }

            if let asr = shadow?.inputModels, !asr.isEmpty {
                Section {
                    ForEach(asr) { entry in
                        modelRow(entry, systemImage: "waveform.and.mic", tint: .purple)
                            .psycheSettingsFlatRow()
                    }
                } header: {
                    Text(AppLocalized("Speech to Text", comment: "ASR section"))
                        .psycheSectionHeaderText()
                }
            }

            if let tts = shadow?.outputModels, !tts.isEmpty {
                Section {
                    ForEach(tts) { entry in
                        modelRow(entry, systemImage: "speaker.wave.2.fill", tint: .green)
                            .psycheSettingsFlatRow()
                    }
                } header: {
                    Text(AppLocalized("Text to Speech", comment: "TTS section"))
                        .psycheSectionHeaderText()
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { !store.isVoiceShadowDisabled(instanceId) },
                    set: { store.setVoiceShadowDisabled(!$0, for: instanceId) }
                )) {
                    Text("Show in Voice Services", comment: "Shadow voice enable toggle")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                }
                .psycheSettingsFlatRow()
            } footer: {
                Text("Turn off to hide this voice service. The provider's text models are unaffected.",
                     comment: "Shadow voice toggle note")
            }
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle(shadow?.displayName ?? instance?.label ?? AppLocalized("Voice Service"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $quickTestEntry) { entry in
            ModelQuickTestSheet(entry: entry)
                .id(entry.id)
                .presentationDetents([.medium, .large])
        }
    }

    private func modelRow(_ entry: ModelEntry, systemImage: String, tint: PsycheCategoryTint) -> some View {
        Button {
            quickTestEntry = entry
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                PsycheSettingsIconBadge(systemImage: systemImage, tint: tint)
                Text(entry.baseModel.displayName)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer()
                PsycheIconView(systemName: "bolt.fill")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheCategoryTint.orange.color)
                    .accessibilityHidden(true)
            }
        }
    }
}
