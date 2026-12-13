//
//  SettingsSheet.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  The settings screen presented from the home toolbar: its navigation
//  destinations and the top-level cards linking to every settings page.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

// MARK: - Settings Sheet

private enum SettingsDestination: Hashable {
    case providers
    case providerDetail(instanceId: String)
    case modelGroups
    case modelGroupDetail(groupId: String)
    case usage
    case skills
    // [T-ios-assistant-header-open-soul]
    case soul
    // [T-tools-master-switch]
    case tools
    case memory
    case storage
    case mountedFolders
    case sharedFolders
    case logs
    case appearance
    case background
    case about
    case permissions
    case environments
    // [T-mcp-oauth-deeplink]
    case mcpIntegrations
    case mcpServerDetail(serverId: String)
}

struct SettingsSheet: View {
    @Binding var showTerminal: Bool
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    @ObservedObject private var providers = ProviderConfigStore.shared
    @State private var soul = SoulStore.cachedMetadata
    @State private var navPath = NavigationPath()
    @State private var showFeedbackDialog = false

    var body: some View {
        NavigationStack(path: $navPath) {
            PsycheSettingsScrollPage {
                accountSection
                customizeSection
                capabilitiesSection
                dataSection
                diagnosticsSection
                feedbackSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(SettingsNavBarChromeModifier())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        toolbarIcon(.close)
                    }
                    .accessibilityLabel(Text("Close"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { navPath.append(SettingsDestination.about) } label: {
                        toolbarIcon(.info)
                    }
                    .accessibilityLabel(Text("About Psyche"))
                }
            }
            .navigationDestination(for: SettingsDestination.self) { dest in
                switch dest {
                case .providers:
                    ProviderInstancesView()
                case .providerDetail(let id):
                    ProviderInstanceDetailView(instanceId: id)
                case .modelGroups:
                    ModelGroupsView()
                case .modelGroupDetail(let id):
                    ModelGroupDetailView(groupId: id)
                case .usage:
                    UsageStatsView()
                case .skills:
                    SkillsManagementView()
                case .soul:
                    SoulSettingsView()
                case .tools:
                    ToolsSettingsView()
                case .memory:
                    MemoryManagementView()
                case .storage:
                    StorageManagementView()
                case .mountedFolders:
                    MountedFoldersSettingsView()
                case .sharedFolders:
                    SharedFoldersSettingsView()
                case .logs:
                    // Pull a one-shot tab hint from the deep link router
                    // (e.g. `?tab=config-audit`). LogManagementView clears
                    // its local state independently; the published value
                    // here is consumed once and reset to nil.
                    LogManagementView(initialTab: deepLink.pendingLogsTab ?? "logs")
                        .onAppear { deepLink.pendingLogsTab = nil }
                case .appearance:
                    AppearanceSettingsView()
                case .background:
                    EnhancedBackgroundSettingsView()
                case .about:
                    AboutView()
                case .environments:
                    EnvironmentVariablesView()
                case .permissions:
                    OffloadPermissionSettingsView()
                // [T-mcp-oauth-deeplink] Detail = the list view told to open
                // the server's edit sheet on appear; a deleted/unknown server
                // just lands on the list (no crash, sensible fallback).
                case .mcpIntegrations:
                    MCPIntegrationsView()
                case .mcpServerDetail(let serverId):
                    MCPIntegrationsView(initialEditServerId: serverId)
                }
            }
            .onAppear {
                applyPendingDeepLink()
                // Legacy flags — kept so older call sites keep working.
                if deepLink.showEnvironmentVariables {
                    navPath.append(SettingsDestination.environments)
                    deepLink.showEnvironmentVariables = false
                }
                if deepLink.showPermissions {
                    navPath.append(SettingsDestination.permissions)
                    deepLink.showPermissions = false
                }
                // Restore the user's location after a language-change rebuild.
                // AppearanceSettingsView's language picker writes this flag
                // right before flipping `appLanguage`, knowing the root
                // `.id(appLanguage)` will tear the whole tree down. ContentView
                // re-opens the sheet on re-mount; here we push back to the
                // destination so the user lands where they were, now rendered
                // in the new language.
                if let dest = UserDefaults.standard.string(forKey: "pendingSettingsReopen") {
                    UserDefaults.standard.removeObject(forKey: "pendingSettingsReopen")
                    switch dest {
                    case "appearance":
                        navPath.append(SettingsDestination.appearance)
                    default:
                        break
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
                soul = SoulStore.cachedMetadata
            }
            .onChange(of: deepLink.pendingSettingsTarget) { _ in
                applyPendingDeepLink()
            }
        }
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .appFontScale()
    }

    @ViewBuilder
    private func toolbarIcon(_ icon: PsycheIcon) -> some View {
        // Match Apple HIG standard 44pt Liquid Glass toolbar glyph proportions:
        // psyche_close spans ~56% of its 24x24 viewBox (28pt -> ~16pt optical X),
        // psyche_info spans ~83% of its 24x24 viewBox (26pt -> ~21.5pt optical circle).
        let glyphSize: CGFloat = (icon == .close) ? 28 : 26
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            PsycheIconView(icon, size: glyphSize)
                .foregroundStyle(PsycheColors.iconPrimary)
                .accessibilityHidden(true)
        } else {
            PsycheIconView(icon, size: glyphSize)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 44, height: 44)
                .background(PsycheSettingsHairline.cardFill, in: Circle())
                .overlay { Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                .contentShape(Circle())
                .accessibilityHidden(true)
        }
    }

    private var accountSection: some View {
        PsycheSettingsNovaSection {
            NavigationLink {
                SoulSettingsView()
            } label: {
                HStack(spacing: 10) {
                    SoulIconView(icon: soul.icon, size: SoulIconImage.isDataURI(soul.icon) ? 28 : 18)
                        .frame(width: 28, height: 28)
                        .background(PsycheSettingsHairline.cardFill, in: Circle())
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                        .accessibilityHidden(true)
                    Text("Soul")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    value(Text(verbatim: soul.name.isEmpty ? "Psyche" : soul.name))
                        .lineLimit(1)
                    SettingsNovaDisclosure()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Manage Providers", icon: .navProviders) {
                value(Text(providers.instances.count, format: .number))
                    .accessibilityLabel(Text("\(providers.instances.count) providers"))
            } destination: {
                ProviderInstancesView()
            }
        }
    }

    private var customizeSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Customize Psyche", subtitle: "Soul, Memory, Skills & MCP", icon: .navCustomize) {
                SoulSettingsView()
            }
        }
    }

    private var capabilitiesSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Appearance", icon: .navAppearance) {
                value(Text(appearanceLabel))
            } destination: {
                AppearanceSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Model Groups", icon: .navModelGroups) {
                ModelGroupsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Token Usage", icon: .navUsage) {
                UsageStatsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Agent Tools", icon: .navTools) {
                ToolsSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Sub Agents", icon: .navSubAgents) {
                HelperSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Skills", icon: .navSkills) {
                SkillsManagementView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Memory", icon: .navMemory) {
                MemoryManagementView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("MCP Integrations", icon: .navMcp) {
                MCPIntegrationsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Environment Variables", icon: .navEnvironment) {
                EnvironmentVariablesView()
            }
        }
    }

    private var dataSection: some View {
        PsycheSettingsNovaSection {
            if #available(iOS 17.0, *) {
                PsycheSettingsNovaNavRow("iCloud Sync", icon: .navCloudSync) {
                    CloudSyncSettingsV2View()
                }
                PsycheSettingsNovaDivider(leadingInset: 54)
            }
            PsycheSettingsNovaNavRow("Backup & Restore", icon: .navBackup) {
                BackupAndRestoreView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Storage", icon: .navStorage) {
                StorageManagementView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Shared Folders", icon: .navFiles) {
                SharedFoldersSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Mount External Folders", icon: .navStorage) {
                MountedFoldersSettingsView()
            }
        }
    }

    private var diagnosticsSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Background & Awake", icon: .sun) {
                EnhancedBackgroundSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Permissions", icon: .lock) {
                OffloadPermissionSettingsView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaNavRow("Diagnostic Logs", icon: .textAlignLeft) {
                LogManagementView()
            }
            PsycheSettingsNovaDivider(leadingInset: 54)
            PsycheSettingsNovaActionRow(
                "Linux Terminal",
                icon: .navTerminal
            ) {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    showTerminal = true
                }
            }
        }
    }

    private var feedbackSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaActionRow("Feedback", icon: .navFeedback) {
                showFeedbackDialog = true
            }
            .confirmationDialog("Feedback", isPresented: $showFeedbackDialog, titleVisibility: .visible) {
                Button("Report a Bug (GitHub)") {
                    if let url = Self.makeBugReportURL() { UIApplication.shared.open(url) }
                }
                Button("Feedback (Telegram)") {
                    if let url = URL(string: "https://t.me/+2NzhOJuzRyI1YmM1") { UIApplication.shared.open(url) }
                }
                Button("Feedback (Email)") {
                    if let url = Self.makeFeedbackEmailURL() { UIApplication.shared.open(url) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var appearanceLabel: LocalizedStringKey {
        switch appearanceMode {
        case 1: "Light"
        case 2: "Dark"
        default: "System"
        }
    }

    private func value(_ text: Text) -> some View {
        text
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .multilineTextAlignment(.trailing)
    }

    /// Translate `DeepLinkCoordinator.pendingSettingsTarget` into a
    /// NavigationStack push and clear the pending value. Called from
    /// `onAppear` (cold-start deep link) and `onChange` (deep link
    /// arriving while the sheet is already open).
    ///
    /// `.environments` keeps its existing prefill semantics — the
    /// environments view consumes `pendingEnvVarCreate` separately on
    /// appear, so we only have to navigate here.
    private func applyPendingDeepLink() {
        guard let target = deepLink.pendingSettingsTarget else { return }
        // Reset path so deep links are predictable: a deep link always
        // lands on the requested destination as the only stack entry,
        // not on top of whatever the user was browsing earlier.
        navPath = NavigationPath()
        switch target {
        case .home:
            break // already at Settings root
        case .providers:
            navPath.append(SettingsDestination.providers)
        case .providerDetail(let id):
            navPath.append(SettingsDestination.providers)
            navPath.append(SettingsDestination.providerDetail(instanceId: id))
        case .modelGroups:
            navPath.append(SettingsDestination.modelGroups)
        case .modelGroupDetail(let id):
            navPath.append(SettingsDestination.modelGroups)
            navPath.append(SettingsDestination.modelGroupDetail(groupId: id))
        case .usage:
            navPath.append(SettingsDestination.usage)
        case .skills:
            navPath.append(SettingsDestination.skills)
        case .soul:
            navPath.append(SettingsDestination.soul)
        case .tools:
            navPath.append(SettingsDestination.tools)
        case .memory:
            navPath.append(SettingsDestination.memory)
        case .storage:
            navPath.append(SettingsDestination.storage)
        case .mountedFolders:
            navPath.append(SettingsDestination.mountedFolders)
        case .sharedFolders:
            navPath.append(SettingsDestination.sharedFolders)
        case .logs:
            navPath.append(SettingsDestination.logs)
        case .appearance:
            navPath.append(SettingsDestination.appearance)
        case .background:
            navPath.append(SettingsDestination.background)
        case .about:
            navPath.append(SettingsDestination.about)
        case .permissions:
            navPath.append(SettingsDestination.permissions)
        case .environments:
            navPath.append(SettingsDestination.environments)
        case .mcpIntegrations:
            navPath.append(SettingsDestination.mcpIntegrations)
        case .mcpServerDetail(let id):
            navPath.append(SettingsDestination.mcpServerDetail(serverId: id))
        }
        deepLink.pendingSettingsTarget = nil
    }

    /// Compose the feedback mailto URL with a prefilled body that includes
    /// app version, iOS version, and a machine identifier, plus a prompt
    /// asking the user to attach a screenshot manually (mailto:// can't
    /// auto-attach). Using URLComponents so the subject and body go through
    /// proper URL encoding without hand-rolling addingPercentEncoding calls.
    fileprivate static func makeFeedbackEmailURL() -> URL? {
        let bundle = Bundle.main
        let appVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let device = machineIdentifier()

        let body = """
        Please describe your feedback:


        ---
        App Version: \(appVersion) (\(build))
        iOS Version: \(iosVersion)
        Device: \(device)

        Screenshot (optional): Please attach a screenshot if relevant.
        """

        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "54zhien@users.noreply.github.com"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Psyche Feedback"),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }

    /// Build the GitHub Issue URL with a bilingual bug-report template
    /// pre-filled with platform / OS / app / device info. SwiftUI `Link`
    /// hands the URL to UIApplication.shared.open, which routes to Safari.
    fileprivate static func makeBugReportURL() -> URL? {
        let bundle = Bundle.main
        let appVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let device = machineIdentifier()

        let body = """
        ## 📝 Problem Summary

        <!-- Briefly describe the issue you encountered -->


        ## 📱 Basic Information

        | Field | Value |
        |-------|-------|
        | Platform | iOS |
        | OS Version | iOS \(iosVersion) |
        | Psyche Version | \(appVersion) (build \(build)) |
        | Device Model | \(device) |

        ## 🔁 Steps to Reproduce

        1.
        2.
        3.

        ## ❌ Error Details

        ```
        paste error here
        ```

        ## ✅ Expected Behavior



        ## 🗂️ Additional Information

        """

        var components = URLComponents(string: "https://github.com/54zhien/Psyche/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.md"),
            URLQueryItem(name: "title", value: "[Bug] "),
            URLQueryItem(name: "body", value: body),
        ]
        return components?.url
    }

    /// Returns the hardware model identifier, e.g. "iPhone16,2".
    /// `UIDevice.current.model` returns the generic "iPhone" / "iPad" and
    /// isn't useful in a bug report, so we fall back to utsname.
    private static func machineIdentifier() -> String {
        var sys = utsname()
        uname(&sys)
        let id = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
        return id.isEmpty ? UIDevice.current.model : id
    }
}

extension View {
    /// Inset a native control or custom label inside a Nova section.
    func settingsNovaControlRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        self
            .padding(.horizontal, 18)
            .padding(.vertical, PsycheSpacing.sm)
            .font(PsycheTypography.bodyLarge)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
    }

    func settingsNovaField(_ title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.leading, 18)
                .accessibilityHidden(true)
            self
                .accessibilityLabel(Text(title))
                .foregroundStyle(PsycheColors.textPrimary)
                .padding(.horizontal, 18)
                .padding(.vertical, PsycheSpacing.sm)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .psycheSettingsCapsulePill()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Card surface for rows that still need SwiftUI's native List gestures.
    func settingsNovaListCardRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        PsycheSettingsNovaSection {
            settingsNovaControlRow(minHeight: minHeight)
        }
        .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: PsycheSpacing.lg,
                                 bottom: PsycheSpacing.xs, trailing: PsycheSpacing.lg))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    func settingsNovaFooter() -> some View {
        self
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
    }

    func settingsGroupedCanvas() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
    }

    func settingsSectionHeading() -> some View {
        self
            .font(PsycheTypography.sectionHeader)
            .foregroundStyle(PsycheColors.textSecondary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    func settingsSectionFooter() -> some View {
        self
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textTertiary)
    }

    func settingsRowActionLabel() -> some View {
        frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard, alignment: .leading)
            .contentShape(Rectangle())
    }

    func settingsRowSurface() -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(PsycheSettingsHairline.cardFill)
    }
}

