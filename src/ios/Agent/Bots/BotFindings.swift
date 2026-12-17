//
//  BotFindings.swift
//  Psyche - Per-bot findings store & cross-bot read tool (Agent/Bots)
//
//  Port of OpenBot `shared/bot-findings.ts` (`READ_BOT_FINDINGS_TOOL`,
//  `BOT_FINDINGS_LIMITS`, `BotFindings` response shape) adapted to Psyche's
//  local roster reachability (`BotPeerRoster.canReach` / `reachRefusal`).
//
//  Foundation-only on purpose: typechecks standalone via
//    xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift \
//      src/ios/Agent/Bots/BotHandoffLedger.swift \
//      src/ios/Agent/Bots/BotFindings.swift \
//      src/ios/PsycheTests/Standalone/BotHandoffTickChecks.swift
//

import Foundation

// MARK: - Limits

enum BotFindingsLimits {
    /// `BOT_FINDINGS_LIMITS.bots`: bots read in one call.
    static let bots = 20
    /// `BOT_FINDINGS_LIMITS.items`: open items per bot, newest first.
    static let items = 20
    /// `BOT_FINDINGS_LIMITS.routines`: routine results per bot, newest first.
    static let routines = 5

    /// Per-bot storage caps so the file store stays bounded.
    static let maxStoredItemsPerBot = 200
    static let maxStoredRoutinesPerBot = 50

    static let titleMax = 200
    static let detailMax = 2_000
    static let checkInIdMax = 200
    static let botNameMax = 120
    static let statusMax = 40
    static let routineNameMax = 200
    static let routineSummaryMax = 500
    static let sourceAppMax = 120
    static let sourceRefMax = 500
    static let sourceLinkMax = 1_000
    static let stringIdMax = 200
}

// MARK: - Models

enum BotFindingOrigin: String, Codable, Equatable, Sendable {
    case proactive
    case routine
    case checkIn = "check_in"
    case manual
    case handoff
    case imported
}

/// Where a finding came from: who raised it, which run/thread produced it,
/// and which outside app/ref/link backs it.
struct BotFindingProvenance: Codable, Equatable, Sendable {
    var origin: BotFindingOrigin
    var raisedByBotId: String
    var raisedByBotName: String
    var routineName: String?
    var sourceThreadId: String?
    var sourceHandoffId: String?
    var sourceApp: String?
    var sourceRef: String?
    var sourceLink: String?
    var recordedAt: TimeInterval?

    init(
        origin: BotFindingOrigin = .manual,
        raisedByBotId: String,
        raisedByBotName: String,
        routineName: String? = nil,
        sourceThreadId: String? = nil,
        sourceHandoffId: String? = nil,
        sourceApp: String? = nil,
        sourceRef: String? = nil,
        sourceLink: String? = nil,
        recordedAt: TimeInterval? = nil
    ) {
        self.origin = origin
        self.raisedByBotId = raisedByBotId
        self.raisedByBotName = raisedByBotName
        self.routineName = routineName
        self.sourceThreadId = sourceThreadId
        self.sourceHandoffId = sourceHandoffId
        self.sourceApp = sourceApp
        self.sourceRef = sourceRef
        self.sourceLink = sourceLink
        self.recordedAt = recordedAt
    }
}

/// `FoundItem` from OpenBot, with Swift epoch timestamps and provenance.
struct BotFindingItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let botId: String
    let botName: String
    let checkInId: String
    var title: String
    var detail: String
    var status: String
    var pingId: String?
    var deliveredAt: TimeInterval?
    var resolvedAt: TimeInterval?
    let createdAt: TimeInterval
    var provenance: BotFindingProvenance

    var sourceApp: String? { provenance.sourceApp }
    var sourceRef: String? { provenance.sourceRef }
    var sourceLink: String? { provenance.sourceLink }

    var isOpen: Bool {
        let normalized = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized != "resolved"
            && normalized != "dismissed"
            && normalized != "closed"
            && normalized != "archived"
    }

    init(
        id: String,
        botId: String,
        botName: String,
        checkInId: String,
        title: String,
        detail: String,
        status: String = "open",
        pingId: String? = nil,
        deliveredAt: TimeInterval? = nil,
        resolvedAt: TimeInterval? = nil,
        createdAt: TimeInterval,
        provenance: BotFindingProvenance
    ) {
        self.id = id
        self.botId = botId
        self.botName = botName
        self.checkInId = checkInId
        self.title = title
        self.detail = detail
        self.status = status
        self.pingId = pingId
        self.deliveredAt = deliveredAt
        self.resolvedAt = resolvedAt
        self.createdAt = createdAt
        self.provenance = provenance
    }
}

