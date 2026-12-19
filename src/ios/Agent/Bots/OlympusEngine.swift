//
//  OlympusEngine.swift
//  Psyche - flat-fill renderer for the Olympus Greek avatars.
//
//  Five passes, all pure functions of the runtime pose:
//      back decor → body lobes → accessory crown → [eye holes cut out]
//      → prop → hands → front decor
//
//  The construction is the same "fake 3D" trick as Grok Bot: every part is a
//  simple parametric solid (ellipsoid lobes, extruded flat outlines) projected
//  orthographically and filled flat. There are no meshes, textures, strokes,
//  gradients or shading. Overlapping same-ink solids are painted in one path
//  so the fills union into a single silhouette, and the eyes are cut out of
//  the body with destination-out rather than painted on top.
//
//  Foundation only (compiled by the standalone CI checks without SwiftUI).
//

import Foundation

// MARK: - Compatibility state names

enum OlympusAvatarState: String, CaseIterable, Identifiable, Sendable {
    case idle
    case happy
    case thinking
    case surprised
    case sleepy
    case wave

    var id: String { rawValue }

    /// The Grok-style runtime state used for this simplified preset.
    var botStateName: String {
        switch self {
        case .idle: return "idle"
        case .happy: return "happy"
        case .thinking: return "thinking"
        case .surprised: return "surprised"
        case .sleepy: return "sleeping"
        case .wave: return "showcase"
        }
    }
}

// MARK: - Detail, bounds & frame

struct OlympusDetail: Equatable, Sendable {
    let bodySamples: Int
    let handSamples: Int
    let eyeCornerSamples: Int
    let ellipseSamples: Int

    static let full = OlympusDetail(bodySamples: 48, handSamples: 30, eyeCornerSamples: 6, ellipseSamples: 28)
    static let compact = OlympusDetail(bodySamples: 24, handSamples: 18, eyeCornerSamples: 4, ellipseSamples: 18)

