//
//  BotMemoryUpkeepService.swift
//  Psyche - App-level driver for Bot memory upkeep (tidy/organize/capture/dream)
//
//  Wires the pure `BotMemoryUpkeep` planner/workspace helpers into the app:
//    - periodically ticks (and ticks immediately on foreground resume)
//    - persists per-Bot last-run timestamps under Application Support
//    - runs deterministic steps (tidy) locally
//    - runs model-backed steps (organize/capture/dream) through a direct,
//      isolated provider call (never the user's chat session), with a
//      per-tick call budget, cooldowns, timeouts and safe degradation when no
//      model/credential is configured or a call fails.
//
//  Foundation only so the app group can compile it without UI dependencies.
//

import Foundation

// MARK: - Persisted state

struct BotMemoryUpkeepBotState: Codable, Equatable {
    var lastTidy: Date?
    var lastOrganize: Date?
    var lastCapture: Date?
    var lastDream: Date?
}

struct BotMemoryUpkeepState: Codable, Equatable {
    var version: Int
    var bots: [String: BotMemoryUpkeepBotState]

    init(version: Int = 1, bots: [String: BotMemoryUpkeepBotState] = [:]) {
        self.version = version
        self.bots = bots
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case bots
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.bots = try container.decodeIfPresent([String: BotMemoryUpkeepBotState].self, forKey: .bots) ?? [:]
    }
}

/// Small JSON-backed store for per-Bot upkeep timestamps. Kept in Application
/// Support next to the other Bot runtime stores (not inside a Bot's workspace,
/// so deleting a Bot's memory directory does not lose the schedule metadata).
struct BotMemoryUpkeepStateStore {
    let fileURL: URL
    let fileManager: FileManager

    init(
        fileURL: URL = BotMemoryUpkeepStateStore.defaultFileURL(),
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("memory-upkeep", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    func load() -> BotMemoryUpkeepState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(BotMemoryUpkeepState.self, from: data) else {
            return BotMemoryUpkeepState()
        }
        return state
    }

    @discardableResult
    func save(_ state: BotMemoryUpkeepState) -> Bool {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Model call plumbing

private enum BotMemoryModelCallOutcome {
    case success(String)
    case failure(String)
    case timeout
}

/// Resumes exactly once for whichever of the send/timeout tasks finishes first,
/// so a slow provider request never keeps the tick waiting past its timeout.
@MainActor
private final class BotMemoryModelCallGate {
    private var pendingContinuation: CheckedContinuation<BotMemoryModelCallOutcome, Never>?
    private var pendingOutcome: BotMemoryModelCallOutcome?
    private var didFinish = false
    private var tasksToCancel: [Task<Void, Never>] = []

    func attach(_ task: Task<Void, Never>) {
        if didFinish {
            task.cancel()
        } else {
            tasksToCancel.append(task)
        }
    }

    func finish(_ outcome: BotMemoryModelCallOutcome) {
        guard !didFinish else { return }
        didFinish = true
        let continuation = pendingContinuation
        pendingContinuation = nil
        if continuation == nil {
            pendingOutcome = outcome
        }
        let tasks = tasksToCancel
        tasksToCancel = []
        for task in tasks {
            task.cancel()
        }
        continuation?.resume(returning: outcome)
    }

    func wait() async -> BotMemoryModelCallOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<BotMemoryModelCallOutcome, Never>) in
            if didFinish, let outcome = pendingOutcome {
                pendingOutcome = nil
                continuation.resume(returning: outcome)
            } else {
                pendingContinuation = continuation
            }
        }
    }
}

// MARK: - Background file work

/// All filesystem/parse work for the upkeep service that may be called from a
/// detached utility task. Pure Foundation + BotMemory helpers; never touches
/// app singletons or the main actor.
private enum BotMemoryUpkeepIO {
    struct CapturePrep {
        let said: String
        let replied: String
        let turns: Int
    }

    static let maxDreamMessagesPerConversation = 20

