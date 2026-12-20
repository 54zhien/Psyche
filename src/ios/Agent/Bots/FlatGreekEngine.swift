import Foundation

// MARK: - Flat Greek Engine
//
// Pure-Foundation, deterministic renderer for the Flat Greek avatar system.
// No SwiftUI / CoreGraphics / SceneKit; every frame is a pure function of
// (spec, state, time). All fills are opaque solid RGB polygons (no gradients,
// strokes, shadows or masks) and eyes are solid ivory fills, never holes.
//
// Rendering pipeline (`render`)
// -----------------------------
//   1. all `.back` parts in catalog order (palette colour per `part.ink`)
//   2. body silhouette fill (palette.body), 96-point wobbling harmonic contour
//   3. all `.body` parts in catalog order
//   4. ivory eye fill (palette.ivory), exactly two polygons
//   5. all `.front` parts in catalog order
// Every fill uses `evenOdd = false` (non-zero winding) and no overlap masking.
//
// Motion (`pose`)
// --------------
// Always-on base motion for every state: gentle inverse breathing
// (±0.035 scale, ~3.6s period), slow sway rotation (±1.8°), bob
// (`spec.bobAmplitude * sin(...)`) plus tiny x drift, and a soft radial
// wobble (`wobbleAmount` around 0.018-0.035). State-specific motion is layered
// on top using absolute time for continuous oscillators and block-local
// elapsed time for idle-cycle entry envelopes. When the requested state is
// `.idle` and `spec.cycle` is non-empty, the cycle block's state is played
// and `blockIndex` is reported; otherwise the requested state is played with
// `blockIndex == nil`.
//
// Auto-blink: deterministic triangular eyelid closure (1 -> 0.08 -> 1) lasting
// 0.16s every 4.2s, phase-offset per god. Applied multiplicatively to eye
// openness for all states except `.sleeping` (and never to the winking right
// eye). The phase offset is placed in [0.5, 3.0] seconds so t = 0 and the
// preview time 0.6 never land inside a blink for any god.

public enum FlatGreekEngine {
    public static let canvasSize: Double = 512
    public static let designCenter = FlatGreekPoint(x: 256, y: 278)

    // MARK: - Contour

    /// Rest body-contour point in body units (+x right, +y up) at
    /// `angleRadians`, WITHOUT `spec.radius` multiplication and WITHOUT
    /// wobble (`r(theta) = 1 + sum(amplitude * cos(frequency*theta - phase))`,
    /// clamped to >= 0.35). Used for part anchors so accessories stay attached
    /// to the rest silhouette while the body breathes/wobbles.
    public static func contourPoint(spec: FlatGreekSpec, angleRadians: Double) -> FlatGreekPoint {
        FlatGreekGeometry.contourPoint(spec: spec, angleRadians: angleRadians)
    }

    // MARK: - Idle cycle

    /// Locates `time` inside `spec.cycle` (wrapping modulo the total duration).
    /// Returns nil when the cycle is empty or its total duration is <= 0.
    public static func cyclePosition(spec: FlatGreekSpec, time: Double) -> (index: Int, block: FlatGreekBlock, elapsed: Double)? {
        guard !spec.cycle.isEmpty else { return nil }
        var durations: [Double] = []
        durations.reserveCapacity(spec.cycle.count)
        var total = 0.0
        for block in spec.cycle {
            let duration = (block.duration.isFinite && block.duration > 0) ? block.duration : 0
            durations.append(duration)
            total += duration
        }
        guard total.isFinite, total > 0 else { return nil }
        let rawTime = time.isFinite ? time : 0
        var wrapped = rawTime.truncatingRemainder(dividingBy: total)
        if wrapped < 0 { wrapped += total }
        if wrapped >= total || !wrapped.isFinite { wrapped = 0 }
        var start = 0.0
        var lastIndex: Int?
        for index in spec.cycle.indices {
            let duration = durations[index]
            if duration <= 0 { continue }
            lastIndex = index
            let end = start + duration
            if wrapped < end {
                let elapsed = max(0, min(duration, wrapped - start))
                return (index: index, block: spec.cycle[index], elapsed: elapsed)
            }
            start = end
        }
        if let index = lastIndex {
            let duration = durations[index]
            let elapsed = max(0, min(duration, wrapped - (total - duration)))
            return (index: index, block: spec.cycle[index], elapsed: elapsed)
        }
        return nil
    }

