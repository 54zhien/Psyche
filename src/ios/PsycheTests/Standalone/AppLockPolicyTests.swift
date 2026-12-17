#!/usr/bin/env swift
// [T-applock-cover-bypass] The app lock must not be bypassed by a presented
// fullScreenCover, and dismissing Face ID must leave the app locked.
//
// Before: AppLockOverlay is a ZStack sibling of ContentView, so a cover
// presented by Settings / WebApp / the terminal animates ABOVE it and keeps
// its controls live. Nothing dismissed those covers when the lock engaged.
// Turning "Lock App" off wrote the preference straight through with no
// biometric check.
//
// Fix: the store posts .dismissAllImmersivePresentations the moment the lock
// engages; every cover host already listens (Settings/terminal in ContentView,
// WebApp at the root, chat covers via DismissImmersiveCoversListener). The
// decision logic is a pure function (AppLockPolicy), and the lock screen's only
// unlock path is `completeAppUnlockAttempt(success: true)`.
//
// Run: swift AppLockPolicyTests.swift
import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func read(_ rel: String) -> String {
    (try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

// MARK: - 1. decision logic (ported from AppLockPolicy.evaluate)
enum AppLockPolicyPort {
    static func unlocks(succeeded: Bool) -> Bool { succeeded }
}

print("▶️  1. lock decision")
let grace: TimeInterval = 15
func evaluate(enabled: Bool, biometrics: Bool, stamp: Date?, idle: Int,
              now: Date, background: TimeInterval?) -> (locked: Bool, clear: Bool) {
    guard enabled, biometrics else { return (false, false) }
    guard let stamp else { return (true, false) }
    if idle < 0 {
        if let bg = background, bg >= grace { return (true, true) }
        return (false, false)
    }
    if idle == 0 { return (false, false) }
    return (now.timeIntervalSince(stamp) >= TimeInterval(idle), false)
}

let now = Date()
let fresh = now.addingTimeInterval(-5)
let old = now.addingTimeInterval(-3600)

check("disabled never locks", !evaluate(enabled: false, biometrics: true, stamp: nil, idle: 30, now: now, background: nil).locked)
check("no biometrics never locks", !evaluate(enabled: true, biometrics: false, stamp: nil, idle: 30, now: now, background: nil).locked)
check("cold launch locks", evaluate(enabled: true, biometrics: true, stamp: nil, idle: 30, now: now, background: nil).locked)
check("idle-expired locks",
      evaluate(enabled: true, biometrics: true, stamp: old, idle: 30, now: now, background: nil).locked)
check("within idle stays unlocked",
      !evaluate(enabled: true, biometrics: true, stamp: fresh, idle: 30, now: now, background: nil).locked)
check("never auto-lock keeps the stamp",
      !evaluate(enabled: true, biometrics: true, stamp: old, idle: 0, now: now, background: nil).locked)
check("lock-on-exit after a real background locks and consumes the stamp",
      evaluate(enabled: true, biometrics: true, stamp: fresh, idle: -1, now: now, background: 60).locked
      && evaluate(enabled: true, biometrics: true, stamp: fresh, idle: -1, now: now, background: 60).clear)
check("lock-on-exit blip under grace keeps the unlock",
      !evaluate(enabled: true, biometrics: true, stamp: fresh, idle: -1, now: now, background: 2).locked)
check("a cancelled biometric never unlocks",
      AppLockPolicyPort.unlocks(succeeded: false) == false)
check("a successful biometric unlocks", AppLockPolicyPort.unlocks(succeeded: true))

// [T-applock-toggle-intent] Toggle decisions (ported from AppLockPolicy).
func requiresAuthentication(desired: Bool, current: Bool) -> Bool {
    desired != current
}
func valueAfterAuthentication(desired: Bool, current: Bool, authenticated: Bool) -> Bool? {
    guard desired != current else { return nil }
    return authenticated ? desired : nil
}
check("a no-op toggle never prompts",
      !requiresAuthentication(desired: true, current: true)
      && !requiresAuthentication(desired: false, current: false))
check("turning the lock off requires authentication",
      requiresAuthentication(desired: false, current: true))
check("turning the lock on requires authentication",
      requiresAuthentication(desired: true, current: false))
check("a cancelled prompt never writes when disabling",
      valueAfterAuthentication(desired: false, current: true, authenticated: false) == nil)
check("a cancelled prompt never writes when enabling",
      valueAfterAuthentication(desired: true, current: false, authenticated: false) == nil)
check("a successful prompt disables the lock",
      valueAfterAuthentication(desired: false, current: true, authenticated: true) == false)
check("a successful prompt enables the lock",
      valueAfterAuthentication(desired: true, current: false, authenticated: true) == true)
check("a no-op toggle writes nothing even after authentication",
      valueAfterAuthentication(desired: true, current: true, authenticated: true) == nil)

// MARK: - 2. wiring in the shipping source
print("\n▶️  2. store + UI wiring")
let store = read("src/ios/Agent/Session/SessionLockStore.swift")
check("lock posts the dismiss-all notification when it engages",
      store.contains("NotificationCenter.default.post(name: .dismissAllImmersivePresentations")
      && store.contains("guard appIsLocked, !oldValue else { return }"))
check("evaluate uses the pure policy", store.contains("AppLockPolicy.evaluate("))
check("failed unlock attempts are ignored",
      store.contains("guard AppLockPolicy.unlocksApp(authenticationSucceeded: success) else { return }"))

let overlay = read("src/ios/Views/Settings/AppLockOverlay.swift")
check("lock screen unlocks only on success",
      overlay.contains("store.completeAppUnlockAttempt(success: true)"))
check("lock screen never unlocks unconditionally", !overlay.contains("store.noteAppUnlock()"))

let content = read("src/ios/Views/ContentView/ContentView.swift")
check("ContentView dismisses its terminal cover on lock",
      content.contains("if showTerminal { showTerminal = false }"))
check("ContentView dismisses the settings/tool sheet on lock",
      content.contains("if activeToolSheet != nil { activeToolSheet = nil }"))

let app = read("src/ios/PsycheApp.swift")
check("root config sheet is gated on the lock",
      app.contains("sessionLockStore.appIsLocked ? nil : configConfirmGate.pending"))
check("root restore sheet is still gated",
      app.contains("sessionLockStore.appIsLocked ? nil : openRouter.pendingPackage"))
check("root WebApp cover listens for dismiss",
      app.contains("if pendingWebAppPresentation != nil"))

let chat = read("src/ios/Views/Chat/AIChatView/AIChatView+LinkAndDrop.swift")
check("chat clears its browser / HTML preview covers",
      chat.contains("if fullBrowserURL != nil { fullBrowserURL = nil }")
      && chat.contains("if previewHTMLFile != nil { previewHTMLFile = nil }")
      && chat.contains("if safariURL != nil { safariURL = nil }"))
check("chat clears its document / share / picker presentations",
      chat.contains("if previewDocumentFile != nil { previewDocumentFile = nil }")
      && chat.contains("if shareFile != nil { shareFile = nil }")
      && chat.contains("if showPhotoPicker { showPhotoPicker = false }"))

for (label, path) in [
    ("image preview cover", "src/ios/Views/Chat/PsycheMediaViews.swift"),
    ("video player cover", "src/ios/Views/Chat/Media/VideoPlayer.swift"),
    ("tool-sheet terminal cover", "src/ios/Views/Chat/ToolLiveSheet+TopNavAndLive.swift"),
] {
    check("\(label) listens for the lock's dismiss-all",
          read(path).contains("DismissImmersiveCoversListener"))
}

let settings = read("src/ios/Views/Settings/FaceIDProtectionSettingsView.swift")
check("disabling app lock requires biometrics",
      settings.contains("Turn off \\(BiometricAuth.biometryDisplayName) app lock"))
check("the toggle is driven by a user-intent binding",
      settings.contains("set: { handleAppLockToggle($0) }")
      && !settings.contains("onChange(of: appLockEnabled)"))
check("no timing-dependent suppression flag remains",
      !settings.contains("adjustingAppLockToggle")
      && !settings.contains("setAppLockToggle")
      && !settings.contains("DispatchQueue.main.async { adjustingAppLockToggle"))
check("writes only happen on a successful authentication",
      settings.contains("guard let value = AppLockPolicy.appLockValueAfterAuthentication("))
check("both directions authenticate",
      settings.contains("Enable \\(BiometricAuth.biometryDisplayName) app lock")
      && settings.contains("Turn off \\(BiometricAuth.biometryDisplayName) app lock"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
