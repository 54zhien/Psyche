import Foundation

/// Central registry of the long-lived `URLSession`s that LLM providers reuse across requests (the
/// SSE-streaming sessions with a 600s request timeout).
final class LLMSessionRegistry: @unchecked Sendable {
    static let shared = LLMSessionRegistry()

    private let lock = NSLock()
    private var sessions: [URLSession] = []
    private let logger = AppLogger(category: "Network")

    private init() {}

    /// Register a long-lived session so it gets its connection pool evicted on network transitions.
    func register(_ session: URLSession) {
        lock.lock()
        defer { lock.unlock() }
        if !sessions.contains(where: { $0 === session }) {
            sessions.append(session)
        }
    }

    /// Drop pooled connections + transient caches on every registered session.
    func evictAllConnections(reason: String) {
        lock.lock()
        let snapshot = sessions
        lock.unlock()
        guard !snapshot.isEmpty else { return }
        logger.info("[Network] Evicting LLM connection pools (\(snapshot.count) session(s)) — reason: \(reason)")
        for session in snapshot {
            session.reset { }
        }
    }
}