    // MARK: - Pose

    /// Pure, deterministic pose for `(spec, state, time)`.
    ///
    /// When `state == .idle` and `spec.cycle` is non-empty, the current cycle
    /// block is played: the returned pose reports the block's `state`,
    /// `expression` and `blockIndex`, and uses absolute `time` for continuous
    /// motion plus the block-local `elapsed` for a small entry envelope.
    /// Otherwise the requested state is played at `time` with `blockIndex = nil`.
    public static func pose(spec: FlatGreekSpec, state: FlatGreekState = .idle, time: Double = 0) -> FlatGreekPose {
        let t = time.isFinite ? time : 0
        var effectiveState = state
        var blockIndex: Int?
        var elapsed = 0.0
        if state == .idle, let position = cyclePosition(spec: spec, time: t) {
            effectiveState = position.block.state
            blockIndex = position.index
            elapsed = position.elapsed
        }

        let phase = FlatGreekPhase(god: spec.god)
        let bobAmp = spec.bobAmplitude.isFinite ? spec.bobAmplitude : 0.035

        // Always-on base motion: gentle inverse breathing, slow sway, bob, drift.
        let breath = sin(2 * Double.pi * t / 3.6 + phase.breath)
        var baseScaleX = 1 + 0.035 * breath
        var baseScaleY = 1 - 0.035 * breath
        let sway = 1.8 * sin(2 * Double.pi * t / 4.4 + phase.sway)
        let baseBob = bobAmp * sin(2 * Double.pi * t / 3.0 + phase.bob)
        let drift = 0.010 * sin(2 * Double.pi * t / 5.3 + phase.drift)
        let baseWobble = 0.024 + 0.008 * sin(2 * Double.pi * t / 4.1 + phase.wobble)

        if effectiveState == .sleeping {
            // Slow, deeper sleep breathing replaces the standard breath cycle.
            let slowBreath = sin(2 * Double.pi * t / 5.2 + phase.breath)
            baseScaleX = 1 - 0.018 * slowBreath
            baseScaleY = 1 + 0.045 * slowBreath
        }

        var expression: FlatGreekExpression = spec.restingExpression
        var rotation = sway
        var translationX = drift
        var translationY = baseBob
        var scaleDeltaX = 0.0
        var scaleDeltaY = 0.0
        var pulseX = 0.0
        var pulseY = 0.0
        var gaze = FlatGreekPoint(x: 0.25, y: 0.12)
        var eyeOpenLeft = 1.0
        var eyeOpenRight = 1.0
        var eyeScale = 1.0
        var wobbleAmount = baseWobble
        var entryAmount = 0.0

        switch effectiveState {
        case .idle:
            expression = spec.restingExpression
            gaze = FlatGreekPoint(x: 0.25, y: 0.12)

        case .thinking:
            expression = .curious
            gaze = FlatGreekPoint(x: 0.5, y: 0.5)
            let nod = 1.4 * sin(2 * Double.pi * t / 2.8 + phase.stateA)
            rotation = sway + 7.0 + nod
            scaleDeltaX = -0.004
            scaleDeltaY = -0.004
            translationY = baseBob * 0.7
            wobbleAmount = baseWobble + 0.010
            entryAmount = 0.010

        case .working:
            expression = .attentive
            gaze = FlatGreekPoint(x: -0.25, y: -0.15)
            rotation = sway + 4.6 * sin(2 * Double.pi * 1.1 * t + phase.stateA)
            scaleDeltaX = 0.03
            scaleDeltaY = -0.03
            translationX = drift + 0.012 * sin(2 * Double.pi * 1.1 * t + phase.stateB)
            translationY = baseBob * 1.1
            wobbleAmount = baseWobble + 0.008
            entryAmount = 0.012

        case .streaming:
            expression = .excited
            gaze = FlatGreekPoint(x: 0.0, y: 0.45)
            let pulse = sin(2 * Double.pi * 1.8 * t)
            pulseX = 0.045 * pulse
            pulseY = -0.045 * pulse
            rotation = sway + 1.6 * sin(2 * Double.pi * 1.8 * t + phase.stateA)
            translationY = baseBob * 0.8 + 0.012 +
                bobAmp * 0.8 * sin(2 * Double.pi * 1.8 * t + 0.8)
            wobbleAmount = baseWobble + 0.006
            eyeScale = 1.03
            eyeOpenLeft = 1.03
            eyeOpenRight = 1.03
            entryAmount = 0.015

        case .waiting:
            expression = .attentive
            gaze = FlatGreekPoint(
                x: 0.55 * sin(2 * Double.pi * t / 3.6 + phase.stateC),
                y: 0.08
            )
            rotation = sway + 5.4 * sin(2 * Double.pi * t / 2.8 + phase.stateA)
            scaleDeltaX = -0.01
            scaleDeltaY = -0.02
            translationY = baseBob * 0.8
            entryAmount = 0.010

        case .happy:
            expression = .happy
            gaze = FlatGreekPoint(x: 0.18, y: 0.18)
            let bounce = 0.5 - 0.5 * cos(2 * Double.pi * t / 1.1 + phase.stateB)
            rotation = sway + 4.0 * sin(2 * Double.pi * t / 1.1 + phase.stateA)
            scaleDeltaX = 0.02
            scaleDeltaY = 0.01
            pulseX = 0.03 * bounce
            pulseY = 0.02 * bounce
            translationY = baseBob + bobAmp * 1.2 * bounce
            eyeScale = 1.04
            eyeOpenLeft = 1.04
            eyeOpenRight = 1.04
            entryAmount = 0.018

        case .celebrate:
            expression = .laughing
            gaze = FlatGreekPoint(x: 0.0, y: 0.32)
            let hop = 0.5 - 0.5 * cos(2 * Double.pi * t / 1.5 + phase.stateA)
            rotation = sway + 7.2 * sin(2 * Double.pi * t / 1.5 + phase.stateA + 0.5)
            pulseX = 0.03 * sin(2 * Double.pi * t / 1.5 + phase.stateB)
            pulseY = 0.02 * sin(2 * Double.pi * t / 1.5 + phase.stateB)
            translationY = baseBob + bobAmp * 2.4 * hop
            wobbleAmount = baseWobble + 0.010
            eyeScale = 1.05
            eyeOpenLeft = 1.05
            eyeOpenRight = 1.05
            entryAmount = 0.030

        case .sleeping:
            expression = .sleepy
            gaze = FlatGreekPoint(x: 0.0, y: -0.15)
            rotation = 1.0 * sin(2 * Double.pi * t / 4.4 + phase.sway)
            translationY = baseBob * 0.45 - 0.02
            wobbleAmount = max(0.008, baseWobble - 0.012)
            eyeScale = 1.0
            eyeOpenLeft = 0.05
            eyeOpenRight = 0.05

        case .wink:
            expression = spec.restingExpression
            gaze = FlatGreekPoint(x: 0.25, y: 0.12)
            rotation = sway + 3.5 * sin(2 * Double.pi * t / 1.7 + phase.stateA)
            scaleDeltaX = 0.01
            let bounceWink = 0.5 - 0.5 * cos(2 * Double.pi * t / 0.9 + phase.stateB)
            translationY = baseBob + bobAmp * 0.6 * bounceWink
            eyeOpenLeft = 1.0
            eyeOpenRight = 0.12
            eyeScale = 1.0
            entryAmount = 0.020

        case .curious:
            expression = .curious
            gaze = FlatGreekPoint(x: 0.35, y: 0.35)
            rotation = sway + 10.0 + 1.2 * sin(2 * Double.pi * t / 2.9 + phase.stateA)
            scaleDeltaY = 0.01
            translationY = baseBob + bobAmp * 0.35 * sin(2 * Double.pi * t / 2.2 + phase.stateB)
            eyeScale = 1.12
            eyeOpenLeft = 1.08
            eyeOpenRight = 1.08
            entryAmount = 0.020

        case .surprised:
            expression = .surprised
            gaze = FlatGreekPoint(x: 0.0, y: 0.28)
            scaleDeltaX = 0.05
            scaleDeltaY = 0.06
            pulseX = 0.015 * sin(2 * Double.pi * t / 1.7 + phase.stateA)
            pulseY = pulseX
            translationY = baseBob * 0.6 + 0.035 +
                bobAmp * 0.4 * sin(2 * Double.pi * t / 1.4 + phase.stateB)
            wobbleAmount = baseWobble + 0.004
            eyeScale = 1.2
            eyeOpenLeft = 1.25
            eyeOpenRight = 1.25
            entryAmount = 0.035

        case .confused:
            expression = .confused
            gaze = FlatGreekPoint(
                x: 0.5 * sin(2 * Double.pi * t / 2.7 + phase.stateC),
                y: 0.06
            )
            rotation = sway + 5.5 * sin(2 * Double.pi * t / 3.4 + phase.stateA)
            scaleDeltaX = -0.005 + 0.01 * sin(2 * Double.pi * t / 3.4 + phase.stateB)
            translationY = baseBob * 0.8
            entryAmount = 0.012

        case .sad:
            expression = .sad
            gaze = FlatGreekPoint(x: 0.0, y: -0.35)
            rotation = sway - 5.0 + 1.0 * sin(2 * Double.pi * t / 4.2 + phase.stateA)
            scaleDeltaX = -0.015
            scaleDeltaY = -0.035
            translationY = baseBob * 0.4 - 0.035 +
                bobAmp * 0.35 * sin(2 * Double.pi * t / 4.6 + phase.stateB)
            wobbleAmount = baseWobble - 0.004
            entryAmount = 0.008
        }

        // Gentle scale pop when entering a non-idle idle-cycle block (driven by
        // block-local elapsed time); direct non-idle state calls have no block
        // and therefore no entry envelope.
        if blockIndex != nil && entryAmount > 0 {
            let entry = exp(-max(0.0, elapsed) * 4.8)
            let boost = entryAmount * entry
            scaleDeltaX += boost
            scaleDeltaY += boost
        }

        // Deterministic auto-blink from absolute time (continuous across cycle
        // block boundaries). Skipped while sleeping; the winking right eye holds
        // its closed value.
        let blink = FlatGreekPhase.blinkFactor(time: t, phase: phase.blink)
        var finalOpenLeft = eyeOpenLeft
        var finalOpenRight = eyeOpenRight
        if effectiveState != .sleeping {
            finalOpenLeft *= blink
            if effectiveState != .wink {
                finalOpenRight *= blink
            }
        }

        var scaleX = baseScaleX + scaleDeltaX + pulseX
        var scaleY = baseScaleY + scaleDeltaY + pulseY
        if !scaleX.isFinite { scaleX = 1 }
        if !scaleY.isFinite { scaleY = 1 }
        scaleX = FlatGreekGeometry.clamp(scaleX, 0.45, 1.7)
        scaleY = FlatGreekGeometry.clamp(scaleY, 0.45, 1.7)

        let finalGazeX = FlatGreekGeometry.clamp(gaze.x.isFinite ? gaze.x : 0, -1, 1)
        let finalGazeY = FlatGreekGeometry.clamp(gaze.y.isFinite ? gaze.y : 0, -1, 1)
        let finalEyeScale = FlatGreekGeometry.clamp(eyeScale.isFinite ? eyeScale : 1, 0.2, 2.5)
        let finalOpenLeftClamped = FlatGreekGeometry.clamp(finalOpenLeft.isFinite ? finalOpenLeft : 1, 0.02, 2.0)
        let finalOpenRightClamped = FlatGreekGeometry.clamp(finalOpenRight.isFinite ? finalOpenRight : 1, 0.02, 2.0)
        let finalWobble = FlatGreekGeometry.clamp(wobbleAmount.isFinite ? wobbleAmount : 0.024, 0.008, 0.12)
        let finalRotation = rotation.isFinite ? rotation : 0
        let finalTranslationX = translationX.isFinite ? translationX : 0
        let finalTranslationY = translationY.isFinite ? translationY : 0

        return FlatGreekPose(
            state: effectiveState,
            expression: expression,
            scaleX: scaleX,
            scaleY: scaleY,
            rotationDegrees: finalRotation,
            translation: FlatGreekPoint(x: finalTranslationX, y: finalTranslationY),
            wobbleAmount: finalWobble,
            eyeOpenLeft: finalOpenLeftClamped,
            eyeOpenRight: finalOpenRightClamped,
            eyeScale: finalEyeScale,
            gaze: FlatGreekPoint(x: finalGazeX, y: finalGazeY),
            blockIndex: blockIndex
        )
    }

