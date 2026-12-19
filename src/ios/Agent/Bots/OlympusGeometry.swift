//
//  OlympusGeometry.swift
//  Psyche - parametric 3D → flat-fill projection for the Olympus avatars.
//
//  The Grok Bot look comes from constructing each avatar out of a handful of
//  3D primitives (ellipsoids, extruded outlines), projecting them with an
//  orthographic camera, and filling the projected silhouettes flat. There is
//  no mesh renderer and no stored artwork: every frame is computed from the
//  rig plus a pose, which is what makes `OlympusEngine.frame(...)` a pure,
//  deterministic function of time.
//
//  Foundation only — the standalone CI checks compile this file without
//  SwiftUI.
//

import Foundation

// MARK: - Small value types

struct OlympusVec2: Equatable, Sendable {
    var x: Double
    var y: Double

    static let zero = OlympusVec2(x: 0, y: 0)
}

struct OlympusVec3: Equatable, Sendable {
    var x: Double
    var y: Double
    var z: Double

    static let zero = OlympusVec3(x: 0, y: 0, z: 0)
}

/// Row-major 4×4 matrix, column-vector convention. `A * B` applies `B` first.
struct OlympusMat4: Equatable, Sendable {
    var m: [Double]

    init(_ m: [Double]) {
        self.m = m
    }

    static let identity = OlympusMat4([
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    ])

    static func translation(_ x: Double, _ y: Double, _ z: Double) -> OlympusMat4 {
        OlympusMat4([
            1, 0, 0, x,
            0, 1, 0, y,
            0, 0, 1, z,
            0, 0, 0, 1,
        ])
    }

    static func scale(_ x: Double, _ y: Double, _ z: Double) -> OlympusMat4 {
        OlympusMat4([
            x, 0, 0, 0,
            0, y, 0, 0,
            0, 0, z, 0,
            0, 0, 0, 1,
        ])
    }

    static func rotationX(_ radians: Double) -> OlympusMat4 {
        let c = cos(radians)
        let s = sin(radians)
        return OlympusMat4([
            1, 0, 0, 0,
            0, c, -s, 0,
            0, s, c, 0,
            0, 0, 0, 1,
        ])
    }

    static func rotationY(_ radians: Double) -> OlympusMat4 {
        let c = cos(radians)
        let s = sin(radians)
        return OlympusMat4([
            c, 0, s, 0,
            0, 1, 0, 0,
            -s, 0, c, 0,
            0, 0, 0, 1,
        ])
    }

    static func rotationZ(_ radians: Double) -> OlympusMat4 {
        let c = cos(radians)
        let s = sin(radians)
        return OlympusMat4([
            c, -s, 0, 0,
            s, c, 0, 0,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ])
    }

    static func * (lhs: OlympusMat4, rhs: OlympusMat4) -> OlympusMat4 {
        var out = [Double](repeating: 0, count: 16)
        for r in 0..<4 {
            for c in 0..<4 {
                var sum = 0.0
                for k in 0..<4 {
                    sum += lhs.m[r * 4 + k] * rhs.m[k * 4 + c]
                }
                out[r * 4 + c] = sum
            }
        }
        return OlympusMat4(out)
    }

    func transformPoint(_ p: OlympusVec3) -> OlympusVec3 {
        OlympusVec3(
            x: m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3],
            y: m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7],
            z: m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11]
        )
    }

    func transformVector(_ v: OlympusVec3) -> OlympusVec3 {
        OlympusVec3(
            x: m[0] * v.x + m[1] * v.y + m[2] * v.z,
            y: m[4] * v.x + m[5] * v.y + m[6] * v.z,
            z: m[8] * v.x + m[9] * v.y + m[10] * v.z
        )
    }
}

/// 2D polygon in the 512×512 design canvas (origin top-left, y down).
typealias OlympusPolygon = [OlympusVec2]

struct OlympusViewport: Equatable, Sendable {
    var centerX: Double
    var centerY: Double
    var scale: Double
}

// MARK: - Projection primitives

enum OlympusGeometry {
    static let deg = Double.pi / 180

    /// Orthographic projection: the camera looks straight down model −Z.
    /// Screen Y is flipped so model +Y is up.
    static func projectPoint(_ matrix: OlympusMat4, _ point: OlympusVec3, view: OlympusViewport) -> OlympusVec2 {
        let q = matrix.transformPoint(point)
        return OlympusVec2(x: view.centerX + q.x * view.scale, y: view.centerY - q.y * view.scale)
    }

