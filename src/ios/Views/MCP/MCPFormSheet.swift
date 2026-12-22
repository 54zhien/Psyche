//
//  MCPFormSheet.swift
//  Psyche
//

import SwiftUI

struct MCPFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var store = MCPStore.shared
    @ObservedObject private var envVarStore = EnvVarStore.shared

    /// nil = add mode; non-nil = edit the existing server (id locked).
    let server: MCPServerConfig?

    private enum Transport: String, CaseIterable, Identifiable {
        case http = "HTTP"
        case sse = "SSE"
        case stdio = "STDIO"
        var id: String { rawValue }
    }

    @State private var name: String = ""
    @State private var transport: Transport = .http
    @State private var note: String = ""

    @State private var url: String = ""
    @State private var headers: [KeyValue] = []

    private enum AuthMode: String, CaseIterable, Identifiable {
        case none = "None"
        case oauthBrowser = "Sign in with browser"
        case oauthStatic = "OAuth (Client ID + Secret)"
        var id: String { rawValue }
    }
    @State private var authMode: AuthMode = .none
    @State private var oauthClientId: String = ""
    @State private var oauthClientSecret: String = ""
    @State private var oauthAuthEndpoint: String = ""
    @State private var oauthTokenEndpoint: String = ""
    @State private var oauthScopes: String = ""
    @State private var oauthRedirectURI: String = ""
    @State private var isAuthorized = false
    @State private var isAuthorizing = false
    @State private var oauthError: String?
    @State private var pendingDiscovery: MCPOAuthDiscovery.Outcome?
    @State private var discoveryNote: String?

    @State private var command: String = ""
    @State private var argsText: String = ""
    @State private var env: [KeyValue] = []
    /// Optional per-server startup/handshake timeout (seconds).
    @State private var startupTimeoutText: String = ""

    /// Row (by id) awaiting delete confirmation because it has content.
    @State private var pendingDeleteId: KeyValue.ID?

    private struct KeyValue: Identifiable, Hashable {
        let id = UUID()
        var key: String = ""
        var value: String = ""
    }

    @State private var copiedToast = false
    @State private var shareURL: URL?

    private var isEditing: Bool { server != nil }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch transport {
        case .http, .sse: return !url.trimmingCharacters(in: .whitespaces).isEmpty
        case .stdio: return !command.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(AppLocalized("Server name"), text: $name)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .disabled(isEditing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .psycheSettingsFlatRow()
                    Picker(AppLocalized("Transport"), selection: $transport) {
                        ForEach(Transport.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .psycheSettingsFlatRow()
                }

                if transport == .stdio {
                    stdioSection
                } else {
                    httpSection
                }

                Section {
                    TextField(AppLocalized("Optional description"), text: $note, axis: .vertical)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1...4)
                        .psycheSettingsFlatRow()
                } header: {
                    Text(AppLocalized("Note (shown to the agent)"))
                        .settingsSectionHeading()
                }
            }
            .psycheSettingsFlatFormCanvas()
            .navigationTitle(Text(isEditing ? "Edit Server" : "Add Server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            DispatchQueue.main.async { copyJSON() }
                        } label: {
                            PsycheLabel(AppLocalized("Copy JSON"), icon: .copy)
                        }
                        Button {
                            DispatchQueue.main.async { shareJSON() }
                        } label: {
                            PsycheLabel(AppLocalized("Share JSON"), icon: .share)
                        }
                    } label: {
                        PsycheIconView(systemName: "ellipsis.circle")
                    }
                    .disabled(!canSave)
                    .accessibilityLabel(Text("More options"))
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                        .overlay(PsycheColors.separator)
                    Button(action: save) {
                        Text("Save")
                            .font(PsycheTypography.labelLarge)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    .disabled(!canSave)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.md)
                }
                .background(PsycheColors.bgCanvas)
            }
            .overlay(alignment: .bottom) {
                if copiedToast {
                    PsycheLabel(AppLocalized("Copied"), icon: .checkCircleFilled, iconSize: 16)
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.smPlus)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                        .padding(.bottom, PsycheSpacing.xxxl)
                        .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: copiedToast)
            .sheet(item: $shareURL) { url in
                MCPConfigShareSheet(url: url)
            }
            .onAppear(perform: populate)
        }
    }

    private var httpSection: some View {
        Group {
            Section {
                HStack {
                    TextField("https://…", text: $url)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    envReferenceMenu(into: $url, separator: "")
                }
                .psycheSettingsFlatRow()
            } header: {
                Text(AppLocalized("Server URL"))
                    .settingsSectionHeading()
            }
            Section {
                keyValueEditor($headers, keyPlaceholder: AppLocalized("Header"),
                               valuePlaceholder: AppLocalized("Value"),
                               showEnvPicker: true)
            } header: {
                Text(AppLocalized("Custom Headers"))
                    .settingsSectionHeading()
            } footer: {
                disabledReferenceWarning(in: [url] + headers.map(\.value))
                    .settingsSectionFooter()
            }
            oauthSection
        }
    }

    @ViewBuilder
    private var oauthSection: some View {
        Section {
            Picker(AppLocalized("Authorization"), selection: $authMode) {
                ForEach(AuthMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textPrimary)
            .psycheSettingsFlatRow()
            if authMode == .oauthBrowser {
                browserAuthRows
                    .psycheSettingsFlatRow()
            }
            if authMode == .oauthStatic {
                TextField(AppLocalized("Client ID"), text: $oauthClientId)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .psycheSettingsFlatRow()
                SecureField(AppLocalized("Client Secret (optional)"), text: $oauthClientSecret)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .psycheSettingsFlatRow()
                TextField(AppLocalized("Authorization Endpoint (https://…/authorize)"), text: $oauthAuthEndpoint)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .psycheSettingsFlatRow()
                TextField(AppLocalized("Token Endpoint (https://…/token)"), text: $oauthTokenEndpoint)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .psycheSettingsFlatRow()
                TextField(AppLocalized("Scopes (space-separated)"), text: $oauthScopes)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .psycheSettingsFlatRow()
                TextField(MCPOAuthController.defaultRedirectURI, text: $oauthRedirectURI)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .psycheSettingsFlatRow()

                HStack(spacing: PsycheSpacing.sm) {
                    if isAuthorized {
                        PsycheStatusPill(
                            localized: AppLocalized("Authorized"),
                            tone: .success,
                            dotColor: PsycheColors.connectionReady
                        )
                    } else {
                        PsycheStatusPill(
                            localized: AppLocalized("Not authorized"),
                            tone: .neutral
                        )
                    }
                    Spacer()
                    if isAuthorized {
                        Button(AppLocalized("Sign Out"), role: .destructive) {
                            MCPOAuthController.signOut(server: name.trimmingCharacters(in: .whitespaces))
                            isAuthorized = false
                        }
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .buttonStyle(.borderless)
                    }
                    Button {
                        Task { await runAuthorize() }
                    } label: {
                        Group {
                            if isAuthorizing {
                                ProgressView()
                                    .tint(PsycheColors.interactivePrimaryLabel)
                            } else {
                                Text(isAuthorized ? AppLocalized("Re-authorize") : AppLocalized("Authorize…"))
                                    .font(PsycheTypography.labelMedium)
                            }
                        }
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, PsycheSpacing.md)
                        .padding(.vertical, PsycheSpacing.xsPlus)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    }
                    .disabled(isAuthorizing || !canSave || oauthClientId.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(isAuthorizing || !canSave || oauthClientId.trimmingCharacters(in: .whitespaces).isEmpty ? PsycheMotion.disabledOpacity : 1)
                    .buttonStyle(.borderless)
                }
                .psycheSettingsFlatRow()
                if let oauthError {
                    Text(oauthError)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .psycheSettingsFlatRow()
                }
            }
        } header: {
            Text("Authentication")
                .settingsSectionHeading()
        } footer: {
            if authMode == .oauthStatic {
                Text("Standard OAuth Authorization Code + PKCE with your own app credentials. Register \(MCPOAuthController.defaultRedirectURI) as the Redirect URI in your OAuth client (Google: create a \"Web application\" or \"Desktop\" client — localhost redirects are accepted). Client Secret and tokens are stored in the device Keychain only — they never sync to iCloud, so other devices authorize separately.")
                    .settingsSectionFooter()
            }
        }
    }

    /// Save first (the guest transport keys everything off the persisted server), then run the interactive
    /// flow.
    @ViewBuilder
    private var browserAuthRows: some View {
        if let outcome = pendingDiscovery {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                Label {
                    Text(AppLocalized("Ready to sign in"))
                } icon: {
                    PsycheIconView(systemName: "checkmark.shield")
                        .accessibilityHidden(true)
                }
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.statusSuccessText)
                Text(outcome.issuer)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if outcome.reusedCachedClient {
                    Text(AppLocalized("Reusing this app's existing registration."))
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
                Button {
                    Task { await continueBrowserAuthorize(outcome) }
                } label: {
                    if isAuthorizing {
                        ProgressView()
                            .tint(PsycheColors.interactivePrimaryLabel)
                    } else {
                        Text(AppLocalized("Continue"))
                            .font(PsycheTypography.labelLarge)
                    }
                }
                .disabled(isAuthorizing)
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            }
            .padding(.vertical, PsycheSpacing.xs)
        } else {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                Text(AppLocalized("Psyche will find this service's sign-in page automatically. No Client ID needed."))
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                Button {
                    Task { await runDiscovery() }
                } label: {
                    if isAuthorizing {
                        ProgressView()
                            .tint(PsycheColors.interactivePrimaryLabel)
                    } else {
                        Text(AppLocalized("Connect…"))
                            .font(PsycheTypography.labelLarge)
                    }
                }
                .disabled(isAuthorizing || url.trimmingCharacters(in: .whitespaces).isEmpty)
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            }
            .padding(.vertical, PsycheSpacing.xs)
        }
        if let discoveryNote {
            Text(discoveryNote)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }

    /// Steps 1-4: 401 -> resource metadata -> AS metadata -> DCR.
    private func runDiscovery() async {
        oauthError = nil
        discoveryNote = nil
        isAuthorizing = true
        defer { isAuthorizing = false }
        do {
            let outcome = try await MCPOAuthDiscovery.discover(
                serverURL: url.trimmingCharacters(in: .whitespaces),
                redirectURI: MCPOAuthController.defaultRedirectURI)
            pendingDiscovery = outcome
        } catch let err as MCPOAuthDiscovery.DiscoveryError {
            if case .dcrUnsupported = err {
                authMode = .oauthStatic
                discoveryNote = AppLocalized("This service does not support automatic registration. Enter its Client ID below.")
            } else {
                oauthError = err.localizedDescription
            }
        } catch {
            oauthError = error.localizedDescription
        }
    }

    /// Steps 5-10, reusing the existing authorize() wholesale - PKCE, ASWebAuthenticationSession, state
    /// check, token storage and the guest bridge all already live there.
    private func continueBrowserAuthorize(_ outcome: MCPOAuthDiscovery.Outcome) async {
        oauthError = nil
        isAuthorizing = true
        defer { isAuthorizing = false }
        oauthClientId = outcome.config.clientId
        oauthAuthEndpoint = outcome.config.authorizationEndpoint
        oauthTokenEndpoint = outcome.config.tokenEndpoint
        oauthRedirectURI = outcome.config.redirectURI ?? MCPOAuthController.defaultRedirectURI
        oauthScopes = outcome.config.scopes ?? ""
        let config = buildConfig()
        store.add(config)
        guard let oauth = config.oauth else { return }
        do {
            try await MCPOAuthController.shared.authorize(server: config.id, oauth: oauth)
            isAuthorized = true
            pendingDiscovery = nil
            discoveryNote = nil
        } catch MCPOAuthController.OAuthError.cancelled {
            discoveryNote = AppLocalized("Sign-in was not completed. You can try again.")
        } catch MCPOAuthController.OAuthError.denied {
            discoveryNote = AppLocalized("Access was not granted. You can try connecting again.")
        } catch {
            oauthError = error.localizedDescription
        }
    }

    private func runAuthorize() async {
        oauthError = nil
        isAuthorizing = true
        defer { isAuthorizing = false }
        let config = buildConfig()
        store.add(config)
        MCPOAuthController.setClientSecret(oauthClientSecret, server: config.id)
        guard let oauth = config.oauth else { return }
        do {
            try await MCPOAuthController.shared.authorize(server: config.id, oauth: oauth)
            isAuthorized = true
        } catch {
            oauthError = error.localizedDescription
        }
    }

    private var stdioSection: some View {
        Group {
            Section {
                TextField("npx", text: $command)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .psycheSettingsFlatRow()
                TextField(AppLocalized("Arguments (space-separated)"), text: $argsText)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .psycheSettingsFlatRow()
            } header: {
                Text(AppLocalized("Command"))
                    .settingsSectionHeading()
            }
            Section {
                keyValueEditor($env, keyPlaceholder: AppLocalized("Name"),
                               valuePlaceholder: AppLocalized("Value"),
                               showEnvPicker: true)
            } header: {
                Text("Environment Variables")
                    .settingsSectionHeading()
            } footer: {
                VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
                    Text("Use the braces button to insert a reference to an App environment variable as $$NAME. Its value is filled in at runtime.")
                    disabledReferenceWarning(in: env.map(\.value))
                }
                .settingsSectionFooter()
            }
            Section {
                TextField(AppLocalized("Default 60"), text: $startupTimeoutText)
                    .font(PsycheTypography.bodyLarge)
                    .monospacedDigit()
                    .foregroundStyle(PsycheColors.textPrimary)
                    .keyboardType(.numberPad)
                    .psycheSettingsFlatRow()
            } header: {
                Text("Startup timeout (seconds)")
                    .settingsSectionHeading()
            } footer: {
                Text("How long to wait for this server's first initialize. Raise it for slow-starting servers (e.g. uvx). Leave blank for the default (60s). Psyche setting, not part of the MCP protocol.")
                    .settingsSectionFooter()
            }
        }
    }

    /// Names of the App-level environment variables the user can reference.
    private var appEnvKeys: [String] {
        envVarStore.entries.map(\.key)
    }

    /// Warn when a value references a disabled variable: at runtime it expands to an empty value (the
    /// variable is not in the environment), which is easy to miss in a saved config.
    @ViewBuilder
    private func disabledReferenceWarning(in values: [String]) -> some View {
        let names = MCPEnvReferences.names(in: values).filter { disabledEnvKeys.contains($0) }
        if !names.isEmpty {
            PsycheLabel(AppLocalized("\(names.map { "$$" + $0 }.joined(separator: ", ")) refers to a disabled environment variable and resolves to an empty value."),
                        icon: .warningFilled, iconSize: 14)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.statusWarningText)
        }
    }

    /// Names whose every entry is disabled.
    private var disabledEnvKeys: Set<String> {
        let enabled = Set(envVarStore.entries.filter { envVarStore.isEnabled(id: $0.id) }.map(\.key))
        return Set(envVarStore.entries.map(\.key)).subtracting(enabled)
    }

    /// A binding to ONE row, addressed by its stable `id` rather than by its position.
    private func rowBinding(_ pairs: Binding<[KeyValue]>, id: KeyValue.ID) -> Binding<KeyValue> {
        Binding(
            get: { pairs.wrappedValue.first { $0.id == id } ?? KeyValue() },
            set: { newValue in
                guard let idx = pairs.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
                pairs.wrappedValue[idx] = newValue
            }
        )
    }

    private func keyValueEditor(_ pairs: Binding<[KeyValue]>, keyPlaceholder: String,
                                valuePlaceholder: String, showEnvPicker: Bool = false) -> some View {
        Group {
            ForEach(pairs.wrappedValue.map(\.id), id: \.self) { id in
                let pair = rowBinding(pairs, id: id)
                HStack(spacing: PsycheSpacing.sm) {
                    TextField(keyPlaceholder, text: pair.key)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Divider()
                        .overlay(PsycheColors.separator)
                    TextField(valuePlaceholder, text: pair.value)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if showEnvPicker {
                        envReferenceMenu(into: pair.value)
                    }
                    Button {
                        requestDelete(pair.wrappedValue, in: pairs)
                    } label: {
                        PsycheIconView(systemName: "minus.circle.fill")
                            .foregroundStyle(PsycheColors.statusErrorText)
                    }
                    .buttonStyle(.borderless)
                    .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard, alignment: .trailing)
                    .accessibilityLabel(Text("Delete row"))
                }
                .psycheSettingsFlatRow()
            }
            .onDelete { offsets in
                pairs.wrappedValue.remove(atOffsets: offsets)
            }
            Button {
                pairs.wrappedValue.append(KeyValue())
            } label: {
                PsycheLabel(AppLocalized("Add"), icon: .plusCircle, iconSize: 18)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textAccent)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .psycheSettingsFlatRow()
        }
        .confirmationDialog(
            Text("Delete this environment variable?"),
            isPresented: deleteConfirmBinding(for: pairs),
            titleVisibility: .visible
        ) {
            Button(AppLocalized("Delete"), role: .destructive) {
                confirmDelete(in: pairs)
            }
            Button(AppLocalized("Cancel"), role: .cancel) {
                pendingDeleteId = nil
            }
        }
    }

    /// Delete `pair` from `pairs`: immediately if blank, otherwise stage it for the confirmation dialog.
    private func requestDelete(_ pair: KeyValue, in pairs: Binding<[KeyValue]>) {
        let hasContent = !pair.key.trimmingCharacters(in: .whitespaces).isEmpty
            || !pair.value.trimmingCharacters(in: .whitespaces).isEmpty
        if hasContent {
            pendingDeleteId = pair.id
        } else {
            pairs.wrappedValue.removeAll { $0.id == pair.id }
        }
    }

    /// A presentation binding that is true only while the pending-delete row belongs to this editor's
    /// `pairs`, so the dialog fires on the right list.
    private func deleteConfirmBinding(for pairs: Binding<[KeyValue]>) -> Binding<Bool> {
        Binding(
            get: {
                guard let id = pendingDeleteId else { return false }
                return pairs.wrappedValue.contains { $0.id == id }
            },
            set: { presented in
                if !presented { pendingDeleteId = nil }
            }
        )
    }

    private func confirmDelete(in pairs: Binding<[KeyValue]>) {
        guard let id = pendingDeleteId else { return }
        pairs.wrappedValue.removeAll { $0.id == id }
        pendingDeleteId = nil
    }

    /// Per-field menu that inserts a `$$NAME` reference to an App environment variable into the target
    /// value.
    private func envReferenceMenu(into value: Binding<String>, separator: String = " ") -> some View {
        Menu {
            if appEnvKeys.isEmpty {
                Text("No App environment variables — add them in Settings → Environment Variables")
            } else {
                ForEach(appEnvKeys, id: \.self) { key in
                    if disabledEnvKeys.contains(key) {
                        Button {
                            insertEnvReference(key, into: value, separator: separator)
                        } label: {
                            PsycheLabel(AppLocalized("$$\(key) (disabled)"), icon: .nosign)
                        }
                    } else {
                        Button("$$\(key)") {
                            insertEnvReference(key, into: value, separator: separator)
                        }
                    }
                }
            }
        } label: {
            PsycheIconView(systemName: "curlybraces")
                .foregroundStyle(PsycheColors.iconSecondary)
        }
        .accessibilityLabel(Text("Insert App environment variable reference"))
    }

    /// Append the `$$KEY` reference to the field, never overwriting existing content, so the user can
    /// insert several variables in a row.
    private func insertEnvReference(_ key: String, into value: Binding<String>, separator: String = " ") {
        let reference = "$$\(key)"
        let current = value.wrappedValue
        if current.isEmpty || separator.isEmpty || current.last?.isWhitespace == true {
            value.wrappedValue = current + reference
        } else {
            value.wrappedValue = current + separator + reference
        }
    }

    private func populate() {
        guard let server, name.isEmpty, url.isEmpty, command.isEmpty else { return }
        name = server.id
        note = server.note ?? ""
        if server.isSTDIO {
            transport = .stdio
            command = server.command ?? ""
            argsText = (server.args ?? []).joined(separator: " ")
            env = (server.env ?? [:]).map { KeyValue(key: $0.key, value: $0.value) }
            startupTimeoutText = server.startupTimeoutSeconds.map(String.init) ?? ""
        } else {
            transport = .http
            url = server.url ?? ""
            headers = (server.headers ?? [:]).map { KeyValue(key: $0.key, value: $0.value) }
            if let oauth = server.oauth {
                authMode = .oauthStatic
                oauthClientId = oauth.clientId
                oauthAuthEndpoint = oauth.authorizationEndpoint
                oauthTokenEndpoint = oauth.tokenEndpoint
                oauthScopes = oauth.scopes ?? ""
                oauthRedirectURI = oauth.redirectURI ?? ""
                MCPOAuthController.importPendingSecretIfAny(server: server.id)
                oauthClientSecret = MCPOAuthController.clientSecret(server: server.id) ?? ""
                isAuthorized = MCPOAuthController.isAuthorized(server: server.id)
            }
        }
    }

    /// Build an MCPServerConfig from the form's CURRENT values, so both Save and Export reflect unsaved
    /// edits (what you see is what you copy).
    private func buildConfig() -> MCPServerConfig {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var config = MCPServerConfig(id: trimmedName, enabled: server?.enabled ?? true)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        config.note = trimmedNote.isEmpty ? nil : trimmedNote

        switch transport {
        case .http, .sse:
            config.url = url.trimmingCharacters(in: .whitespaces)
            let hdrs = dict(from: headers)
            config.headers = hdrs.isEmpty ? nil : hdrs
            if authMode == .oauthStatic {
                var oauth = MCPOAuthConfig()
                oauth.clientId = oauthClientId.trimmingCharacters(in: .whitespaces)
                oauth.authorizationEndpoint = oauthAuthEndpoint.trimmingCharacters(in: .whitespaces)
                oauth.tokenEndpoint = oauthTokenEndpoint.trimmingCharacters(in: .whitespaces)
                let scopes = oauthScopes.trimmingCharacters(in: .whitespaces)
                oauth.scopes = scopes.isEmpty ? nil : scopes
                let redirect = oauthRedirectURI.trimmingCharacters(in: .whitespaces)
                oauth.redirectURI = redirect.isEmpty ? nil : redirect
                config.oauth = oauth
            }
        case .stdio:
            config.command = command.trimmingCharacters(in: .whitespaces)
            let parsedArgs = argsText.split(separator: " ").map(String.init)
            config.args = parsedArgs.isEmpty ? nil : parsedArgs
            let envDict = dict(from: env)
            config.env = envDict.isEmpty ? nil : envDict
            let trimmedTimeout = startupTimeoutText.trimmingCharacters(in: .whitespaces)
            config.startupTimeoutSeconds = trimmedTimeout.isEmpty ? nil : Int(trimmedTimeout)
        }
        return config
    }

    private func save() {
        let config = store_addAndSyncSecret()
        _ = config
        dismiss()
    }

    /// Persist the config, keep the Keychain secret in lockstep, and refresh the guest token bridge if this
    /// server is already authorized (so an edited secret/endpoint reaches the daemon's refresh path).
    @discardableResult
    private func store_addAndSyncSecret() -> MCPServerConfig {
        let config = buildConfig()
        store.add(config)
        if authMode == .oauthStatic {
            MCPOAuthController.setClientSecret(oauthClientSecret, server: config.id)
            if let oauth = config.oauth {
                MCPOAuthController.refreshBridgeIfAuthorized(server: config.id, oauth: oauth)
            }
        }
        return config
    }

    // MARK: - Export

    /// Copy the current form's config as standard mcpServers JSON to the clipboard.
    private func copyJSON() {
        guard let json = store.exportServerJSON(buildConfig()) else { return }
        UIPasteboard.general.string = json
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedToast = false }
    }

    /// Write the config to a temp `<id>.json` file and present the share sheet.
    private func shareJSON() {
        let config = buildConfig()
        guard let json = store.exportServerJSON(config) else { return }
        let safeName = config.id.isEmpty ? "mcp-server" : config.id
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeName).json")
        do {
            try json.data(using: .utf8)?.write(to: fileURL, options: .atomic)
            shareURL = fileURL
        } catch {
            AppLogger(category: "MCPFormSheet").error("Failed to write export temp file: \(error.localizedDescription)")
        }
    }

    private func dict(from pairs: [KeyValue]) -> [String: String] {
        var out: [String: String] = [:]
        for p in pairs {
            let k = p.key.trimmingCharacters(in: .whitespaces)
            guard !k.isEmpty else { continue }
            out[k] = p.value
        }
        return out
    }
}

/// Share sheet for the exported `<id>.json` config file.
private struct MCPConfigShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let safeURL = PsycheShareSheet.sanitizedShareURL(url) ?? url
        return UIActivityViewController(activityItems: [safeURL], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// BEGIN MCPEnvReferences
/// The `$$NAME` / `$${NAME}` references in MCP config values (the in-guest transport also expands
/// `$NAME`, but only `$$` is the documented App-variable form the picker inserts), in first-seen order.
enum MCPEnvReferences {
    static func names(in values: [String]) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        let re = try! NSRegularExpression(pattern: #"\$\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"#)
        for v in values {
            let ns = v as NSString
            for m in re.matches(in: v, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: m.range(at: 1))
                if seen.insert(name).inserted { out.append(name) }
            }
        }
        return out
    }
}
// END MCPEnvReferences
