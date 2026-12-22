//
//  OffloadDispatchGate.swift
//  Psyche
//

import Foundation

@objc public final class OffloadDispatchGate: NSObject {
    private static let logger = AppLogger(category: "OffloadGate")
    private static let hardTimeout: TimeInterval = 45

    /// Returns `{ "allowed": Bool, "message": String?
    @objc public static func evaluate(command: String, fsContext: UInt64) -> NSDictionary {
        let caller = ISHExecutionCoordinator.callerSessionId(fsContext: fsContext)
        logger.info("[OffloadGate] command=\(command) caller=\(caller.sid?.prefix(8) ?? "nil") via=\(caller.source)")

        let semaphore = DispatchSemaphore(value: 0)
        var allowed = false
        var denialMessage: String?

        Task { @MainActor in
            let result = await OffloadPermissionManager.shared.checkPermission(
                for: command,
                sessionId: caller.sid,
                fullCommand: command
            )
            switch result {
            case .allowed:
                allowed = true
            case .denied(let message):
                denialMessage = message
            }
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + hardTimeout) == .timedOut {
            logger.warning("[OffloadGate] timed out waiting for a decision on \(command)")
            return [
                "allowed": false,
                "message": "Permission check timed out for '\(command)'. To change permissions: [Open Permissions](psyche://settings/permissions)",
            ]
        }
        if allowed {
            return ["allowed": true]
        }
        return [
            "allowed": false,
            "message": denialMessage ?? "Permission denied: '\(command)'. To change permissions: [Open Permissions](psyche://settings/permissions)",
        ]
    }
}
