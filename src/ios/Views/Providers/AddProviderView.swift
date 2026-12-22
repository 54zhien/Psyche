import SwiftUI
import UniformTypeIdentifiers

// MARK: - AI Data Sharing Consent

private let aiDataSharingConsentKey = "aiDataSharingConsentAccepted"

/// Full-screen consent view shown before the user can add their first AI provider.
struct AIDataSharingConsentView: View {
    var onAccept: () -> Void
    var onDecline: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PsycheSpacing.xl) {
                    VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                        HStack(spacing: PsycheSpacing.smPlus) {
                            PsycheSettingsIconBadge(systemImage: "hand.raised.fill", tint: .blue)
                            Text("AI Data Sharing Notice")
                                .font(PsycheTypography.headlineSmall)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        Text("Please review how your data is handled before adding an AI provider.")
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }

                    consentCard {
                        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                            Text("We Do Not Collect Your Data")
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Text("Psyche does not operate any server and does not collect, store, or process any of your personal data. All data stays on your device.")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Text("However, when you add a third-party AI provider and use it for conversations, the following data may be sent directly from your device to that provider's servers:")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)

                            VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
                                dataItem("Your chat messages and conversation history")
                                dataItem("Files, images, and documents you attach or share")
                                dataItem("System information you authorize (calendar, health, contacts, etc.) when using agent features")
                            }
                        }
                    }

                    consentCard {
                        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                            Text("Third-Party AI Providers")
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Text("Depending on which provider you configure, your data will be sent directly to one or more of the following third-party services:")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)

                            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                                providerRow("Anthropic", description: "Claude models (anthropic.com)", color: PsycheCategoryTint.purple.color)
                                providerRow("OpenAI", description: "GPT and o-series models (openai.com)", color: PsycheCategoryTint.green.color)
                                providerRow("Google", description: "Gemini models (google.com)", color: PsycheCategoryTint.blue.color)
                                providerRow("OpenRouter", description: "Multi-provider routing (openrouter.ai)", color: PsycheCategoryTint.blue.color)
                                providerRow("Custom Endpoints", description: "Self-hosted or third-party compatible APIs you configure", color: PsycheCategoryTint.neutral.color)
                            }

                            Text("Each provider has its own privacy policy and terms of service that govern how they handle your data.")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }

                    consentCard {
                        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                            Text("Your Control")
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)

                            VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
                                dataItem("API keys and tokens are stored only in the iOS Keychain on your device and are never sent to us")
                                dataItem("Data is sent only to the specific provider you choose for each conversation")
                                dataItem("You can remove any provider and its credentials at any time from Settings")
                                dataItem("No data is shared with Psyche or any other party beyond the provider you select")
                            }
                        }
                    }

                    Link("Read our full Privacy Policy", destination: URL(string: "https://54zhien.github.io/Psyche/privacy-policy.html")!)
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textLink)

                    Spacer(minLength: PsycheSpacing.s64)
                }
                .padding(PsycheSpacing.lg)
            }
            .background(PsycheColors.bgCanvas)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: PsycheSpacing.smPlus) {
                    Button {
                        UserDefaults.standard.set(true, forKey: aiDataSharingConsentKey)
                        onAccept()
                    } label: {
                        Text("I Understand & Agree")
                            .font(PsycheTypography.titleMedium)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())

                    Button("Cancel", role: .cancel) {
                        onDecline()
                    }
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                }
                .padding(PsycheSpacing.lg)
                .background {
                    if reduceTransparency {
                        PsycheColors.bgCanvas
                    } else {
                        Rectangle().fill(.bar)
                    }
                }
                .overlay(alignment: .top) {
                    PsycheColors.separator.frame(height: PsycheSpacing.px)
                }
            }
        }
    }

    private func consentCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        return content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PsycheSpacing.lg)
            .background(shape.fill(PsycheColors.bgCanvas))
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }

    private func dataItem(_ text: String) -> some View {
        HStack(alignment: .top, spacing: PsycheSpacing.sm) {
            Text("•")
                .foregroundStyle(PsycheColors.textTertiary)
            Text(text)
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textPrimary)
        }
    }

    private func providerRow(_ name: String, description: String, color: Color) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            Circle()
                .fill(color)
                .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text(description)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
    }
}

