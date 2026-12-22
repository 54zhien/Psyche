import Foundation

// MARK: - Token Storage Model

/// Persisted Claude OAuth credentials.
struct ClaudeTokenStorage: Codable {
    let accessToken: String
    let refreshToken: String?
    let expireDate: Date?
    let lastRefresh: Date?

    var isExpired: Bool {
        guard let expire = expireDate else { return false }
        return expire < Date()
    }
}

extension ClaudeTokenStorage: RefreshableOAuthToken {}

// MARK: - Refresh-failure resolution (single-flight backstop)

/// Pure decision logic for "a refresh attempt failed - now what?", split out from `ClaudeOAuthManager`
/// so it has NO UIKit / network dependency and can be unit-tested against the exact concurrent ordering
/// seen on-device.
enum ClaudeOAuthRefreshCoordinator {

    /// Decide what storage to use (or whether to mark the instance for re-login) after a refresh attempt
    /// threw `error`.
    static func resolveAfterRefreshFailure(
        staleRefreshToken: String,
        existingStorage: ClaudeTokenStorage,
        error: Error,
        isFatal: (LLMError) -> Bool,
        loadCurrent: () -> ClaudeTokenStorage?,
        markNeedsReauth: () -> Void,
        log: ((String) -> Void)? = nil
    ) throws -> ClaudeTokenStorage {
        let current = loadCurrent()

        if let llmError = error as? LLMError, isFatal(llmError) {
            if let current, current.refreshToken != staleRefreshToken {
                log?("Stale invalid_grant ignored — token already rotated; keeping new credentials")
                return current
            }
            log?("Refresh token invalid, marking instance for re-login (credentials kept): \(llmError)")
            markNeedsReauth()
            throw LLMError.invalidAPIKey(detail: "Claude: refresh token invalid — \(llmError)")
        }

        let fallback = current ?? existingStorage
        log?("Refresh failed, keeping existing token: \(error)")
        if fallback.isExpired {
            log?("Existing token is also expired — re-auth required")
            throw LLMError.invalidAPIKey(detail: "Claude: token expired and refresh failed — \(error)")
        }
        return fallback
    }
}
