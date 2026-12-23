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
    var hasNewInput: Bool { entries.contains { !stopped.contains($0.id) } }
    var interrupted: [Entry] { entries.filter { stopped.contains($0.id) } }

    mutating func accept(id: UUID, value: Value) {
        guard !entries.contains(where: { $0.id == id }) else { return }
        entries.append(Entry(id: id, value: value))
    }

    mutating func stop() { stopped.formUnion(entries.map(\.id)) }

    @discardableResult
    mutating func remove(_ id: UUID) -> Value? {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        stopped.remove(id)
        return entries.remove(at: i).value
    }
}