    static func readMemorySnapshot(botId: String, today: String) -> (entryCount: Int, overBudget: Bool) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let memory = workspace.readMemory()
        let entries = BotMemoryCore.parseMemoryEntries(memory).filter { entry in
            !entry.struck
                && !BotMemoryCore.isExpired(entry, today: today)
                && !BotMemoryCore.isRetired(entry)
        }
        let overBudget = BotMemoryCore.memoryOverBudget(
            memory,
            maxLines: workspace.maxLines,
            maxBytes: workspace.maxBytes
        )
        return (entries.count, overBudget)
    }

    static func tidy(botId: String, today: String) -> (wroteChanges: Bool, archivedCount: Int) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let outcome = workspace.tidy(
            today: today,
            contradictions: [],
            minimumBudget: 0,
            botId: botId,
            actor: "upkeep"
        )
        return (outcome.wroteChanges, outcome.archivedCount)
    }

    static func organizerPrep(botId: String, today: String) -> (candidates: [BotMemoryCore.MemoryEntryLine], topics: String) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let memory = workspace.readMemory()
        let candidates = BotMemoryCore.organizeCandidates(memory, today: today, core: Set<String>())
        return (candidates, workspace.topicIndex())
    }

    static func applyOrganizerMoves(
        botId: String,
        moves: [BotMemoryCore.TopicMove]
    ) -> (ok: Bool, movedLines: Int, topics: [String], failure: String?) {
        guard !moves.isEmpty else { return (true, 0, [], nil) }
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let memory = workspace.readMemory()
        let applied = BotMemoryCore.applyMoves(memory, moves: moves)

        var planned: [(topic: String, content: String)] = []
        var movedLines = 0
        for topic in applied.byTopic.keys.sorted() {
            guard BotMemoryWorkspaceStore.isSafeTopicFileName(topic),
                  let group = applied.byTopic[topic] else {
                return (false, 0, [], "unsafe topic name \(topic)")
            }
            let existing = workspace.readTopicFile(named: topic) ?? ""
            let header = BotMemoryCore.parseTopicHeader(existing)
            let title = header.title ?? defaultTopicTitle(topic)
            let merged = BotMemoryCore.mergeTopicText(
                existing: existing.isEmpty ? nil : existing,
                title: title,
                description: header.description,
                aliases: group.aliases,
                lines: group.lines
            )
            guard merged.utf8.count <= workspace.topicMaxBytes else {
                return (false, 0, [], "topic \(topic) exceeds size limit")
            }
            planned.append((topic, merged))
            movedLines += group.lines.count
        }

        for item in planned {
            guard workspace.writeTopicFile(named: item.topic, content: item.content) else {
                return (false, 0, [], "could not write topics/\(item.topic)")
            }
        }
        guard workspace.writeMemory(applied.text) else {
            return (false, 0, [], "could not write BOT_MEMORY.md")
        }
        return (true, movedLines, planned.map { $0.topic }, nil)
    }

    static func captureContext(botId: String) -> (memory: String, topics: String) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        return (workspace.readMemory(), workspace.topicIndex())
    }

    static func prepareCapture(
        messages: [RawMessage],
        after: Date?,
        maxTurns: Int,
        maxBytes: Int
    ) -> CapturePrep {
        var turns: [(role: MessageRole, text: String)] = []
        for message in messages {
            if let after, message.createdAt <= after { continue }
            if message.errorInfo != nil { continue }
            let extracted = text(from: message).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !extracted.isEmpty else { continue }
            turns.append((role: message.role, text: extracted))
        }
        var selected = Array(turns.suffix(max(1, maxTurns)))
        var totalBytes = selected.reduce(0) { $0 + $1.text.utf8.count }
        while selected.count > 1 && totalBytes > maxBytes {
            let removed = selected.removeFirst()
            totalBytes -= removed.text.utf8.count
        }
        let said = selected.filter { $0.role == .user }.map { $0.text }.joined(separator: "\n\n")
        let replied = selected.filter { $0.role == .assistant }.map { $0.text }.joined(separator: "\n\n")
        return CapturePrep(said: said, replied: replied, turns: selected.count)
    }

    static func fileCandidates(
        botId: String,
        candidates: [BotMemoryCore.Candidate],
        today: String
    ) -> (added: Int, topics: [String], kept: Int) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let result = workspace.fileCandidates(
            candidates,
            today: today,
            source: "capture",
            botId: botId,
            actor: "upkeep"
        )
        return (result.added.count, result.topics, result.kept)
    }

    static func readMemory(botId: String) -> String {
        BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId)).readMemory()
    }

    static func dreamConversations(
        loaded: [(session: ChatSession, messages: [RawMessage])]
    ) -> [BotMemoryDreamConversation] {
        var conversations: [BotMemoryDreamConversation] = []
        for pair in loaded {
            let session = pair.session
            var dreamMessages: [BotMemoryDreamMessage] = []
            for message in pair.messages {
                if message.errorInfo != nil { continue }
                let extracted = text(from: message).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !extracted.isEmpty else { continue }
                dreamMessages.append(BotMemoryDreamMessage(
                    role: message.role == .user ? "user" : "assistant",
                    text: BotMemoryCore.sliceChars(extracted, 2_000),
                    sender: nil,
                    peerAsk: nil,
                    kind: "text"
                ))
            }
            guard !dreamMessages.isEmpty else { continue }
            let trimmed = Array(dreamMessages.suffix(maxDreamMessagesPerConversation))
            let rawTitle = session.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? "Conversation" : BotMemoryCore.sliceChars(rawTitle, 120)
            let conversation = BotMemoryDreamConversation(
                id: session.id,
                title: title,
                updatedAt: session.updatedAt,
                messages: trimmed
            )
            guard BotMemoryDream.isOwnerWritten(conversation) else { continue }
            conversations.append(conversation)
        }
        return conversations
    }

    static func applyDream(
        botId: String,
        isPrivate: Bool,
        botName: String,
        outcome: BotMemoryDreamOutcome,
        today: String
    ) -> (outdatedSuperseded: Int, learnedFiled: Int, topics: [String], aboutMeLearned: Int) {
        let workspace = BotMemoryWorkspaceStore(rootDirectory: BotDirectoryLayout.memoryDir(for: botId))
        let aboutMe: BotAboutMe?
        let aboutBot: BotAboutMeBot?
        if isPrivate {
            aboutMe = nil
            aboutBot = nil
        } else {
            aboutMe = BotAboutMe(directoryURL: AIChatViewModel.botAboutMeDirectoryURL)
            aboutBot = BotAboutMeBot(id: botId, name: botName)
        }
        let applied = workspace.applyDream(
            outcome,
            today: today,
            source: "dream",
            aboutMe: aboutMe,
            bot: aboutBot,
            botId: botId,
            actor: "upkeep"
        )
        return (
            applied.outdatedSuperseded,
            applied.learnedFiled.added.count,
            applied.learnedFiled.topics,
            applied.aboutMeLearned
        )
    }

    static func text(from message: RawMessage) -> String {
        message.parts.compactMap { part -> String? in
            if case .text(let value) = part {
                return value
            }
            return nil
        }.joined(separator: "\n")
    }

    private static func defaultTopicTitle(_ filename: String) -> String {
        let base = filename.replacingOccurrences(of: ".md", with: "", options: .caseInsensitive)
        let parts = base.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { part -> String in
            let word = String(part)
            guard let first = word.first else { return word }
            return String(first).uppercased() + word.dropFirst()
        }
        let joined = parts.joined(separator: " ")
        return joined.isEmpty ? "Notes" : BotMemoryCore.sliceChars(joined, 160)
    }
}

