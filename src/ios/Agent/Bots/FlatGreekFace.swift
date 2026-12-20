import Foundation

// MARK: - Flat Greek Face
//
// Pure, flat, solid-ivory eyes for the Flat Greek avatars. Eyes are ordinary
// opaque fills (never holes, never background-coloured cutouts) and are drawn
// above the body and body-layer parts.
//
// Eye plane
// ---------
// The eye pair is laid out in an "eye plane" (body units, +x right, +y up):
//   * pair centre = spec.eye.center + gaze offset
//       gaze offset = (pose.gaze.x * 0.035, pose.gaze.y * 0.030) body units
//     plus a small per-expression pair offset.
//   * eye centres in eye-plane space: left (-gap/2, 0), right (+gap/2, 0).
//   * the whole eye plane is rotated by `spec.eye.tiltDegrees` (+24° at rest
//     means the right eye sits higher — the official up-right Grok rest gaze).
//   * each eye polygon is authored around its own centre, optionally rotated
//     by an expression-specific local angle (angry/sad slants).
//   * finally the same body transform as the body silhouette (pose scale,
//     rotation, translation, radius and design centre) is applied, so the
//     eyes squash and rotate with the body.
//
// `eyePolygons` always returns exactly two polygons in 512x512 canvas
// coordinates (+x right, +y down): left eye first, right eye second.
//
// Expressions
// -----------
// All 16 `FlatGreekExpression` cases override the neutral upright pill:
//   neutral      pill 1.00 x 1.00
//   attentive    pill 1.04 x 1.10
//   surprised    pill 1.16 x 1.16 (bigger, rounder oval)
//   excited      pill 1.10 x 1.22
//   happy        pill 1.12 x 0.95 (squashed happy pills)
//   laughing     two thick upward-closed ∩ arcs (annular sectors)
//   angry        pills 1.04 x 1.00, slanted inward ±14°, tapered narrower top
//   sad          pills 1.00 x 0.95, rotated outward ±12°, pair lowered
//   scared       small ovals 0.90 x 0.95, wider gap, pair raised slightly
//   wary         uneven: left 1.05 x 0.85, right 0.95 x 0.55
//   confused     left normal pill, right 0.90 x 0.35 short dash
//   curious      pills 1.02 x 1.12 (right 1.08 wider), pair raised slightly
//   proud        half-lidded pills 1.05 x 0.62, extra upward tilt
//   shy          small pills 0.85 x 0.70, pair lowered
//   unimpressed  flat horizontal pills 1.12 x 0.32
//   sleepy       downward-curved closed ∪ arcs
//
// `pose.eyeOpenLeft` / `pose.eyeOpenRight` multiply pill height (with a slim
// minimum visible slit so a closed pill never degenerates) and modulate arc
// stroke thickness slightly. `pose.eyeScale` scales both width and height.
// Width is never allowed below 0.6 * spec.eye.size.x.

public enum FlatGreekFace {
    /// Returns exactly two ivory eye polygons in canvas coordinates:
    /// `[left, right]`. Both are simple, non-degenerate and finite.
    public static func eyePolygons(spec: FlatGreekSpec, pose: FlatGreekPose) -> [[FlatGreekPoint]] {
        let config = FlatGreekEyeConfig(expression: pose.expression)
        let transform = FlatGreekGeometry.BodyTransform(spec: spec, pose: pose)
        let eye = spec.eye

        let baseWidth = eye.size.x.isFinite ? max(2e-4, abs(eye.size.x)) : 0.21
        let baseHeight = eye.size.y.isFinite ? max(2e-4, abs(eye.size.y)) : 0.46
        let baseGap = eye.gap.isFinite ? max(0, eye.gap) : 0.42
        let gapFactor = config.gapFactor.isFinite ? max(0.2, config.gapFactor) : 1
        let gap = baseGap * gapFactor
        let eyeScale = pose.eyeScale.isFinite ? FlatGreekGeometry.clamp(pose.eyeScale, 0.05, 3.0) : 1
        let gazeX = pose.gaze.x.isFinite ? FlatGreekGeometry.clamp(pose.gaze.x, -1.5, 1.5) : 0
        let gazeY = pose.gaze.y.isFinite ? FlatGreekGeometry.clamp(pose.gaze.y, -1.5, 1.5) : 0
        let centerX = (eye.center.x.isFinite ? eye.center.x : 0.14) +
            gazeX * 0.035 + config.pairOffsetX
        let centerY = (eye.center.y.isFinite ? eye.center.y : 0.10) +
            gazeY * 0.030 + config.pairOffsetY
        let tiltBase = eye.tiltDegrees.isFinite ? eye.tiltDegrees : 24
        let tiltRadians = (tiltBase + config.tiltDeltaDegrees) * Double.pi / 180
        let openLeft = pose.eyeOpenLeft.isFinite ? max(0, pose.eyeOpenLeft) : 1
        let openRight = pose.eyeOpenRight.isFinite ? max(0, pose.eyeOpenRight) : 1

        let params = FlatGreekEyeParams(
            baseWidth: baseWidth,
            baseHeight: baseHeight,
            gap: gap,
            pairCenter: FlatGreekPoint(x: centerX, y: centerY),
            tiltRadians: tiltRadians,
            eyeScale: eyeScale,
            transform: transform
        )

        var left = makeEye(
            side: -1,
            widthFactor: config.leftWidth,
            heightFactor: config.leftHeight,
            localRotationDegrees: config.leftRotationDegrees,
            taper: config.leftTaper,
            mode: config.leftMode,
            open: openLeft,
            params: params
        )
        var right = makeEye(
            side: 1,
            widthFactor: config.rightWidth,
            heightFactor: config.rightHeight,
            localRotationDegrees: config.rightRotationDegrees,
            taper: config.rightTaper,
            mode: config.rightMode,
            open: openRight,
            params: params
        )
        if !isValidPolygon(left) {
            left = fallbackEye(side: -1, params: params)
        }
        if !isValidPolygon(right) {
            right = fallbackEye(side: 1, params: params)
        }
        return [left, right]
    }

