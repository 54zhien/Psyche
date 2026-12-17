//
//  BotRoomPlanStore.swift
//  Psyche - Room shared plan/goal pages, activities log, and plan prompt/reminder core.
//
//  Foundation-only adaptation of OpenMausBot/server/room-plan-store.ts,
//  room-activities.ts and the room plan prompt helpers.
//

import Foundation

// MARK: - Plan Models

enum BotRoomPlanKind: String, Codable, Equatable, Sendable {
    case plan
    case handoff
}

struct BotRoomPlanEditor: Codable, Equatable, Sendable {
    var botId: String
    var name: String
}

struct BotRoomPlanPage: Codable, Equatable, Sendable {
    var slug: String
    var title: String
    var kind: BotRoomPlanKind
    var revision: String
    var content: String
    var updatedAt: String
    var updatedBy: BotRoomPlanEditor?
    var continuesFrom: String?
    var continuedBy: String?

    var byteCount: Int {
        content.utf8.count
    }
}

struct BotRoomPlanSummaryRecord: Codable, Equatable, Sendable {
    var summary: String
    var revision: String
    var updatedBy: BotRoomPlanEditor?

    init(summary: String, revision: String = UUID().uuidString, updatedBy: BotRoomPlanEditor? = nil) {
        self.summary = summary
        self.revision = revision
        self.updatedBy = updatedBy
    }
}

struct BotRoomPlanSnapshot: Equatable, Sendable {
    var summary: BotRoomPlanSummaryRecord?
    var pages: [BotRoomPlanPage]

    static let empty = BotRoomPlanSnapshot(summary: nil, pages: [])

    var isEmpty: Bool {
        (summary == nil || summary?.summary.isEmpty == true) && pages.isEmpty
    }
}

struct BotRoomPlanPageListing: Equatable, Sendable {
    var slug: String
    var title: String
    var kind: BotRoomPlanKind
    var revision: String
    var bytes: Int
    var updatedAt: String
}

enum BotRoomPlanError: Error, Equatable, LocalizedError, Sendable {
    case invalidAction(String)
    case invalidSlug
    case secretInSlug
    case invalidTitle
    case invalidKind
    case contentRequired(String)
    case writeNeedsContent
    case appendNeedsContent
    case byteLimit(kind: String, limit: Int)
    case pageNotFound(String)
    case conflict(String)
    case summaryConflict
    case continuesFromOnlyOnCreate
    case kindCannotChange(String, String)
    case pageLimitExceeded(Int)
    case continuesCycle(String, String)
    case emptySummary

    var errorDescription: String? {
        switch self {
        case .invalidAction(let value):
            return "room_plan action must be list, read, write, append or summary (got '\(value)')."
        case .invalidSlug:
            return "slug must be lowercase letters, digits and hyphens (1-64 characters), starting with a letter or digit."
        case .secretInSlug:
            return "slug must not contain a secret; name the page something else."
        case .invalidTitle:
            return "title must be 1-120 characters."
        case .invalidKind:
            return "kind must be plan or handoff."
        case .contentRequired(let kind):
            return "`\(kind)` pages are limited to \(kind == BotRoomPlanKind.handoff.rawValue ? BotRoomPlanStore.handoffLimit : BotRoomPlanStore.pageLimit) UTF-8 bytes; split it into a linked part 2."
        case .writeNeedsContent:
            return "write needs content."
        case .appendNeedsContent:
            return "append needs content."
        case .byteLimit(let kind, let limit):
            return "`\(kind)` pages are limited to \(limit) UTF-8 bytes; split it into a linked part 2."
        case .pageNotFound(let slug):
            return "No plan page named \(slug)."
        case .conflict:
            return "This page changed after you read it. Merge your changes into the returned content and retry with base_revision set to the returned current_revision."
        case .summaryConflict:
            return "The summary changed after you read it."
        case .continuesFromOnlyOnCreate:
            return "continues_from is only valid when creating a page."
        case .kindCannotChange(let old, let new):
            return "A page's kind cannot change ('\(old)' -> '\(new)')."
        case .pageLimitExceeded(let limit):
            return "A group can have at most \(limit) plan pages."
        case .continuesCycle(let from, let to):
            return "\(from) already continues into \(to)."
        case .emptySummary:
            return "summary needs content."
        }
    }
}

