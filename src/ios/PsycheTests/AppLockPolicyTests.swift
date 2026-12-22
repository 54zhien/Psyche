import XCTest
@testable import Psyche

/// Pure decision rules for the app lock.
final class AppLockPolicyTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func evaluate(enabled: Bool = true,
                          biometrics: Bool = true,
                          stamp: Date?,
                          idle: Int,
                          background: TimeInterval? = nil) -> AppLockPolicy.Evaluation {
        AppLockPolicy.evaluate(appLockEnabled: enabled,
                               biometricsAvailable: biometrics,
                               unlockStamp: stamp,
                               idleSeconds: idle,
                               now: now,
                               backgroundDuration: background)
    }

    func testDisabledNeverLocks() {
        XCTAssertFalse(evaluate(enabled: false, stamp: nil, idle: 60).isLocked)
    }

    func testNoBiometricsNeverLocks() {
        XCTAssertFalse(evaluate(biometrics: false, stamp: nil, idle: 60).isLocked)
    }

    func testColdLaunchLocks() {
        XCTAssertTrue(evaluate(stamp: nil, idle: 60).isLocked)
    }

    func testExpiredIdleLocks() {
        XCTAssertTrue(evaluate(stamp: now.addingTimeInterval(-61), idle: 60).isLocked)
    }

    func testFreshIdleStaysUnlocked() {
        XCTAssertFalse(evaluate(stamp: now.addingTimeInterval(-30), idle: 60).isLocked)
    }

    func testNeverAutoLockKeepsTheUnlock() {
        XCTAssertFalse(evaluate(stamp: now.addingTimeInterval(-9999), idle: 0).isLocked)
    }

    func testLockOnExitLocksAndConsumesTheStamp() {
        let result = evaluate(stamp: now.addingTimeInterval(-5), idle: -1, background: 60)
        XCTAssertTrue(result.isLocked)
        XCTAssertTrue(result.clearUnlockStamp)
    }

    func testLockOnExitBlipKeepsTheUnlock() {
        let result = evaluate(stamp: now.addingTimeInterval(-5), idle: -1, background: 2)
        XCTAssertFalse(result.isLocked)
        XCTAssertFalse(result.clearUnlockStamp)
    }

    /// The acceptance criterion: a cancelled/failed biometric must not unlock.
    func testCancelledBiometricDoesNotUnlock() {
        XCTAssertFalse(AppLockPolicy.unlocksApp(authenticationSucceeded: false))
        XCTAssertTrue(AppLockPolicy.unlocksApp(authenticationSucceeded: true))
    }

    // MARK: - [T-applock-toggle-intent] Lock App switch

    func testNoOpToggleDoesNotPrompt() {
        XCTAssertFalse(AppLockPolicy.appLockToggleRequiresAuthentication(desired: true, current: true))
        XCTAssertFalse(AppLockPolicy.appLockToggleRequiresAuthentication(desired: false, current: false))
    }

    func testBothDirectionsRequireAuthentication() {
        XCTAssertTrue(AppLockPolicy.appLockToggleRequiresAuthentication(desired: false, current: true))
        XCTAssertTrue(AppLockPolicy.appLockToggleRequiresAuthentication(desired: true, current: false))
    }

    func testCancelledPromptWritesNothing() {
        XCTAssertNil(AppLockPolicy.appLockValueAfterAuthentication(
            desired: false, current: true, authenticated: false))
        XCTAssertNil(AppLockPolicy.appLockValueAfterAuthentication(
            desired: true, current: false, authenticated: false))
    }

    func testSuccessfulPromptWritesTheDesiredValue() {
        XCTAssertEqual(AppLockPolicy.appLockValueAfterAuthentication(
            desired: false, current: true, authenticated: true), false)
        XCTAssertEqual(AppLockPolicy.appLockValueAfterAuthentication(
            desired: true, current: false, authenticated: true), true)
    }

    func testNoOpToggleWritesNothing() {
        XCTAssertNil(AppLockPolicy.appLockValueAfterAuthentication(
            desired: true, current: true, authenticated: true))
    }
}