// MARK: - Service

@MainActor
final class BotMemoryUpkeepService {
    static let defaultTickInterval: TimeInterval = 60
    static let maxModelCallsPerTick = 1

    private enum TaskOutcome {
        case completed
        case noOp
        case unavailable
        case deferred
        case failed(String)
    }

    private static let noModelBackoff: TimeInterval = 15 * 60

    private let policy: BotMemoryUpkeepPolicy
    private let planner: BotMemoryUpkeepPlanner
    private let stateStore: BotMemoryUpkeepStateStore
    private let tickInterval: TimeInterval
    private let calendar: Calendar
    private let clock: @Sendable () -> Date
    private let logger = AppLogger(category: "BotMemoryUpkeep")

    private(set) var state: BotMemoryUpkeepState
    private(set) var isRunning = false
    private var loopTask: Task<Void, Never>?
    private var isTicking = false
    private var modelCallsThisTick = 0

    /// botId -> kindName -> earliest retry/cooldown deadline (in-memory only;
    /// prevents hot LLM loops when a task fails or stays scheduled while memory
    /// remains over budget). Persisted timestamps carry the cross-launch state.
    private var blockedUntil: [String: [String: Date]] = [:]
    private var failureCounts: [String: [String: Int]] = [:]
    private var noModelLogged: Set<String> = []

