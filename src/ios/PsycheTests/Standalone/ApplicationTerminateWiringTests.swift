#!/usr/bin/env swift
// [T-app-will-terminate-misplaced] `applicationWillTerminate` lived on
// SceneDelegate, which UIKit never calls for it: the method is a
// UIApplicationDelegate requirement. CrashReporter.onWillTerminate (launch
// marker removal) and BackgroundKeepAliveManager.prepareForTermination
// (CLBackgroundActivitySession + Live Activity teardown) were therefore dead
// code on a clean foreground exit.
//
// This test pins:
//   [1] the method exists exactly once, on the real UIApplicationDelegate
//       (AppDelegate, mounted from PsycheApp via UIApplicationDelegateAdaptor);
//   [2] SceneDelegate no longer declares it;
//   [3] the cleanup helper calls BOTH cleanup paths and the delegate calls it;
//   [4] the delegate runs on the main actor, so no MainActor.assumeIsolated is
//       needed (UIKit delivers termination on the main thread);
//   [5] the launch-marker / cold-start backstops are still documented and
//       present (iOS does not call willTerminate when a suspended app is
//       swiped away).
//
// Run: swift ApplicationTerminateWiringTests.swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}

let appDelegate = source("AppDelegate.swift")
let crashReporter = source("Diagnostics/CrashReporter.swift")
let keepAliveSplit = ["BackgroundKeepAliveManager.swift", "BackgroundKeepAliveManager+Setup.swift", "BackgroundKeepAliveManager+LocationAndEvaluate.swift", "BackgroundKeepAliveManager+Notifications.swift", "BackgroundKeepAliveManager+LocationSession.swift", "BackgroundKeepAliveManager+SilentAudio.swift", "BackgroundKeepAliveManager+LiveActivity.swift", "BackgroundInterruptionTracker.swift", "BackgroundInterruptionBanner.swift", "BackgroundTaskNotificationID.swift", "BackgroundKeepAliveManager+ContinuedProcessing.swift", "UserAttention.swift", "BackgroundKeepAliveManager+DebugProfile.swift", "Watchdogs.swift", "ContinuedCardStatus.swift"]
let keepAlive = keepAliveSplit.map { source("Agent/Background/" + $0) }.joined(separator: "\n")
let psycheApp = source("PsycheApp.swift")

guard !appDelegate.isEmpty else { print("❌ AppDelegate.swift not found"); exit(1) }

print("[1] One implementation, on the real UIApplicationDelegate")
let occurrences = appDelegate.components(separatedBy: "func applicationWillTerminate(").count - 1
check("applicationWillTerminate is declared exactly once", occurrences == 1)
check("AppDelegate is the UIApplicationDelegate",
      appDelegate.contains("final class AppDelegate: NSObject, UIApplicationDelegate"))
check("SwiftUI mounts AppDelegate through UIApplicationDelegateAdaptor",
      psycheApp.contains("@UIApplicationDelegateAdaptor(AppDelegate.self)"))

let appBody = between(appDelegate, "final class AppDelegate: NSObject, UIApplicationDelegate {",
                      "final class SceneDelegate: NSObject, UIWindowSceneDelegate") ?? ""
let sceneStart = appDelegate.range(of: "final class SceneDelegate: NSObject, UIWindowSceneDelegate")
let sceneBody = sceneStart.map { String(appDelegate[$0.lowerBound...]) } ?? ""
check("the method is inside AppDelegate", appBody.contains("func applicationWillTerminate("))
check("SceneDelegate no longer declares applicationWillTerminate",
      !sceneBody.isEmpty && !sceneBody.contains("func applicationWillTerminate("))

print("[2] Both cleanup paths run")
check("CrashReporter still exposes onWillTerminate", crashReporter.contains("func onWillTerminate() {"))
check("BackgroundKeepAliveManager still exposes prepareForTermination",
      keepAlive.contains("func prepareForTermination() {"))
let helper = between(appDelegate, "static func performTerminationCleanup() {", "\n    }") ?? ""
check("the shared helper calls CrashReporter.onWillTerminate", helper.contains("CrashReporter.shared.onWillTerminate()"))
check("the shared helper calls BackgroundKeepAliveManager.prepareForTermination",
      helper.contains("BackgroundKeepAliveManager.shared.prepareForTermination()"))
check("the delegate method delegates to the shared helper",
      appBody.contains("Self.performTerminationCleanup()"))
check("BackgroundKeepAliveManager.prepareForTermination is main-actor",
      keepAlive.contains("@MainActor\nfinal class BackgroundKeepAliveManager"))

print("[3] Main-actor correctness")
check("AppDelegate's cleanup is explicitly main-actor",
      appDelegate.contains("@MainActor\n    static func performTerminationCleanup()"))
check("no MainActor.assumeIsolated is needed in the termination path",
      !appBody.contains("MainActor.assumeIsolated"))

print("[4] Backstops for exits iOS does not report")
check("the launch marker is still removed",
      crashReporter.contains("func onWillTerminate() {\n        removeLaunchMarker()"))
check("the cold-start orphaned-location retraction is still documented as the backstop",
      keepAlive.contains("applicationWillTerminate` isn't guaranteed on force-kill")
      && keepAlive.contains("retractOrphanedLocationSession"))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
