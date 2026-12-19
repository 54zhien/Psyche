//
//  OlympusEngine.swift
//  Psyche - deterministic motion + flat-fill frame builder for Olympus avatars.
//
//  `frame(...)` is a pure function of (god, state, time, stateTime): no clock,
//  no randomness, no stored meshes. The SwiftUI view samples it from a
//  TimelineView, the standalone checks call it directly, and a future exporter
//  (SVG / GIF / MP4) can reuse the exact same frames.
//
//  Each avatar is painted in five ordered flat passes:
//      body (body ink) → accessories (accent) → eyes (ivory)
//      → prop (accent) → hands (body ink)
//  The right hand is deliberately in the last pass so it sits on top of the
//  bolt and reads as gripping it. Every polygon is normalized to the same
//  winding, so all overlaps inside one pass union under nonzero fill.
//
//  Foundation only (compiled by the standalone CI checks without SwiftUI).
//

import Foundation

// MARK: - Pose & state

enum OlympusEyeShape: Equatable, Sendable {
    case pill
    case happy
    case sleepy
    case surprised
    case squint
}

enum OlympusAvatarState: String, CaseIterable, Identifiable, Sendable {
    case idle
    case happy
    case thinking
    case surprised
    case sleepy
    case wave

    var id: String { rawValue }
}

struct OlympusPose: Equatable, Sendable {
    /// Body Euler rotation in degrees (X pitch, Y yaw, Z roll).
    var rotation: OlympusVec3 = OlympusVec3(x: 0, y: 0, z: 0)
    /// Body scale (x, y); breathing / bounce overlays these values.
    var squash: OlympusVec2 = OlympusVec2(x: 1, y: 1)
    /// Root translation in model units.
    var position: OlympusVec2 = OlympusVec2(x: 0, y: 0)
    var zoom: Double = 1
    /// Extra vertical travel applied after the root transform.
    var yOffset: Double = 0
    /// Extra horizontal balance adjustment (Zeus's bolt sits to the right).
    var balanceShift: Double = 0
    /// Eye-plane translation in model units: lets the pupils drift without
    /// moving the body.
    var gaze: OlympusVec2 = OlympusVec2(x: 0, y: 0)
    var eyeShape: OlympusEyeShape = .pill
    /// 1 = fully open, 0 = closed; the blink envelope scales eye height.
    var blink: Double = 1
    /// Vertical lift of accessories (the crown pops on surprise / happy).
    var accessoryLift: Double = 0
    /// Additional rotation of the held prop in degrees, added to its base.
    var propRotation: Double = 0
    var handLeftOffset: OlympusVec2 = OlympusVec2(x: 0, y: 0)
    var handRightOffset: OlympusVec2 = OlympusVec2(x: 0, y: 0)
    var hideProp: Bool = false
}

// MARK: - Detail, bounds & frame

/// Tessellation density. Small icons use `.compact` (fewer ellipse samples);
/// the silhouette is computed analytically so only the outline resolution
/// changes, never the layout.
struct OlympusDetail: Equatable, Sendable {
    let bodySamples: Int
    let handSamples: Int
    let eyeCornerSamples: Int
    let ellipseSamples: Int

    static let full = OlympusDetail(bodySamples: 56, handSamples: 40, eyeCornerSamples: 6, ellipseSamples: 28)
    static let compact = OlympusDetail(bodySamples: 24, handSamples: 20, eyeCornerSamples: 4, ellipseSamples: 20)

    static func forSize(_ size: Double) -> OlympusDetail {
        size < 44 ? .compact : .full
    }
}

struct OlympusBounds: Equatable, Sendable {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
    var centerX: Double { (minX + maxX) / 2 }
    var centerY: Double { (minY + maxY) / 2 }
    var isFinite: Bool {
        minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite
    }

    static func enclosing(_ groups: [OlympusFrame.FillGroup]) -> OlympusBounds {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for group in groups {
            for polygon in group.polygons {
                for point in polygon {
                    minX = min(minX, point.x)
                    minY = min(minY, point.y)
                    maxX = max(maxX, point.x)
                    maxY = max(maxY, point.y)
                }
            }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else {
            return OlympusBounds(minX: 0, minY: 0, maxX: 0, maxY: 0)
        }
        return OlympusBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }
}

/// A complete flat-fill frame in the 512×512 design canvas.
struct OlympusFrame: Equatable, Sendable {
    struct FillGroup: Equatable, Sendable {
        let ink: OlympusInk
        let color: OlympusRGB
        let polygons: [OlympusPolygon]
    }

