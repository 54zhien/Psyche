//
//  BotAppServices.swift
//  Psyche - App-level services wiring OpenBot-parity engines into the host
//
//  Owns the routine engine (with a real LocalSwiftBotRuntime-backed fire
//  closure), the findings store, the memory-upkeep service, and lifecycle
//  ticks for handoff/routines/memory upkeep.
//  Kept in Agent/Bots so the synchronized Xcode group picks it up without a
//  project file edit.
//

import Foundation
import EventKit
import UIKit

@MainActor
final class BotAppServices {
    static let shared = BotAppServices()

    let routineEngine: BotRoutineEngine
    let findingsStore: BotFindingsStore
    let memoryUpkeepService: BotMemoryUpkeepService

    private let routineStore: BotRoutineStore
    private var routineDriver: BotRoutineTickDriver?

    private init() {
        self.memoryUpkeepService = BotMemoryUpkeepService()

        let routineStore = BotRoutineStore(fileURL: BotRoutineStore.defaultFileURL())
        self.routineStore = routineStore

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let findingsURL = base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("findings", isDirectory: true)
            .appendingPathComponent("findings.json")
        self.findingsStore = BotFindingsStore(fileURL: findingsURL)

        self.routineEngine = BotRoutineEngine(
            store: routineStore,
            fire: { request in
                try await BotAppServices.shared.fireRoutine(request)
            },
            postRoom: { post in
                try await BotAppServices.shared.postRoutineToRoom(post)
            },
            checkRunner: { routine, now in
                await BotAppServices.shared.checkRoutine(routine, at: now)
            }
        )
    }

    // MARK: - Lifecycle

    func start() {
        if routineDriver == nil {
            routineDriver = BotRoutineTickDriver(engine: routineEngine, interval: 30)
        }
        routineDriver?.start()
        let engine = routineEngine
        Task { try? await engine.runStartupRoutines() }
        memoryUpkeepService.start()
        BotAPIService.shared.start()
        let coordinator = BotHandoffCoordinator.shared
        Task { await coordinator.ensureTicking() }
    }

    func appDidEnterBackground() {
        BotAPIService.shared.applicationDidEnterBackground()
        let coordinator = BotHandoffCoordinator.shared
        Task { await coordinator.handleAppDidEnterBackground() }
    }

    func appWillEnterForeground() {
        BotAPIService.shared.applicationWillEnterForeground()
        let coordinator = BotHandoffCoordinator.shared
        let memoryUpkeep = memoryUpkeepService
        Task {
            await coordinator.handleAppWillEnterForeground()
            await coordinator.ensureTicking()
            await memoryUpkeep.tick(now: Date())
        }
        _ = routineDriver
    }

    // MARK: - Routine host closures

    private func fireRoutine(_ request: BotRoutineFireRequest) async throws -> BotRoutineFireResult {
        let botId = request.routine.botId
        guard let bot = await resolveBot(botId) else {
            throw BotRoutineFireError.setup("The Bot for this routine no longer exists.")
        }
        let session: ChatSession
        if request.routine.sameConversation {
            guard let active = await BotStore.shared.openOrCreateActiveSession(for: botId) else {
                throw BotRoutineFireError.setup("Could not open the Bot's conversation.")
            }
            session = active
        } else {
            // Keep each run independently inspectable without changing the
            // Bot's active session or appending prompts to its main history.
            let modelId = BotStore.shared.resolvedDefaultModelId(for: bot)
            session = await ChatStore.shared.createSession(
                modelId: modelId, title: request.routine.name,
                source: "scheduled", botId: botId
            )
            guard await ChatStore.shared.getSession(session.id) != nil else {
                throw BotRoutineFireError.setup("Could not save the routine conversation.")
            }
        }
        let runtime = LocalSwiftBotRuntime.shared
        // A routine launched by the current turn cannot wait behind itself.
        // The engine persists busy retries and resumes them on a later tick.
        guard !runtime.isRunning(sessionId: session.id) else { throw BotRoutineFireError.busy }
        let stream = runtime.sendTurn(BotTurnRequest(
            botId: botId,
            sessionId: session.id,
            prompt: request.prompt,
            initiator: .routine
        ))
        var finalText = ""
        var failure: String?
        var cancelled = false
        for await event in stream {
            switch event {
            case .started, .textDelta, .toolActivity:
                break
            case .completed(let text):
                finalText = text
            case .failed(let reason):
                failure = reason
            case .cancelled:
                cancelled = true
            }
        }
        if let failure {
            throw BotRoutineFireError.provider(failure)
        }
        if cancelled {
            throw BotRoutineFireError.cancelled
        }
        return BotRoutineFireResult.succeeded(output: finalText)
    }