    static func projectVector(_ matrix: OlympusMat4, _ vector: OlympusVec3, view: OlympusViewport) -> OlympusVec2 {
        let q = matrix.transformVector(vector)
        return OlympusVec2(x: q.x * view.scale, y: -q.y * view.scale)
    }

    // MARK: Polygon helpers

    static func signedArea(_ polygon: OlympusPolygon) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var area = 0.0
        for i in 0..<polygon.count {
            let p = polygon[i]
            let q = polygon[(i + 1) % polygon.count]
            area += p.x * q.y - q.x * p.y
        }
        return area / 2
    }

    /// Same-direction winding everywhere is what lets one nonzero-filled path
    /// union overlapping primitives (cloud lobes, crown pieces, extruded bolt
    /// caps and side walls) instead of cancelling them out.
    static func normalized(_ polygon: OlympusPolygon) -> OlympusPolygon {
        guard polygon.count >= 3 else { return [] }
        return signedArea(polygon) < 0 ? polygon.reversed() : polygon
    }

    // MARK: Ellipsoid silhouette

    /// Projects an ellipsoid's silhouette exactly: the image of the unit
    /// sphere under `matrix` is an ellipse whose 2×2 covariance is B·Bᵀ.
    /// Computing its eigen-decomposition gives the screen-space semi-axes and
    /// rotation without sampling a mesh.
    static func ellipsoid(
        center: OlympusVec3,
        radii: OlympusVec3,
        matrix: OlympusMat4,
        view: OlympusViewport,
        samples: Int
    ) -> OlympusPolygon {
        let c = projectPoint(matrix, center, view: view)
        let s = view.scale
        let m = matrix.m
        let bx = [m[0] * radii.x * s, m[1] * radii.y * s, m[2] * radii.z * s]
        let by = [-m[4] * radii.x * s, -m[5] * radii.y * s, -m[6] * radii.z * s]

        let a = bx[0] * bx[0] + bx[1] * bx[1] + bx[2] * bx[2]
        let b = bx[0] * by[0] + bx[1] * by[1] + bx[2] * by[2]
        let cc = by[0] * by[0] + by[1] * by[1] + by[2] * by[2]
        let trace = a + cc
        let det = max(0, a * cc - b * b)
        let disc = sqrt(max(0, trace * trace / 4 - det))
        let l1 = trace / 2 + disc
        let l2 = max(0, trace / 2 - disc)
        let theta = 0.5 * atan2(2 * b, a - cc)
        let ct = cos(theta)
        let st = sin(theta)
        let rx = sqrt(max(0, l1))
        let ry = sqrt(max(0, l2))

        let count = max(8, samples)
        var pts: OlympusPolygon = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(count) * Double.pi * 2
            let ex = rx * cos(t)
            let ey = ry * sin(t)
            pts.append(OlympusVec2(
                x: c.x + ct * ex - st * ey,
                y: c.y + st * ex + ct * ey
            ))
        }
        return normalized(pts)
    }

    // MARK: Extrusion

    /// Extrudes a planar outline (model units) along local ±Z and projects
    /// both caps plus every side wall. Same-direction winding makes the
    /// overlapping pieces fill as one solid silhouette.
    static func extrude(
        outline: OlympusPolygon,
        matrix: OlympusMat4,
        halfThickness: Double,
        view: OlympusViewport
    ) -> [OlympusPolygon] {
        guard outline.count >= 3 else { return [] }
        let front = outline.map {
            projectPoint(matrix, OlympusVec3(x: $0.x, y: $0.y, z: halfThickness), view: view)
        }
        let back = outline.map {
            projectPoint(matrix, OlympusVec3(x: $0.x, y: $0.y, z: -halfThickness), view: view)
        }

        var polygons: [OlympusPolygon] = []
        let frontCap = normalized(front)
        if !frontCap.isEmpty { polygons.append(frontCap) }
        let backCap = normalized(back)
        if !backCap.isEmpty { polygons.append(backCap) }
        for i in 0..<outline.count {
            let j = (i + 1) % outline.count
            let quad = [front[i], front[j], back[j], back[i]]
            if abs(signedArea(quad)) > 1e-4 {
                let normalizedQuad = normalized(quad)
                if !normalizedQuad.isEmpty { polygons.append(normalizedQuad) }
            }
        }
        return polygons
    }

    // MARK: Eye-local flat shapes

    /// Rounded rectangle centred on the origin, CCW in local (u, v) space.
    /// With radius = width/2 it is a vertical pill; when width > height it
    /// becomes the horizontal closed-eye capsule.
    static func roundedRect(width: Double, height: Double, radius: Double, cornerSamples: Int) -> OlympusPolygon {
        let hw = abs(width) / 2
        let hh = abs(height) / 2
        let r = min(max(radius, 0), min(hw, hh))
        let n = max(2, cornerSamples)
        if r <= 1e-9 {
            return [
                OlympusVec2(x: -hw, y: -hh),
                OlympusVec2(x: hw, y: -hh),
                OlympusVec2(x: hw, y: hh),
                OlympusVec2(x: -hw, y: hh),
            ]
        }
        let corners: [(cx: Double, cy: Double, start: Double)] = [
            (hw - r, hh - r, 0),
            (-(hw - r), hh - r, Double.pi / 2),
            (-(hw - r), -(hh - r), Double.pi),
            (hw - r, -(hh - r), 3 * Double.pi / 2),
        ]
        var pts: OlympusPolygon = []
        for corner in corners {
            for step in 0...n {
                let a = corner.start + Double(step) / Double(n) * (Double.pi / 2)
                pts.append(OlympusVec2(x: corner.cx + r * cos(a), y: corner.cy + r * sin(a)))
            }
        }
        return pts
    }

    /// Maps a shape defined in eye-local (u, v) units through the projected
    /// eye basis. `origin`/`ax`/`ay` already live in canvas units.
    static func mapLocal(
        _ local: OlympusPolygon,
        origin: OlympusVec2,
        ax: OlympusVec2,
        ay: OlympusVec2
    ) -> OlympusPolygon {
        local.map {
            OlympusVec2(
                x: origin.x + $0.x * ax.x + $0.y * ay.x,
                y: origin.y + $0.x * ax.y + $0.y * ay.y
            )
        }
    }

    static func pill(
        origin: OlympusVec2,
        ax: OlympusVec2,
        ay: OlympusVec2,
        width: Double,
        height: Double,
        radius: Double,
        cornerSamples: Int
    ) -> OlympusPolygon {
        let local = roundedRect(width: width, height: height, radius: radius, cornerSamples: cornerSamples)
        return normalized(mapLocal(local, origin: origin, ax: ax, ay: ay))
    }

    static func ellipse(
        origin: OlympusVec2,
        ax: OlympusVec2,
        ay: OlympusVec2,
        rx: Double,
        ry: Double,
        samples: Int
    ) -> OlympusPolygon {
        let count = max(8, samples)
        var local: OlympusPolygon = []
        local.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(count) * Double.pi * 2
            local.append(OlympusVec2(x: rx * cos(t), y: ry * sin(t)))
        }
        return normalized(mapLocal(local, origin: origin, ax: ax, ay: ay))
    }

    /// Closed happy eye: an arch-shaped band (∩) sampled in eye-local space.
    static func happyArc(
        origin: OlympusVec2,
        ax: OlympusVec2,
        ay: OlympusVec2,
        width: Double,
        height: Double,
        thickness: Double,
        samples: Int
    ) -> OlympusPolygon {
        let n = max(4, samples)
        var local: OlympusPolygon = []
        local.reserveCapacity((n + 1) * 2)
        for i in 0...n {
            let a = Double.pi * (0.10 + 0.80 * Double(i) / Double(n))
            let x = -cos(a) * width / 2
            let y = -sin(a) * height * 0.45 + height * 0.35
            let nx = cos(a) * thickness
            let ny = sin(a) * thickness
            local.append(OlympusVec2(x: x - nx, y: y - ny))
        }
        for i in stride(from: n, through: 0, by: -1) {
            let a = Double.pi * (0.10 + 0.80 * Double(i) / Double(n))
            let x = -cos(a) * width / 2
            let y = -sin(a) * height * 0.45 + height * 0.35
            let nx = cos(a) * thickness
            let ny = sin(a) * thickness
            local.append(OlympusVec2(x: x + nx, y: y + ny))
        }
        return normalized(mapLocal(local, origin: origin, ax: ax, ay: ay))
    }
}