    // MARK: - Render

    /// Renders `pose` into a `FlatGreekFrame` (canvas polygons). `time` only
    /// drives the body's radial wobble; parts and eyes are attached to the
    /// rest contour and depend solely on the pose.
    public static func render(spec: FlatGreekSpec, pose: FlatGreekPose, time: Double = 0) -> FlatGreekFrame {
        let t = time.isFinite ? time : 0
        let transform = FlatGreekGeometry.BodyTransform(spec: spec, pose: pose)
        var fills: [FlatGreekFill] = []
        fills.reserveCapacity(spec.parts.count + 2)

        // 1. Back parts (catalog order).
        appendPartFills(layer: .back, spec: spec, transform: transform, fills: &fills)

        // 2. Body silhouette.
        let bodyLocal = FlatGreekGeometry.bodyLocalPoints(spec: spec, pose: pose, time: t)
        var bodyCanvas: [FlatGreekPoint] = []
        bodyCanvas.reserveCapacity(bodyLocal.count)
        for point in bodyLocal {
            bodyCanvas.append(transform.apply(point))
        }
        fills.append(FlatGreekFill(color: spec.palette.body, polygons: [bodyCanvas], evenOdd: false))

        // 3. Body-layer parts (catalog order).
        appendPartFills(layer: .body, spec: spec, transform: transform, fills: &fills)

        // 4. Ivory eyes (solid fill, never a hole).
        let eyePolygons = FlatGreekFace.eyePolygons(spec: spec, pose: pose)
        fills.append(FlatGreekFill(color: spec.palette.ivory, polygons: eyePolygons, evenOdd: false))

        // 5. Front parts (catalog order).
        appendPartFills(layer: .front, spec: spec, transform: transform, fills: &fills)

        var allPolygons: [[FlatGreekPoint]] = []
        for fill in fills {
            allPolygons.append(contentsOf: fill.polygons)
        }
        let bounds = FlatGreekGeometry.bounds(of: allPolygons)

        return FlatGreekFrame(
            fills: fills,
            eyes: eyePolygons,
            bounds: bounds,
            expression: pose.expression,
            state: pose.state,
            blockIndex: pose.blockIndex
        )
    }

