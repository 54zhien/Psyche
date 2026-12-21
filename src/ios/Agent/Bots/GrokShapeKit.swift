//
//  GrokShapeKit.swift
//  Psyche — Grok Bot body silhouette geometry for all 25 official shapes.
//
//  Ported from the official Grok Bot web runtime (shape builders + tJ/tZ
//  projection). The compact geometry table in GrokShapeGeometry.generated.swift
//  stores every shape's 3-D body in normalised sphere units and bakes the
//  official rest orientation (baseEulerDeg) into the static models:
//
//    * rest silhouette at rotation 0/0/0 == official shape-data rest paths
//    * pose rotation (degrees, pitch X / yaw Y / roll Z) is applied on top of rest
//      in the module's exact tZ order: yaw around +Y, then pitch around +X, then
//      roll around +Z (viewer-frame pre-multiplication over the baked rest pose)
//    * screen space is the 512×512 canvas with +x right, +y DOWN, default zoom 0.6
//
//  Module mapping (yin `rw`/`tJ` body renderer):
//    * shape builders use the original design canvas centre 114.2705; each model
//      is normalised to radius-1 sphere units by tO(size, 1024) = max(.2,size)*
//      (0.36*1024/1.18), and the compact table stores those normalised coords
//    * per frame the intermediate body canvas is
//      pix = max(8, round(canvas * zoom / 0.71875)); at canvas 512, zoom .6 -> 427
//    * non-sphere body transform: scale S = tO(size, pix) = size * pix * .36/1.18,
//      projected around canvas/2; sphere uses radius zoom*canvas/2 = 153.6
//    * squash/offset/zoom use the player's rC mapping (offset in body radii);
//      at rest all shapes centre on (256, 256) and align with recipe eyeMetrics
//    * rotation Euler order matches tZ (yaw +Y -> pitch +X -> roll +Z, scene frame)
//
//  Foundation only · iOS 16+ · Swift 6 Sendable-safe · no mutable globals.

import Foundation

public enum GrokShape: String, CaseIterable, Hashable, Sendable {
    case sphere
    case cloud
    case square
    case sparkle
    case clover
    case heartChubby
    case starFlower
    case teardrop
    case tablet
    case wedge
    case house
    case star6
    case pebble
    case bean
    case egg
    case squircle
    case capsule
    case cylinder
    case hex
    case gem
    case crystal
    case shield
    case dome
    case arch
    case leaf
}

