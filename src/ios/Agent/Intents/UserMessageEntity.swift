import AppIntents
import Foundation

/// Represents a user message in a session, selectable in Shortcuts.
/// Gated behind iOS 17+ because UserMessageEntityQuery uses
/// @IntentParameterDependency which crashes Swift metadata resolution on iOS 16.
@available(iOS 17.0, *)
struct UserMessageEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "User Message")
    static var defaultQuery = UserMessageEntityQuery()

    // A position is only a display hint. Old positional shortcuts cannot be
    // safely migrated when a conversation has been edited, so require re-selection.
    var id: String
    static func identifier(session: String, message: String) -> String {
        "v2." + Data(session.utf8).base64EncodedString() + "." + Data(message.utf8).base64EncodedString()
    }

    static func decode(_ id: String) -> (session: String, message: String)? {
        let fields = id.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "v2",
              let s = Data(base64Encoded: String(fields[1])), let session = String(data: s, encoding: .utf8),
              let m = Data(base64Encoded: String(fields[2])), let message = String(data: m, encoding: .utf8),
              !session.isEmpty, !message.isEmpty else { return nil }
        return (session, message)
    }
    var sessionId: String
    var preview: String     // Truncated text content
    var index: Int          // 1-based index among user messages
    var sessionTitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "#\(index): \(preview)",
            subtitle: "\(sessionTitle)"
        )
    }

    /// Build entities from a session's user messages (reads from DB).
    static func loadFromDB(sessionId: String, sessionTitle: String) async -> [UserMessageEntity] {
        guard await SessionLockStore.shared.permitsShortcut(sessionId) else { return [] }
        guard let session = await ChatStore.shared.getSession(sessionId), !session.isChild,
              session.source != "room" else { return [] }
        let messages = await ChatStore.shared.loadMessages(sessionId: sessionId)
        guard await SessionLockStore.shared.permitsShortcut(sessionId) else { return [] }
        let userMessages = messages.filter { $0.role == .user && !$0.isToolResultOnly && !$0.isInternalBridge }
        return userMessages.enumerated().map { idx, msg in
            let texts = msg.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }
            let joined = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let preview: String
            if joined.count > 80 {
                preview = String(joined.prefix(80)) + "…"
            } else {
                preview = joined.isEmpty ? "(attachment)" : joined
            }
            return UserMessageEntity(
                id: identifier(session: sessionId, message: msg.id),
                sessionId: sessionId,
                preview: preview,
                index: idx + 1,
                sessionTitle: sessionTitle
            )
        }
    }
}

// MARK: - Query with session dependency

@available(iOS 17.0, *)
struct UserMessageEntityQuery: EntityQuery {
    @IntentParameterDependency<RetryRunIntent>(\.$session)
    var retryIntent

    func entities(for identifiers: [String]) async throws -> [UserMessageEntity] {
        var bySession: [String: Set<String>] = [:]
        for identifier in identifiers {
            guard let pair = UserMessageEntity.decode(identifier) else { continue }
            bySession[pair.session, default: []].insert(identifier)
        }
        var results: [UserMessageEntity] = []
        for (sessionId, ids) in bySession {
            guard await SessionLockStore.shared.permitsShortcut(sessionId) else { continue }
            let session = await ChatStore.shared.getSession(sessionId)
            let all = await UserMessageEntity.loadFromDB(sessionId: sessionId, sessionTitle: session?.title ?? "Untitled")
            results.append(contentsOf: all.filter { ids.contains($0.id) })
        }
        return results
    }

    func suggestedEntities() async throws -> [UserMessageEntity] {
        // Show only the selected session's messages when available
        if let sessionEntity = retryIntent?.session {
            return await UserMessageEntity.loadFromDB(
                sessionId: sessionEntity.id,
                sessionTitle: sessionEntity.displayName
            )
        }

        // Fallback (no session selected): recent sessions' messages.
        // [T-child-session-leak] Hidden agent child sessions stay hidden here.
        let candidates = await ChatStore.shared.listSessions()
        let sessions = await MainActor.run {
            candidates.filter { !$0.isChild && $0.source != "room" &&
                SessionLockStore.shared.permitsShortcut($0.id) }
        }
        var entities: [UserMessageEntity] = []
        for session in sessions.prefix(10) {
            let msgs = await UserMessageEntity.loadFromDB(
                sessionId: session.id,
                sessionTitle: session.title ?? "Untitled"
            )
            entities.append(contentsOf: msgs)
        }
        return entities
    }
}
