import Foundation

/// Instance-level single-flight coordinator for OAuth token refreshes, shared by every provider
/// manager.
@MainActor
final class OAuthRefreshSingleFlight<Token: Sendable> {
    private var inFlight: [String: Task<Token, Error>] = [:]

    init() {}

    /// Whether a refresh is currently running for `instanceId` (test/introspection).
    func hasInFlight(_ instanceId: String) -> Bool { inFlight[instanceId] != nil }

    /// Run `perform` under single-flight for `instanceId`.
    func run(instanceId: String, perform: @escaping () async throws -> Token) async throws -> Token {
        if let existing = inFlight[instanceId] {
            return try await existing.value
        }
        let task = Task<Token, Error> { try await perform() }
        inFlight[instanceId] = task
        defer { inFlight[instanceId] = nil }
        return try await task.value
    }
}