public struct GrokShapePose: Equatable, Sendable {
    /// Pose rotation in degrees: pitch around +X, yaw around +Y, roll around +Z.
    public var rotationPitch: Double
    public var rotationYaw: Double
    public var rotationRoll: Double
    public var squashX: Double
    public var squashY: Double
    public var squashAnchor: Double
    public var zoom: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(
        rotationPitch: Double = 0,
        rotationYaw: Double = 0,
        rotationRoll: Double = 0,
        squashX: Double = 1,
        squashY: Double = 1,
        squashAnchor: Double = 0,
        zoom: Double = 0.6,
        offsetX: Double = 0,
        offsetY: Double = 0
    ) {
        self.rotationPitch = rotationPitch
        self.rotationYaw = rotationYaw
        self.rotationRoll = rotationRoll
        self.squashX = squashX
        self.squashY = squashY
        self.squashAnchor = squashAnchor
        self.zoom = zoom
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

public struct GrokShapePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum GrokShapeKit {
    /// Official 512×512 render canvas.
    public static let canvasSize: Double = 512

    // MARK: - Geometry primitives

    private struct Vec2: Sendable {
        var x: Double
        var y: Double
    }

    private struct Vec3: Sendable {
        var x: Double
        var y: Double
        var z: Double
    }

    private struct Ball: Sendable {
        var x: Double
        var y: Double
        var z: Double
        var r: Double
    }

    private struct ProfilePoint: Sendable {
        var y: Double
        var r: Double
    }

    private enum ModelKind: Sendable {
        case sphere
        case revolve([ProfilePoint])
        case solid([Vec3])
        case balls([Ball])
        case rings([[Vec3]])
    }

    private struct Model: Sendable {
        var size: Double
        var kind: ModelKind
    }

    /// Column-major 3×3 rotation matrix.
    private struct Mat3: Sendable {
        var c0: Vec3
        var c1: Vec3
        var c2: Vec3

        func apply(_ v: Vec3) -> Vec3 {
            Vec3(
                x: c0.x * v.x + c1.x * v.y + c2.x * v.z,
                y: c0.y * v.x + c1.y * v.y + c2.y * v.z,
                z: c0.z * v.x + c1.z * v.y + c2.z * v.z
            )
        }

        /// Returns self * rhs.
        func concatenating(_ rhs: Mat3) -> Mat3 {
            Mat3(c0: apply(rhs.c0), c1: apply(rhs.c1), c2: apply(rhs.c2))
        }
    }

    // MARK: - Official rest orientation

    private static let restRotationPitch = -15.896271043294888
    private static let restRotationYaw = 33.29315635042974
    private static let restRotationRoll = 25.38480127460161

    private static func rotationMatrix(pitch: Double, yaw: Double, roll: Double) -> Mat3 {
        let deg = Double.pi / 180.0
        let cy = cos(yaw * deg), sy = sin(yaw * deg)
        let cp = cos(pitch * deg), sp = sin(pitch * deg)
        let cr = cos(roll * deg), sr = sin(roll * deg)

        func column(_ x: Double, _ y: Double, _ z: Double) -> Vec3 {
            let c = x * cy + z * sy
            let f = z * cy - x * sy
            let g = y * cp - f * sp
            let m = f * cp + y * sp
            return Vec3(x: c * cr - g * sr, y: c * sr + g * cr, z: m)
        }

        return Mat3(
            c0: column(1, 0, 0),
            c1: column(0, 1, 0),
            c2: column(0, 0, 1)
        )
    }

    private static let restMatrix: Mat3 = rotationMatrix(
        pitch: restRotationPitch,
        yaw: restRotationYaw,
        roll: restRotationRoll
    )

    private static let ring64Sin: [Double] = (0..<64).map {
        sin(Double($0) * 2.0 * Double.pi / 64.0)
    }
    private static let ring64Cos: [Double] = (0..<64).map {
        cos(Double($0) * 2.0 * Double.pi / 64.0)
    }

    // MARK: - Public silhouette

    /// Returns `samples` boundary points in 512×512 canvas coordinates (+y down),
    /// ordered by increasing angle around the body origin.
    public static func silhouette(
        shape: GrokShape,
        pose: GrokShapePose = GrokShapePose(),
        samples: Int = 160
    ) -> [GrokShapePoint] {
        guard samples > 0 else { return [] }

        let canvas = canvasSize
        let half = canvas / 2.0
        let zoom = pose.zoom
        let zoomHalf = zoom * half
        let cx = half + pose.offsetX * zoomHalf
        let cy = half - pose.offsetY * zoomHalf - (1.0 - pose.squashY) * pose.squashAnchor * zoomHalf

        if shape == .sphere {
            let r = zoomHalf
            let ax = abs(pose.squashX) * r
            let ay = abs(pose.squashY) * r
            let step = 2.0 * Double.pi / Double(samples)
            var points = [GrokShapePoint]()
            points.reserveCapacity(samples)
            for k in 0..<samples {
                let a = Double(k) * step
                points.append(GrokShapePoint(
                    x: cx + cos(a) * ax,
                    y: cy + sin(a) * ay
                ))
            }
            return points
        }

        guard let model = models[shape] else { return [] }

        let ratio = canvas * zoom / 0.71875
        let pix = max(8.0, floor(ratio + 0.5))
        let size = max(0.2, model.size)
        let scale = pix * size * (0.36 / 1.18)
        let sx = pose.squashX
        let sy = pose.squashY
        let poseMatrix = rotationMatrix(
            pitch: pose.rotationPitch,
            yaw: pose.rotationYaw,
            roll: pose.rotationRoll
        )

        let step = 2.0 * Double.pi / Double(samples)
        var dirX = [Double](repeating: 0, count: samples)
        var dirY = [Double](repeating: 0, count: samples)
        for k in 0..<samples {
            let a = Double(k) * step
            dirX[k] = cos(a)
            dirY[k] = sin(a)
        }

        var best = [Double](repeating: 0, count: samples)
        var origin = Vec2(x: 0, y: 0)

        switch model.kind {
        case .sphere:
            break

        case .revolve(let profile):
            // Exact convex-hull support sampling for surfaces of revolution:
            // evaluate the best ring + nearest 64-gon vertex per support normal,
            // then take the hull of those exact boundary points. This avoids
            // projecting/sorting ~6,000 3-D ring vertices every frame.
            let effective = poseMatrix.concatenating(restMatrix)
            let e1 = Vec2(x: effective.c0.x, y: -effective.c0.y)
            let e3 = Vec2(x: effective.c2.x, y: -effective.c2.y)
            let ey = Vec2(x: effective.c1.x, y: -effective.c1.y)
            let normalCount = 512
            let ringStep = 2.0 * Double.pi / 64.0
            var supportPoints: [Vec2] = []
            supportPoints.reserveCapacity(normalCount)

            for m in 0..<normalCount {
                let a = Double(m) / Double(normalCount) * 2.0 * Double.pi
                let dx = cos(a), dy = sin(a)
                let d1 = dx * e1.x + dy * e1.y
                let d3 = dx * e3.x + dy * e3.y
                let cyDot = dx * ey.x + dy * ey.y

                var theta = atan2(d1, d3)
                if theta < 0 { theta += 2.0 * Double.pi }
                let idx = Int(floor(theta / ringStep + 0.5)) % 64

                let c0 = ((idx - 1) % 64 + 64) % 64
                let c1 = idx
                let c2 = (idx + 1) % 64
                let s0 = ring64Sin[c0], k0 = ring64Cos[c0]
                let s1 = ring64Sin[c1], k1 = ring64Cos[c1]
                let s2 = ring64Sin[c2], k2 = ring64Cos[c2]
                let candV0 = s0 * d1 + k0 * d3
                let candV1 = s1 * d1 + k1 * d3
                let candV2 = s2 * d1 + k2 * d3
                let candX0 = s0 * e1.x + k0 * e3.x
                let candX1 = s1 * e1.x + k1 * e3.x
                let candX2 = s2 * e1.x + k2 * e3.x
                let candY0 = s0 * e1.y + k0 * e3.y
                let candY1 = s1 * e1.y + k1 * e3.y
                let candY2 = s2 * e1.y + k2 * e3.y

                var bestValue = -Double.infinity
                var bx = 0.0
                var by = 0.0
                for point in profile {
                    let y = point.y
                    let r = point.r
                    let base = y * cyDot
                    let ox = y * ey.x
                    let oy = y * ey.y
                    if r < 1e-12 {
                        if base > bestValue {
                            bestValue = base
                            bx = ox
                            by = oy
                        }
                    } else {
                        var v = base + r * candV0
                        if v > bestValue {
                            bestValue = v
                            bx = ox + r * candX0
                            by = oy + r * candY0
                        }
                        v = base + r * candV1
                        if v > bestValue {
                            bestValue = v
                            bx = ox + r * candX1
                            by = oy + r * candY1
                        }
                        v = base + r * candV2
                        if v > bestValue {
                            bestValue = v
                            bx = ox + r * candX2
                            by = oy + r * candY2
                        }
                    }
                }
                supportPoints.append(Vec2(x: bx, y: by))
            }
            let hull = convexHull(supportPoints)
            scanHull(hull, dirX: dirX, dirY: dirY, best: &best)

        case .solid(let points):
            var projected: [Vec2] = []
            projected.reserveCapacity(points.count)
            for point in points {
                let q = poseMatrix.apply(point)
                projected.append(Vec2(x: q.x, y: -q.y))
            }
            let hull = convexHull(projected)
            scanHull(hull, dirX: dirX, dirY: dirY, best: &best)

        case .balls(let balls):
            var projected: [(center: Vec2, radius: Double)] = []
            projected.reserveCapacity(balls.count)
            var ox = 0.0
            var oy = 0.0
            for ball in balls {
                let q = poseMatrix.apply(Vec3(x: ball.x, y: ball.y, z: ball.z))
                let p = Vec2(x: q.x, y: -q.y)
                projected.append((center: p, radius: ball.r))
                ox += p.x
                oy += p.y
            }
            if !projected.isEmpty {
                ox /= Double(projected.count)
                oy /= Double(projected.count)
            }
            origin = Vec2(x: ox, y: oy)
            for k in 0..<samples {
                let dx = dirX[k]
                let dy = dirY[k]
                var radius = 0.0
                for item in projected {
                    let bx = item.center.x - ox
                    let by = item.center.y - oy
                    let dot = dx * bx + dy * by
                    let disc = dot * dot - (bx * bx + by * by) + item.radius * item.radius
                    if disc <= 0 { continue }
                    let h = dot + sqrt(disc)
                    if h > radius { radius = h }
                }
                best[k] = radius
            }

        case .rings(let rings):
            var screenRings: [[Vec2]] = []
            screenRings.reserveCapacity(rings.count)
            var angleRings: [[Double]] = []
            angleRings.reserveCapacity(rings.count)
            for ring in rings {
                var screenRing: [Vec2] = []
                screenRing.reserveCapacity(ring.count)
                var angleRing: [Double] = []
                angleRing.reserveCapacity(ring.count)
                for point in ring {
                    let q = poseMatrix.apply(point)
                    let p = Vec2(x: q.x, y: -q.y)
                    screenRing.append(p)
                    var a = atan2(p.y, p.x)
                    if a < 0 { a += 2.0 * Double.pi }
                    angleRing.append(a)
                }
                screenRings.append(screenRing)
                angleRings.append(angleRing)
            }
            if let first = screenRings.first, !first.isEmpty {
                let n = first.count
                for r in 0..<screenRings.count {
                    let ring = screenRings[r]
                    let angles = angleRings[r]
                    for i in 0..<n {
                        let j = (i + 1) % n
                        scanAngularEdge(
                            ring[i], ring[j], angles[i], angles[j],
                            dirX: dirX, dirY: dirY, step: step, best: &best
                        )
                    }
                    if r + 1 < screenRings.count {
                        let next = screenRings[r + 1]
                        let nextAngles = angleRings[r + 1]
                        for i in 0..<n {
                            scanAngularEdge(
                                ring[i], next[i], angles[i], nextAngles[i],
                                dirX: dirX, dirY: dirY, step: step, best: &best
                            )
                        }
                    }
                }
            }
        }

        // Defensive neighbour fill if any ray missed a boundary (e.g. malformed data).
        for k in 0..<samples where !(best[k] > 0) {
            var d = 1
            while d < samples {
                let a = (k - d + samples) % samples
                if best[a] > 0 {
                    best[k] = best[a]
                    break
                }
                let b = (k + d) % samples
                if best[b] > 0 {
                    best[k] = best[b]
                    break
                }
                d += 1
            }
            if !(best[k] > 0) { best[k] = 0 }
        }

        var points = [GrokShapePoint]()
        points.reserveCapacity(samples)
        for k in 0..<samples {
            let radius = best[k]
            let ux = origin.x + dirX[k] * radius
            let uy = origin.y + dirY[k] * radius
            points.append(GrokShapePoint(
                x: cx + sx * scale * ux,
                y: cy + sy * scale * uy
            ))
        }
        return points
    }

    // MARK: - Radial scanning

    private static func convexHull(_ input: [Vec2]) -> [Vec2] {
        guard input.count >= 3 else { return input }
        let pts = input.sorted {
            $0.x < $1.x || ($0.x == $1.x && $0.y < $1.y)
        }

        func cross(_ o: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
            return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }

        var lower: [Vec2] = []
        lower.reserveCapacity(pts.count)
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }

        var upper: [Vec2] = []
        upper.reserveCapacity(pts.count)
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }

        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }

    private static func scanHull(
        _ hull: [Vec2],
        dirX: [Double],
        dirY: [Double],
        best: inout [Double]
    ) {
        let n = hull.count
        guard n >= 2 else { return }
        let samples = best.count
        for k in 0..<samples {
            let dx = dirX[k]
            let dy = dirY[k]
            var b = best[k]
            for i in 0..<n {
                let p = hull[i]
                let q = hull[(i + 1) % n]
                let a = q.x - p.x
                let c = q.y - p.y
                let den = dx * c - dy * a
                if abs(den) < 1e-12 { continue }
                let t = (p.x * c - p.y * a) / den
                let u = (p.x * dy - p.y * dx) / den
                if t > b && u >= -1e-7 && u <= 1.0 + 1e-7 {
                    b = t
                }
            }
            best[k] = b
        }
    }

    private static func scanAngularEdge(
        _ p: Vec2,
        _ q: Vec2,
        _ angleP: Double,
        _ angleQ: Double,
        dirX: [Double],
        dirY: [Double],
        step: Double,
        best: inout [Double]
    ) {
        let samples = best.count
        var delta = angleQ - angleP
        if delta > Double.pi {
            delta -= 2.0 * Double.pi
        } else if delta < -Double.pi {
            delta += 2.0 * Double.pi
        }
        let end = angleP + delta
        let lo = min(angleP, end)
        let hi = max(angleP, end)
        let k0 = Int(ceil(lo / step - 1e-9))
        let k1 = Int(floor(hi / step + 1e-9))
        if k1 < k0 { return }
        if k1 - k0 > samples { return }

        let a = q.x - p.x
        let b = q.y - p.y
        if abs(a) < 1e-15 && abs(b) < 1e-15 { return }

        var kk = k0
        while kk <= k1 {
            var k = kk % samples
            if k < 0 { k += samples }
            let dx = dirX[k]
            let dy = dirY[k]
            let den = dx * b - dy * a
            if abs(den) >= 1e-12 {
                let t = (p.x * b - p.y * a) / den
                let c = (p.x * dy - p.y * dx) / den
                if t > best[k] && c >= -1e-7 && c <= 1.0 + 1e-7 {
                    best[k] = t
                }
            }
            kk += 1
        }
    }