    // MARK: - Eye construction

    private static func makeEye(
        side: Double,
        widthFactor: Double,
        heightFactor: Double,
        localRotationDegrees: Double,
        taper: Double,
        mode: FlatGreekEyeMode,
        open: Double,
        params: FlatGreekEyeParams
    ) -> [FlatGreekPoint] {
        let width = params.baseWidth *
            (widthFactor.isFinite ? max(0.6, widthFactor) : 1) *
            params.eyeScale
        let safeHeightFactor = heightFactor.isFinite ? max(0.05, heightFactor) : 1
        let safeOpen = min(2.0, max(0.0, open.isFinite ? open : 1))
        var local: [FlatGreekPoint]
        switch mode {
        case .pill:
            let rawHeight = params.baseHeight * safeHeightFactor * safeOpen * params.eyeScale
            // Closed eyes keep a slim visible slit; never a zero-area polygon.
            let minimumHeight = 0.11 * params.baseWidth * params.eyeScale
            let height = max(rawHeight, minimumHeight)
            local = FlatGreekGeometry.pillOutline(width: width, height: height, taper: taper)

        case .archUp:
            // Thick ∩ crescent (laughing): outer radius 0.78x, stroke ~0.7x
            // eye width; openness modulates stroke thickness slightly.
            let thicknessOpen = 0.68 + 0.32 * min(1.25, safeOpen)
            let outerRadius = 0.78 * params.baseWidth * params.eyeScale
            let thickness = 0.70 * params.baseWidth * params.eyeScale * thicknessOpen
            local = FlatGreekGeometry.arcStrokeOutline(
                outerRadius: outerRadius,
                thickness: thickness,
                halfSpanRadians: 100 * Double.pi / 180,
                archUp: true
            )

        case .archDown:
            // Downward-curved closed ∪ arc (sleepy).
            let thicknessOpen = 0.68 + 0.32 * min(1.25, safeOpen)
            let outerRadius = 0.60 * params.baseWidth * params.eyeScale
            let thickness = 0.40 * params.baseWidth * params.eyeScale * thicknessOpen
            local = FlatGreekGeometry.arcStrokeOutline(
                outerRadius: outerRadius,
                thickness: thickness,
                halfSpanRadians: 96 * Double.pi / 180,
                archUp: false
            )
        }

        let localRotationRadians = (localRotationDegrees.isFinite ? localRotationDegrees : 0) * Double.pi / 180
        let localC = cos(localRotationRadians)
        let localS = sin(localRotationRadians)
        let tiltC = cos(params.tiltRadians)
        let tiltS = sin(params.tiltRadians)
        let eyePlaneX = side * params.gap * 0.5
        var result: [FlatGreekPoint] = []
        result.reserveCapacity(local.count)
        for point in local {
            // Local rotation around the eye's own centre.
            let rx = point.x * localC - point.y * localS
            let ry = point.x * localS + point.y * localC
            // Eye centre in eye-plane coordinates.
            let planeX = rx + eyePlaneX
            let planeY = ry
            // Tilt the whole eye plane (+24° at rest: right eye raised).
            let tiltX = planeX * tiltC - planeY * tiltS
            let tiltY = planeX * tiltS + planeY * tiltC
            // Pair centre in body units, then body transform to canvas.
            let world = FlatGreekPoint(
                x: params.pairCenter.x + tiltX,
                y: params.pairCenter.y + tiltY
            )
            result.append(params.transform.apply(world))
        }
        return result
    }

