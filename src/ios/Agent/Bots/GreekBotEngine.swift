//
//  GreekBotEngine.swift
//  Psyche - animation runtime for Greek bot avatars.
//
//  A compact Swift port of the GrokBot motion engine:
//  - clip state machine (idle/listening/thinking/working/... states)
//  - expression machine (morph / lid morph / blink)
//  - spring-driven ambient morph overlays (dots/orbit/radar/progress...)
//  - clip bridging between recipes
//
//  It intentionally drops pointer gaze, poke and glow (not meaningful inside
//  small sidebar icons) while keeping the official state names, clips and
//  timings for motion that matches the bot's real activity.
//

import Foundation
import SwiftUI

// MARK: - Public render frame

struct GMorphSnapshot: Equatable {
    var kind: String?
    var amount: Double
    var stateTime: Double
    var shotTime: Double
    var spin: Double
    var isReducedMotion: Bool
}

struct GRenderFrame {
    /// Euler rotation track values in degrees (absolute, as authored in clips).
    var rotation: [Double]
    var position: [Double]
    var squash: [Double]
    var zoom: Double
    var quat: GQuat
    /// Eye outlines in 512-canvas coordinates (y down), one path per eye.
    var eyePaths: [[G2]]
    var morph: GMorphSnapshot
    var expressionName: String
    var lidAmount: Double
    var squashAnchor: Double
}

// MARK: - Face machine

final class GFaceMachine {
    private enum TransitionKind { case blink, morph, lidMorph }
    private enum PathKind { case oval, spine, stadium }

    private struct Transition {
        var kind: TransitionKind
        var fromEyes: [GEyeDesc]
        var toEyes: [GEyeDesc]
        var toName: String
        var fromInspect: Double
        var t: Double
        var dur: Double
        var path: PathKind
        var isHeld: Bool
    }

    let book: GreekBotBook
    private let constants: GConstants
    private(set) var name: String = "neutral"
    private var currentEyes: [GEyeDesc]
    private var transition: Transition?
    private(set) var inspectWeight: Double = 0

    init(book: GreekBotBook) {
        self.book = book
        self.constants = book.constants
        let neutral = book.expressions["neutral"] ?? []
        self.currentEyes = neutral
    }

    var isMorphing: Bool {
        guard let tr = transition else { return false }
        return tr.kind != .blink && !tr.isHeld
    }

    private func normalized(_ raw: String) -> String {
        book.normalizedExpression(raw)
    }

    private func inspectTarget(_ expression: String) -> Double {
        expression == "inspecting" ? 1 : 0
    }

    private func ease(_ x: Double, _ curve: [Double]) -> Double {
        GMath.ease(x, curve)
    }

    private func blinkWindow(_ dur: Double) -> (u1: Double, u2: Double) {
        let t = min(0.28, constants.durations.blinkHold / max(dur, 0.05))
        return ((1 - t) * 0.42, (1 - t) * 0.42 + t)
    }

    private func blinkAmountWindow(_ f: Double, _ window: (u1: Double, u2: Double)) -> Double {
        if f < window.u1 { return GMath.smoothstep(0, window.u1, f) }
        if f <= window.u2 { return 1 }
        let denom = max(1e-6, 1 - window.u2)
        return 1 - GMath.smoothstep(0, 1, (f - window.u2) / denom)
    }

    private func openOvershoot(_ x: Double) -> Double {
        let t = GMath.clamp(x)
        let si = constants.durations.blinkOvershoot
        if t < 0.7 {
            let n = t / 0.7
            return (1 - (1 - n) * (1 - n)) * si
        }
        return si + (1 - si) * GMath.smoothstep(0, 1, (t - 0.7) / 0.3)
    }

    func eyes() -> [GEyeDesc] {
        guard let tr = transition else { return currentEyes }
        switch tr.kind {
        case .blink:
            return tr.fromEyes
        case .morph, .lidMorph:
            let u = GMath.clamp(tr.t / max(tr.dur, 1e-6))
            let m = tr.kind == .lidMorph ? GMath.smoothstep(0, 1, u) : ease(u, constants.ease.tb)
            guard tr.fromEyes.count == tr.toEyes.count, !tr.fromEyes.isEmpty else {
                return tr.toEyes
            }
            var out: [GEyeDesc] = []
            out.reserveCapacity(tr.fromEyes.count)
            for i in 0..<tr.fromEyes.count {
                let a = tr.fromEyes[i], b = tr.toEyes[i]
                switch tr.path {
                case .oval: out.append(GMath.blendOval(a, b, m))
                case .spine: out.append(GMath.lerpSpine(a, b, m))
                case .stadium: out.append(GMath.lerpStadium(a, b, m))
                }
            }
            return out
        }
    }

