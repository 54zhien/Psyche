//
//  SessionLockStore.swift
//  Psyche
//

import Foundation
import Combine
import LocalAuthentication

/// UserDefaults keys for the Face ID protection feature.
enum SessionLockDefaultsKey {
    /// Bool - global on/off switch for Face ID protection.
    static let enabled = "faceIDProtectionEnabled"
    /// Int - idle-timeout in seconds (0 = never auto re-lock).
    static let idleSeconds = "faceIDProtectionIdleSeconds"
    /// JSON-encoded `[String]` - list of session IDs the user has locked.
    static let lockedIds = "faceIDProtectionLockedSessionIds"
    /// Bool - app-level lock on/off.
    static let appLockEnabled = "faceIDAppLockEnabled"
    /// Int - app-level re-lock idle timeout in seconds (0 = never, -1 = on exit).
    static let appLockIdleSeconds = "faceIDAppLockIdleSeconds"
}

/// Built-in idle-timeout choices surfaced in Settings.
struct SessionLockIdleOption: Identifiable, Equatable {
    let seconds: Int
    let labelKey: LocalizedStringResource

    var id: Int { seconds }

    static let allOptions: [SessionLockIdleOption] = [
        .init(seconds: -1,   labelKey: "Lock on exit"),
        .init(seconds: 30,   labelKey: "30 seconds"),
        .init(seconds: 60,   labelKey: "1 minute"),
        .init(seconds: 300,  labelKey: "5 minutes"),
        .init(seconds: 600,  labelKey: "10 minutes"),
        .init(seconds: 900,  labelKey: "15 minutes"),
        .init(seconds: 3600, labelKey: "1 hour"),
        .init(seconds: 0,    labelKey: "Never auto-lock"),
    ]
}

@MainActor
final class SessionLockStore: ObservableObject {
    static let shared = SessionLockStore()

    /// Sessions the user has locked.
    @Published private(set) var lockedSessionIds: Set<String> = []

    /// In-memory: last successful biometric unlock per session.
    private var unlockedAt: [String: Date] = [:]

    private let defaults: UserDefaults
    private var defaultsObserver: NSObjectProtocol?

    /// Injectable for tests; production callers use `shared`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.lockedSessionIds = Self.loadLocked(from: defaults)
        // Settings UI writes `globalEnabled` / `idleTimeoutSeconds` via
        // @AppStorage which bypasses this object. Observe UserDefaults so
        // every dependent view re-renders when those keys change.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    // MARK: - Persistence

    private static func loadLocked(from defaults: UserDefaults) -> Set<String> {
        guard let data = defaults.data(forKey: SessionLockDefaultsKey.lockedIds),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(ids)
    }

    private func persistLocked() {
        let ids = Array(lockedSessionIds)
        if let data = try? JSONEncoder().encode(ids) {
            defaults.set(data, forKey: SessionLockDefaultsKey.lockedIds)
        }
    }

    // MARK: - Lock state queries

    func isLocked(_ sessionId: String) -> Bool {
        lockedSessionIds.contains(sessionId)
    }

    /// True when the user has unlocked this session AND the idle timeout has not yet elapsed.
    func isCurrentlyUnlocked(_ sessionId: String) -> Bool {
        guard isLocked(sessionId) else { return true }
        guard let stamp = unlockedAt[sessionId] else { return false }
        let idle = idleTimeoutSeconds
        if idle == 0 {
            return true
        }
        if idle < 0 {
            return true
        }
        return Date().timeIntervalSince(stamp) < TimeInterval(idle)
    }

    /// Shared "should this session render as locked in the UI" check.
    func isVisuallyLocked(_ sessionId: String) -> Bool {
        guard globalEnabled, BiometricAuth.isAvailable else { return false }
        guard isLocked(sessionId) else { return false }
        return !isCurrentlyUnlocked(sessionId)
    }

    // MARK: - Mutations

    /// Lock a session.
    func lock(_ sessionId: String) {
        guard !sessionId.isEmpty else { return }
        if lockedSessionIds.insert(sessionId).inserted {
            unlockedAt.removeValue(forKey: sessionId)
            persistLocked()
        }
    }

