import Foundation

// MARK: - Flat Greek Face (v2)
//
// Big, lively Grok-style ivory eyes built from bent capsules: every eye is a
// quadratic Bezier centerline swept into a round-capped ribbon. Sixteen
// expression presets cover the full range from tall attentive pills to ∩
// happy arcs, ∪ sleepy arcs, slanted angry brows, side-eye wary dashes and
// the unimpressed flat line.
//
// Reference notes (official Grok face kit): the neutral pair is level and
// symmetric, the two eyes keep a clear gap at every expression (Grok's ∩
// happy arcs leave ~8% of the pair width between them; our ∩ and ∪ presets
// keep ≥13% so the two humps never read as one at 28px), asymmetry comes from
// per-expression shapes rather than a permanently staggered pair, and the
// only tilt is intentional expression slant. Accordingly every preset uses
// `pairTilt = 0` with matching slot heights; the engine levels the resting
// pair against the god's body lean (`tiltDelta = eyeTilt - leanDegrees`), and
// pose `eyeTilt` adds temporary tilt only while a state is animating.
// Eyes are always solid ivory fills drawn last, never holes or cut-outs.

public enum FlatGreekFace {

    public struct EyeStroke: Equatable, Sendable {
        public var a: FlatGreekPoint
        public var b: FlatGreekPoint
        public var c: FlatGreekPoint
        public var thickness: Double

        public init(a: FlatGreekPoint, b: FlatGreekPoint, c: FlatGreekPoint, thickness: Double) {
            self.a = a
            self.b = b
            self.c = c
            self.thickness = thickness
        }
    }

    public struct EyePreset: Equatable, Sendable {
        public var left: EyeStroke
        public var right: EyeStroke
        public var rollLeft: Double
        public var rollRight: Double
        public var pairTilt: Double
        public var gap: Double
        public var centerX: Double
        public var centerY: Double
    }

    // MARK: Stroke builders (eye-local coords, +u right, +v up)

    public static func pill(_ length: Double, _ thickness: Double) -> EyeStroke {
        EyeStroke(
            a: FlatGreekPoint(x: 0, y: -length / 2),
            b: FlatGreekPoint(x: 0, y: length / 2),
            c: FlatGreekPoint(x: 0, y: 0),
            thickness: thickness
        )
    }

    /// ∩ arch: endpoints at y = -height/2, apex at +height/2.
    public static func archUp(_ width: Double, _ height: Double, _ thickness: Double) -> EyeStroke {
        let y0 = -height / 2
        return EyeStroke(
            a: FlatGreekPoint(x: -width / 2, y: y0),
            b: FlatGreekPoint(x: width / 2, y: y0),
            c: FlatGreekPoint(x: 0, y: 1.5 * height),
            thickness: thickness
        )
    }

    /// ∪ arch: endpoints at y = +height/2, bottom at -height/2.
    public static func archDown(_ width: Double, _ height: Double, _ thickness: Double) -> EyeStroke {
        let y0 = height / 2
        return EyeStroke(
            a: FlatGreekPoint(x: -width / 2, y: y0),
            b: FlatGreekPoint(x: width / 2, y: y0),
            c: FlatGreekPoint(x: 0, y: -1.5 * height),
            thickness: thickness
        )
    }

    public static func dash(_ width: Double, _ thickness: Double) -> EyeStroke {
        EyeStroke(
            a: FlatGreekPoint(x: -width / 2, y: 0),
            b: FlatGreekPoint(x: width / 2, y: 0),
            c: FlatGreekPoint(x: 0, y: 0),
            thickness: thickness
        )
    }

    // MARK: Expression presets

    static let strokeThickness = 0.205

    /// How far the whole eye pair slides across the face (rig units) at
    /// |gaze| = 1. Gaze is real pair translation: eyes visibly change position.
    public static let gazeTravel = FlatGreekPoint(x: 0.17, y: 0.11)

    /// Total eye-pair displacement (rig units) produced by `gaze` plus an extra
    /// face-pair offset. The engine reuses this vector so the clay body leans
    /// after the eyes and the key light swings with them.
    public static func eyeDisplacement(
        gazeX: Double, gazeY: Double, dx: Double = 0, dy: Double = 0
    ) -> FlatGreekPoint {
        FlatGreekPoint(x: gazeX * gazeTravel.x + dx, y: gazeY * gazeTravel.y + dy)
    }

