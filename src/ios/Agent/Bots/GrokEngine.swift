//
//  GrokEngine.swift
//  Psyche - Original Grok Bot avatar runtime and frame renderer.
//
//  Wires the ported reference kits into one pipeline:
//    OlympusRuntime (official 53 states / 28 motion clips / springs)
//      -> GrokShapeKit  (25 official body silhouettes)
//      -> GrokFaceKit   (official eye projection + expression machine)
//      -> GrokDecorKit  (13 official morph decor compositions)
//      -> GrokFrame     (flat single-ink fills, cutout eyes, 512x512)
//
//  The controller owns the official morph behavior (amount / swap springs,
//  outgoing-kind crossfade, progress/gather shot pause) on top of the shared
//  runtime. Foundation only: the standalone CI checks compile this file
//  without SwiftUI.
//

import Foundation

// MARK: - Render frame

struct GrokRenderPoint: Equatable, Sendable {
    var x: Double
    var y: Double
}

/// One flat fill. Multiple polygons share the fill (and its opacity / even-odd
/// rule) so cutout eyes can be punched straight out of the body silhouette.
struct GrokRenderFill: Equatable, Sendable {
    var color: GrokRGB
    var opacity: Double
    var evenOdd: Bool
    var polygons: [[GrokRenderPoint]]
}

struct GrokFrame: Equatable, Sendable {
    var fills: [GrokRenderFill]

    static let empty = GrokFrame(fills: [])
}

// MARK: - Morph snapshot

struct GrokMorphSnapshot: Equatable, Sendable {
    var amount: Double = 0
    var swap: Double = 1
    var kind: GrokMorphKind?
    var outgoing: GrokMorphKind?
    var stateTime: Double = 0
    var shotTime: Double = 0
    var outgoingStateTime: Double = 0
    var outgoingShotTime: Double = 0

    /// The official player keeps rendering the morph model while its amount
    /// is visible; below ~0.0005 the base body/face path is pixel-identical.
    var isActive: Bool { kind != nil && amount > 0.0005 }
}

// MARK: - Controller

/// Owns one avatar's official runtime plus the morph crossfade behavior that
/// the shared `OlympusRuntime` does not track (outgoing kind, swap spring,
/// progress/gather shot pause). Every mutation is driven by absolute time so
/// previews, checks and `TimelineView` sampling stay deterministic.
final class GrokAvatarController {
    let identity: GrokAvatarIdentity
    var displaySize: Double
    let reducedMotion: Bool
    private(set) var currentTime: Double

    private let runtime: OlympusRuntime
    private var face: GrokFaceState

    private var lastSeenStateName: String = ""
    private var lastExpressionTarget: String = "neutral"
    private var targetRecipe: String?
    private var targetKind: GrokMorphKind?
    private var currentKind: GrokMorphKind?
    private var currentKindStartedAt: Double = 0
    private var currentShotStartedAt: Double = 0
    private var outgoingKind: GrokMorphKind?
    private var outgoingKindStartedAt: Double = 0
    private var outgoingShotStartedAt: Double = 0
    private var shotHidden = false
    private var shotHiddenAt: Double = 0
    private var shotActiveStartedAt: Double = 0
    private var amountSpring = GrokSpring(0)
    private var swapSpring = GrokSpring(1, target: 1)
    private var lastOverrideShape: GrokShape?

    init(
        identity: GrokAvatarIdentity,
        stateName: String = "idle",
        at time: Double = 0,
        displaySize: Double = 512,
        reducedMotion: Bool = false
    ) {
        self.identity = identity
        self.displaySize = displaySize
        self.reducedMotion = reducedMotion
        let initialTime = time.isFinite ? time : 0
        self.currentTime = initialTime
        let rt = OlympusRuntime(
            state: stateName,
            at: initialTime,
            ambientBlinkEnabled: false
        )
        self.runtime = rt
        let expression = GrokFaceKit.canonicalExpression(rt.currentExpression.rawValue)
        self.face = GrokFaceState(expression: expression, at: initialTime)
        self.lastSeenStateName = rt.stateName
        self.lastExpressionTarget = expression
        if let raw = rt.pose.body,
           raw == "clover" || raw == "cloud",
           let shape = GrokShape(rawValue: raw) {
            self.lastOverrideShape = shape
        }
        // Seed the morph planner with the initial state (thinking starts with
        // amount target 1 at t = 0, progress/gather start their shot clock).
        updateMorphTarget(at: initialTime)
    }

