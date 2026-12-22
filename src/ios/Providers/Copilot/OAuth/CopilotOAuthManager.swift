import Foundation

/// Persisted Copilot credentials for one provider instance.
struct CopilotTokenStorage: Codable {
    var githubToken: String
    var sessionToken: String?
    /// Unix seconds, from the exchange response's `expires_at`.
    var sessionExpiresAt: TimeInterval?
}

/// GitHub Copilot sign-in and token lifecycle.
@MainActor
final class CopilotOAuthManager: ObservableObject {
    static let shared = CopilotOAuthManager()
    private init() {}

    private let logger = AppLogger(category: "CopilotOAuth")

    /// Mint a new session token this many seconds before the old one lapses.
    private let sessionBuffer: TimeInterval = 60

    enum CopilotError: LocalizedError {
        case notAuthenticated
        case deviceFlow(String)
        case sessionExchange(String)

        var errorDescription: String? {
            switch self {
            case .notAuthenticated:
                return AppLocalized("Sign in to GitHub Copilot first.")
            case .deviceFlow(let m): return m
            case .sessionExchange(let m): return m
            }
        }
    }

    // MARK: - Status

    func isAuthenticated(instanceId: String) -> Bool {
        ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: CopilotTokenStorage.self)?.githubToken.isEmpty == false
    }

    func logout(instanceId: String) {
        ProviderKeychainHelper.deleteOAuthToken(instanceId: instanceId)
        inFlightSession[instanceId]?.cancel()
        inFlightSession[instanceId] = nil
    }

    // MARK: - Device flow (RFC 8628)

    /// Step 1: ask GitHub for a device + user code.
    func requestDeviceAuthorization() async throws -> KimiDeviceFlow.DeviceAuthorization {
        var req = URLRequest(url: CopilotConstants.deviceCodeURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(CopilotConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "client_id": CopilotConstants.clientId,
            "scope": CopilotConstants.scope,
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CopilotError.deviceFlow(AppLocalized("GitHub did not return a device code."))
        }
        return try KimiDeviceFlow.parseDeviceAuthorization(json)
    }

    /// Step 2: poll until the user finishes in the browser.
    func pollForAccessToken(
        auth: KimiDeviceFlow.DeviceAuthorization,
        instanceId: String,
        onPending: (() -> Void)? = nil
    ) async throws -> String {
        var interval = auth.interval
        let deadline = Date().addingTimeInterval(auth.expiresIn)
        logger.info("[Copilot] device flow polling START interval=\(Int(interval))s expiresIn=\(Int(auth.expiresIn))s instance=\(instanceId.prefix(8))")

        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            if Task.isCancelled { throw CancellationError() }

            var req = URLRequest(url: CopilotConstants.accessTokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(CopilotConstants.userAgent, forHTTPHeaderField: "User-Agent")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "client_id": CopilotConstants.clientId,
                "device_code": auth.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])

            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let httpOK = (200...299).contains(status)
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

            let errCode = (json["error"] as? String) ?? (httpOK ? "none" : "unparsed")
            logger.info("[Copilot] poll status=\(status) error=\(errCode) keys=\(json.keys.sorted().joined(separator: ","))")

            switch KimiDeviceFlow.classifyPoll(json: json, httpOK: httpOK) {
            case .success(let accessToken, _, _):
                let storage = CopilotTokenStorage(githubToken: accessToken)
                ProviderKeychainHelper.saveOAuthToken(storage, instanceId: instanceId)
                logger.info("[Copilot] device flow complete for instance \(instanceId.prefix(8))")
                return accessToken
            case .pending:
                onPending?()
                continue
            case .slowDown:
                interval = KimiDeviceFlow.bumpedInterval(interval)
                logger.info("[Copilot] slow_down — interval now \(Int(interval))s")
                continue
            case .denied(let m):
                logger.error("[Copilot] device flow DENIED: \(m)")
                throw CopilotError.deviceFlow(m.isEmpty ? AppLocalized("You declined the authorization request.") : m)
            case .expired(let m):
                logger.error("[Copilot] device flow EXPIRED: \(m)")
                throw CopilotError.deviceFlow(m.isEmpty ? AppLocalized("The code expired. Start again.") : m)
            case .fatal(let m):
                logger.error("[Copilot] device flow FATAL: \(m)")
                throw CopilotError.deviceFlow(m)
            }
        }
        logger.error("[Copilot] device flow timed out after \(Int(auth.expiresIn))s without a terminal answer")
        throw CopilotError.deviceFlow(AppLocalized("The code expired. Start again."))
    }

    // MARK: - Session token (layer 2)

    private var inFlightSession: [String: Task<String, Error>] = [:]

    /// The token an API call should carry.
    func validSessionToken(instanceId: String) async throws -> String {
        guard let storage = ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: CopilotTokenStorage.self),
              !storage.githubToken.isEmpty else {
            throw CopilotError.notAuthenticated
        }
        if let token = storage.sessionToken,
           let expiry = storage.sessionExpiresAt,
           Date().timeIntervalSince1970 < expiry - sessionBuffer {
            return token
        }
        if let existing = inFlightSession[instanceId] {
            return try await existing.value
        }
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw CopilotError.notAuthenticated }
            return try await self.exchangeSessionToken(instanceId: instanceId, githubToken: storage.githubToken)
        }
        inFlightSession[instanceId] = task
        defer { inFlightSession[instanceId] = nil }
        return try await task.value
    }

    /// Step 3: GitHub token → Copilot session token.
    private func exchangeSessionToken(instanceId: String, githubToken: String) async throws -> String {
        var req = URLRequest(url: CopilotConstants.sessionTokenURL)
        req.setValue("token \(githubToken)", forHTTPHeaderField: "Authorization")
        req.setValue(CopilotConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(CopilotConstants.editorVersion, forHTTPHeaderField: "Editor-Version")
        req.setValue(CopilotConstants.editorPluginVersion, forHTTPHeaderField: "Editor-Plugin-Version")
        req.setValue(CopilotConstants.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")

        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String else {
            if code == 401 {
                throw CopilotError.sessionExchange(AppLocalized("GitHub rejected the saved sign-in. Sign in again."))
            }
            throw CopilotError.sessionExchange(String(format: AppLocalized("Could not get a Copilot token (HTTP %d)."), code))
        }
        var storage = ProviderKeychainHelper.loadOAuthToken(instanceId: instanceId, as: CopilotTokenStorage.self)
            ?? CopilotTokenStorage(githubToken: githubToken)
        storage.sessionToken = token
        storage.sessionExpiresAt = (json["expires_at"] as? TimeInterval)
            ?? Date().addingTimeInterval(25 * 60).timeIntervalSince1970
        ProviderKeychainHelper.saveOAuthToken(storage, instanceId: instanceId)
        logger.info("[Copilot] session token refreshed for instance \(instanceId.prefix(8))")
        return token
    }
}
