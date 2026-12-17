import Foundation

// Bot memory upkeep: injectable workspace store, capture/dream planners, pressure
// estimate and a deterministic upkeep scheduler adapted from OpenMausBot's
// memory-upkeep.ts, memory-capture.ts, memory-dream.ts and memory-pressure.ts.
//
// Foundation-only and deterministic: every file operation is rooted at an
// injected bot memory directory (`bots/<botId>/memory` in the app), and every
// "now"/today value is passed in. No LLM is called directly: calls that need a
// model take an injected closure and degrade safely (never trap) when it returns
// nil.

// MARK: - Pressure

enum BotMemoryPressure {
    enum Level: String, Equatable {
        case normal
        case elevated
        case critical
    }

    struct Estimate: Equatable {
        var usedBytes: Int
        var limitBytes: Int
        var usedFraction: Double
        var level: Level
        var shouldTrim: Bool
    }

    static let elevatedThreshold = 0.75
    static let criticalThreshold = 0.90

    static func estimate(usedBytes: Int, limitBytes: Int) -> Estimate {
        let limit = max(1, limitBytes)
        let used = max(0, usedBytes)
        let fraction = Double(used) / Double(limit)
        let level: Level
        if fraction >= criticalThreshold {
            level = .critical
        } else if fraction >= elevatedThreshold {
            level = .elevated
        } else {
            level = .normal
        }
        return Estimate(usedBytes: used, limitBytes: limit, usedFraction: fraction, level: level, shouldTrim: fraction >= criticalThreshold)
    }

    static func estimate(memoryText: String, maxLines: Int = BotMemoryCore.maxLines, maxBytes: Int = BotMemoryCore.maxBytes) -> Estimate {
        let bytesFraction = Double(memoryText.utf8.count) / Double(max(1, maxBytes))
        let linesFraction = Double(BotMemoryCore.memoryLineCount(memoryText)) / Double(max(1, maxLines))
        let worst = max(bytesFraction, linesFraction)
        let level: Level
        if worst >= criticalThreshold {
            level = .critical
        } else if worst >= elevatedThreshold {
            level = .elevated
        } else {
            level = .normal
        }
        return Estimate(
            usedBytes: memoryText.utf8.count,
            limitBytes: max(1, maxBytes),
            usedFraction: worst,
            level: level,
            shouldTrim: worst >= criticalThreshold || BotMemoryCore.memoryOverBudget(memoryText, maxLines: maxLines, maxBytes: maxBytes)
        )
    }
}

// MARK: - Policy and scheduler

struct BotMemoryUpkeepPolicy: Equatable {
    var maxCoreEntries: Int = 500
    var topicMaxBytes: Int = 64 * 1024
    var maxTopicChecks: Int = 4
    var tidyCheckSeconds: TimeInterval = 600
    var minEntriesForContradictions: Int = 5
    var maxPendingThreads: Int = 50
    var ideasForSeconds: TimeInterval = 24 * 3600
    var maxCaptureTurns: Int = 6
    var maxCaptureCallTurns: Int = 12
    var maxCaptureCallBytes: Int = 24_000
    var captureGatherSeconds: TimeInterval = 15
    var modelTimeoutSeconds: TimeInterval = 60
    var dreamTimeoutSeconds: TimeInterval = 180
    var organizeMinEntries: Int = 30
    var organizeMinIntervalSeconds: TimeInterval = 24 * 3600
    var maxDreamConversations: Int = 8
    var tidyHour: Int? = nil
}

enum BotMemoryUpkeepTask: Equatable {
    case tidy(reason: String)
    case organize(reason: String)
    case capture(reason: String)
    case dream(reason: String)

    var kindName: String {
        switch self {
        case .tidy: return "tidy"
        case .organize: return "organize"
        case .capture: return "capture"
        case .dream: return "dream"
        }
    }

    var reason: String {
        switch self {
        case .tidy(let reason), .organize(let reason), .capture(let reason), .dream(let reason):
            return reason
        }
    }
}

struct BotMemoryUpkeepPlanner {
    var policy: BotMemoryUpkeepPolicy

    init(policy: BotMemoryUpkeepPolicy = BotMemoryUpkeepPolicy()) {
        self.policy = policy
    }