    // MARK: State control

    func setState(_ name: String, at time: Double) {
        guard OlympusStates.state(name) != nil else { return }
        let t = max(time, currentTime)
        runtime.setState(name, at: t)
        lastSeenStateName = runtime.stateName
        updateMorphTarget(at: t)
        syncExpression(at: t)
    }

    func setCompact(_ compact: Bool) {
        runtime.setCompact(compact)
    }

    func look(x: Double, y: Double) {
        runtime.look(OlympusVec2(x: x, y: y))
    }

    func poke(at time: Double) {
        runtime.poke(at: max(time, currentTime))
    }

    func spin(at time: Double) {
        runtime.spin(at: max(time, currentTime))
    }

    // MARK: Advance

    /// Advances the simulation to an absolute time (seconds). Spring work is
    /// capped at 0.1s per call like the official `maxAdvance`; the underlying
    /// scheduler still follows absolute time so clips resync after a stall.
    func advance(to time: Double) {
        guard time.isFinite else { return }
        let t = max(time, currentTime)
        let stepDt = min(max(t - currentTime, 0), 0.1)

        runtime.advance(to: t)
        lastSeenStateName = runtime.stateName
        updateMorphTarget(at: t)

        if let raw = runtime.pose.body,
           raw == "clover" || raw == "cloud",
           let shape = GrokShape(rawValue: raw) {
            lastOverrideShape = shape
        }
        syncExpression(at: t)

        if stepDt > 0 {
            let steps = max(1, Int((stepDt * 120).rounded(.up)))
            let h = stepDt / Double(steps)
            for _ in 0..<steps {
                amountSpring.step(omega: 14, h)
                swapSpring.step(omega: 11, h)
            }
        }
        face.advance(to: t, poseLids: runtime.pose.lids)
        currentTime = t
        cleanupMorph()
    }

    // MARK: Frame

    func frame() -> GrokFrame {
        let snapshot = morphSnapshot
        return GrokEngine.render(
            identity: identity,
            runtime: runtime,
            face: face,
            morph: snapshot,
            lastOverrideShape: lastOverrideShape,
            time: currentTime,
            displaySize: displaySize,
            reducedMotion: reducedMotion
        )
    }

    /// Read-only convenience used by checks and contact sheets.
    var morph: GrokMorphSnapshot { morphSnapshot }
    var stateName: String { runtime.stateName }
    var expressionName: String { face.expressionName }
    var morphAmount: Double { min(max(amountSpring.x, 0), 1) }
    var morphSwap: Double { min(max(swapSpring.x, 0), 1) }
    var morphKind: GrokMorphKind? { currentKind }
    var outgoingMorphKind: GrokMorphKind? { outgoingKind }

    private var morphSnapshot: GrokMorphSnapshot {
        let amount = min(max(amountSpring.x, 0), 1)
        let swap = min(max(swapSpring.x, 0), 1)
        let active = currentKind != nil && amount > 0.0005
        let t = currentTime
        return GrokMorphSnapshot(
            amount: amount,
            swap: swap,
            kind: active ? currentKind : nil,
            outgoing: (active && outgoingKind != nil && swap < 0.999) ? outgoingKind : nil,
            stateTime: max(0, t - currentKindStartedAt),
            shotTime: max(0, t - currentShotStartedAt),
            outgoingStateTime: max(0, t - outgoingKindStartedAt),
            outgoingShotTime: max(0, t - outgoingShotStartedAt)
        )
    }

    // MARK: Expression machine

    private func syncExpression(at t: Double) {
        let name = GrokFaceKit.canonicalExpression(runtime.currentExpression.rawValue)
        guard name != lastExpressionTarget else { return }
        lastExpressionTarget = name
        face.setExpression(name, throughBlink: false, at: t)
    }

    // MARK: Morph behavior (official cx)

    private static let shotLimitedKinds: Set<GrokMorphKind> = [.progress, .gather]
    private static let shotPauseSeconds: Double = 1.5

