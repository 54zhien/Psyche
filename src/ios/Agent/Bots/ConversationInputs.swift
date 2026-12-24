import Foundation

/// Each submission owns a history entry. A provider request sees only the
/// inputs that existed when its snapshot was taken, even if mounting files
/// suspends. Completion is by identity, never by text or by array index.
struct ConversationInputs<Value> {
    struct Entry {
        let id: UUID
        let value: Value
    }
    private(set) var entries: [Entry] = []
    private var stopped: Set<UUID> = []
    // A Bot assignment owns a separate request boundary. New human input is
    // staged normally, but cannot steer the peer's stream, tool gap or retry.
    var isDeferred = false
    var hasNewInput: Bool { !isDeferred && entries.contains { !stopped.contains($0.id) } }
    var interrupted: [Entry] { isDeferred ? [] : entries.filter { stopped.contains($0.id) } }

    mutating func accept(id: UUID, value: Value) {
        guard !entries.contains(where: { $0.id == id }) else { return }
        entries.append(Entry(id: id, value: value))
    }

    mutating func stop() {
        if !isDeferred { stopped.formUnion(entries.map(\.id)) }
    }

    @discardableResult
    mutating func remove(_ id: UUID) -> Value? {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        stopped.remove(id)
        return entries.remove(at: i).value
    }
}

/// Locate the response by its submitted prompt identity. Repeated prompt
/// text, a deleted anchor and a later private answer cannot change its owner.
enum BotReplyBoundary {
    static func response<Element, ID: Equatable>(
        after promptID: ID,
        in rows: [Element],
        id: (Element) -> ID,
        startsAnotherTurn: (Element) -> Bool,
        isAssistant: (Element) -> Bool
    ) -> Element? {
        guard let prompt = rows.lastIndex(where: { id($0) == promptID }) else { return nil }
        var answer: Element?
        for row in rows[(prompt + 1)...] {
            if startsAnotherTurn(row) { break }
            if isAssistant(row) { answer = row }
        }
        return answer
    }
}