    /// 0...1 amount the eyes should be squeezed by lids (blink overrides).
    /// Returns nil when no blink is active.
    func blinkAmount() -> Double? {
        guard let tr = transition, tr.kind == .blink, !tr.isHeld else { return nil }
        let f = min(tr.t / max(tr.dur, 1e-6), 1)
        let t0 = min(0.28, constants.durations.blinkClose / max(tr.dur, 0.05))
        let window = ((1 - t0) * 0.42, (1 - t0) * 0.42 + t0)
        return GMath.clamp(blinkAmountWindow(f, window))
    }

    func morph(to raw: String) {
        let target = normalized(raw)
        if target == name && transition == nil { return }
        let to = book.expressions[target] ?? []
        let from = eyes()
        let hasArc = from.contains(where: { GMath.isArcSpine($0) }) || to.contains(where: { GMath.isArcSpine($0) })
        let hasOval = from.contains(where: { GMath.isOval($0) }) || to.contains(where: { GMath.isOval($0) })
        let isSleepy = name == "sleepy" || target == "sleepy"
        let path: PathKind
        if !hasArc && !isSleepy && hasOval {
            path = .oval
        } else if hasArc || isSleepy {
            path = .spine
        } else {
            path = .stadium
        }
        transition = Transition(
            kind: .morph,
            fromEyes: from,
            toEyes: to,
            toName: target,
            fromInspect: inspectWeight,
            t: 0,
            dur: constants.durations.morph,
            path: path,
            isHeld: false
        )
        name = target
    }

    func blink() {
        if let tr = transition, tr.kind == .blink { return }
        if let tr = transition, !tr.isHeld { return } // don't cut a morph short
        guard let to = book.expressions[name] else { return }
        transition = Transition(
            kind: .blink,
            fromEyes: currentEyes,
            toEyes: to,
            toName: name,
            fromInspect: inspectWeight,
            t: 0,
            dur: constants.durations.blink,
            path: .stadium,
            isHeld: false
        )
    }

    func play(expression raw: String, isThroughBlink: Bool) {
        let target = normalized(raw)
        if target == name, transition == nil { return }
        guard let to = book.expressions[target] else { return }
        if isThroughBlink && !book.blinkBlockingExpressions.contains(target) && !book.blinkBlockingExpressions.contains(name) {
            let from = eyes()
            transition = Transition(
                kind: .lidMorph,
                fromEyes: from,
                toEyes: to,
                toName: target,
                fromInspect: inspectWeight,
                t: 0,
                dur: constants.durations.lidMorph,
                path: .stadium,
                isHeld: false
            )
            name = target
        } else {
            morph(to: target)
        }
    }

    func step(_ dt: Double) {
        guard var tr = transition else { return }
        tr.t += dt
        if tr.t >= tr.dur {
            if tr.kind == .blink {
                transition = nil
                return
            }
            currentEyes = tr.toEyes
            name = tr.toName
            inspectWeight = tr.fromInspect + (inspectTarget(tr.toName) - tr.fromInspect)
            transition = nil
        } else {
            transition = tr
            inspectWeight = tr.fromInspect + (inspectTarget(tr.toName) - tr.fromInspect) * GMath.clamp(tr.t / max(tr.dur, 1e-6))
        }
    }
}

// MARK: - Morph behavior (spring amount + kind)

final class GMorphBehavior {
    private let constants: GConstants
    private let isReducedMotion: Bool
    private(set) var targetName: String?
    private(set) var kind: String?
    private var amount: Double = 0 // spring x
    private var velocity: Double = 0 // spring v
    private var amountTarget: Double = 0
    private var clock: Double = 0
    private var startedAt: Double = 0
    private var hasStarted: Bool = false
    private var swap: Double = 1 // simple vs target for new kind
    private var outgoingKind: String?
    private(set) var spin: Double = 0

    private struct Spring {
        var x: Double
        var v: Double
        var target: Double
    }