/// Flow to add a new provider instance: pick type → credential → enter key/OAuth → done.
struct AddProviderView: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedType: ProviderType?
    @State private var selectedCredential: ProviderCredential?
    @State private var apiKeyInput = ""
    @State private var showApiKeyPlaintext = false
    @State private var labelInput = ""
    /// True once the user has manually edited the label.
    @State private var labelEdited = false
    /// True for the duration of a programmatic `labelInput` seed, so the field's `onChange` can tell our
    /// own write from the user typing.
    @State private var isSeedingLabel = false
    /// True when the configure step was entered via a Voice Chat Provider template (credential picker was
    /// skipped).
    @State private var enteredViaVoiceTemplate = false
    /// Vendor name to show in the configure step's title, supplied by the step that opened it.
    @State private var configuringVendorName: String?
    @State private var customBaseURLInput = ""
    @State private var appendV1SuffixInput = true
    @State private var useResponsesAPI = false
    @State private var manualOAuthTokenInput = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var pendingInstanceId = UUID().uuidString
    @State private var pendingOAuthDone = false
    @State private var oauthMaskedToken: String?
    @State private var showKimiLogin = false
    /// Same device-code shape as Kimi's.
    @State private var showCopilotLogin = false
    @State private var oauthAuthTime: Date?
    @State private var showDataSharingConsent = false
    @State private var showImportFile = false
    @State private var importMessage: String?
    @State private var showImportResult = false
    @State private var importSucceeded = false
    @State private var showUnsavedExitDialog = false

    /// Whether the data-sharing consent has been accepted (persisted in UserDefaults).
    private var consentAccepted: Bool {
        UserDefaults.standard.bool(forKey: aiDataSharingConsentKey)
    }

    private enum Step: Int { case type = 0, credential = 1, configure = 2 }
    private var currentStep: Step {
        if selectedType == nil { return .type }
        if selectedCredential == nil { return .credential }
        return .configure
    }

    @ViewBuilder
    private var steppedContent: some View {
        Group {
            if selectedType == nil {
                typePickerSection
            } else if selectedCredential == nil {
                credentialPickerSection
            } else {
                configureSection
            }
        }
        .transition(
            reduceMotion
                ? .opacity
                : .asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                )
        )
        .id(currentStep)
    }

    private var hasUnsavedInput: Bool {
        if pendingOAuthDone { return true }
        if !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !manualOAuthTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if labelEdited && !labelInput.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if !customBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// Whether the current input is complete enough that "Save & Exit" can perform a real save (mirrors the
    /// enabled conditions of the visible save buttons for the three credential paths).
    private var emptyKeyAllowedForCurrentInput: Bool {
        guard selectedCredential == .apiKey,
              !customBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let type = selectedType else { return false }
        switch type {
        case .openAI, .openAIResponses, .anthropic:
            return true
        default:
            return false
        }
    }

    private var canSaveCurrentInput: Bool {
        if pendingOAuthDone { return true }
        if selectedCredential == .apiKey,
           !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || emptyKeyAllowedForCurrentInput { return true }
        if !manualOAuthTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    private func saveCurrentInputAndExit() {
        if pendingOAuthDone {
            saveOAuthInstance()
        } else if selectedCredential == .apiKey,
                  !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || emptyKeyAllowedForCurrentInput {
            saveApiKeyInstance()
        } else if !manualOAuthTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            saveManualOAuthInstance()
        }
    }

    /// Exit intent chokepoint: confirm when input would be lost, else leave.
    private func requestExit() {
        if hasUnsavedInput {
            showUnsavedExitDialog = true
        } else {
            cleanupAndDismiss()
        }
    }

    var body: some View {
        List {
            steppedContent
        }
        .psycheSettingsFlatListCanvas()
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: currentStep)
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if selectedType != nil {
                    Button("Back") { goBack() }
                } else {
                    Button("Cancel") { requestExit() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if selectedType != nil {
                    Button {
                        requestExit()
                    } label: {
                        PsycheIconView(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Cancel"))
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedInput)
        .confirmationDialog(
            AppLocalized("You have unsaved provider settings."),
            isPresented: $showUnsavedExitDialog,
            titleVisibility: .visible
        ) {
            if canSaveCurrentInput {
                Button(AppLocalized("Save & Exit")) {
                    saveCurrentInputAndExit()
                }
            }
            Button(AppLocalized("Discard Changes"), role: .destructive) {
                cleanupAndDismiss()
            }
            Button(AppLocalized("Keep Editing"), role: .cancel) {}
        }
        .sheet(isPresented: $showDataSharingConsent) {
            AIDataSharingConsentView(
                onAccept: {
                    showDataSharingConsent = false
                },
                onDecline: {
                    showDataSharingConsent = false
                    cleanupAndDismiss()
                }
            )
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showKimiLogin) {
            KimiDeviceLoginSheet(instanceId: pendingInstanceId) { success in
                if success {
                    oauthAuthTime = Date()
                    oauthMaskedToken = loadMaskedToken(type: .kimiCode)
                    pendingOAuthDone = true
                }
            }
        }
        .sheet(isPresented: $showCopilotLogin) {
            CopilotDeviceLoginSheet(instanceId: pendingInstanceId) { success in
                if success {
                    oauthAuthTime = Date()
                    oauthMaskedToken = loadMaskedToken(type: .githubCopilot)
                    pendingOAuthDone = true
                }
            }
        }
        .fileImporter(isPresented: $showImportFile, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
        .alert(AppLocalized("Import"), isPresented: $showImportResult) {
            Button("OK") {
                if importSucceeded { dismiss() }
            }
        } message: {
            if let msg = importMessage { Text(msg) }
        }
        .onAppear {
            if !consentAccepted && store.instances.isEmpty {
                showDataSharingConsent = true
            }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        importSucceeded = false
        switch result {
        case .success(let url):
            guard url.startAccessingSecurityScopedResource() else {
                importMessage = AppLocalized("Cannot access the selected file.")
                showImportResult = true
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            guard let data = try? Data(contentsOf: url),
                  let json = String(data: data, encoding: .utf8) else {
                importMessage = AppLocalized("Failed to read file.")
                showImportResult = true
                return
            }
            if let label = store.importInstanceJSON(json) {
                importMessage = AppLocalized("Imported provider \"\(label)\" successfully.")
                importSucceeded = true
            } else {
                importMessage = AppLocalized("Invalid provider configuration file.")
            }
            showImportResult = true
        case .failure:
            break
        }
    }

    private var navigationTitle: String {
        if selectedType != nil, selectedCredential != nil {
            return AppLocalized("Configure \(configuringDisplayName)")
        } else if selectedType != nil {
            return AppLocalized("Auth Method")
        }
        return AppLocalized("Add Provider")
    }

    /// Vendor name for the configure step's title, set by whichever step advanced into it.
    private var configuringDisplayName: String {
        if let explicit = configuringVendorName, !explicit.isEmpty {
            return explicit
        }
        return selectedType?.displayName ?? ""
    }

    // MARK: - Step 1: Pick Provider Type

    private var visibleProviderTypes: [ProviderType] {
        ProviderType.allCases.filter {
            return $0 != .openAIResponses && $0 != .antigravity
                && !$0.isUnsupported
        }
    }

    @ViewBuilder
    private var typePickerSection: some View {
        Section {
            ForEach(visibleProviderTypes, id: \.self) { type in
                let visual = PsycheProviderVisuals.icon(for: type)
                Button {
                    selectedType = type
                    if !labelEdited {
                        isSeedingLabel = true
                        labelInput = defaultLabel(for: type)
                    }
                } label: {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: visual.systemImage, tint: visual.tint)

                        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                            Text(providerPickerLabel(type))
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Text(type.pickerSubtitle)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }

                        Spacer(minLength: PsycheSpacing.sm)

                        PsycheIconView(systemName: "chevron.right")
                            .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                            .foregroundStyle(PsycheColors.iconDisclosure)
                            .accessibilityHidden(true)
                    }
                }
                .psycheSettingsFlatRow()
            }
        } header: {
            Text("Choose Provider")
                .psycheSectionHeaderText()
        } footer: {
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text("You can add multiple instances of the same provider (e.g. work and personal accounts).")
                Text("OpenAI and Anthropic also work with compatible third-party endpoints — set a custom API Base URL after choosing the matching protocol.")
            }
        }

        voiceProviderSection

        Section {
            Button {
                showImportFile = true
            } label: {
                HStack(spacing: PsycheSpacing.md) {
                    PsycheSettingsIconBadge(systemImage: "square.and.arrow.down", tint: .blue)

                    Text("Or Import Provider from File")
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)

                    Spacer(minLength: PsycheSpacing.sm)

                    PsycheIconView(systemName: "chevron.right")
                        .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                        .foregroundStyle(PsycheColors.iconDisclosure)
                        .accessibilityHidden(true)
                }
            }
            .psycheSettingsFlatRow()
        } footer: {
            Text("Import a provider configuration that was exported from another device.")
        }
    }

    /// Voice-specialised vendor templates.
    @ViewBuilder
    private var voiceProviderSection: some View {
        let templates = VoiceProviderTemplate.all
        let notes = templates.compactMap { $0.note }
        Section {
            ForEach(templates) { template in
                Button {
                    applyVoiceTemplate(template)
                } label: {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(
                            systemImage: template.symbol,
                            tint: PsycheProviderVisuals.tint(forVoiceTemplateId: template.id)
                        )

                        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                            Text(template.name)
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Text(template.capability)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }

                        Spacer(minLength: PsycheSpacing.sm)

                        PsycheIconView(systemName: "chevron.right")
                            .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                            .foregroundStyle(PsycheColors.iconDisclosure)
                            .accessibilityHidden(true)
                    }
                }
                .psycheSettingsFlatRow()
            }
        } header: {
            Text("Voice Chat Providers")
                .psycheSectionHeaderText()
        } footer: {
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text("Speech-to-text and text-to-speech vendors. The provider type and base URL are prefilled — just add your API key.")
                ForEach(notes, id: \.self) { note in
                    Text(note)
                }
            }
        }
    }

    /// Preseed the flow from a voice template: pick the underlying protocol, prefill the base URL / label,
    /// and advance straight to the configure step.
    private func applyVoiceTemplate(_ template: VoiceProviderTemplate) {
        selectedType = template.providerType
        customBaseURLInput = template.baseURL
        appendV1SuffixInput = template.appendV1
        if !labelEdited {
            labelInput = template.name
            labelEdited = true
        }
        selectedCredential = .apiKey
        enteredViaVoiceTemplate = true
        configuringVendorName = template.name
    }

    // MARK: - Step 2: Pick Credential Type

    private var credentialPickerSection: some View {
        Group {
            Section {
                if let type = selectedType {
                    let creds = availableCredentials(for: type)
                    ForEach(creds, id: \.self) { cred in
                        Button {
                            selectedCredential = cred
                        } label: {
                            HStack(spacing: PsycheSpacing.md) {
                                PsycheSettingsIconBadge(
                                    systemImage: cred == .apiKey ? "key" : "person.badge.shield.checkmark",
                                    tint: cred == .apiKey ? .blue : .purple
                                )

                                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                    Text(cred == .apiKey ? "API Key" : "OAuth")
                                        .font(PsycheTypography.titleMedium)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                    Text(credentialDescription(type: type, credential: cred))
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textSecondary)
                                }

                                Spacer(minLength: PsycheSpacing.sm)

                                PsycheIconView(systemName: "chevron.right")
                                    .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                                    .foregroundStyle(PsycheColors.iconDisclosure)
                                    .accessibilityHidden(true)
                            }
                        }
                        .psycheSettingsFlatRow()
                    }
                }
            } header: {
                Text("Authentication")
                    .psycheSectionHeaderText()
            }

        }
    }

    // MARK: - Step 3: Configure

    private var configureSection: some View {
        Group {
            Section {
                TextField("Provider label", text: $labelInput)
                    .keyboardType(.default)
                    .textContentType(.nickname)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
                    .onChange(of: labelInput) { _ in
                        if isSeedingLabel {
                            isSeedingLabel = false
                            return
                        }
                        labelEdited = true
                    }
                    .psycheSettingsFlatRow()
            } header: {
                Text("Label")
                    .psycheSectionHeaderText()
            }

            if selectedCredential == .apiKey {
                apiKeySection
            } else {
                oauthSection
            }

            if let error = errorMessage {
                Section {
                    Text(error)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .textSelection(.enabled)
                        .listRowBackground(PsycheColors.statusErrorBg)
                }
            }
        }
    }

    private var apiKeySection: some View {
        Group {
            Section {
                    HStack {
                        if showApiKeyPlaintext {
                            TextField(keyPlaceholder, text: $apiKeyInput)
                                .font(PsycheTypography.code)
                                .textContentType(.oneTimeCode)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField(keyPlaceholder, text: $apiKeyInput)
                                .textContentType(.oneTimeCode)
                        }
                        Button {
                            showApiKeyPlaintext.toggle()
                        } label: {
                            PsycheIconView(systemName: showApiKeyPlaintext ? "eye.slash" : "eye", size: 17)
                                .foregroundStyle(PsycheColors.iconSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showApiKeyPlaintext ? AppLocalized("Hide") : AppLocalized("Show"))
                    }
                    .psycheSettingsFlatRow()
                } header: {
                    Text("API Key")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Your key is stored securely in the iOS Keychain and never leaves the device.")
                }

            if selectedType != .antigravity {
                customBaseURLSection
            }

            if !enteredViaVoiceTemplate, selectedType == .openAI || selectedType == .openAIResponses {
                Section {
                    Picker("API Format", selection: $useResponsesAPI) {
                        Text("Chat Completions").tag(false)
                        Text("Responses API").tag(true)
                    }
                    .psycheSettingsFlatRow()
                } footer: {
                    Text(useResponsesAPI
                        ? "Uses /v1/responses endpoint format. Required for some Responses-API-only services."
                        : "Standard /v1/chat/completions format. Compatible with most OpenAI-compatible services.")
                }
            }

            Section {
                Button {
                    saveApiKeyInstance()
                } label: {
                    HStack {
                        Spacer()
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .tint(PsycheColors.interactivePrimaryLabel)
                        } else {
                            Text("Add Provider")
                                .font(PsycheTypography.titleMedium)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .disabled((apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !emptyKeyAllowedForCurrentInput) || isSaving)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: 0, bottom: PsycheSpacing.xs, trailing: 0))
            }
        }
    }

    @ViewBuilder
    private var oauthSection: some View {
        Section {
            if pendingOAuthDone {
                HStack(spacing: PsycheSpacing.sm) {
                    PsycheStatusPill(localized: AppLocalized("Authenticated"), tone: .success, dotColor: PsycheColors.connectionReady)
                    Spacer()
                }
                .psycheSettingsFlatRow()

                if let masked = oauthMaskedToken {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                        Text("Token")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text(masked)
                            .font(PsycheTypography.code)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .padding(.horizontal, PsycheSpacing.md)
                            .padding(.vertical, PsycheSpacing.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PsycheColors.bgCodeBlock, in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                                    .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                                    .allowsHitTesting(false)
                            }
                    }
                    .psycheSettingsFlatRow()
                }

                if let authTime = oauthAuthTime {
                    HStack {
                        Text("Authorized")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        Text(authTime, style: .date)
                            .font(PsycheTypography.bodySmall.monospacedDigit())
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text(authTime, style: .time)
                            .font(PsycheTypography.bodySmall.monospacedDigit())
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                }
            } else {
                Button {
                    if selectedType == .kimiCode {
                        showKimiLogin = true
                    } else if selectedType == .githubCopilot {
                        showCopilotLogin = true
                    } else {
                        Task { await startOAuth() }
                    }
                } label: {
                    HStack {
                        Spacer()
                        Text(oauthSignInLabel)
                            .font(PsycheTypography.titleMedium)
                        Spacer()
                    }
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: 0, bottom: PsycheSpacing.xs, trailing: 0))
            }
        } header: {
            Text("OAuth")
                .psycheSectionHeaderText()
        }

        if selectedType != .antigravity && selectedType != .githubCopilot && !pendingOAuthDone {
            Section {
                TextField(defaultBaseURL, text: $customBaseURLInput)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .psycheSettingsFlatRow()

                SecureField("Bearer Token", text: $manualOAuthTokenInput)
                    .font(PsycheTypography.code)
                    .textContentType(.oneTimeCode)
                    .psycheSettingsFlatRow()

                Button {
                    saveManualOAuthInstance()
                } label: {
                    HStack {
                        Spacer()
                        Text("Add Provider")
                            .font(PsycheTypography.titleMedium)
                        Spacer()
                    }
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .disabled(manualOAuthTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: PsycheSpacing.sm, leading: 0, bottom: PsycheSpacing.xs, trailing: 0))
            } header: {
                Text("Or Configure Manually")
                    .psycheSectionHeaderText()
            } footer: {
                Text("For third-party Coding Plans (e.g. MiniMax, Kimi) or compatible proxy endpoints, enter the API base URL and bearer token manually.")
            }
        }

        if pendingOAuthDone {
            Section {
                Button {
                    saveOAuthInstance()
                } label: {
                    HStack {
                        Spacer()
                        Text("Save Provider")
                            .font(PsycheTypography.titleMedium)
                        Spacer()
                    }
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: 0, bottom: PsycheSpacing.xs, trailing: 0))
            }
        }
    }

    // MARK: - Custom Base URL Section

    private var customBaseURLSection: some View {
        Section {
            TextField(defaultBaseURL, text: $customBaseURLInput)
                .font(PsycheTypography.code)
                .foregroundStyle(PsycheColors.textSecondary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .psycheSettingsFlatRow()

            if !enteredViaVoiceTemplate, selectedType != .gemini {
                Toggle("Auto Append \"/v1\"", isOn: $appendV1SuffixInput)
                    .psycheSettingsFlatRow()
            }
        } header: {
            Text("Custom API Base (Optional)")
                .psycheSectionHeaderText()
        } footer: {
            if enteredViaVoiceTemplate {
                Text("The voice service endpoint URL.")
            } else if selectedType == .gemini {
                Text("Leave empty to use the default Google endpoint. Enter the full base URL including version path.")
            } else {
                Text(appendV1SuffixInput
                     ? "Leave empty to use the default endpoint. \"/v1\" is appended automatically — enter the base host only."
                     : "The URL is used verbatim. Include the full path up to (but not including) the endpoint.")
            }
        }
    }

    private var defaultBaseURL: String {
        switch selectedType {
        case .anthropic: return "https://api.anthropic.com"
        case .openAI: return "https://api.openai.com"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .openAIResponses: return "https://api.openai.com"
        case .xAI: return "https://api.x.ai/v1"
        case .kimiCode: return "https://api.kimi.com/coding"
        case .githubCopilot: return CopilotConstants.apiBaseURL
        default: return "https://api.example.com"
        }
    }

    // MARK: - Actions

    private func saveApiKeyInstance() {
        guard let type = selectedType else { return }
        let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = labelInput.trimmingCharacters(in: .whitespaces)
        let trimmedBase = customBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty || emptyKeyAllowedForCurrentInput else { return }

        let effectiveType: ProviderType = (type == .openAI && useResponsesAPI) ? .openAIResponses : type

        isSaving = true
        let base = trimmedBase.isEmpty ? nil : trimmedBase
        let instance = ProviderInstance(
            label: trimmedLabel.isEmpty ? defaultLabel(for: effectiveType) : trimmedLabel,
            providerType: effectiveType,
            credentialType: .apiKey,
            customBaseURL: base,
            appendV1Suffix: appendV1SuffixInput
        )
        if !trimmedKey.isEmpty {
            ProviderKeychainHelper.saveAPIKey(trimmedKey, instanceId: instance.id)
        }
        store.addInstance(instance)
        isSaving = false
        dismiss()
    }

    private func saveOAuthInstance() {
        guard let type = selectedType else { return }
        let trimmedLabel = labelInput.trimmingCharacters(in: .whitespaces)

        let instance = ProviderInstance(
            id: pendingInstanceId,
            label: trimmedLabel.isEmpty ? defaultLabel(for: type) : trimmedLabel,
            providerType: type,
            credentialType: .oauth
        )
        store.addInstance(instance)
        dismiss()
    }

    private func saveManualOAuthInstance() {
        guard let type = selectedType else { return }
        let trimmedToken = manualOAuthTokenInput.components(separatedBy: .whitespacesAndNewlines).joined()
        let trimmedLabel = labelInput.trimmingCharacters(in: .whitespaces)
        let trimmedBase = customBaseURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return }

        let instance = ProviderInstance(
            id: pendingInstanceId,
            label: trimmedLabel.isEmpty ? defaultLabel(for: type) : trimmedLabel,
            providerType: type,
            credentialType: .oauth,
            customBaseURL: trimmedBase.isEmpty ? nil : trimmedBase,
            appendV1Suffix: appendV1SuffixInput
        )
        ProviderKeychainHelper.saveOAuthString(trimmedToken, instanceId: instance.id, account: "manual-oauth-token")
        store.addInstance(instance)
        dismiss()
    }

    @MainActor
    private func startOAuth() async {
        guard let type = selectedType else { return }
        errorMessage = nil
        do {
            switch type {
            case .anthropic: try await ClaudeOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .gemini: try await GeminiOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .openAI: try await CodexOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .antigravity: try await AntigravityOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .openRouter: try await OpenRouterOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .openAIResponses: break
            case .xAI: try await XAIOAuthManager.shared.login(instanceId: pendingInstanceId)
            case .kimiCode: break
            case .githubCopilot: break
            case .unsupported: break
            }
            oauthAuthTime = Date()
            oauthMaskedToken = loadMaskedToken(type: type)
            pendingOAuthDone = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Loads the access token from Keychain and masks the middle third.
    private func loadMaskedToken(type: ProviderType) -> String? {
        let token: String?
        switch type {
        case .anthropic:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: ClaudeTokenStorage.self)?.accessToken
        case .gemini:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: GeminiTokenStorage.self)?.accessToken
        case .openAI:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: CodexTokenStorage.self)?.accessToken
        case .antigravity:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: AntigravityTokenStorage.self)?.accessToken
        case .openRouter:
            token = ProviderKeychainHelper.loadAPIKey(instanceId: pendingInstanceId)
        case .openAIResponses:
            token = nil
        case .xAI:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: XAITokenStorage.self)?.accessToken
        case .kimiCode:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: KimiTokenStorage.self)?.accessToken
        case .githubCopilot:
            token = ProviderKeychainHelper.loadOAuthToken(instanceId: pendingInstanceId, as: CopilotTokenStorage.self)?.githubToken
        case .unsupported:
            token = nil
        }
        guard let t = token, !t.isEmpty else { return nil }
        return ClaudeOAuthManager.maskToken(t)
    }

    private func goBack() {
        if enteredViaVoiceTemplate {
            enteredViaVoiceTemplate = false
            configuringVendorName = nil
            selectedType = nil
            selectedCredential = nil
            apiKeyInput = ""
            customBaseURLInput = ""
            appendV1SuffixInput = true
            labelInput = ""
            labelEdited = false
            errorMessage = nil
            return
        }
        if selectedCredential != nil {
            if selectedCredential == .oauth && pendingOAuthDone {
                ProviderKeychainHelper.deleteOAuthToken(instanceId: pendingInstanceId)
                ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "oauth-email")
                ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "oauth-gcp-project")
                ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "manual-oauth-token")
                if selectedType == .openRouter {
                    ProviderKeychainHelper.deleteAPIKey(instanceId: pendingInstanceId)
                }
                pendingOAuthDone = false
                oauthMaskedToken = nil
                oauthAuthTime = nil
                pendingInstanceId = UUID().uuidString
            }
            selectedCredential = nil
            useResponsesAPI = false
            apiKeyInput = ""
            customBaseURLInput = ""
            manualOAuthTokenInput = ""
            errorMessage = nil
        } else {
            selectedType = nil
            selectedCredential = nil
        }
    }

    private func cleanupAndDismiss() {
        if pendingOAuthDone {
            ProviderKeychainHelper.deleteOAuthToken(instanceId: pendingInstanceId)
            ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "oauth-email")
            ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "oauth-gcp-project")
            if selectedType == .openRouter {
                ProviderKeychainHelper.deleteAPIKey(instanceId: pendingInstanceId)
            }
            ProviderKeychainHelper.deleteOAuthString(instanceId: pendingInstanceId, account: "manual-oauth-token")
        }
        dismiss()
    }

    // MARK: - Helpers

    private var oauthSignInLabel: String {
        guard let type = selectedType else { return AppLocalized("Sign In") }
        switch type {
        case .anthropic: return AppLocalized("Sign in with Claude")
        case .gemini: return AppLocalized("Sign in with Google")
        case .openAI: return AppLocalized("Sign in with OpenAI")
        case .antigravity: return AppLocalized("Sign in with Google")
        case .openRouter: return AppLocalized("Sign in with OpenRouter")
        case .openAIResponses: return AppLocalized("Sign In")
        case .xAI: return AppLocalized("Sign in with xAI")
        case .kimiCode: return AppLocalized("Sign in with Kimi Code")
        case .githubCopilot: return AppLocalized("Sign in with GitHub")
        case .unsupported: return AppLocalized("Sign In")
        }
    }

    private var keyPlaceholder: String {
        guard let type = selectedType else { return "API Key" }
        switch type {
        case .anthropic: return "sk-ant-..."
        case .gemini: return "Gemini API Key..."
        case .openAI: return "sk-..."
        case .antigravity: return "API Key..."
        case .openRouter: return "sk-or-..."
        case .openAIResponses: return "sk-..."
        case .xAI: return "xai-..."
        case .kimiCode: return "" // OAuth only
        case .githubCopilot: return "" // OAuth only
        case .unsupported: return ""
        }
    }

    private func providerPickerLabel(_ type: ProviderType) -> String {
        switch type {
        case .anthropic: return AppLocalized("Anthropic / Compatible API")
        case .openAI:    return AppLocalized("OpenAI / Compatible API")
        case .gemini:    return type.displayName
        case .antigravity: return type.displayName
        case .openRouter: return "OpenRouter"
        case .openAIResponses: return "Responses API"
        case .xAI: return "xAI (Grok)"
        case .kimiCode: return "Kimi Code"
        case .githubCopilot: return "GitHub Copilot"
        case .unsupported: return AppLocalized("Unsupported")
        }
    }

    private func defaultLabel(for type: ProviderType) -> String {
        let existingCount = store.instances.filter { $0.providerType == type }.count
        if existingCount == 0 {
            return type.displayName
        }
        return "\(type.displayName) \(existingCount + 1)"
    }

    private func availableCredentials(for type: ProviderType) -> [ProviderCredential] {
        switch type {
        case .antigravity:
            return [.oauth]
        case .githubCopilot:
            return [.oauth]
        case .openAIResponses, .gemini:
            return [.apiKey]
        default:
            return [.apiKey, .oauth]
        }
    }

    private func credentialDescription(type: ProviderType, credential: ProviderCredential) -> String {
        switch (type, credential) {
        case (.openAI, .apiKey):
            return AppLocalized("Supports OpenAI official API and third-party services like OpenRouter, MiniMax, etc.")
        case (.openAIResponses, .apiKey):
            return AppLocalized("Use an API key for a Responses API endpoint")
        case (_, .apiKey):
            return AppLocalized("Use an API key from your \(type.displayName) account")
        case (.anthropic, .oauth):
            return AppLocalized("Sign in with your Claude account")
        case (.gemini, .oauth):
            return AppLocalized("Sign in with Google for Cloud Code Assist")
        case (.openAI, .oauth):
            return AppLocalized("Sign in with OpenAI Codex")
        case (.antigravity, .oauth):
            return AppLocalized("Sign in with Google for Antigravity Cloud Code")
        case (.openRouter, .oauth):
            return AppLocalized("Sign in with your OpenRouter account")
        case (.openAIResponses, .oauth):
            return ""
        case (.xAI, .oauth):
            return AppLocalized("Sign in with your SuperGrok / X Premium+ subscription. xAI may restrict API access on some plans — if you hit HTTP 403, switch to an API key.")
        case (.kimiCode, .oauth):
            return AppLocalized("Sign in with your Kimi Code / Coding Plan subscription.")
        case (.kimiCode, .apiKey):
            return AppLocalized("Use a Kimi Coding API key.")
        case (.githubCopilot, _):
            return AppLocalized("Unofficial integration. Using it may get your GitHub Copilot account restricted — use at your own risk.")
        case (.unsupported, _):
            return AppLocalized("This provider isn't supported in this app version.")
        }
    }
}

