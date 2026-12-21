//
//  OlympusFace.swift
//  Psyche - eye expressions and projection for the Olympus avatars.
//
//  Ported from the Grok Bot face system: nine named expressions, each
//  described by normalised shapes on the eye plane (pills, ovals and thick
//  quadratic arcs). The eye plane is projected with the same orthographic
//  matrix as the body, so yaw / pitch / roll / gaze foreshorten and tilt the
//  eyes together with the head. The returned polygons are painted as opaque
//  ivory fills on top of the body, so the eyes are always visible.
//
//  Foundation only.
//

import Foundation

enum OlympusExpression: String, CaseIterable, Sendable {
    case neutral
    case happy
    case surprised
    case sad
    case sleepy
    case squinted
    case calm
    case inspecting
    case confused

    /// Mirrors the reference recipe aliases (unknown names fall back to neutral).
    static func canonical(_ name: String) -> OlympusExpression {
        switch name {
        case "neutral", "idle": return .neutral
        case "happy", "smile": return .happy
        case "surprised": return .surprised
        case "sad", "thinking": return .sad
        case "sleepy", "sleep": return .sleepy
        case "squinted", "squint": return .squinted
        case "calm": return .calm
        case "inspecting", "strange", "inspect": return .inspecting
        case "confused": return .confused
        case "angry": return .neutral
        default: return .neutral
        }
    }

    /// Expressions whose shape is a closed arc / squint and therefore ignores
    /// the lid track (the reference `blinkBlockingExpressions` list).
    var blocksBlink: Bool {
        switch self {
        case .sad, .happy, .confused, .squinted, .sleepy: return true
        default: return false
        }
    }
}

struct OlympusEyeElement: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case pill(width: Double, height: Double, tiltDeg: Double)
        case arc(p0: OlympusVec2, control: OlympusVec2, p2: OlympusVec2, thickness: Double)
    }
    let kind: Kind
    let offset: OlympusVec2
}

enum OlympusFace {
    /// Official Grok Bot rest orientation (`eyes.baseEulerDeg` in
    /// grok-recipes.json): the face is tilted up and to the side, which is what
    /// gives the original its upward gaze. The Greek rigs are built in that
    /// same three-quarter pose, so eyes are projected with this orientation.
    static let restPitchDegrees: Double = -15.896271043294888
    static let restYawDegrees: Double = 33.29315635042974
    static let restRollDegrees: Double = 25.38480127460161

    /// Model units per normalised expression unit. Neutral eyes are
    /// 0.26 × 0.57 normalised units, which becomes the classic ~22 × 47 pill
    /// on the 512 design canvas at the default scale.
    static let unit: Double = 83

    static func elements(for expression: OlympusExpression, isLeft: Bool) -> [OlympusEyeElement] {
        switch expression {
        case .neutral:
            return [OlympusEyeElement(kind: .pill(width: 0.26, height: 0.57, tiltDeg: 0), offset: .zero)]
        case .happy:
            return [OlympusEyeElement(kind: .arc(p0: v2(-0.16, -0.04), control: v2(0, 0.12), p2: v2(0.16, -0.04), thickness: 0.085), offset: v2(0.03, 0.03))]
        case .surprised:
            return [OlympusEyeElement(kind: .pill(width: 0.42, height: 0.86, tiltDeg: 0), offset: v2(0.03, 0))]
        case .sad:
            return [OlympusEyeElement(kind: .pill(width: 0.26, height: 0.50, tiltDeg: -28), offset: v2(-0.05, 0))]
        case .sleepy:
            return [OlympusEyeElement(kind: .arc(p0: v2(-0.11, 0.025), control: v2(0, -0.05), p2: v2(0.11, 0.025), thickness: 0.075), offset: v2(0.01, 0))]
        case .squinted:
            return [OlympusEyeElement(kind: .pill(width: 0.26, height: 0.50, tiltDeg: 90), offset: v2(0.01, 0))]
        case .calm:
            return [OlympusEyeElement(kind: .pill(width: 0.296, height: 0.247, tiltDeg: 0), offset: v2(0.05, 0))]
        case .inspecting:
            // Asymmetric "magnifying" eyes: one wide-open eye, one small one.
            let width = isLeft ? 0.54 : 0.27
            let height = isLeft ? 0.54 : 0.27
            return [OlympusEyeElement(kind: .pill(width: width, height: height, tiltDeg: 0), offset: v2(0.04, 0))]
        case .confused:
            return [OlympusEyeElement(kind: .arc(p0: v2(0.01, 0.16), control: v2(-0.17, 0), p2: v2(0.01, -0.16), thickness: 0.075), offset: v2(-0.10, 0))]
        }
    }