    init(constants: GConstants, isReducedMotion: Bool) {
        self.constants = constants
        self.isReducedMotion = isReducedMotion
    }

    private func springStep(_ s: inout Spring, _ stiffness: Double, _ dt: Double) {
        let sub = 1.0 / 120.0
        var remaining = dt
        while remaining > 0 {
            let h = min(sub, remaining)
            // critical-ish damping, matches the official Eo(..., damping=1, ...) helper
            let omega = stiffness
            s.v += (-2 * omega * s.v - omega * omega * (s.x - s.target)) * h
            s.x += s.v * h
            remaining -= h
        }
    }

    func set(_ name: String?) {
        let mapped = name.flatMap { constants.morph.stateMap[$0] }
        if targetName == name { return }
        targetName = name
        if mapped != kind {
            if kind != nil && amount > 0.02 {
                outgoingKind = kind
                swap = 0
            } else {
                outgoingKind = nil
                swap = 1
            }
            kind = mapped
            if mapped != nil {
                hasStarted = true
                startedAt = clock
                swap = max(0.2, swap)
            }
        }
        amountTarget = mapped != nil ? 1 : 0
    }

    func advance(_ dt: Double) {
        guard dt > 0 else { return }
        clock += dt
        if isReducedMotion {
            amount = amountTarget
            velocity = 0
            swap = 1
            if amount == 0 { kind = nil; outgoingKind = nil; hasStarted = false }
            return
        }
        var s = Spring(x: amount, v: velocity, target: amountTarget)
        springStep(&s, 14, dt)
        amount = GMath.clamp(s.x)
        velocity = s.v
        if amountTarget == 0 && amount < 0.004 {
            amount = 0
            velocity = 0
            kind = nil
            outgoingKind = nil
            hasStarted = false
        }
        if amountTarget > 0 && !hasStarted {
            hasStarted = true
            startedAt = clock
        }
    }

    func settle() {
        amount = amountTarget
        velocity = 0
        swap = 1
        if amount == 0 { kind = nil; outgoingKind = nil; hasStarted = false }
    }

    var isSettled: Bool {
        abs(amount - amountTarget) < 0.001
    }

    func snapshot(isReducedMotion: Bool) -> GMorphSnapshot {
        GMorphSnapshot(
            kind: amount > 0.01 ? kind : nil,
            amount: amount,
            stateTime: max(0, clock - startedAt),
            shotTime: max(0, clock - startedAt),
            spin: spin,
            isReducedMotion: isReducedMotion
        )
    }
}

// MARK: - Clip sampling helpers

private struct GSampledFrame {
    var position: [Double] = [0, 0]
    var rotation: [Double] = [0, 0, 0]
    var squash: [Double] = [1, 1]
    var zoom: Double = 0.6
    var lids: Double = 0
}

private enum GTrackSample {
    static func value(_ tracks: [GTrack], at time: Double) -> [Double]? {
        guard let first = tracks.first else { return nil }
        if time <= first.t { return first.v }
        guard let last = tracks.last else { return nil }
        if time >= last.t { return last.v }
        var i = 0
        while i < tracks.count - 2 && tracks[i + 1].t <= time { i += 1 }
        let a = tracks[i], b = tracks[i + 1]
        let u = (time - a.t) / max(b.t - a.t, 1e-9)
        let eased = GMath.ease(u, a.ease.count == 4 ? a.ease : [0.42, 0, 0.58, 1])
        let n = min(a.v.count, b.v.count)
        var out: [Double] = []
        out.reserveCapacity(n)
        for k in 0..<n { out.append(a.v[k] + (b.v[k] - a.v[k]) * eased) }
        return out
    }

    /// Clips are authored around their own resting orientation (`restTime`),
    /// which differs from the editorial rest pose (`baseEulerDeg`) on most
    /// clips. Re-anchor each clip's rest rotation onto baseEulerDeg so the
    /// approved slanted-eye look is preserved while keeping the clip's motion.
    /// Flat silhouettes do not tumble in 3D like the official sphere body, and
    /// the eye calibration targets the base pose, so the relative delta is
    /// damped and clamped: excursions stay expressive without pushing eyes
    /// off asymmetric silhouettes or flipping the face upside down during the
    /// decorative full spins in Working_*.
    private static func anchoredRotation(_ raw: [Double], reference: [Double], base: [Double]) -> [Double] {
        let b = base.count >= 3 ? base : [0, 0, 0]
        let ref = reference.count >= 3 ? reference : [0, 0, 0]
        func component(_ i: Int) -> Double {
            let delta = (raw.count > i ? raw[i] : 0) - ref[i]
            return b[i] + max(-18, min(18, delta * 0.6))
        }
        return [component(0), component(1), component(2)]
    }

