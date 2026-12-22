//
//  ProviderInstanceDetailSheets.swift
//  Psyche
//

import SwiftUI

// MARK: - Add Custom Model Sheet

struct AddCustomModelSheet: View {
    let instanceId: String
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var modelId = ""
    @State private var displayName = ""
    @State private var imageInput = false
    @State private var audioInput = false
    @State private var videoInput = false
    @State private var pdfInput = false
    @State private var imageOutput = false
    @State private var audioOutput = false
    @State private var contextWindowText = ""
    @State private var supportsThinking = false
    @State private var duplicateError: String?

    private var instance: ProviderInstance? { store.instance(for: instanceId) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Model ID (e.g. claude-3-opus-latest)", text: $modelId)
                        .font(PsycheTypography.code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: modelId) { _ in duplicateError = nil }
                        .psycheSettingsFlatRow()

                    TextField("Display name (optional)", text: $displayName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Model")
                        .psycheSectionHeaderText()
                } footer: {
                    if let duplicateError {
                        Text(duplicateError)
                            .foregroundStyle(PsycheColors.statusErrorText)
                    } else {
                        Text("Leave display name empty to use the model ID.")
                    }
                }

                Section {
                    HStack {
                        Text(AppLocalized("Context Window"))
                        Spacer()
                        TextField("128000", text: $contextWindowText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 120)
                    }
                    .psycheSettingsFlatRow()
                    Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                        .psycheSettingsFlatRow()
                } header: {
                    Text(AppLocalized("Capabilities"))
                        .psycheSectionHeaderText()
                } footer: {
                    Text(AppLocalized("Context window size in tokens. Leave empty for default."))
                }

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .psycheSettingsFlatRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .psycheSettingsFlatRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .psycheSettingsFlatRow()
                    Toggle("Video input", isOn: $videoInput)
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Text input is always supported. Disable modalities the model doesn't actually support to prevent sending unsupported attachments.")
                }

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .psycheSettingsFlatRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Output Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Enable for models that generate images (e.g. gpt-image-1, dall-e-3, flux) or audio (e.g. TTS models). Text output is always enabled.")
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Add Custom Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add") { addModel() }
                        .font(.body.weight(.semibold))
                        .disabled(modelId.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { initializeModalityFromProvider() }
        }
    }

    private func initializeModalityFromProvider() {
        guard let instance else { return }
        let defaultModality = instance.providerType.defaultModality
        imageInput = defaultModality.contains(.imageInput)
        pdfInput = false
        audioInput = defaultModality.contains(.audioInput)
        videoInput = defaultModality.contains(.videoInput)
        imageOutput = defaultModality.contains(.imageOutput)
        audioOutput = defaultModality.contains(.audioOutput)
    }

    private func addModel() {
        guard let instance else { return }
        let trimmedId = modelId.trimmingCharacters(in: .whitespaces)
        guard !trimmedId.isEmpty else { return }
        let rawName = displayName
        let name = rawName.trimmingCharacters(in: .whitespaces).isEmpty ? "" : rawName

        var modality: ModelModality = [.textInput, .textOutput]
        if imageInput { modality.insert(.imageInput) }
        if pdfInput { modality.insert(.pdfInput) }
        if audioInput { modality.insert(.audioInput) }
        if videoInput { modality.insert(.videoInput) }
        if imageOutput { modality.insert(.imageOutput) }
        if audioOutput { modality.insert(.audioOutput) }

        let parsedContextWindow = Int(contextWindowText.trimmingCharacters(in: .whitespaces))

        let instanceLabel = instance.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = LLMModel(
            id: trimmedId,
            displayName: name.isEmpty ? trimmedId : name,
            provider: instanceLabel.isEmpty ? instance.providerType.displayName : instanceLabel,
            modalityOverride: modality,
            contextWindow: parsedContextWindow,
            supportsReasoning: supportsThinking
        )
        let entry = ModelEntry(providerInstanceId: instance.id, model: model, isCustom: true)
        if store.addEntry(entry) {
            dismiss()
        } else {
            duplicateError = AppLocalized("Model ID \"\(trimmedId)\" already exists.")
        }
    }
}

// MARK: - Model Entry Detail Sheet

struct ModelEntryDetailSheet: View {
    let entry: ModelEntry
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    /// Human-readable owner of this model, resolved from the entry's OWNING INSTANCE rather than from
    /// `entry.model.provider`.
    private var providerDisplayName: String {
        if let instance = store.config.instances.first(where: { $0.id == entry.providerInstanceId }) {
            let label = instance.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? instance.providerType.displayName : label
        }
        return entry.model.provider
    }

