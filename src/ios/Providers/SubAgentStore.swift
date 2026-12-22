import Foundation

private let logger = AppLogger(category: "SubAgentStore")

/// The sub agent roster's own persistence.
@MainActor
final class SubAgentStore: ObservableObject {
    static let shared = SubAgentStore()

    /// The roster in disclosure order, built-in first, always normalized.
    @Published private(set) var subAgents: [SubAgentDefinition] = []

    private let fileURL: URL

    init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let baseURL = libraryURL.appendingPathComponent("PsycheChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        self.fileURL = baseURL.appendingPathComponent("sub-agents.json")
        self.subAgents = Self.load(from: fileURL)
    }

    // MARK: - Persistence

    /// Never throws and never returns a roster without the built-in: this reads data that may have arrived
    /// over iCloud from a newer build, and a bad roster must not be able to block startup.
    private static func load(from url: URL) -> [SubAgentDefinition] {
        guard let data = try? Data(contentsOf: url) else {
            return SubAgentRoster.normalize([])
        }
        guard let decoded = try? JSONDecoder().decode([SubAgentDefinition].self, from: data) else {
            logger.error("[SubAgents] sub-agents.json could not be decoded — falling back to the built-in only")
            return SubAgentRoster.normalize([])
        }
        return SubAgentRoster.normalize(decoded) { logger.warning("\($0)") }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(subAgents)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("[SubAgents] failed to save sub-agents.json: \(error)")
        }
    }

    /// Re-read from disk.
    func reloadFromDisk() {
        subAgents = Self.load(from: fileURL)
    }

    // MARK: - Reads

    func subAgent(id: String) -> SubAgentDefinition? {
        subAgents.first { $0.id == id }
    }

    /// Whether another definition already uses this name.
    func subAgentNameIsTaken(_ name: String, excluding id: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return subAgents.contains {
            $0.id != id && SubAgentRoster.nameKey($0.name) == SubAgentRoster.nameKey(trimmed)
        }
    }

    var canAddSubAgent: Bool { subAgents.count < SubAgentLimits.maxCount }

    // MARK: - Mutations

    /// Insert or update one definition.
    func upsertSubAgent(_ definition: SubAgentDefinition) {
        var list = subAgents
        var incoming = definition.clamped()
        incoming.updatedAt = Date()
        if incoming.isBuiltIn {
            let canonical = SubAgentDefinition.makeBuiltIn()
            incoming.name = canonical.name
            incoming.description = canonical.description
        }
        if let idx = list.firstIndex(where: { $0.id == incoming.id }) {
            incoming.sortOrder = list[idx].sortOrder
            list[idx] = incoming
        } else {
            guard list.count < SubAgentLimits.maxCount else {
                logger.warning("[SubAgents] refusing to add '\(incoming.name)' — roster already at \(SubAgentLimits.maxCount)")
                return
            }
            incoming.sortOrder = list.count
            list.append(incoming)
        }
        apply(SubAgentRoster.normalize(list), dirtyIds: [incoming.id])
    }

    /// Delete one definition.
    func removeSubAgent(id: String) {
        guard id != SubAgentDefinition.builtInId else {
            logger.warning("[SubAgents] refusing to delete the built-in definition")
            return
        }
        var list = subAgents
        guard list.contains(where: { $0.id == id }) else { return }
        list.removeAll { $0.id == id }
        subAgents = SubAgentRoster.normalize(list)
        persist()
        Task { await ChatStore.shared.markDirty(recordType: "SubAgentV3", recordId: id, operation: "delete") }
    }

    /// Reorder the custom entries.
    func reorderSubAgents(_ orderedIds: [String]) {
        let byId = Dictionary(uniqueKeysWithValues: subAgents.map { ($0.id, $0) })
        var list: [SubAgentDefinition] = []
        for id in orderedIds where id != SubAgentDefinition.builtInId {
            if let d = byId[id] { list.append(d) }
        }
        for d in subAgents where d.id != SubAgentDefinition.builtInId && !orderedIds.contains(d.id) {
            list.append(d)
        }
        for i in list.indices { list[i].sortOrder = i + 1 }
        let normalized = SubAgentRoster.normalize(list)
        apply(normalized, dirtyIds: normalized.map(\.id))
    }

    /// Clear a dangling group reference.
    func clearModelGroup(_ groupId: String) {
        var list = subAgents
        var touched: [String] = []
        for i in list.indices where list[i].modelGroupId == groupId {
            logger.warning("[SubAgents] '\(list[i].name)' pointed at a removed group — reverting to model-chosen")
            list[i].modelGroupId = nil
            list[i].updatedAt = Date()
            touched.append(list[i].id)
        }
        guard !touched.isEmpty else { return }
        apply(SubAgentRoster.normalize(list), dirtyIds: touched)
    }

    /// Replace the whole roster from an inbound sync merge, WITHOUT re-emitting markDirty - the caller
    /// decides what to push back.
    func applyMergedFromSync(_ roster: [SubAgentDefinition]) {
        subAgents = SubAgentRoster.normalize(roster)
        persist()
    }

    private func apply(_ roster: [SubAgentDefinition], dirtyIds: [String]) {
        subAgents = roster
        persist()
        let live = Set(roster.map(\.id))
        for id in dirtyIds where live.contains(id) {
            Task { await ChatStore.shared.markDirty(recordType: "SubAgentV3", recordId: id, operation: "upsert") }
        }
    }

    /// Re-emit an upsert for every definition.
    func markAllDirty() {
        for d in subAgents {
            Task { await ChatStore.shared.markDirty(recordType: "SubAgentV3", recordId: d.id, operation: "upsert") }
        }
    }
}
