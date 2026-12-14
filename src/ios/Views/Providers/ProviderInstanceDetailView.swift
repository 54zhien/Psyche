import SwiftUI

/// Detail view for a single ProviderInstance.
/// Allows editing label, managing credential, viewing/hiding models, and deleting.
struct ProviderInstanceDetailView: View {
    @ScaledMetric(relativeTo: .caption2) private var modalityIconSize: CGFloat = 12

    let instanceId: String
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editingLabel = ""
    @State private var showKimiLogin = false
    /// [T-copilot-provider] Same device-code shape as Kimi's.
    @State private var showCopilotLogin = false
    @State private var keyInputText = ""
    @State private var isFetchingModels = false
    /// [T-thinking-rules-ui-fix] Owned HERE, not inside ThinkingRulesSection: a .sheet on a
    /// Section inside a Form has no stable host and dismissed the whole settings stack.
    @State private var thinkingEditorRequest: ThinkingRuleEditorRequest?
    /// [T-quota-console-links] The vendor usage page opened from the quota section.
    @State private var quotaConsoleURL: URL?
    @State private var fetchError: String?
    /// [T-ios-model-refresh-visible] What the last tap on Refresh did.
    @State private var refreshOutcome: ModelRefreshOutcome?
    @State private var showDeleteConfirm = false
    @State private var showExportShare = false
    @State private var showAddCustomModel = false
    @State private var oauthRefreshTrigger = false
    @State private var editingCustomBaseURL = ""
    @State private var editingCustomUserAgent = ""
    // [T-sse-idle-timeout] Response idle timeout row (OpenAI-compatible only).
    @State private var responseIdleSeconds = ResponseIdleTimeoutSetting.defaultSeconds
    @State private var responseIdleIsCustom = false
    @State private var responseIdleCustomText = ""
    @State private var showManualTokenInput = false
    @State private var manualTokenInputText = ""
    @State private var editingModelEntry: ModelEntry?
    @State private var pendingDeleteModelEntry: ModelEntry?
    @State private var showKeyRevealed = false

    private var instance: ProviderInstance? {
        store.instance(for: instanceId)
    }

    var body: some View {
        Group {
            if let instance = instance {
                instanceContent(instance)
            } else {
                Text("Instance not found")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(instance?.label ?? "Provider")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showExportShare = true
                } label: {
                    PsycheIconView(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $quotaConsoleURL) { url in
            PsycheLinkPreviewView(url: url, browserPool: nil)
        }
        .sheet(item: $thinkingEditorRequest) { req in
            ThinkingRuleEditorView(
                instanceId: instanceId,
                existing: req.rule,
                createsNew: req.isNew,
                onSave: { rule in
                    Task {
                        let existing = await ProviderConfigStore.shared.thinkingRules(for: instanceId)
                        let order = existing.firstIndex(where: { $0.id == rule.id }) ?? existing.count
                        await ProviderConfigStore.shared.saveThinkingRule(rule, instanceId: instanceId, sortOrder: order)
                    }
                }
            )
        }
        .sheet(isPresented: $showAddCustomModel) {
            if let instance = instance {
                AddCustomModelSheet(instanceId: instance.id)
            }
        }
        .sheet(item: $editingModelEntry) { entry in
            ModelEntryDetailSheet(entry: entry)
        }
        .sheet(isPresented: $showCopilotLogin) {
            if let instance = instance {
                // [T-copilot-provider] Device-code sheet, same post-sign-in
                // model reconcile as Kimi — the catalog is empty until the
                // server has been asked, so this refresh is what populates it.
                CopilotDeviceLoginSheet(instanceId: instance.id) { success in
                    oauthRefreshTrigger.toggle()
                    if success, instance.providerType.oauthSupportsModelDiscovery {
                        Task { await store.refreshModels(for: instance) }
                    }
                }
            }
        }
        .sheet(isPresented: $showKimiLogin) {
            if let instance = instance {
                KimiDeviceLoginSheet(instanceId: instance.id) { success in
                    oauthRefreshTrigger.toggle()
                    // [T-provider-oauth-model-discovery] Kimi Code signs in
                    // through a device-code sheet rather than `oauthLogin`, so
                    // it needs the same post-sign-in reconcile — otherwise this
                    // one provider keeps the stale-catalog behaviour GH#265 is
                    // about. Gated on `success`: a cancelled or timed-out
                    // device flow leaves no usable token to fetch with.
                    if success, instance.providerType.oauthSupportsModelDiscovery {
                        Task { await store.refreshModels(for: instance) }
                    }
                }
            }
        }
        .sheet(isPresented: $showManualTokenInput) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("Bearer token", text: $manualTokenInputText)
                            .font(PsycheTypography.code)
                            // [T-provider-label-keyboard issue #364] Opt this
                            // field OUT of AutoFill's password association, the
                            // same declaration AddProviderView has carried since
                            // 3825397ca. An undeclared SecureField is
                            // `secure=YES, textContentType=nil` — a password field
                            // with no marker — which leaves the strong-password /
                            // keychain heuristic free to run and to claim the
                            // nearest preceding text field as its username.
                            // `.oneTimeCode` is the reliable "credential, but not
                            // a saveable account password" marker: it suppresses
                            // the strong-password flow while SecureField keeps
                            // masking.
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .psycheGroupedRow()
                    } footer: {
                        Text("Paste the bearer token. Whitespace and newlines will be stripped automatically.")
                    }
                }
                .psycheGroupedFormCanvas()
                .navigationTitle("Manual Bearer Token")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            showManualTokenInput = false
                            manualTokenInputText = ""
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let cleaned = manualTokenInputText.components(separatedBy: .whitespacesAndNewlines).joined()
                            ProviderKeychainHelper.saveOAuthString(cleaned, instanceId: instanceId, account: "manual-oauth-token")
                            manualTokenInputText = ""
                            showManualTokenInput = false
                            oauthRefreshTrigger.toggle()
                        }
                        .disabled(manualTokenInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .alert("Delete Provider", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                store.removeInstance(instanceId)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove the provider and all its model entries. API keys will be deleted from the Keychain.")
        }
        .alert(
            AppLocalized("Delete Model"),
            isPresented: Binding(
                get: { pendingDeleteModelEntry != nil },
                set: { if !$0 { pendingDeleteModelEntry = nil } }
            ),
            presenting: pendingDeleteModelEntry
        ) { entry in
            Button("Delete", role: .destructive) {
                store.removeEntry(entry.id)
                pendingDeleteModelEntry = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteModelEntry = nil
            }
        } message: { entry in
            Text("Are you sure you want to delete \"\(entry.model.displayName)\"? This action cannot be undone.")
        }
    }