    /// `centerX` / `centerY` are offsets from the god's face anchor
    /// (`FlatGreekSpec.face`), not absolute rig coordinates.
    public static func preset(for expression: FlatGreekExpression) -> EyePreset {
        let T = strokeThickness
        switch expression {
        case .neutral:
            return EyePreset(
                left: pill(0.345, T), right: pill(0.345, T),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.395, centerX: 0.0, centerY: 0.0
            )
        case .attentive:
            return EyePreset(
                left: pill(0.38, T * 0.98), right: pill(0.38, T * 0.98),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.39, centerX: 0.0, centerY: 0.008
            )
        case .surprised:
            return EyePreset(
                left: pill(0.35, T * 1.28), right: pill(0.35, T * 1.28),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.43, centerX: 0.0, centerY: 0.015
            )
        case .excited:
            return EyePreset(
                left: pill(0.395, T * 1.10), right: pill(0.395, T * 1.10),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.405, centerX: 0.0, centerY: 0.015
            )
        case .happy:
            // ∩ arches kept narrow enough that the two eyes read as two
            // separate humps even at 28px: 0.49 gap vs 0.364 eye width →
            // 0.126 rig units (~15% of the pair width) of clear daylight.
            return EyePreset(
                left: archUp(0.21, 0.125, T * 0.78), right: archUp(0.21, 0.125, T * 0.78),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.49, centerX: 0.0, centerY: -0.005
            )
        case .laughing:
            return EyePreset(
                left: archUp(0.225, 0.15, T * 0.82), right: archUp(0.225, 0.15, T * 0.82),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.52, centerX: 0.0, centerY: 0.0
            )
        case .angry:
            // Outer corners raised, inner corners low: "\ /" glare.
            return EyePreset(
                left: pill(0.30, T * 1.04), right: pill(0.30, T * 1.04),
                rollLeft: 14, rollRight: -14, pairTilt: 0, gap: 0.39, centerX: 0.0, centerY: -0.015
            )
        case .sad:
            // Inner corners raised, outer corners drooped: "/ \" sigh.
            return EyePreset(
                left: pill(0.31, T * 0.94), right: pill(0.31, T * 0.94),
                rollLeft: -18, rollRight: 18, pairTilt: 0, gap: 0.405, centerX: 0.0, centerY: -0.04
            )
        case .scared:
            return EyePreset(
                left: pill(0.25, T * 1.12), right: pill(0.25, T * 1.12),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.44, centerX: 0.0, centerY: 0.022
            )
        case .wary:
            return EyePreset(
                left: pill(0.32, T * 0.98), right: pill(0.18, T * 0.86),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.405, centerX: 0.01, centerY: 0.0
            )
        case .confused:
            return EyePreset(
                left: pill(0.31, T * 0.98), right: pill(0.20, T * 0.92),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.40, centerX: 0.0, centerY: 0.0
            )
        case .curious:
            return EyePreset(
                left: pill(0.365, T * 1.06), right: pill(0.40, T * 1.10),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.405, centerX: 0.008, centerY: 0.018
            )
        case .proud:
            return EyePreset(
                left: pill(0.24, T * 1.10), right: pill(0.24, T * 1.10),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.41, centerX: 0.0, centerY: 0.012
            )
        case .shy:
            return EyePreset(
                left: pill(0.23, T * 0.82), right: pill(0.23, T * 0.82),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.38, centerX: -0.005, centerY: -0.032
            )
        case .unimpressed:
            return EyePreset(
                left: dash(0.245, T * 0.52), right: dash(0.245, T * 0.52),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.415, centerX: 0.0, centerY: 0.0
            )
        case .sleepy:
            return EyePreset(
                left: archDown(0.22, 0.085, T * 0.58), right: archDown(0.22, 0.085, T * 0.58),
                rollLeft: 0, rollRight: 0, pairTilt: 0, gap: 0.445, centerX: 0.0, centerY: -0.012
            )
        }
    }

    /// True for expressions whose eyes are already arcs / dashes; blinking
    /// scales them only gently so they never collapse to a hairline.
    public static func isClosedArcExpression(_ expression: FlatGreekExpression) -> Bool {
        switch expression {
        case .happy, .laughing, .sleepy, .unimpressed:
            return true
        default:
            return false
        }
    }

    // MARK: Bent-capsule ribbon

