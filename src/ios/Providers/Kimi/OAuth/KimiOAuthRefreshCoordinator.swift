import Foundation

// MARK: - Token Storage Model

/// Persisted Kimi Code OAuth credentials.
struct KimiTokenStorage: Codable {
    let accessToken: String
    let refreshToken: String?
    let expireDate: Date?
    /// Persisted device ID from the device-authorization step (RFC 8628).
    let deviceId: String
    let lastRefresh: Date?

    var isExpired: Bool {
        guard let expire = expireDate else { return false }
        return expire < Date()
    }
}

// MARK: - Refresh-failure resolution (single-flight backstop)

/// Pure decision logic for "a refresh attempt failed - now what?", split out from `KimiOAuthManager` so
/// it has NO UIKit / network dependency and can be unit-tested against the exact concurrent ordering
/// that bit.
enum KimiOAuthRefreshCoordinator {

    /// Classify a refresh error as "refresh token itself invalid" (revoked / reused / expired → mark for
    /// re-login) vs transient (network → keep).
    static func isRefreshTokenInvalid(_ error: LLMError) -> Bool {
        guard case .providerError(let message) = error else { return false }
        let msg = message.lowercased()
        return msg.contains("400") || msg.contains("401") || msg.contains("403")
            || msg.contains("invalid_grant") || msg.contains("refresh_token_reused")
            || msg.contains("refresh_token")
    }

    /// Decide what storage to use (or whether to mark the instance for re-login) after a refresh attempt
    /// threw `error`.
    static func resolveAfterRefreshFailure(
        staleRefreshToken: String,
        existingStorage: KimiTokenStorage,
        error: Error,
        isFatal: (LLMError) -> Bool,
        loadCurrent: () -> KimiTokenStorage?,
        markNeedsReauth: () -> Void,
        log: ((String) -> Void)? = nil
    ) throws -> KimiTokenStorage {
        let current = loadCurrent()

        if let llmError = error as? LLMError, isFatal(llmError) {
            if let current, current.refreshToken != staleRefreshToken {
                log?("Stale invalid_grant ignored — token already rotated; keeping new credentials")
                return current
            }
            log?("Refresh token invalid, marking instance for re-login (credentials kept): \(llmError)")
            markNeedsReauth()
            throw LLMError.invalidAPIKey(detail: "Kimi: refresh token invalid — \(llmError)")
        }

        let fallback = current ?? existingStorage
        log?("Refresh failed, keeping existing token: \(error)")
        if fallback.isExpired {
            log?("Existing token is also expired — re-auth required")
            throw LLMError.invalidAPIKey(detail: "Kimi: token expired and refresh failed — \(error)")
        }
        return fallback
    }
}