// MARK: - Plan Store

final class BotRoomPlanStore: @unchecked Sendable {
    static let shared = BotRoomPlanStore()

    static let pageLimit: Int = 4096
    static let handoffLimit: Int = 2048
    static let summaryLimit: Int = 600
    static let maxPages: Int = 24
    static let promptLimit: Int = 1200
    static let promptSummaryLimit: Int = 300
    static let pageIndexFallback: String = "Use room_plan action=list for the complete page index."
    static let maxTitleLength: Int = 120

    private struct PlanFile: Codable {
        var version: Int = 1
        var pages: [String: BotRoomPlanPage] = [:]
        var summary: BotRoomPlanSummaryRecord?
    }

    private let lock = NSLock()
    private let baseDirectory: URL?
    private var memory: [String: PlanFile] = [:]

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            self.baseDirectory = support?.appendingPathComponent("Psyche/RoomPlans", isDirectory: true)
        }
    }

    /// In-memory store for tests and previews.
    static func inMemory() -> BotRoomPlanStore {
        BotRoomPlanStore(memoryOnly: true)
    }

    private init(memoryOnly: Bool) {
        self.baseDirectory = memoryOnly ? nil : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Psyche/RoomPlans", isDirectory: true)
    }

    // MARK: Slug / validation helpers

    static func isValidSlug(_ slug: String) -> Bool {
        let pattern = "^[a-z0-9][a-z0-9-]{0,63}$"
        return slug.range(of: pattern, options: .regularExpression) != nil
    }

    static func looksSecret(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.contains("sk-") || lower.contains("ghp_") || lower.contains("bearer ") {
            return true
        }
        if lower.contains("api_key") || lower.contains("apikey") || lower.contains("secret") || lower.contains("password") {
            return true
        }
        return false
    }

    static func redactSecrets(_ value: String) -> String {
        var result = value
        let patterns = [
            "(sk-[A-Za-z0-9_-]{8,})",
            "(ghp_[A-Za-z0-9]{8,})",
            "(?i)(bearer\\s+)[A-Za-z0-9._-]{8,}",
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(
                of: pattern,
                with: "[redacted]",
                options: .regularExpression
            )
        }
        return result
    }

    static func byteLimit(for kind: BotRoomPlanKind) -> Int {
        kind == .handoff ? handoffLimit : pageLimit
    }

    static func utf8Bytes(_ value: String) -> Int {
        value.utf8.count
    }

    /// Clips to at most `limit` UTF-8 bytes without splitting a scalar.
    static func clipBytes(_ value: String, limit: Int) -> String {
        guard limit > 0, utf8Bytes(value) > limit else { return limit > 0 ? value : "" }
        var result = ""
        var used = 0
        for ch in value {
            let bytes = String(ch).utf8.count
            if used + bytes > limit { break }
            result.append(ch)
            used += bytes
        }
        return result
    }

    // MARK: Public API

    func snapshot(roomId: String) -> BotRoomPlanSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let file = loadLocked(roomId: roomId)
        let pages = file.pages.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.slug < rhs.slug
        }
        return BotRoomPlanSnapshot(summary: file.summary, pages: pages)
    }

    func list(roomId: String) -> [BotRoomPlanPageListing] {
        snapshot(roomId: roomId).pages.map { page in
            BotRoomPlanPageListing(
                slug: page.slug,
                title: page.title,
                kind: page.kind,
                revision: page.revision,
                bytes: page.byteCount,
                updatedAt: page.updatedAt
            )
        }
    }

    func read(roomId: String, slug: String) throws -> BotRoomPlanPage {
        lock.lock()
        defer { lock.unlock() }
        let file = loadLocked(roomId: roomId)
        guard let page = file.pages[slug] else {
            throw BotRoomPlanError.pageNotFound(slug)
        }
        return page
    }

    @discardableResult
    func write(
        roomId: String,
        slug rawSlug: String,
        title rawTitle: String? = nil,
        kind rawKind: String? = nil,
        content rawContent: String,
        baseRevision: String? = nil,
        botId: String? = nil,
        botName: String? = nil,
        continuesFrom: String? = nil
    ) throws -> BotRoomPlanPage {
        let slug = Self.redactSecrets(rawSlug).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidSlug(slug) else {
            if Self.looksSecret(rawSlug) { throw BotRoomPlanError.secretInSlug }
            throw BotRoomPlanError.invalidSlug
        }
        let content = Self.redactSecrets(rawContent)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BotRoomPlanError.writeNeedsContent
        }

        lock.lock()
        defer { lock.unlock() }
        var file = loadLocked(roomId: roomId)
        let existing = file.pages[slug]

        let kind: BotRoomPlanKind
        if let rawKind {
            guard let parsed = BotRoomPlanKind(rawValue: rawKind) else {
                throw BotRoomPlanError.invalidKind
            }
            kind = parsed
        } else {
            kind = existing?.kind ?? .plan
        }

        let title: String
        if let rawTitle {
            let cleaned = Self.redactSecrets(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.count <= Self.maxTitleLength else {
                throw BotRoomPlanError.invalidTitle
            }
            title = cleaned
        } else if let existing {
            title = existing.title
        } else {
            title = slug
        }

        let limit = Self.byteLimit(for: kind)
        let byteCount = Self.utf8Bytes(content)
        guard byteCount <= limit else {
            throw BotRoomPlanError.byteLimit(kind: kind.rawValue, limit: limit)
        }

        let editor = Self.editor(botId: botId, botName: botName)

        if let existing {
            if let baseRevision, baseRevision != existing.revision {
                throw BotRoomPlanError.conflict(existing.content)
            }
            if existing.kind != kind {
                throw BotRoomPlanError.kindCannotChange(existing.kind.rawValue, kind.rawValue)
            }
            if continuesFrom != nil {
                throw BotRoomPlanError.continuesFromOnlyOnCreate
            }
            var updated = existing
            updated.title = title
            updated.content = content
            updated.revision = UUID().uuidString
            updated.updatedAt = Self.isoNow()
            updated.updatedBy = editor
            file.pages[slug] = updated
            saveLocked(file, roomId: roomId)
            return updated
        }

        if let baseRevision, !baseRevision.isEmpty {
            throw BotRoomPlanError.conflict("")
        }
        try ensureCapacity(&file, incomingSlug: slug)

        var newPage = BotRoomPlanPage(
            slug: slug,
            title: title,
            kind: kind,
            revision: UUID().uuidString,
            content: content,
            updatedAt: Self.isoNow(),
            updatedBy: editor,
            continuesFrom: continuesFrom.map { Self.redactSecrets($0).trimmingCharacters(in: .whitespacesAndNewlines) },
            continuedBy: nil
        )
        if let from = newPage.continuesFrom, !from.isEmpty {
            if from == slug {
                throw BotRoomPlanError.continuesCycle(slug, slug)
            }
            if var previous = file.pages[from] {
                if previous.continuedBy == slug {
                    throw BotRoomPlanError.continuesCycle(from, slug)
                }
                previous.continuedBy = slug
                previous.updatedAt = Self.isoNow()
                file.pages[from] = previous
            }
        } else {
            newPage.continuesFrom = nil
        }
        file.pages[slug] = newPage
        saveLocked(file, roomId: roomId)
        return newPage
    }

    @discardableResult
    func append(
        roomId: String,
        slug: String,
        content addition: String,
        title rawTitle: String? = nil,
        kind rawKind: String? = nil,
        baseRevision: String? = nil,
        botId: String? = nil,
        botName: String? = nil
    ) throws -> BotRoomPlanPage {
        let addition = Self.redactSecrets(addition)
        guard !addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BotRoomPlanError.appendNeedsContent
        }
        lock.lock()
        defer { lock.unlock() }
        var file = loadLocked(roomId: roomId)
        guard let existing = file.pages[slug] else {
            throw BotRoomPlanError.pageNotFound(slug)
        }
        if let baseRevision, baseRevision != existing.revision {
            throw BotRoomPlanError.conflict(existing.content)
        }
        let merged = existing.content.isEmpty ? addition : existing.content + "\n\n" + addition
        let kind = existing.kind
        let limit = Self.byteLimit(for: kind)
        guard Self.utf8Bytes(merged) <= limit else {
            throw BotRoomPlanError.byteLimit(kind: kind.rawValue, limit: limit)
        }
        if let rawKind, rawKind != existing.kind.rawValue {
            throw BotRoomPlanError.kindCannotChange(existing.kind.rawValue, rawKind)
        }
        var title = existing.title
        if let rawTitle {
            let cleaned = Self.redactSecrets(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.count <= Self.maxTitleLength else {
                throw BotRoomPlanError.invalidTitle
            }
            title = cleaned
        }
        var updated = existing
        updated.title = title
        updated.content = merged
        updated.revision = UUID().uuidString
        updated.updatedAt = Self.isoNow()
        updated.updatedBy = Self.editor(botId: botId, botName: botName)
        file.pages[slug] = updated
        saveLocked(file, roomId: roomId)
        return updated
    }

    @discardableResult
    func writeSummary(
        roomId: String,
        summary rawSummary: String,
        baseRevision: String? = nil,
        botId: String? = nil,
        botName: String? = nil
    ) throws -> BotRoomPlanSummaryRecord {
        let summary = Self.redactSecrets(rawSummary).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw BotRoomPlanError.emptySummary
        }
        guard summary.count <= Self.summaryLimit else {
            throw BotRoomPlanError.byteLimit(kind: "summary", limit: Self.summaryLimit)
        }
        lock.lock()
        defer { lock.unlock() }
        var file = loadLocked(roomId: roomId)
        if let baseRevision, let current = file.summary, baseRevision != current.revision {
            throw BotRoomPlanError.summaryConflict
        }
        let record = BotRoomPlanSummaryRecord(
            summary: summary,
            revision: UUID().uuidString,
            updatedBy: Self.editor(botId: botId, botName: botName)
        )
        file.summary = record
        saveLocked(file, roomId: roomId)
        return record
    }

    func removeRoomPlan(roomId: String) {
        lock.lock()
        defer { lock.unlock() }
        memory.removeValue(forKey: roomId)
        if let url = fileURL(roomId: roomId) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Private

    private static func editor(botId: String?, botName: String?) -> BotRoomPlanEditor? {
        guard let botId, !botId.isEmpty else { return nil }
        return BotRoomPlanEditor(botId: botId, name: botName ?? botId)
    }

    private static func isoNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    private func ensureCapacity(_ file: inout PlanFile, incomingSlug: String) throws {
        guard file.pages.count >= Self.maxPages else { return }
        // Only handoff pages may evict, and only the oldest handoff page.
        let handoffs = file.pages.values
            .filter { $0.kind == .handoff }
            .sorted { $0.updatedAt < $1.updatedAt }
        guard let oldest = handoffs.first else {
            throw BotRoomPlanError.pageLimitExceeded(Self.maxPages)
        }
        file.pages.removeValue(forKey: oldest.slug)
        if let from = oldest.continuesFrom, var previous = file.pages[from], previous.continuedBy == oldest.slug {
            previous.continuedBy = nil
            previous.updatedAt = Self.isoNow()
            file.pages[from] = previous
        }
        if let next = oldest.continuedBy, var following = file.pages[next], following.continuesFrom == oldest.slug {
            following.continuesFrom = nil
            following.updatedAt = Self.isoNow()
            file.pages[next] = following
        }
        _ = incomingSlug
    }

    private func sanitizedRoomFileComponent(_ roomId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = roomId.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "_"
        }.joined()
        return mapped.isEmpty ? "room" : mapped
    }

    private func fileURL(roomId: String) -> URL? {
        guard let baseDirectory else { return nil }
        return baseDirectory.appendingPathComponent("room-\(sanitizedRoomFileComponent(roomId)).json")
    }

    private func loadLocked(roomId: String) -> PlanFile {
        if let cached = memory[roomId] {
            return cached
        }
        guard let url = fileURL(roomId: roomId),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PlanFile.self, from: data) else {
            return PlanFile()
        }
        memory[roomId] = decoded
        return decoded
    }

    private func saveLocked(_ file: PlanFile, roomId: String) {
        memory[roomId] = file
        guard let url = fileURL(roomId: roomId) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Plans & Goal Prompt Core

enum BotRoomPlanPrompt {
    static let header = "\n\nRoom plan (shared by every bot in this group):"
    static let handoffReminder = "Your room context is near compaction or was asked to reset. Before ending this turn, write a concise kind=handoff page with where you got to, what comes next and what must not be forgotten."
    static let toolGuidance = "Use room_plan action=read for a page you need. Before changing one, pass the revision you read as base_revision; on conflict, merge into the returned current content. Use action=append for conflict-free additions and keep the one-paragraph summary current."
    static let handoffReadHint = "Read the latest handoff page when picking up work after a reset or model change."

    static func pageLabel(_ page: BotRoomPlanPage) -> String {
        page.kind == .handoff ? "\(page.title) [\(page.slug)] (handoff)" : "\(page.title) [\(page.slug)]"
    }

    /// Builds the room plan prompt block, mirroring upstream `planPrompt`.
    /// Returns an empty string when the room has no goal, summary or pages.
    static func prompt(
        room: BotRoom,
        snapshot: BotRoomPlanSnapshot,
        toolGuidance: Bool = true,
        handoffReminder: Bool = false
    ) -> String {
        let goal = room.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let summaryText = (snapshot.summary?.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if goal.isEmpty && summaryText.isEmpty && snapshot.pages.isEmpty && !(toolGuidance && handoffReminder) {
            return ""
        }
        var lines: [String] = []
        if !goal.isEmpty {
            lines.append("Goal: " + BotRoomPlanStore.clipBytes(goal, limit: BotRoomPlanStore.promptSummaryLimit))
        }
        if !summaryText.isEmpty {
            let clipped = BotRoomPlanStore.clipBytes(summaryText, limit: BotRoomPlanStore.promptSummaryLimit)
            lines.append("Summary: " + clipped)
        }
        if !snapshot.pages.isEmpty {
            var pageLine = "Pages: " + snapshot.pages.map(pageLabel).joined(separator: "; ")
            let budget = max(0, BotRoomPlanStore.promptLimit - 200)
            if BotRoomPlanStore.utf8Bytes(pageLine) > budget {
                var kept: [String] = []
                for page in snapshot.pages {
                    let candidate = kept + [pageLabel(page)]
                    let line = "Pages: " + candidate.joined(separator: "; ")
                    if BotRoomPlanStore.utf8Bytes(line) > budget { break }
                    kept.append(pageLabel(page))
                }
                pageLine = "Pages: " + kept.joined(separator: "; ")
                if kept.count < snapshot.pages.count {
                    pageLine += " " + BotRoomPlanStore.pageIndexFallback
                }
            }
            lines.append(pageLine)
        }
        if toolGuidance {
            lines.append(Self.toolGuidance)
        }
        if handoffReminder {
            lines.append(Self.handoffReminder)
        }
        if !snapshot.pages.contains(where: { $0.kind == .handoff }) {
            lines.append(handoffReadHint)
        }
        var text = header + "\n" + lines.joined(separator: "\n")
        if BotRoomPlanStore.utf8Bytes(text) > BotRoomPlanStore.promptLimit {
            text = BotRoomPlanStore.clipBytes(text, limit: BotRoomPlanStore.promptLimit)
        }
        return text
    }

    /// Reminder appended when a bot should persist a handoff before reset.
    static func reminder(room: BotRoom, snapshot: BotRoomPlanSnapshot, nearReset: Bool) -> String {
        guard nearReset else { return "" }
        let hasHandoff = snapshot.pages.contains { $0.kind == .handoff }
        var lines: [String] = [handoffReminder]
        if let latest = snapshot.pages.first(where: { $0.kind == .handoff }) {
            lines.append("Latest handoff: \(latest.title) [\(latest.slug)].")
        } else if hasHandoff {
            lines.append(handoffReadHint)
        }
        if !room.goal.isEmpty {
            lines.append("Room goal: \(BotRoomPlanStore.clipBytes(room.goal, limit: 200))")
        }
        return "\n" + lines.joined(separator: "\n")
    }
}

// MARK: - Activity Log Core (adapted from room-activities.ts)

final class BotRoomActivityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: [String: [String: BotRoomActivity]]] = [:]
    private let maxEntriesPerRoom: Int

    init(maxEntriesPerRoom: Int = BotRoom.maxActivityEntries) {
        self.maxEntriesPerRoom = max(1, maxEntriesPerRoom)
    }

    /// Records a bot's activity. Returns false when unchanged (default idle).
    @discardableResult
    func set(
        roomId: String,
        botId: String,
        threadId: String = "",
        activity: BotRoomActivity
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var bots = store[roomId] ?? [:]
        var threads = bots[botId] ?? [:]
        let previous = threads[threadId] ?? .idle
        guard previous != activity else { return false }
        if activity == .idle {
            threads.removeValue(forKey: threadId)
        } else {
            threads[threadId] = activity
        }
        if threads.isEmpty {
            bots.removeValue(forKey: botId)
        } else {
            bots[botId] = threads
        }
        if bots.isEmpty {
            store.removeValue(forKey: roomId)
        } else {
            store[roomId] = bots
        }
        return true
    }

    /// Activity for a bot on a thread (or the default idle state).
    func of(roomId: String, botId: String, threadId: String = "") -> BotRoomActivityState {
        lock.lock()
        defer { lock.unlock() }
        let activity = store[roomId]?[botId]?[threadId] ?? .idle
        return BotRoomActivityState(activity: activity)
    }

    /// All thread activities for a bot.
    func activities(roomId: String, botId: String) -> [String: BotRoomActivity] {
        lock.lock()
        defer { lock.unlock() }
        return store[roomId]?[botId] ?? [:]
    }

    /// Threads where the bot is busy (non-idle activity).
    func busyThreads(roomId: String, botId: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let threads = store[roomId]?[botId] else { return [] }
        return threads.keys.filter { threads[$0]?.isBusy == true }.sorted()
    }

    func busyIn(roomId: String, botId: String, threadId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let threads = store[roomId]?[botId]
        return threads?[threadId]?.isBusy == true || threads?[""]?.isBusy == true
    }

    func forget(roomId: String, botId: String) {
        lock.lock()
        defer { lock.unlock() }
        store[roomId]?.removeValue(forKey: botId)
        if store[roomId]?.isEmpty == true {
            store.removeValue(forKey: roomId)
        }
    }

    func forgetRoom(_ roomId: String) {
        lock.lock()
        defer { lock.unlock() }
        store.removeValue(forKey: roomId)
    }

    /// Entries for the persisted room activity log, newest last.
    func entries(roomId: String) -> [BotRoomActivityEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let bots = store[roomId] else { return [] }
        var result: [BotRoomActivityEntry] = []
        for (botId, threads) in bots {
            for (threadId, activity) in threads {
                result.append(BotRoomActivityEntry(
                    botId: botId,
                    threadId: threadId,
                    activity: activity,
                    at: 0
                ))
            }
        }
        return result.sorted { $0.botId < $1.botId || ($0.botId == $1.botId && $0.threadId < $1.threadId) }
    }
}