    /// Permanently unlock a session (removes it from the locked set).
    func unlockPermanently(_ sessionId: String) {
        if lockedSessionIds.remove(sessionId) != nil {
            unlockedAt.removeValue(forKey: sessionId)
            persistLocked()
        }
    }

    /// Note a successful biometric unlock - keeps the session in the locked set but starts the idle-reset
    /// clock.
    func noteUnlock(_ sessionId: String) {
        guard isLocked(sessionId) else { return }
        unlockedAt[sessionId] = Date()
        objectWillChange.send()
    }

    /// Drop the session's "currently unlocked" timestamp without removing it from the locked set - used
    /// when the app backgrounds long enough or the user navigates away and the idle window has elapsed.
    func relockIfIdleExpired(_ sessionId: String) {
        guard isLocked(sessionId), let stamp = unlockedAt[sessionId] else { return }
        let idle = idleTimeoutSeconds
        guard idle > 0 else { return }
        if Date().timeIntervalSince(stamp) >= TimeInterval(idle) {
            unlockedAt.removeValue(forKey: sessionId)
            objectWillChange.send()
        }
    }

    /// Drop every cached unlock - call when the app enters background (foreground re-evaluates each locked
    /// session against the idle window).
    func clearAllUnlocks() {
        guard !unlockedAt.isEmpty else { return }
        unlockedAt.removeAll()
        objectWillChange.send()
    }

    /// Evict all idle-expired unlocks.
    func evictIdleExpired() {
        let idle = idleTimeoutSeconds
        guard idle > 0, !unlockedAt.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-TimeInterval(idle))
        let before = unlockedAt.count
        unlockedAt = unlockedAt.filter { _, stamp in stamp > cutoff }
        if unlockedAt.count != before {
            objectWillChange.send()
        }
    }

    /// Drop the unlock stamp for a specific session - e.g. when the user navigates back to the list, so
    /// revisiting it later requires Face ID even within the idle window.
    func clearUnlock(_ sessionId: String) {
        if unlockedAt.removeValue(forKey: sessionId) != nil {
            objectWillChange.send()
        }
    }

    // MARK: - Global preferences (read-through to UserDefaults)

    /// Master enable for the feature.
    var globalEnabled: Bool {
        get { defaults.object(forKey: SessionLockDefaultsKey.enabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: SessionLockDefaultsKey.enabled) }
    }

    /// Idle window in seconds. 0 = never auto-lock once unlocked this run.
    var idleTimeoutSeconds: Int {
        get { defaults.object(forKey: SessionLockDefaultsKey.idleSeconds) as? Int ?? 300 }
        set { defaults.set(newValue, forKey: SessionLockDefaultsKey.idleSeconds) }
    }

    /// Convenience: is the protection effectively active right now?
    func isProtectionActive(for sessionId: String) -> Bool {
        guard globalEnabled else { return false }
        guard BiometricAuth.isAvailable else { return false }
        return isLocked(sessionId)
    }

    // MARK: - App-level lock

    var appLockEnabled: Bool {
        get { defaults.object(forKey: SessionLockDefaultsKey.appLockEnabled) as? Bool ?? false }
        set {
            defaults.set(newValue, forKey: SessionLockDefaultsKey.appLockEnabled)
            objectWillChange.send()
        }
    }

    var appLockIdleSeconds: Int {
        get { defaults.object(forKey: SessionLockDefaultsKey.appLockIdleSeconds) as? Int ?? -1 }
        set {
            defaults.set(newValue, forKey: SessionLockDefaultsKey.appLockIdleSeconds)
            objectWillChange.send()
        }
    }

    /// In-memory timestamp of last successful app-level unlock.
    private var appUnlockedAt: Date?

    /// When the app last entered background, used to distinguish a real exit from the rapid inactive↔active
    /// churn iOS generates (notification/control center pull-down, call/system banners, background
    /// audio/PiP state changes).
    private var appBackgroundedAt: Date?

    /// Grace window for "Lock on exit" mode: only a background spell of at least this long counts as the
    /// user actually leaving and re-locks the app.
    static let lockOnExitGraceSeconds: TimeInterval = AppLockPolicy.lockOnExitGraceSeconds

    /// True when the privacy screen should cover content (task switcher).
    @Published var showPrivacyScreen: Bool = false

    /// True when app should show the lock screen.
    @Published private(set) var appIsLocked: Bool = {
        guard UserDefaults.standard.bool(forKey: SessionLockDefaultsKey.appLockEnabled) else { return false }
        return true
    }() {
        didSet {
            guard appIsLocked, !oldValue else { return }
            NotificationCenter.default.post(name: .dismissAllImmersivePresentations, object: nil)
        }
    }

    /// Call on app launch and foreground return to evaluate lock state.
    func evaluateAppLock() {
        showPrivacyScreen = false
        let backgroundedFor: TimeInterval? = appBackgroundedAt.map { Date().timeIntervalSince($0) }
        appBackgroundedAt = nil

        let evaluation = AppLockPolicy.evaluate(
            appLockEnabled: appLockEnabled,
            biometricsAvailable: BiometricAuth.isAvailable,
            unlockStamp: appUnlockedAt,
            idleSeconds: appLockIdleSeconds,
            now: Date(),
            backgroundDuration: backgroundedFor
        )
        if evaluation.clearUnlockStamp {
            appUnlockedAt = nil
        }
        appIsLocked = evaluation.isLocked
    }

    /// Record a successful app-level unlock.
    func noteAppUnlock() {
        appUnlockedAt = Date()
        appIsLocked = false
    }

    /// Apply the outcome of a lock-screen biometric attempt.
    func completeAppUnlockAttempt(success: Bool) {
        guard AppLockPolicy.unlocksApp(authenticationSucceeded: success) else { return }
        noteAppUnlock()
    }

    /// Note that the app entered background.
    func noteAppBackgrounded() {
        appBackgroundedAt = Date()
    }

    /// Clear app unlock stamp - forces Face ID on next evaluate.
    func clearAppUnlock() {
        appUnlockedAt = nil
    }

}

