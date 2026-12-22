//
//  AppLockPolicy.swift
//  Psyche
//

import Foundation

enum AppLockPolicy {

    /// Grace window for "Lock on exit" mode: only a background spell of at least this long counts as the
    /// user actually leaving and re-locks the app.
    static let lockOnExitGraceSeconds: TimeInterval = 15

    struct Evaluation: Equatable {
        /// Whether the lock screen must be shown.
        var isLocked: Bool
        /// Whether the cached unlock stamp must be dropped as part of this decision (lock-on-exit only, once
        /// the grace window has elapsed).
        var clearUnlockStamp: Bool
    }

    /// Parameters.
    static func evaluate(appLockEnabled: Bool,
                         biometricsAvailable: Bool,
                         unlockStamp: Date?,
                         idleSeconds: Int,
                         now: Date,
                         backgroundDuration: TimeInterval?) -> Evaluation {
        guard appLockEnabled, biometricsAvailable else {
            return Evaluation(isLocked: false, clearUnlockStamp: false)
        }
        guard let stamp = unlockStamp else {
            return Evaluation(isLocked: true, clearUnlockStamp: false)
        }
        if idleSeconds < 0 {
            if let bg = backgroundDuration, bg >= lockOnExitGraceSeconds {
                return Evaluation(isLocked: true, clearUnlockStamp: true)
            }
            return Evaluation(isLocked: false, clearUnlockStamp: false)
        }
        if idleSeconds == 0 {
            return Evaluation(isLocked: false, clearUnlockStamp: false)
        }
        return Evaluation(
            isLocked: now.timeIntervalSince(stamp) >= TimeInterval(idleSeconds),
            clearUnlockStamp: false
        )
    }

    /// A failed or cancelled biometric attempt must never unlock.
    static func unlocksApp(authenticationSucceeded: Bool) -> Bool {
        authenticationSucceeded
    }

    /// A tap on the "Lock App" switch must ask for biometrics only when it actually changes the setting.
    static func appLockToggleRequiresAuthentication(desired: Bool, current: Bool) -> Bool {
        desired != current
    }

    /// The value to persist after the biometric prompt, or `nil` to leave the setting untouched.
    static func appLockValueAfterAuthentication(desired: Bool,
                                                current: Bool,
                                                authenticated: Bool) -> Bool? {
        guard desired != current else { return nil }
        return authenticated ? desired : nil
    }
}
