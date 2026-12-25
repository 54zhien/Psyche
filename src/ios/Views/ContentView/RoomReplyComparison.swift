import Foundation

/// Groups only replies with an explicit recorded trigger in the loaded room.
/// Timestamp proximity is insufficient when two questions overlap.
enum RoomReplyComparison {
    struct Item {
        let id: String
        let senderId: String
        let isPerson: Bool
        let isBot: Bool
    }

    /// Returns each group under its last visible reply ID, in timeline order.
    static func groups(items: [Item], links: [String: String]) -> [String: [String]] {
        let people = Set(items.filter(\.isPerson).map(\.id))
        var replies = [String: [String]]()
        var speakers = [String: Set<String>]()
        for item in items where item.isBot && !item.senderId.isEmpty {
            guard let trigger = links[item.id], people.contains(trigger),
                  speakers[trigger, default: []].insert(item.senderId).inserted else { continue }
            replies[trigger, default: []].append(item.id)
        }
        var result = [String: [String]]()
        for ids in replies.values where ids.count >= 2 {
            if let last = ids.last { result[last] = ids }
        }
        return result
    }
}