    let groups: [FillGroup]
    let bounds: OlympusBounds
}

// MARK: - Engine

enum OlympusEngine {
    static let canvasSize: Double = 512
    static let fitScale: Double = 1.14
    static let balanceShift: Double = -18
    private static let deg = Double.pi / 180

    // MARK: Public sampling API

    /// Samples one frame for a state. `time` drives the continuous idle
    /// rhythm; `stateTime` is seconds since the state was entered (defaults to
    /// `time`, i.e. "the state started at t = 0"). Pass `stateTime: 0` when a
    /// test or preview wants the state's opening pose at a given `time`.
    static func frame(
        god: OlympusGod,
        state: OlympusAvatarState = .idle,
        time: Double = 0,
        stateTime: Double? = nil,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        let pose = self.pose(state: state, time: time, stateTime: stateTime ?? time)
        return frame(god: god, pose: pose, detail: detail)
    }

    /// A representative still used when motion is disabled (Reduce Motion or
    /// `animated: false`). Idle is sampled at rest; other states are sampled
    /// just after their entrance so the expression is unmistakable.
    static func staticFrame(
        god: OlympusGod,
        state: OlympusAvatarState = .idle,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        frame(god: god, state: state, time: 0, stateTime: 0.6, detail: detail)
    }

    /// Renders an explicit pose. Useful for tests, exporters, and gestures
    /// that temporarily override a single track (poke, drag).
    static func frame(god: OlympusGod, pose: OlympusPose, detail: OlympusDetail = .full) -> OlympusFrame {
        let palette = god.palette
        let rig = god.rig
        let parts = rig.parts
        let view = OlympusViewport(
            centerX: canvasSize / 2,
            centerY: canvasSize / 2,
            scale: pose.zoom * fitScale
        )
        let model = modelMatrix(for: pose)

        // 1. Body lobes.
        let body = buildGroups(parts: parts.filter { $0.role == .body }, palette: palette) { part in
            guard case .ellipsoid(let center, let radii) = part.shape else { return [] }
            return [OlympusGeometry.ellipsoid(
                center: center,
                radii: radii,
                matrix: model,
                view: view,
                samples: detail.bodySamples
            )]
        }

        // 2. Accessories: the crown (extruded planks) or any extra blobs.
        let accessoryMatrix = model * OlympusMat4.translation(0, pose.accessoryLift, 0)
        let accessories = buildGroups(parts: parts.filter { $0.role == .accessory }, palette: palette) { part in
            switch part.shape {
            case .ellipsoid(let center, let radii):
                return [OlympusGeometry.ellipsoid(
                    center: center,
                    radii: radii,
                    matrix: accessoryMatrix,
                    view: view,
                    samples: detail.handSamples
                )]
            case .planarOutlines(let polygons, let planeZ, let halfThickness):
                let planeMatrix = accessoryMatrix * OlympusMat4.translation(0, 0, planeZ)
                return polygons.flatMap {
                    OlympusGeometry.extrude(
                        outline: $0,
                        matrix: planeMatrix,
                        halfThickness: halfThickness,
                        view: view
                    )
                }
            case .prop:
                return []
            }
        }

        // 3. Eyes: ivory fills built in eye-local coordinates and mapped
        //    through the projected eye basis, so they squash and rotate with
        //    the body.
        var eyePolygons: [OlympusPolygon] = []
        let eyes = rig.eyes
        let eyeMatrix = model * OlympusMat4.translation(pose.gaze.x, pose.gaze.y, 0)
        for side in [-1.0, 1.0] {
            let origin = OlympusGeometry.projectPoint(
                eyeMatrix,
                OlympusVec3(x: side * eyes.gap, y: eyes.y, z: eyes.z),
                view: view
            )
            let ax = OlympusGeometry.projectVector(eyeMatrix, OlympusVec3(x: 1, y: 0, z: 0), view: view)
            let ay = OlympusGeometry.projectVector(eyeMatrix, OlympusVec3(x: 0, y: 1, z: 0), view: view)
            let polygon: OlympusPolygon
            if pose.blink <= 0.05 {
                polygon = OlympusGeometry.pill(
                    origin: origin,
                    ax: ax,
                    ay: ay,
                    width: 24,
                    height: 5.5,
                    radius: 2.75,
                    cornerSamples: detail.eyeCornerSamples
                )
            } else {
                switch pose.eyeShape {
                case .pill:
                    polygon = OlympusGeometry.pill(
                        origin: origin,
                        ax: ax,
                        ay: ay,
                        width: eyes.width,
                        height: eyes.height * pose.blink,
                        radius: eyes.width / 2,
                        cornerSamples: detail.eyeCornerSamples
                    )
                case .happy:
                    polygon = OlympusGeometry.happyArc(
                        origin: origin,
                        ax: ax,
                        ay: ay,
                        width: 28,
                        height: 18,
                        thickness: 5.2,
                        samples: max(10, detail.eyeCornerSamples * 3)
                    )
                case .sleepy:
                    polygon = OlympusGeometry.pill(
                        origin: origin,
                        ax: ax,
                        ay: ay,
                        width: 24,
                        height: 13 * pose.blink,
                        radius: 6,
                        cornerSamples: detail.eyeCornerSamples
                    )
                case .surprised:
                    polygon = OlympusGeometry.ellipse(
                        origin: origin,
                        ax: ax,
                        ay: ay,
                        rx: 14,
                        ry: 19 * pose.blink,
                        samples: detail.ellipseSamples
                    )
                case .squint:
                    polygon = OlympusGeometry.pill(
                        origin: origin,
                        ax: ax,
                        ay: ay,
                        width: 26,
                        height: 8 * pose.blink,
                        radius: 4,
                        cornerSamples: detail.eyeCornerSamples
                    )
                }
            }
            if !polygon.isEmpty { eyePolygons.append(polygon) }
        }

        // 4. Held prop (Zeus's bolt), extruded around its own centre.
        var prop: [OlympusFrame.FillGroup] = []
        if !pose.hideProp {
            prop = buildGroups(parts: parts.filter { $0.role == .prop }, palette: palette) { part in
                guard case .prop(
                    let outline,
                    let center,
                    let baseRotation,
                    let scale,
                    let halfThickness
                ) = part.shape else { return [] }
                let propMatrix = model
                    * OlympusMat4.translation(center.x, center.y, center.z)
                    * OlympusMat4.rotationZ((baseRotation + pose.propRotation) * deg)
                    * OlympusMat4.scale(scale.x, scale.y, scale.z)
                return OlympusGeometry.extrude(
                    outline: outline,
                    matrix: propMatrix,
                    halfThickness: halfThickness,
                    view: view
                )
            }
        }

        // 5. Hands last, so the right hand overlaps the bolt's lower tip.
        let hands = buildGroups(
            parts: parts.filter { $0.role == .handLeft || $0.role == .handRight },
            palette: palette
        ) { part in
            guard case .ellipsoid(let center, let radii) = part.shape else { return [] }
            let offset = part.role == .handLeft ? pose.handLeftOffset : pose.handRightOffset
            let handMatrix = model * OlympusMat4.translation(
                center.x + offset.x,
                center.y + offset.y,
                center.z
            )
            return [OlympusGeometry.ellipsoid(
                center: .zero,
                radii: radii,
                matrix: handMatrix,
                view: view,
                samples: detail.handSamples
            )]
        }

        var groups = body
        groups.append(contentsOf: accessories)
        if !eyePolygons.isEmpty {
            groups.append(OlympusFrame.FillGroup(ink: .ivory, color: palette.ivory, polygons: eyePolygons))
        }
        groups.append(contentsOf: prop)
        groups.append(contentsOf: hands)

        return OlympusFrame(groups: groups, bounds: OlympusBounds.enclosing(groups))
    }

