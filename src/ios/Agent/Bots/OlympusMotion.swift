//
//  OlympusMotion.swift
//  Psyche - shared motion runtime, clips and state machine for the avatars.
//
//  This is a Swift port of the reverse-engineered Grok Bot motion runtime:
//  28 clips sampled from cubic-bezier keyframes, 53 states with shuffled
//  clip pools / hold timers / ordered sequences, a 0.35s bridge when the
//  state changes, semi-implicit springs at a fixed 120Hz substep, and the
//  thirteen procedural "morph" decorations (dots, orbit, radar, progress,
//  gather, wave, send, receive, dock, ball, pencil, bang, standby).
//
//  Everything is pure math on a double `time`; callers own the clock.
//  Foundation only.
//

import Foundation

// MARK: - Easing and clip sampling

enum OlympusMotion {
    static let clipNames: [String] = OlympusClips.clips.map(\.name)

    /// Cubic-bezier easing with x1/x2 clamped to 0...1. The y control points
    /// may exceed 0...1 on purpose (the reference recipes use overshoot).
    static func ease(_ e: OlympusEase, _ x: Double) -> Double {
        let x = OlympusGeometry.clamp(x, 0, 1)
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let x1 = OlympusGeometry.clamp(e.x1, 0, 1)
        let x2 = OlympusGeometry.clamp(e.x2, 0, 1)
        // Solve x(t) = x for t with Newton + bisection fallback.
        var t = x
        for _ in 0..<6 {
            let mt = 1 - t
            let fx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t - x
            if abs(fx) < 1e-7 { break }
            let df = 3 * mt * mt * x1 + 6 * mt * t * (x2 - x1) + 3 * t * t * (1 - x2)
            if abs(df) < 1e-6 { break }
            t = OlympusGeometry.clamp(t - fx / df, 0, 1)
        }
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<24 {
            let mt = 1 - t
            let fx = 3 * mt * mt * t * x1 + 3 * mt * t * t * x2 + t * t * t
            if fx < x { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        let mt = 1 - t
        return 3 * mt * mt * t * e.y1 + 3 * mt * t * t * e.y2 + t * t * t
    }

    /// Sample a keyed 1D/2D/3D track. Empty tracks return `fallback`.
    static func sampleTrack(_ keys: [OlympusKey], at time: Double, fallback: [Double]) -> [Double] {
        guard let first = keys.first, let last = keys.last else { return fallback }
        if time <= first.t { return first.v }
        if time >= last.t { return last.v }
        for i in 0..<(keys.count - 1) {
            let a = keys[i]
            let b = keys[i + 1]
            if time >= a.t && time <= b.t {
                let span = max(1e-9, b.t - a.t)
                let u = (time - a.t) / span
                let e = ease(a.ease, u)
                let n = min(a.v.count, b.v.count)
                var out = [Double](repeating: 0, count: n)
                for j in 0..<n {
                    out[j] = a.v[j] + (b.v[j] - a.v[j]) * e
                }
                return out
            }
        }
        return last.v
    }

    /// Raw clip pose at `clipTime` (seconds from the clip start).
    static func clipPose(_ clip: OlympusClip, at clipTime: Double, fallbackExpression: OlympusExpression = .neutral) -> OlympusPose {
        let pos = sampleTrack(clip.position, at: clipTime, fallback: [0, 0])
        let rot = sampleTrack(clip.rotation, at: clipTime, fallback: [0, 0, 0])
        let sq = sampleTrack(clip.squash, at: clipTime, fallback: [1, 1])
        let zm = sampleTrack(clip.zoom, at: clipTime, fallback: [1])
        let ld = sampleTrack(clip.lids, at: clipTime, fallback: [0])

        var expr = fallbackExpression
        for ev in clip.expression {
            if ev.t <= clipTime + 1e-9 {
                expr = OlympusExpression.canonical(ev.name)
            }
        }

        return OlympusPose(
            position: OlympusVec2(x: pos.count > 0 ? pos[0] : 0, y: pos.count > 1 ? pos[1] : 0),
            rotation: OlympusVec3(x: rot.count > 0 ? rot[0] : 0, y: rot.count > 1 ? rot[1] : 0, z: rot.count > 2 ? rot[2] : 0),
            squash: OlympusVec2(x: sq.count > 0 ? sq[0] : 1, y: sq.count > 1 ? sq[1] : 1),
            zoom: zm.first ?? 1,
            lids: ld.first ?? 0,
            squashAnchor: clip.squashAnchor,
            expression: expr,
            body: nil
        )
    }
}

// MARK: - Pose

struct OlympusPose: Equatable, Sendable {
    var position: OlympusVec2
    var rotation: OlympusVec3
    var squash: OlympusVec2
    var zoom: Double
    var lids: Double
    /// Grok's squash pivot: 0 = body centre, -1 = body bottom.
    var squashAnchor: Double
    var expression: OlympusExpression
    var body: String?

    static let rest = OlympusPose(
        position: .zero,
        rotation: .zero,
        squash: OlympusVec2(x: 1, y: 1),
        zoom: 0.6,
        lids: 0,
        squashAnchor: 0,
        expression: .neutral,
        body: "sphere"
    )

    static func blend(_ a: OlympusPose, _ b: OlympusPose, _ t: Double) -> OlympusPose {
        let t = OlympusGeometry.clamp(t, 0, 1)
        return OlympusPose(
            position: OlympusVec2(
                x: a.position.x + (b.position.x - a.position.x) * t,
                y: a.position.y + (b.position.y - a.position.y) * t
            ),
            rotation: OlympusVec3(
                x: a.rotation.x + (b.rotation.x - a.rotation.x) * t,
                y: a.rotation.y + (b.rotation.y - a.rotation.y) * t,
                z: a.rotation.z + (b.rotation.z - a.rotation.z) * t
            ),
            squash: OlympusVec2(
                x: a.squash.x + (b.squash.x - a.squash.x) * t,
                y: a.squash.y + (b.squash.y - a.squash.y) * t
            ),
            zoom: a.zoom + (b.zoom - a.zoom) * t,
            lids: a.lids + (b.lids - a.lids) * t,
            squashAnchor: b.squashAnchor,
            expression: t >= 0.5 ? b.expression : a.expression,
            body: b.body ?? a.body
        )
    }
}

// MARK: - Morph kinds

enum OlympusMorph: String, CaseIterable, Sendable {
    case dots, orbit, radar, progress, gather, wave, send, receive, dock, ball, pencil, bang, standby

    /// The generated state table stores recipe names ("thinking", "spawning",
    /// "dictating", ...) while the player switches on the decoration kind.
    init?(recipeName: String?) {
        guard let raw = recipeName else { return nil }
        switch raw {
        case "dots", "thinking": self = .dots
        case "orbit", "waiting": self = .orbit
        case "radar", "searching": self = .radar
        case "progress", "loading": self = .progress
        case "gather", "spawning": self = .gather
        case "wave", "dictating": self = .wave
        case "send", "sending": self = .send
        case "receive", "receiving": self = .receive
        case "dock", "uploading": self = .dock
        case "ball", "bouncing": self = .ball
        case "pencil", "writing": self = .pencil
        case "bang", "alerting": self = .bang
        case "standby", "powering-down": self = .standby
        default: return nil
        }
    }
}

enum OlympusRigMode: Equatable, Sendable {
    case full
    case badge
    case circle
    case decor
    case gone
    case compactCircle
}

// MARK: - Springs

struct OlympusSpring {
    var x: Double
    var v: Double
    var target: Double
    let omega: Double
    let zeta: Double

    init(_ x: Double = 0, target: Double = 0, omega: Double, zeta: Double = 0.70) {
        self.x = x
        self.v = 0
        self.target = target
        self.omega = omega
        self.zeta = zeta
    }

    mutating func step(_ dt: Double) {
        v += (-2 * zeta * omega * v - omega * omega * (x - target)) * dt
        x += v * dt
    }
}

// MARK: - Runtime

final class OlympusRuntime {
    // Public read state
    private(set) var stateName: String = "idle"
    private(set) var stateStartedAt: Double = 0
    private(set) var isCompact: Bool = false
    private(set) var gaze: OlympusVec2 = .zero
    private(set) var explicitMorph: OlympusMorph?
    private(set) var stateFace: OlympusExpression?
    private(set) var stateMorph: OlympusMorph?
    private(set) var stateNext: String?
    private(set) var stateHoldSeconds: Double?
    private(set) var pose: OlympusPose = .rest
    private(set) var bodyShape: String = "sphere"
    private(set) var lastAdvanceTime: Double?

    // Springs: amount 14, swap 11, spin 14, body swap 10 (reference values)
    private var amountSpring = OlympusSpring(0, target: 0, omega: 14)
    private var swapSpring = OlympusSpring(0, target: 0, omega: 11)
    private var spinSpring = OlympusSpring(0, target: 0, omega: 14)
    private var bodySpring = OlympusSpring(0, target: 0, omega: 10)
    private var squishSpring = OlympusSpring(0, target: 0, omega: 16, zeta: 0.55)

    // Clip scheduling
    private var clipPool: [String] = ["Idle_B"]
    private var sequenceClips: [String] = []
    private var sequenceCursor: Int = 0
    private var isSequence: Bool = false
    private var currentClipName: String = "Idle_B"
    /// Grok runtime semantics: `zoom` starts at `runtime.zoomDefault` (0.6)
    /// and only changes when the active clip carries zoom keys; a clip with
    /// an empty zoom track holds the previous value instead of snapping to 1.
    private var clipZoom: Double = 0.6
    private var clipStartedAt: Double = 0
    private var holdDeadline: Double?
    private var shuffleBag: [String] = []
    private var shuffleCycle: Int = 0

    // State-transition bridge (0.35s exponential blend from the previous pose)
    private var bridgeFromPose: OlympusPose?
    private var bridgeStartAt: Double = 0
    private let bridgeTau: Double = 0.10

    // Transient overrides
    private var expressionOverride: OlympusExpression?
    private var expressionOverrideUntil: Double = 0

    // Ambient auto-blink. The reference recipes only carry lids inside a few
    // clips; a player-side blink (0.26s, ease .42 0 .58 1) keeps every state
    // alive. Timing is deterministic from the runtime clock so tests and
    // previews stay reproducible.
    static let blinkDuration: Double = 0.26
    private static let blinkCloseDuration: Double = 0.117
    private var autoBlinkStartedAt: Double?
    private var nextAutoBlinkAt: Double = 0
    private var blinkCycle: Int = 0
    /// The official Grok Bot player compiles blink events into clip lid
    /// tracks; it has no player-side ambient blink. Runtimes driven by the
    /// Grok avatar renderer disable this so only authored blinks play.
    let ambientBlinkEnabled: Bool

    init(state: String = "idle", at time: Double = 0, ambientBlinkEnabled: Bool = true) {
        self.ambientBlinkEnabled = ambientBlinkEnabled
        configureState(state, at: time, capturingBridge: false)
        nextAutoBlinkAt = time + 1.7
        pose = currentSampledPose(at: time)
        bridgeFromPose = nil
        // The first advance() measures elapsed time from creation so springs
        // start moving immediately instead of losing that first interval.
        lastAdvanceTime = time
    }

    // MARK: State control

    func setState(_ name: String, at time: Double) {
        guard name != stateName || stateNext != nil else { return }
        advance(to: time)
        bridgeFromPose = pose
        bridgeStartAt = time
        configureState(name, at: time, capturingBridge: true)
        autoBlinkStartedAt = nil
        nextAutoBlinkAt = time + 1.4
        pose = blendedPose(at: time)
    }

    func setCompact(_ compact: Bool) {
        isCompact = compact
        swapSpring.target = compact ? 1 : 0
        bodySpring.target = compact ? 1 : 0
    }

    func setMorph(_ morph: OlympusMorph?) {
        explicitMorph = morph
        amountSpring.target = currentMorph != nil ? 1 : 0
    }

    func setFaceOverride(_ expression: OlympusExpression?, until time: Double) {
        expressionOverride = expression
        expressionOverrideUntil = time
    }

    func look(_ gaze: OlympusVec2) {
        self.gaze = OlympusVec2(x: OlympusGeometry.clamp(gaze.x, -1, 1), y: OlympusGeometry.clamp(gaze.y, -1, 1))
    }

    /// A full 360° spin around the vertical axis, eased by the spin spring.
    func spin(at time: Double) {
        advance(to: time)
        spinSpring.x = 0
        spinSpring.v = 0
        spinSpring.target = 360
    }

    /// Tap / poke reaction: squish pulse + brief surprised eyes.
    func poke(at time: Double) {
        advance(to: time)
        squishSpring.x = 1
        squishSpring.v = 0
        squishSpring.target = 0
        expressionOverride = .surprised
        expressionOverrideUntil = time + 0.85
    }

    /// Play a clip as a one-off reaction (used by the debug/storyboard view).
    func playClip(_ name: String, at time: Double) {
        guard OlympusClips.all[name] != nil else { return }
        advance(to: time)
        bridgeFromPose = pose
        bridgeStartAt = time
        stateName = name
        stateStartedAt = time
        stateFace = nil
        stateMorph = nil
        stateNext = nil
        stateHoldSeconds = nil
        explicitMorph = nil
        holdDeadline = nil
        isSequence = false
        sequenceClips = []
        sequenceCursor = 0
        clipPool = [name]
        shuffleBag = []
        currentClipName = name
        clipStartedAt = time
        amountSpring.target = 0
    }

    /// Advance the simulation to an absolute time (seconds). Uses fixed
    /// 1/120s substeps so spring behaviour is independent of frame pacing.
    func advance(to time: Double) {
        guard time.isFinite else { return }
        if let last = lastAdvanceTime {
            var remaining = time - last
            if remaining < 0 { remaining = 0 }
            if remaining > 0.25 { remaining = 0.25 }
            if remaining > 0 {
                let steps = max(1, Int(ceil(remaining * 120)))
                let h = remaining / Double(steps)
                for _ in 0..<steps {
                    stepSprings(h)
                }
            }
        }
        lastAdvanceTime = time
        guard time >= stateStartedAt else { return }
        updateScheduler(at: time)
        // Spin spring resets after a completed revolution.
        if spinSpring.target != 0, abs(spinSpring.x - spinSpring.target) < 0.6, abs(spinSpring.v) < 2 {
            spinSpring.x = 0
            spinSpring.v = 0
            spinSpring.target = 0
        }
        pose = blendedPose(at: time)
    }

    var currentMorph: OlympusMorph? {
        explicitMorph ?? stateMorph
    }

    /// Eye-local gaze offset for the face renderer (clamped to ±1).
    var eyeGaze: OlympusVec2 { gaze }

    /// Current ambient blink closure, 0 (open) ... 1 (closed).
    var autoBlinkLids: Double {
        guard ambientBlinkEnabled,
              let started = autoBlinkStartedAt,
              let now = lastAdvanceTime else { return 0 }
        let t = now - started
        guard t >= 0, t < Self.blinkDuration else { return 0 }
        if t < Self.blinkCloseDuration {
            return OlympusMotion.ease(.nr, t / Self.blinkCloseDuration)
        }
        let open = (t - Self.blinkCloseDuration) / (Self.blinkDuration - Self.blinkCloseDuration)
        return 1 - OlympusMotion.ease(.nr, open)
    }

    var morphAmount: Double {
        OlympusGeometry.clamp(amountSpring.x, 0, 1)
    }

    var swapAmount: Double {
        OlympusGeometry.clamp(swapSpring.x, 0, 1)
    }

    /// 0...1 progress of the official body silhouette swap (clover/cloud).
    var bodySwapWeight: Double {
        OlympusGeometry.clamp(bodySpring.x, 0, 1)
    }

    var spinDegrees: Double {
        spinSpring.x
    }

    var rigMode: OlympusRigMode {
        if morphAmount > 0.5 { return .decor }
        if isCompact && swapAmount > 0.6 { return .compactCircle }
        if swapAmount > 0.6 { return .badge }
        return .full
    }

    var currentExpression: OlympusExpression {
        if let override = expressionOverride, let last = lastAdvanceTime, overrideUntilActive(at: last) {
            return override
        }
        if let stateFace { return stateFace }
        return pose.expression
    }

    var activeClipName: String { currentClipName }

    /// Seconds since the active clip started, as of the last `advance(to:)`.
    /// The Grok avatar renderer uses this to fire the blink events authored
    /// in the official motion recipes (Idle_A/B/D, Rotation_C, Working_A).
    func activeClipTime(at time: Double) -> Double {
        max(0, time - clipStartedAt)
    }

    // MARK: Scheduling

    private func configureState(_ name: String, at time: Double, capturingBridge: Bool) {
        let def = OlympusStates.state(name) ?? OlympusStates.state("idle")!
        stateName = def.name
        stateStartedAt = time
        stateFace = def.face.map { OlympusExpression.canonical($0) }
        stateMorph = OlympusMorph(recipeName: def.morph)
        stateNext = def.next
        stateHoldSeconds = def.holdSeconds
        explicitMorph = nil
        expressionOverride = nil
        expressionOverrideUntil = 0
        sequenceClips = def.clips
        sequenceCursor = 0
        isSequence = def.holdSeconds == nil && def.next != nil
        holdDeadline = def.holdSeconds.map { time + $0 }
        shuffleBag = []
        clipPool = isSequence ? def.clips : (isCompact && def.compactClips != nil ? def.compactClips! : def.clips)
        currentClipName = nextClipName(initial: true)
        clipStartedAt = time
        amountSpring.target = stateMorph != nil ? 1 : 0
    }

    private func nextClipName(initial: Bool) -> String {
        if isSequence {
            let idx = min(sequenceCursor, max(0, sequenceClips.count - 1))
            return sequenceClips.isEmpty ? "Idle_B" : sequenceClips[idx]
        }
        guard !clipPool.isEmpty else { return "Idle_B" }
        if clipPool.count == 1 { return clipPool[0] }
        if shuffleBag.isEmpty {
            // Deterministic pool rotation: varies clip order without relying
            // on global randomness, so identical runtimes stay identical.
            shuffleCycle += 1
            let shift = (shuffleCycle * 2 + stateName.count) % clipPool.count
            shuffleBag = Array(clipPool[shift...] + clipPool[..<shift])
            if !initial, shuffleBag.count > 1, shuffleBag.last == currentClipName {
                shuffleBag.swapAt(0, shuffleBag.count - 1)
            }
        }
        return shuffleBag.removeLast()
    }

    private func updateAutoBlink(at time: Double) {
        guard ambientBlinkEnabled else { return }
        if let started = autoBlinkStartedAt {
            if time - started >= Self.blinkDuration {
                autoBlinkStartedAt = nil
                blinkCycle += 1
                nextAutoBlinkAt = time + 2.7 + Double((blinkCycle * 7) % 13) * 0.12
            }
        } else if time >= nextAutoBlinkAt {
            autoBlinkStartedAt = time
        }
    }

    private func updateScheduler(at time: Double) {
        updateAutoBlink(at: time)
        // Hold-timer states (blocked -> drowsy after 120s, waking -> idle after 1.6s)
        if let deadline = holdDeadline {
            if time >= deadline, let next = stateNext {
                carryBridge(at: deadline)
                configureState(next, at: deadline, capturingBridge: true)
            }
            return
        }

        guard let clip = OlympusClips.all[currentClipName] else { return }
        var elapsed = time - clipStartedAt
        guard elapsed >= clip.duration else { return }

        if isSequence {
            // One-shot state: clips play back to back on their natural
            // boundaries, then the state hands over to its `next` state.
            var cursor = sequenceCursor
            var started = clipStartedAt
            var duration = clip.duration
            while time - started >= duration {
                started += duration
                cursor += 1
                if cursor < sequenceClips.count {
                    currentClipName = sequenceClips[cursor]
                } else if let next = stateNext {
                    sequenceCursor = cursor
                    clipStartedAt = started
                    carryBridge(at: started)
                    configureState(next, at: started, capturingBridge: true)
                    return
                } else {
                    cursor = 0
                    currentClipName = sequenceClips.first ?? "Idle_B"
                }
                duration = OlympusClips.all[currentClipName]?.duration ?? 0
                if duration <= 0 { break }
            }
            sequenceCursor = cursor
            clipStartedAt = started
            return
        }

        // Looping pool: start the next clip on a clip boundary (carry remainder).
        elapsed = elapsed.truncatingRemainder(dividingBy: max(0.05, clip.duration))
        clipStartedAt = time - elapsed
        currentClipName = nextClipName(initial: false)
    }

    private func stepSprings(_ h: Double) {
        amountSpring.step(h)
        swapSpring.step(h)
        spinSpring.step(h)
        bodySpring.step(h)
        squishSpring.step(h)
    }

    // MARK: Pose computation

    private func carryBridge(at time: Double) {
        pose = blendedPose(at: time)
        bridgeFromPose = pose
        bridgeStartAt = time
        bodyShape = pose.body ?? bodyShape
    }

    private func currentSampledPose(at time: Double) -> OlympusPose {
        let clip = OlympusClips.clip(currentClipName)
        var clipTime = time - clipStartedAt
        if clipTime < 0 { clipTime = 0 }
        if !isSequence && clipTime > clip.duration && holdDeadline == nil {
            clipTime = clipTime.truncatingRemainder(dividingBy: max(0.05, clip.duration))
        }
        var p = OlympusMotion.clipPose(clip, at: clipTime)
        if !clip.zoom.isEmpty {
            let sampledZoom = OlympusMotion.sampleTrack(clip.zoom, at: clipTime, fallback: [clipZoom])
            clipZoom = OlympusGeometry.clamp(sampledZoom.first ?? clipZoom, 0.25, 2.5)
        }
        p.zoom = clipZoom
        if let face = stateFace { p.expression = face }
        if let override = expressionOverride, overrideUntilActive(at: time) { p.expression = override }
        let shape = bodyName(for: currentClipName)
        bodySpring.target = shape == "sphere" ? 0 : 1
        p.body = shape
        return p
    }

    private func overrideUntilActive(at time: Double) -> Bool {
        time < expressionOverrideUntil
    }

    private func bodyName(for clipName: String) -> String {
        if clipName == "Bodymoves_A" { return "clover" }
        if clipName.hasPrefix("Rotation_") { return "cloud" }
        return "sphere"
    }

    private func blendedPose(at time: Double) -> OlympusPose {
        var sampled = currentSampledPose(at: time)

        // Ambient blink merges with any clip-driven lid value. Expressions
        // with closed arcs (happy, sleepy, ...) ignore lids inside Face.
        sampled.lids = max(sampled.lids, autoBlinkLids)

        // Gaze tilts the head the same way the reference look presets do
        // (up/down by ±20° pitch, left/right by ±20° yaw).
        sampled.rotation.x += gaze.y * 20
        sampled.rotation.y += gaze.x * 20
        sampled.rotation.y += spinDegrees

        // Squish pulse (poke) is multiplicative on the clip's squash values.
        let squish = squishSpring.x
        sampled.squash.x *= 1 + 0.16 * squish
        sampled.squash.y *= 1 - 0.14 * squish
        sampled.rotation.z += 7 * squish

        // Body swap gives the secondary lobes a subtle stretch while the
        // body-swap spring is settling (clover / cloud clips trigger it).
        let bodyStretch = OlympusGeometry.clamp(bodySpring.x, 0, 1.5)
        sampled.squash.x *= 1 + 0.02 * bodyStretch
        sampled.squash.y *= 1 - 0.015 * bodyStretch

        guard let from = bridgeFromPose else { return sampled }
        let age = time - bridgeStartAt
        if age >= 0.35 {
            bridgeFromPose = nil
            return sampled
        }
        let k = 1 - exp(-max(0, age) / bridgeTau)
        var out = OlympusPose.blend(from, sampled, k)
        out.expression = sampled.expression
        out.body = sampled.body
        return out
    }
}
