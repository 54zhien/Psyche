import Foundation

private let deepLinkLog = AppLogger(category: "DeepLink")

extension Notification.Name {
    /// Posted by `DeepLinkRouter` when `psyche://open?
    static let openWebAppDeepLink = Notification.Name("openWebAppDeepLink")
}

/// Parses `psyche://` URLs into navigation actions and dispatches them
/// to the relevant coordinator.
///
/// Supported URLs:
///   psyche://share
///   psyche://views/alarm
///   psyche://open_terminal[?init_command=…]
///   psyche://open?session=<sid>&path=<scope-prefixed-path>  (psyche.app launcher round-trip)
///   psyche://session/<id>      (legacy singular alias)
///   psyche://sessions/<id>     (canonical — matches psyche-sessions-cli)
///   psyche://settings
///   psyche://settings/providers[/<instanceId>]
///   psyche://settings/model-groups[/<groupId>]   (alias: model_groups)
///   psyche://settings/usage                      (alias: usage-stats, usage_stats)
///   psyche://settings/skills
///   psyche://settings/memory
///   psyche://settings/storage
///   psyche://settings/mount-external             (alias: mount_external, mounts, mounted-folders, mounted_folders)
///   psyche://settings/shared-folders             (alias: shared_folders)
///   psyche://settings/logs
///   psyche://settings/appearance
///   psyche://settings/background
///   psyche://settings/about
///   psyche://settings/permissions
///   psyche://settings/environments[?create_key=…&create_value=…&create_note=…]
///   psyche://settings/rootfs                     (alias: mirrors, rootfs-management, rootfs_management)
///
/// Unknown settings paths fall back to the Settings home rather than
/// failing — same as Android — so an LLM-generated link can never
/// strand the user.
enum DeepLinkRouter {

    @MainActor
    static func handle(url: URL, shareCoordinator: ShareCoordinator) {
        guard url.scheme == "psyche", let host = url.host else {
            deepLinkLog.info("ignored — non-psyche or missing host: \(url.absoluteString)")
            return
        }
        let coord = DeepLinkCoordinator.shared

        switch host {
        case "share":
            shareCoordinator.raisePendingShare()

        case "views":
            if url.path == "/alarm" {
                coord.showAlarmList = true
            }

        case "open_terminal":
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            coord.terminalInitCommand = components?.queryItems?.first(where: { $0.name == "init_command" })?.value
            coord.showTerminal = true

        case "open":
            handleWebAppLauncherReturn(url: url)

        case "session", "sessions":
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty else {
                deepLinkLog.info("\(host) URL missing id: \(url.absoluteString)")
                return
            }
            NotificationCenter.default.post(
                name: .openSessionFromIntent,
                object: nil,
                userInfo: ["sessionId": id]
            )

        case "settings":
            handleSettings(url: url, coord: coord)

        default:
            deepLinkLog.info("unknown host '\(host)': \(url.absoluteString)")
        }
    }

    // MARK: - Settings sub-router