    // MARK: Pose sampling

    /// Motion for each state. Idle is a slow, grounded breathing sway with
    /// occasional double blinks; the other states layer a decaying entrance
    /// (`settle`) over a calmer loop so a state change reads even in a static
    /// screenshot-adjacent UI.
    static func pose(state: OlympusAvatarState, time t: Double, stateTime st: Double) -> OlympusPose {
        let stateTime = max(0, st)
        var pose = OlympusPose()

        switch state {
        case .idle:
            let w1 = 2 * Double.pi / 6.4
            let w2 = 2 * Double.pi / 3.2
            let w3 = 2 * Double.pi / 7.3
            let s1 = sin(w1 * t)
            let s2 = sin(w2 * t)
            let s3 = sin(w3 * t + 0.6)
            pose.rotation = OlympusVec3(
                x: 1.1 * s1,
                y: 0.9 * sin(w1 * t + 0.8),
                z: 1.0 * sin(w1 * t + 0.4)
            )
            pose.squash = OlympusVec2(x: 1 + 0.012 * s2, y: 1 - 0.012 * s2)
            pose.yOffset = 1.2 * s2
            pose.gaze = OlympusVec2(x: 1.3 * s3, y: 0.8 * sin(w3 * t + 0.3))
            pose.blink = blink(time: t, pulses: [1.10, 1.44, 4.10], period: 5.6, duration: 0.26)
            pose.handLeftOffset = OlympusVec2(x: 0.8 * sin(w2 * t + 0.5), y: 2.0 * s2)
            pose.handRightOffset = OlympusVec2(x: 0.8 * sin(w2 * t + 1.4), y: 2.0 * sin(w2 * t - 0.2))
            pose.propRotation = 1.8 * sin(w1 * t - 0.6)

        case .happy:
            let settle = self.settle(stateTime, frequency: 16, decay: 6)
            let bounce = sin(t * 5.0)
            let sway = sin(t * 2.5)
            pose.rotation = OlympusVec3(x: 0, y: 0, z: 3.0 + 1.8 * sway)
            pose.squash = OlympusVec2(x: 1.03 + 0.020 * bounce, y: 0.98 - 0.025 * bounce)
            pose.yOffset = 2.0 + 3.0 * abs(bounce) + 5.0 * settle
            pose.eyeShape = .happy
            pose.blink = 1
            pose.handLeftOffset = OlympusVec2(x: 0.6 * sway, y: 8.0 + 4.0 * bounce + 6.0 * settle)
            pose.handRightOffset = OlympusVec2(x: 0.6 * sway, y: 6.0 + 3.2 * bounce + 5.0 * settle)
            pose.propRotation = 4.0 + 3.0 * sway
            pose.accessoryLift = 1.5 + 1.5 * abs(bounce) + 2.0 * settle

        case .thinking:
            let settle = self.settle(stateTime, frequency: 14, decay: 7)
            let a = sin(0.9 * t)
            let b = sin(0.7 * t)
            let c = sin(1.1 * t)
            pose.rotation = OlympusVec3(
                x: -4.0 + 1.2 * a,
                y: 1.0 * sin(0.6 * t),
                z: -5.0 + 1.8 * b + 2.0 * settle
            )
            pose.squash = OlympusVec2(x: 1 + 0.008 * sin(0.8 * t), y: 1 - 0.008 * sin(0.8 * t))
            pose.gaze = OlympusVec2(x: -4.0 + 2.2 * c, y: 4.0 + 1.6 * sin(0.83 * t))
            pose.blink = blink(time: t, pulses: [1.9, 4.7], period: 6.0, duration: 0.28)
            pose.handLeftOffset = OlympusVec2(x: 2.0 + 1.0 * sin(1.2 * t), y: 4.0 + 2.0 * sin(1.2 * t + 0.5))
            pose.handRightOffset = OlympusVec2(x: -4.0 + 1.2 * sin(1.2 * t + 1.0), y: 10.0 + 2.2 * cos(1.2 * t))
            pose.propRotation = -6.0 + 2.0 * sin(0.8 * t)
            pose.accessoryLift = -1.0

        case .surprised:
            let settle = self.settle(stateTime, frequency: 18, decay: 6)
            let pop = exp(-stateTime * 5.0)
            let bob = sin(t * 3.2)
            pose.rotation = OlympusVec3(x: 0, y: 0, z: -2.0 + 0.8 * bob + 2.5 * settle)
            pose.squash = OlympusVec2(
                x: 0.97 - 0.015 * settle,
                y: 1.04 + 0.03 * settle + 0.008 * bob
            )
            pose.yOffset = 4.0 * settle
            pose.eyeShape = .surprised
            pose.blink = 1
            pose.handLeftOffset = OlympusVec2(x: -2.0, y: 5.0 + 5.0 * settle)
            pose.handRightOffset = OlympusVec2(x: 2.0, y: 4.0 + 4.0 * settle)
            pose.propRotation = 6.0 + 6.0 * settle
            pose.accessoryLift = 5.0 * pop + 2.0 * settle

        case .sleepy:
            let settle = self.settle(stateTime, frequency: 12, decay: 7)
            let slow = sin(t * 1.1)
            pose.rotation = OlympusVec3(
                x: -2.0 + 0.8 * slow,
                y: 0,
                z: 4.0 + 1.2 * slow + 1.5 * settle
            )
            pose.squash = OlympusVec2(x: 1.01 + 0.006 * slow, y: 0.985 - 0.008 * slow)
            pose.yOffset = -2.0 + 1.5 * slow
            pose.gaze = OlympusVec2(x: 0.8 * sin(1.1 * t + 0.6), y: -2.0 + 0.8 * slow)
            pose.eyeShape = .sleepy
            pose.blink = blink(time: t, pulses: [2.4], period: 7.0, duration: 0.55)
            pose.handLeftOffset = OlympusVec2(x: 0, y: -3.0 + 1.0 * slow)
            pose.handRightOffset = OlympusVec2(x: 0, y: -2.0 + 1.0 * slow)
            pose.propRotation = -5.0 + 1.5 * slow
            pose.accessoryLift = -1.5

        case .wave:
            let settle = self.settle(stateTime, frequency: 14, decay: 6)
            let wave = sin(t * 7.0)
            let bob = sin(t * 3.2)
            pose.rotation = OlympusVec3(
                x: 0,
                y: 0,
                z: 3.5 + 1.2 * sin(t * 2.2) + 2.0 * settle
            )
            pose.squash = OlympusVec2(x: 1.02 + 0.012 * bob, y: 0.99 - 0.015 * bob)
            pose.yOffset = 1.5 + 1.5 * bob + 3.0 * settle
            pose.eyeShape = .happy
            pose.blink = 1
            pose.handLeftOffset = OlympusVec2(
                x: -6.0 + 9.0 * wave,
                y: 46.0 + 5.0 * cos(t * 7.0) + 4.0 * settle
            )
            pose.handRightOffset = OlympusVec2(x: 0.8 * sin(t * 2.2), y: 4.0 + 1.5 * bob)
            pose.propRotation = 6.0 + 2.0 * sin(t * 2.2)
            pose.accessoryLift = 1.5 + 1.5 * bob
        }

        return pose
    }

