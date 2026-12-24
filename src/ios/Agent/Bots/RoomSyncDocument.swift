import Foundation

/// The room's shared timeline is append-only. Never send live runtime state,
/// local working paths, access grants or private Bot workspaces to a peer.
struct RoomSyncDocument: Codable, Equatable, Sendable {
    enum Conflict: Error { case inconsistentHistory, invalidMember, unavailableFile, changedLocally }

    struct Member: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let role: String
        let color: String?
        let shape: BotAvatarShape
        let expression: BotAvatarExpression

        var profile: BotProfile {
            BotProfile(id: id, name: name, flatColor: color, roleSummary: role,
                       isMain: id == BotProfile.defaultMainId, flatShape: shape,
                       flatExpression: expression, approvalMode: .ask)
        }
    }

    var room: BotRoom
    var members: [Member]
    var messages: [BotRoomMessage]
    let editedAt: Double
    var files: [String: String] = [:]

    init(room: BotRoom, profiles: [BotProfile], messages: [BotRoomMessage], editedAt: Double) {
        var value = room
        value.activities = []
        value.deliveries = []
        value.pointed = nil
        value.workingDirectory = nil
        value.folder = nil
        value.postBudget = .empty
        value.updatedAt = Date(timeIntervalSince1970: max(editedAt, messages.last?.createdAt.timeIntervalSince1970 ?? 0))
        self.room = value
        self.editedAt = editedAt
        self.messages = messages
        // Names and load order are not identities. Only accept a unique profile
        // for each roster ID and preserve the order chosen by the room owner.
        let byID = Dictionary(grouping: profiles, by: \.id)
        self.members = room.memberBotIds.compactMap { id -> BotProfile? in
            guard let matches = byID[id], matches.count == 1, let bot = matches.first, !bot.isPrivate else { return nil }
            return bot
        }.map {
            Member(id: $0.id, name: $0.name, role: $0.roleSummary, color: $0.flatColor,
                   shape: $0.flatShape, expression: $0.flatExpression)
        }
    }

    func validate(for id: String) throws {
        guard room.id == id, !members.isEmpty, members.map(\.id) == room.memberBotIds,
              Set(room.memberBotIds).count == members.count,
              members.allSatisfy({ !$0.id.isEmpty && !$0.id.contains("/") && !$0.id.contains("\\")
                  && $0.id != "." && $0.id != ".." }),
              messages.allSatisfy({ $0.roomId == id && !$0.id.isEmpty }),
              Set(messages.map(\.id)).count == messages.count else { throw Conflict.invalidMember }
    }

    func merged(with remote: Self) throws -> Self {
        try validate(for: room.id)
        try remote.validate(for: room.id)
        // Settings have their own clock. Sending a message on an offline phone
        // cannot reinstate a member removed on the other device.
        var result = remote.editedAt > editedAt ? remote : self
        var seen = Dictionary(uniqueKeysWithValues: result.messages.map { ($0.id, $0) })
        let extra = remote.editedAt > editedAt ? messages : remote.messages
        for line in extra {
            if let old = seen[line.id] {
                guard old == line else { throw Conflict.inconsistentHistory }
            } else {
                result.messages.append(line)
                seen[line.id] = line
            }
        }
        result.messages.sort { $0.createdAt < $1.createdAt }
        result.room.updatedAt = max(room.updatedAt, remote.room.updatedAt)
        result.files = try files.merging(remote.files) { a, b in
            guard a == b else { throw Conflict.inconsistentHistory }
            return a
        }
        return result
    }
}
