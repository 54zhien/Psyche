//
//  ProviderInstanceDetailSheets.swift
//  PsycheApp (split from ProviderInstanceDetailView.swift)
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
                        .settingsNovaListCardRow()

                    TextField("Display name (optional)", text: $displayName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .settingsNovaListCardRow()
                } header: {
                    Text("Model")
                        .psycheSectionHeaderText()
                } footer: {
                    if let duplicateError {
                        Text(duplicateError)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .settingsSectionFooter()
                    }
                }
                .listSectionSeparator(.hidden)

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
                    .settingsNovaListCardRow()
                    Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                        .settingsNovaListCardRow()
                } header: {
                    Text(AppLocalized("Capabilities"))
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .settingsNovaListCardRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .settingsNovaListCardRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .settingsNovaListCardRow()
                    Toggle("Video input", isOn: $videoInput)
                        .settingsNovaListCardRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .settingsNovaListCardRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .settingsNovaListCardRow()
                } header: {
                    Text("Output Modality")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)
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
        pdfInput = false  // Default off for custom models — most don't support PDF
        audioInput = defaultModality.contains(.audioInput)
        videoInput = defaultModality.contains(.videoInput)
        imageOutput = defaultModality.contains(.imageOutput)
        audioOutput = defaultModality.contains(.audioOutput)
    }

    private func addModel() {
        guard let instance else { return }
        let trimmedId = modelId.trimmingCharacters(in: .whitespaces)
        guard !trimmedId.isEmpty else { return }
        // [T-custom-model-name-trailing-space] The DISPLAY NAME keeps the user's
        // spacing verbatim; only a whitespace-ONLY entry collapses to empty (which
        // then falls back to the id downstream, as before).
        //
        // The model ID above is still trimmed, deliberately: it goes on the wire as
        // the `model` field, where a stray space is a request failure rather than a
        // styling choice. The display name is pure presentation, so trimming it was
        // overreach — a user naming a model "GPT-5 " (padding it to align with a
        // neighbour, or to mark a variant) had the space silently eaten on save and
        // could never reproduce what they typed.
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

        // Store the INSTANCE's label, not the protocol type's name: a provider
        // the user labelled "Zhipu AI" but configured over the OpenAI-compatible
        // protocol would otherwise record (and, before the detail row started
        // resolving this live, display) "OpenAI".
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

    /// Human-readable owner of this model, resolved from the entry's OWNING
    /// INSTANCE rather than from `entry.model.provider`.
    ///
    /// `LLMModel.provider` is a free-form denormalized string with no single
    /// writer, so what it holds depends on which code path created the model:
    ///   - built-in catalogues write a vendor name ("OpenAI", "Anthropic");
    ///   - the in-app "Add Custom Model" form writes the PROTOCOL type's
    ///     display name, so a provider the user labelled "Zhipu AI" showed
    ///     "OpenAI" — right shape, wrong provider;
    ///   - `models.add` (config / RPC surface) writes the instance UUID, which
    ///     is what surfaced as the reported "A6FC13AE-…" in this row.
    /// Reading it back for display therefore renders whatever that writer
    /// happened to store.
    ///
    /// `entry.providerInstanceId` is the authoritative link (it is half of
    /// `compositeKey`, the cross-device identity), so resolve the live
    /// instance and use its user-facing label. Falls back to the stored
    /// string only when the instance is genuinely gone — better a stale
    /// vendor name than a blank row.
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
    /// [T-ios-model-quick-test] Presents the modality-matched Quick Test sheet.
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
                            // axis: .vertical lets long IDs wrap so the cursor
                            // stays visible while editing. Single-line +
                            // trailing alignment lost the cursor past the row
                            // edge with no horizontal autoscroll.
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
                    .settingsNovaListCardRow()

                    HStack {
                        Text("Display Name")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        TextField("Display name", text: $displayName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .settingsNovaListCardRow()

                    HStack {
                        Text("Provider")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        Text(providerDisplayName)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .settingsNovaListCardRow()

                    if entry.isCustom {
                        HStack {
                            Text("Type")
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                            PsycheStatusPill("Custom", tone: .warning)
                        }
                        .settingsNovaListCardRow()
                    }
                } header: {
                    Text("Identity")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)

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
                        .settingsNovaListCardRow()
                        maxTokensField()
                            .settingsNovaListCardRow()
                        Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                            .settingsNovaListCardRow()
                    } header: {
                        Text(AppLocalized("Capabilities"))
                            .psycheSectionHeaderText()
                    }
                    .listSectionSeparator(.hidden)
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
                        .settingsNovaListCardRow()

                        maxTokensField()
                            .settingsNovaListCardRow()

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
                        .settingsNovaListCardRow()
                    } header: {
                        Text(AppLocalized("Capabilities"))
                            .psycheSectionHeaderText()
                    }
                    .listSectionSeparator(.hidden)
                }

                Section {
                    Toggle("Hidden", isOn: $isHidden)
                        .settingsNovaListCardRow()
                }
                .listSectionSeparator(.hidden)

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .settingsNovaListCardRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .settingsNovaListCardRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .settingsNovaListCardRow()
                    Toggle("Video input", isOn: $videoInput)
                        .settingsNovaListCardRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .settingsNovaListCardRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .settingsNovaListCardRow()
                } header: {
                    Text("Output Modality")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)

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
                        .settingsNovaListCardRow()
                    }
                    .listSectionSeparator(.hidden)
                }

                // [T-ios-model-quick-test] Quick Test button at the bottom —
                // standard tinted Section-row style (matches Add Custom Model /
                // Delete Provider), fires a modality-matched smoke test.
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
                    .settingsNovaListCardRow()
                }
                .listSectionSeparator(.hidden)
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Model Details")
            .navigationBarTitleDisplayMode(.inline)
            // [T-ipad-sheet-keyboard-crash] `.immediately`, NOT `.interactively`.
            // Field crash, iPadOS 27.0 (iPad13,4, 1.15 build 5): editing Context
            // Window, then dragging this sheet down, aborted in UIKit with an
            // NSGenericException from +[NSLayoutConstraint _addOrRemoveConstraints:
            // activate:] under -[UIInputWindowControllerHostingItem
            // updateViewConstraints], reached from -[UIKeyboardImpl
            // presentationControllerShouldDismiss:] → showKeyboardWithoutSuppression
            // Policy → -[UIKeyboard setMinimized:] → maximize. No app frames.
            //
            // Interactive keyboard dismissal is what MINIMIZES the keyboard: in a
            // sheet, the same pull that drags the keyboard down at the top of the
            // form also drives the sheet's own drag-to-dismiss. The sheet's
            // shouldDismiss hook then re-shows (maximizes) the keyboard while the
            // sheet's hierarchy is mid-transition, and re-installing the input
            // views activates constraints across hierarchies. `.immediately`
            // hides the keyboard outright on the first scroll, so it is never
            // left minimized for that path to resurrect.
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
                // [T-quicktest-stale-session] Fresh identity per model — this
                // detail view's entry is fixed, but keep the same pattern as
                // the list-driven sites so a reused sheet identity can never
                // pin a stale TestSession.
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

    /// [T-ipad-sheet-keyboard-crash] Put the keyboard away BEFORE the sheet
    /// starts dismissing, so no keyboard state is left to be re-shown into a
    /// hierarchy that is being torn down.
    private static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }

    /// Format token count into a human-readable string (e.g. "200K tokens", "1M tokens").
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

    /// Placeholder text for the Max Output Tokens field — shows the API-reported value
    /// if one exists so users know what they'd get by leaving the field empty.
    private var maxTokensPlaceholder: String {
        if let apiMax = entry.baseModel.maxOutputTokens {
            return "\(apiMax)"
        }
        return AppLocalized("Default")
    }

    /// True when the user has typed a value that exceeds the API-reported maximum.
    /// UI-only check: the data layer accepts any value. Only meaningful for non-custom
    /// entries where `baseModel.maxOutputTokens` reflects real API truth.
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
        // Show the effective (user-visible) name — this is `baseModel.displayName` overlaid
        // with any existing displayName override.
        displayName = entry.model.displayName
        modelId = entry.baseModel.id
        isHidden = entry.isHidden
        // Use `entry.model` (overrides overlaid on baseModel) so the sheet shows the user's
        // last-saved values for every editable field — modality, contextWindow, supportsReasoning.
        // Reading straight from baseModel hid prior overrides and made the sheet appear to
        // "revert" right after save.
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
        // Max tokens text is populated only from the user override — leaving empty
        // means "follow the API/provider default" (shown as placeholder).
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
        // [T-custom-model-name-trailing-space] Keep the user's spacing verbatim in
        // the display NAME (see addModel for the full reasoning). Only a
        // whitespace-only entry counts as empty, which still falls back to the base
        // model's name at `effectiveTypedName` below. The model ID stays trimmed —
        // it is wire data, not presentation.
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

        // Every user-edited field flows through `overrides`. baseModel is left as API truth
        // (or, for custom entries, as the user-authored skeleton) and is never updated here.
        // Reason: replaceEntries() runs `withInferredModality()` → models.dev `applyDevData`
        // on EVERY refresh, including the custom-entry path, and that pass overwrites
        // baseModel's contextWindow / maxOutputTokens / supportsReasoning / modality from
        // models.dev whenever the model ID is recognized. Anything written into baseModel
        // by save() therefore survived only until the next refresh hit a known ID. Routing
        // through `overrides` (which replaceEntries preserves verbatim) is the only durable
        // place to put user intent.
        let finalId = entry.isCustom && !trimmedId.isEmpty ? trimmedId : entry.baseModel.id
        let trimmedContextWindow = contextWindowText.trimmingCharacters(in: .whitespaces)
        let typedContextWindow: Int? = trimmedContextWindow.isEmpty ? nil : Int(trimmedContextWindow)

        guard let current = store.entry(for: entry.uuid), current.uuid == entry.uuid else { return }
        var updatedBaseModel = current.baseModel
        if finalId != entry.baseModel.id {
            let base = current.baseModel
            updatedBaseModel = LLMModel(
                id: finalId, displayName: base.displayName, provider: base.provider,
                modalityOverride: base.modalityOverride, contextWindow: base.contextWindow,
                maxOutputTokens: base.maxOutputTokens, supportsReasoning: base.supportsReasoning,
                interleavedReasoningField: base.interleavedReasoningField,
                reasoningEffortValues: base.reasoningEffortValues, declaresNoEffortTiers: base.declaresNoEffortTiers
            )
            updatedBaseModel.effortDeclarationIsAuthoritative = base.effortDeclarationIsAuthoritative
            updatedBaseModel.reasoningReportedByEndpoint = base.reasoningReportedByEndpoint
            updatedBaseModel.limitsReportedByEndpoint = base.limitsReportedByEndpoint
            updatedBaseModel.voiceRole = base.voiceRole
        }

        // Build overrides.
        //
        // [T-model-override-silent-drop] Record a field when the USER FILLED IT IN,
        // not when it happens to differ from today's API value.
        //
        // The old rule compared the typed value against `entry.baseModel`, while the
        // sheet LOADS from `entry.model` (= overrides overlaid on baseModel). That
        // asymmetry silently discards intent: a user who types a number equal to the
        // current auto-detected value writes no override at all, so the next refresh
        // that moves the vendor value simply shows the new one through. Reproduced on
        // device: typing 1000000 into a field whose auto value was already 1000000 and
        // pressing Save left `overrides.contextWindow` null.
        //
        // "Equal to the current auto value" and "has no opinion" are not the same
        // thing. The UI already states the real rule — "leave empty to use the
        // auto-detected value" — so EMPTY is the way back to auto, and a filled field
        // is a choice that must persist. baseModel stays API truth either way (see the
        // comment above): overrides is the only place a refresh preserves verbatim.
        // Preserve settings this sheet does not edit (including request
        // headers, body, sampling and the thinking ceiling). Read the latest
        // entry so an explicit Reset, or a concurrent refresh, is respected.
        var newOverrides = current.overrides

        let effectiveTypedName = trimmedName.isEmpty ? updatedBaseModel.displayName : trimmedName
        newOverrides.displayName = effectiveTypedName != updatedBaseModel.displayName ? effectiveTypedName : nil

        newOverrides.maxOutputTokens = parsedMaxTokens

        // All three fields below are loaded from `effective` (see loadFromEntry) and so
        // must be recorded against what the sheet SHOWED, never against baseModel.
        //
        // Toggles have no empty state, so "the user filled it in" is not expressible for
        // them; what IS expressible is "this still differs from the API's own value".
        // Compare against the value the sheet displayed — i.e. keep an existing override
        // alive when the vendor later catches up to it, instead of silently dropping it.
        // Worked example of the old behaviour: base=false + override=true, a refresh sets
        // base=true, the user re-saves unchanged, `true == true` clears the override, and
        // a later vendor flip back to false loses the user's choice entirely.
        let baselineModality = entry.model.modalityOverride
            ?? entry.baseModel.capabilities.supportedModalities
        if modality != baselineModality || entry.overrides.modalityOverride != nil {
            newOverrides.modalityOverride = modality
        }

        // Filled → record it, even when equal to the current auto value. Empty → nil,
        // which is the documented way back to auto-detection.
        if typedContextWindow != entry.model.contextWindow || current.overrides.contextWindow != nil {
            newOverrides.contextWindow = typedContextWindow
        }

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

final class ProviderShareItem: Identifiable {
    let url: URL

    init(json: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Psyche-provider-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct ProviderShareSheet: UIViewControllerRepresentable {
    let item: ProviderShareItem
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}


// MARK: - [T-ios-model-refresh-visible] Refresh result line

/// The line under the Models header after a tap on Refresh: what was found,
/// or why the list did not change. Same three cases as Android's Refresh row.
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
            // A model the provider stopped listing is not deleted at once (its
            // overrides would go with it); say so, or it looks like the
            // refresh ignored the provider.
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