    @MainActor
    private static func handleSettings(url: URL, coord: DeepLinkCoordinator) {
        let segments = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        guard let head = segments.first else {
            coord.pendingSettingsTarget = .home
            return
        }
        let arg = segments.count > 1 ? segments[1] : nil
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        switch head {
        case "providers":
            coord.pendingSettingsTarget = (arg?.isEmpty == false)
                ? .providerDetail(instanceId: arg!)
                : .providers

        case "model-groups", "model_groups":
            coord.pendingSettingsTarget = (arg?.isEmpty == false)
                ? .modelGroupDetail(groupId: arg!)
                : .modelGroups

        case "usage", "usage-stats", "usage_stats":
            coord.pendingSettingsTarget = .usage

        case "skills":
            coord.pendingSettingsTarget = .skills

        case "soul":
            coord.pendingSettingsTarget = .soul

        case "tools":
            coord.pendingSettingsTarget = .tools

        case "mcp-servers", "mcp_servers", "mcp":
            coord.pendingSettingsTarget = (arg?.isEmpty == false)
                ? .mcpServerDetail(serverId: arg!)
                : .mcpIntegrations

        case "memory":
            coord.pendingSettingsTarget = .memory

        case "storage":
            coord.pendingSettingsTarget = .storage

        case "mount-external", "mount_external", "mounts",
             "mounted-folders", "mounted_folders":
            coord.pendingSettingsTarget = .mountedFolders

        case "shared-folders", "shared_folders":
            coord.pendingSettingsTarget = .sharedFolders

        case "logs":
            coord.pendingLogsTab = components?.queryItems?
                .first(where: { $0.name == "tab" })?.value
            coord.pendingSettingsTarget = .logs

        case "appearance":
            coord.pendingSettingsTarget = .appearance

        case "background":
            coord.setFocus(rawQueryValue: components?.queryItems?
                .first(where: { $0.name == "focus" })?.value)
            coord.pendingSettingsTarget = .background

        case "about":
            coord.pendingSettingsTarget = .about

        case "permissions":
            coord.pendingSettingsTarget = .permissions

        case "environments":
            let key = components?.queryItems?.first(where: { $0.name == "create_key" })?.value
            if let key, !key.isEmpty {
                let value = components?.queryItems?.first(where: { $0.name == "create_value" })?.value ?? ""
                let note = components?.queryItems?.first(where: { $0.name == "create_note" })?.value ?? ""
                coord.pendingEnvVarCreate = .init(key: key, value: value, note: note)
            }
            coord.pendingSettingsTarget = .environments

        case "rootfs", "rootfs-management", "rootfs_management",
             "mirrors":
            coord.pendingRootfsManagement = true

        default:
            deepLinkLog.info("unknown settings path '\(head)' — falling back to Settings home")
            coord.pendingSettingsTarget = .home
        }
    }

    // MARK: - psyche.app launcher round-trip

    /// Parses a `psyche://open?
    @MainActor
    private static func handleWebAppLauncherReturn(url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let session = components?.queryItems?.first(where: { $0.name == "session" })?.value
        guard let rawPath = components?.queryItems?.first(where: { $0.name == "path" })?.value,
              !rawPath.isEmpty else {
            deepLinkLog.warning("psyche://open missing path")
            return
        }

        let scope: WebAppPathScope
        let ctx: String?
        let htmlPath: String

        if rawPath.hasPrefix("attachments/") {
            guard let sid = session, !sid.isEmpty else {
                deepLinkLog.warning("psyche://open path=attachments/… missing session")
                return
            }
            scope = .sessionAttachment
            ctx = sid
            htmlPath = String(rawPath.dropFirst("attachments/".count))
        } else if rawPath.hasPrefix("workspace/") {
            guard let sid = session, !sid.isEmpty else {
                deepLinkLog.warning("psyche://open path=workspace/… missing session")
                return
            }
            scope = .sessionWorkspace
            ctx = sid
            htmlPath = String(rawPath.dropFirst("workspace/".count))
        } else if rawPath.hasPrefix("shared:") {
            scope = .shared
            ctx = nil
            htmlPath = String(rawPath.dropFirst("shared:".count))
        } else if rawPath.hasPrefix("mount:") {
            let rest = rawPath.dropFirst("mount:".count)
            guard let slash = rest.firstIndex(of: "/") else {
                deepLinkLog.warning("psyche://open path=mount:… missing /<rest>")
                return
            }
            scope = .mount
            ctx = String(rest[..<slash])
            htmlPath = String(rest[rest.index(after: slash)...])
        } else {
            deepLinkLog.warning("psyche://open unknown path prefix in \(rawPath)")
            return
        }

        let title = url.fragment.flatMap { $0.removingPercentEncoding } ?? ""
        let shortcut = WebAppShortcut(
            id: UUID().uuidString,
            htmlPath: htmlPath,
            pathScope: scope,
            scopeContext: ctx,
            title: title,
            iconRef: .preset("globe"),
            iconCachePath: nil,
            createdAt: Date(),
            sourceSessionId: (scope == .sessionAttachment || scope == .sessionWorkspace) ? ctx : nil
        )

        deepLinkLog.info("psyche://open scope=\(scope.rawValue) ctx=\(ctx ?? "nil") htmlPath=\(htmlPath)")
        NotificationCenter.default.post(name: .dismissAllImmersivePresentations, object: nil)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            NotificationCenter.default.post(
                name: .openWebAppDeepLink,
                object: nil,
                userInfo: ["shortcut": shortcut]
            )
        }
    }
}
