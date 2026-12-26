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
    case models
    case usage
    case skills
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

struct SettingsSheet<Actions: View>: View {
    @Binding var showTerminal: Bool
    @ObservedObject var browserPool: BrowserTabPool
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage(TerminalEntry.unlockedKey) private var terminalUnlocked = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    @ObservedObject private var providers = ProviderConfigStore.shared
    @Binding var navPath: NavigationPath
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        PsycheSettingsScrollPage(showsGoldBackdrop: true) {
            everydaySection
            modelSection
            privacySection
            dataSection
            systemSection
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
        .modifier(HomeSettingsChrome())
        .modifier(SettingsNavBarChromeModifier())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("About Psyche") { navPath.append(SettingsDestination.about) }
                    actions()
                } label: {
                    toolbarIcon("ellipsis")
                }
                .accessibilityLabel(Text("More"))
            }
        }
        .navigationDestination(for: SettingsDestination.self) { dest in
            Group {
                switch dest {
                case .providers:
                    ProviderInstancesView()
                case .providerDetail(let id):
                    ProviderInstanceDetailView(instanceId: id)
                case .models:
                    ModelSettingsView()
                case .usage:
                    UsageStatsView()
                case .skills:
                    SkillsManagementView()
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
            .environment(\.psycheSettingsShowsLeadingIcons, false)
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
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
        .onChange(of: deepLink.pendingSettingsTarget) { _ in
            applyPendingDeepLink()
        }
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .appFontScale()
    }

    @ViewBuilder
    private func toolbarIcon(_ systemName: String) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            PsycheIconView(systemName: systemName, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .accessibilityHidden(true)
        } else {
            PsycheIconView(systemName: systemName, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 44, height: 44)
                .background(PsycheSettingsHairline.cardFill, in: Circle())
                .overlay { Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                .contentShape(Circle())
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var modelSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Manage Providers", icon: .navProviders) {
                value(Text(providers.instances.count, format: .number))
                    .accessibilityLabel(Text("\(providers.instances.count) providers"))
            } destination: {
                ProviderInstancesView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Models", icon: .cpu) {
                ModelSettingsView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Custom", icon: .sliders) {
                CustomSettingsView()
            }
        }
    }

    @ViewBuilder
    private var everydaySection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("General", icon: .settings) {
                AppearanceSettingsView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Voice", systemImage: "waveform") {
                VoiceSettingsView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Background & Awake", icon: .sun) {
                EnhancedBackgroundSettingsView()
            }
        }
    }

    private var privacySection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Face ID Protection", systemImage: "faceid") {
                FaceIDProtectionSettingsView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Permissions", icon: .shieldCheck) {
                OffloadPermissionSettingsView()
            }
        }
    }

    @ViewBuilder
    private var dataSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Storage", icon: .navStorage) {
                StorageManagementView()
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Data Management", systemImage: "database.cog") {
                DataManagementSettingsView()
            }
        }
    }

    private var systemSection: some View {
        PsycheSettingsNovaSection {
            PsycheSettingsNovaNavRow("Browser Settings", systemImage: "globe.badge.gearshape") {
                BrowserManagementView(pool: browserPool)
            }
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaNavRow("Rootfs Management", systemImage: "folder.tree") {
                RootfsManagementView()
            }
            if terminalUnlocked {
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaActionRow("Linux Terminal", icon: .navTerminal) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showTerminal = true
                    }
                }
            }
        }
    }

    private func value(_ text: Text) -> some View {
        text
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textPrimary)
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
        navPath = NavigationPath([HomeNavRoute.settings])
        switch target {
        case .home:
            break // already at Settings root
        case .providers:
            navPath.append(SettingsDestination.providers)
        case .providerDetail(let id):
            navPath.append(SettingsDestination.providers)
            navPath.append(SettingsDestination.providerDetail(instanceId: id))
        case .models:
            navPath.append(SettingsDestination.models)
        case .usage:
            navPath.append(SettingsDestination.usage)
        case .skills:
            navPath.append(SettingsDestination.skills)
        case .soul:
            break // Pure Bot Mode: global Soul settings removed; land cleanly on Settings root.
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
}