    // MARK: - Packed geometry decoding

    private static let models: [GrokShape: Model] = decodeModels()

    private static func decodeModels() -> [GrokShape: Model] {
        guard let data = Data(
            base64Encoded: GrokShapeKit.packedGeometryBase64,
            options: .ignoreUnknownCharacters
        ) else { return [:] }

        let bytes = [UInt8](data)
        var values = [Int16](repeating: 0, count: bytes.count / 2)
        for i in 0..<values.count {
            let lo = UInt16(bytes[2 * i])
            let hi = UInt16(bytes[2 * i + 1]) << 8
            values[i] = Int16(bitPattern: lo | hi)
        }

        let cases = GrokShape.allCases
        let coordScale = 30000.0
        let paramScale = 20000.0
        var pos = 0

        func nextInt() -> Int {
            guard pos < values.count else { return 0 }
            let v = Int(values[pos])
            pos += 1
            return v
        }
        func nextParam() -> Double {
            guard pos < values.count else { return 0 }
            let v = Double(values[pos]) / paramScale
            pos += 1
            return v
        }
        func nextCoord() -> Double {
            guard pos < values.count else { return 0 }
            let v = Double(values[pos]) / coordScale
            pos += 1
            return v
        }

        var result: [GrokShape: Model] = [:]
        result.reserveCapacity(25)

        while pos + 6 <= values.count {
            let tag = nextInt()
            let kind = nextInt()
            let p1 = nextParam()
            let p2 = nextParam()
            let p3 = nextParam()
            let count = nextInt()
            guard tag >= 0, tag < cases.count, count >= 0 else { break }
            let shape = cases[tag]

            switch kind {
            case 1: // surface of revolution: profile (y, r) pairs
                var profile: [ProfilePoint] = []
                profile.reserveCapacity(count)
                for _ in 0..<count {
                    let y = nextCoord()
                    let r = nextCoord()
                    profile.append(ProfilePoint(y: y, r: r))
                }
                result[shape] = Model(size: p1, kind: .revolve(profile))

            case 2: // generic convex solid (squircle): 3-D points
                var points: [Vec3] = []
                points.reserveCapacity(count)
                for _ in 0..<count {
                    let x = nextCoord(), y = nextCoord(), z = nextCoord()
                    points.append(restMatrix.apply(Vec3(x: x, y: y, z: z)))
                }
                result[shape] = Model(size: p1, kind: .solid(points))

            case 3: // crystal: procedural clusters
                let points = crystalPoints().map { restMatrix.apply($0) }
                result[shape] = Model(size: p1, kind: .solid(points))

            case 4: // balls (bean, tablet, capsule): centre xyz + radius
                var balls: [Ball] = []
                balls.reserveCapacity(count)
                for _ in 0..<count {
                    let x = nextCoord(), y = nextCoord(), z = nextCoord()
                    let r = nextCoord()
                    let c = restMatrix.apply(Vec3(x: x, y: y, z: z))
                    balls.append(Ball(x: c.x, y: c.y, z: c.z, r: r))
                }
                result[shape] = Model(size: p1, kind: .balls(balls))

            case 5: // extrusion: base outline + halfDepth + bevel
                var base: [Vec2] = []
                base.reserveCapacity(count)
                for _ in 0..<count {
                    let x = nextCoord(), y = nextCoord()
                    base.append(Vec2(x: x, y: y))
                }
                let rings = extrusionRings(base: base, halfDepth: p2, bevel: p3).map { ring in
                    ring.map { restMatrix.apply($0) }
                }
                result[shape] = Model(size: p1, kind: .rings(rings))

            case 6: // loft: base outline + depth
                var base: [Vec2] = []
                base.reserveCapacity(count)
                for _ in 0..<count {
                    let x = nextCoord(), y = nextCoord()
                    base.append(Vec2(x: x, y: y))
                }
                let rings = loftRings(base: base, depth: p2).map { ring in
                    ring.map { restMatrix.apply($0) }
                }
                result[shape] = Model(size: p1, kind: .rings(rings))

            default:
                return result
            }
        }
        return result
    }