    /// Deterministic task order: tidy, organize, capture, dream. Callers run the
    /// model-backed steps in that order; each uses the injected closures below.
    func plan(
        now: Date,
        calendar: Calendar = Calendar(identifier: .gregorian),
        lastTidy: Date? = nil,
        lastOrganize: Date? = nil,
        lastCapture: Date? = nil,
        lastDream: Date? = nil,
        entryCount: Int,
        pendingThreads: Int,
        conversationCount: Int,
        memoryOverBudget: Bool,
        dreamAvailable: Bool = true,
        dreamIdeaAgeSeconds: TimeInterval? = nil
    ) -> [BotMemoryUpkeepTask] {
        let today = BotMemoryCore.memoryDate(now, calendar: calendar)
        var tasks: [BotMemoryUpkeepTask] = []

        var tidyReasons: [String] = []
        if memoryOverBudget { tidyReasons.append("over budget") }
        if entryCount > policy.maxCoreEntries { tidyReasons.append("over capacity") }
        let tidyScheduled: Bool
        if let last = lastTidy {
            let dayChanged = BotMemoryCore.memoryDate(last, calendar: calendar) != today
            let cooldownElapsed = now.timeIntervalSince(last) >= policy.tidyCheckSeconds
            if let hour = policy.tidyHour {
                let hourNow = calendar.component(.hour, from: now)
                tidyScheduled = cooldownElapsed || (dayChanged && hourNow >= hour)
            } else {
                tidyScheduled = dayChanged || cooldownElapsed
            }
        } else {
            tidyScheduled = true
        }
        if entryCount >= policy.minEntriesForContradictions && tidyScheduled {
            tidyReasons.append("scheduled")
        }
        if !tidyReasons.isEmpty {
            tasks.append(.tidy(reason: tidyReasons.joined(separator: ", ")))
        }

        let organizeScheduled: Bool
        if let last = lastOrganize {
            let dayChanged = BotMemoryCore.memoryDate(last, calendar: calendar) != today
            organizeScheduled = dayChanged || now.timeIntervalSince(last) >= policy.organizeMinIntervalSeconds
        } else {
            organizeScheduled = true
        }
        let organizeNeeded = (entryCount >= policy.organizeMinEntries && organizeScheduled) || (memoryOverBudget && entryCount >= policy.minEntriesForContradictions)
        if organizeNeeded {
            var reasons: [String] = []
            if memoryOverBudget { reasons.append("over budget") }
            if entryCount >= policy.organizeMinEntries { reasons.append("many entries") }
            if reasons.isEmpty { reasons.append("scheduled") }
            tasks.append(.organize(reason: reasons.joined(separator: ", ")))
        }

        let captureScheduled: Bool
        if let last = lastCapture {
            captureScheduled = now.timeIntervalSince(last) >= policy.captureGatherSeconds
        } else {
            captureScheduled = true
        }
        if pendingThreads > 0 && captureScheduled {
            let reason = pendingThreads > policy.maxPendingThreads ? "pending threads (capped)" : "pending threads"
            tasks.append(.capture(reason: reason))
        }

        let dreamDayDue: Bool
        if let last = lastDream {
            dreamDayDue = BotMemoryCore.memoryDate(last, calendar: calendar) != today
        } else {
            dreamDayDue = true
        }
        let ideasStale = (dreamIdeaAgeSeconds ?? 0) > policy.ideasForSeconds
        if dreamAvailable && conversationCount >= 2 && (dreamDayDue || ideasStale) {
            let reason = ideasStale ? "ideas stale" : "daily dream"
            tasks.append(.dream(reason: reason))
        }

        return tasks
    }
}

// MARK: - Workspace store

struct BotMemoryFileCandidatesResult: Equatable {
    var added: [BotMemoryCore.Candidate]
    var topics: [String]
    var kept: Int
}

struct BotMemoryTidyOutcome: Equatable {
    var plan: BotMemoryCore.TidyPlan
    var wroteChanges: Bool
    var archivedCount: Int
}

struct BotMemoryWorkspaceStore {
    let rootDirectory: URL
    let fileManager: FileManager
    let topicMaxBytes: Int
    let maxLines: Int
    let maxBytes: Int