private struct CustomSettingsView: View {
    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection("Plugins") {
                PsycheSettingsNovaNavRow("MCP Integrations", icon: .navMcp, tint: .green) {
                    MCPIntegrationsView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Skills", icon: .navSkills, tint: .purple) {
                    SkillsManagementView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Agent Tools", icon: .navTools, tint: .blue) {
                    ToolsSettingsView()
                }
            }

            PsycheSettingsNovaSection("Memory") {
                PsycheSettingsNovaNavRow("Global Shared Memory", icon: .navMemory, tint: .orange) {
                    MemoryManagementView()
                }
            }

            PsycheSettingsNovaSection("Bot Setup") {
                PsycheSettingsNovaNavRow("Sub Agents", icon: .navSubAgents, tint: .blue) {
                    HelperSettingsView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Scheduled tasks", systemImage: "calendar", tint: .orange) {
                    ScheduledTaskListView()
                }
            }

            PsycheSettingsNovaSection("Advanced") {
                PsycheSettingsNovaNavRow("Token Usage", icon: .navUsage, tint: .blue) {
                    UsageStatsView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Environment Variables", icon: .navEnvironment, tint: .purple) {
                    EnvironmentVariablesView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Bot API", systemImage: "bot.api", tint: .green) {
                    BotAPISettingsView()
                }
            }
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .navigationTitle("Custom")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DataManagementSettingsView: View {
    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection {
                if #available(iOS 17.0, *) {
                    PsycheSettingsNovaNavRow("iCloud Sync", icon: .navCloudSync, tint: .blue) {
                        CloudSyncSettingsV2View()
                    }
                    PsycheSettingsNovaDivider()
                }
                PsycheSettingsNovaNavRow("Backup & Restore", icon: .navBackup, tint: .green) {
                    BackupAndRestoreView()
                }
            }

            PsycheSettingsNovaSection {
                PsycheSettingsNovaNavRow("Shared Folders", icon: .folderShared, tint: .orange) {
                    SharedFoldersSettingsView()
                }
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaNavRow("Mount External Folders", systemImage: "folder.external", tint: .purple) {
                    MountedFoldersSettingsView()
                }
            }

