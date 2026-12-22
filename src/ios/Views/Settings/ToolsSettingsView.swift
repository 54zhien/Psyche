import SwiftUI
import UserNotifications

enum AgentToolSwitch: String, CaseIterable {
    case browser = "agent.tools.browser.enabled"
    case agents = "agent.tools.agents.enabled"
    /// Default ON.
    case userAsk = "agent.tools.userAsk.enabled"

    var key: String { rawValue }

    /// Both default ON.
    var defaultValue: Bool {
        switch self {
        case .browser: return true
        case .agents: return true
        case .userAsk: return UserAskSettings.defaultEnabled
        }
    }

    /// Nonisolated so the shell / CLI bridges can read it off the main actor.
    nonisolated var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: key) as? Bool) ?? defaultValue
    }

    /// The switch governing a tool name; nil = always available.
    nonisolated static func governing(_ toolName: String) -> AgentToolSwitch? {
        switch toolName {
        case "browser_use": return .browser
        case SubAgentDefinition.toolName: return .agents
        case UserAskTool.name: return .userAsk
        default: return nil
        }
    }

    nonisolated static func isToolEnabled(_ toolName: String) -> Bool {
        governing(toolName)?.isEnabled ?? true
    }

    // MARK: Migration from the single master switch (cdbfd4f75)

    private static let migrationKey = "agent.tools.granular.v1.migrated"
    /// The one-round master switch that gated browser_use + delegate_task.
    static let legacyMasterKey = "agent.tools.enabled"

    /// Carry the user's earlier choice forward, once.
    static func migrateLegacyIfNeeded() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: migrationKey) else { return }
        d.set(true, forKey: migrationKey)
        guard d.object(forKey: AgentToolSwitch.agents.key) == nil else { return }
        if let master = d.object(forKey: legacyMasterKey) as? Bool {
            d.set(master, forKey: AgentToolSwitch.agents.key)
        } else if let helpers = d.object(forKey: HelperSettingsView.legacyEnabledKey) as? Bool, !helpers {
            d.set(false, forKey: AgentToolSwitch.agents.key)
        }
    }
}

struct ToolsSettingsView: View {
    @AppStorage(AgentToolSwitch.browser.key) private var browserEnabled: Bool = AgentToolSwitch.browser.defaultValue
    // [T-user-ask]
    @AppStorage(UserAskSettings.enabledKey) private var userAskEnabled: Bool = UserAskSettings.defaultEnabled
    @AppStorage(UserAskSettings.timeoutMinutesKey) private var userAskTimeout: Int = UserAskSettings.defaultTimeoutMinutes
    @AppStorage(UserAskSettings.notifyInBackgroundKey) private var userAskNotify: Bool = UserAskSettings.defaultNotifyInBackground
    @State private var notificationsDenied = false

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection(
                footer: "Browse the web in the in-app browser: open pages, read them, click and type. Stable and on by default. When off, the tool is removed from every conversation — the model does not see it at all."
            ) {
                toolRow(AppLocalized("Browser Use"), tool: "browser_use", isOn: $browserEnabled)
                    .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
            }
            userAskSections
        }
        .navigationTitle(AppLocalized("Agent Tools"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationsDenied = status == .denied
        }
    }

    // MARK: - [T-user-ask] User interaction

    private var userAskSections: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection(
                footer: "Lets the assistant ask you to choose between options, or to confirm a risky action before doing it, on a card in the chat. Only in chats you are in — never for sub agents, Shortcuts or scheduled tasks. When off, the assistant decides for itself and does not take risky actions without your go-ahead."
            ) {
                toolRow(AppLocalized("User Interaction"), tool: "user_ask", isOn: $userAskEnabled)
                    .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                userAskControls
            }
            if userAskEnabled && userAskNotify && notificationsDenied {
                Text(AppLocalized("Notifications are off for Psyche in iOS Settings — questions will only show when you open the app."))
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .settingsNovaFooter()
            }
        }
    }

    @ViewBuilder
    private var userAskControls: some View {
        if userAskEnabled {
            VStack(spacing: 0) {
                PsycheSettingsNovaDivider()
                HStack {
                    Text(AppLocalized("Wait for an answer")).padding(.leading, Self.subRowIndent)
                    Spacer(minLength: PsycheSpacing.sm)
                    Picker("", selection: $userAskTimeout) {
                        ForEach(UserAskSettings.timeoutChoices, id: \.self) { m in
                            Text(m == 0 ? AppLocalized("Indefinitely") : AppLocalized("\(m) min")).tag(m)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(PsycheColors.textSecondary)
                }
                .settingsNovaControlRow()
                PsycheSettingsNovaDivider()
                Toggle(isOn: $userAskNotify) {
                    Text(AppLocalized("Notify when in the background")).padding(.leading, Self.subRowIndent)
                }
                .tint(.green)
                .settingsNovaControlRow()
            }
        }
    }

    /// The wait and notification options are subordinate to the interaction switch.
    static let toolIconColumn = PsycheMetrics.Sidebar.iconSize
    static let toolIconSpacing = PsycheSpacing.smPlus
    static let subRowIndent: CGFloat = toolIconColumn + toolIconSpacing

    private func toolRow(_ title: String, tool: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PsycheTypography.bodyLarge)
                Text(tool).font(PsycheTypography.code).foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .tint(.green)
    }
}

extension AIChatViewModel {
    /// Per-tool gate (Settings › Tools).
    nonisolated static func toolEnabled(_ sw: AgentToolSwitch) -> Bool { sw.isEnabled }

    /// The refusal a stale call gets if a request built before the switch flipped still names a gated tool.
    static let toolsDisabledMessage =
        "This tool is turned off in the app's settings. Tell the user they can enable it there; do not retry."
}
