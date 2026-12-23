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
            }
        )
    }

    // MARK: - Lifecycle

    func start() {
        if routineDriver == nil {
            routineDriver = BotRoutineTickDriver(engine: routineEngine, interval: 30)
        }
        routineDriver?.start()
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
        guard let profile = await resolveBot(botId) else {
            throw BotRoutineFireError.setup("The Bot for this routine no longer exists.")
        }
        if BotPausePolicy.isPaused(profile) {
            throw BotRoutineFireError.refused
        }
        guard let session = await BotStore.shared.openOrCreateActiveSession(for: botId) else {
            throw BotRoutineFireError.setup("Could not open the Bot's conversation.")
        }
        let runtime = BotRuntimeRegistry.shared.runtime(for: profile.executionTarget)
            ?? LocalSwiftBotRuntime.shared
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

    private func postRoutineToRoom(_ post: BotRoutineRoomPost) async throws -> BotRoutineFireResult {
        guard let bot = await resolveBot(post.botId) else {
            throw BotRoutineFireError.setup("The Bot for this routine no longer exists.")
        }
        let outcome = await BotRoomOrchestrator.shared.postFromBot(
            roomId: post.roomId,
            fromBot: bot,
            text: post.text,
            triggerResponders: post.isGoal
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