    private static func appendPartFills(
        layer: FlatGreekPartLayer,
        spec: FlatGreekSpec,
        transform: FlatGreekGeometry.BodyTransform,
        fills: inout [FlatGreekFill]
    ) {
        for part in spec.parts where part.layer == layer {
            let anchor = FlatGreekGeometry.anchorPoint(spec: spec, anchor: part.anchor)
            let polygons = FlatGreekGeometry.partPolygons(part: part, anchor: anchor, transform: transform)
            let color: FlatGreekRGB
            switch part.ink {
            case .accent:
                color = spec.palette.accent
            case .ink:
                color = spec.palette.ink
            case .ivory:
                color = spec.palette.ivory
            }
            fills.append(FlatGreekFill(color: color, polygons: polygons, evenOdd: false))
        }
    }

    // MARK: - Convenience frames

    /// Builds the pose for `(spec, state, time)` and renders it. When
    /// `state == .idle` the idle cycle is resolved (block index, state and
    /// expression) inside `pose`.
    public static func frame(spec: FlatGreekSpec, state: FlatGreekState = .idle, time: Double = 0) -> FlatGreekFrame {
        let pose = FlatGreekEngine.pose(spec: spec, state: state, time: time)
        return FlatGreekEngine.render(spec: spec, pose: pose, time: time)
    }