    /// Returns the solid eye polygons in canvas coordinates.
    /// `lids` is 0 (open) ... 1 (closed). `gaze` shifts the eyes inside the
    /// face (model units: x ±10, y ±8) so a glance reads even before the head
    /// finishes its tilt. `matrix` is the full root transform.
    static func eyes(
        expression: OlympusExpression,
        lids: Double,
        gaze: OlympusVec2 = .zero,
        placement: OlympusEyePlacement,
        matrix: OlympusMat4,
        view: OlympusViewport
    ) -> [OlympusPolygon] {
        let open = max(0.04, 1 - OlympusGeometry.clamp(lids, 0, 1))
        let forceOpen = expression.blocksBlink
        var result: [OlympusPolygon] = []

        for isLeft in [true, false] {
            let side = isLeft ? -1.0 : 1.0
            let center = OlympusVec3(
                x: side * placement.gap / 2 + gaze.x * 10,
                y: placement.y + gaze.y * 8,
                z: placement.z
            )
            let origin = OlympusGeometry.projectPoint(matrix, center, view: view)
            let ax = OlympusGeometry.projectVector(matrix, OlympusVec3(x: unit, y: 0, z: 0), view: view)
            let ay = OlympusGeometry.projectVector(matrix, OlympusVec3(x: 0, y: unit, z: 0), view: view)

            for element in elements(for: expression, isLeft: isLeft) {
                let local = localPolygon(kind: element.kind, open: forceOpen ? 1 : open, isLeft: isLeft)
                guard !local.isEmpty else { continue }
                let offX = element.offset.x * ax.x + element.offset.y * ay.x
                let offY = element.offset.x * ax.y + element.offset.y * ay.y
                let originWithOffset = OlympusVec2(x: origin.x + offX, y: origin.y + offY)
                let mapped = OlympusGeometry.mapLocal(local, origin: originWithOffset, ax: ax, ay: ay)
                let poly = OlympusGeometry.normalized(mapped)
                if poly.count >= 3 { result.append(poly) }
            }
        }
        return result
    }

    // MARK: Local normalised shapes

    private static func localPolygon(kind: OlympusEyeElement.Kind, open: Double, isLeft: Bool) -> OlympusPolygon {
        switch kind {
        case .pill(let width, let height, let tiltDeg):
            let pill = OlympusGeometry.roundedRect(width: width, height: max(0.02, height * open),
                                                   radius: min(width, width * open * 0.5 + width * 0.5) / 2,
                                                   cornerSamples: 6)
            let tilted = OlympusGeometry.rotated(pill, degrees: tiltDeg * (isLeft ? 1 : -1))
            return OlympusGeometry.normalized(tilted)
        case .arc(let p0, let control, let p2, let thickness):
            var points: [OlympusVec2] = []
            let n = 18
            for i in 0...n {
                let t = Double(i) / Double(n)
                let mt = 1 - t
                points.append(OlympusVec2(
                    x: mt * mt * p0.x + 2 * mt * t * control.x + t * t * p2.x,
                    y: mt * mt * p0.y + 2 * mt * t * control.y + t * t * p2.y
                ))
            }
            let stroke = OlympusGeometry.stroke(points: points, width: thickness)
            return OlympusGeometry.normalized(stroke)
        }
    }

    private static func v2(_ x: Double, _ y: Double) -> OlympusVec2 {
        OlympusVec2(x: x, y: y)
    }
}