            PsycheSettingsNovaSection {
                PsycheSettingsNovaNavRow("Diagnostic Logs", systemImage: "diagnostic.logs", tint: .neutral) {
                    LogManagementView()
                }
            }
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .navigationTitle("Data Management")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    /// Inset a native control or custom label inside a flat Nova settings section.
    func settingsNovaControlRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        self
            .padding(.vertical, PsycheSpacing.sm)
            .font(PsycheTypography.bodyLarge)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
    }

    func settingsNovaField(_ title: LocalizedStringKey) -> some View {
        PsycheSettingsCardGroup(title: Text(title)) {
            self
                .accessibilityLabel(Text(title))
                .foregroundStyle(PsycheColors.textPrimary)
                .settingsNovaCardRow()
        }
    }

    func settingsNovaHeading() -> some View {
        self
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textSecondary)
            .textCase(nil)
            .padding(.horizontal, PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    /// A standalone outlined control inside a settings scroll page.
    func settingsNovaCardRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        settingsNovaControlRow(minHeight: minHeight)
            .padding(.horizontal, PsycheSpacing.lg)
            .psycheSettingsCapsulePill()
    }

    /// Outlined rounded row for pages that still need SwiftUI's native List gestures.
    func settingsNovaListCardRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        settingsNovaControlRow(minHeight: minHeight)
            .settingsOutlinedListRows(verticalInset: PsycheSpacing.xs)
    }

    /// Apply list traits directly to sections containing native text fields,
    /// swipe actions and navigation links. Each child keeps its own row.
    func settingsOutlinedListRows(verticalInset: CGFloat = PsycheSpacing.lg) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheSettingsHairline.capsuleRadius, style: .continuous)
        return self
            .listRowInsets(EdgeInsets(top: verticalInset, leading: 2 * PsycheSpacing.lg,
                                     bottom: verticalInset, trailing: 2 * PsycheSpacing.lg))
            .listRowSeparator(.hidden)
            .listRowBackground(
                shape
                    .fill(PsycheSettingsHairline.cardFill)
                    .overlay {
                        shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                    }
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.xs)
                    .allowsHitTesting(false)
            )
    }

    func settingsNovaFooter() -> some View {
        self
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Canvas for Settings-owned List pages; row capsules come from `settingsNovaListCardRow()`.
    func psycheSettingsFlatListCanvas() -> some View {
        // Plain lists pin Section headers underneath the navigation bar.
        // Grouped sections scroll away while the outlined rows retain their insets.
        self
            .listStyle(.grouped)
            .listSectionSeparator(.hidden)
            .modifier(SettingsListSectionSpacing())
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
    }

    func psycheSettingsFlatRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        self
            .padding(.top, top)
            .padding(.bottom, bottom)
            .settingsNovaListCardRow()
    }

    func settingsGroupedCanvas() -> some View {
        psycheSettingsFlatListCanvas()
    }

    /// Plain List chooses a different system inset on different devices.
    /// Specify the outer inset explicitly and share the inner guide with ScrollView.
    func settingsSectionHeading() -> some View {
        settingsNovaHeading()
            .listRowInsets(EdgeInsets(top: PsycheSpacing.md, leading: PsycheSpacing.lg,
                                      bottom: PsycheSpacing.xs, trailing: PsycheSpacing.lg))
            .listRowSeparator(.hidden)
    }

    func settingsSectionFooter() -> some View {
        settingsNovaFooter()
            .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: PsycheSpacing.lg,
                                      bottom: PsycheSpacing.sm, trailing: PsycheSpacing.lg))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct SettingsListSectionSpacing: ViewModifier {
    @Environment(\.psycheSettingsSectionGap) private var sectionGap

    @ViewBuilder
    func body(content: Content) -> some View {
        if let sectionGap {
            if #available(iOS 17.0, *) {
                // List card backgrounds already leave 4 pt above and below.
                content
                    .environment(\.defaultMinListHeaderHeight, 0)
                    .listSectionSpacing(sectionGap - 2 * PsycheSpacing.xs)
            } else {
                content.environment(\.defaultMinListHeaderHeight, PsycheSpacing.md)
            }
        } else {
            content.environment(\.defaultMinListHeaderHeight, 0)
        }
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
        PsycheIconView(systemName: systemImage, size: 16)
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

/// Only the selected value participates in the system menu's glass transition.
/// The title is a sibling, so opening the menu cannot resize or lift it.
struct SettingsMenuPicker<Selection: Hashable, Options: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let value: Text
    let selection: Binding<Selection>
    @ViewBuilder let options: () -> Options

    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, value: Text, selection: Binding<Selection>,
         @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.selection = selection
        self.options = options
    }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PsycheSpacing.xs))
            : AnyLayout(HStackLayout(spacing: PsycheSpacing.sm))
        layout {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .layoutPriority(1)
            .accessibilityHidden(true)
            if !stacked { Spacer(minLength: 0) }
            Menu {
                Picker(title, selection: selection, content: options)
                    .labelsHidden()
            } label: {
                HStack(spacing: PsycheSpacing.xs) {
                    value.lineLimit(2).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: subtitle != nil, vertical: true)
                    SettingsNovaDisclosure(systemImage: "chevron.up.chevron.down")
                }
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .accessibilityLabel(Text(title))
            .accessibilityValue(value)
            .accessibilityHint(Text(subtitle ?? ""))
        }
        .font(PsycheTypography.bodyLarge)
        .foregroundStyle(PsycheColors.textPrimary)
        .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.settingsRow, alignment: .leading)
    }
}

struct SettingsNovaRowMenu<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu(content: actions) {
            PsycheIconView(.ellipsis, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
    }
}

#Preview {
    ContentView()
}