    init(rootDirectory: URL, fileManager: FileManager = .default, topicMaxBytes: Int = 64 * 1024, maxLines: Int = BotMemoryCore.maxLines, maxBytes: Int = BotMemoryCore.maxBytes) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
        self.topicMaxBytes = topicMaxBytes
        self.maxLines = maxLines
        self.maxBytes = maxBytes
    }

    var memoryFileURL: URL { rootDirectory.appendingPathComponent("BOT_MEMORY.md") }
    var topicsDirectoryURL: URL { rootDirectory.appendingPathComponent("topics", isDirectory: true) }
    var threadsDirectoryURL: URL { rootDirectory.appendingPathComponent("threads", isDirectory: true) }

    // MARK: File helpers

    func readFile(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func writeFile(_ url: URL, _ text: String) -> Bool {
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
            try Data(text.utf8).write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    func readMemory() -> String {
        readFile(memoryFileURL) ?? ""
    }

    @discardableResult
    func writeMemory(_ text: String) -> Bool {
        writeFile(memoryFileURL, text)
    }

    static func isSafeTopicFileName(_ name: String) -> Bool {
        if name.isEmpty || name.count > 96 { return false }
        if !name.lowercased().hasSuffix(".md") { return false }
        if name.hasPrefix(".") || name.contains("..") || name.contains("/") || name.contains("\\") { return false }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            let isUpper = v >= 65 && v <= 90
            let isLower = v >= 97 && v <= 122
            let isDigit = v >= 48 && v <= 57
            let allowed = scalar == "-" || scalar == "_" || scalar == "."
            if !(isUpper || isLower || isDigit || allowed) { return false }
        }
        return true
    }

    func readTopicFile(named name: String) -> String? {
        guard BotMemoryWorkspaceStore.isSafeTopicFileName(name) else { return nil }
        return readFile(topicsDirectoryURL.appendingPathComponent(name))
    }

    @discardableResult
    func writeTopicFile(named name: String, content: String) -> Bool {
        guard BotMemoryWorkspaceStore.isSafeTopicFileName(name) else { return false }
        var payload = content
        if payload.utf8.count > 256 * 1024 {
            payload = BotMemoryCore.truncateUTF8(payload, maxBytes: 256 * 1024)
        }
        return writeFile(topicsDirectoryURL.appendingPathComponent(name), payload)
    }

    func listTopicFiles() -> [String] {
        guard let urls = try? fileManager.contentsOfDirectory(at: topicsDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var names: [String] = []
        for url in urls {
            let name = url.lastPathComponent
            if BotMemoryWorkspaceStore.isSafeTopicFileName(name) { names.append(name) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func topicIndex() -> String {
        let listed = listTopicFiles().map { name -> (name: String, header: BotMemoryCore.TopicHeader) in
            let text = readTopicFile(named: name) ?? ""
            return (name: name, header: BotMemoryCore.parseTopicHeader(text))
        }
        return BotMemoryCore.renderTopicIndex(listed)
    }

    private func defaultTopicTitle(_ filename: String) -> String {
        let base = filename.replacingOccurrences(of: ".md", with: "", options: .caseInsensitive)
        let parts = base.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { part -> String in
            let word = String(part)
            guard let first = word.first else { return word }
            return String(first).uppercased() + word.dropFirst()
        }
        let joined = parts.joined(separator: " ")
        return joined.isEmpty ? "Notes" : BotMemoryCore.sliceChars(joined, 160)
    }

    // MARK: Memory edit / append

    private func editOptions(source: String, today: String) -> BotMemoryCore.MemoryEditOptions {
        BotMemoryCore.MemoryEditOptions(source: source, today: today, maxLines: maxLines, maxBytes: maxBytes, entryMaxChars: BotMemoryCore.entryMaxChars, entryMaxLines: BotMemoryCore.entryMaxLines, fileMaxBytes: BotMemoryCore.fileMaxBytes)
    }

    @discardableResult
    func editMemory(update: BotMemoryCore.MemoryUpdate, today: String, source: String = "bot", botId: String = "bot", actor: String = "bot", via: String = "memory_update", journal: BotMemoryJournal? = nil) -> BotMemoryCore.MemoryEditResult {
        let current = readMemory()
        let result = BotMemoryCore.editMemoryText(current: current, update: update, options: editOptions(source: source, today: today))
        switch result {
        case .failure:
            return result
        case .ok(let next, let entry):
            guard writeMemory(next) else {
                return .failure(BotMemoryCore.MemoryEditFailure(code: "io", error: "Could not write BOT_MEMORY.md."))
            }
            journal?.record(
                botId: botId,
                path: "BOT_MEMORY.md",
                actor: actor,
                via: via,
                threadId: nil,
                kind: current.isEmpty ? "created" : "edited",
                before: current,
                after: next
            )
            return .ok(next: next, entry: entry)
        }
    }

    @discardableResult
    func appendMemory(text: String, source: String = "bot", today: String, until: String? = nil, botId: String = "bot", actor: String = "bot", via: String = "memory_update", journal: BotMemoryJournal? = nil) -> BotMemoryCore.MemoryEditResult {
        editMemory(update: BotMemoryCore.MemoryUpdate(action: .append, text: text, oldText: nil, until: until), today: today, source: source, botId: botId, actor: actor, via: via, journal: journal)
    }

    // MARK: Forget

    @discardableResult
    func forgetInNotes(mentions: (String) -> Bool, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> [String] {
        var removed: [String] = []
        let memoryText = readMemory()
        if !memoryText.isEmpty {
            let kept = BotMemoryCore.withoutMentions(memoryText, mentions: mentions)
            if !kept.removed.isEmpty, writeMemory(kept.text) {
                removed.append(contentsOf: kept.removed)
                journal?.record(
                    botId: botId,
                    path: "BOT_MEMORY.md",
                    actor: actor,
                    via: "memory_forget",
                    threadId: nil,
                    kind: "edited",
                    before: memoryText,
                    after: kept.text
                )
            }
        }
        for name in listTopicFiles() {
            guard let text = readTopicFile(named: name) else { continue }
            let kept = BotMemoryCore.withoutMentions(text, mentions: mentions)
            if kept.removed.isEmpty { continue }
            if writeTopicFile(named: name, content: kept.text) {
                removed.append(contentsOf: kept.removed)
                journal?.record(
                    botId: botId,
                    path: "topics/\(name)",
                    actor: actor,
                    via: "memory_forget",
                    threadId: nil,
                    kind: "edited",
                    before: text,
                    after: kept.text
                )
            }
        }
        return removed
    }

    @discardableResult
    func forgetInThreads(mentions: (String) -> Bool, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> [String] {
        guard let urls = try? fileManager.contentsOfDirectory(at: threadsDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        let notes = BotThreadNotes(memoryRoot: rootDirectory, fileManager: fileManager)
        var removed: [String] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard url.pathExtension.lowercased() == "md" else { continue }
            let threadId = url.deletingPathExtension().lastPathComponent
            guard BotThreadNotes.isValidThreadId(threadId) else { continue }
            removed.append(contentsOf: notes.forget(mentions: mentions, threadId: threadId, botId: botId, actor: actor, journal: journal))
        }
        return removed
    }

    @discardableResult
    func forgetEverywhere(passage: String, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> [String] {
        guard let matcher = BotMemoryCore.passageMatcher(passage) else { return [] }
        var removed = forgetInNotes(mentions: matcher, botId: botId, actor: actor, journal: journal)
        removed.append(contentsOf: forgetInThreads(mentions: matcher, botId: botId, actor: actor, journal: journal))
        return removed
    }

    // MARK: Capture filing

    @discardableResult
    func fileCandidates(_ candidates: [BotMemoryCore.Candidate], today: String, source: String = "capture", botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> BotMemoryFileCandidatesResult {
        let originalMemory = readMemory()
        var memoryText = originalMemory
        var memoryKnown = BotMemoryCore.notebookIdentities(memoryText)
        var memoryAdded: [BotMemoryCore.Candidate] = []
        var memoryLines: [String] = []
        var topicOrder: [String] = []
        var topicGroups: [String: [BotMemoryCore.Candidate]] = [:]
        var topicKnown: [String: Set<String>] = [:]
        var topics: [String] = []
        var added: [BotMemoryCore.Candidate] = []
        var kept = 0

        for candidate in candidates {
            if candidate.noted {
                kept += 1
                continue
            }
            let key = BotMemoryCore.factIdentity(candidate.text)
            if key.isEmpty || memoryKnown.contains(key) {
                kept += 1
                continue
            }
            if let topic = candidate.topic, BotMemoryWorkspaceStore.isSafeTopicFileName(topic) {
                if !topicOrder.contains(topic) {
                    topicOrder.append(topic)
                    let existing = readTopicFile(named: topic) ?? ""
                    topicKnown[topic] = BotMemoryCore.notebookIdentities(BotMemoryCore.topicBody(existing))
                }
                if topicKnown[topic]?.contains(key) == true {
                    kept += 1
                    continue
                }
                topicKnown[topic, default: []].insert(key)
                topicGroups[topic, default: []].append(candidate)
            } else {
                memoryKnown.insert(key)
                memoryLines.append(BotMemoryCore.memoryEntry(text: candidate.text, source: source, today: today, until: candidate.until))
                memoryAdded.append(candidate)
            }
        }

        if !memoryLines.isEmpty {
            let base = originalMemory.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            let next = (base.isEmpty ? "" : base + "\n") + memoryLines.joined(separator: "\n") + "\n"
            if writeMemory(next) {
                memoryText = next
                added.append(contentsOf: memoryAdded)
                journal?.record(
                    botId: botId,
                    path: "BOT_MEMORY.md",
                    actor: actor,
                    via: "memory_capture",
                    threadId: nil,
                    kind: originalMemory.isEmpty ? "created" : "edited",
                    before: originalMemory,
                    after: next
                )
            } else {
                kept += memoryAdded.count
            }
        }

        for topic in topicOrder {
            guard let group = topicGroups[topic], !group.isEmpty else { continue }
            let existing = readTopicFile(named: topic)
            let existingText = existing ?? ""
            if existingText.utf8.count > topicMaxBytes {
                kept += group.count
                continue
            }
            let lines = group.map { candidate in
                BotMemoryCore.memoryEntry(text: candidate.text, source: source, today: today, until: candidate.until)
            }
            let title = group.compactMap { $0.topicTitle }.first(where: { !$0.isEmpty }) ?? defaultTopicTitle(topic)
            let header = BotMemoryCore.parseTopicHeader(existingText)
            let description = group.compactMap { $0.topicDescription }.first(where: { !$0.isEmpty }) ?? header.description
            var aliases: [String] = []
            for candidate in group {
                for alias in candidate.topicAliases where !alias.isEmpty && !aliases.contains(alias) {
                    aliases.append(alias)
                }
            }
            let merged = BotMemoryCore.mergeTopicText(existing: existing, title: title, description: description, aliases: aliases, lines: lines)
            if merged.utf8.count > topicMaxBytes {
                kept += group.count
                continue
            }
            if writeTopicFile(named: topic, content: merged) {
                topics.append(topic)
                added.append(contentsOf: group)
                journal?.record(
                    botId: botId,
                    path: "topics/\(topic)",
                    actor: actor,
                    via: "memory_capture",
                    threadId: nil,
                    kind: existingText.isEmpty ? "created" : "edited",
                    before: existingText,
                    after: merged
                )
            } else {
                kept += group.count
            }
        }

        _ = memoryText
        return BotMemoryFileCandidatesResult(added: added, topics: topics, kept: kept)
    }

    // MARK: Tidy

    @discardableResult
    func tidy(today: String, contradictions: [BotMemoryCore.Contradiction] = [], minimumBudget: Int = 0, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> BotMemoryTidyOutcome {
        let current = readMemory()
        let plan = BotMemoryCore.planTidy(current, today: today, contradictions: contradictions, minimumBudget: minimumBudget)
        if BotMemoryCore.planChanges(plan) == 0 {
            return BotMemoryTidyOutcome(plan: plan, wroteChanges: false, archivedCount: 0)
        }
        let applied = BotMemoryCore.applyTidy(current, plan: plan, today: today)
        let wrote = writeMemory(applied.text)
        if wrote {
            journal?.record(
                botId: botId,
                path: "BOT_MEMORY.md",
                actor: actor,
                via: "memory_tidy",
                threadId: nil,
                kind: "edited",
                before: current,
                after: applied.text
            )
        }
        if !applied.archived.isEmpty {
            let existingArchive = readTopicFile(named: "archive.md") ?? ""
            let merged = BotMemoryCore.mergeTopicText(
                existing: existingArchive.isEmpty ? nil : existingArchive,
                title: "Archive",
                description: "older notes moved out of MEMORY.md, kept for the record",
                aliases: [],
                lines: applied.archived
            )
            if merged.utf8.count <= 256 * 1024, writeTopicFile(named: "archive.md", content: merged) {
                journal?.record(
                    botId: botId,
                    path: "topics/archive.md",
                    actor: actor,
                    via: "memory_tidy",
                    threadId: nil,
                    kind: existingArchive.isEmpty ? "created" : "edited",
                    before: existingArchive,
                    after: merged
                )
            }
        }
        return BotMemoryTidyOutcome(plan: plan, wroteChanges: wrote, archivedCount: applied.archived.count)
    }
}

// MARK: - Capture prompt

enum BotMemoryCapture {
    static let marker = BotMemoryCore.captureMarker

    static func prompt(person: String?, botName: String?, said: String, replied: String, today: String, existingMemory: String, existingTopics: String) -> String {
        let personLabel = (person ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "the person" : (person ?? "")
        let botLabel = (botName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "the assistant" : (botName ?? "")
        let memoryPreview = BotMemoryCore.sliceChars(existingMemory, 4_000)
        let topicsPreview = BotMemoryCore.sliceChars(existingTopics, 2_000)
        let safeSaid = BotMemoryCore.sliceChars(BotMemoryCore.redactSecretsInText(said), 6_000)
        let safeReplied = BotMemoryCore.sliceChars(BotMemoryCore.redactSecretsInText(replied), 6_000)
        return [
            "\(marker). You have no tools. Read only the conversation turn and notes below.",
            "Today is \(today).",
            "",
            "\(personLabel) said:\n\(safeSaid)",
            "",
            "\(botLabel) replied:\n\(safeReplied)",
            "",
            "Existing notebook (BOT_MEMORY.md):\n\(memoryPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(empty)" : memoryPreview)",
            "Existing topic headers:\n\(topicsPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none)" : topicsPreview)",
            "",
            "Extract at most \(BotMemoryCore.maxCandidates) durable facts worth remembering in later conversations. Only include what \(personLabel) explicitly stated or confirmed in this turn; never invent, never infer from questions, hypotheticals (\"what if\", \"suppose\", \"imagine\"), or the assistant's own suggestions. Skip secrets, passwords, tokens and one-off chatter.",
            "Each candidate needs kind (preference|fact|decision|outcome), confidence >= 0.6, text <= \(BotMemoryCore.candidateTextMax) chars, optional until (YYYY-MM-DD, only for temporary facts), and aboutUser=true only for a preference or fact about the person with no until date. For preference/fact, quote the supporting words from the conversation in evidence.",
            "If the fact belongs to a particular subject (a person, project, client, trip, domain), set topic to a short filename-safe name and optional topicTitle, topicDescription and topicAliases (2-5 aliases).",
            "Answer with one JSON object and nothing else:",
            "{\"candidates\": [{\"text\": \"...\", \"kind\": \"preference\", \"confidence\": 0.9, \"aboutUser\": true, \"evidence\": \"...\", \"until\": \"YYYY-MM-DD\", \"topic\": \"...\", \"topicTitle\": \"...\", \"topicDescription\": \"...\", \"topicAliases\": [\"...\"]}]}",
            "An empty list {\"candidates\": []} is a normal answer.",
        ].joined(separator: "\n")
    }
}

// MARK: - Dream / consolidation

struct BotMemoryDreamMessage: Equatable {
    var role: String
    var text: String
    var sender: String? = nil
    var peerAsk: Bool? = nil
    var kind: String? = nil
}

struct BotMemoryDreamConversation: Equatable {
    var id: String
    var title: String
    var updatedAt: Date
    var messages: [BotMemoryDreamMessage]
}

struct BotMemoryDreamOutdated: Equatable {
    var was: String
    var now: String
}

struct BotMemoryDreamResult: Equatable {
    var learned: [BotMemoryCore.Candidate]
    var outdated: [BotMemoryDreamOutdated]
    var ideas: [String]
}

struct BotMemoryDreamOutcome: Equatable {
    var result: BotMemoryDreamResult?
    var verified: [BotMemoryCore.Candidate]
    var prompt: String?
    var skippedReason: String?
    var rawResponse: String?
    var dropped: Int
}

enum BotMemoryDream {
    static let marker = "You are the DREAM step of a memory system"
    static let maxLearned = 8
    static let maxOutdated = 10
    static let maxIdeas = 10

    private static let jsonObjectRE = try? NSRegularExpression(pattern: #"```(?:json)?\s*([\s\S]*?)```"#, options: [])
    private static let numberRE = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?"#, options: [])
    private static let numberWordRE = try? NSRegularExpression(pattern: #"\b(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)\b"#, options: [.caseInsensitive])

    /// A conversation counts for dreaming when the person themself wrote in it
    /// (not another bot, not a room peer, not a peer ask).
    static func isOwnerWritten(_ conversation: BotMemoryDreamConversation) -> Bool {
        for message in conversation.messages {
            let role = message.role.lowercased()
            let kind = (message.kind ?? "text").lowercased()
            if role != "user" || kind != "text" { continue }
            if let sender = message.sender, !sender.isEmpty { continue }
            if message.peerAsk == true { continue }
            return true
        }
        return false
    }

    static func selectDreamConversations(_ conversations: [BotMemoryDreamConversation], since: Date? = nil, excludingThreadId: String? = nil, limit: Int = 8) -> [BotMemoryDreamConversation] {
        let filtered = conversations.filter { conversation in
            if !isOwnerWritten(conversation) { return false }
            if let excluded = excludingThreadId, conversation.id == excluded { return false }
            if let since = since, conversation.updatedAt < since { return false }
            return true
        }
        let ordered = filtered.sorted { a, b in
            if a.updatedAt == b.updatedAt { return a.id < b.id }
            return a.updatedAt > b.updatedAt
        }
        return Array(ordered.prefix(max(0, limit)))
    }

    static func dreamPrompt(conversations: [BotMemoryDreamConversation], existingMemory: String, today: String) -> String {
        var conversationBlocks: [String] = []
        for (index, conversation) in conversations.enumerated() {
            var lines: [String] = ["Conversation \(index + 1) — \(conversation.title) (id: \(conversation.id))"]
            for message in conversation.messages {
                let role = message.role.lowercased() == "user" ? "person" : (message.role.lowercased() == "assistant" ? "bot" : message.role)
                let text = BotMemoryCore.sliceChars(BotMemoryCore.redactSecretsInText(message.text), 1_000)
                lines.append("\(role): \(text)")
            }
            conversationBlocks.append(lines.joined(separator: "\n"))
        }
        let memoryPreview = BotMemoryCore.sliceChars(existingMemory, 6_000)
        return [
            "\(marker). You have no tools. Read only the conversations and notebook below.",
            "Today is \(today).",
            "",
            "Notebook (BOT_MEMORY.md):\n\(memoryPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(empty)" : memoryPreview)",
            "",
            "Conversations:\n\(conversationBlocks.joined(separator: "\n\n"))",
            "",
            "Look across these conversations for: (1) durable facts about the person learned from their own words that belong in About me (aboutUser=true, with a short exact evidence quote from the person's line); (2) facts worth keeping in memory, each with an exact evidence quote from a message; (3) notebook lines that are now outdated because the person said something newer, giving the old line text as was and the new fact as now; (4) open ideas or follow-ups worth revisiting.",
            "Never invent facts. Numbers, names and places must appear verbatim in the cited message. Ignore the bot's own suggestions unless the person explicitly confirmed them. Do not include secrets or passwords.",
            "Answer with one JSON object and nothing else:",
            "{\"learned\": [{\"text\": \"...\", \"evidence\": \"exact quote\", \"aboutUser\": true, \"topic\": \"optional\"}], \"outdated\": [{\"was\": \"old line text\", \"now\": \"new fact\"}], \"ideas\": [\"...\"]}",
            "An empty object {\"learned\": [], \"outdated\": [], \"ideas\": []} is a normal answer.",
        ].joined(separator: "\n")
    }

    private static func stripFenced(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let re = jsonObjectRE {
            let ns = trimmed as NSString
            if let match = re.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges > 1 {
                let range = match.range(at: 1)
                if range.location != NSNotFound, range.location + range.length <= ns.length {
                    return ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return trimmed
    }

    static func parseDream(_ text: String, today: String) -> BotMemoryDreamResult? {
        let candidate = stripFenced(text)
        guard let start = candidate.firstIndex(of: "{"), let end = candidate.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(candidate[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []), let dict = object as? [String: Any] else { return nil }

        var learned: [BotMemoryCore.Candidate] = []
        if let rawLearned = dict["learned"] as? [Any] {
            for item in rawLearned {
                if learned.count >= maxLearned { break }
                var textValue: String?
                var evidence: String?
                var aboutUser = false
                var topic: String?
                if let plain = item as? String {
                    textValue = plain
                } else if let entry = item as? [String: Any] {
                    textValue = entry["text"] as? String
                    evidence = entry["evidence"] as? String
                    aboutUser = (entry["aboutUser"] as? Bool) ?? false
                    topic = BotMemoryCore.topicFileName(entry["topic"] as? String)
                }
                guard let rawText = textValue else { continue }
                let cleaned: String = BotMemoryCore.sliceChars(BotMemoryCore.collapseWhitespace(BotMemoryCore.redactSecretsInText(rawText)), BotMemoryCore.candidateTextMax)
                if cleaned.isEmpty { continue }
                var cleanedEvidence: String?
                if let evidence = evidence {
                    let value = BotMemoryCore.sliceChars(BotMemoryCore.collapseWhitespace(BotMemoryCore.redactSecretsInText(evidence)), 300)
                    if !value.isEmpty { cleanedEvidence = value }
                }
                learned.append(BotMemoryCore.Candidate(text: cleaned, kind: .fact, until: nil, aboutUser: aboutUser, evidence: cleanedEvidence, topic: topic, topicTitle: nil, topicDescription: nil, topicAliases: [], from: "dream", noted: false))
            }
        }

        var outdated: [BotMemoryDreamOutdated] = []
        if let rawOutdated = dict["outdated"] as? [Any] {
            for item in rawOutdated {
                if outdated.count >= maxOutdated { break }
                guard let entry = item as? [String: Any] else { continue }
                guard let wasRaw = entry["was"] as? String, let nowRaw = entry["now"] as? String else { continue }
                let was = BotMemoryCore.sliceChars(BotMemoryCore.collapseWhitespace(BotMemoryCore.redactSecretsInText(wasRaw)), BotMemoryCore.candidateTextMax)
                let now = BotMemoryCore.sliceChars(BotMemoryCore.collapseWhitespace(BotMemoryCore.redactSecretsInText(nowRaw)), BotMemoryCore.candidateTextMax)
                if was.isEmpty || now.isEmpty { continue }
                outdated.append(BotMemoryDreamOutdated(was: was, now: now))
            }
        }

        var ideas: [String] = []
        if let rawIdeas = dict["ideas"] as? [Any] {
            for item in rawIdeas {
                if ideas.count >= maxIdeas { break }
                guard let raw = item as? String else { continue }
                let cleaned = BotMemoryCore.sliceChars(BotMemoryCore.collapseWhitespace(BotMemoryCore.redactSecretsInText(raw)), 200)
                if !cleaned.isEmpty && !ideas.contains(cleaned) { ideas.append(cleaned) }
            }
        }

        _ = today
        return BotMemoryDreamResult(learned: learned, outdated: outdated, ideas: ideas)
    }

    static func numberTokens(_ text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out: [String] = []
        for re in [numberRE, numberWordRE].compactMap({ $0 }) {
            for match in re.matches(in: text, options: [], range: range) {
                let token = ns.substring(with: match.range(at: 0)).lowercased()
                if !token.isEmpty && !out.contains(token) { out.append(token) }
            }
        }
        return out
    }

    /// Drops learned facts whose evidence quote is missing, not found verbatim in
    /// one message, was asked/hypothesized rather than stated, or whose numbers do
    /// not appear in the conversations.
    static func verifyDreamFacts(_ result: BotMemoryDreamResult, conversations: [BotMemoryDreamConversation]) -> (learned: [BotMemoryCore.Candidate], dropped: Int) {
        let messages = conversations.flatMap { $0.messages }
        let foldedMessages = messages.map { BotMemoryCore.foldForMatch($0.text) }
        var kept: [BotMemoryCore.Candidate] = []
        var dropped = 0
        for candidate in result.learned {
            let key = BotMemoryCore.factIdentity(candidate.text)
            if key.isEmpty {
                dropped += 1
                continue
            }
            guard let evidenceRaw = candidate.evidence, !evidenceRaw.isEmpty else {
                dropped += 1
                continue
            }
            let evidence = BotMemoryCore.foldForMatch(evidenceRaw)
            let alnum = evidence.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            if alnum < 3 || !foldedMessages.contains(where: { $0.contains(evidence) }) {
                dropped += 1
                continue
            }
            if let quoteMessage = messages.first(where: { BotMemoryCore.foldForMatch($0.text).contains(evidence) }) {
                if BotMemoryCore.isQuestionOrHypothetical(evidenceRaw, in: quoteMessage.text) {
                    dropped += 1
                    continue
                }
            }
            let numbers = numberTokens(candidate.text)
            if numbers.contains(where: { !evidence.contains($0) }) {
                dropped += 1
                continue
            }
            kept.append(candidate)
        }
        return (kept, dropped)
    }
}

struct BotMemoryDreamPlanner {
    let summarize: (String) -> String?
    var maxConversations: Int = 8

    init(summarize: @escaping (String) -> String?, maxConversations: Int = 8) {
        self.summarize = summarize
        self.maxConversations = maxConversations
    }

    func run(conversations: [BotMemoryDreamConversation], existingMemory: String, today: String, since: Date? = nil, excludingThreadId: String? = nil) -> BotMemoryDreamOutcome {
        let selected = BotMemoryDream.selectDreamConversations(conversations, since: since, excludingThreadId: excludingThreadId, limit: maxConversations)
        if selected.count < 2 {
            return BotMemoryDreamOutcome(result: nil, verified: [], prompt: nil, skippedReason: "At least two owner-written conversations are needed.", rawResponse: nil, dropped: 0)
        }
        let prompt = BotMemoryDream.dreamPrompt(conversations: selected, existingMemory: existingMemory, today: today)
        guard let raw = summarize(prompt), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return BotMemoryDreamOutcome(result: nil, verified: [], prompt: prompt, skippedReason: "No dream summary was produced.", rawResponse: nil, dropped: 0)
        }
        guard let parsed = BotMemoryDream.parseDream(raw, today: today) else {
            return BotMemoryDreamOutcome(result: nil, verified: [], prompt: prompt, skippedReason: "The dream summary was not valid JSON.", rawResponse: raw, dropped: 0)
        }
        let checked = BotMemoryDream.verifyDreamFacts(parsed, conversations: selected)
        let verifiedResult = BotMemoryDreamResult(learned: checked.learned, outdated: parsed.outdated, ideas: parsed.ideas)
        return BotMemoryDreamOutcome(result: verifiedResult, verified: checked.learned, prompt: prompt, skippedReason: nil, rawResponse: raw, dropped: checked.dropped)
    }
}

struct BotMemoryDreamApplyResult: Equatable {
    var outdatedSuperseded: Int
    var learnedFiled: BotMemoryFileCandidatesResult
    var aboutMeLearned: Int
}

extension BotMemoryWorkspaceStore {
    /// Applies a dream outcome: supersedes outdated BOT_MEMORY.md entries, files
    /// verified learned facts (memory/topics) and writes aboutUser facts to About me.
    func applyDream(_ outcome: BotMemoryDreamOutcome, today: String, source: String = "dream", aboutMe: BotAboutMe? = nil, bot: BotAboutMeBot? = nil, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> BotMemoryDreamApplyResult {
        let emptyFiled = BotMemoryFileCandidatesResult(added: [], topics: [], kept: 0)
        guard let result = outcome.result else {
            return BotMemoryDreamApplyResult(outdatedSuperseded: 0, learnedFiled: emptyFiled, aboutMeLearned: 0)
        }
        var originalMemory = readMemory()
        var current = originalMemory
        var superseded = 0
        for item in result.outdated {
            let update = BotMemoryCore.MemoryUpdate(action: .supersede, text: item.now, oldText: item.was, until: nil)
            let edit = BotMemoryCore.editMemoryText(current: current, update: update, options: editOptions(source: source, today: today))
            if case .ok(let next, _) = edit {
                current = next
                superseded += 1
            }
        }
        if superseded > 0 {
            if writeMemory(current) {
                journal?.record(
                    botId: botId,
                    path: "BOT_MEMORY.md",
                    actor: actor,
                    via: "memory_dream",
                    threadId: nil,
                    kind: originalMemory.isEmpty ? "created" : "edited",
                    before: originalMemory,
                    after: current
                )
            } else {
                superseded = 0
            }
        }
        let filed = fileCandidates(outcome.verified, today: today, source: source, botId: botId, actor: actor, journal: journal)
        var aboutCount = 0
        if let aboutMe = aboutMe, let bot = bot {
            let texts = outcome.verified.filter { $0.aboutUser }.map { $0.text }
            if !texts.isEmpty {
                if case .saved(let count) = aboutMe.learn(from: bot, texts: texts, today: today) {
                    aboutCount = count
                }
            }
        }
        _ = originalMemory
        return BotMemoryDreamApplyResult(outdatedSuperseded: superseded, learnedFiled: filed, aboutMeLearned: aboutCount)
    }

    /// Convenience: run an injected dream summarizer, then apply its verified result.
    func runDream(conversations: [BotMemoryDreamConversation], today: String, summarize: @escaping (String) -> String?, since: Date? = nil, excludingThreadId: String? = nil, maxConversations: Int = 8, source: String = "dream", aboutMe: BotAboutMe? = nil, bot: BotAboutMeBot? = nil, botId: String = "bot", actor: String = "bot", journal: BotMemoryJournal? = nil) -> (outcome: BotMemoryDreamOutcome, applied: BotMemoryDreamApplyResult?) {
        let planner = BotMemoryDreamPlanner(summarize: summarize, maxConversations: maxConversations)
        let outcome = planner.run(conversations: conversations, existingMemory: readMemory(), today: today, since: since, excludingThreadId: excludingThreadId)
        if outcome.result == nil {
            return (outcome, nil)
        }
        let applied = applyDream(outcome, today: today, source: source, aboutMe: aboutMe, bot: bot, botId: botId, actor: actor, journal: journal)
        return (outcome, applied)
    }
}
