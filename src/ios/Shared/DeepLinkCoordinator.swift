import SwiftUI

/// Settings sub-screens reachable via `psyche://settings/<path>`.
enum SettingsDeepLinkTarget: Equatable {
    case home
    case providers
    case providerDetail(instanceId: String)
    case modelGroups
    case modelGroupDetail(groupId: String)
    case usage
    case skills
    /// Soul settings (SOUL.md identity: name, style, personality body).
    case soul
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
    /// MCP Integrations list / a specific server's edit form (where the Authorize button lives).
    case mcpIntegrations
    case mcpServerDetail(serverId: String)
}

@MainActor
final class DeepLinkCoordinator: ObservableObject {
    static let shared = DeepLinkCoordinator()

    struct EnvVarCreate {
        let key: String
        let value: String
        let note: String

        init(key: String, value: String, note: String = "") {
            self.key = key
            self.value = value
            self.note = note
        }
    }

    /// Drives the legacy environments-with-prefill flow.
    @Published var pendingEnvVarCreate: EnvVarCreate?

    /// When non-nil, ContentView opens the SettingsSheet (if not already open) and SettingsSheet navigates
    /// its NavigationStack to the matching destination, then clears this back to nil.
    @Published var pendingSettingsTarget: SettingsDeepLinkTarget?

    /// Open the dedicated Rootfs Management sheet (separate from the SettingsSheet on iOS -
    /// RootfsManagementView is presented via the `activeToolSheet = .rootfsManagement` path).
    @Published var pendingRootfsManagement: Bool = false

    /// Switch to a specific session.
    @Published var pendingSessionId: String?

    /// When `pendingSettingsTarget == .logs`, this carries the optional `tab` query parameter from
    /// `psyche://settings/logs?
    @Published var pendingLogsTab: String?

    /// Parsed `focus=…` directives from a settings deep-link, keyed by config key.
    @Published var pendingFocus: [String: Bool?] = [:]

    /// Parse a raw `focus` query value (`"a:true,b,c:false"`) into directives and store them.
    func setFocus(rawQueryValue: String?) {
        guard let raw = rawQueryValue, !raw.isEmpty else { pendingFocus = [:]; return }
        var parsed: [String: Bool?] = [:]
        for token in raw.split(separator: ",") {
            let parts = token.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let key = parts.first, !key.isEmpty else { continue }
            if parts.count == 2 {
                switch parts[1].lowercased() {
                case "true", "1":  parsed[key] = .some(true)
                case "false", "0": parsed[key] = .some(false)
                default:           parsed[key] = .some(nil)
                }
            } else {
                parsed[key] = .some(nil)
            }
        }
        pendingFocus = parsed
    }

    /// Snapshot the pending focus directives and clear them (one-shot consume).
    func consumeFocus() -> [String: Bool?] {
        let snapshot = pendingFocus
        pendingFocus = [:]
        return snapshot
    }

    /// Decide whether a row keyed by `key` should show the focus border given its current boolean value,
    /// per the directives in `focus` (a snapshot from `consumeFocus()`).
    static func shouldFocus(_ key: String, current: Bool, in focus: [String: Bool?]) -> Bool {
        guard let expected = focus[key] else { return false }
        guard let expected else { return true }
        return current != expected
    }

    @Published var showAlarmList = false
    @Published var showTerminal = false
    @Published var terminalInitCommand: String?

    // MARK: - Legacy flags (retained for binding compatibility)

    /// Legacy: tracked by SettingsSheet.onAppear to push the env-vars destination.
    @Published var showEnvironmentVariables = false

    /// Legacy permissions flag - same story as `showEnvironmentVariables`.
    @Published var showPermissions = false
}