    private func updateMorphTarget(at t: Double) {
        let recipe = OlympusStates.state(runtime.stateName)?.morph
        let mapped: GrokMorphKind? = recipe
            .flatMap { OlympusMorph(recipeName: $0) }
            .flatMap { GrokMorphKind(rawValue: $0.rawValue) }

        let recipeChanged = recipe != targetRecipe
        if recipeChanged {
            targetRecipe = recipe
            shotHidden = false
            shotHiddenAt = 0
            shotActiveStartedAt = t
            targetKind = mapped
            if let mapped {
                beginKind(mapped, at: t)
            }
        } else {
            targetKind = mapped
        }

        var active = targetKind != nil
        if let kind = targetKind, Self.shotLimitedKinds.contains(kind) {
            let limit = kind == .progress ? 2.5 : 2.0
            if !shotHidden, t - shotActiveStartedAt > limit {
                shotHidden = true
                shotHiddenAt = t
            } else if shotHidden, t - shotHiddenAt > Self.shotPauseSeconds {
                shotHidden = false
                shotActiveStartedAt = t
            }
            active = !shotHidden
        }
        amountSpring.target = active ? 1 : 0

        if targetKind == nil, currentKind != nil, amountSpring.x < 0.004 {
            currentKind = nil
            outgoingKind = nil
        }
    }

    private func beginKind(_ next: GrokMorphKind, at t: Double) {
        guard next != currentKind else { return }
        let hadAmount = amountSpring.x > 0.02
        if let old = currentKind, hadAmount {
            outgoingKind = old
            outgoingKindStartedAt = currentKindStartedAt
            outgoingShotStartedAt = currentShotStartedAt
            swapSpring.x = reducedMotion ? 1 : 0
            swapSpring.v = 0
        } else {
            outgoingKind = nil
            swapSpring.x = 1
            swapSpring.v = 0
        }
        swapSpring.target = 1
        currentKind = next
        currentKindStartedAt = t
        currentShotStartedAt = t
    }

    private func cleanupMorph() {
        if swapSpring.x > 0.996 {
            outgoingKind = nil
        }
        if targetKind == nil, currentKind != nil, amountSpring.x < 0.004 {
            currentKind = nil
            outgoingKind = nil
        }
    }
}

// MARK: - Spring

private struct GrokSpring {
    var x: Double
    var v: Double = 0
    var target: Double

    init(_ x: Double, target: Double? = nil) {
        self.x = x
        self.target = target ?? x
    }

    /// Semi-implicit Euler, critically damped (omega only, zeta = 1):
    /// `v += (-2*omega*v - omega^2*(x - target)) * h; x += v * h`.
    mutating func step(omega: Double, _ h: Double) {
        v += (-2 * omega * v - omega * omega * (x - target)) * h
        x += v * h
        if !x.isFinite || !v.isFinite {
            x = target
            v = 0
        }
    }
}

// MARK: - Renderer

enum GrokEngine {
    static let canvasSize: Double = 512
    private static let silhouetteSamples = 160
    private static let radialSamples = 192

    // MARK: Entry points