    private static func crystalPoints() -> [Vec3] {
        let twoPi = 2.0 * Double.pi
        var seeds: [Vec3] = [
            Vec3(x: 0, y: 1.04, z: 0),
            Vec3(x: 0, y: -1.04, z: 0),
        ]
        for s in [-1.0, 1.0] {
            for r in 0..<6 {
                let a = Double(r) / 6.0 * twoPi
                seeds.append(Vec3(
                    x: 0.52 * cos(a),
                    y: 0.51 * s,
                    z: 0.52 * sin(a)
                ))
            }
        }

        var points: [Vec3] = []
        points.reserveCapacity(1400)
        for seed in seeds {
            for e in 0...8 {
                let a = Double(e) / 8.0 * Double.pi
                let n = sin(a)
                let seg = (e == 0 || e == 8) ? 1 : 14
                for k in 0..<seg {
                    let ang = Double(k) / Double(seg) * twoPi
                    points.append(Vec3(
                        x: seed.x + 0.12 * n * sin(ang),
                        y: seed.y + 0.12 * cos(a),
                        z: seed.z + 0.12 * n * cos(ang)
                    ))
                }
            }
        }
        return points
    }

    private static func extrusionRings(
        base: [Vec2],
        halfDepth: Double,
        bevel: Double
    ) -> [[Vec3]] {
        guard let first = base.first else { return [] }
        var x0 = first.x, x1 = first.x
        var y0 = first.y, y1 = first.y
        for p in base {
            x0 = min(x0, p.x)
            x1 = max(x1, p.x)
            y0 = min(y0, p.y)
            y1 = max(y1, p.y)
        }
        let centerX = (x0 + x1) / 2.0
        let centerY = (y0 + y1) / 2.0
        let u = max(1e-4, min((x1 - x0) / 2.0, (y1 - y0) / 2.0))
        let quarterPi = Double.pi / 2.0

        func layer(_ i: Int, _ sign: Double) -> (z: Double, scale: Double) {
            let a = Double(i) / 4.0 * quarterPi
            let z = halfDepth - bevel + bevel * sin(a)
            let scaleValue = 1.0 - (bevel / u) * (1.0 - cos(a))
            return (z: sign < 0 ? -z : z, scale: scaleValue)
        }

        var stack: [(z: Double, scale: Double)] = []
        stack.reserveCapacity(10)
        for i in stride(from: 4, through: 0, by: -1) {
            stack.append(layer(i, -1))
        }
        for i in 0...4 {
            stack.append(layer(i, 1))
        }

        return stack.map { entry in
            base.map { p in
                Vec3(
                    x: centerX + (p.x - centerX) * entry.scale,
                    y: centerY + (p.y - centerY) * entry.scale,
                    z: entry.z
                )
            }
        }
    }

    private static func loftRings(base: [Vec2], depth: Double) -> [[Vec3]] {
        guard let first = base.first else { return [] }
        var x0 = first.x, x1 = first.x
        var y0 = first.y, y1 = first.y
        for p in base {
            x0 = min(x0, p.x)
            x1 = max(x1, p.x)
            y0 = min(y0, p.y)
            y1 = max(y1, p.y)
        }
        let centerX = (x0 + x1) / 2.0
        let centerY = (y0 + y1) / 2.0

        var rings: [[Vec3]] = []
        rings.reserveCapacity(17)
        for i in 0...16 {
            let a = -Double.pi / 2.0 + Double.pi * Double(i) / 16.0
            let n = pow(max(0.0, cos(a)), 0.72)
            let z = depth * sin(a)
            rings.append(base.map { p in
                Vec3(
                    x: centerX + (p.x - centerX) * n,
                    y: centerY + (p.y - centerY) * n,
                    z: z
                )
            })
        }
        return rings
    }
}
