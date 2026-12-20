import Foundation

// MARK: - Flat Greek Engine (v2)
//
// Turns a `FlatGreekSpec` + `FlatGreekPose` into a `FlatGreekFrame`:
//   1. builds the rig geometry in body units (back accents, clay lobes with
//      crescent shadows, front accents, ivory eyes),
//   2. auto-fits the rest silhouette (lean applied) into a 448pt box on the
//      512x512 canvas,
//   3. applies the pose transform (scale -> rotate(lean + pose rotation) ->
//      translate) and maps to canvas coordinates (+y down).
//
// `pose(spec:state:time:)` produces the deterministic animation pose for the
// 13 states. Every channel is a periodic function of time plus a per-god
// phase offset: no randomness, no global mutable state.

public enum FlatGreekEngine {

    public static let canvasSize: Double = 512
    /// Side of the fitted rest silhouette box, centered on the canvas.
    public static let fitSize: Double = 448
    public static let fitCenterX: Double = 256
    public static let fitCenterY: Double = 256

    static let bevel = FlatGreekPoint(x: 0.030, y: -0.034)
    static let crownPivot = FlatGreekPoint(x: 0, y: 0.55)

    // MARK: - Public API

    /// Deterministic still used by pickers and Reduce Motion.
    public static func previewFrame(
        god: FlatGreekGod,
        state: FlatGreekState,
        time: Double = 0.6
    ) -> FlatGreekFrame {
        let spec = FlatGreekCatalog.spec(for: god)
        return frame(spec: spec, state: state, time: time)
    }

    /// Pose for `state` at `time` (deterministic, periodic).
    public static func pose(
        spec: FlatGreekSpec,
        state: FlatGreekState,
        time: Double
    ) -> FlatGreekPose {
        let phase = phaseOffset(for: spec.god)
        let t = time + phase
        if state == .idle {
            return idleCyclePose(spec: spec, time: t, phase: phase)
        }
        return behaviorPose(spec: spec, state: state, t: t, phase: phase)
    }

    /// Convenience: pose + render with the idle cycle applied for `.idle`.
    public static func frame(
        spec: FlatGreekSpec,
        state: FlatGreekState,
        time: Double
    ) -> FlatGreekFrame {
        let p = pose(spec: spec, state: state, time: time)
        return render(spec: spec, pose: p, time: time)
    }

    /// Renders a frame for an explicit pose (used for cross-state morphs).
    public static func render(
        spec: FlatGreekSpec,
        pose: FlatGreekPose,
        time: Double
    ) -> FlatGreekFrame {
        _ = time
        let fit = restFit(spec: spec)
        let rig = buildRigGeometry(spec: spec, pose: pose)

        let leanRot = spec.leanDegrees + pose.rotationDegrees
        let poseM = FlatGreekRig.Affine.multiply(
            FlatGreekRig.Affine.translate(pose.translation.x, pose.translation.y),
            FlatGreekRig.Affine.multiply(
                FlatGreekRig.Affine.rotate(degrees: leanRot),
                FlatGreekRig.Affine.scale(pose.scaleX, pose.scaleY)
            )
        )
        let canvasM = FlatGreekRig.Affine.multiply(fit.toCanvas, poseM)

        var fills: [FlatGreekFill] = []
        fills.reserveCapacity(rig.fills.count)
        for fill in rig.fills {
            let polys = fill.polygons.map { poly in
                poly.map { canvasM.apply($0) }
            }
            fills.append(FlatGreekFill(color: fill.color, polygons: polys, evenOdd: fill.evenOdd))
        }
        let eyePolygons = rig.eyes.map { poly in
            poly.map { canvasM.apply($0) }
        }
        let allPolys = fills.flatMap { $0.polygons }
        let bounds = FlatGreekRect(polygons: allPolys) ?? .zero
        return FlatGreekFrame(
            fills: fills,
            eyes: eyePolygons,
            bounds: bounds,
            expression: pose.expression,
            state: pose.state,
            blockIndex: pose.blockIndex
        )
    }

    // MARK: - Rig geometry

    struct RigGeometry {
        var fills: [FlatGreekFill]
        var eyes: [[FlatGreekPoint]]
    }