/// Input for writing one finding; the store fills id/timestamps and clips text.
struct BotFindingDraft: Equatable, Sendable {
    var id: String?
    let botId: String
    let botName: String
    let title: String
    let detail: String
    var checkInId: String
    var status: String
    var pingId: String?
    var deliveredAt: TimeInterval?
    var resolvedAt: TimeInterval?
    var createdAt: TimeInterval?
    var provenance: BotFindingProvenance

    init(
        id: String? = nil,
        botId: String,
        botName: String,
        title: String,
        detail: String,
        checkInId: String = "",
        status: String = "open",
        pingId: String? = nil,
        deliveredAt: TimeInterval? = nil,
        resolvedAt: TimeInterval? = nil,
        createdAt: TimeInterval? = nil,
        provenance: BotFindingProvenance
    ) {
        self.id = id
        self.botId = botId
        self.botName = botName
        self.title = title
        self.detail = detail
        self.checkInId = checkInId
        self.status = status
        self.pingId = pingId
        self.deliveredAt = deliveredAt
        self.resolvedAt = resolvedAt
        self.createdAt = createdAt
        self.provenance = provenance
    }
}

enum BotFindingsWriteError: Error, Equatable, Sendable {
    case emptyBotId
    case emptyTitle
}

enum BotProactiveOutcome: String, Codable, Equatable, Sendable {
    case quiet
    case raised
    case failed
}

/// `LastProactiveRun` from OpenBot.
struct BotLastProactiveRun: Codable, Equatable, Sendable {
    let outcome: BotProactiveOutcome
    let at: TimeInterval
    let itemsRaised: Int
}

/// `RoutineResult` from OpenBot.
struct BotRoutineResult: Codable, Equatable, Sendable {
    let routine: String
    let outcome: String
    let at: TimeInterval
    let summary: String?
}

/// `BotFinding` from OpenBot: what one bot found for the person.
struct BotFindingSummary: Codable, Equatable, Sendable {
    let botId: String
    let botName: String
    let openItems: [BotFindingItem]
    let lastProactive: BotLastProactiveRun?
    let recentRoutines: [BotRoutineResult]

    var bot: BotFindingBotRef {
        BotFindingBotRef(id: botId, name: botName)
    }
}

struct BotFindingBotRef: Codable, Equatable, Sendable {
    let id: String
    let name: String
}

/// One bot the call asked for and could not read, and why.
struct BotFindingRefusal: Codable, Equatable, Sendable {
    let bot: String
    let botName: String?
    let why: String
}

/// `BotFindings` from OpenBot: the tool's answer.
struct BotFindingsResponse: Codable, Equatable, Sendable {
    let findings: [BotFindingSummary]
    let refused: [BotFindingRefusal]?
}

/// Stored record per bot (open/resolved items, proactive run, routine results).
struct BotFindingsRecord: Codable, Equatable, Sendable {
    var botId: String
    var botName: String
    var items: [BotFindingItem]
    var lastProactive: BotLastProactiveRun?
    var recentRoutines: [BotRoutineResult]
    var updatedAt: TimeInterval
}

// MARK: - Injectable File Store

struct BotFindingsFileStore: Sendable {
    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load() throws -> [BotFindingsRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return [] }
        return try JSONDecoder().decode([BotFindingsRecord].self, from: data)
    }

    func save(_ records: [BotFindingsRecord]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(records)
        try data.write(to: fileURL, options: [.atomic])
    }
}

// MARK: - Store