    static func restFrame(_ clip: GClip, defaults: GConstants, baseEuler: [Double]) -> GSampledFrame {
        let t = clip.restTime
        var f = GSampledFrame()
        if let p = value(clip.position, at: t), p.count >= 2 { f.position = [p[0], p[1]] }
        if baseEuler.count >= 3 { f.rotation = [baseEuler[0], baseEuler[1], baseEuler[2]] }
        if let s = value(clip.squash, at: t), s.count >= 2 { f.squash = [s[0], s[1]] }
        if let z = value(clip.zoom, at: t), let v = z.first { f.zoom = min(2.5, max(0.25, v)) }
        if let l = value(clip.lids, at: t), let v = l.first { f.lids = min(1, max(0, v)) }
        return f
    }

    static func frame(_ clip: GClip, at time: Double, defaults: GConstants, baseEuler: [Double]) -> GSampledFrame {
        var f = GSampledFrame()
        if let p = value(clip.position, at: time), p.count >= 2 { f.position = [p[0], p[1]] }
        let reference = value(clip.rotation, at: clip.restTime) ?? [0, 0, 0]
        if let r = value(clip.rotation, at: time) {
            f.rotation = anchoredRotation(r, reference: reference, base: baseEuler)
        } else if baseEuler.count >= 3 {
            f.rotation = [baseEuler[0], baseEuler[1], baseEuler[2]]
        }
        if let s = value(clip.squash, at: time), s.count >= 2 { f.squash = [s[0], s[1]] }
        if let z = value(clip.zoom, at: time), let v = z.first { f.zoom = min(2.5, max(0.25, v)) }
        if let l = value(clip.lids, at: time), let v = l.first { f.lids = min(1, max(0, v)) }
        return f
    }
}

// MARK: - Runtime

final class GRuntime {
    private struct Bridge {
        var from: GSampledFrame
        var to: GSampledFrame
        var t: Double
        var dur: Double
        var nextClipName: String
        var nextPhase: Double
    }

    let book: GreekBotBook
    let constants: GConstants
    let face: GFaceMachine
    let morph: GMorphBehavior
    private(set) var clipName: String = "rest"
    private var clip: GClip
    private var clipTime: Double = 0
    private(set) var loopCount: Int = 0
    private(set) var isPlaying: Bool = false
    private var sampled: GSampledFrame
    private var bridge: Bridge?
    private var hasLoaded = false
    private var heldFace: String?
    private let restClip: GClip
    private var blinkTimer: Double = 2.4
    private var rngState: UInt32 = 0x9E3779B9

    init(book: GreekBotBook) {
        self.book = book
        self.constants = book.constants
        self.face = GFaceMachine(book: book)
        self.morph = GMorphBehavior(constants: book.constants, isReducedMotion: false)
        self.heldFace = nil
        let emptyClip = GClip(
            duration: 1, squashAnchor: 0, restTime: 0,
            position: [], rotation: [], squash: [], zoom: [], lids: [], expression: []
        )
        self.restClip = emptyClip
        self.clip = emptyClip
        var f = GSampledFrame()
        f.zoom = book.constants.runtime.zoomDefault
        f.rotation = book.baseEulerDeg.count >= 3 ? [book.baseEulerDeg[0], book.baseEulerDeg[1], book.baseEulerDeg[2]] : [0, 0, 0]
        self.sampled = f
    }

    private func random() -> Double {
        rngState = rngState &* 1664525 &+ 1013904223
        return Double(rngState & 0x00FF_FFFF) / Double(0x0100_0000)
    }

    private func startClip(_ name: String, phase: Double) {
        guard let c = book.clips[name] else { return }
        bridge = nil
        clip = c
        clipName = name
        clipTime = GMath.clamp(phase) * c.duration
        isPlaying = true
        hasLoaded = true
        // Play any expression events at/before the start phase.
        for ev in c.expression where ev.t <= clipTime + 1e-9 {
            if heldFace == nil { face.play(expression: ev.name, isThroughBlink: ev.isThroughBlink) }
        }
        sampleNow()
    }