    /// Builds all fills in rig coordinates (+x right, +y up), before fit.
    static func buildRigGeometry(spec: FlatGreekSpec, pose: FlatGreekPose) -> RigGeometry {
        let colors = FlatGreekRig.deriveColors(spec.palette)
        // Eyes, clay body and key light are coupled: the pair's total
        // displacement (`look`) warps the body after it and swings the light.
        let look = FlatGreekFace.eyeDisplacement(
            gazeX: pose.gaze.x, gazeY: pose.gaze.y,
            dx: pose.faceOffset.x, dy: pose.faceOffset.y
        )
        let lightAngle = lightAngleDegrees(pose: pose, look: look)
        let light = FlatGreekRig.keyLight(swingDegrees: lightAngle)
        let gain = FlatGreekRig.clamp(pose.lightGain, 0.70, 1.35)
        let bevelTurn = FlatGreekRig.rotatedVector(bevel, degrees: lightAngle)
        let bevelVec = FlatGreekPoint(x: bevelTurn.x * gain, y: bevelTurn.y * gain)
        var fills: [FlatGreekFill] = []
        fills.reserveCapacity(spec.lobes.count * 3 + spec.parts.count * 2 + 8)
        var eyes: [[FlatGreekPoint]] = []

        // 1. Back accents (behind the body: feathers, wings, curls, crystals…)
        for part in spec.parts where part.layer == .back {
            emitPart(part, colors: colors, pose: pose, look: look, bevel: bevelVec, into: &fills)
        }

        // 2. Clay lobes, back to front: base ellipse + lit rim highlight +
        //    crescent shadow. Lobes are warped so the clay leans after the
        //    eyes; the highlight and shadow both re-aim with the swinging
        //    key light, and the shadow thickens/thins with `lightGain`.
        for lobe in spec.lobes {
            let base = FlatGreekRig.ellipse(
                cx: lobe.x, cy: lobe.y, rx: lobe.rx, ry: lobe.ry,
                rotationDegrees: lobe.rotationDegrees, segments: 56
            )
            fills.append(FlatGreekFill(color: colors.body, polygon: warpedPolygon(base, look: look)))
            if lobe.shade > 0 {
                let highlight = highlightPolygon(for: lobe, light: light, gain: gain)
                fills.append(FlatGreekFill(color: colors.light, polygon: warpedPolygon(highlight, look: look)))
                let shadow = shadowPolygon(for: lobe, light: light, gain: gain)
                fills.append(FlatGreekFill(color: colors.shade, polygon: warpedPolygon(shadow, look: look)))
            }
        }

        // 3. Front accents (wreaths, bands, flames, grapes, pomegranate…)
        for part in spec.parts where part.layer == .front {
            emitPart(part, colors: colors, pose: pose, look: look, bevel: bevelVec, into: &fills)
        }

        // 4. Eyes: always solid ivory, drawn last, never holes. Subtract the
        //    god's resting lean from the pair tilt so the eye slots stay
        //    level on screen while the body leans; pose.eyeTilt/pose
        //    rotation still tilt them during animation.
        let eyePolys = FlatGreekFace.eyePolygons(
            face: spec.face,
            expression: pose.expression,
            gazeX: pose.gaze.x,
            gazeY: pose.gaze.y,
            openLeft: pose.eyeOpenLeft,
            openRight: pose.eyeOpenRight,
            eyeScale: pose.eyeScale,
            tiltDelta: pose.eyeTilt - spec.leanDegrees,
            gapScale: pose.eyeGapScale,
            rollDelta: pose.eyeRoll,
            dx: pose.faceOffset.x,
            dy: pose.faceOffset.y
        )
        for poly in eyePolys {
            fills.append(FlatGreekFill(color: colors.ivory, polygon: poly))
            eyes.append(poly)
        }
        return RigGeometry(fills: fills, eyes: eyes)
    }

