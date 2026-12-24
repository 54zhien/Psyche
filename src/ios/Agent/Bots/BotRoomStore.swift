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

    private(set) var revision: UInt64 = 0
    @Published private(set) var rooms: [BotRoom] = []
    @Published private(set) var hasBootstrapped: Bool = false

    private var isBootstrapping = false

    private init() {}

    func bootstrapIfNeeded() async {
        guard !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        await ChatStore.shared.recoverRoomDeliveries()
        await reload()
        hasBootstrapped = true
    }

    enum RoomStoreError: LocalizedError, Equatable, Sendable {
        case emptyName
        case privateBotForbidden(names: [String])
        case noValidMembers
        case needsTwoBots
        case saveFailed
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
            case .needsTwoBots:
                return AppLocalized("Add at least two Bots")
            case .saveFailed:
                return AppLocalized("Couldn’t save the group chat. Check its members and try again.")
            case .roomNotFound:
                return AppLocalized("Group room was not found.")
            }
        }
    }

    // MARK: - Reload & Lookups

    func reload() async {
        let current = await ChatStore.shared.listRooms()
        revision &+= 1
        rooms = current
        NotificationCenter.default.post(name: .botRoomsDidChange, object: self)
        RoomCloudSync.shared.schedule()
    }

    func room(id: String) -> BotRoom? {
        rooms.first { $0.id == id }
    }

    func roomsContaining(botId: String) -> [BotRoom] {
        rooms.filter { $0.memberBotIds.contains(botId) }
    }

    // MARK: - Mutations

    /// The picker creates a group. Automation can still start a room with one Bot.
    func createGroupRoom(
        name: String,
        topic: String,
        memberBotIds: [String]
    ) async -> Result<BotRoom, RoomStoreError> {
        await createRoom(name: name, topic: topic, memberBotIds: memberBotIds, minimumMembers: 2)
    }

    func createRoom(
        name: String,
        topic: String = "",
        icon: String = "",
        memberBotIds: [String],
        defaultResponder: BotRoomDefaultResponder = .auto(fallbackBotId: nil),
        turnsPerMember: Int = 1,
        minimumMembers: Int = 1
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
        guard validation.unknown.isEmpty else { return .failure(.saveFailed) }
        guard validation.accepted.count >= max(1, minimumMembers) else {
            return .failure(minimumMembers == 2 ? .needsTwoBots : .noValidMembers)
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

        guard await ChatStore.shared.upsertRoom(room) else { return .failure(.saveFailed) }
        await reload()
        return .success(room)
    }

    func updateRoom(_ room: BotRoom, expectedMembers: [String]? = nil, editingMembers: Bool = true) async -> Result<BotRoom, RoomStoreError> {
        guard let validName = BotRoomValidator.validateRoomName(room.name) else {
            return .failure(.emptyName)
        }

        let roster = currentBotRoster()
        let validation = BotRoomValidator.validateMemberBotIds(room.memberBotIds, roster: roster)
        if !validation.rejectedPrivate.isEmpty {
            let names = validation.rejectedPrivate.map { privateBotName(for: $0) }
            return .failure(.privateBotForbidden(names: names))
        }
        guard validation.unknown.isEmpty else { return .failure(.saveFailed) }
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
        updated.contextSettings = BotRoomContextPreferences(
            autoCompact: room.contextSettings.autoCompact,
            roomCompactAt: room.contextSettings.roomCompactAt,
            roomSessions: room.contextSettings.roomSessions
        )
        updated.activities = Array(room.activities.suffix(BotRoom.maxActivityEntries))
        updated.steerAddressee = room.steerAddressee.flatMap { acceptedSet.contains($0) ? $0 : nil }
        updated.turnLevel = BotRoom.normalizedOptional(room.turnLevel)
        updated.turnBudget = BotRoom.sanitizedTurnBudget(room.turnBudget)
        updated.turnTimeoutMinutes = BotRoomTurnTimeout.sanitizedMinutes(room.turnTimeoutMinutes)
        if room.threadClosed {
            updated.threadClosed = true
            let closer = room.threadClosedByBotId.flatMap { acceptedSet.contains($0) ? $0 : nil }
            updated.threadClosedByBotId = closer
            updated.threadClosedByName = closer == nil ? nil : BotRoom.normalizedOptional(room.threadClosedByName)
            updated.threadClosedAt = BotRoom.sanitizedTimestamp(room.threadClosedAt)
        } else {
            updated.threadClosed = false
            updated.threadClosedAt = nil
            updated.threadClosedByBotId = nil
            updated.threadClosedByName = nil
        }
        updated.workingDirectory = BotRoom.normalizedOptional(room.workingDirectory)
        updated.folder = BotRoom.normalizedOptional(room.folder)
        updated.feedSince = BotRoom.sanitizedTimestamp(room.feedSince)
        if var pointed = room.pointed {
            pointed.blocks = pointed.blocks.filter { acceptedSet.contains($0.key) }
            updated.pointed = pointed.isEmpty ? nil : pointed
        } else {
            updated.pointed = nil
        }
        updated.updatedAt = Date()

        guard let previous = await ChatStore.shared.getRoom(room.id) else { return .failure(.roomNotFound) }
        let saved = await ChatStore.shared.saveRoomEdit(updated, expectedMembers: editingMembers
            ? (expectedMembers ?? previous.memberBotIds) : updated.memberBotIds)
        guard saved else { return .failure(.saveFailed) }
        let removed = Set(previous.memberBotIds).subtracting(updated.memberBotIds)
        if let active = BotRoomOrchestrator.shared.activeSpeakerByRoom[room.id], removed.contains(active) {
            BotRoomOrchestrator.shared.stopRound(roomId: room.id)
        }
        await reload()
        return .success(updated)
    }

    /// Toggles a room's star (pinned) state without bumping `updatedAt`, so
    /// starring preserves the room's list timestamp and secondary sort order.
    func togglePin(roomId: String) async {
        guard var targetRoom = await resolveRoom(roomId) else { return }
        targetRoom.pinnedAt = targetRoom.isPinned ? nil : Date()
        _ = await ChatStore.shared.saveRoomEdit(targetRoom, expectedMembers: targetRoom.memberBotIds)
        await reload()
    }

    // MARK: - Advanced Room Settings & Planning Mutations

    /// Applies an arbitrary update block to an existing room through the same
    /// Private-Bot-safe validation path as `updateRoom`.
    func mutateRoom(
        roomId: String,
        _ mutate: (inout BotRoom) -> Void
    ) async -> Result<BotRoom, RoomStoreError> {
        guard var targetRoom = await resolveRoom(roomId) else {
            return .failure(.roomNotFound)
        }
        mutate(&targetRoom)
        return await updateRoom(targetRoom, editingMembers: false)
    }

    func updateRoomContextSettings(
        roomId: String,
        settings: BotRoomContextPreferences
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.contextSettings = BotRoomContextPreferences(
                autoCompact: settings.autoCompact,
                roomCompactAt: settings.roomCompactAt,
                roomSessions: settings.roomSessions
            )
        }
    }

    func recordRoomActivity(
        roomId: String,
        botId: String,
        activity: BotRoomActivity,
        threadId: String = "",
        note: String? = nil
    ) async -> Result<BotRoom, RoomStoreError> {
        let entry = BotRoomActivityEntry(botId: botId, threadId: threadId, activity: activity, note: note)
        guard let updated = await ChatStore.shared.recordLiveRoomActivity(roomId: roomId, entry: entry)
        else { return .failure(.saveFailed) }
        await reload()
        return .success(updated)
    }

    func setRoomSteerAddressee(
        roomId: String,
        botId: String?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.steerAddressee = BotRoom.normalizedOptional(botId)
        }
    }

    func setRoomTurnLevel(
        roomId: String,
        level: String?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.turnLevel = BotRoom.normalizedOptional(level)
        }
    }

    func setRoomTurnBudget(
        roomId: String,
        budget: Int?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.turnBudget = BotRoom.sanitizedTurnBudget(budget)
        }
    }

    func setRoomTurnTimeout(
        roomId: String,
        minutes: Int?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.turnTimeoutMinutes = BotRoomTurnTimeout.sanitizedMinutes(minutes)
        }
    }

    func closeRoomThread(
        roomId: String,
        byBotId: String,
        byBotName: String
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.threadClosed = true
            room.threadClosedAt = Date().timeIntervalSince1970
            room.threadClosedByBotId = BotRoom.normalizedOptional(byBotId)
            room.threadClosedByName = BotRoom.normalizedOptional(byBotName)
        }
    }

    func reopenRoomThread(roomId: String) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.threadClosed = false
            room.threadClosedAt = nil
            room.threadClosedByBotId = nil
            room.threadClosedByName = nil
        }
    }

    func updateRoomFolder(
        roomId: String,
        workingDirectory: String?,
        folder: String? = nil
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            if let workingDirectory {
                room.workingDirectory = BotRoom.normalizedOptional(workingDirectory)
            }
            if let folder {
                room.folder = BotRoom.normalizedOptional(folder)
            }
        }
    }

    func setRoomFeedSince(
        roomId: String,
        since: Double?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.feedSince = BotRoom.sanitizedTimestamp(since)
        }
    }

    func setRoomPointed(
        roomId: String,
        pointed: BotRoomPointed?
    ) async -> Result<BotRoom, RoomStoreError> {
        await mutateRoom(roomId: roomId) { room in
            room.pointed = pointed
        }
    }

    private func resolveRoom(_ roomId: String) async -> BotRoom? {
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

        let expected = targetRoom.memberBotIds
        if !targetRoom.memberBotIds.contains(trimmedBotId) {
            targetRoom.memberBotIds.append(trimmedBotId)
        }
        return await updateRoom(targetRoom, expectedMembers: expected)
    }

    func removeMember(botId: String, fromRoom roomId: String) async -> Result<BotRoom, RoomStoreError> {
        guard var targetRoom = await resolveRoom(roomId) else {
            return .failure(.roomNotFound)
        }

        let expected = targetRoom.memberBotIds
        targetRoom.memberBotIds.removeAll { $0 == botId }
        targetRoom.holds.removeValue(forKey: botId)
        if targetRoom.steerAddressee == botId { targetRoom.steerAddressee = nil }
        if var pointed = targetRoom.pointed {
            pointed.blocks.removeValue(forKey: botId)
            targetRoom.pointed = pointed.isEmpty ? nil : pointed
        }
        if targetRoom.memberBotIds.isEmpty {
            return .failure(.noValidMembers)
        }
        return await updateRoom(targetRoom, expectedMembers: expected)
    }

    @discardableResult
    func deleteRoom(id: String) async -> Bool {
        BotRoomOrchestrator.shared.stopRound(roomId: id)
        let deleted = await ChatStore.shared.deleteRoom(id)
        await reload()
        return deleted
    }

    @discardableResult
    func appendMessage(_ message: BotRoomMessage) async -> Bool {
        guard await ChatStore.shared.appendRoomMessage(message) else { return false }
        await reload()
        return true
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