    static func render(
        identity: GrokAvatarIdentity,
        runtime: OlympusRuntime,
        face: GrokFaceState,
        morph: GrokMorphSnapshot,
        lastOverrideShape: GrokShape?,
        time: Double,
        displaySize: Double,
        reducedMotion: Bool
    ) -> GrokFrame {
        let pose = runtime.pose
        let amount = min(max(morph.amount, 0), 1)
        let damp = 1 - amount
        let offsetX = pose.position.x * damp
        let offsetY = pose.position.y * damp
        let squashX = 1 + (pose.squash.x - 1) * damp
        let squashY = 1 + (pose.squash.y - 1) * damp
        let zoom = pose.zoom

        // Official body override clips: Bodymoves_A -> clover, Rotation_* ->
        // cloud. While the override settles (or leaves) the shared runtime's
        // body-swap spring crossfades the silhouettes.
        let overrideWeight = min(max(runtime.bodySwapWeight, 0), 1)
        let shapePose = GrokShapePose(
            rotationPitch: pose.rotation.x,
            rotationYaw: pose.rotation.y,
            rotationRoll: pose.rotation.z,
            squashX: squashX,
            squashY: squashY,
            squashAnchor: pose.squashAnchor,
            zoom: zoom,
            offsetX: offsetX,
            offsetY: offsetY
        )
        let base = GrokShapeKit.silhouette(
            shape: identity.shape,
            pose: shapePose,
            samples: silhouetteSamples
        )
        var bodyPoints = base
        var eyeShape = identity.shape
        if let override = lastOverrideShape, override != identity.shape, overrideWeight > 0.001 {
            let alternate = GrokShapeKit.silhouette(
                shape: override,
                pose: shapePose,
                samples: silhouetteSamples
            )
            if alternate.count == base.count {
                bodyPoints = zip(base, alternate).map { a, b in
                    GrokShapePoint(
                        x: a.x + (b.x - a.x) * overrideWeight,
                        y: a.y + (b.y - a.y) * overrideWeight
                    )
                }
            }
            if overrideWeight > 0.5 { eyeShape = override }
        }

        let clip = OlympusClips.clip(runtime.activeClipName)
        let params = GrokFaceKit.Parameters(
            poseLids: pose.lids,
            gazeX: clamp(runtime.eyeGaze.x),
            gazeY: clamp(runtime.eyeGaze.y),
            shape: eyeShape.rawValue,
            // The official rest orientation lives in eyes.baseEulerDeg. Shape
            // silhouettes already bake it; eyes must be projected with the same
            // base pitch/yaw/roll or the face collapses to a flat frontal look.
            pitch: GrokFaceKit.basePitchDegrees + pose.rotation.x,
            yaw: GrokFaceKit.baseYawDegrees + pose.rotation.y,
            roll: GrokFaceKit.baseRollDegrees + pose.rotation.z,
            squashX: squashX,
            squashY: squashY,
            squashAnchor: pose.squashAnchor,
            zoom: zoom,
            offsetX: offsetX,
            offsetY: offsetY,
            canvasSize: canvasSize,
            inspectFollowingTurn: clip.inspectFollowsTurn,
            inspectBias: clip.inspectBias
        )
        let eyes = face.eyeLoops(at: time, parameters: params)

        if let kind = morph.kind, morph.isActive {
            return morphFrame(
                identity: identity,
                poseZoom: zoom,
                squashX: squashX,
                squashY: squashY,
                poseOffsetX: offsetX,
                poseOffsetY: offsetY,
                squashAnchor: pose.squashAnchor,
                bodyPoints: bodyPoints,
                eyes: eyes,
                morph: morph,
                kind: kind,
                displaySize: displaySize,
                reducedMotion: reducedMotion
            )
        }
        return normalFrame(identity: identity, bodyPoints: bodyPoints, eyes: eyes)
    }

    /// Deterministic still for checks, pickers and the contact sheet.
    static func previewFrame(
        identity: GrokAvatarIdentity,
        stateName: String = "idle",
        time: Double = 0.6,
        displaySize: Double = 512,
        reducedMotion: Bool = false
    ) -> GrokFrame {
        let controller = GrokAvatarController(
            identity: identity,
            stateName: stateName,
            at: 0,
            displaySize: displaySize,
            reducedMotion: reducedMotion
        )
        let target = max(0, time)
        var t = 0.0
        let step = 1.0 / 30.0
        while t < target - 1e-9 {
            t = min(target, t + step)
            controller.advance(to: t)
        }
        return controller.frame()
    }

    // MARK: Normal pose

    private static func normalFrame(
        identity: GrokAvatarIdentity,
        bodyPoints: [GrokShapePoint],
        eyes: [[GrokFacePoint]]
    ) -> GrokFrame {
        guard !bodyPoints.isEmpty else { return .empty }
        var polygons = [bodyPoints.map(renderPointShape)]
        for loop in eyes where loop.count >= 3 {
            polygons.append(loop.map(renderPointFace))
        }
        let hasEyes = polygons.count > 1
        // Official cutout theme: one ink color, eyes punched out of the body.
        let fill = GrokRenderFill(
            color: identity.colorway.body,
            opacity: 1,
            evenOdd: hasEyes,
            polygons: polygons
        )
        return GrokFrame(fills: [fill])
    }