    private static func emitPart(
        _ part: FlatGreekRigPart,
        colors: FlatGreekColors,
        pose: FlatGreekPose,
        look: FlatGreekPoint,
        bevel: FlatGreekPoint,
        into fills: inout [FlatGreekFill]
    ) {
        let resolvedBase: FlatGreekRGB
        let resolvedShade: FlatGreekRGB
        switch part.ink {
        case .accent:
            resolvedBase = colors.accent
            resolvedShade = colors.accentShade
        case .accentLight:
            resolvedBase = colors.accentLight
            resolvedShade = colors.accentShade
        case .accentShade:
            resolvedBase = colors.accentShade
            resolvedShade = colors.accentShade
        case .body:
            resolvedBase = colors.body
            resolvedShade = colors.shade
        case .bodyLight:
            resolvedBase = colors.bodyLight
            resolvedShade = colors.shade
        }

        let sway = pose.partSway * part.swing
        var polys = part.polygons
        if abs(sway) > 1e-9 {
            polys = polys.map { poly in
                poly.map { $0.rotated(around: crownPivot, degrees: sway) }
            }
        }
        if part.extrude {
            let beveled = polys.map { poly in
                warpedPolygon(
                    poly.map { FlatGreekPoint(x: $0.x + bevel.x, y: $0.y + bevel.y) },
                    look: look
                )
            }
            fills.append(FlatGreekFill(color: resolvedShade, polygons: beveled))
        }
        fills.append(FlatGreekFill(color: resolvedBase, polygons: polys.map { warpedPolygon($0, look: look) }))
    }

    // MARK: - Gaze follow & swinging key light

    /// Fraction of the eye-pair displacement that the clay body follows at rig
    /// height `y`: nearly planted at the base (0.06), rising smoothly to ~0.40
    /// at the crown so the mass leans after the look while the eyes stay free
    /// to slide across the face.
    static func followFactor(y: Double) -> Double {
        let t = FlatGreekRig.clamp((y + 0.90) / 1.55, 0, 1)
        return 0.06 + 0.34 * FlatGreekRig.smoothstep(t)
    }

    static func warped(_ p: FlatGreekPoint, look: FlatGreekPoint) -> FlatGreekPoint {
        let k = followFactor(y: p.y)
        return FlatGreekPoint(x: p.x + look.x * k, y: p.y + look.y * k)
    }

    static func warpedPolygon(_ poly: [FlatGreekPoint], look: FlatGreekPoint) -> [FlatGreekPoint] {
        poly.map { warped($0, look: look) }
    }

    /// Crescent shadow for a lobe, thickened or thinned by the key-light
    /// strength (gain is clamped by the caller to 0.70…1.35).
    static func shadowPolygon(for lobe: FlatGreekLobe, light: FlatGreekPoint, gain: Double) -> [FlatGreekPoint] {
        var shaded = lobe
        shaded.shade = FlatGreekRig.clamp(lobe.shade * gain, 0.08, 0.52)
        return FlatGreekRig.shadePolygon(for: shaded, light: light)
    }

    /// Hard-edged rim highlight on the side facing the key light: the mirror
    /// of the shadow crescent, using the `light` palette tone (the same tone
    /// the anatomy swatches list). Built from the same crescent solver with a
    /// tighter inner ellipse (0.972) so it stays a slim lit edge, and it thins
    /// slightly as the light rakes harder (`gain` up) so light and shadow
    /// trade emphasis while the source moves.
    static func highlightPolygon(for lobe: FlatGreekLobe, light: FlatGreekPoint, gain: Double) -> [FlatGreekPoint] {
        let thickness = FlatGreekRig.clamp(lobe.shade * 0.30, 0.04, 0.10)
            * FlatGreekRig.clamp(1.55 - 0.55 * gain, 0.60, 1.30)
        var lit = lobe
        lit.shade = thickness
        return FlatGreekRig.shadePolygon(
            for: lit,
            light: FlatGreekPoint(x: -light.x, y: -light.y),
            innerScale: 0.972
        )
    }

    /// Rig-space key-light orbit: the explicit pose `lightSwing` plus the
    /// gaze-driven sweep, counter-rotated against pose tilt so the light
    /// reads screen-fixed while the body turns under it.
    static func lightAngleDegrees(pose: FlatGreekPose, look: FlatGreekPoint) -> Double {
        let swing = pose.lightSwing + 90 * look.x - 52 * look.y - pose.rotationDegrees
        return FlatGreekRig.clamp(swing, -48, 48)
    }

    // MARK: - Auto-fit

    struct Fit {
        /// Canvas transform for rig-space points at rest.
        let toCanvas: FlatGreekRig.Affine
        let scale: Double
        let restBox: FlatGreekRect
    }

