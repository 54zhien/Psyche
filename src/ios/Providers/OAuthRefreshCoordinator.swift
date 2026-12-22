import Foundation

// MARK: - Refreshable token contract

/// The minimal shape the refresh-race guard needs from a provider's persisted OAuth credential.
protocol RefreshableOAuthToken {
    var accessToken: String { get }
    var refreshToken: String? { get }
    var isExpired: Bool { get }
}


// MARK: - Structured refresh-error classification (P2)

/// Structured replacement for the old naive `msg.contains("400") || msg.contains("invalid_grant") ...`
/// substring test.
enum OAuthRefreshErrorClassifier {

    /// Stable marker the throw site embeds so the real HTTP status survives into the flattened
    /// `LLMError.providerError(message:)` string without being confused with numbers in the body.
    static let statusMarkerPrefix = "oauth_http_status="

    /// Build the machine-readable message a token-endpoint throw site should use: `oauth_http_status=<code>
    /// <body>`.
    static func makeErrorMessage(status: Int, body: String) -> String {
        "\(statusMarkerPrefix)\(status) \(body)"
    }

    /// HTTP statuses that indicate the refresh token / grant itself is rejected (not a transient 5xx /
    /// network blip).
    static let fatalStatuses: Set<Int> = [400, 401, 403]

    /// Extract the structured HTTP status embedded by `makeErrorMessage`, if any.
    static func parseStatus(from message: String) -> Int? {
        guard let range = message.range(of: statusMarkerPrefix) else { return nil }
        let rest = message[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return Int(digits)
    }

    /// Parse the OAuth `error` field from a JSON body, if present and well-formed.
    static func parseErrorCode(fromBody message: String) -> String? {
        let body: Substring
        if let range = message.range(of: statusMarkerPrefix) {
            let afterMarker = message[range.upperBound...].drop { $0.isNumber }
            body = afterMarker.drop { $0 == " " }
        } else {
            body = Substring(message)
        }
        guard let jsonStart = body.firstIndex(of: "{"),
              let data = String(body[jsonStart...]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = obj["error"] as? String
        else { return nil }
        return code.lowercased()
    }

    /// Structured verdict: is this refresh failure a genuine token-invalid error that warrants marking the
    /// instance for re-login?
    static func isTokenInvalid(_ error: LLMError, fatalErrorCodes: Set<String>) -> Bool {
        guard case .providerError(let message) = error else { return false }

        if let code = parseErrorCode(fromBody: message), fatalErrorCodes.contains(code) {
            return true
        }

        if let status = parseStatus(from: message), fatalStatuses.contains(status) {
            return true
        }

        let lower = message.lowercased()
        for code in fatalErrorCodes where !code.allSatisfy(\.isNumber) {
            if containsWholeToken(code, in: lower) { return true }
        }

        return false
    }

    /// True when `needle` appears in `haystack` bounded by identifier delimiters on both sides (start/end
    /// of string, whitespace, quotes, punctuation) - so it matches the code as a standalone token.
    static func containsWholeToken(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return false }
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let beforeOK: Bool = {
                guard range.lowerBound > haystack.startIndex else { return true }
                let prev = haystack[haystack.index(before: range.lowerBound)]
                return !isIdentifierChar(prev)
            }()
            let afterOK: Bool = {
                guard range.upperBound < haystack.endIndex else { return true }
                let next = haystack[range.upperBound]
                return !isIdentifierChar(next)
            }()
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isIdentifierChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }
}

// MARK: - Shared refresh-failure resolution (compare-before-delete)

/// Pure, UIKit-free decision logic for "a refresh attempt failed - now what?".
enum OAuthRefreshCoordinator {

    /// Decide what storage to use (or whether to mark the instance for re-login) after a refresh attempt
    /// threw `error`.
    static func resolveAfterRefreshFailure<T: RefreshableOAuthToken>(
        providerName: String,
        staleRefreshToken: String,
        existingStorage: T,
        error: Error,
        isFatal: (LLMError) -> Bool,
        loadCurrent: () -> T?,
        markNeedsReauth: () -> Void,
        log: ((String) -> Void)? = nil
    ) throws -> T {
        let current = loadCurrent()

        if let llmError = error as? LLMError, isFatal(llmError) {
            if let current, current.refreshToken != staleRefreshToken {
                log?("Stale invalid_grant ignored — token already rotated; keeping new credentials")
                return current
            }
            log?("Refresh token invalid, marking instance for re-login (credentials kept): \(llmError)")
            markNeedsReauth()
            throw LLMError.invalidAPIKey(detail: "\(providerName): refresh token invalid — \(llmError)")
        }

        let fallback = current ?? existingStorage
        log?("Refresh failed, keeping existing token: \(error)")
        if fallback.isExpired {
            log?("Existing token is also expired — re-auth required")
            throw LLMError.invalidAPIKey(detail: "\(providerName): token expired and refresh failed — \(error)")
        }
        return fallback
    }
}