/// Actor-isolated per-bot findings store: write/list/read latest with
/// timestamps, provenance, and bounded retention.
actor BotFindingsStore {
    private let clock: @Sendable () -> TimeInterval
    private let makeId: @Sendable () -> String
    private let fileStore: BotFindingsFileStore?
    private var records: [String: BotFindingsRecord] = [:]
    private var persistenceError: String?

    init(
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString },
        fileURL: URL? = nil
    ) {
        self.clock = now
        self.makeId = idGenerator
        self.fileStore = fileURL.map { BotFindingsFileStore(fileURL: $0) }
        if let fileStore, let loaded = try? fileStore.load() {
            var map: [String: BotFindingsRecord] = [:]
            for record in loaded {
                map[record.botId] = record
            }
            self.records = map
        }
    }

    // MARK: Writes

    @discardableResult
    func writeItem(_ draft: BotFindingDraft) throws -> BotFindingItem {
        let botId = draft.botId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !botId.isEmpty else { throw BotFindingsWriteError.emptyBotId }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw BotFindingsWriteError.emptyTitle }

        let current = clock()
        let trimmedBotName = draft.botName.trimmingCharacters(in: .whitespacesAndNewlines)
        let botName = Self.clip(trimmedBotName.isEmpty ? botId : trimmedBotName, max: BotFindingsLimits.botNameMax)
        let candidateId = draft.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = candidateId.isEmpty ? makeId() : candidateId

        var provenance = draft.provenance
        provenance.raisedByBotId = Self.clip(provenance.raisedByBotId, max: BotFindingsLimits.stringIdMax)
        provenance.raisedByBotName = Self.clip(
            provenance.raisedByBotName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? botName
                : provenance.raisedByBotName,
            max: BotFindingsLimits.botNameMax
        )
        provenance.routineName = Self.clipOptional(provenance.routineName, max: BotFindingsLimits.routineNameMax)
        provenance.sourceThreadId = Self.clipOptional(provenance.sourceThreadId, max: BotFindingsLimits.stringIdMax)
        provenance.sourceHandoffId = Self.clipOptional(provenance.sourceHandoffId, max: BotFindingsLimits.stringIdMax)
        provenance.sourceApp = Self.clipOptional(provenance.sourceApp, max: BotFindingsLimits.sourceAppMax)
        provenance.sourceRef = Self.clipOptional(provenance.sourceRef, max: BotFindingsLimits.sourceRefMax)
        provenance.sourceLink = Self.clipOptional(provenance.sourceLink, max: BotFindingsLimits.sourceLinkMax)
        provenance.recordedAt = provenance.recordedAt ?? current

        let statusRaw = draft.status.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BotFindingItem(
            id: id,
            botId: botId,
            botName: botName,
            checkInId: Self.clip(draft.checkInId.trimmingCharacters(in: .whitespacesAndNewlines), max: BotFindingsLimits.checkInIdMax),
            title: Self.clip(title, max: BotFindingsLimits.titleMax),
            detail: Self.clip(draft.detail.trimmingCharacters(in: .whitespacesAndNewlines), max: BotFindingsLimits.detailMax),
            status: Self.clip(statusRaw.isEmpty ? "open" : statusRaw, max: BotFindingsLimits.statusMax),
            pingId: Self.clipOptional(draft.pingId, max: BotFindingsLimits.stringIdMax),
            deliveredAt: draft.deliveredAt,
            resolvedAt: draft.resolvedAt,
            createdAt: draft.createdAt ?? current,
            provenance: provenance
        )

        var record = records[botId] ?? BotFindingsRecord(
            botId: botId,
            botName: botName,
            items: [],
            lastProactive: nil,
            recentRoutines: [],
            updatedAt: current
        )
        record.botName = botName
        if let index = record.items.firstIndex(where: { $0.id == id }) {
            record.items[index] = item
        } else {
            record.items.append(item)
        }
        record.items = Array(Self.sortedItems(record.items).prefix(BotFindingsLimits.maxStoredItemsPerBot))
        record.updatedAt = current
        records[botId] = record
        persist()
        return item
    }

    @discardableResult
    func recordProactiveRun(
        botId: String,
        botName: String,
        outcome: BotProactiveOutcome,
        itemsRaised: Int,
        at: TimeInterval? = nil
    ) -> Bool {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        let current = clock()
        let name = Self.resolvedBotName(botName, fallbackId: key)
        var record = records[key] ?? BotFindingsRecord(
            botId: key,
            botName: name,
            items: [],
            lastProactive: nil,
            recentRoutines: [],
            updatedAt: current
        )
        record.botName = name
        record.lastProactive = BotLastProactiveRun(
            outcome: outcome,
            at: at ?? current,
            itemsRaised: max(0, itemsRaised)
        )
        record.updatedAt = current
        records[key] = record
        persist()
        return true
    }

    @discardableResult
    func recordRoutineResult(
        botId: String,
        botName: String,
        routine: String,
        outcome: String,
        summary: String? = nil,
        at: TimeInterval? = nil
    ) -> Bool {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        let routineName = routine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !routineName.isEmpty else { return false }
        let current = clock()
        let name = Self.resolvedBotName(botName, fallbackId: key)
        var record = records[key] ?? BotFindingsRecord(
            botId: key,
            botName: name,
            items: [],
            lastProactive: nil,
            recentRoutines: [],
            updatedAt: current
        )
        record.botName = name
        let outcomeRaw = outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = BotRoutineResult(
            routine: Self.clip(routineName, max: BotFindingsLimits.routineNameMax),
            outcome: Self.clip(outcomeRaw.isEmpty ? "succeeded" : outcomeRaw, max: BotFindingsLimits.statusMax),
            at: at ?? current,
            summary: Self.clipOptional(summary, max: BotFindingsLimits.routineSummaryMax)
        )
        record.recentRoutines.append(result)
        record.recentRoutines = Array(Self.sortedRoutines(record.recentRoutines).prefix(BotFindingsLimits.maxStoredRoutinesPerBot))
        record.updatedAt = current
        records[key] = record
        persist()
        return true
    }

    /// Marks one stored finding resolved (it stops appearing in open items).
    @discardableResult
    func resolveItem(botId: String, itemId: String, resolvedAt: TimeInterval? = nil) -> Bool {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var record = records[key],
              let index = record.items.firstIndex(where: { $0.id == itemId }) else {
            return false
        }
        let current = clock()
        record.items[index].status = "resolved"
        record.items[index].resolvedAt = resolvedAt ?? current
        record.updatedAt = current
        records[key] = record
        persist()
        return true
    }

    @discardableResult
    func removeBot(botId: String) -> Bool {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard records.removeValue(forKey: key) != nil else { return false }
        persist()
        return true
    }

    // MARK: Reads

    /// Open (or all) items for one bot, newest first, capped by `limit`.
    func listItems(
        botId: String,
        limit: Int = BotFindingsLimits.items,
        includeResolved: Bool = false
    ) -> [BotFindingItem] {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = records[key]?.items ?? []
        let filtered = includeResolved ? items : items.filter { $0.isOpen }
        return Array(Self.sortedItems(filtered).prefix(max(0, limit)))
    }

    func latestItem(botId: String, includeResolved: Bool = true) -> BotFindingItem? {
        listItems(botId: botId, limit: 1, includeResolved: includeResolved).first
    }

    /// What the cross-bot read tool reports for one bot.
    func summary(botId: String, fallbackName: String? = nil) -> BotFindingSummary {
        let key = botId.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = records[key]
        let name = Self.resolvedBotName(record?.botName ?? fallbackName ?? "", fallbackId: key)
        let openItems = Array(Self.sortedItems((record?.items ?? []).filter { $0.isOpen }).prefix(BotFindingsLimits.items))
        let routines = Array(Self.sortedRoutines(record?.recentRoutines ?? []).prefix(BotFindingsLimits.routines))
        return BotFindingSummary(
            botId: key,
            botName: name,
            openItems: openItems,
            lastProactive: record?.lastProactive,
            recentRoutines: routines
        )
    }

    func recordSnapshot(botId: String) -> BotFindingsRecord? {
        records[botId.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    func allRecords() -> [BotFindingsRecord] {
        records.values.sorted { $0.botId < $1.botId }
    }

    func lastPersistenceError() -> String? {
        persistenceError
    }

    // MARK: Helpers

    private static func sortedItems(_ items: [BotFindingItem]) -> [BotFindingItem] {
        items.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id < $1.id
        }
    }

    private static func sortedRoutines(_ routines: [BotRoutineResult]) -> [BotRoutineResult] {
        routines.sorted {
            if $0.at != $1.at { return $0.at > $1.at }
            return $0.routine < $1.routine
        }
    }

    private static func resolvedBotName(_ raw: String, fallbackId: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clip(trimmed.isEmpty ? fallbackId : trimmed, max: BotFindingsLimits.botNameMax)
    }

    private static func clip(_ value: String, max: Int) -> String {
        guard max > 0 else { return "" }
        return value.count > max ? String(value.prefix(max)) : value
    }

    private static func clipOptional(_ value: String?, max: Int) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return clip(trimmed, max: max)
    }

    private func persist() {
        guard let fileStore else { return }
        let ordered = records.values.sorted { $0.botId < $1.botId }
        do {
            try fileStore.save(ordered)
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }
}