    /// Sweeps a quadratic Bezier centerline into a round-capped ribbon.
    /// `verticalScale` is the eye openness (1 = neutral; <1 narrows the
    /// stroke vertically before rotation, never below 0.10).
    public static func bezierStroke(
        _ stroke: EyeStroke, verticalScale: Double = 1, segments: Int = 22, capSegments: Int = 9
    ) -> [FlatGreekPoint] {
        let a = stroke.a
        let b = stroke.b
        let c = stroke.c
        let thick = stroke.thickness
        let sv = max(0.10, verticalScale)
        let n = max(2, segments)

        func point(_ t: Double) -> FlatGreekPoint {
            let u = 1 - t
            let x = u * u * a.x + 2 * u * t * c.x + t * t * b.x
            let yRaw = u * u * a.y + 2 * u * t * c.y + t * t * b.y
            return FlatGreekPoint(x: x, y: yRaw * sv)
        }
        func derivative(_ t: Double) -> FlatGreekPoint {
            let u = 1 - t
            let x = 2 * u * (c.x - a.x) + 2 * t * (b.x - c.x)
            let y = (2 * u * (c.y - a.y) + 2 * t * (b.y - c.y)) * sv
            return FlatGreekPoint(x: x, y: y)
        }

        var pts: [FlatGreekPoint] = []
        pts.reserveCapacity(n + 1)
        for i in 0...n { pts.append(point(Double(i) / Double(n))) }

        var tangents: [FlatGreekPoint] = []
        tangents.reserveCapacity(n + 1)
        for i in 0...n {
            var d = derivative(Double(i) / Double(n))
            if d.length < 1e-6 {
                let hi = pts[min(n, i + 1)]
                let lo = pts[max(0, i - 1)]
                d = FlatGreekPoint(x: hi.x - lo.x, y: hi.y - lo.y)
            }
            let l = max(1e-9, d.length)
            tangents.append(FlatGreekPoint(x: d.x / l, y: d.y / l))
        }

        let hw = thick / 2
        var left: [FlatGreekPoint] = []
        var right: [FlatGreekPoint] = []
        left.reserveCapacity(n + 1)
        right.reserveCapacity(n + 1)
        for i in 0...n {
            let t = tangents[i]
            let nx = -t.y
            let ny = t.x
            left.append(FlatGreekPoint(x: pts[i].x + nx * hw, y: pts[i].y + ny * hw))
            right.append(FlatGreekPoint(x: pts[i].x - nx * hw, y: pts[i].y - ny * hw))
        }

        let capN = max(2, capSegments)
        let tB = tangents[n]
        let angB = atan2(tB.y, tB.x)
        var capB: [FlatGreekPoint] = []
        if capN > 1 {
            for i in 1..<capN {
                let ang = angB + Double.pi / 2 - Double(i) / Double(capN) * Double.pi
                capB.append(FlatGreekPoint(x: pts[n].x + hw * cos(ang), y: pts[n].y + hw * sin(ang)))
            }
        }
        let tA = tangents[0]
        let angA = atan2(tA.y, tA.x)
        var capA: [FlatGreekPoint] = []
        if capN > 1 {
            for i in 1..<capN {
                let ang = angA - Double.pi / 2 - Double(i) / Double(capN) * Double.pi
                capA.append(FlatGreekPoint(x: pts[0].x + hw * cos(ang), y: pts[0].y + hw * sin(ang)))
            }
        }
        return left + capB + right.reversed() + capA
    }

    // MARK: Eye pair

    /// Returns `[leftEye, rightEye]` polygons in rig coordinates (+x right,
    /// +y up). `face` is the god's eye-pair anchor; `dx`/`dy` are extra pair
    /// offsets (pose face offset) in rig units. The preset's own `centerX` /
    /// `centerY` and `gaze * gazeTravel` shift the pair relative to `face`.
    /// Presets keep both eye slots at the same height (`pairTilt` is 0); the
    /// engine adds `-leanDegrees` to `tiltDelta` so the resting pair stays
    /// screen-level while the body leans, and `eyeTilt` tilts it only while
    /// animating.
    public static func eyePolygons(
        face: FlatGreekPoint,
        expression: FlatGreekExpression,
        gazeX: Double = 0,
        gazeY: Double = 0,
        openLeft: Double = 1,
        openRight: Double = 1,
        eyeScale: Double = 1,
        tiltDelta: Double = 0,
        gapScale: Double = 1,
        rollDelta: Double = 0,
        dx: Double = 0,
        dy: Double = 0
    ) -> [[FlatGreekPoint]] {
        let preset = FlatGreekFace.preset(for: expression)
        let scale = max(0.4, eyeScale)
        let pairTilt = (preset.pairTilt + tiltDelta) * FlatGreekRig.deg2rad
        let gap = preset.gap * gapScale * scale
        let centerX = face.x + preset.centerX + gazeX * gazeTravel.x + dx
        let centerY = face.y + preset.centerY + gazeY * gazeTravel.y + dy
        let tiltC = cos(pairTilt)
        let tiltS = sin(pairTilt)

        var polygons: [[FlatGreekPoint]] = []
        let sides: [Double] = [-1, 1]
        for side in sides {
            let shape = side < 0 ? preset.left : preset.right
            let roll = (side < 0 ? preset.rollLeft : preset.rollRight) + rollDelta
            let openRaw = side < 0 ? openLeft : openRight
            // For arc/dash expressions, compress the openness change so the
            // shape stays readable even during a blink or a wink.
            let clampedOpen = FlatGreekRig.clamp(openRaw, 0.10, 2.0)
            let vertical = FlatGreekFace.isClosedArcExpression(expression)
                ? 0.55 + 0.45 * clampedOpen
                : clampedOpen

            // Stroke in eye-local coords, scaled by eye size and openness.
            var local = FlatGreekFace.bezierStroke(
                EyeStroke(
                    a: shape.a, b: shape.b, c: shape.c,
                    thickness: shape.thickness * scale
                ),
                verticalScale: vertical
            )
            local = FlatGreekRig.rotatePoints(local, cx: 0, cy: 0, degrees: roll)

            // Place at the eye slot inside the tilted eye plane.
            let ex = side * gap / 2
            let poly = local.map { p -> FlatGreekPoint in
                let px = p.x + ex
                let py = p.y
                let rx = px * tiltC - py * tiltS
                let ry = px * tiltS + py * tiltC
                return FlatGreekPoint(x: centerX + rx, y: centerY + ry)
            }
            polygons.append(poly)
        }
        return polygons
    }
}