    // MARK: Morph pose

    private static func morphFrame(
        identity: GrokAvatarIdentity,
        poseZoom: Double,
        squashX: Double,
        squashY: Double,
        poseOffsetX: Double,
        poseOffsetY: Double,
        squashAnchor: Double,
        bodyPoints: [GrokShapePoint],
        eyes: [[GrokFacePoint]],
        morph: GrokMorphSnapshot,
        kind: GrokMorphKind,
        displaySize: Double,
        reducedMotion: Bool
    ) -> GrokFrame {
        let comp = GrokDecorKit.compose(GrokMorphInput(
            kind: kind,
            outgoing: morph.outgoing,
            amount: morph.amount,
            swap: morph.swap,
            spin: 0,
            stateTime: morph.stateTime,
            shotTime: morph.shotTime,
            outgoingStateTime: morph.outgoingStateTime,
            outgoingShotTime: morph.outgoingShotTime,
            reducedMotion: reducedMotion,
            displaySize: displaySize,
            canvasSize: canvasSize,
            poseZoom: poseZoom,
            squashX: squashX,
            squashY: squashY,
            poseOffsetX: poseOffsetX,
            poseOffsetY: poseOffsetY,
            squashAnchor: squashAnchor,
            cutout: true
        ))

        let dataCenter = GrokDecorPoint(x: comp.core.center.x, y: comp.core.center.y)
        let round = min(max(comp.core.round, 0), 1)
        let angles = radialGrid(count: radialSamples)
        let baseOutline = resampleRadial(points: bodyPoints, center: dataCenter, angles: angles)
        var outline = baseOutline
        if round > 0.0001 {
            let radius = abs(poseZoom) * canvasSize / 2
            let designCenter = comp.designCenter
            let ringScale = designCenter > 0 && radius.isFinite ? radius / designCenter : 0
            let ringInPose = comp.core.ringDesign.map { p in
                GrokShapePoint(
                    x: comp.core.center.x + (p.x - designCenter) * ringScale,
                    y: comp.core.center.y + (p.y - designCenter) * ringScale
                )
            }
            let ringOutline = resampleRadial(points: ringInPose, center: dataCenter, angles: angles)
            outline = zip(baseOutline, ringOutline).map { a, b in
                GrokShapePoint(
                    x: a.x + (b.x - a.x) * round,
                    y: a.y + (b.y - a.y) * round
                )
            }
        }

        let bodyFinal = outline.map { headPoint(x: $0.x, y: $0.y, comp: comp) }

        var fills: [GrokRenderFill] = []
        appendParts(
            comp.parts.filter { $0.layer == .behindCore },
            identity: identity,
            into: &fills
        )

        if !bodyFinal.isEmpty {
            var polygons: [[GrokRenderPoint]] = [bodyFinal.map(renderPointShape)]
            var hasEyes = false
            if comp.isFaceVisible {
                let transformed = eyes.compactMap { loop -> [GrokRenderPoint]? in
                    guard loop.count >= 3 else { return nil }
                    return loop.map { p in
                        let q = headPoint(x: p.x, y: p.y, comp: comp)
                        return GrokRenderPoint(x: q.x, y: q.y)
                    }
                }
                if !transformed.isEmpty {
                    polygons.append(contentsOf: transformed)
                    hasEyes = true
                }
            }
            fills.append(GrokRenderFill(
                color: identity.colorway.body,
                opacity: clamp(comp.core.opacity),
                evenOdd: hasEyes,
                polygons: polygons
            ))
        }

        appendParts(
            comp.parts.filter { $0.layer == .inFront },
            identity: identity,
            into: &fills
        )
        return GrokFrame(fills: fills)
    }

    private static func appendParts(
        _ parts: [GrokDecorPart],
        identity: GrokAvatarIdentity,
        into fills: inout [GrokRenderFill]
    ) {
        for part in parts {
            let opacity = clamp(part.opacity)
            guard opacity > 0.001, part.polygon.count >= 3 else { continue }
            // Official parts all paint with the single ink color; `.ring`
            // polygons are keyhole annuli that need even-odd filling.
            fills.append(GrokRenderFill(
                color: identity.colorway.body,
                opacity: opacity,
                evenOdd: part.type == .ring,
                polygons: [part.polygon.map { GrokRenderPoint(x: $0.x, y: $0.y) }]
            ))
        }
    }

