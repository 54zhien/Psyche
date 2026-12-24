import Foundation

enum HomeChatItem: Identifiable {
    case bot(BotProfile)
    case room(BotRoom)

    var id: String {
        switch self {
        case .bot(let bot): "bot:" + bot.id
        case .room(let room): "room:" + room.id
        }
    }
}

/// Build both sections in one pass. A search deliberately includes pinned
/// conversations in its ordinary results, with no duplicate star strip.
struct HomeRoster {
    let stars: [HomeChatItem]
    let rows: [HomeChatItem]
    var isEmpty: Bool { stars.isEmpty && rows.isEmpty }

    init(bots: [BotProfile], rooms: [BotRoom], snapshot: HomeStatusSnapshot,
         filter: HomeFilterKind?, search: String?, timestamp: (BotProfile) -> Date) {
        let terms = SearchKeywords.terms(search ?? "")
        func matches(_ title: String, _ subtitle: String) -> Bool {
            search == nil || (!terms.isEmpty && (
                SearchKeywords.firstHit(in: title, terms: terms) != nil ||
                SearchKeywords.firstHit(in: subtitle, terms: terms) != nil
            ))
        }

        typealias DatedItem = (item: HomeChatItem, date: Date)
        var pinned: [DatedItem] = []
        var regular: [DatedItem] = []
        for bot in bots where matches(bot.name, bot.roleSummary) {
            let main = bot.isMain || bot.id == BotProfile.defaultMainId
            if search == nil, main || bot.isPinned {
                pinned.append((.bot(bot), main ? .distantFuture : bot.pinnedAt ?? .distantPast))
            } else if search != nil || snapshot.matches(bot: bot, filter: filter) {
                regular.append((.bot(bot), timestamp(bot)))
            }
        }
        for room in rooms where matches(room.name, room.topic) {
            if search == nil, let pin = room.pinnedAt {
                pinned.append((.room(room), pin))
            } else if search != nil || snapshot.matches(room: room, filter: filter) {
                regular.append((.room(room), room.updatedAt))
            }
        }
        func newest(_ a: DatedItem, _ b: DatedItem) -> Bool {
            a.date == b.date ? a.item.id < b.item.id : a.date > b.date
        }
        stars = pinned.sorted(by: newest).map { $0.item }
        rows = regular.sorted { a, b in
            if search != nil {
                switch (a.item, b.item) {
                case (.bot, .room): return true
                case (.room, .bot): return false
                default: break
                }
            }
            return newest(a, b)
        }.map { $0.item }
    }
}