    private func sampleNow() {
        guard let bridge else {
            sampled = GTrackSample.frame(clip, at: clipTime, defaults: constants, baseEuler: book.baseEulerDeg)
            return
        }
        let u = GMath.clamp(bridge.t / max(bridge.dur, 1e-6))
        let e = GMath.ease(u, constants.ease.dx)
        sampled.position = [
            GMath.mix(bridge.from.position[0], bridge.to.position[0], e),
            GMath.mix(bridge.from.position[1], bridge.to.position[1], e)
        ]
        sampled.rotation = [
            GMath.mix(bridge.from.rotation[0], bridge.to.rotation[0], e),
            GMath.mix(bridge.from.rotation[1], bridge.to.rotation[1], e),
            GMath.mix(bridge.from.rotation[2], bridge.to.rotation[2], e)
        ]
        sampled.squash = [
            GMath.mix(bridge.from.squash[0], bridge.to.squash[0], e),
            GMath.mix(bridge.from.squash[1], bridge.to.squash[1], e)
        ]
        sampled.zoom = GMath.mix(bridge.from.zoom, bridge.to.zoom, e)
        sampled.lids = GMath.mix(bridge.from.lids, bridge.to.lids, e)
    }

    func setHeldFace(_ name: String?) {
        heldFace = name
        face.morph(to: name ?? "neutral")
    }

    func load(clipName name: String, phase: Double = 0, transition: Bool = true) {
        guard book.clips[name] != nil else { return }
        // Restarting the same clip: no blend, just rewind.
        if name == clipName && bridge == nil {
            clipTime = GMath.clamp(phase) * clip.duration
            isPlaying = true
            return
        }
        if !transition || !hasLoaded || bridge != nil {
            startClip(name, phase: phase)
            return
        }
        let nextClip = book.clips[name]!
        let rest = GTrackSample.restFrame(nextClip, defaults: constants, baseEuler: book.baseEulerDeg)
        let cur = sampled
        // If current pose is already close to the target rest pose, switch directly.
        let samePose = abs(cur.position[0] - rest.position[0]) < 0.015
            && abs(cur.position[1] - rest.position[1]) < 0.015
            && abs(cur.rotation[0] - rest.rotation[0]) < 4
            && abs(cur.rotation[1] - rest.rotation[1]) < 4
            && abs(cur.rotation[2] - rest.rotation[2]) < 4
            && abs(cur.squash[0] - rest.squash[0]) < 0.02
            && abs(cur.squash[1] - rest.squash[1]) < 0.02
            && abs(cur.zoom - rest.zoom) < 0.02
            && abs(cur.lids - rest.lids) < 0.05
        if samePose {
            startClip(name, phase: phase)
        } else {
            isPlaying = false
            bridge = Bridge(from: cur, to: rest, t: 0, dur: constants.bridge.duration, nextClipName: name, nextPhase: phase)
        }
    }

    func rest() {
        isPlaying = false
        clipTime = 0
        var f = GSampledFrame()
        f.zoom = constants.runtime.zoomDefault
        if book.baseEulerDeg.count >= 3 { f.rotation = book.baseEulerDeg }
        sampled = f
    }

    func advance(_ dt: Double) {
        let step = min(max(0, dt), constants.runtime.maxAdvance)
        guard step > 0 else { return }
        face.step(step)
        morph.advance(step)

        if var b = bridge {
            b.t += step
            if b.t >= b.dur {
                bridge = nil
                startClip(b.nextClipName, phase: b.nextPhase)
            } else {
                bridge = b
                sampleNow()
            }
            updateBlink(step)
            return
        }

        guard isPlaying, clip.duration > 0 else {
            updateBlink(step)
            return
        }
        let oldTime = clipTime
        var newTime = clipTime + step
        if newTime >= clip.duration {
            let end = clip.duration
            emitExpressionEvents(oldTime, end)
            loopCount += 1
            newTime = 0
            clipTime = 0
            // If the host state machine doesn't switch clips, the clip restarts.
            if heldFace == nil, let first = clip.expression.first(where: { $0.t <= 0 + 1e-9 }) {
                face.play(expression: first.name, isThroughBlink: first.isThroughBlink)
            }
        } else {
            emitExpressionEvents(oldTime, newTime)
            clipTime = newTime
        }
        sampleNow()
        updateBlink(step)
    }

