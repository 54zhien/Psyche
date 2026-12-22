//
//  VoiceInterruptRestartTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

// MARK: - Reproduced from VoiceActivityDetector

/// `fixed == false` reproduces the shipped behaviour; `true` is the new logic.
final class VAD {
    let fixed: Bool
    init(fixed: Bool) { self.fixed = fixed }

    var isRunning = false
    var engineRunning = false
    var interruptedWhileRunning = false
    /// Whether the hardware will accept a start right now (a live call → false).
    var micAvailable = true
    /// Unbalanced AudioSessionCoordinator/keep-alive claims.
    var sessionClaims = 0

    /// The honest signal the fix introduces.
    var isCapturing: Bool { isRunning && engineRunning }

    @discardableResult
    func start() -> Bool {
        if fixed {
            if isRunning {
                if engineRunning { return false }
                tearDown()
            }
        } else {
            if isRunning { return false }
        }
        guard micAvailable else { return false }
        sessionClaims += 1
        isRunning = true; engineRunning = true
        interruptedWhileRunning = false
        return true
    }

    func tearDown() {
        isRunning = false; engineRunning = false
        interruptedWhileRunning = false
        if sessionClaims > 0 { sessionClaims -= 1 }
    }

    func interruptionBegan() {
        guard isRunning else { return }
        if fixed {
            interruptedWhileRunning = true
            if engineRunning { return }
            engineRunning = false
        } else {
            if engineRunning { return }
            interruptedWhileRunning = true
            engineRunning = false
        }
    }

    func interruptionEnded() {
        guard interruptedWhileRunning else { return }
        interruptedWhileRunning = false
        if fixed, isRunning, engineRunning { return }
        attemptResume()
    }

    private func attemptResume() {
        engineRunning = false
        if fixed { if sessionClaims > 0 { sessionClaims -= 1 } }
        sessionClaims += 1
        guard micAvailable else { tearDown(); return }
        isRunning = true; engineRunning = true
    }

    /// The system stops our engine without (or before) a notification.
    func systemStopsEngine() { engineRunning = false }
}

print("\n[1] The reported flow — FaceTime interrupts, `.ended` never arrives")

for fixed in [false, true] {
    let tag = fixed ? "AFTER " : "BEFORE"
    let v = VAD(fixed: fixed)
    v.start()
    v.systemStopsEngine()
    v.interruptionBegan()
    let restarted = v.start()
    if fixed {
        check("\(tag): the mic restarts after the call", restarted)
        check("\(tag): capture is actually live", v.isCapturing)
    } else {
        check("\(tag): restart is silently refused (bug reproduced)", restarted, false)
        check("\(tag): left wedged — 'running' with a dead engine",
              v.isRunning && !v.engineRunning)
    }
}

print("\n[2] The spurious-interruption path — no backgrounding needed")

for fixed in [false, true] {
    let tag = fixed ? "AFTER " : "BEFORE"
    let v = VAD(fixed: fixed)
    v.start()
    v.interruptionBegan()
    v.systemStopsEngine()
    check(fixed ? "AFTER : `.began` arms the resume even with the engine alive"
                : "BEFORE: `.began` did NOT arm the resume (bug reproduced)",
          v.interruptedWhileRunning, fixed)
    v.interruptionEnded()
    let restarted = v.start()
    if fixed {
        check("\(tag): recovers", restarted || v.isCapturing)
    } else {
        check("\(tag): still wedged (bug reproduced)", restarted, false)
    }
}

print("\n[3] Interrupt → resume must not leak session claims")

let leak = VAD(fixed: false)
leak.start()
for _ in 0..<3 {
    leak.systemStopsEngine(); leak.interruptionBegan(); leak.interruptionEnded()
}
check("BEFORE: claims leaked (count > 1)", leak.sessionClaims > 1)

let noLeak = VAD(fixed: true)
noLeak.start()
for _ in 0..<3 {
    noLeak.systemStopsEngine(); noLeak.interruptionBegan(); noLeak.interruptionEnded()
}
check("AFTER: exactly one claim held while capturing", noLeak.sessionClaims == 1)
noLeak.tearDown()
check("AFTER: all claims released on stop", noLeak.sessionClaims == 0)

print("\n[4] The mic button must not treat a dead capture as 'pause'")

func tapTakesPauseBranch(useIsCapturing: Bool, v: VAD) -> Bool {
    useIsCapturing ? v.isCapturing : v.isRunning
}
let wedged = VAD(fixed: true)
wedged.start()
wedged.systemStopsEngine()
wedged.interruptionBegan()
check("BEFORE: tap is misread as 'pause' on a dead capture",
      tapTakesPauseBranch(useIsCapturing: false, v: wedged))
check("AFTER: tap correctly starts instead",
      tapTakesPauseBranch(useIsCapturing: true, v: wedged), false)

let live = VAD(fixed: true)
live.start()
check("a genuinely live capture still pauses on tap",
      tapTakesPauseBranch(useIsCapturing: true, v: live))

print("\n[5] Anti-drift — re-read the shipping sources")

let root = FileManager.default.currentDirectoryPath
func source(_ rel: String) -> String {
    var dir = URL(fileURLWithPath: root)
    for _ in 0..<7 {
        let p = dir.appendingPathComponent("src/ios/" + rel).path
        if let s = try? String(contentsOfFile: p, encoding: .utf8) { return s }
        dir = dir.deletingLastPathComponent()
    }
    for prefix in ["", "../", "../../", "../../../"] {
        if let s = try? String(contentsOfFile: root + "/" + prefix + rel, encoding: .utf8) { return s }
    }
    print("  ⚠️  could not locate \(rel) — skipping its drift checks")
    return ""
}

let vadSrc = source("Providers/Voice/VoiceActivityDetector.swift")
if !vadSrc.isEmpty {
    check("start() no longer bails on a bare isRunning",
          vadSrc.contains("func start() throws {\n        guard !isRunning else { return }"), false)
    check("start() reconciles against the engine",
          vadSrc.contains("guard !audioEngine.isRunning else { return }"))
    check("isCapturing exists for callers to branch on",
          vadSrc.contains("var isCapturing: Bool { isRunning && audioEngine.isRunning }"))
    check("`.began` arms the resume before the spurious check",
          vadSrc.range(of: "interruptedWhileRunning = true").map { a in
              vadSrc.range(of: "if audioEngine.isRunning {").map { b in a.lowerBound < b.lowerBound } ?? false
          } ?? false)
    check("resume releases session claims before re-taking them",
          vadSrc.contains("releaseSessionClaims()") && vadSrc.contains("private func releaseSessionClaims()"))
}

let speechSrc = source("Agent/Speech/SpeechRecognitionManager.swift")
if !speechSrc.isEmpty {
    check("speech manager observes interruptions at all",
          speechSrc.contains("AVAudioSession.interruptionNotification"))
    check("speech manager reconciles a stale recording state",
          speechSrc.contains("guard !audioEngine.isRunning else { return }"))
}

let panelSrc = source("Views/Chat/Voice/VoiceInputPanel.swift")
if !panelSrc.isEmpty {
    check("mic button branches on isCapturing", panelSrc.contains("if vad.isCapturing {"))
    check("foreground return reconciles a capture that died while away",
          panelSrc.contains("guard vad.isRunning, !vad.isCapturing else { return }"))
}

print(failures == 0 ? "\n✅ ALL PASS" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
