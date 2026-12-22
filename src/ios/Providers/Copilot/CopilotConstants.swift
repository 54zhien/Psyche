import Foundation

/// Every tunable of the GitHub Copilot integration in one place - the client id, the editor/plugin
/// version strings and the endpoints.
enum CopilotConstants {

    // MARK: - Kill switch

    /// Local off switch.
    static let enabledDefaultsKey = "copilotProviderEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey)
    }

    /// Deliberately no setter, and nothing reads `isEnabled` any more.

    // MARK: - First-use reminder (retired)

    /// Marked whether the one-time "this is unofficial" banner had been shown before a Copilot request.
    private static let firstUseNoticeShownKey = "copilotFirstUseNoticeShown"

    /// The first-use chat banner was removed, so nothing consumes this any more.

    // MARK: - Sign-in consent

    /// Whether the user has accepted the unofficial-access notice.
    private static let signInConsentAcceptedKey = "copilotSignInConsentAccepted"

    static var hasAcceptedSignInConsent: Bool {
        UserDefaults.standard.bool(forKey: signInConsentAcceptedKey)
    }

    static func recordSignInConsent() {
        UserDefaults.standard.set(true, forKey: signInConsentAcceptedKey)
    }

    // MARK: - OAuth device flow (RFC 8628)

    /// GitHub OAuth app client id.
    static let clientId = "Iv1.b507a08c87ecfe98"

    /// `read:user` is the minimum that yields a token the Copilot token endpoint accepts; nothing here
    /// needs repo or org access.
    static let scope = "read:user"

    static let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    static let accessTokenURL = URL(string: "https://github.com/login/oauth/access_token")!

    // MARK: - Copilot session token + API

    /// Exchanges the long-lived GitHub token for a short-lived Copilot token.
    static let sessionTokenURL = URL(string: "https://api.github.com/copilot_internal/v2/token")!

    /// Chat/models host.
    static let apiBaseURL = "https://api.githubcopilot.com"

    // MARK: - Version identifiers

    /// The editor identity Copilot expects.
    static let editorVersion = "vscode/1.104.0"
    static let editorPluginVersion = "copilot-chat/0.31.0"
    static let userAgent = "GitHubCopilotChat/0.31.0"
    static let apiVersion = "2025-04-01"
    static let integrationId = "vscode-chat"

    // MARK: - Headers

    /// Headers every Copilot API call carries.
    static var baseHeaders: [String: String] {
        [
            "Editor-Version": editorVersion,
            "Editor-Plugin-Version": editorPluginVersion,
            "User-Agent": userAgent,
            "Copilot-Integration-Id": integrationId,
            "X-GitHub-Api-Version": apiVersion,
            "Openai-Intent": "conversation-panel",
        ]
    }

    /// Per-request headers.
    static func requestHeaders(isAgentTurn: Bool, hasImages: Bool) -> [String: String] {
        var h: [String: String] = [:]
        h["X-Initiator"] = isAgentTurn ? "agent" : "user"
        h["X-Request-Id"] = UUID().uuidString
        if hasImages { h["Copilot-Vision-Request"] = "true" }
        return h
    }

    /// Derive the per-request headers from the outgoing body.
    static func perRequestHeaders(forBody body: [String: Any]) -> [String: String] {
        let messages = (body["messages"] as? [[String: Any]])
            ?? (body["input"] as? [[String: Any]])
            ?? []

        let isAgentTurn = (messages.last?["role"] as? String) == "tool"

        let hasImages = messages.contains { msg in
            guard let parts = msg["content"] as? [[String: Any]] else { return false }
            return parts.contains { part in
                let t = part["type"] as? String
                return t == "image_url" || t == "input_image"
            }
        }

        return requestHeaders(isAgentTurn: isAgentTurn, hasImages: hasImages)
    }
}