/// Thin LAContext wrapper.
enum BiometricAuth {
    /// Cached LAContext capability probe. `canEvaluatePolicy` is documented as cheap, but the FIRST call in
    /// a process.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _cached: (available: Bool, name: String)?

    private static func probe() -> (available: Bool, name: String) {
        let ctx = LAContext()
        var err: NSError?
        let available = ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err)
        let name: String
        switch ctx.biometryType {
        case .faceID:  name = "Face ID"
        case .touchID: name = "Touch ID"
        case .opticID: name = "Optic ID"
        default:
            name = AppLocalized("Biometrics")
        }
        return (available, name)
    }

    /// Resolve the cached capability, computing it inline if `prewarm()` hasn't completed yet.
    private static func cached() -> (available: Bool, name: String) {
        lock.lock()
        if let c = _cached { lock.unlock(); return c }
        lock.unlock()
        let v = probe()
        lock.lock(); _cached = v; lock.unlock()
        return v
    }

    /// Run the capability probe off the main thread, once, at launch so the first main-thread accessor
    /// (typically a `sessionContextMenu` builder during scroll) reads a precomputed value instead of
    /// blocking.
    static func prewarm() {
        lock.lock()
        let alreadyDone = _cached != nil
        lock.unlock()
        guard !alreadyDone else { return }
        DispatchQueue.global(qos: .utility).async {
            let v = probe()
            lock.lock(); if _cached == nil { _cached = v }; lock.unlock()
        }
    }

    /// True when the device has a biometric sensor enrolled OR a passcode configured (the implementation
    /// fall back to passcode automatically).
    static var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cached?.available ?? false
    }

    /// Localized name of the available biometric mechanism - "Face ID", "Touch ID", "Optic ID" - for
    /// display in prompts and Settings.
    static var biometryDisplayName: String { cached().name }

    /// SF Symbol name matching the device's biometric sensor.
    private static let iconNameCached: String = {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "lock.shield"
        }
        switch ctx.biometryType {
        case .faceID:  return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default:       return "lock.shield"
        }
    }()
    static var biometryIconName: String { iconNameCached }

    /// Prompt the user.
    @MainActor
    static func authenticate(reason: String) async -> Bool {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            return false
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, evalErr in
                if !ok, let e = evalErr {
                    AppLogger(category: "AppLock").info("[AppLock] evaluatePolicy failed: \((e as NSError).code) \(e.localizedDescription)")
                }
                cont.resume(returning: ok)
            }
        }
    }
}