    /// Read only sources for which the application has an actual adapter.
    /// Missing permissions or unsupported sources fail closed before an AI turn.
    private func checkRoutine(_ routine: BotRoutine, at now: Date) async -> BotRoutineCheckResult {
        func unavailable(_ message: String) -> BotRoutineCheckResult {
            BotRoutineCheckResult(outcome: .failed, checkedAt: now, error: message)
        }
        let enabled = routine.checks.filter { $0.enabled }
        if enabled.contains(where: { $0.kind == .mail || $0.kind == .custom }) {
            return unavailable("This app cannot read the configured mail or custom check source. Update the routine's checks.")
        }
        if enabled.contains(where: { $0.kind == .calendar }) {
            guard enabled.filter({ $0.kind == .calendar }).allSatisfy({ config in
                guard let app = config.app, !app.isEmpty else { return true }
                return ["calendar", "apple-calendar", "applecalendar"].contains(app.lowercased())
            }) else {
                return unavailable("The configured calendar provider is not available to routine checks.")
            }
            guard UIApplication.shared.applicationState == .active else {
                return unavailable("Calendar checks require an active app to verify permission.")
            }
            guard case .allowed = await OffloadPermissionManager.shared.checkPermission(
                for: "apple-calendar", sessionId: nil, fullCommand: "Routine calendar check"
            ) else {
                return unavailable("Calendar permission was not granted.")
            }
            let status = EKEventStore.authorizationStatus(for: .event)
            let hasCalendarAccess: Bool
            if #available(iOS 17.0, *) {
                hasCalendarAccess = status == .fullAccess
            } else {
                hasCalendarAccess = status == .authorized
            }
            guard hasCalendarAccess else {
                return unavailable("Full calendar access is required. Grant calendar access before running this routine.")
            }
        }
        var events: [BotRoutineCalendarEvent] = []
        if enabled.contains(where: { $0.kind == .calendar }) {
            let eventStore = EKEventStore()
            let predicate = eventStore.predicateForEvents(
                withStart: now, end: now.addingTimeInterval(24 * 60 * 60), calendars: nil
            )
            events = eventStore.events(matching: predicate).compactMap { event in
                guard let id = event.eventIdentifier, let start = event.startDate,
                      let end = event.endDate else { return nil }
                return BotRoutineCalendarEvent(
                    id: "\(id):\(start.timeIntervalSince1970)", title: event.title ?? "",
                    startsAt: start, endsAt: end, calendarName: event.calendar?.title,
                    accountId: event.calendar?.source.sourceIdentifier, isAllDay: event.isAllDay
                )
            }
        }
        var result = BotRoutineCheckEvaluator.evaluate(
            routine: routine, snapshot: BotRoutineCheckSnapshot(calendarEvents: events, now: now)
        )
        let seen = Set(routine.checkState?.seenIds ?? [])
        for config in enabled where config.kind == .runs {
            guard config.accountId == nil, config.app == nil || config.app == "psyche" else {
                return unavailable("Run history checks do not support the configured account or app.")
            }
            let runs = await routineStore.runs(limit: -1).filter {
                $0.routineId != routine.id && $0.botId == routine.botId
                    && ($0.status == .failed || $0.status == .needsAttention)
            }
            for run in runs {
                let id = "runs:\(run.id)"
                let detail = run.error ?? run.attention ?? run.status.rawValue
                if seen.contains(id) || result.findings.contains(where: { $0.id == id }) { continue }
                if let query = config.query, !query.isEmpty,
                   !run.routineName.localizedCaseInsensitiveContains(query),
                   !detail.localizedCaseInsensitiveContains(query) { continue }
                result.findings.append(BotRoutineCheckFinding(
                    id: id, kind: .runs, title: run.routineName, detail: detail,
                    sourceApp: "Psyche", sourceRef: run.id, createdAt: run.updatedAt
                ))
            }
        }
        result.findings = Array(result.findings.prefix(BotRoutineLimits.maxFindingsPerCheck))
        result.outcome = result.findings.isEmpty ? .quiet : .raised
        result.summary = result.findings.isEmpty ? nil : "\(result.findings.count) new item(s)"
        return result
    }

    private func postRoutineToRoom(_ post: BotRoutineRoomPost) async throws -> BotRoutineFireResult {
        guard let bot = await resolveBot(post.botId) else {
            throw BotRoutineFireError.setup("The Bot for this routine no longer exists.")
        }
        let outcome = await BotRoomOrchestrator.shared.postFromBot(
            roomId: post.roomId,
            fromBot: bot,
            text: post.text,
            triggerResponders: !post.mentions.isEmpty,
            explicitMentionIds: post.mentions
        )
        guard outcome.ok else {
            throw BotRoutineFireError.setup(outcome.message)
        }
        return BotRoutineFireResult.succeeded(output: post.text)
    }

    private func resolveBot(_ id: String) async -> BotProfile? {
        if let cached = BotStore.shared.bot(id: id) { return cached }
        return await ChatStore.shared.getBot(id)
    }
}