    // MARK: Geometry helpers

    private static func renderPointShape(_ p: GrokShapePoint) -> GrokRenderPoint {
        GrokRenderPoint(x: p.x, y: p.y)
    }

    private static func renderPointFace(_ p: GrokFacePoint) -> GrokRenderPoint {
        GrokRenderPoint(x: p.x, y: p.y)
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    private static func radialGrid(count: Int) -> [Double] {
        let n = max(3, count)
        let step = 2 * Double.pi / Double(n)
        return (0..<n).map { Double($0) * step }
    }

    /// Official `TE` + outer zoom around the morph pivot:
    /// `translate(center + translate) rotate(rotation) scale(scale)
    /// translate(-center)` then `zoomG`.
    private static func headPoint(x: Double, y: Double, comp: GrokMorphComposition) -> GrokShapePoint {
        let center = comp.core.center
        let scale = comp.core.headScale
        let qx = (x - center.x) * scale
        let qy = (y - center.y) * scale
        let rad = comp.core.headRotationRadians
        let c = cos(rad)
        let s = sin(rad)
        let rx = qx * c - qy * s
        let ry = qx * s + qy * c
        let tx = rx + center.x + comp.core.headTranslate.x
        let ty = ry + center.y + comp.core.headTranslate.y
        let pivot = comp.zoomPivot
        let zoom = comp.overallZoom
        return GrokShapePoint(
            x: pivot.x + (tx - pivot.x) * zoom,
            y: pivot.y + (ty - pivot.y) * zoom
        )
    }

    /// Polar (star-shaped) resampling of a closed outline around `center`,
    /// matching the official morph outline resampler: every vertex becomes
    /// (angle, reach), sorted by angle, then reach is interpolated between
    /// adjacent vertices at each requested angle.
    private static func resampleRadial(
        points: [GrokShapePoint],
        center: GrokDecorPoint,
        angles: [Double]
    ) -> [GrokShapePoint] {
        guard points.count >= 3 else {
            return angles.map { _ in GrokShapePoint(x: center.x, y: center.y) }
        }
        let twoPi = 2 * Double.pi
        var samples: [(angle: Double, reach: Double)] = points.map { p in
            let dx = p.x - center.x
            let dy = p.y - center.y
            var a = atan2(dy, dx)
            if a < 0 { a += twoPi }
            return (a, hypot(dx, dy))
        }
        samples.sort { $0.angle < $1.angle }
        let count = samples.count
        var out: [GrokShapePoint] = []
        out.reserveCapacity(angles.count)
        var cursor = 0
        let firstAngle = samples[0].angle
        let lastAngle = samples[count - 1].angle
        let firstReach = samples[0].reach
        let lastReach = samples[count - 1].reach
        let wrapSpan = max(1e-9, firstAngle + twoPi - lastAngle)

        for rawAngle in angles {
            var target = rawAngle.truncatingRemainder(dividingBy: twoPi)
            if target < 0 { target += twoPi }
            while cursor < count, samples[cursor].angle < target {
                cursor += 1
            }
            let reach: Double
            if cursor == 0 {
                // Between the last vertex and the first vertex across 2π.
                let t = min(max((target + twoPi - lastAngle) / wrapSpan, 0), 1)
                reach = lastReach + (firstReach - lastReach) * t
            } else if cursor >= count {
                // Past the last vertex; same wrap interval.
                let t = min(max((target - lastAngle) / wrapSpan, 0), 1)
                reach = lastReach + (firstReach - lastReach) * t
            } else {
                let a0 = samples[cursor - 1].angle
                let a1 = samples[cursor].angle
                let t = a1 - a0 > 1e-12 ? min(max((target - a0) / (a1 - a0), 0), 1) : 0
                reach = samples[cursor - 1].reach +
                    (samples[cursor].reach - samples[cursor - 1].reach) * t
            }
            let safeReach = reach.isFinite ? reach : 0
            out.append(GrokShapePoint(
                x: center.x + cos(target) * safeReach,
                y: center.y + sin(target) * safeReach
            ))
        }
        return out
    }
}