struct SettingsNovaEditorActions: View {
    var title: LocalizedStringKey = "Save"
    var isSaveDisabled = false
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: PsycheSpacing.xs) {
            Button(action: save) {
                Text(title)
                    .font(PsycheTypography.titleSmall)
                    .frame(minWidth: 120, minHeight: 24)
            }
            .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            .disabled(isSaveDisabled)

            Button(role: .cancel, action: cancel) {
                Text("Cancel")
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minWidth: 88, minHeight: 44)
            }
            .buttonStyle(PsychePressableButtonStyle())
        }
        .frame(maxWidth: .infinity)
    }
}

struct SettingsNovaDisclosure: View {
    var systemImage = "chevron.forward"

    var body: some View {
        PsycheIconView(systemName: systemImage, size: 16, fallbackWeight: .semibold)
            .foregroundStyle(PsycheColors.iconDisclosure.opacity(0.75))
            .accessibilityHidden(true)
    }
}

private struct SettingsNavBarChromeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            // Native transparent bar so `.scrollEdgeEffectStyle(.soft, for: .top)` and circular
            // Liquid Glass toolbar items render without an opaque background box.
            content
        } else {
            content
                .toolbarBackground(PsycheColors.bgCanvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

struct SettingsNovaPickerLabel: View {
    let title: LocalizedStringKey
    let value: Text

    var body: some View {
        PsycheSettingsNovaRowContent(title: title, subtitle: nil, systemImage: nil, tint: nil, showsDisclosure: false) {
            value
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.trailing)
            SettingsNovaDisclosure(systemImage: "chevron.up.chevron.down")
        }
    }
}

struct SettingsNovaRowMenu<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu(content: actions) {
            PsycheIconView(.ellipsis, size: 23)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
    }
}

struct SettingsIconLabel: View {
    let title: Text
    let systemImage: String
    var tint: PsycheCategoryTint? = nil

    var body: some View {
        Label {
            title
        } icon: {
            PsycheIconView(systemName: systemImage, size: 24)
                .foregroundStyle(tint == .red ? PsycheColors.statusErrorText : PsycheColors.iconPrimary)
        }
    }
}

#Preview {
    ContentView()
}