    @ViewBuilder
    private func instanceContent(_ instance: ProviderInstance) -> some View {
        List {
            // MARK: Label
            Section {
                TextField("Label", text: $editingLabel)
                    // [T-provider-label-keyboard] Same reason as the Add flow: this
                    // screen also hosts `.numberPad` fields (Context Window, Max
                    // Output Tokens), and an undeclared keyboardType can inherit
                    // the numeric type from whichever field was focused last.
                    .keyboardType(.default)
                    // [T-provider-label-keyboard issue #364] `.nickname`, not
                    // `.none`. `.textContentType(.none)` compiles to nil — byte
                    // identical to declaring nothing — so it only withholds an
                    // explicit type and leaves the heuristic free to guess. A
                    // POSITIVE non-credential marker tells AutoFill what the field
                    // actually is. Never `.username`: that is precisely the pairing
                    // AutoFill looks for beside a password field.
                    //
                    // This is the belt to the credential field's braces, not a
                    // replacement for it — the earlier attempt proved the
                    // Label-side declaration alone does not break the pairing.
                    .textContentType(.nickname)
                    .textInputAutocapitalization(.words)
                    .onAppear { editingLabel = instance.label }
                    .onSubmit { saveLabel(instance) }
                    .onChange(of: editingLabel) { _ in saveLabel(instance) }
                    .psycheGroupedRow()
            } header: {
                Text("Label")
                    .psycheSectionHeaderText()
            }

            // MARK: Credential
            Section {
                credentialSection(instance)
                    .psycheGroupedRow()
            } header: {
                Text("Credential")
                    .psycheSectionHeaderText()
            } footer: {
                Text(instance.credentialType == .apiKey
                     ? "API key is stored securely in the iOS Keychain."
                     : "OAuth tokens are stored per-instance in the iOS Keychain.")
            }

            // MARK: Custom Base URL
            customBaseURLSection(instance)

            // [T-mimo-shadow-voice] These LLM-config fields are gated by their own
            // providerType/capability checks (supportsCustomUserAgent, API-format
            // = OpenAI, supportsAzureMode, supportsImageEndpointSetting), so they
            // already show only where relevant. The old `!isVoiceOnlyProvider`
            // wrapper is removed: an instance is no longer classified voice-only,
            // and a mixed vendor (MiMo) is a normal OpenAI-compat provider that
            // should expose these settings.

            // MARK: Custom User-Agent (custom-base OpenAI/Anthropic-compat only)
            if instance.supportsCustomUserAgent {
                customUserAgentSection(instance)
            }

            // MARK: Response idle timeout (OpenAI-compatible Chat Completions only)
            // [T-sse-idle-timeout] Not for Codex sign-in (Responses API), nor
            // for any other provider type: their streams keep the 120 s default.
            if instance.providerType == .openAI
                && !(instance.credentialType == .oauth && instance.effectiveCustomBaseURL == nil) {
                responseIdleTimeoutSection(instance)
            }

            // MARK: API Format (OpenAI only)
            if (instance.providerType == .openAI || instance.providerType == .openAIResponses)
                && instance.credentialType == .apiKey {
                Section {
                    Picker("API Format", selection: Binding(
                        get: { instance.providerType == .openAIResponses },
                        set: { useResponses in
                            // Swap between .openAI and .openAIResponses
                            // This requires recreating the instance since providerType is let.
                            // Carry ALL other fields forward — otherwise switching the
                            // format would silently reset imageEndpointMode / customUserAgent
                            // / azureMode to their defaults. [T-ios-azure-openai]
                            let newInstance = ProviderInstance(
                                id: instance.id,
                                label: instance.label,
                                providerType: useResponses ? .openAIResponses : .openAI,
                                credentialType: instance.credentialType,
                                isEnabled: instance.isEnabled,
                                createdAt: instance.createdAt,
                                customBaseURL: instance.customBaseURL,
                                appendV1Suffix: instance.appendV1Suffix,
                                imageEndpointMode: instance.imageEndpointMode,
                                imageEndpointResolved: instance.imageEndpointResolved,
                                customUserAgent: instance.customUserAgent,
                                azureMode: instance.azureMode
                            )
                            store.updateInstance(newInstance)
                        }
                    )) {
                        Text("Chat Completions").tag(false)
                        Text("Responses API").tag(true)
                    }
                    .psycheGroupedRow()
                } footer: {
                    Text(instance.providerType == .openAIResponses
                        ? "Uses /v1/responses endpoint format."
                        : "Standard /v1/chat/completions format.")
                }
            }

            // MARK: Azure OpenAI [T-ios-azure-openai]
            if instance.supportsAzureMode {
                azureModeSection(instance)
            }

            // MARK: Image Generation Endpoint (OpenAI-compatible providers)
            // Lets the user override the auto-probe choice between
            // /v1/images/generations and /v1/chat/completions for image output.
            if instance.supportsImageEndpointSetting {
                imageEndpointSection(instance)
            }

            // MARK: Manual OAuth Token (for OAuth instances with manual token)
            //
            // [T-copilot-oauth-only] Copilot is excluded for the same reason
            // Antigravity is: `makeCopilotProvider` wires `oauthTokenProvider`
            // to the session-token minter unconditionally and never reads the
            // `manual-oauth-token` account this section writes. A token pasted
            // here was stored, shown as "Configured", and then ignored on every
            // request. The Add Provider screen already excludes it; this is the
            // second entry point, which that fix missed.
            if instance.credentialType == .oauth
                && instance.providerType != .antigravity
                && instance.providerType != .githubCopilot {
                manualOAuthTokenSection(instance)
            }

            // MARK: Status
            Section {
                Toggle("Enabled", isOn: Binding(
                    get: { instance.isEnabled },
                    set: { newValue in
                        let hasApiKey = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id) != nil
                        let hasOAuth = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil
                            || (instance.providerType == .anthropic && ClaudeOAuthManager.shared.isAuthenticated(instanceId: instance.id))
                        AppLogger(category: "Provider").info("toggleEnabled instanceId=\(instance.id.prefix(8)) type=\(instance.providerType.rawValue) old=\(instance.isEnabled) new=\(newValue) hasApiKey=\(hasApiKey) hasOAuth=\(hasOAuth)")
                        var updated = instance
                        updated.isEnabled = newValue
                        store.updateInstance(updated)
                    }
                ))
                .psycheGroupedRow()
            } header: {
                Text("Status")
                    .psycheSectionHeaderText()
            }

            // MARK: Quota
            // [T-provider-quota] The account's upstream balance / quota, between
            // Status and Thinking Rules (design §9.2). Hidden for a disabled
            // instance or one without a credential.
            ProviderQuotaSection(instance: instance, consoleURL: $quotaConsoleURL)

            // MARK: Thinking Rules (Phase 2 §3)
            // Placed directly above Models because a rule's scope is written against
            // model ids — having the model list in view while authoring a pattern is
            // what makes the pattern easy to get right.
            ThinkingRulesSection(
                instanceId: instance.id,
                sampleModelId: store.entries(for: instance.id).first?.baseModel.id,
                editorRequest: $thinkingEditorRequest
            )

            // MARK: Models
            Section {
                modelListSection(instance)
            } header: {
                HStack {
                    Text("Models")
                        .psycheSectionHeaderText()
                    Spacer()
                    // [T-mimo-shadow-voice] Refresh always available now — the
                    // fetch never wipes voice seed entries (replaceEntries
                    // preserves them), so even a vendor whose /v1/models omits its
                    // voice models can safely refresh to pull its text models.
                    do {
                        Button {
                            refreshModels(instance)
                        } label: {
                            if isFetchingModels {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                HStack(spacing: PsycheSpacing.xs) {
                                    PsycheIconView(systemName: "arrow.clockwise")
                                    Text("Refresh")
                                }
                                .font(PsycheTypography.labelMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                                .padding(.horizontal, PsycheSpacing.smPlus)
                                .padding(.vertical, PsycheSpacing.xs)
                                .background(PsycheColors.bgSecondary, in: Capsule())
                                .overlay {
                                    Capsule()
                                        .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .disabled(isFetchingModels)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    // [T-ios-model-refresh-visible] The result of the last
                    // Refresh: what was found, or why the list did not change.
                    if let outcome = refreshOutcome {
                        let summary = ModelRefreshSummary(outcome)
                        PsycheLabel(summary.text, systemName: summary.systemImage, iconSize: 14)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(summary.isProblem ? PsycheColors.statusWarningText : PsycheColors.connectionReady)
                            .textSelection(.enabled)
                        if outcome.source == .kept {
                            Text(AppLocalized("You may need to add the model ID manually."))
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }
                    // Error (red)
                    if let error = fetchError {
                        let lines = error.components(separatedBy: .newlines)
                        let truncated = lines.prefix(4).joined(separator: "\n")
                            + (lines.count > 4 ? "\n…" : "")
                        Text(truncated)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .textSelection(.enabled)
                        Text(AppLocalized("You may need to add the model ID manually."))
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
            }

            // MARK: Custom Model
            Section {
                Button {
                    showAddCustomModel = true
                } label: {
                    PsycheLabel("Add Custom Model", icon: .plusCircle, iconSize: 18)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textAccent)
                }
                .psycheGroupedRow()
            }

            // MARK: Voice Service (shadow)
            if store.hasVoiceModels(for: instance.id) {
                Section {
                    NavigationLink {
                        ShadowVoiceProviderDetailView(instanceId: instance.id)
                    } label: {
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheSettingsIconBadge(systemImage: "waveform", tint: .purple)
                            Text("Voice Service")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Spacer()
                            if store.isVoiceShadowDisabled(instance.id) {
                                PsycheStatusPill("Hidden", tone: .neutral)
                            }
                        }
                    }
                    .psycheGroupedRow()
                } footer: {
                    Text("Manage ASR/TTS models and Voice Services visibility.",
                         comment: "Voice service section footer")
                }
            }

            // MARK: Danger Zone
            Section {
                Button("Delete Provider", role: .destructive) {
                    showDeleteConfirm = true
                }
                .foregroundStyle(PsycheColors.statusErrorText)
                .psycheGroupedRow()
            }
        }
        .psycheGroupedListCanvas()
        .sheet(isPresented: $showExportShare) {
            if let json = store.exportInstanceJSON(instanceId) {
                let label = store.instance(for: instanceId).map(\.label) ?? "provider"
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(label).json")
                let _ = try? json.write(to: tempURL, atomically: true, encoding: .utf8)
                ProviderShareSheet(url: tempURL)
                    .presentationDetents([.medium])
            } else {
                Text("Failed to export provider configuration.")
                    .foregroundStyle(.secondary)
                    .presentationDetents([.medium])
            }
        }
    }

    // MARK: - Credential Section

    @ViewBuilder
    private func credentialSection(_ instance: ProviderInstance) -> some View {
        switch instance.credentialType {
        case .apiKey:
            apiKeyCredentialView(instance)
        case .oauth:
            oauthCredentialView(instance)
        }
    }

    @ViewBuilder
    private func apiKeyCredentialView(_ instance: ProviderInstance) -> some View {
        let rawKey = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id)

        HStack {
            // Always use TextField to keep the normal keyboard (SecureField
            // switches to a password keyboard that blocks some characters).
            // When hidden, overlay bullet characters to mask the value.
            //
            // [T-provider-key-field-masked-untappable] Masking via
            // `.opacity(0)` made the field UNEDITABLE while hidden: UIKit's
            // hit-testing ignores views with alpha < 0.01, so taps never
            // reached the text field and the user had to press the eye first
            // to get a cursor. Mask by making the GLYPHS clear instead — the
            // field stays fully tappable/focusable (and the caret stays
            // visible as feedback), while the bullet overlay keeps the value
            // unreadable.
            ZStack(alignment: .leading) {
                TextField(keyPlaceholder(instance.providerType), text: $keyInputText)
                    // [T-provider-label-keyboard issue #364] The credential half of
                    // the AutoFill opt-out. This field and the Label field live in
                    // the SAME List (Section "Label", then Section "Credential"),
                    // which is the shape that makes iOS offer the password bar on
                    // the Label. AddProviderView declared this on all three of its
                    // credential fields; this screen was left with only the Label
                    // half, so the pairing was never actually broken here.
                    //
                    // Declared even though this is a plain TextField rather than a
                    // SecureField (masking is done by clearing the glyph colour —
                    // see [T-provider-key-field-masked-untappable]): the field still
                    // holds a credential, and saying so costs nothing.
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(showKeyRevealed ? PsycheColors.textPrimary : Color.clear)

                if !showKeyRevealed {
                    // Show bullet mask over the clear-glyph text field
                    Text(keyInputText.isEmpty ? "" : String(repeating: "•", count: keyInputText.count))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .allowsHitTesting(false)
                }
            }
            .font(PsycheTypography.code)
            .onAppear {
                AppLogger(category: "Provider").info("apiKeyTextField onAppear instanceId=\(instance.id.prefix(8)) rawKeyHit=\(rawKey != nil) rawKeyLen=\(rawKey?.count ?? 0) prevTextLen=\(keyInputText.count)")
                keyInputText = rawKey ?? ""
            }
            .onChange(of: keyInputText) { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    AppLogger(category: "Provider").warning("apiKeyTextField onChange→DELETE instanceId=\(instance.id.prefix(8)) prevRawKeyHit=\(rawKey != nil) prevRawKeyLen=\(rawKey?.count ?? 0) newLen=\(newValue.count)")
                    ProviderKeychainHelper.deleteAPIKey(instanceId: instance.id)
                } else {
                    AppLogger(category: "Provider").info("apiKeyTextField onChange→SAVE instanceId=\(instance.id.prefix(8)) newLen=\(trimmed.count)")
                    ProviderKeychainHelper.saveAPIKey(trimmed, instanceId: instance.id)
                }
            }

            Button {
                showKeyRevealed.toggle()
            } label: {
                PsycheInlineIcon(showKeyRevealed ? "eye.slash" : "eye")
                    .foregroundStyle(PsycheColors.iconSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showKeyRevealed ? AppLocalized("Hide") : AppLocalized("Show"))
        }
        .contextMenu {
            if let key = rawKey {
                Button {
                    UIPasteboard.general.string = key
                } label: {
                    PsycheLabel("Copy API Key", icon: .copy)
                }
            }
        }
    }

    @ViewBuilder
    private func oauthCredentialView(_ instance: ProviderInstance) -> some View {
        let isAuth = oauthIsAuthenticated(instance)
        // [T-oauth-keep-credentials] Refresh was rejected: the credential is kept
        // (never auto-deleted) but unusable until the user signs in again.
        let needsReauth = isAuth && ProviderKeychainHelper.oauthNeedsReauth(instanceId: instance.id)
        let detail = oauthDetail(instance)
        // Subscribe to auth state changes (Keychain token save/delete)
        let _ = oauthRefreshTrigger
        let _ = store.authRevision

        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            HStack {
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text("OAuth")
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(detail)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                    if needsReauth {
                        Text(AppLocalized("Sign-in expired. Sign in again to keep using this provider."))
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                    }
                }
                Spacer()
                if isAuth {
                    if needsReauth {
                        PsycheStatusPill(localized: AppLocalized("Sign-in expired"), tone: .error, dotColor: PsycheColors.statusErrorText)
                    } else {
                        PsycheStatusPill(localized: AppLocalized("Authenticated"), tone: .success, dotColor: PsycheColors.connectionReady)
                    }
                }
            }

            HStack(spacing: PsycheSpacing.sm) {
                if needsReauth {
                    Button(AppLocalized("Sign In Again")) {
                        oauthStartSignIn(instance)
                    }
                    .font(PsycheTypography.labelMedium)
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                }
                if isAuth {
                    if !needsReauth {
                        Button(AppLocalized("Copy Token")) {
                            Task { await oauthCopyToken(instance) }
                        }
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .buttonStyle(.bordered)
                        .tint(PsycheColors.textSecondary)
                        .controlSize(.small)
                    }
                    Button(AppLocalized("Sign Out"), role: .destructive) {
                        oauthLogout(instance)
                        oauthRefreshTrigger.toggle()
                    }
                    .font(PsycheTypography.labelMedium)
                    .buttonStyle(.bordered)
                    .tint(PsycheColors.statusErrorText)
                    .controlSize(.small)
                } else {
                    Button(oauthSignInLabel(instance)) {
                        oauthStartSignIn(instance)
                    }
                    .font(PsycheTypography.labelMedium)
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                }
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
        .id(oauthRefreshTrigger)
    }

    private func oauthStartSignIn(_ instance: ProviderInstance) {
        // Kimi uses the RFC 8628 device-code sheet; others run inline.
        if instance.providerType == .kimiCode {
            showKimiLogin = true
        } else if instance.providerType == .githubCopilot {
            showCopilotLogin = true
        } else {
            Task {
                await oauthLogin(instance)
                await MainActor.run {
                    oauthRefreshTrigger.toggle()
                }
            }
        }
    }

    // MARK: - Custom Base URL

    private func customBaseURLPlaceholder(_ instance: ProviderInstance) -> String {
        switch instance.providerType {
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openAI:    return "https://api.openai.com/v1"
        case .gemini:    return "https://generativelanguage.googleapis.com/v1beta"
        case .antigravity: return AppLocalized("Default")
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .openAIResponses: return "https://api.openai.com/v1"
        case .xAI: return "https://api.x.ai/v1"
        case .kimiCode: return "https://api.kimi.com/coding"
        case .githubCopilot: return CopilotConstants.apiBaseURL
        case .unsupported: return "—"
        }
    }

    @ViewBuilder
    private func customBaseURLSection(_ instance: ProviderInstance) -> some View {
        Section {
            TextField(customBaseURLPlaceholder(instance), text: $editingCustomBaseURL)
                .font(PsycheTypography.code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onAppear { editingCustomBaseURL = instance.customBaseURL ?? "" }
                .onSubmit { saveCustomBaseURL(instance) }
                .onDisappear { saveCustomBaseURL(instance) }
                .psycheGroupedRow()

            // [T-mimo-shadow-voice] /v1 toggle always shown — instances are no
            // longer classified voice-only; this is a normal endpoint setting.
            Toggle("Auto Append \"/v1\"", isOn: Binding(
                get: { instance.appendV1Suffix },
                set: { newValue in
                    var updated = instance
                    updated.appendV1Suffix = newValue
                    store.updateInstance(updated)
                }
            ))
            .psycheGroupedRow()
        } header: {
            Text("Custom API Base")
                .psycheSectionHeaderText()
        } footer: {
            Text(instance.appendV1Suffix
                 ? "Leave empty to use the default endpoint. \"/v1\" is appended automatically — enter the base host only."
                 : "The URL is used verbatim. Include the full path up to (but not including) the endpoint, e.g. \"/chat/completions\".")
        }
    }

    // MARK: - Custom User-Agent

    @ViewBuilder
    // [T-ios-azure-openai] Azure OpenAI toggle. Orthogonal to the API Format
    // (Chat / Responses) picker above — Azure changes only the auth header
    // (api-key:) and URL style (the user pastes the full Azure endpoint, incl.
    // ?api-version, into Custom API Base). Off by default.
    private func azureModeSection(_ instance: ProviderInstance) -> some View {
        Section {
            Toggle(AppLocalized("Azure OpenAI"), isOn: Binding(
                get: { instance.azureMode },
                set: { on in
                    var updated = instance
                    updated.azureMode = on
                    store.updateInstance(updated)
                }
            ))
            .psycheGroupedRow()
        } footer: {
            Text(AppLocalized("Use Azure OpenAI authentication (api-key header). Paste your full Azure endpoint into Custom API Base above, including the ?api-version=… query. Works with both API formats."))
        }
    }

    private func customUserAgentSection(_ instance: ProviderInstance) -> some View {
        Section {
            TextField(AppLocalized("Default"), text: $editingCustomUserAgent)
                .font(PsycheTypography.code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onAppear { editingCustomUserAgent = instance.customUserAgent ?? "" }
                .onSubmit { saveCustomUserAgent(instance) }
                .onDisappear { saveCustomUserAgent(instance) }
                .psycheGroupedRow()
        } header: {
            Text(AppLocalized("Custom User-Agent"))
                .psycheSectionHeaderText()
        } footer: {
            Text(AppLocalized("Override the User-Agent header sent to this endpoint. Leave empty to use the Psyche default. Useful for relays that only accept specific clients (e.g. \"claude-cli/1.0\")."))
        }
    }

    // MARK: - Response idle timeout [T-sse-idle-timeout]

    private static func responseIdleLabel(_ seconds: Int) -> String {
        switch seconds {
        case 120: return AppLocalized("2 minutes (default)")
        case 300: return AppLocalized("5 minutes")
        case 600: return AppLocalized("10 minutes")
        case 1800: return AppLocalized("30 minutes")
        case 3600: return AppLocalized("60 minutes")
        default: return AppLocalized("\(seconds) seconds")
        }
    }

    /// Picker tag for "Custom…"; never a stored value.
    private static let responseIdleCustomTag = -1

    private func responseIdleTimeoutSection(_ instance: ProviderInstance) -> some View {
        Section {
            Picker(AppLocalized("Response idle timeout"), selection: Binding(
                get: { responseIdleIsCustom ? Self.responseIdleCustomTag : responseIdleSeconds },
                set: { picked in
                    if picked == Self.responseIdleCustomTag {
                        responseIdleIsCustom = true
                        responseIdleCustomText = String(responseIdleSeconds)
                    } else {
                        responseIdleIsCustom = false
                        responseIdleSeconds = picked
                        ResponseIdleTimeoutSetting.set(picked, forInstanceId: instance.id)
                    }
                })) {
                ForEach(ResponseIdleTimeoutSetting.presets, id: \.self) { seconds in
                    Text(Self.responseIdleLabel(seconds)).tag(seconds)
                }
                Text(AppLocalized("Custom…")).tag(Self.responseIdleCustomTag)
            }
            .psycheGroupedRow()
            if responseIdleIsCustom {
                HStack {
                    Text(AppLocalized("Seconds (30–3600)"))
                    Spacer()
                    TextField("120", text: $responseIdleCustomText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(maxWidth: 100)
                        .onSubmit { saveCustomResponseIdle(instance) }
                        .onDisappear { saveCustomResponseIdle(instance) }
                        .onChange(of: responseIdleCustomText) { _ in saveCustomResponseIdle(instance) }
                }
                .psycheGroupedRow()
            }
        } header: {
            Text(AppLocalized("Response idle timeout"))
                .psycheSectionHeaderText()
        } footer: {
            Text(AppLocalized("How long to wait for the first response, and between pieces of a response, before treating the connection as stalled and retrying. This is not a limit on total generation time: a reply that keeps arriving never times out. Raise it for a local model that needs minutes to process a long context. With a longer value, a connection that really died also takes that long to be noticed. Saved on this device only."))
        }
        .onAppear {
            let stored = ResponseIdleTimeoutSetting.seconds(forInstanceId: instance.id)
            responseIdleSeconds = stored
            responseIdleIsCustom = !ResponseIdleTimeoutSetting.presets.contains(stored)
            responseIdleCustomText = String(stored)
        }
    }

    /// Out-of-range or non-numeric input is not stored; the last valid value stays.
    private func saveCustomResponseIdle(_ instance: ProviderInstance) {
        guard responseIdleIsCustom,
              let typed = Int(responseIdleCustomText.trimmingCharacters(in: .whitespaces)),
              typed >= ResponseIdleTimeoutSetting.minSeconds, typed <= ResponseIdleTimeoutSetting.maxSeconds else { return }
        responseIdleSeconds = typed
        ResponseIdleTimeoutSetting.set(typed, forInstanceId: instance.id)
    }

    private func saveCustomUserAgent(_ instance: ProviderInstance) {
        let current = instance.customUserAgent ?? ""
        let trimmed = editingCustomUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != current else { return }
        var updated = instance
        updated.customUserAgent = trimmed.isEmpty ? nil : trimmed
        store.updateInstance(updated)
    }

    // MARK: - Image Generation Endpoint

    @ViewBuilder
    private func imageEndpointSection(_ instance: ProviderInstance) -> some View {
        Section {
            Picker(selection: Binding(
                get: { instance.imageEndpointMode },
                set: { newMode in
                    var updated = instance
                    updated.imageEndpointMode = newMode
                    // User-forced mode supersedes any cached probe result.
                    if newMode != .auto {
                        updated.imageEndpointResolved = nil
                    }
                    store.updateInstance(updated)
                }
            )) {
                Text("Auto").tag(ImageEndpointMode.auto)
                Text("Images Generations").tag(ImageEndpointMode.imagesGenerations)
                Text("Chat Completions").tag(ImageEndpointMode.chatCompletions)
            } label: {
                Text(AppLocalized("Image Endpoint"))
            }
            .psycheGroupedRow()
        } header: {
            Text(AppLocalized("Image Generation"))
                .psycheSectionHeaderText()
        } footer: {
            imageEndpointFooter(instance)
        }
    }

    @ViewBuilder
    private func imageEndpointFooter(_ instance: ProviderInstance) -> some View {
        switch instance.imageEndpointMode {
        case .auto:
            if let resolved = instance.imageEndpointResolved {
                let resolvedLabel = resolved == .imagesGenerations
                    ? "/v1/images/generations"
                    : "/v1/chat/completions"
                Text(AppLocalized("Auto: tries /v1/images/generations first, falls back to /v1/chat/completions. Last successful endpoint: \(resolvedLabel)."))
            } else {
                Text(AppLocalized("Auto: tries /v1/images/generations first, falls back to /v1/chat/completions. Caches the working endpoint after the first call."))
            }
        case .imagesGenerations:
            Text(AppLocalized("Always use /v1/images/generations."))
        case .chatCompletions:
            Text(AppLocalized("Always use /v1/chat/completions (multimodal output)."))
        }
    }

    // MARK: - Manual OAuth Token

    @ViewBuilder
    private func manualOAuthTokenSection(_ instance: ProviderInstance) -> some View {
        let hasManualToken = ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil

        Section {
            if hasManualToken {
                HStack {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text("Manual Bearer Token")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Text("Configured")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    Spacer()
                    PsycheStatusPill("Configured", tone: .success, dotColor: PsycheColors.connectionReady)
                }
                .psycheGroupedRow()

                HStack(spacing: PsycheSpacing.md) {
                    Button("Change Token") {
                        manualTokenInputText = ""
                        showManualTokenInput = true
                    }
                    .font(PsycheTypography.labelMedium)
                    .tint(PsycheColors.textPrimary)

                    Button("Remove", role: .destructive) {
                        ProviderKeychainHelper.deleteOAuthString(instanceId: instance.id, account: "manual-oauth-token")
                        oauthRefreshTrigger.toggle()
                    }
                    .font(PsycheTypography.labelMedium)
                    .tint(PsycheColors.statusErrorText)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .psycheGroupedRow()
            } else {
                Button("Set Manual Bearer Token") {
                    manualTokenInputText = ""
                    showManualTokenInput = true
                }
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textAccent)
                .psycheGroupedRow()
            }
        } header: {
            Text("Manual Token")
                .psycheSectionHeaderText()
        } footer: {
            Text("Use a static bearer token instead of the OAuth sign-in flow. Useful with custom proxy endpoints.")
        }
    }

    // MARK: - Model List

    @ViewBuilder
    private func modelListSection(_ instance: ProviderInstance) -> some View {
        let entries = store.entries(for: instance.id)

        if entries.isEmpty {
            VStack(spacing: PsycheSpacing.smPlus) {
                Text("No models")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                Button {
                    showAddCustomModel = true
                } label: {
                    PsycheLabel("Add Custom Model", icon: .plusCircle, iconSize: 15)
                        .font(PsycheTypography.labelLarge)
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, PsycheSpacing.sm)
            .psycheGroupedRow()
        }

        ForEach(entries) { entry in
            modelEntryRow(entry, isHidden: entry.isHidden)
                .psycheGroupedRow()
        }
    }

    private func modelEntryRow(_ entry: ModelEntry, isHidden: Bool) -> some View {
        HStack(spacing: PsycheSpacing.sm) {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(entry.model.displayName)
                        .font(PsycheTypography.bodyMedium.weight(.medium))
                        .foregroundStyle(isHidden || entry.isUnavailableFromProvider ? PsycheColors.textSecondary : PsycheColors.textPrimary)
                    modalityIcons(for: entry.model)
                }
                HStack(spacing: PsycheSpacing.xs) {
                    Text(entry.model.id)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .lineLimit(1)
                    if entry.isCustom {
                        PsycheStatusPill("Custom", tone: .warning)
                    }
                    // [T-model-absence-grace] The provider stopped listing this
                    // model. The entry (and its overrides) is kept for the grace
                    // window, so say why it is greyed out instead of letting it
                    // look normal — or, as before, letting it silently vanish.
                    if entry.isUnavailableFromProvider {
                        PsycheStatusPill("Not listed by provider", tone: .warning)
                    }
                }
            }
            Spacer(minLength: PsycheSpacing.xs)
            Button {
                var updated = entry
                updated.isHidden = !entry.isHidden
                store.updateEntry(updated)
            } label: {
                PsycheInlineIcon(entry.isHidden ? "eye.slash" : "eye", size: 12, relativeTo: .caption)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(entry.isHidden ? PsycheColors.iconTertiary : PsycheColors.iconSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.isHidden ? AppLocalized("Show") : AppLocalized("Hide"))

            Button {
                pendingDeleteModelEntry = entry
            } label: {
                PsycheIconView(systemName: "trash")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete"))

            PsycheIconView(systemName: "chevron.right")
                .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                .foregroundStyle(PsycheColors.iconDisclosure)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            editingModelEntry = entry
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "entry:\(entry.compositeKey)"
                PsycheToast.show(AppLocalized("Copied: \(entry.model.displayName)"))
            } label: {
                PsycheLabel(AppLocalized("Copy Shortcut Model ID"), icon: .link)
            }
        }
    }

    private func modalityIcons(for model: LLMModel) -> some View {
        let modality = model.modalityOverride ?? model.capabilities.supportedModalities
        // [T-ios-model-capability-output-tags] The list only
        // rendered INPUT modalities (image/pdf/audio/video _input) — output
        // modalities were never iterated, so a generator like gpt-image-2
        // (image_output) or an audio_output model showed no capability badge.
        // Render both directions. Output badges use a "generate"-style glyph
        // (arrow.up.* / *.badge.plus) + tint so they read distinctly from the
        // muted input badges. Accessibility labels are localized.
        return HStack(spacing: 3) {
            // Input modalities (muted/secondary).
            if modality.contains(.imageInput) {
                PsycheIconView(.photo, size: modalityIconSize)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityLabel(AppLocalized("Image input"))
            }
            if modality.contains(.pdfInput) {
                PsycheIconView(systemName: "doc")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityLabel(AppLocalized("PDF input"))
            }
            if modality.contains(.audioInput) {
                PsycheIconView(systemName: "waveform")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityLabel(AppLocalized("Audio input"))
            }
            if modality.contains(.videoInput) {
                PsycheIconView(.videoCamera, size: modalityIconSize)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityLabel(AppLocalized("Video input"))
            }
            // Output modalities (tinted, generate-style glyphs).
            if modality.contains(.imageOutput) {
                PsycheIconView(.photoGenerate, size: modalityIconSize)
                    .foregroundStyle(PsycheCategoryTint.blue.color)
                    .accessibilityLabel(AppLocalized("Image output"))
            }
            if modality.contains(.audioOutput) {
                PsycheIconView(systemName: "speaker.wave.2")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheCategoryTint.blue.color)
                    .accessibilityLabel(AppLocalized("Audio output"))
            }
            if modality.contains(.videoOutput) {
                PsycheIconView(.videoGenerate, size: modalityIconSize)
                    .foregroundStyle(PsycheCategoryTint.blue.color)
                    .accessibilityLabel(AppLocalized("Video output"))
            }
        }
    }

    // MARK: - Actions

    private func refreshModels(_ instance: ProviderInstance) {
        // Save any pending edits (e.g. custom base URL) before refreshing
        saveCustomBaseURL(instance)
        // Re-read from store so we use the just-saved values
        guard let freshInstance = store.instance(for: instance.id) else { return }
        isFetchingModels = true
        fetchError = nil
        refreshOutcome = nil
        Task {
            defer { isFetchingModels = false }
            // Never throws: a failed refresh comes back as `.kept` with the reason.
            refreshOutcome = await store.refreshModels(for: freshInstance, caller: "refreshModels(detail-view)")
        }
    }


    // MARK: - OAuth Helpers

    private func oauthIsAuthenticated(_ instance: ProviderInstance) -> Bool {
        if ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil {
            return true
        }
        switch instance.providerType {
        case .anthropic: return ClaudeOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .gemini: return GeminiOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openAI: return CodexOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .antigravity: return AntigravityOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openRouter: return OpenRouterOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openAIResponses: return false // API key only
        case .xAI: return XAIOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .kimiCode: return KimiOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .githubCopilot: return CopilotOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .unsupported: return false // synced from newer build
        }
    }

    private func oauthDetail(_ instance: ProviderInstance) -> String {
        // Manual OAuth token — show masked token
        if ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil {
            return AppLocalized("Authenticated (manual token)")
        }
        switch instance.providerType {
        case .anthropic:
            if ClaudeOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                return ClaudeOAuthManager.shared.maskedToken(instanceId: instance.id) ?? AppLocalized("Authenticated")
            }
            return AppLocalized("Not authenticated")
        case .gemini:
            if GeminiOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                let parts = [
                    GeminiOAuthManager.shared.userEmail(instanceId: instance.id),
                    GeminiOAuthManager.shared.gcpProjectID(instanceId: instance.id)
                ].compactMap { $0 }
                return parts.isEmpty ? AppLocalized("Authenticated") : parts.joined(separator: " · ")
            }
            return AppLocalized("Not authenticated")
        case .openAI:
            if CodexOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                let parts = [
                    CodexOAuthManager.shared.planType(instanceId: instance.id),
                    CodexOAuthManager.shared.accountId(instanceId: instance.id).map { "ID: \(String($0.prefix(8)))..." }
                ].compactMap { $0 }
                return parts.isEmpty ? AppLocalized("Authenticated") : parts.joined(separator: " · ")
            }
            return AppLocalized("Not authenticated")
        case .antigravity:
            if AntigravityOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                let parts = [
                    AntigravityOAuthManager.shared.userEmail(instanceId: instance.id),
                    AntigravityOAuthManager.shared.projectID(instanceId: instance.id)
                ].compactMap { $0 }
                return parts.isEmpty ? AppLocalized("Authenticated") : parts.joined(separator: " · ")
            }
            return AppLocalized("Not authenticated")
        case .openRouter:
            if OpenRouterOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                return OpenRouterOAuthManager.shared.maskedToken(instanceId: instance.id) ?? AppLocalized("Authenticated")
            }
            return AppLocalized("Not authenticated")
        case .openAIResponses:
            return AppLocalized("Not applicable") // API key only
        case .xAI:
            if XAIOAuthManager.shared.isAuthenticated(instanceId: instance.id) {
                let parts = [
                    XAIOAuthManager.shared.email(instanceId: instance.id),
                    XAIOAuthManager.shared.accountId(instanceId: instance.id).map { "ID: \(String($0.prefix(8)))..." }
                ].compactMap { $0 }
                return parts.isEmpty ? AppLocalized("Authenticated") : parts.joined(separator: " · ")
            }
            return AppLocalized("Not authenticated")
        case .kimiCode:
            return KimiOAuthManager.shared.isAuthenticated(instanceId: instance.id)
                ? AppLocalized("Authenticated") : AppLocalized("Not authenticated")
        case .githubCopilot:
            return CopilotOAuthManager.shared.isAuthenticated(instanceId: instance.id)
                ? AppLocalized("Authenticated") : AppLocalized("Not authenticated")
        case .unsupported:
            return AppLocalized("Unsupported in this app version")
        }
    }

    private func oauthSignInLabel(_ instance: ProviderInstance) -> String {
        switch instance.providerType {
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

    private func oauthLogin(_ instance: ProviderInstance) async {
        do {
            switch instance.providerType {
            case .anthropic: try await ClaudeOAuthManager.shared.login(instanceId: instance.id)
            case .gemini: try await GeminiOAuthManager.shared.login(instanceId: instance.id)
            case .openAI: try await CodexOAuthManager.shared.login(instanceId: instance.id)
            case .antigravity: try await AntigravityOAuthManager.shared.login(instanceId: instance.id)
            case .openRouter: try await OpenRouterOAuthManager.shared.login(instanceId: instance.id)
            case .openAIResponses: break
            case .xAI: try await XAIOAuthManager.shared.login(instanceId: instance.id)
            case .kimiCode: break // device-code flow runs in KimiDeviceLoginSheet
            case .githubCopilot: break // device-code flow runs in CopilotDeviceLoginSheet
            case .unsupported: break
            }
            // [T-provider-oauth-model-discovery] Reconcile models on a
            // SUCCESSFUL sign-in here too, not only when the instance is first
            // added (GH#265).
            //
            // This is the same moment for an existing instance that
            // `addInstance` is for a new one: credentials just became valid, so
            // the model list can be checked against the vendor for the first
            // time — or for the first time since it expired. Re-authenticating
            // is also exactly what a user does when a provider has been sitting
            // unused for a while, which is when its catalog is most likely to
            // have moved on.
            //
            // Only reached when `login` did not throw, so a cancelled or failed
            // sign-in changes nothing. Failure inside the refresh is contained:
            // `refreshModels` logs and returns, leaving the existing entries.
            //
            // [T-issue265-reauth-refresh-detached] Fired, not awaited - the
            // same shape as `addInstance` and the device-code sheets. Awaiting
            // it here held back `oauthStartSignIn`'s `oauthRefreshTrigger`
            // toggle until the whole /models fetch (with its models.dev
            // fallback) finished, so after a successful sign-in the section
            // kept showing "Not authenticated" for seconds, or for the full
            // request timeout on a slow network. An unstructured Task is not
            // tied to this view, so leaving the page does not cancel it; the
            // store publishes the new entries to every observer when it lands.
            if instance.providerType.oauthSupportsModelDiscovery {
                Task { await store.refreshModels(for: instance) }
            }
        } catch {
            await MainActor.run {
                fetchError = error.localizedDescription
            }
        }
    }

    private func oauthLogout(_ instance: ProviderInstance) {
        switch instance.providerType {
        case .anthropic: ClaudeOAuthManager.shared.logout(instanceId: instance.id)
        case .gemini: GeminiOAuthManager.shared.logout(instanceId: instance.id)
        case .openAI: CodexOAuthManager.shared.logout(instanceId: instance.id)
        case .antigravity: AntigravityOAuthManager.shared.logout(instanceId: instance.id)
        case .openRouter: OpenRouterOAuthManager.shared.logout(instanceId: instance.id)
        case .openAIResponses: break // API key only
        case .xAI: XAIOAuthManager.shared.logout(instanceId: instance.id)
        case .kimiCode: KimiOAuthManager.shared.logout(instanceId: instance.id)
        case .githubCopilot: CopilotOAuthManager.shared.logout(instanceId: instance.id)
        case .unsupported: break
        }
    }

    private func oauthCopyToken(_ instance: ProviderInstance) async {
        let token: String?
        switch instance.providerType {
        case .anthropic:
            token = try? await ClaudeOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .gemini:
            token = try? await GeminiOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .openAI:
            token = try? await CodexOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .antigravity:
            token = try? await AntigravityOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .openRouter:
            token = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id)
        case .openAIResponses:
            token = nil
        case .xAI:
            token = try? await XAIOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .kimiCode:
            token = try? await KimiOAuthManager.shared.validAccessToken(instanceId: instance.id)
        case .githubCopilot:
            token = try? await CopilotOAuthManager.shared.validSessionToken(instanceId: instance.id)
        case .unsupported:
            token = nil
        }
        guard let token, !token.isEmpty else { return }
        await MainActor.run { UIPasteboard.general.string = token }
    }

    // MARK: - Helpers

    private func keyPlaceholder(_ type: ProviderType) -> String {
        switch type {
        case .anthropic: return "sk-ant-..."
        case .gemini: return "Gemini API Key..."
        case .openAI: return "sk-..."
        case .xAI: return "xai-..."
        case .kimiCode: return "" // OAuth only
        case .githubCopilot: return "" // OAuth only
        case .antigravity: return "API Key..."
        case .openRouter: return "sk-or-..."
        case .openAIResponses: return "sk-..."
        case .unsupported: return ""
        }
    }

    private func saveLabel(_ instance: ProviderInstance) {
        let trimmed = editingLabel.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != instance.label else { return }
        var updated = instance
        updated.label = trimmed
        store.updateInstance(updated)
    }

    private func saveCustomBaseURL(_ instance: ProviderInstance) {
        let current = instance.customBaseURL ?? ""
        let trimmed = editingCustomBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != current else { return }
        var updated = instance
        updated.customBaseURL = trimmed.isEmpty ? nil : trimmed
        store.updateInstance(updated)
    }

    private func maskKey(_ key: String) -> String {
        guard key.count > 8 else { return "••••" }
        let prefixLen = min(key.count / 4, 10)
        let suffixLen = min(key.count / 4, 6)
        return String(key.prefix(prefixLen)) + "..." + String(key.suffix(suffixLen))
    }
}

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
                        .psycheGroupedRow()

                    TextField("Display name (optional)", text: $displayName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .psycheGroupedRow()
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
                    .psycheGroupedRow()
                    Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                        .psycheGroupedRow()
                } header: {
                    Text(AppLocalized("Capabilities"))
                        .psycheSectionHeaderText()
                } footer: {
                    Text(AppLocalized("Context window size in tokens. Leave empty for default."))
                }

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .psycheGroupedRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .psycheGroupedRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .psycheGroupedRow()
                    Toggle("Video input", isOn: $videoInput)
                        .psycheGroupedRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Text input is always supported. Disable modalities the model doesn't actually support to prevent sending unsupported attachments.")
                }

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .psycheGroupedRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .psycheGroupedRow()
                } header: {
                    Text("Output Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Enable for models that generate images (e.g. gpt-image-1, dall-e-3, flux) or audio (e.g. TTS models). Text output is always enabled.")
                }
            }
            .psycheGroupedListCanvas()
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
                    .psycheGroupedRow()

                    HStack {
                        Text("Display Name")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        TextField("Display name", text: $displayName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .psycheGroupedRow()

                    HStack {
                        Text("Provider")
                            .foregroundStyle(PsycheColors.textSecondary)
                        Spacer()
                        Text(providerDisplayName)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheGroupedRow()

                    if entry.isCustom {
                        HStack {
                            Text("Type")
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                            PsycheStatusPill("Custom", tone: .warning)
                        }
                        .psycheGroupedRow()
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
                        .psycheGroupedRow()
                        maxTokensField()
                            .psycheGroupedRow()
                        Toggle(AppLocalized("Thinking"), isOn: $supportsThinking)
                            .psycheGroupedRow()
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
                        .psycheGroupedRow()

                        maxTokensField()
                            .psycheGroupedRow()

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
                        .psycheGroupedRow()
                    } header: {
                        Text(AppLocalized("Capabilities"))
                            .psycheSectionHeaderText()
                    } footer: {
                        Text(AppLocalized("Leave Context Window empty to use auto-detected value. Leave Max Output Tokens empty to follow the provider default."))
                    }
                }

                Section {
                    Toggle("Hidden", isOn: $isHidden)
                        .psycheGroupedRow()
                } footer: {
                    Text("Hidden models won't appear in the model picker.")
                }

                Section {
                    Toggle("Image input", isOn: $imageInput)
                        .psycheGroupedRow()
                    Toggle("PDF input", isOn: $pdfInput)
                        .psycheGroupedRow()
                    Toggle("Audio input", isOn: $audioInput)
                        .psycheGroupedRow()
                    Toggle("Video input", isOn: $videoInput)
                        .psycheGroupedRow()
                } header: {
                    Text("Input Modality")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Text input is always enabled. Configure which additional input modalities this model supports.")
                }

                Section {
                    Toggle("Image output", isOn: $imageOutput)
                        .psycheGroupedRow()
                    Toggle("Audio output", isOn: $audioOutput)
                        .psycheGroupedRow()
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
                        .psycheGroupedRow()
                    } footer: {
                        Text(AppLocalized("Clear your customizations and restore the values reported by the provider."))
                    }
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
                    .psycheGroupedRow()
                } footer: {
                    Text(AppLocalized("Run a quick test matching this model's main capability."))
                }
            }
            .psycheGroupedListCanvas()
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
        var newOverrides = ModelOverrides()

        let effectiveTypedName = trimmedName.isEmpty ? updatedBaseModel.displayName : trimmedName
        if effectiveTypedName != updatedBaseModel.displayName {
            newOverrides.displayName = effectiveTypedName
        }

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

private struct ProviderShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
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