    /// Safe neutral circle used only if an authored eye polygon ever comes out
    /// degenerate (never expected for valid specs/poses).
    private static func fallbackEye(side: Double, params: FlatGreekEyeParams) -> [FlatGreekPoint] {
        let tiltC = cos(params.tiltRadians)
        let tiltS = sin(params.tiltRadians)
        let eyePlaneX = side * params.gap * 0.5
        let radius = max(0.004, 0.35 * params.baseWidth * params.eyeScale)
        let count = 16
        var result: [FlatGreekPoint] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let angle = 2 * Double.pi * Double(index) / Double(count)
            let planeX = eyePlaneX + radius * cos(angle)
            let planeY = radius * sin(angle)
            let tiltX = planeX * tiltC - planeY * tiltS
            let tiltY = planeX * tiltS + planeY * tiltC
            let world = FlatGreekPoint(
                x: params.pairCenter.x + tiltX,
                y: params.pairCenter.y + tiltY
            )
            result.append(params.transform.apply(world))
        }
        return result
    }

    private static func isValidPolygon(_ polygon: [FlatGreekPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var area = 0.0
        var previous = polygon[polygon.count - 1]
        for point in polygon {
            if !point.x.isFinite || !point.y.isFinite { return false }
            area += previous.x * point.y - point.x * previous.y
            previous = point
        }
        return abs(area) * 0.5 > 1e-9
    }
}

// MARK: - Internal configuration

private enum FlatGreekEyeMode: Sendable {
    case pill
    case archUp
    case archDown
}

private struct FlatGreekEyeParams: Sendable {
    let baseWidth: Double
    let baseHeight: Double
    let gap: Double
    let pairCenter: FlatGreekPoint
    let tiltRadians: Double
    let eyeScale: Double
    let transform: FlatGreekGeometry.BodyTransform
}

private struct FlatGreekEyeConfig: Sendable {
    var leftWidth = 1.0
    var rightWidth = 1.0
    var leftHeight = 1.0
    var rightHeight = 1.0
    var leftRotationDegrees = 0.0
    var rightRotationDegrees = 0.0
    var leftTaper = 0.0
    var rightTaper = 0.0
    var leftMode: FlatGreekEyeMode = .pill
    var rightMode: FlatGreekEyeMode = .pill
    var pairOffsetX = 0.0
    var pairOffsetY = 0.0
    var gapFactor = 1.0
    var tiltDeltaDegrees = 0.0

    init(expression: FlatGreekExpression) {
        switch expression {
        case .neutral:
            break

        case .attentive:
            leftWidth = 1.04
            rightWidth = 1.04
            leftHeight = 1.10
            rightHeight = 1.10

        case .surprised:
            leftWidth = 1.16
            rightWidth = 1.16
            leftHeight = 1.16
            rightHeight = 1.16

        case .excited:
            leftWidth = 1.10
            rightWidth = 1.10
            leftHeight = 1.22
            rightHeight = 1.22

        case .happy:
            leftWidth = 1.12
            rightWidth = 1.12
            leftHeight = 0.95
            rightHeight = 0.95

        case .laughing:
            leftMode = .archUp
            rightMode = .archUp

        case .angry:
            leftWidth = 1.04
            rightWidth = 1.04
            leftRotationDegrees = -14
            rightRotationDegrees = 14
            leftTaper = 0.30
            rightTaper = 0.30

        case .sad:
            leftHeight = 0.95
            rightHeight = 0.95
            leftRotationDegrees = 12
            rightRotationDegrees = -12
            pairOffsetY = -0.016

        case .scared:
            leftWidth = 0.90
            rightWidth = 0.90
            leftHeight = 0.95
            rightHeight = 0.95
            gapFactor = 1.10
            pairOffsetY = 0.010

        case .wary:
            leftWidth = 1.05
            leftHeight = 0.85
            rightWidth = 0.95
            rightHeight = 0.55

        case .confused:
            leftWidth = 1.0
            leftHeight = 1.0
            rightWidth = 0.90
            rightHeight = 0.35

        case .curious:
            leftWidth = 1.02
            rightWidth = 1.02 * 1.08
            leftHeight = 1.12
            rightHeight = 1.12
            pairOffsetY = 0.012

        case .proud:
            leftWidth = 1.05
            rightWidth = 1.05
            leftHeight = 0.62
            rightHeight = 0.62
            pairOffsetY = 0.008
            tiltDeltaDegrees = 6

        case .shy:
            leftWidth = 0.85
            rightWidth = 0.85
            leftHeight = 0.70
            rightHeight = 0.70
            pairOffsetY = -0.018

        case .unimpressed:
            leftWidth = 1.12
            rightWidth = 1.12
            leftHeight = 0.32
            rightHeight = 0.32

        case .sleepy:
            leftMode = .archDown
            rightMode = .archDown
            pairOffsetY = -0.006
        }
    }
}
