//
//  BotRuntime.swift
//  Psyche - bot execution seam (Agent/Bots)

import Foundation

/// What caused a turn to run. Carried on the request so a runtime can apply
/// the right delivery posture (a person waits; a handoff / routine is a
/// background turn).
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
    let handoffId: String?
    let attachments: [URL]
    let resetRoomContext: Bool

    init(
        botId: String,
        sessionId: String,
        prompt: String,
        initiator: BotRunInitiator = .person,
        handoffId: String? = nil,
        attachments: [URL] = [],
        resetRoomContext: Bool = false
    ) {
        self.botId = botId
        self.sessionId = sessionId
        self.prompt = prompt
        self.initiator = initiator
        self.handoffId = handoffId
        self.attachments = attachments
        self.resetRoomContext = resetRoomContext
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

/// Execution seam. Implementations own their transport; the protocol only
/// promises a streamed turn plus a way to cancel / inspect one session.
@MainActor
protocol BotRuntime: AnyObject {
    func sendTurn(_ request: BotTurnRequest) -> AsyncStream<BotRuntimeEvent>
    func cancel(sessionId: String)
    func isRunning(sessionId: String) -> Bool
}