    @State private var displayName: String = ""
    @State private var modelId: String = ""
    @State private var isHidden: Bool = false
    @State private var imageInput: Bool = false
    @State private var pdfInput: Bool = false
    @State private var audioInput: Bool = false
    @State private var videoInput: Bool = false
    @State private var imageOutput: Bool = false
    @State private var audioOutput: Bool = false
    @State private var contextWindowText: String = ""
    @State private var supportsThinking: Bool = false
    @State private var maxTokensText: String = ""
    /// Presents the modality-matched Quick Test sheet.
    @State private var showQuickTest: Bool = false
    @State private var showForceThinkingAlert: Bool = false
    @State private var showResetAlert: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Model ID")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        if entry.isCustom {
                            TextField("model-id", text: $modelId, axis: .vertical)
                                .font(PsycheTypography.code)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            Text(entry.model.id)
                                .font(PsycheTypography.code)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                    .psycheSettingsFlatRow()

                    HStack {
                        Text("Display Name")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        TextField("Display name", text: $displayName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .psycheSettingsFlatRow()

                    HStack {
                        Text("Provider")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        Text(providerDisplayName)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()

                    if entry.isCustom {
                        HStack {
                            Text("Type")
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                            PsycheStatusPill("Custom", tone: .warning)
                        }
                        .psycheSettingsFlatRow()
                    }
                } header: {
                    Text("Identity")
                        .psycheSectionHeaderText()
                }

                if entry.isCustom {
                    Section {
                        HStack {
                            Text(AppLocalized("Context Window"))
                            Spacer()
                            TextField("128000", text: $contextWindowText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 120)
                        }
                        .psycheSettingsFlatRow()
                        maxTokensField()
                            .psycheSettingsFlatRow()
                        Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                            .psycheSettingsFlatRow()
                    } header: {
                        Text(AppLocalized("Capabilities"))
                            .psycheSectionHeaderText()
                    } footer: {
                        Text(AppLocalized("Context window and max output tokens in tokens. Leave empty for default."))
                    }
                } else {
                    Section {
                        HStack {
                            Text(AppLocalized("Context Window"))
                            Spacer()
                            TextField(
                                "\(entry.baseModel.contextWindowTokens)",
                                text: $contextWindowText
                            )
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 120)
                        }
                        .psycheSettingsFlatRow()

                        maxTokensField()
                            .psycheSettingsFlatRow()

                        HStack {
                            Text(AppLocalized("Thinking"))
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                            if supportsThinking {
                                PsycheStatusPill(localized: AppLocalized("Supported"), tone: .success, dotColor: PsycheColors.connectionReady)
                            } else if entry.baseModel.supportsReasoning == false {
                                Text(AppLocalized("Not Supported"))
                                    .foregroundStyle(PsycheColors.textSecondary)
                            } else {
                                Text(AppLocalized("Unknown"))
                                    .foregroundStyle(PsycheColors.textTertiary)
                                Button(AppLocalized("Force Enable")) {
                                    showForceThinkingAlert = true
                                }
                                .font(PsycheTypography.labelSmall)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .psycheSettingsFlatRow()
                    } header: {
                        Text(AppLocalized("Capabilities"))
                            .psycheSectionHeaderText()
                    } footer: {
                        Text(AppLocalized("Leave Context Window empty to use auto-detected value. Leave Max Output Tokens empty to follow the provider default."))
                    }
                }

                Section {
                    Toggle("Hidden", isOn: $isHidden)
                        .psycheSettingsFlatRow()
                } footer: {
                    Text("Hidden models won't appear in the model picker.")
                }

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .psycheSettingsFlatRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .psycheSettingsFlatRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .psycheSettingsFlatRow()
                    Toggle("Video input", isOn: $videoInput)
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Text input is always enabled. Configure which additional input modalities this model supports.")
                }

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .psycheSettingsFlatRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Output Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Enable for models that generate images (e.g. gpt-image-1, dall-e-3, flux) or audio (e.g. TTS models). Text output is always enabled.")
                }

                if !entry.isCustom && !entry.overrides.isEmpty {
                    Section {
                        Button(role: .destructive) {
                            showResetAlert = true
                        } label: {
                            HStack {
                                PsycheIconView(systemName: "arrow.counterclockwise")
                                Text(AppLocalized("Reset to Default"))
                            }
                            .foregroundStyle(PsycheColors.statusErrorText)
                        }
                        .psycheSettingsFlatRow()
                    } footer: {
                        Text(AppLocalized("Clear your customizations and restore the values reported by the provider."))
                    }
                }

                Section {
                    Button {
                        AppLogger(category: "QuickTest").info("[QuickTest] button tapped model=\(entry.model.id)")
                        showQuickTest = true
                    } label: {
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheSettingsIconBadge(systemImage: "bolt.badge.checkmark", tint: .orange)
                            Text(AppLocalized("Quick Test"))
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Spacer()
                            PsycheIconView(systemName: "chevron.right")
                                .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                                .foregroundStyle(PsycheColors.iconDisclosure)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.borderless)
                    .psycheSettingsFlatRow()
                } footer: {
                    Text(AppLocalized("Run a quick test matching this model's main capability."))
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Model Details")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        Self.endEditing()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        Self.endEditing()
                        save()
                    }
                        .font(.body.weight(.semibold))
                }
            }
            .onAppear { loadFromEntry() }
            .sheet(isPresented: $showQuickTest) {
                ModelQuickTestSheet(entry: entry)
                    .id(entry.id)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .alert(
                AppLocalized("Force Enable Thinking"),
                isPresented: $showForceThinkingAlert
            ) {
                Button(AppLocalized("Enable"), role: .destructive) {
                    supportsThinking = true
                }
                Button(AppLocalized("Cancel"), role: .cancel) {}
            } message: {
                Text(AppLocalized("The provider has not declared whether this model supports thinking. Force-enabling may cause errors — you can disable it or retry if needed."))
            }
            .alert(
                AppLocalized("Reset Model Settings"),
                isPresented: $showResetAlert
            ) {
                Button(AppLocalized("Reset"), role: .destructive) {
                    resetToDefault()
                }
                Button(AppLocalized("Cancel"), role: .cancel) {}
            } message: {
                Text(AppLocalized("This will clear all customizations (including force-enabled thinking) and restore the provider's default values."))
            }
        }
    }

    /// Put the keyboard away BEFORE the sheet starts dismissing, so no keyboard state is left to be
    /// re-shown into a hierarchy that is being torn down.
    private static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }

    /// Format token count into a human-readable string.
    private static func formatContextWindow(_ tokens: Int) -> String {
        if tokens >= 1_000_000 && tokens % 1_000_000 == 0 {
            return "\(tokens / 1_000_000)M tokens"
        } else if tokens >= 1_000_000 {
            let value = Double(tokens) / 1_000_000.0
            return String(format: "%.1fM tokens", value)
        } else if tokens >= 1_000 {
            return "\(tokens / 1_000)K tokens"
        }
        return "\(tokens) tokens"
    }

    /// Placeholder text for the Max Output Tokens field - shows the API-reported value if one exists so
    /// users know what they'd get by leaving the field empty.
    private var maxTokensPlaceholder: String {
        if let apiMax = entry.baseModel.maxOutputTokens {
            return "\(apiMax)"
        }
        return AppLocalized("Default")
    }

    /// True when the user has typed a value that exceeds the API-reported maximum.
    private var maxTokensExceedsApiLimit: Bool {
        guard !entry.isCustom,
              let apiMax = entry.baseModel.maxOutputTokens,
              let typed = Int(maxTokensText.trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        return typed > apiMax
    }

    @ViewBuilder
    private func maxTokensField() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(AppLocalized("Max Output Tokens"))
                Spacer()
                TextField(maxTokensPlaceholder, text: $maxTokensText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 120)
            }
            if maxTokensExceedsApiLimit, let apiMax = entry.baseModel.maxOutputTokens {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(systemName: "exclamationmark.triangle.fill")
                        .accessibilityHidden(true)
                    Text(String(
                        localized: "Above the provider's reported limit of \(apiMax) — the API may reject requests."
                    ))
                }
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.statusWarningText)
            }
        }
    }

    private func loadFromEntry() {
        displayName = entry.model.displayName
        modelId = entry.baseModel.id
        isHidden = entry.isHidden
        let effective = entry.model
        let base = entry.baseModel
        let modality = effective.modalityOverride
            ?? base.capabilities.supportedModalities
        imageInput = modality.contains(.imageInput)
        pdfInput = modality.contains(.pdfInput)
        audioInput = modality.contains(.audioInput)
        videoInput = modality.contains(.videoInput)
        imageOutput = modality.contains(.imageOutput)
        audioOutput = modality.contains(.audioOutput)
        if let ctx = effective.contextWindow {
            contextWindowText = "\(ctx)"
        }
        supportsThinking = effective.supportsReasoning ?? false
        if let mt = entry.overrides.maxOutputTokens {
            maxTokensText = "\(mt)"
        } else {
            maxTokensText = ""
        }
    }

    private func resetToDefault() {
        var cleared = entry
        cleared.overrides = ModelOverrides()
        store.updateEntry(cleared)

        let base = entry.baseModel
        displayName = base.displayName
        supportsThinking = base.supportsReasoning ?? false
        maxTokensText = ""
        if let ctx = base.contextWindow {
            contextWindowText = "\(ctx)"
        } else {
            contextWindowText = ""
        }
        let modality = base.modalityOverride
            ?? base.capabilities.supportedModalities
        imageInput = modality.contains(.imageInput)
        pdfInput = modality.contains(.pdfInput)
        audioInput = modality.contains(.audioInput)
        videoInput = modality.contains(.videoInput)
        imageOutput = modality.contains(.imageOutput)
        audioOutput = modality.contains(.audioOutput)
    }

    private func save() {
        let trimmedName = displayName.trimmingCharacters(in: .whitespaces).isEmpty
            ? "" : displayName
        let trimmedId = modelId.trimmingCharacters(in: .whitespaces)
        let trimmedMaxTokens = maxTokensText.trimmingCharacters(in: .whitespaces)
        let parsedMaxTokens: Int? = trimmedMaxTokens.isEmpty ? nil : Int(trimmedMaxTokens)

        var modality: ModelModality = [.textInput, .textOutput]
        if imageInput { modality.insert(.imageInput) }
        if pdfInput { modality.insert(.pdfInput) }
        if audioInput { modality.insert(.audioInput) }
        if videoInput { modality.insert(.videoInput) }
        if imageOutput { modality.insert(.imageOutput) }
        if audioOutput { modality.insert(.audioOutput) }

        let finalId = entry.isCustom && !trimmedId.isEmpty ? trimmedId : entry.baseModel.id
        let trimmedContextWindow = contextWindowText.trimmingCharacters(in: .whitespaces)
        let typedContextWindow: Int? = trimmedContextWindow.isEmpty ? nil : Int(trimmedContextWindow)

        let updatedBaseModel = LLMModel(
            id: finalId,
            displayName: entry.baseModel.displayName,
            provider: entry.baseModel.provider,
            modalityOverride: entry.baseModel.modalityOverride,
            contextWindow: entry.baseModel.contextWindow,
            maxOutputTokens: entry.baseModel.maxOutputTokens,
            supportsReasoning: entry.baseModel.supportsReasoning,
            interleavedReasoningField: entry.baseModel.interleavedReasoningField
        )

        var newOverrides = ModelOverrides()

        let effectiveTypedName = trimmedName.isEmpty ? updatedBaseModel.displayName : trimmedName
        if effectiveTypedName != updatedBaseModel.displayName {
            newOverrides.displayName = effectiveTypedName
        }

        newOverrides.maxOutputTokens = parsedMaxTokens

        let baselineModality = entry.model.modalityOverride
            ?? entry.baseModel.capabilities.supportedModalities
        if modality != baselineModality || entry.overrides.modalityOverride != nil {
            newOverrides.modalityOverride = modality
        }

        newOverrides.contextWindow = typedContextWindow

        let baselineThinking = entry.model.supportsReasoning ?? false
        if supportsThinking != baselineThinking || entry.overrides.supportsReasoning != nil {
            newOverrides.supportsReasoning = supportsThinking
        }

        let updatedEntry = ModelEntry(
            uuid: entry.uuid,
            providerInstanceId: entry.providerInstanceId,
            model: updatedBaseModel,
            overrides: newOverrides,
            isCustom: entry.isCustom,
            isHidden: isHidden,
            userModifiedAt: newOverrides.isEmpty && !isHidden ? nil : Date()
        )
        store.updateEntry(updatedEntry)
        dismiss()
    }
}