    private func emitExpressionEvents(_ from: Double, _ to: Double) {
        guard heldFace == nil else { return }
        for ev in clip.expression where ev.t > from + 1e-9 && ev.t <= to + 1e-9 {
            face.play(expression: ev.name, isThroughBlink: ev.isThroughBlink)
        }
    }

    private func updateBlink(_ dt: Double) {
        blinkTimer -= dt
        guard blinkTimer <= 0 else { return }
        blinkTimer = 2.6 + random() * 3.2
        // Don't blink during the inspecting expression or while a transition is in flight.
        if !book.blinkBlockingExpressions.contains(face.name) {
            face.blink()
        }
    }

    /// Raw sampled pose at the current time. If a bridge is active, only `to`
    /// is meaningful for the frame returned; the interpolated values are drawn.
    fileprivate func rawFrame() -> (sampled: GSampledFrame, wasBridging: Bool) {
        (sampled, bridge != nil)
    }

    var currentClipName: String { clipName }
    var currentSquashAnchor: Double { clip.squashAnchor }
}

// MARK: - State machine

final class GStateMachine {
    let book: GreekBotBook
    let runtime: GRuntime
    private(set) var stateName: String
    private(set) var isCompact: Bool
    private(set) var emphasis: Bool
    private(set) var isResting: Bool = false
    private var cycleIndex: Int = 0
    private var holdElapsed: Double = 0
    private var lastLoopCount: Int = 0
    private var currentClipName: String = "Idle_B"

    init(book: GreekBotBook, runtime: GRuntime, stateName: String = "idle", isCompact: Bool = false) {
        self.book = book
        self.runtime = runtime
        self.stateName = book.states[stateName] != nil ? stateName : "idle"
        self.isCompact = isCompact
        self.emphasis = false
        self.lastLoopCount = runtime.loopCount
        enterState(self.stateName, initial: true)
    }