    static func restFit(spec: FlatGreekSpec) -> Fit {
        let restPose = FlatGreekPose(
            state: .idle,
            expression: spec.restingExpression
        )
        let rig = buildRigGeometry(spec: spec, pose: restPose)
        let leanM = FlatGreekRig.Affine.rotate(degrees: spec.leanDegrees)

        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for fill in rig.fills {
            for poly in fill.polygons {
                for p in poly {
                    let q = leanM.apply(p)
                    if q.x < minX { minX = q.x }
                    if q.x > maxX { maxX = q.x }
                    if q.y < minY { minY = q.y }
                    if q.y > maxY { maxY = q.y }
                }
            }
        }
        guard minX.isFinite, maxX > minX, maxY > minY else {
            return Fit(
                toCanvas: FlatGreekRig.Affine(a: 1, b: 0, c: 0, d: -1, e: 256, f: 256),
                scale: 1,
                restBox: FlatGreekRect(minX: -1, minY: -1, maxX: 1, maxY: 1)
            )
        }
        let width = maxX - minX
        let height = maxY - minY
        let s = min(fitSize / width, fitSize / height)
        let bcx = (minX + maxX) * 0.5
        let bcy = (minY + maxY) * 0.5
        let toCanvas = FlatGreekRig.Affine(
            a: s, b: 0,
            c: 0, d: -s,
            e: fitCenterX - s * bcx,
            f: fitCenterY + s * bcy
        )
        return Fit(
            toCanvas: toCanvas,
            scale: s,
            restBox: FlatGreekRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
        )
    }

    // MARK: - Animation helpers

    static func positiveMod(_ value: Double, _ period: Double) -> Double {
        guard period > 1e-9 else { return 0 }
        let r = value.truncatingRemainder(dividingBy: period)
        return r < 0 ? r + period : r
    }

    static let twoPi = 2 * Double.pi

    static func phaseOffset(for god: FlatGreekGod) -> Double {
        let idx = FlatGreekGod.allCases.firstIndex(of: god) ?? 0
        return Double(idx) * 0.37
    }

    /// Periodic eye blink factor following the reference Grok timing: snap
    /// shut (smoothstep ramp over 0.0795s) to 0.10 openness, hold for
    /// 0.0708s, then reopen over 0.1097s with the official +6% overshoot
    /// (`openOvershoot`) settling back to 1. Total window 0.26s.
    static func blinkFactor(time: Double, phase: Double, period: Double = 3.4, window: Double = 0.26) -> Double {
        let s = positiveMod(time + phase * 1.7, period)
        guard s < window else { return 1 }
        let closed = 0.10
        // Official phaseWindow(isBlink: true, duration: 0.26): u1 = 0.3056,
        // u2 = 0.5780 of the window → close ramp 79.5ms, hold 70.8ms,
        // reopen 109.7ms.
        let closeEnd = window * 0.3056
        let holdEnd = window * 0.5780
        if s < closeEnd {
            let u = s / max(1e-9, closeEnd)
            return 1 - (1 - closed) * FlatGreekRig.smoothstep(u)
        }
        if s < holdEnd { return closed }
        let u = (s - holdEnd) / max(1e-9, window - holdEnd)
        let overshoot: Double
        if u < 0.7 {
            let n = u / 0.7
            overshoot = (1 - (1 - n) * (1 - n)) * 1.06
        } else {
            overshoot = 1.06 + (1 - 1.06) * FlatGreekRig.smoothstep((u - 0.7) / 0.3)
        }
        return closed + (1 - closed) * overshoot
    }

    /// Idle cycle: walks `spec.cycle` blocks by time, returning a pose whose
    /// state stays `.idle` with `blockIndex` set to the active block.
    static func idleCyclePose(spec: FlatGreekSpec, time: Double, phase: Double) -> FlatGreekPose {
        let blocks = spec.cycle
        let total = blocks.reduce(0) { $0 + max(0.05, $1.duration) }
        guard total > 0 else { return idleBasePose(spec: spec, t: time, phase: phase, blockIndex: nil) }
        let u = positiveMod(time, total)
        var acc = 0.0
        for (idx, block) in blocks.enumerated() {
            let d = max(0.05, block.duration)
            if u < acc + d {
                if block.state == .idle {
                    return idleBasePose(spec: spec, t: time, phase: phase, blockIndex: idx)
                }
                var p = behaviorPose(spec: spec, state: block.state, t: time, phase: phase)
                p.state = .idle
                p.blockIndex = idx
                return p
            }
            acc += d
        }
        return idleBasePose(spec: spec, t: time, phase: phase, blockIndex: blocks.count - 1)
    }

