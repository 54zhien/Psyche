//
//  BotRoomModels.swift
//  Psyche - Multi-Bot Group Room Domain Models & Validation (Agent/Bots)
//
//  Foundation-only on purpose: this file must typecheck on its own via
//  `xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift src/ios/Agent/Bots/BotRoomEngine.swift src/ios/Agent/Bots/BotRoomModels.swift ...`,
//  so it may not reference UIKit / SwiftUI / SQLite3 / Providers anywhere.
//

import Foundation

struct BotRoom: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var topic: String
    var icon: String
    var memberBotIds: [String]
    var defaultResponder: BotRoomDefaultResponder
    var turnsPerMember: Int
    var holds: [String: BotRoomHold]
    var postBudget: BotRoomPostBudget
    var pinnedAt: Date?
    var createdAt: Date
    var updatedAt: Date

    var isPinned: Bool { pinnedAt != nil }

    init(
        id: String = UUID().uuidString,
        name: String,
        topic: String = "",
        icon: String = "",
        memberBotIds: [String] = [],
        defaultResponder: BotRoomDefaultResponder = .auto(fallbackBotId: nil),
        turnsPerMember: Int = 1,
        holds: [String: BotRoomHold] = [:],
        postBudget: BotRoomPostBudget = .empty,
        pinnedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.icon = icon
        self.memberBotIds = memberBotIds
        self.defaultResponder = defaultResponder
        self.turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(turnsPerMember)
        self.holds = holds
        self.postBudget = postBudget
        self.pinnedAt = pinnedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum BotRoomMessageSenderKind: String, Codable, Equatable, Sendable {
    case person
    case bot
    case system
}

struct BotRoomMessage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let roomId: String
    let senderKind: BotRoomMessageSenderKind
    let senderId: String
    let senderName: String
    let text: String
    let mentionedBotIds: [String]
    let passIndex: Int
    let createdAt: Date

    init(
        id: String = UUID().uuidString,
        roomId: String,
        senderKind: BotRoomMessageSenderKind,
        senderId: String,
        senderName: String,
        text: String,
        mentionedBotIds: [String] = [],
        passIndex: Int = 1,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.roomId = roomId
        self.senderKind = senderKind
        self.senderId = senderId
        self.senderName = senderName
        self.text = text
        self.mentionedBotIds = mentionedBotIds
        self.passIndex = passIndex
        self.createdAt = createdAt
    }
}

extension BotRoomMessage {
    func asTranscriptMessage() -> BotRoomTranscriptMessage {
        BotRoomTranscriptMessage(
            senderId: senderId,
            senderName: senderName,
            isBot: senderKind == .bot,
            text: text,
            timestamp: createdAt.timeIntervalSince1970
        )
    }

    func asHistoryEntry() -> BotRoomHistoryEntry {
        BotRoomHistoryEntry(
            isUser: senderKind == .person,
            isText: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text: text
        )
    }
}

enum BotRoomValidator {
    static let maxRoomNameLength = 80

    /// Deduplicates `ids` preserving order, rejects `isPrivate` and `isHidden`
    /// members, and flags unknown IDs.
    static func validateMemberBotIds(
        _ ids: [String],
        roster: [BotRosterMember]
    ) -> (accepted: [String], rejectedPrivate: [String], unknown: [String]) {
        let byId = Dictionary(roster.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var accepted: [String] = []
        var rejectedPrivate: [String] = []
        var unknown: [String] = []
        var seen = Set<String>()

        for raw in ids {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard let member = byId[id] else {
                unknown.append(id)
                continue
            }
            if member.isPrivate {
                rejectedPrivate.append(id)
            } else if member.isHidden {
                unknown.append(id)
            } else {
                accepted.append(id)
            }
        }

        return (accepted, rejectedPrivate, unknown)
    }

    static func validateRoomName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxRoomNameLength else {
            return nil
        }
        return trimmed
    }
}