    init(
        policy: BotMemoryUpkeepPolicy = BotMemoryUpkeepPolicy(),
        stateStore: BotMemoryUpkeepStateStore = BotMemoryUpkeepStateStore(),
        tickInterval: TimeInterval = BotMemoryUpkeepService.defaultTickInterval,
        calendar: Calendar = Calendar(identifier: .gregorian),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.policy = policy
        self.planner = BotMemoryUpkeepPlanner(policy: policy)
        self.stateStore = stateStore
        self.tickInterval = tickInterval
        self.calendar = calendar
        self.clock = clock
        self.state = stateStore.load()
    }

    // MARK: - Lifecycle

    /// Starts the periodic loop (ticking immediately, then every `tickInterval`).
    /// Idempotent: repeated foreground `start()` calls reuse the existing loop.
    func start() {
        guard loopTask == nil else { return }
        isRunning = true
        let interval = max(1, tickInterval)
        let clock = self.clock
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.tick(now: clock())
                let nanoseconds = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        isRunning = false
    }

    /// One serialized upkeep pass across the Bot roster. Called by the loop,
    /// foreground resume, and tests. Never throws; individual failures back off.
    func tick(now: Date = Date()) async {
        guard !isTicking else { return }
        isTicking = true
        defer { isTicking = false }

        var bots = BotStore.shared.bots
        if bots.isEmpty, !BotStore.shared.hasBootstrapped {
            await BotStore.shared.bootstrapIfNeeded()
            bots = BotStore.shared.bots
        }
        guard !bots.isEmpty else { return }

        modelCallsThisTick = 0
        let today = BotMemoryCore.memoryDate(now, calendar: calendar)
        for bot in bots {
            guard !Task.isCancelled else { break }
            guard BotDirectoryLayout.isValidBotId(bot.id) else { continue }
            guard !BotPausePolicy.isPaused(bot) else { continue }
            guard bot.toolPolicy.memoryEnabled else { continue }
            await maintain(bot: bot, now: now, today: today)
        }
    }

    // MARK: - Per-Bot pass

    private func maintain(bot: BotProfile, now: Date, today: String) async {
        let botId = bot.id
        let allThreads = await ChatStore.shared.listBotThreads(botId: botId, includeArchived: false)
        let userThreads = allThreads.filter { Self.isUserFacingThread($0) && $0.lastMessage != nil }

        let botState = state.bots[botId] ?? BotMemoryUpkeepBotState()
        let pendingThreads: Int
        if let lastCapture = botState.lastCapture {
            pendingThreads = userThreads.filter { $0.updatedAt > lastCapture }.count
        } else {
            pendingThreads = userThreads.count
        }

        let snapshot = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.readMemorySnapshot(botId: botId, today: today)
        }.value

        let tasks = planner.plan(
            now: now,
            calendar: calendar,
            lastTidy: botState.lastTidy,
            lastOrganize: botState.lastOrganize,
            lastCapture: botState.lastCapture,
            lastDream: botState.lastDream,
            entryCount: snapshot.entryCount,
            pendingThreads: pendingThreads,
            conversationCount: userThreads.count,
            memoryOverBudget: snapshot.overBudget,
            dreamAvailable: true,
            dreamIdeaAgeSeconds: nil
        )
        guard !tasks.isEmpty else { return }