    private var def: GStateDef {
        book.states[stateName] ?? book.states["idle"] ?? GStateDef(clips: ["Idle_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil)
    }

    private func clipsForState() -> [String] {
        let d = def
        if isCompact, let compact = d.compactClips, !compact.isEmpty { return compact }
        return d.clips.isEmpty ? ["Idle_B"] : d.clips
    }

    private func enterState(_ name: String, initial: Bool = false) {
        if name != stateName || initial {
            stateName = book.states[name] != nil ? name : "idle"
        }
        cycleIndex = 0
        holdElapsed = 0
        let d = def
        runtime.morph.set(d.morph ?? nil)
        runtime.setHeldFace(d.face ?? (emphasis ? "surprised" : nil))
        if isResting { return }
        loadNext(phase: 0)
    }

    private func loadNext(phase: Double) {
        let names = clipsForState()
        guard !names.isEmpty else { return }
        let idx = min(max(0, cycleIndex), names.count - 1)
        currentClipName = names[idx]
        runtime.load(clipName: currentClipName, phase: phase, transition: true)
        lastLoopCount = runtime.loopCount
    }

    func setState(_ name: String, emphasis: Bool = false) {
        let target = book.states[name] != nil ? name : "idle"
        if target == stateName && emphasis == self.emphasis { return }
        self.emphasis = emphasis
        guard target != stateName else {
            // Face-only update.
            runtime.setHeldFace(def.face ?? (emphasis ? "surprised" : nil))
            return
        }
        stateName = target
        enterState(target)
    }

    func setCompact(_ compact: Bool) {
        if compact == isCompact { return }
        isCompact = compact
        cycleIndex = 0
        if stateName == "idle" && !isResting {
            // Compact idle is always Idle_B; no blend needed.
            currentClipName = "Idle_B"
            runtime.load(clipName: currentClipName, phase: 0, transition: false)
            lastLoopCount = runtime.loopCount
        }
    }

    func setResting(_ resting: Bool) {
        if resting == isResting { return }
        isResting = resting
        if resting {
            runtime.rest()
        } else {
            cycleIndex = 0
            loadNext(phase: 0)
        }
    }

    func setEmphasis(_ value: Bool) {
        if value == emphasis { return }
        emphasis = value
        runtime.setHeldFace(def.face ?? (emphasis ? "surprised" : nil))
    }

    func advance(_ dt: Double) {
        guard !isResting else { return }
        let d = def
        let names = clipsForState()
        if let next = d.next, let hold = d.holdSeconds {
            holdElapsed += dt
            if holdElapsed >= hold {
                stateName = book.states[next] != nil ? next : "idle"
                enterState(stateName)
            }
            lastLoopCount = runtime.loopCount
            return
        }
        if runtime.loopCount != lastLoopCount {
            lastLoopCount = runtime.loopCount
            if d.next != nil {
                cycleIndex += 1
                if cycleIndex >= names.count {
                    let next = d.next ?? "idle"
                    stateName = book.states[next] != nil ? next : "idle"
                    enterState(stateName)
                    return
                }
            } else {
                cycleIndex = names.isEmpty ? 0 : (cycleIndex + 1) % names.count
            }
            loadNext(phase: 0)
        }
    }
}

// MARK: - Avatar runtime wrapper

final class GreekBotRuntime {
    let avatar: GreekBotID
    let book: GreekBotBook
    let shape: GShapeData?
    let engine: GRuntime
    let stateMachine: GStateMachine
    private let isReducedMotion: Bool

    init(avatar: GreekBotID, stateName: String = "idle", isCompact: Bool = false, isReducedMotion: Bool = false) {
        self.avatar = avatar
        self.book = GreekBotResources.book
        self.shape = GreekBotResources.shape(for: avatar)
        self.isReducedMotion = isReducedMotion
        let rt = GRuntime(book: book)
        self.engine = rt
        self.stateMachine = GStateMachine(book: book, runtime: rt, stateName: stateName, isCompact: isCompact)
        if isReducedMotion { rt.morph.settle() }
    }

    func setState(_ name: String, emphasis: Bool = false) {
        stateMachine.setState(name, emphasis: emphasis)
    }

    func setCompact(_ compact: Bool) {
        stateMachine.setCompact(compact)
    }

    func setResting(_ resting: Bool) {
        stateMachine.setResting(resting)
    }

    func advance(_ dt: Double) {
        engine.advance(dt)
        stateMachine.advance(dt)
    }

    func snapshot() -> GRenderFrame {
        let (sampled, _) = engine.rawFrame()
        let rot = sampled.rotation.count >= 3 ? sampled.rotation : [0, 0, 0]
        let quat = GMath.eulerQuat(x: rot[0] * GMath.deg, y: rot[1] * GMath.deg, z: rot[2] * GMath.deg)
        let mat = quat.toMat3()

        // Eye descriptors + lid/blink squeeze.
        var eyes = engine.face.eyes()
        let allowLids = book.expressionAllowsLids(engine.face.name)
        let lidAmount = engine.face.blinkAmount() ?? (allowLids ? sampled.lids : 0)
        if lidAmount > 1e-4 {
            eyes = eyes.map { GMath.lidSquash($0, lidAmount, constants: book.constants) }
        }

        var eyePaths: [[G2]] = []
        if let shape, shape.eyeAffines.count >= 2, !eyes.isEmpty {
            // Eye projection uses the same quaternion as the runtime frame.
            for i in 0..<min(2, eyes.count) {
                let desc = eyes[i]
                let contour = GMath.descriptorContour(desc, count: 44)
                let projected = GMath.projectEye(
                    desc: desc,
                    basis: book.eyeBasis[min(i, book.eyeBasis.count - 1)],
                    quatMat: mat,
                    contour: contour
                )
                guard !projected.isEmpty else { continue }
                let affine = shape.eyeAffines[min(i, shape.eyeAffines.count - 1)]
                let canvas = projected.map { GMath.applyAffine($0, affine) }
                eyePaths.append(canvas)
            }
        }

        let morphSnap = engine.morph.snapshot(isReducedMotion: isReducedMotion)
        var morph = morphSnap
        if morph.amount >= book.constants.runtime.morphHideEyes {
            eyePaths = []
        }

        // Position/offset scaling: 512-canvas normalized space uses 180 units
        // for the default radius R = 0.6 * 256.
        let position = sampled.position
        let squash = sampled.squash

        morph.shotTime = max(0, morph.stateTime)

        return GRenderFrame(
            rotation: rot,
            position: position,
            squash: squash,
            zoom: sampled.zoom,
            quat: quat,
            eyePaths: eyePaths,
            morph: morph,
            expressionName: engine.face.name,
            lidAmount: lidAmount,
            squashAnchor: engine.currentSquashAnchor
        )
    }
}