    /// Blink envelope: 1 = fully open, lower while any pulse is active.
    /// Each pulse closes over 42% of its duration and opens over the rest,
    /// shaped by smoothstep so there is no visible snap at either end.
    static func blink(time: Double, pulses: [Double], period: Double, duration: Double) -> Double {
        guard period > 0, duration > 0, !pulses.isEmpty else { return 1 }
        let local = time - floor(time / period) * period
        var closeness = 0.0
        for start in pulses {
            var d = local - start
            if d < 0 { d += period }
            guard d >= 0, d <= duration else { continue }
            let u = d / duration
            let amount: Double
            if u < 0.42 {
                let x = u / 0.42
                amount = x * x * (3 - 2 * x)
            } else {
                let x = (u - 0.42) / 0.58
                let smooth = x * x * (3 - 2 * x)
                amount = 1 - smooth
            }
            closeness = max(closeness, amount)
        }
        return 1 - 0.90 * closeness
    }

    // MARK: Internals

    /// Root body transform: T(pos) · Rz · Ry · Rx · S(squash) then the
    /// fixed balance shift + vertical travel.
    static func modelMatrix(for pose: OlympusPose) -> OlympusMat4 {
        let rotation = OlympusMat4.rotationZ(pose.rotation.z * deg)
            * OlympusMat4.rotationY(pose.rotation.y * deg)
            * OlympusMat4.rotationX(pose.rotation.x * deg)
        let root = OlympusMat4.translation(pose.position.x, pose.position.y, 0)
            * rotation
            * OlympusMat4.scale(pose.squash.x, pose.squash.y, 1)
        return root * OlympusMat4.translation(balanceShift + pose.balanceShift, pose.yOffset, 0)
    }

    private static func settle(_ stateTime: Double, frequency: Double, decay: Double) -> Double {
        exp(-decay * stateTime) * sin(frequency * stateTime)
    }

    /// Collects polygons from parts into ink buckets (preserving part order)
    /// and emits one fill group per ink. Keeping same-ink parts in one group
    /// is what merges the nine cloud lobes into a single silhouette fill.
    private static func buildGroups(
        parts: [OlympusPart],
        palette: OlympusPalette,
        render: (OlympusPart) -> [OlympusPolygon]
    ) -> [OlympusFrame.FillGroup] {
        var order: [OlympusInk] = []
        var buckets: [OlympusInk: [OlympusPolygon]] = [:]
        for part in parts {
            let polygons = render(part)
            if polygons.isEmpty { continue }
            if buckets[part.ink] == nil {
                order.append(part.ink)
                buckets[part.ink] = []
            }
            var list = buckets[part.ink] ?? []
            list.append(contentsOf: polygons)
            buckets[part.ink] = list
        }
        return order.compactMap { ink in
            guard let polygons = buckets[ink], !polygons.isEmpty else { return nil }
            return OlympusFrame.FillGroup(
                ink: ink,
                color: palette.color(for: ink),
                polygons: polygons
            )
        }
    }
}