        for task in tasks {
            if Task.isCancelled { break }
            let kind = task.kindName
            if let deadline = blockedUntil[botId]?[kind], deadline > now { continue }
            // The planner intentionally reschedules organize every tick while
            // memory is over budget; enforce the persisted minimum interval too
            // so a relaunch does not redo an organize pass straight away. A new
            // calendar day is allowed through so the daily organize still runs.
            if kind == "organize", let lastOrganize = botState.lastOrganize {
                let dayChanged = !calendar.isDate(lastOrganize, inSameDayAs: now)
                let elapsed = now.timeIntervalSince(lastOrganize)
                if !dayChanged && elapsed < policy.organizeMinIntervalSeconds { continue }
            }

            let outcome: TaskOutcome
            switch task {
            case .tidy(let reason):
                outcome = await runTidy(botId: botId, today: today, reason: reason)
            case .organize(let reason):
                outcome = await runOrganize(bot: bot, today: today, reason: reason)
            case .capture(let reason):
                outcome = await runCapture(
                    bot: bot,
                    today: today,
                    threads: userThreads,
                    lastCapture: botState.lastCapture,
                    reason: reason
                )
            case .dream(let reason):
                outcome = await runDream(
                    bot: bot,
                    today: today,
                    threads: userThreads,
                    reason: reason
                )
            }
            handle(outcome, botId: botId, kind: kind, now: now)
        }
    }

    // MARK: - Tasks

    private func runTidy(botId: String, today: String, reason: String) async -> TaskOutcome {
        let result = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.tidy(botId: botId, today: today)
        }.value
        if result.wroteChanges || result.archivedCount > 0 {
            logger.info("[BotMemoryUpkeep] bot=\(botId) tidy wrote=\(result.wroteChanges) archived=\(result.archivedCount) reason=\(reason)")
        } else {
            logger.debug("[BotMemoryUpkeep] bot=\(botId) tidy no changes reason=\(reason)")
        }
        return .completed
    }

    private func runOrganize(bot: BotProfile, today: String, reason: String) async -> TaskOutcome {
        let botId = bot.id
        let prep = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.organizerPrep(botId: botId, today: today)
        }.value
        guard !prep.candidates.isEmpty else {
            logger.debug("[BotMemoryUpkeep] bot=\(botId) organize skipped: no movable lines reason=\(reason)")
            return .noOp
        }
        guard let entry = resolveModelEntry(for: bot) else { return .unavailable }
        guard reserveModelCallSlot() else { return .deferred }

        let prompt = BotMemoryCore.organizePrompt(prep.candidates, topics: prep.topics, today: today)
        let modelOutcome = await callModel(
            entry: entry,
            prompt: prompt,
            maxTokens: 1536,
            temperature: 0.2,
            timeout: policy.modelTimeoutSeconds
        )
        let raw: String
        switch modelOutcome {
        case .success(let text):
            raw = text
        case .failure(let message):
            return .failed(message)
        case .timeout:
            return .failed("model call timed out after \(Int(policy.modelTimeoutSeconds))s")
        }

        guard let moves = BotMemoryCore.parseMoves(raw, candidates: prep.candidates) else {
            logger.warning("[BotMemoryUpkeep] bot=\(botId) organize produced invalid move JSON; skipping until next cycle")
            return .noOp
        }
        guard !moves.isEmpty else {
            logger.info("[BotMemoryUpkeep] bot=\(botId) organize kept all \(prep.candidates.count) candidate lines reason=\(reason)")
            return .noOp
        }

        let applied = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.applyOrganizerMoves(botId: botId, moves: moves)
        }.value
        guard applied.ok else {
            return .failed(applied.failure ?? "organize apply failed")
        }
        logger.info("[BotMemoryUpkeep] bot=\(botId) organize moved=\(applied.movedLines) topics=\(applied.topics.count) reason=\(reason)")
        return .completed
    }

    private func runCapture(
        bot: BotProfile,
        today: String,
        threads: [ChatSession],
        lastCapture: Date?,
        reason: String
    ) async -> TaskOutcome {
        let botId = bot.id
        let pending = threads.filter { thread in
            guard let lastCapture else { return true }
            return thread.updatedAt > lastCapture
        }.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
        guard let thread = pending.first else { return .noOp }

        let messages = await ChatStore.shared.loadMessages(sessionId: thread.id)
        let maxTurns = max(1, min(policy.maxCaptureTurns, policy.maxCaptureCallTurns))
        let maxBytes = max(1_000, policy.maxCaptureCallBytes)
        let prep = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.prepareCapture(
                messages: messages,
                after: lastCapture,
                maxTurns: maxTurns,
                maxBytes: maxBytes
            )
        }.value
        guard !prep.said.isEmpty || !prep.replied.isEmpty,
              BotMemoryCore.worthCapturing(said: prep.said, replied: prep.replied) else {
            logger.debug("[BotMemoryUpkeep] bot=\(botId) capture skipped trivial content thread=\(thread.id) reason=\(reason)")
            return .noOp
        }

        guard let entry = resolveModelEntry(for: bot) else { return .unavailable }
        guard reserveModelCallSlot() else { return .deferred }

        let context = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.captureContext(botId: botId)
        }.value
        let prompt = BotMemoryCapture.prompt(
            person: nil,
            botName: bot.name,
            said: prep.said,
            replied: prep.replied,
            today: today,
            existingMemory: context.memory,
            existingTopics: context.topics
        )
        let modelOutcome = await callModel(
            entry: entry,
            prompt: prompt,
            maxTokens: 2048,
            temperature: 0.2,
            timeout: policy.modelTimeoutSeconds
        )
        let raw: String
        switch modelOutcome {
        case .success(let text):
            raw = text
        case .failure(let message):
            return .failed(message)
        case .timeout:
            return .failed("model call timed out after \(Int(policy.modelTimeoutSeconds))s")
        }

        let candidates = BotMemoryCore.parseCandidates(raw, today: today)
        if candidates.isEmpty && !Self.isParseableCaptureResponse(raw) {
            return .failed("capture response was not valid candidate JSON")
        }
        let filed = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.fileCandidates(botId: botId, candidates: candidates, today: today)
        }.value
        logger.info("[BotMemoryUpkeep] bot=\(botId) capture thread=\(thread.id) turns=\(prep.turns) candidates=\(candidates.count) added=\(filed.added) topics=\(filed.topics.count) kept=\(filed.kept) reason=\(reason)")
        return .completed
    }

    private static func isParseableCaptureResponse(_ raw: String) -> Bool {
        func isJSONContainer(_ data: Data) -> Bool {
            guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
            return object is [String: Any] || object is [Any]
        }
        if let data = raw.data(using: .utf8), isJSONContainer(data) { return true }
        guard let start = raw.firstIndex(where: { $0 == "{" || $0 == "[" }),
              let end = raw.lastIndex(where: { $0 == "}" || $0 == "]" }),
              start < end else { return false }
        guard let data = String(raw[start...end]).data(using: .utf8) else { return false }
        return isJSONContainer(data)
    }

    private func runDream(
        bot: BotProfile,
        today: String,
        threads: [ChatSession],
        reason: String
    ) async -> TaskOutcome {
        let botId = bot.id
        let ordered = threads.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }.prefix(max(policy.maxDreamConversations, 8))

        var loaded: [(session: ChatSession, messages: [RawMessage])] = []
        loaded.reserveCapacity(ordered.count)
        for thread in ordered {
            let messages = await ChatStore.shared.loadMessages(sessionId: thread.id)
            loaded.append((session: thread, messages: messages))
        }
        let conversations = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.dreamConversations(loaded: loaded)
        }.value
        let selected = BotMemoryDream.selectDreamConversations(
            conversations,
            since: nil,
            excludingThreadId: nil,
            limit: max(1, policy.maxDreamConversations)
        )
        guard selected.count >= 2 else {
            logger.debug("[BotMemoryUpkeep] bot=\(botId) dream skipped: fewer than 2 owner-written conversations reason=\(reason)")
            return .noOp
        }

        guard let entry = resolveModelEntry(for: bot) else { return .unavailable }
        guard reserveModelCallSlot() else { return .deferred }

        let memory = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.readMemory(botId: botId)
        }.value
        let prompt = BotMemoryDream.dreamPrompt(conversations: selected, existingMemory: memory, today: today)
        let modelOutcome = await callModel(
            entry: entry,
            prompt: prompt,
            maxTokens: 2048,
            temperature: 0.2,
            timeout: policy.dreamTimeoutSeconds
        )
        let raw: String
        switch modelOutcome {
        case .success(let text):
            raw = text
        case .failure(let message):
            return .failed(message)
        case .timeout:
            return .failed("model call timed out after \(Int(policy.dreamTimeoutSeconds))s")
        }

        guard let parsed = BotMemoryDream.parseDream(raw, today: today) else {
            logger.warning("[BotMemoryUpkeep] bot=\(botId) dream produced invalid JSON; skipping until next cycle")
            return .noOp
        }
        let checked = BotMemoryDream.verifyDreamFacts(parsed, conversations: selected)
        let verifiedResult = BotMemoryDreamResult(
            learned: checked.learned,
            outdated: parsed.outdated,
            ideas: parsed.ideas
        )
        let dreamOutcome = BotMemoryDreamOutcome(
            result: verifiedResult,
            verified: checked.learned,
            prompt: prompt,
            skippedReason: nil,
            rawResponse: raw,
            dropped: checked.dropped
        )

        let isPrivate = bot.isPrivate
        let botName = bot.name
        let applied = await Task.detached(priority: .utility) {
            BotMemoryUpkeepIO.applyDream(
                botId: botId,
                isPrivate: isPrivate,
                botName: botName,
                outcome: dreamOutcome,
                today: today
            )
        }.value
        logger.info("[BotMemoryUpkeep] bot=\(botId) dream learned=\(applied.learnedFiled) topics=\(applied.topics.count) outdated=\(applied.outdatedSuperseded) aboutMe=\(applied.aboutMeLearned) ideas=\(parsed.ideas.count) dropped=\(checked.dropped) reason=\(reason)")
        return .completed
    }

    // MARK: - Outcome handling

    private func handle(_ outcome: TaskOutcome, botId: String, kind: String, now: Date) {
        let logKey = "\(botId):\(kind)"
        switch outcome {
        case .completed, .noOp:
            clearBlocked(botId: botId, kind: kind)
            clearFailureCount(botId: botId, kind: kind)
            noModelLogged.remove(logKey)
            recordCompletion(botId: botId, kind: kind, at: now)
            // A persisted lastOrganize timestamp plus the per-Bot cooldown guard
            // above already keeps over-budget organize from looping; no extra
            // in-memory block is needed (and none would survive a new day).
        case .unavailable:
            if noModelLogged.insert(logKey).inserted {
                logger.warning("[BotMemoryUpkeep] bot=\(botId) \(kind) skipped: no usable model/credential configured; will retry later")
            }
            setBlocked(botId: botId, kind: kind, until: now.addingTimeInterval(Self.noModelBackoff))
        case .deferred:
            logger.debug("[BotMemoryUpkeep] bot=\(botId) \(kind) deferred: model call budget for this tick reached")
        case .failed(let reason):
            logger.warning("[BotMemoryUpkeep] bot=\(botId) \(kind) failed: \(reason)")
            let attempt = incrementFailureCount(botId: botId, kind: kind)
            let delay = Self.failureBackoff(kind: kind, attempt: attempt)
            setBlocked(botId: botId, kind: kind, until: now.addingTimeInterval(delay))
        }
    }

    private func recordCompletion(botId: String, kind: String, at date: Date) {
        var botState = state.bots[botId] ?? BotMemoryUpkeepBotState()
        switch kind {
        case "tidy":
            botState.lastTidy = date
        case "organize":
            botState.lastOrganize = date
        case "capture":
            botState.lastCapture = date
        case "dream":
            botState.lastDream = date
        default:
            return
        }
        state.bots[botId] = botState
        if !stateStore.save(state) {
            logger.warning("[BotMemoryUpkeep] failed to persist state for bot \(botId)")
        }
    }

    private func setBlocked(botId: String, kind: String, until: Date) {
        var perBot = blockedUntil[botId] ?? [:]
        perBot[kind] = until
        blockedUntil[botId] = perBot
    }

    private func clearBlocked(botId: String, kind: String) {
        guard var perBot = blockedUntil[botId] else { return }
        perBot.removeValue(forKey: kind)
        if perBot.isEmpty {
            blockedUntil.removeValue(forKey: botId)
        } else {
            blockedUntil[botId] = perBot
        }
    }

    private func incrementFailureCount(botId: String, kind: String) -> Int {
        var perBot = failureCounts[botId] ?? [:]
        let next = (perBot[kind] ?? 0) + 1
        perBot[kind] = next
        failureCounts[botId] = perBot
        return next
    }

    private func clearFailureCount(botId: String, kind: String) {
        guard var perBot = failureCounts[botId] else { return }
        perBot.removeValue(forKey: kind)
        if perBot.isEmpty {
            failureCounts.removeValue(forKey: botId)
        } else {
            failureCounts[botId] = perBot
        }
    }

    /// Exponential per-Bot backoff for repeated failures, capped so a broken
    /// provider is retried a few times per hour at most instead of every tick.
    private static func failureBackoff(kind: String, attempt: Int) -> TimeInterval {
        let base: TimeInterval
        let cap: TimeInterval
        switch kind {
        case "tidy":
            base = 5 * 60
            cap = 60 * 60
        case "organize":
            base = 60 * 60
            cap = 12 * 60 * 60
        case "capture":
            base = 2 * 60
            cap = 30 * 60
        case "dream":
            base = 15 * 60
            cap = 6 * 60 * 60
        default:
            base = 5 * 60
            cap = 60 * 60
        }
        let exponent = min(max(attempt - 1, 0), 5)
        return min(base * pow(2, Double(exponent)), cap)
    }

    // MARK: - Model resolution / calls

    private func resolveModelEntry(for bot: BotProfile) -> ModelEntry? {
        let store = ProviderConfigStore.shared
        func usable(_ entry: ModelEntry) -> Bool {
            guard !entry.isHidden else { return false }
            guard let instance = store.instance(for: entry.providerInstanceId) else { return false }
            return instance.isEnabled && instance.hasAnyCredential
        }

        if let override = bot.modelIdOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            if let match = store.modelEntries.first(where: {
                ($0.id == override || $0.model.id == override) && usable($0)
            }) {
                return match
            }
        }

        if let groupId = bot.modelGroupId,
           let group = store.group(for: groupId),
           let entryId = ModelGroupRouter.resolve(
               group: group,
               sessionId: "bot-memory-upkeep-\(bot.id)",
               store: store
           ),
           let entry = store.entry(for: entryId),
           usable(entry) {
            return entry
        }

        return store.resolvedAgentLoopEntries.first(where: usable)
    }

    private func reserveModelCallSlot() -> Bool {
        if modelCallsThisTick >= Self.maxModelCallsPerTick { return false }
        modelCallsThisTick += 1
        return true
    }

    private func callModel(
        entry: ModelEntry,
        prompt: String,
        maxTokens: Int,
        temperature: Double?,
        timeout: TimeInterval
    ) async -> BotMemoryModelCallOutcome {
        let gate = BotMemoryModelCallGate()
        let seconds = min(max(1, timeout), 3600)

        let sendTask = Task { @MainActor in
            let outcome: BotMemoryModelCallOutcome
            do {
                let provider = try await LLMProviderFactory.makeProvider(
                    for: entry,
                    sessionId: OpenCodeChannel.oneOffSessionId()
                )
                let response = try await provider.sendMessage(
                    messages: [LLMMessage(role: .user, content: prompt)],
                    systemPrompt: nil,
                    maxTokens: maxTokens,
                    temperature: temperature
                )
                let text = response.text
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    outcome = .failure("empty response")
                } else {
                    outcome = .success(text)
                }
            } catch is CancellationError {
                outcome = .failure("cancelled")
            } catch {
                outcome = .failure(Self.describe(error))
            }
            gate.finish(outcome)
        }

        let timeoutTask = Task { @MainActor in
            let nanoseconds = UInt64(seconds * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            gate.finish(.timeout)
        }

        gate.attach(sendTask)
        gate.attach(timeoutTask)
        return await gate.wait()
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if !nsError.localizedDescription.isEmpty {
            return nsError.localizedDescription
        }
        return String(describing: error)
    }

    // MARK: - Helpers

    private static func isUserFacingThread(_ session: ChatSession) -> Bool {
        if session.isChild || session.isArchivedBotSegment { return false }
        if let source = session.source {
            switch source {
            case "scheduled", "room", "bot-self-thread":
                return false
            default:
                break
            }
        }
        return true
    }
}