    /// Gentle resting pose used inside the idle cycle: breathing, slow sway
    /// of the crown accents, eyes sliding across the face (body and light
    /// follow the look) and auto-blinks.
    static func idleBasePose(spec: FlatGreekSpec, t: Double, phase: Double, blockIndex: Int?) -> FlatGreekPose {
        let breath = sin(twoPi * t / 3.6)
        let sway = sin(twoPi * t / 7.2)
        let blink = blinkFactor(time: t, phase: phase)
        let gazeX = 0.26 + 0.34 * sin(twoPi * t / 5.6)
        let gazeY = 0.16 + 0.16 * sin(twoPi * t / 4.6 + 0.8)
        let lightSwing = 25 * sin(twoPi * t / 6.8 + 0.3)
        let lightGain = 1 + 0.16 * sin(twoPi * t / 4.9 + 1.1)
        return FlatGreekPose(
            state: .idle,
            expression: spec.restingExpression,
            rotationDegrees: 1.6 * sway,
            scaleX: 1 - 0.012 * breath,
            scaleY: 1 + 0.022 * breath,
            translation: FlatGreekPoint(x: 0, y: 0.016 * sin(twoPi * t / 3.6 + 0.5)),
            eyeOpenLeft: blink,
            eyeOpenRight: blink,
            eyeScale: 1,
            gaze: FlatGreekPoint(x: gazeX, y: gazeY),
            eyeTilt: 0.6 * sin(twoPi * t / 5.6),
            eyeGapScale: 1,
            eyeRoll: 0,
            faceOffset: FlatGreekPoint(
                x: 0.030 * sin(twoPi * t / 8.4 + 0.4),
                y: 0.012 * sin(twoPi * t / 6.8 + 0.9)
            ),
            partSway: 2.2 * sin(twoPi * t / 3.6 - 0.6),
            lightSwing: lightSwing,
            lightGain: lightGain,
            blockIndex: blockIndex
        )
    }