    static func forSize(_ size: Double) -> OlympusDetail {
        size < 48 ? .compact : .full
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

/// A complete frame in the 512×512 design canvas.
struct OlympusFrame: Equatable, Sendable {
    struct FillGroup: Equatable, Sendable {
        let ink: OlympusInk
        let color: OlympusRGB
        let polygons: [OlympusPolygon]
    }

    /// Painted before the eye holes are cut out.
    let base: [FillGroup]
    /// Painted after the eye holes are cut out (prop, hands, front decor).
    let overlay: [FillGroup]
    /// Polygons removed from the base layer (the eyes).
    let eyeHoles: [OlympusPolygon]
    let bounds: OlympusBounds
    let morph: OlympusMorph?
    let morphAmount: Double
    let rigMode: OlympusRigMode
}

// MARK: - Engine

enum OlympusEngine {
    static let canvasSize: Double = 512
    /// Grok poses are normalised to a body radius of 1 at zoom = 0.6. Our
    /// rigs are authored in ~100-unit lobes, so this maps zoom 0.6 to a
    /// ~60% icon footprint inside the 512 canvas.
    static let fitScale: Double = 1.75
    private static let deg = Double.pi / 180
    private static let accessoryHalfThickness: Double = 3.5

    // MARK: Public sampling API

    /// Renders a live runtime, advancing its simulation to `time` first.
    static func frame(
        god: OlympusGod,
        runtime: OlympusRuntime,
        time: Double,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        runtime.advance(to: time)
        return render(god: god, runtime: runtime, time: time, detail: detail)
    }

    /// Stateless convenience overload (tests, previews, exporters).
    /// `time` drives the decoration phase; `stateTime` is seconds since the
    /// state was entered and defaults to `time` ("state started at t = 0").
    static func frame(
        god: OlympusGod,
        state: OlympusAvatarState = .idle,
        time: Double = 0,
        stateTime: Double? = nil,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        frame(god: god, stateName: state.botStateName, time: time, stateTime: stateTime, detail: detail)
    }

    /// Stateless overload for any of the 53 Grok-style runtime states.
    static func frame(
        god: OlympusGod,
        stateName: String,
        time: Double = 0,
        stateTime: Double? = nil,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        let runtime = OlympusRuntime(state: stateName, at: 0)
        let st = max(0, stateTime ?? time)
        runtime.advance(to: st)
        return render(god: god, runtime: runtime, time: time, detail: detail)
    }

    static func staticFrame(
        god: OlympusGod,
        state: OlympusAvatarState = .idle,
        detail: OlympusDetail = .full
    ) -> OlympusFrame {
        frame(god: god, state: state, time: 0.6, stateTime: 0.6, detail: detail)
    }

    // MARK: Render

    private static func render(
        god: OlympusGod,
        runtime: OlympusRuntime,
        time: Double,
        detail: OlympusDetail
    ) -> OlympusFrame {
        let palette = god.palette
        let rig = god.rig
        let pose = runtime.pose
        let amount = runtime.morphAmount
        let morph = runtime.currentMorph
        let view = OlympusViewport(
            centerX: canvasSize / 2,
            centerY: canvasSize / 2,
            scale: pose.zoom * fitScale
        )

        // Root transform with the uniform "shrink to core" scale used while a
        // morph decoration is active. Everything except decor shrinks.
        // Grok offsets and squash anchor are expressed in body radii.
        let referenceRadius = rig.body.first(where: { $0.isMain })?.radii.x ?? 92
        let offset = OlympusVec2(
            x: pose.position.x * referenceRadius,
            y: pose.position.y * referenceRadius
        )
        let anchorShift = pose.squashAnchor * referenceRadius * (1 - pose.squash.y)
        let rotation = OlympusMat4.rotationZ(pose.rotation.z * deg)
            * OlympusMat4.rotationY(pose.rotation.y * deg)
            * OlympusMat4.rotationX(pose.rotation.x * deg)
        let root = OlympusMat4.translation(offset.x, offset.y, 0)
            * rotation
            * OlympusMat4.translation(0, anchorShift, 0)
            * OlympusMat4.scale(pose.squash.x, pose.squash.y, 1)
        let coreScale = max(0.30, 1 - 0.64 * amount)
        let model = root * OlympusMat4.scale(coreScale, coreScale, 1)
            * OlympusMat4.translation(rig.balanceX, 0, 0)

        var base: [OlympusFrame.FillGroup] = []
        var overlay: [OlympusFrame.FillGroup] = []
        var holes: [OlympusPolygon] = []

        // 0. Decorations behind the core.
        let decorCenter = OlympusGeometry.projectPoint(root, .zero, view: view)
        let decorScale = view.scale * (0.55 + 0.45 * amount)
        let decorShapes: [OlympusDecorShape]
        if let morph, amount > 0.02 {
            decorShapes = OlympusDecor.shapes(kind: morph, time: time, center: decorCenter, scale: decorScale)
        } else {
            decorShapes = []
        }
        appendDecor(decorShapes.filter { $0.layer == .back }, palette: palette, to: &base)

        // 1. Body lobes, all in the body ink so overlaps union.
        var bodyPolygons: [OlympusPolygon] = []
        for lobe in rig.body {
            let poly = OlympusGeometry.ellipsoid(
                center: lobe.center,
                radii: lobe.radii,
                matrix: model,
                view: view,
                samples: lobe.isMain ? detail.bodySamples : max(16, detail.bodySamples * 3 / 4)
            )
            if poly.count >= 3 { bodyPolygons.append(poly) }
        }
        if !bodyPolygons.isEmpty {
            let coreInk: OlympusInk = (morph != nil && amount > 0.5) ? palette.decorInk : .body
            base.append(group(coreInk, palette: palette, bodyPolygons))
        }

        // 2. Accessory crown, extruded flat outlines at accessoryZ.
        if amount < 0.55 && !rig.accessory.isEmpty {
            let planeMatrix = model * OlympusMat4.translation(0, 0, rig.accessoryZ)
            var accessoryPolygons: [OlympusPolygon] = []
            for outline in rig.accessory {
                accessoryPolygons.append(contentsOf: OlympusGeometry.extrude(
                    outline: outline,
                    matrix: planeMatrix,
                    halfThickness: accessoryHalfThickness,
                    view: view
                ))
            }
            if !accessoryPolygons.isEmpty {
                base.append(group(.accent, palette: palette, accessoryPolygons))
            }
        }

        // 3. Eye holes (cut out of the body; hidden while the badge morphs).
        if amount < 0.5 {
            holes = OlympusFace.holes(
                expression: runtime.currentExpression,
                lids: pose.lids,
                placement: rig.eyes,
                matrix: model,
                view: view
            )
        }

        // 4. Held prop, extruded around its own centre.
        if amount < 0.45, let prop = rig.prop {
            let propMatrix = model
                * OlympusMat4.translation(prop.center.x, prop.center.y, prop.center.z)
                * OlympusMat4.rotationZ(prop.rotationZDegrees * deg)
                * OlympusMat4.scale(prop.scaleX, prop.scaleY, 1)
            var propPolygons: [OlympusPolygon] = []
            for outline in prop.outlines {
                propPolygons.append(contentsOf: OlympusGeometry.extrude(
                    outline: outline,
                    matrix: propMatrix,
                    halfThickness: prop.halfThickness,
                    view: view
                ))
            }
            if !propPolygons.isEmpty {
                overlay.append(group(.accent, palette: palette, propPolygons))
            }
        }

        // 5. Hands last so the right hand overlaps the held prop.
        if amount < 0.45 {
            var handPolygons: [OlympusPolygon] = []
            for hand in [rig.handLeft, rig.handRight] {
                let handMatrix = model * OlympusMat4.translation(hand.center.x, hand.center.y, hand.center.z)
                let poly = OlympusGeometry.ellipsoid(
                    center: .zero,
                    radii: hand.radii,
                    matrix: handMatrix,
                    view: view,
                    samples: detail.handSamples
                )
                if poly.count >= 3 { handPolygons.append(poly) }
            }
            if !handPolygons.isEmpty {
                overlay.append(group(.body, palette: palette, handPolygons))
            }
        }

        // 6. Decorations in front of the core (pencil scribble, bang, chevrons).
        appendDecor(decorShapes.filter { $0.layer == .front }, palette: palette, to: &overlay)

        let all = base + overlay
        return OlympusFrame(
            base: base,
            overlay: overlay,
            eyeHoles: holes,
            bounds: OlympusBounds.enclosing(all),
            morph: morph,
            morphAmount: amount,
            rigMode: runtime.rigMode
        )
    }

    // MARK: Helpers

    private static func group(_ ink: OlympusInk, palette: OlympusPalette, _ polygons: [OlympusPolygon]) -> OlympusFrame.FillGroup {
        // Drop numerical slivers: zero-width satellites / collapsed rays would
        // otherwise produce degenerate paths that the nonzero fill ignores.
        let clean = polygons.filter { $0.count >= 3 && abs(OlympusGeometry.signedArea($0)) > 0.01 }
        return OlympusFrame.FillGroup(ink: ink, color: palette.color(for: ink), polygons: clean)
    }

    private static func appendDecor(
        _ shapes: [OlympusDecorShape],
        palette: OlympusPalette,
        to groups: inout [OlympusFrame.FillGroup]
    ) {
        guard !shapes.isEmpty else { return }
        // Keep source order, but merge consecutive shapes of the same ink so
        // overlapping dots / bars union under the nonzero rule.
        var currentInk: OlympusInk?
        var current: [OlympusPolygon] = []
        func flush() {
            guard let ink = currentInk, !current.isEmpty else { return }
            groups.append(group(ink, palette: palette, current))
            current = []
            currentInk = nil
        }
        for shape in shapes {
            let ink: OlympusInk = shape.ink == .ivory ? palette.decorInk : shape.ink
            if currentInk != ink { flush() }
            currentInk = ink
            current.append(shape.polygon)
        }
        flush()
    }
}