    public static func frame(god: FlatGreekGod, state: FlatGreekState = .idle, time: Double = 0) -> FlatGreekFrame {
        let spec = FlatGreekCatalog.spec(for: god)
        return FlatGreekEngine.frame(spec: spec, state: state, time: time)
    }

    public static func previewFrame(god: FlatGreekGod, state: FlatGreekState = .idle, time: Double = 0.6) -> FlatGreekFrame {
        let spec = FlatGreekCatalog.spec(for: god)
        return FlatGreekEngine.frame(spec: spec, state: state, time: time)
    }
}

// MARK: - Deterministic per-god phases

private struct FlatGreekPhase: Sendable {
    let breath: Double
    let sway: Double
    let bob: Double
    let drift: Double
    let wobble: Double
    let blink: Double
    let stateA: Double
    let stateB: Double
    let stateC: Double

    init(god: FlatGreekGod) {
        let seed = FlatGreekPhase.fnv1a(god.rawValue)
        breath = FlatGreekPhase.unit(seed, 1) * 2 * Double.pi
        sway = FlatGreekPhase.unit(seed, 2) * 2 * Double.pi
        bob = FlatGreekPhase.unit(seed, 3) * 2 * Double.pi
        drift = FlatGreekPhase.unit(seed, 4) * 2 * Double.pi
        wobble = FlatGreekPhase.unit(seed, 5) * 2 * Double.pi
        // Offset within [0.5, 3.0]s of the 4.2s blink period so neither t = 0
        // nor the 0.6s preview still lands inside a blink.
        blink = 0.5 + FlatGreekPhase.unit(seed, 6) * 2.5
        stateA = FlatGreekPhase.unit(seed, 7) * 2 * Double.pi
        stateB = FlatGreekPhase.unit(seed, 8) * 2 * Double.pi
        stateC = FlatGreekPhase.unit(seed, 9) * 2 * Double.pi
    }

    private static func fnv1a(_ string: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in string.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash
    }

    private static func scramble(_ value: UInt32) -> UInt32 {
        var x = value
        x = (x ^ (x >> 16)) &* 0x85EBCA6B
        x = (x ^ (x >> 13)) &* 0xC2B2AE35
        x = x ^ (x >> 16)
        return x
    }

    private static func unit(_ seed: UInt32, _ salt: UInt32) -> Double {
        let mixed = scramble(seed ^ (salt &* 0x9E3779B2))
        return Double(mixed % 10000) / 10000.0
    }

    /// Smooth triangular eyelid closure: 1 -> 0.08 -> 1 over `duration` seconds
    /// every `period` seconds, phase-shifted by `phase`.
    static func blinkFactor(time: Double, phase: Double) -> Double {
        let period = 4.2
        let duration = 0.16
        let t = time.isFinite ? time : 0
        let offset = phase.isFinite ? phase : 0
        var local = (t + offset).truncatingRemainder(dividingBy: period)
        if local < 0 { local += period }
        if local >= duration || !local.isFinite { return 1 }
        let progress = min(1, max(0, local / duration))
        let triangle = progress < 0.5 ? progress * 2 : (1 - progress) * 2
        return 1 - 0.92 * triangle
    }
}
