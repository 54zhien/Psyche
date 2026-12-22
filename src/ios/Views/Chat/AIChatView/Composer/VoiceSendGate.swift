//
//  VoiceSendGate.swift
//  Psyche
//

import Foundation

/// One pending "finish recognition, then send" at a time, identified by an attempt number.
struct VoiceSendGate {
    /// How a wait ended.
    enum End: String {
        /// Recognition finished: send what is in the transcript.
        case send
        /// A transcription failed while waiting; the retry prompt is up.
        case transcriptionFailed
        /// Recognition did not finish in time.
        case timedOut
        /// The user cancelled the transcription.
        case cancelled
        /// The user started recording again.
        case recordingRestarted
        /// The user edited, deleted or replaced the text.
        case textEdited
        /// Voice mode was left (keyboard, close) or reset.
        case voiceDismissed
        /// The chat page went away.
        case chatLeft
    }

    /// The decision of one poll tick.
    enum Verdict: Equatable {
        case keepWaiting
        case end(End)
    }

    private(set) var lastAttempt = 0
    private(set) var pending: Int?

    var isWaiting: Bool { pending != nil }

    /// Start a wait. nil when one is already pending - the caller must then do nothing at all.
    mutating func begin() -> Int? {
        guard pending == nil else { return nil }
        lastAttempt += 1
        pending = lastAttempt
        return lastAttempt
    }

    /// Whether `attempt` is the wait that is pending right now.
    func isCurrent(_ attempt: Int) -> Bool { pending == attempt }

    /// End `attempt`.
    mutating func conclude(_ attempt: Int) -> Bool {
        guard pending == attempt else { return false }
        pending = nil
        return true
    }

    /// One 0.1 s poll tick of a pending wait.
    static func verdict(queuedSegments: Int, inFlight: Int, failedSinceStart: Bool,
                        elapsed: TimeInterval, timeout: TimeInterval,
                        idleTicks: inout Int) -> Verdict {
        let idle = queuedSegments == 0 && inFlight == 0
        idleTicks = (idle && elapsed >= 0.3) ? idleTicks + 1 : 0
        if failedSinceStart { return .end(.transcriptionFailed) }
        if idleTicks >= 2 { return .end(.send) }
        if elapsed >= timeout { return .end(.timedOut) }
        return .keepWaiting
    }
}
