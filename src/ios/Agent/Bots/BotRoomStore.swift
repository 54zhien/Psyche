//
//  BotRoomStore.swift
//  Psyche - Multi-Bot Group Room Store (Agent/Bots)
//
//  Main-actor ObservableObject authority over group rooms, backed by
//  ChatStore+Rooms SQLite persistence. Enforces strict Private Bot isolation
//  on every room creation and membership update.
//

import Combine
import Foundation

extension Notification.Name {
    static let botRoomsDidChange = Notification.Name("PsycheBotRoomsDidChange")
}

@MainActor
final class BotRoomStore: ObservableObject {
    static let shared = BotRoomStore()

    @Published private(set) var rooms: [BotRoom] = []
    @Published private(set) var hasBootstrapped: Bool = false

    private var isBootstrapping = false

    private init() {}

    func bootstrapIfNeeded() async {
        guard !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        await reload()
        hasBootstrapped = true
    }

    enum RoomStoreError: LocalizedError, Equatable, Sendable {
        case emptyName
        case privateBotForbidden(names: [String])
        case noValidMembers
        case roomNotFound

        var errorDescription: String? {
            switch self {
            case .emptyName:
                return AppLocalized("Room name must be non-empty and at most \(BotRoomValidator.maxRoomNameLength) characters.")
            case .privateBotForbidden(let names):
                let joined = names.joined(separator: ", ")
                return AppLocalized("Private Bots cannot join group rooms (\(joined)). Private Bots are strictly isolated from peer communication and rooms.")
            case .noValidMembers:
                return AppLocalized("A group room requires at least one valid non-Private Bot member.")
            case .roomNotFound:
                return AppLocalized("Group room was not found.")
            }
        }
    }

    // MARK: - Reload & Lookups

    func reload() async {
        rooms = await ChatStore.shared.listRooms()
        NotificationCenter.default.post(name: .botRoomsDidChange, object: self)
    }

    func room(id: String) -> BotRoom? {
        rooms.first { $0.id == id }
    }

    func roomsContaining(botId: String) -> [BotRoom] {
        rooms.filter { $0.memberBotIds.contains(botId) }
    }

    // MARK: - Mutations

    func createRoom(
        name: String,
        topic: String = "",
        icon: String = "",
        memberBotIds: [String],
        defaultResponder: BotRoomDefaultResponder = .auto(fallbackBotId: nil),
        turnsPerMember: Int = 1
    ) async -> Result<BotRoom, RoomStoreError> {
        guard let validName = BotRoomValidator.validateRoomName(name) else {
            return .failure(.emptyName)
        }

        let roster = currentBotRoster()
        let validation = BotRoomValidator.validateMemberBotIds(memberBotIds, roster: roster)
        if !validation.rejectedPrivate.isEmpty {
            let names = validation.rejectedPrivate.map { privateBotName(for: $0) }
            return .failure(.privateBotForbidden(names: names))
        }
        guard !validation.accepted.isEmpty else {
            return .failure(.noValidMembers)
        }

        let now = Date()
        let room = BotRoom(
            name: validName,
            topic: topic.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon.trimmingCharacters(in: .whitespacesAndNewlines),
            memberBotIds: validation.accepted,
            defaultResponder: sanitizedDefaultResponder(defaultResponder, acceptedIds: validation.accepted),
            turnsPerMember: BotRoomEngine.sanitizedTurnsPerMember(turnsPerMember),
            createdAt: now,
            updatedAt: now
        )

        await ChatStore.shared.upsertRoom(room)
        await reload()
        return .success(room)
    }

    func updateRoom(_ room: BotRoom) async -> Result<BotRoom, RoomStoreError> {
        guard let validName = BotRoomValidator.validateRoomName(room.name) else {
            return .failure(.emptyName)
        }

        let roster = currentBotRoster()
        let validation = BotRoomValidator.validateMemberBotIds(room.memberBotIds, roster: roster)
        if !validation.rejectedPrivate.isEmpty {
            let names = validation.rejectedPrivate.map { privateBotName(for: $0) }
            return .failure(.privateBotForbidden(names: names))
        }
        guard !validation.accepted.isEmpty else {
            return .failure(.noValidMembers)
        }

        let acceptedSet = Set(validation.accepted)
        var updated = room
        updated.name = validName
        updated.topic = room.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.icon = room.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.memberBotIds = validation.accepted
        updated.defaultResponder = sanitizedDefaultResponder(room.defaultResponder, acceptedIds: validation.accepted)
        updated.turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(room.turnsPerMember)
        updated.holds = room.holds.filter { acceptedSet.contains($0.key) }
        updated.updatedAt = Date()

        await ChatStore.shared.upsertRoom(updated)
        await reload()
        return .success(updated)
    }

    private func resolveRoom(_ roomId: String) async -> BotRoom? {
        if let cached = room(id: roomId) { return cached }
        return await ChatStore.shared.getRoom(roomId)
    }

    func addMember(botId: String, toRoom roomId: String) async -> Result<BotRoom, RoomStoreError> {
        guard var targetRoom = await resolveRoom(roomId) else {
            return .failure(.roomNotFound)
        }

        let trimmedBotId = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        let roster = currentBotRoster()
        let check = BotRoomValidator.validateMemberBotIds([trimmedBotId], roster: roster)
        if !check.rejectedPrivate.isEmpty {
            let names = check.rejectedPrivate.map { privateBotName(for: $0) }
            return .failure(.privateBotForbidden(names: names))
        }
        guard check.accepted.contains(trimmedBotId) else {
            return .failure(.noValidMembers)
        }

        if !targetRoom.memberBotIds.contains(trimmedBotId) {
            targetRoom.memberBotIds.append(trimmedBotId)
        }
        return await updateRoom(targetRoom)
    }

    func removeMember(botId: String, fromRoom roomId: String) async -> Result<BotRoom, RoomStoreError> {
        guard var targetRoom = await resolveRoom(roomId) else {
            return .failure(.roomNotFound)
        }

        targetRoom.memberBotIds.removeAll { $0 == botId }
        targetRoom.holds.removeValue(forKey: botId)
        if targetRoom.memberBotIds.isEmpty {
            return .failure(.noValidMembers)
        }
        return await updateRoom(targetRoom)
    }

    func deleteRoom(id: String) async {
        await ChatStore.shared.deleteRoom(id)
        await reload()
    }

    func appendMessage(_ message: BotRoomMessage) async {
        await ChatStore.shared.appendRoomMessage(message)
        await reload()
    }

    func messages(for roomId: String, limit: Int = 100) async -> [BotRoomMessage] {
        await ChatStore.shared.listRoomMessages(roomId: roomId, limit: limit)
    }

    // MARK: - Private Helpers

    private func currentBotRoster() -> [BotRosterMember] {
        BotStore.shared.bots.map { AIChatViewModel.rosterMember(for: $0) }
    }

    private func privateBotName(for botId: String) -> String {
        BotStore.shared.bot(id: botId)?.name ?? botId
    }

    private func sanitizedDefaultResponder(
        _ responder: BotRoomDefaultResponder,
        acceptedIds: [String]
    ) -> BotRoomDefaultResponder {
        let acceptedSet = Set(acceptedIds)
        switch responder {
        case .auto(let fallbackId):
            if let fallbackId, !acceptedSet.contains(fallbackId) {
                return .auto(fallbackBotId: nil)
            }
            return responder
        case .member(let botId):
            return acceptedSet.contains(botId) ? responder : .auto(fallbackBotId: nil)
        case .all, .none:
            return responder
        }
    }
}
