import CryptoKit
import Foundation

/// Local, bounded index of successful replies. Only scoped hashes are stored.
/// Existing conversations and their database schema remain unchanged.
@MainActor
final class BotRoomReplyLinks {
    static let shared = BotRoomReplyLinks()

    private struct Link: Codable {
        let room: String
        let reply: String
        let trigger: String
    }

    private let limit = 2048
    private var cached: [Link]?
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheIntelligentUI", isDirectory: true)
            .appendingPathComponent("room-replies-v1.json")
    }

    private func digest(_ parts: [String]) -> String {
        let input = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return Data(SHA256.hash(data: Data(input.utf8))).base64EncodedString()
    }

    private func load() -> [Link]? {
        if let cached { return cached }
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            cached = []
            return []
        }
        guard let data = try? Data(contentsOf: file),
              let links = try? JSONDecoder().decode([Link].self, from: data) else { return nil }
        cached = links
        return links
    }

    @discardableResult
    func record(roomId: String, replyId: String, triggerId: String, passIndex: Int) -> Bool {
        guard passIndex == 1, !roomId.isEmpty, !replyId.isEmpty, !triggerId.isEmpty, replyId != triggerId,
              var links = load() else { return false }
        let room = digest([roomId])
        let reply = digest([roomId, replyId])
        let trigger = digest([roomId, triggerId])
        links.removeAll { $0.room == room && $0.reply == reply }
        links.append(Link(room: room, reply: reply, trigger: trigger))
        if links.count > limit { links.removeFirst(links.count - limit) }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var directoryURL = directory
            try directoryURL.setResourceValues(values)
            let data = try JSONEncoder().encode(links)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
            cached = links
            return true
        } catch {
            return false
        }
    }

    /// Resolve only IDs already loaded for this room. Unknown or evicted links
    /// are intentionally absent, including all messages predating this index.
    func links(roomId: String, messageIds: [String]) -> [String: String] {
        guard let links = load() else { return [:] }
        let room = digest([roomId])
        let roomLinks = links.filter { $0.room == room }
        guard !roomLinks.isEmpty else { return [:] }
        let ids = Dictionary(messageIds.map { (digest([roomId, $0]), $0) }, uniquingKeysWith: { first, _ in first })
        var result = [String: String]()
        for link in roomLinks {
            if let reply = ids[link.reply], let trigger = ids[link.trigger] { result[reply] = trigger }
        }
        return result
    }
}
