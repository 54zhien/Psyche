import Foundation

/// A thread-safe cell holding the session id the OpenCode channel should stamp on the next request.
final class OpenCodeSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?

    init(_ initial: String? = nil) { _value = initial }

    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

/// The OpenCode Go channel.
enum OpenCodeChannel {

    /// The header OpenCode Go requires on every request.
    static let sessionHeader = "x-opencode-session"

    /// Registrable domain of the service.
    private static let serviceHost = "opencode.ai"

    /// True when `base` points at OpenCode's own service.
    static func looksLikeOpenCodeBaseURL(_ base: String?) -> Bool {
        guard let raw = base?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return false }
        let withScheme = raw.contains("://") ? raw : "https://" + raw
        guard let host = URLComponents(string: withScheme)?.host?.lowercased(),
              !host.isEmpty else { return false }
        return host == serviceHost || host.hasSuffix("." + serviceHost)
    }

    /// Normalize a candidate session id, or nil when it cannot be used.
    static func normalizedSessionId(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty,
              !s.hasPrefix(Self.draftSessionPrefix) else { return nil }
        return s
    }

    /// Prefix of the placeholder key a draft conversation uses before its row is persisted.
    static let draftSessionPrefix = "__new__"

    /// A fresh id for a request that belongs to no conversation (voice correction, folder suggestion,
    /// Vision describe, model_use outside a chat).
    static func oneOffSessionId() -> String { UUID().uuidString }

    /// Attach the channel to an OpenAI-family provider.
    @discardableResult
    static func attach(to provider: OpenAIProvider,
                       resolveSessionId: @escaping @Sendable () -> String?) -> OpenAIProvider {
        let existing = provider.perRequestHeaders
        provider.perRequestHeaders = { body in
            var headers = existing?(body) ?? [:]
            if headers[sessionHeader] == nil,
               let sid = normalizedSessionId(resolveSessionId()) {
                headers[sessionHeader] = sid
            }
            return headers
        }
        return provider
    }
}