// MARK: - Cross-Bot Read Tool (OpenBot `openbot_read_bot_findings`)

enum BotFindingsTool {
    /// Psyche tool name; `openbot_read_bot_findings` is accepted as an alias.
    static let readToolName = "read_bot_findings"
    static let upstreamReadToolName = "openbot_read_bot_findings"
    static let acceptedToolNames: Set<String> = [readToolName, upstreamReadToolName]

    /// Parses `bot_ids` (array or single string), `bots`, or `bot_id`. Returns
    /// nil when no target was named (read every reachable peer).
    static func parseTargets(_ args: [String: Any]) -> [String]? {
        var raw: [String] = []
        if let array = args["bot_ids"] as? [String] {
            raw = array
        } else if let array = args["bot_ids"] as? [Any] {
            raw = array.compactMap { $0 as? String }
        } else if let single = args["bot_ids"] as? String {
            raw = [single]
        } else if let array = args["bots"] as? [String] {
            raw = array
        } else if let array = args["bots"] as? [Any] {
            raw = array.compactMap { $0 as? String }
        } else if let single = args["bot_id"] as? String {
            raw = [single]
        } else {
            return nil
        }
        let cleaned = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Pure read: only the bots this asking bot can reach right now are read;
    /// explicitly requested unreachable/unknown bots get a `refused` entry
    /// naming the bot and why. Reachability is re-evaluated on every call.
    static func readFindings(
        askingBot: BotRosterMember,
        rosterMembers: [BotRosterMember],
        requestedTargets: [String]?,
        store: BotFindingsStore
    ) async -> BotFindingsResponse {
        var findings: [BotFindingSummary] = []
        var refused: [BotFindingRefusal] = []
        var seen: Set<String> = []

        func refuse(_ bot: String, _ botName: String?, _ why: String) {
            guard refused.count < BotFindingsLimits.bots else { return }
            refused.append(BotFindingRefusal(bot: bot, botName: botName, why: why))
        }

        let cleanedTargets = (requestedTargets ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if !cleanedTargets.isEmpty {
            for raw in cleanedTargets {
                switch BotPeerRoster.resolveTeammate(rosterMembers, from: askingBot, raw: raw) {
                case .error(let message):
                    refuse(raw, nil, message)
                case .resolved(let targetId, _):
                    guard seen.insert(targetId).inserted else { continue }
                    guard let target = rosterMembers.first(where: { $0.id == targetId }) else {
                        refuse(targetId, nil, "Bot '\(targetId)' was not found.")
                        continue
                    }
                    if let why = BotPeerRoster.reachRefusal(from: askingBot, target: target) {
                        refuse(target.id, target.name, why)
                        continue
                    }
                    guard findings.count < BotFindingsLimits.bots else { continue }
                    let summary = await store.summary(botId: target.id, fallbackName: target.name)
                    findings.append(summary)
                }
            }
        } else {
            let reachable = BotPeerRoster.reachablePeers(rosterMembers, from: askingBot)
            for target in reachable {
                guard seen.insert(target.id).inserted else { continue }
                guard findings.count < BotFindingsLimits.bots else { break }
                let summary = await store.summary(botId: target.id, fallbackName: target.name)
                findings.append(summary)
            }
        }

        return BotFindingsResponse(
            findings: findings,
            refused: refused.isEmpty ? nil : refused
        )
    }

    /// Tool execution handler: returns `(output, success)` matching Psyche's
    /// `execute*` convention. The output is JSON with `ok: true` plus the
    /// OpenBot-shaped `findings` (and `refused` when any bot was refused).
    static func handleRead(
        args: [String: Any],
        askingBot: BotRosterMember,
        rosterMembers: [BotRosterMember],
        store: BotFindingsStore
    ) async -> (output: String, success: Bool) {
        let targets = parseTargets(args)
        let response = await readFindings(
            askingBot: askingBot,
            rosterMembers: rosterMembers,
            requestedTargets: targets,
            store: store
        )
        return (encode(response), true)
    }

    // MARK: JSON Encoding (OpenBot `BotFindings` shape + `ok`)

    static func encode(_ response: BotFindingsResponse) -> String {
        var root: [String: Any] = [
            "ok": true,
            "findings": response.findings.map { summaryObject($0) }
        ]
        if let refused = response.refused, !refused.isEmpty {
            root["refused"] = refused.map { entry -> [String: Any] in
                var object: [String: Any] = [
                    "bot": entry.botName ?? entry.bot,
                    "botId": entry.bot,
                    "why": entry.why
                ]
                if let name = entry.botName { object["botName"] = name }
                return object
            }
        }
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"error\":\"Unable to encode bot findings.\"}"
        }
        return string
    }

    private static func summaryObject(_ summary: BotFindingSummary) -> [String: Any] {
        let bot: [String: Any] = [
            "id": summary.botId,
            "name": summary.botName
        ]
        let lastProactive: Any
        if let run = summary.lastProactive {
            lastProactive = self.lastProactiveObject(run)
        } else {
            lastProactive = NSNull()
        }
        return [
            "bot": bot,
            "openItems": summary.openItems.map { itemObject($0) },
            "lastProactive": lastProactive,
            "recentRoutines": summary.recentRoutines.map { routineObject($0) }
        ]
    }

    private static func itemObject(_ item: BotFindingItem) -> [String: Any] {
        let provenance: [String: Any] = [
            "origin": item.provenance.origin.rawValue,
            "raisedByBotId": item.provenance.raisedByBotId,
            "raisedByBotName": item.provenance.raisedByBotName,
            "routineName": jsonOrNull(item.provenance.routineName),
            "sourceThreadId": jsonOrNull(item.provenance.sourceThreadId),
            "sourceHandoffId": jsonOrNull(item.provenance.sourceHandoffId),
            "sourceApp": jsonOrNull(item.provenance.sourceApp),
            "sourceRef": jsonOrNull(item.provenance.sourceRef),
            "sourceLink": jsonOrNull(item.provenance.sourceLink),
            "recordedAt": jsonOrNull(isoStringOptional(item.provenance.recordedAt))
        ]
        return [
            "id": item.id,
            "botId": item.botId,
            "botName": item.botName,
            "checkInId": item.checkInId,
            "title": item.title,
            "detail": item.detail,
            "sourceApp": jsonOrNull(item.sourceApp),
            "sourceRef": jsonOrNull(item.sourceRef),
            "sourceLink": jsonOrNull(item.sourceLink),
            "status": item.status,
            "pingId": jsonOrNull(item.pingId),
            "deliveredAt": jsonOrNull(isoStringOptional(item.deliveredAt)),
            "resolvedAt": jsonOrNull(isoStringOptional(item.resolvedAt)),
            "createdAt": isoString(item.createdAt),
            "provenance": provenance
        ]
    }

    private static func lastProactiveObject(_ run: BotLastProactiveRun) -> [String: Any] {
        [
            "outcome": run.outcome.rawValue,
            "at": isoString(run.at),
            "itemsRaised": run.itemsRaised
        ]
    }

    private static func routineObject(_ routine: BotRoutineResult) -> [String: Any] {
        [
            "routine": routine.routine,
            "outcome": routine.outcome,
            "at": isoString(routine.at),
            "summary": jsonOrNull(routine.summary)
        ]
    }

    private static func jsonOrNull(_ value: String?) -> Any {
        if let value { return value }
        return NSNull()
    }

    private static func isoString(_ timestamp: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private static func isoStringOptional(_ timestamp: TimeInterval?) -> String? {
        guard let timestamp else { return nil }
        return isoString(timestamp)
    }
}