    /// Animates a non-idle state at phase-shifted local time `t`.
    static func behaviorPose(
        spec: FlatGreekSpec,
        state: FlatGreekState,
        t: Double,
        phase: Double
    ) -> FlatGreekPose {
        let blink = blinkFactor(time: t, phase: phase)
        switch state {
        case .idle:
            return idleBasePose(spec: spec, t: t, phase: phase, blockIndex: nil)

        case .thinking:
            // Pondering: slow lean, eyes drifting up-right, head tilting.
            let gazeX = 0.48 + 0.12 * sin(twoPi * t / 2.8)
            let gazeY = 0.52 + 0.08 * sin(twoPi * t / 3.4 + 0.6)
            return FlatGreekPose(
                state: .thinking,
                expression: .attentive,
                rotationDegrees: -2.0 + 3.0 * sin(twoPi * t / 3.2),
                scaleX: 1 - 0.008 * sin(twoPi * t / 3.2),
                scaleY: 1 + 0.014 * sin(twoPi * t / 3.2),
                translation: FlatGreekPoint(x: 0, y: 0.018 * sin(twoPi * t / 2.4 + 0.4)),
                eyeOpenLeft: blink,
                eyeOpenRight: blink,
                eyeScale: 1.02,
                gaze: FlatGreekPoint(x: gazeX, y: gazeY),
                eyeTilt: 2.0 + 1.4 * sin(twoPi * t / 3.2),
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(
                    x: 0.018 * sin(twoPi * t / 4.4 + 0.4),
                    y: 0.016 * sin(twoPi * t / 3.6)
                ),
                partSway: 1.8 * sin(twoPi * t / 3.2 - 0.7),
                lightSwing: 18 * sin(twoPi * t / 3.6 + 0.2),
                lightGain: 1 + 0.10 * sin(twoPi * t / 4.2 + 0.7)
            )

        case .working:
            // Focused rhythmic pump, eyes scanning down across the task.
            let beat = sin(twoPi * t * 2.2)
            let scan = sin(twoPi * t / 2.4 + 0.3)
            return FlatGreekPose(
                state: .working,
                expression: .attentive,
                rotationDegrees: -1.8 + 1.2 * sin(twoPi * t * 1.1),
                scaleX: 1 + 0.020 * beat,
                scaleY: 1 - 0.020 * beat,
                translation: FlatGreekPoint(x: 0, y: 0.012 * sin(twoPi * t * 2.2 + 0.6)),
                eyeOpenLeft: blinkFactor(time: t, phase: phase, period: 4.6),
                eyeOpenRight: blinkFactor(time: t, phase: phase, period: 4.6),
                eyeScale: 0.99,
                gaze: FlatGreekPoint(x: 0.02 + 0.26 * scan, y: -0.20 + 0.04 * sin(twoPi * t / 1.8)),
                eyeTilt: -1.5,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(x: 0.022 * scan, y: 0),
                partSway: 1.6 * sin(twoPi * t * 1.1 - 0.5),
                lightSwing: 16 * sin(twoPi * t * 1.1 + 0.4),
                lightGain: 1 + 0.12 * beat
            )

        case .streaming:
            // Energetic output: quick bounce, wide excited eyes up-right.
            let beat = sin(twoPi * t * 2.0)
            return FlatGreekPose(
                state: .streaming,
                expression: .excited,
                rotationDegrees: -3.0 + 2.4 * sin(twoPi * t * 1.0),
                scaleX: 1 - 0.016 * beat,
                scaleY: 1 + 0.030 * beat,
                translation: FlatGreekPoint(x: 0, y: 0.028 * beat),
                eyeOpenLeft: 1,
                eyeOpenRight: 1,
                eyeScale: 1.03 + 0.02 * sin(twoPi * t * 1.0),
                gaze: FlatGreekPoint(x: 0.16, y: 0.40 + 0.04 * sin(twoPi * t * 1.0)),
                eyeTilt: 1.0,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(
                    x: 0.020 * sin(twoPi * t * 2.0),
                    y: 0.008 * cos(twoPi * t * 2.0)
                ),
                partSway: 3.6 * sin(twoPi * t * 2.0 - 0.7),
                lightSwing: 22 * sin(twoPi * t * 1.0 - 0.5),
                lightGain: 1 + 0.14 * beat
            )

        case .waiting:
            // Patient look-around: eyes sweep left and right across the face,
            // dragging the body lean and light with them; relaxed blinks.
            let scan = sin(twoPi * t / 3.6)
            let sway = sin(twoPi * t / 4.8)
            return FlatGreekPose(
                state: .waiting,
                expression: .attentive,
                rotationDegrees: 1.4 * sway,
                scaleX: 1 - 0.008 * sin(twoPi * t / 3.0),
                scaleY: 1 + 0.014 * sin(twoPi * t / 3.0),
                translation: FlatGreekPoint(x: 0, y: 0.010 * sin(twoPi * t / 3.0 + 0.4)),
                eyeOpenLeft: blinkFactor(time: t, phase: phase, period: 2.4),
                eyeOpenRight: blinkFactor(time: t, phase: phase, period: 2.4),
                eyeScale: 1.0,
                gaze: FlatGreekPoint(x: 0.44 * scan, y: 0.08),
                eyeTilt: 1.2 * sway,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(
                    x: 0.045 * sin(twoPi * t / 3.6 - 0.45),
                    y: 0.010 * sin(twoPi * t / 1.8)
                ),
                partSway: 1.8 * sin(twoPi * t / 4.8 - 0.6),
                lightSwing: 18 * sin(twoPi * t / 4.8 + 0.7),
                lightGain: 1 + 0.10 * sin(twoPi * t / 3.2 + 0.2)
            )

        case .happy:
            // Cheerful squash-and-stretch bounce with ∩ smile eyes.
            let beat = sin(twoPi * t * 1.25)
            return FlatGreekPose(
                state: .happy,
                expression: .happy,
                rotationDegrees: -2.5 + 2.0 * sin(twoPi * t * 0.625),
                scaleX: 1 - 0.020 * beat,
                scaleY: 1 + 0.036 * beat,
                translation: FlatGreekPoint(x: 0, y: 0.030 * beat),
                eyeOpenLeft: 1,
                eyeOpenRight: 1,
                eyeScale: 1.02,
                gaze: FlatGreekPoint(x: 0.15 + 0.05 * sin(twoPi * t * 0.625), y: 0.24),
                eyeTilt: 0,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(x: 0.025 * sin(twoPi * t * 0.625), y: 0),
                partSway: 4.0 * sin(twoPi * t * 1.25 - 0.8),
                lightSwing: 20 * sin(twoPi * t * 1.25 - 0.6),
                lightGain: 1 + 0.12 * beat
            )

        case .celebrate:
            // Victory hop: stretch on the way up, squash on landing, wiggle.
            let beat = sin(twoPi * t * 1.25)
            let hop = max(0, beat)
            return FlatGreekPose(
                state: .celebrate,
                expression: .laughing,
                rotationDegrees: 3.5 * sin(twoPi * t * 0.625),
                scaleX: 1 - 0.035 * beat,
                scaleY: 1 + 0.060 * beat,
                translation: FlatGreekPoint(x: 0, y: 0.055 * hop),
                eyeOpenLeft: 1,
                eyeOpenRight: 1,
                eyeScale: 1.03,
                gaze: FlatGreekPoint(x: 0.05, y: 0.32),
                eyeTilt: 0,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(x: 0.032 * beat, y: 0),
                partSway: 6.0 * sin(twoPi * t * 1.25 - 0.9),
                lightSwing: 26 * sin(twoPi * t * 1.25 - 0.7),
                lightGain: 1 + 0.16 * beat
            )

        case .sleeping:
            // Slow deep breathing, drooping lean, ∪ sleepy arcs.
            let breath = sin(twoPi * t / 3.6)
            return FlatGreekPose(
                state: .sleeping,
                expression: .sleepy,
                rotationDegrees: 4.5 + 1.2 * sin(twoPi * t / 3.6 - 0.4),
                scaleX: 1 + 0.020 * breath,
                scaleY: 0.955 + 0.032 * breath,
                translation: FlatGreekPoint(x: 0, y: -0.026 + 0.014 * breath),
                eyeOpenLeft: 1,
                eyeOpenRight: 1,
                eyeScale: 1.0,
                gaze: FlatGreekPoint(x: 0.05 * sin(twoPi * t / 5.0), y: -0.35),
                eyeTilt: 0,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: .zero,
                partSway: 1.8 * sin(twoPi * t / 3.6 - 0.9),
                lightSwing: 10 * sin(twoPi * t / 5.2 + 0.3),
                lightGain: 1 + 0.09 * sin(twoPi * t / 3.6 + 0.5)
            )

        case .wink:
            // Playful wink: right eye closed (with a rare peeking pulse).
            let beat = sin(twoPi * t * 1.5)
            let peek = pow(max(0, sin(twoPi * t / 1.6)), 16)
            return FlatGreekPose(
                state: .wink,
                expression: .neutral,
                rotationDegrees: -3.0 + 2.5 * sin(twoPi * t * 1.5),
                scaleX: 1 - 0.014 * beat,
                scaleY: 1 + 0.026 * beat,
                translation: FlatGreekPoint(x: 0, y: 0.020 * abs(beat)),
                eyeOpenLeft: 1.05,
                eyeOpenRight: 0.14 + 0.45 * peek,
                eyeScale: 1.0,
                gaze: FlatGreekPoint(x: 0.30 + 0.10 * sin(twoPi * t * 1.5), y: 0.16),
                eyeTilt: 0,
                eyeGapScale: 1,
                eyeRoll: 0,
                faceOffset: .zero,
                partSway: 2.6 * sin(twoPi * t * 1.5 - 0.7),
                lightSwing: 18 * sin(twoPi * t * 1.5 - 0.5),
                lightGain: 1 + 0.10 * beat
            )

        case .curious:
            // Inquisitive head tilt with an upward sideways look.
            let tilt = sin(twoPi * t / 2.4)
            return FlatGreekPose(
                state: .curious,
                expression: .curious,
                rotationDegrees: 5.5 + 2.5 * tilt,
                scaleX: 1.0,
                scaleY: 1.01 + 0.010 * sin(twoPi * t / 1.6),
                translation: FlatGreekPoint(x: 0.012 * tilt, y: 0.014 * sin(twoPi * t / 1.6)),
                eyeOpenLeft: blinkFactor(time: t, phase: phase, period: 3.2),
                eyeOpenRight: blinkFactor(time: t, phase: phase, period: 3.2),
                eyeScale: 1.02,
                gaze: FlatGreekPoint(x: 0.42 + 0.06 * tilt, y: 0.32),
                eyeTilt: 2.0,
                eyeGapScale: 1.0,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(
                    x: 0.025 * tilt,
                    y: 0.008 * sin(twoPi * t / 1.6)
                ),
                partSway: 2.4 * sin(twoPi * t / 2.4 - 0.6),
                lightSwing: 16 * sin(twoPi * t / 2.4 - 0.4),
                lightGain: 1 + 0.10 * sin(twoPi * t / 1.6 + 0.3)
            )

        case .surprised:
            // Startled pop: puff up, jitter, wide eyes.
            let pulse = sin(twoPi * t / 1.2)
            let jitter = sin(twoPi * t * 4.0)
            return FlatGreekPose(
                state: .surprised,
                expression: .surprised,
                rotationDegrees: 0.8 * jitter,
                scaleX: 1.035 + 0.020 * pulse,
                scaleY: 1.045 + 0.020 * pulse,
                translation: FlatGreekPoint(x: 0, y: 0.036 + 0.022 * sin(twoPi * t / 0.8)),
                eyeOpenLeft: 1.04,
                eyeOpenRight: 1.04,
                eyeScale: 1.07 + 0.04 * sin(twoPi * t / 1.2),
                gaze: FlatGreekPoint(x: 0.05 + 0.12 * sin(twoPi * t / 1.0), y: 0.30),
                eyeTilt: 0,
                eyeGapScale: 1.03,
                eyeRoll: 0,
                faceOffset: .zero,
                partSway: 4.6 * sin(twoPi * t * 2.0 - 0.5),
                lightSwing: 12 * sin(twoPi * t / 0.8 + 0.5),
                lightGain: 1 + 0.13 * pulse
            )

        case .confused:
            // Puzzled: head tilts left and right, uneven eyes scan sideways.
            let tilt = sin(twoPi * t / 2.8)
            return FlatGreekPose(
                state: .confused,
                expression: .confused,
                rotationDegrees: 4.5 * tilt,
                scaleX: 1.0,
                scaleY: 1.0 + 0.010 * sin(twoPi * t / 2.8 + 0.7),
                translation: FlatGreekPoint(x: 0.022 * tilt, y: 0.010 * sin(twoPi * t / 1.4)),
                eyeOpenLeft: blinkFactor(time: t, phase: phase, period: 3.0),
                eyeOpenRight: blinkFactor(time: t, phase: phase, period: 3.0),
                eyeScale: 1.0,
                gaze: FlatGreekPoint(x: 0.42 * tilt + 0.04, y: 0.06),
                eyeTilt: 1.6 * sin(twoPi * t / 2.8 + 0.5),
                eyeGapScale: 1.0,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(
                    x: 0.050 * tilt,
                    y: 0.008 * sin(twoPi * t / 1.4)
                ),
                partSway: 2.0 * sin(twoPi * t / 2.8 - 0.8),
                lightSwing: 18 * sin(twoPi * t / 2.8 - 0.2),
                lightGain: 1 + 0.09 * sin(twoPi * t / 1.4 + 0.6)
            )

        case .sad:
            // Drooping sigh: slumped lean, downcast gaze, slow sway.
            let sigh = sin(twoPi * t / 4.0)
            return FlatGreekPose(
                state: .sad,
                expression: .sad,
                rotationDegrees: 4.0 + 1.2 * sigh,
                scaleX: 1.015,
                scaleY: 0.965 + 0.010 * sigh,
                translation: FlatGreekPoint(x: 0, y: -0.045 + 0.012 * sigh),
                eyeOpenLeft: blinkFactor(time: t, phase: phase, period: 4.4),
                eyeOpenRight: blinkFactor(time: t, phase: phase, period: 4.4),
                eyeScale: 0.98,
                gaze: FlatGreekPoint(x: 0.04 * sin(twoPi * t / 4.0), y: -0.35),
                eyeTilt: -2.0,
                eyeGapScale: 1.0,
                eyeRoll: 0,
                faceOffset: FlatGreekPoint(x: 0, y: -0.012),
                partSway: 1.6 * sin(twoPi * t / 4.0 - 1.0),
                lightSwing: 10 * sin(twoPi * t / 4.0 + 0.6),
                lightGain: 1 + 0.07 * sigh
            )
        }
    }
}