// MARK: - Share Sheet

struct ProviderShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}


// MARK: - [T-ios-model-refresh-visible] Refresh result line

/// The line under the Models header after a tap on Refresh: what was found, or why the list did not
/// change.
struct ModelRefreshSummary {
    let text: String
    /// True when the provider's own list was not used.
    let isProblem: Bool
    var systemImage: String { isProblem ? "exclamationmark.triangle" : "checkmark.circle" }

    init(_ outcome: ModelRefreshOutcome) {
        let why = outcome.vendorError ?? "-"
        switch outcome.source {
        case .vendor:
            var line = String(format: AppLocalized("Found %lld models (%lld new, %lld removed)"),
                              outcome.diff.total, outcome.diff.added, outcome.diff.removed)
            if outcome.diff.unlisted > 0 {
                let days = Int(ProviderConfigStore.modelAbsenceGracePeriod / 86_400)
                line += " " + String(format: AppLocalized("%lld no longer listed by the provider; kept for %lld days, then removed."),
                                     outcome.diff.unlisted, days)
            }
            text = line
            isProblem = false
        case .kept:
            text = String(format: AppLocalized("Couldn't refresh: %@. The current list was kept."), why)
            isProblem = true
        case .modelsDev:
            text = String(format: AppLocalized("The provider's list was unavailable (%@). Used the public model catalog instead: %lld models."),
                          why, outcome.diff.total)
            isProblem = true
        case .builtIn:
            text = String(format: AppLocalized("The provider's list was unavailable (%@). Used the built-in model list instead: %lld models."),
                          why, outcome.diff.total)
            isProblem = true
        }
    }
}

