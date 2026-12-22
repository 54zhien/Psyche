#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label) — expected true, got false")
    if !cond { failures += 1 }
}
func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

/// Model of evaluateSilentAudio's decision chain (bg, bgSpeak on, not suspended).
struct KA {
    var isActive = false, playing = false, graceArmed = false
    let fixed: Bool
    mutating func evaluate() {
        let shouldPlay = isActive
        if fixed, shouldPlay { graceArmed = false }
        if shouldPlay && !playing { playing = true; graceArmed = false }
        else if shouldPlay && playing { /* cancelPendingSilentAudioStop only */ }
        else if !shouldPlay && playing { graceArmed = true }
        else if shouldPlay { graceArmed = false }
    }
    mutating func graceExpires() { if graceArmed { playing = false; graceArmed = false } }
}
func handoff(fixed: Bool) -> Bool {
    var k = KA(fixed: fixed)
    k.isActive = true; k.evaluate()
    k.isActive = false; k.evaluate()
    k.isActive = true; k.evaluate()
    k.graceExpires()
    return k.playing
}

print("══ [1] sub agent → parent handoff in background ══")
check("OLD: keep-alive stopped 60 s after the handoff with the parent running (the field bug)", !handoff(fixed: false))
check("NEW: keep-alive still running after the grace would have expired", handoff(fixed: true))
do {
    var k = KA(fixed: true); k.isActive = true; k.evaluate(); k.isActive = false; k.evaluate(); k.graceExpires()
    check("NEW: a real idle still stops after the grace", !k.playing)
}

print("\n══ [2] source ══")
let srcSplit = ["BackgroundKeepAliveManager.swift", "BackgroundKeepAliveManager+Setup.swift", "BackgroundKeepAliveManager+LocationAndEvaluate.swift", "BackgroundKeepAliveManager+Notifications.swift", "BackgroundKeepAliveManager+LocationSession.swift", "BackgroundKeepAliveManager+SilentAudio.swift", "BackgroundKeepAliveManager+LiveActivity.swift", "BackgroundInterruptionTracker.swift", "BackgroundInterruptionBanner.swift", "BackgroundTaskNotificationID.swift", "BackgroundKeepAliveManager+ContinuedProcessing.swift", "UserAttention.swift", "BackgroundKeepAliveManager+DebugProfile.swift", "Watchdogs.swift", "ContinuedCardStatus.swift"]
let src = srcSplit.map { source("Agent/Background/" + $0) }.joined(separator: "\n")
check("grace cancelled whenever shouldPlay, ahead of both play branches",
      src.contains("        if shouldPlay {\n") && src.contains("cancelIdleGrace(reason: \"work resumed (shouldPlay)\")"))
if let a = src.range(of: "cancelIdleGrace(reason: \"work resumed (shouldPlay)\")"),
   let b = src.range(of: "if shouldPlay && !silentAudioActive {") {
    check("…and it runs BEFORE the branch chain", a.lowerBound < b.lowerBound)
}
check("the unreachable trailing `else if shouldPlay` is gone",
      !src.contains("} else if shouldPlay {\n            // Work is back (or never left)"))

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
