//
//  BotRuntime.swift
//  Psyche
//

import Foundation

/// What caused a turn to run.
enum BotRunInitiator: String, Codable, Hashable, Sendable {
    case person
    case handoff
    case routine
}

/// One turn to deliver to a Bot session.
struct BotTurnRequest: Sendable {
    let botId: String
    let sessionId: String
    let prompt: String
    let initiator: BotRunInitiator
    let attachments: [URL]

    init(
        botId: String,
        sessionId: String,
        prompt: String,
        initiator: BotRunInitiator = .person,
        attachments: [URL] = []
    ) {
        self.botId = botId
        self.sessionId = sessionId
        self.prompt = prompt
        self.initiator = initiator
        self.attachments = attachments
    }
}

/// The observable lifecycle of one Bot turn.
enum BotRuntimeEvent: Sendable {
    case started(turnId: String)
    case textDelta(String)
    case toolActivity(name: String, title: String)
    case completed(finalText: String)
    case failed(String)
    case cancelled
}

/// Execution seam.
@MainActor
protocol BotRuntime: AnyObject {
    /// "localIOS" or "remoteHost" - the registry key family this runtime serves.
    var targetKindKey: String { get }

    func sendTurn(_ request: BotTurnRequest) -> AsyncStream<BotRuntimeEvent>
    func cancel(sessionId: String)
    func isRunning(sessionId: String) -> Bool
}

/// Target → runtime lookup.
@MainActor
final class BotRuntimeRegistry {
    static let shared = BotRuntimeRegistry()

    /// Keys are "localIOS", "remoteHost:<hostId>", or the generic "remoteHost" fallback.
    private var runtimes: [String: any BotRuntime] = [:]

    private init() {
        register(LocalSwiftBotRuntime.shared, forKey: "localIOS")
    }

    func register(_ runtime: any BotRuntime, forKey key: String) {
        runtimes[key] = runtime
    }

    func runtime(for target: BotExecutionTarget) -> (any BotRuntime)? {
        switch target {
        case .localIOS:
            return runtimes["localIOS"]
        case .remoteHost(let hostId, _):
            return runtimes["remoteHost:\(hostId)"] ?? runtimes["remoteHost"]
        }
    }
}
