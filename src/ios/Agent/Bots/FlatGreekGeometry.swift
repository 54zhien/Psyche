import Foundation

// MARK: - Flat Greek Geometry (v3)
//
// Rig-space (body units, +x right, +y up, body radius ~1) polygon builders,
// palette derivation, the crescent lobe shadow and a tiny 2D affine helper.
// Everything is pure math on value types: deterministic, no global state.

public enum FlatGreekRig {

    static let deg2rad = Double.pi / 180

    public static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, value))
    }

    static func smoothstep(_ t: Double) -> Double {
        let k = clamp(t, 0, 1)
        return k * k * (3 - 2 * k)
    }

    /// Screen-space key light (from the upper left) in rig coordinates.
    public static let lightDirection: FlatGreekPoint = {
        let lx = -0.60
        let ly = 0.80
        let len = (lx * lx + ly * ly).squareRoot()
        return FlatGreekPoint(x: lx / len, y: ly / len)
    }()

    /// Rotates a vector by `degrees` counter-clockwise in +y-up rig space.
    public static func rotatedVector(_ vector: FlatGreekPoint, degrees: Double) -> FlatGreekPoint {
        let r = degrees * deg2rad
        let c = cos(r)
        let s = sin(r)
        return FlatGreekPoint(x: vector.x * c - vector.y * s, y: vector.x * s + vector.y * c)
    }

    /// Key light direction rotated by `swingDegrees` from the upper-left rest
    /// direction; the crescent shadows and accent bevels follow it.
    public static func keyLight(swingDegrees: Double) -> FlatGreekPoint {
        rotatedVector(lightDirection, degrees: swingDegrees)
    }

    // MARK: - Palette derivation

    public static func mix(_ a: FlatGreekRGB, _ b: FlatGreekRGB, _ t: Double) -> FlatGreekRGB {
        let k = clamp(t, 0, 1)
        return FlatGreekRGB(
            r: a.r + (b.r - a.r) * k,
            g: a.g + (b.g - a.g) * k,
            b: a.b + (b.b - a.b) * k
        )
    }

    public static func rgbToHSL(_ c: FlatGreekRGB) -> (h: Double, s: Double, l: Double) {
        let mx = max(c.r, c.g, c.b)
        let mn = min(c.r, c.g, c.b)
        let l = (mx + mn) * 0.5
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == c.r {
            h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0)
        } else if mx == c.g {
            h = (c.b - c.r) / d + 2
        } else {
            h = (c.r - c.g) / d + 4
        }
        h *= 60
        return (h, s, l)
    }

    public static func hslToRGB(h: Double, s: Double, l: Double) -> FlatGreekRGB {
        var hue = h.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        let c = (1 - abs(2 * l - 1)) * clamp(s, 0, 1)
        let hp = hue / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        var rgb = (r: 0.0, g: 0.0, b: 0.0)
        if hp < 1 { rgb = (c, x, 0) }
        else if hp < 2 { rgb = (x, c, 0) }
        else if hp < 3 { rgb = (0, c, x) }
        else if hp < 4 { rgb = (0, x, c) }
        else if hp < 5 { rgb = (x, 0, c) }
        else { rgb = (c, 0, x) }
        let m = l - c * 0.5
        return FlatGreekRGB(r: rgb.r + m, g: rgb.g + m, b: rgb.b + m)
    }

    /// Resolves the 8-tone flat rendering palette for a spec palette.
    public static func deriveColors(_ p: FlatGreekPalette) -> FlatGreekColors {
        let indigo = FlatGreekRGB(r: 58.0 / 255.0, g: 38.0 / 255.0, b: 104.0 / 255.0)
        let cream = FlatGreekRGB(r: 1.0, g: 246.0 / 255.0, b: 224.0 / 255.0)

        var shade = p.shade
        if shade == nil {
            let dark = FlatGreekRGB(r: p.body.r * 0.66, g: p.body.g * 0.66, b: p.body.b * 0.66)
            shade = mix(dark, indigo, 0.22)
        }
        var light = p.light
        if light == nil {
            light = mix(p.body, cream, 0.36)
        }
        var bodyLight = p.bodyLight
        if bodyLight == nil {
            bodyLight = mix(p.body, cream, 0.46)
        }
        var accentShade = p.accentShade
        if accentShade == nil {
            let h = rgbToHSL(p.accent)
            let ch = hslToRGB(
                h: h.h - (h.h < 70 ? 16 : 8),
                s: clamp(h.s * 1.04 + 0.02, 0, 1),
                l: clamp(h.l * 0.77, 0.20, 0.62)
            )
            accentShade = ch
        }
        var accentLight = p.accentLight
        if accentLight == nil {
            let h = rgbToHSL(p.accent)
            let ch = hslToRGB(
                h: h.h + 6,
                s: clamp(h.s * 0.85, 0, 1),
                l: clamp(h.l + (1 - h.l) * 0.42, 0, 0.94)
            )
            accentLight = ch
        }
        return FlatGreekColors(
            body: p.body,
            shade: shade ?? p.body,
            light: light ?? p.body,
            bodyLight: bodyLight ?? p.body,
            accent: p.accent,
            accentShade: accentShade ?? p.accent,
            accentLight: accentLight ?? p.accent,
            ink: p.ink,
            ivory: p.ivory
        )
    }

    // MARK: - Affine (rig -> rig pose -> canvas)

    public struct Affine: Equatable, Sendable {
        public var a: Double
        public var b: Double
        public var c: Double
        public var d: Double
        public var e: Double
        public var f: Double

        public init(a: Double, b: Double, c: Double, d: Double, e: Double, f: Double) {
            self.a = a
            self.b = b
            self.c = c
            self.d = d
            self.e = e
            self.f = f
        }

        public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)

        public static func translate(_ x: Double, _ y: Double) -> Affine {
            Affine(a: 1, b: 0, c: 0, d: 1, e: x, f: y)
        }

        public static func rotate(degrees: Double) -> Affine {
            let r = degrees * Double.pi / 180
            let cs = cos(r)
            let sn = sin(r)
            return Affine(a: cs, b: -sn, c: sn, d: cs, e: 0, f: 0)
        }

        public static func scale(_ sx: Double, _ sy: Double) -> Affine {
            Affine(a: sx, b: 0, c: 0, d: sy, e: 0, f: 0)
        }

        /// Returns `A * B`: applies `B` first, then `A`.
        public static func multiply(_ A: Affine, _ B: Affine) -> Affine {
            Affine(
                a: A.a * B.a + A.b * B.c,
                b: A.a * B.b + A.b * B.d,
                c: A.c * B.a + A.d * B.c,
                d: A.c * B.b + A.d * B.d,
                e: A.a * B.e + A.b * B.f + A.e,
                f: A.c * B.e + A.d * B.f + A.f
            )
        }

        public func apply(_ p: FlatGreekPoint) -> FlatGreekPoint {
            FlatGreekPoint(x: a * p.x + b * p.y + e, y: c * p.x + d * p.y + f)
        }

        public func apply(_ pts: [FlatGreekPoint]) -> [FlatGreekPoint] {
            pts.map { apply($0) }
        }
    }

    // MARK: - Basic polygon helpers

    public static func polar(cx: Double, cy: Double, angleFromUpDegrees: Double, radius: Double) -> FlatGreekPoint {
        let a = angleFromUpDegrees * deg2rad
        return FlatGreekPoint(x: cx + sin(a) * radius, y: cy + cos(a) * radius)
    }

    public static func ellipse(
        cx: Double, cy: Double, rx: Double, ry: Double,
        rotationDegrees: Double = 0, segments: Int = 56
    ) -> [FlatGreekPoint] {
        let r = rotationDegrees * deg2rad
        let c = cos(r)
        let s = sin(r)
        var pts: [FlatGreekPoint] = []
        pts.reserveCapacity(segments)
        let n = max(3, segments)
        for i in 0..<n {
            let t = Double(i) / Double(n) * 2 * Double.pi
            let x = rx * cos(t)
            let y = ry * sin(t)
            pts.append(FlatGreekPoint(x: cx + x * c - y * s, y: cy + x * s + y * c))
        }
        return pts
    }

    public static func rotatePoints(
        _ pts: [FlatGreekPoint], cx: Double, cy: Double, degrees: Double
    ) -> [FlatGreekPoint] {
        let pivot = FlatGreekPoint(x: cx, y: cy)
        return pts.map { $0.rotated(around: pivot, degrees: degrees) }
    }

    public static func translatePoints(
        _ pts: [FlatGreekPoint], dx: Double, dy: Double
    ) -> [FlatGreekPoint] {
        pts.map { FlatGreekPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    public static func capsule(
        _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double,
        radius: Double, capSegments: Int = 10
    ) -> [FlatGreekPoint] {
        let dx = x2 - x1
        let dy = y2 - y1
        let len = (dx * dx + dy * dy).squareRoot()
        if len < 1e-9 { return ellipse(cx: x1, cy: y1, rx: radius, ry: radius) }
        let ang = atan2(dy, dx)
        var pts: [FlatGreekPoint] = []
        let n = max(2, capSegments)
        for i in 0...n {
            let a = ang - Double.pi / 2 + Double(i) / Double(n) * Double.pi
            pts.append(FlatGreekPoint(x: x2 + radius * cos(a), y: y2 + radius * sin(a)))
        }
        for i in 0...n {
            let a = ang + Double.pi / 2 + Double(i) / Double(n) * Double.pi
            pts.append(FlatGreekPoint(x: x1 + radius * cos(a), y: y1 + radius * sin(a)))
        }
        return pts
    }

    public enum PetalProfile: String, Sendable {
        case leaf, feather, flame, spike, drop, grain, round
    }

    /// Petal / leaf / flame / spike / grain from root to tip.
    static func petalProfile(_ profile: PetalProfile, _ t: Double) -> Double {
        let s = max(0, sin(Double.pi * t))
        switch profile {
        case .leaf:
            return pow(s, 0.72) * (1 - 0.18 * t)
        case .feather:
            return pow(max(0, sin(Double.pi * pow(t, 0.78))), 0.62) * (1 - 0.25 * t) * 1.05
        case .flame:
            return pow(max(0, sin(Double.pi * pow(t, 0.62))), 0.85) * (1 - 0.35 * t) * 1.15
        case .spike:
            return (1 - t) * (0.92 + 0.08 * sin(Double.pi * t))
        case .drop:
            return pow(max(0, sin(Double.pi * min(1, t * 0.92 + 0.06))), 0.9) * (0.75 + 0.25 * sin(Double.pi * t))
        case .grain:
            return pow(s, 0.55)
        case .round:
            let q = max(0, 1 - pow(2 * t - 1, 2))
            return q.squareRoot() * 0.92 + 0.08 * sin(Double.pi * t)
        }
    }

    public static func petal(
        rootX: Double, rootY: Double, tipX: Double, tipY: Double,
        halfWidth: Double, profile: PetalProfile = .leaf, bend: Double = 0, segments: Int = 14
    ) -> [FlatGreekPoint] {
        let dx = tipX - rootX
        let dy = tipY - rootY
        let len = max(1e-9, (dx * dx + dy * dy).squareRoot())
        let ux = dx / len
        let uy = dy / len
        let nx = -uy
        let ny = ux
        var left: [FlatGreekPoint] = []
        var right: [FlatGreekPoint] = []
        let n = max(2, segments)
        for i in 0...n {
            let t = Double(i) / Double(n)
            let bow = bend * sin(Double.pi * t)
            let cx = rootX + ux * len * t + nx * bow
            let cy = rootY + uy * len * t + ny * bow
            let w = halfWidth * petalProfile(profile, t)
            left.append(FlatGreekPoint(x: cx + nx * w, y: cy + ny * w))
            right.append(FlatGreekPoint(x: cx - nx * w, y: cy - ny * w))
        }
        let tail = Array(right.reversed().dropFirst().dropLast())
        return left + tail
    }

    /// Leaf radiating from (cx, cy); angle measured from straight up, clockwise.
    public static func radiatingLeaf(
        cx: Double, cy: Double, angleFromUp: Double, rootRadius: Double, tipRadius: Double,
        halfWidth: Double, profile: PetalProfile = .leaf, bend: Double = 0
    ) -> [FlatGreekPoint] {
        let root = polar(cx: cx, cy: cy, angleFromUpDegrees: angleFromUp, radius: rootRadius)
        let tip = polar(cx: cx, cy: cy, angleFromUpDegrees: angleFromUp, radius: tipRadius)
        return petal(
            rootX: root.x, rootY: root.y, tipX: tip.x, tipY: tip.y,
            halfWidth: halfWidth, profile: profile, bend: bend
        )
    }

    public static func diamond(cx: Double, cy: Double, rx: Double, ry: Double) -> [FlatGreekPoint] {
        [
            FlatGreekPoint(x: cx, y: cy + ry),
            FlatGreekPoint(x: cx + rx, y: cy),
            FlatGreekPoint(x: cx, y: cy - ry),
            FlatGreekPoint(x: cx - rx, y: cy),
        ]
    }

    /// Axis-aligned rectangle centred on (cx, cy).
    public static func rect(cx: Double, cy: Double, width: Double, height: Double) -> [FlatGreekPoint] {
        let hw = width * 0.5
        let hh = height * 0.5
        return [
            FlatGreekPoint(x: cx - hw, y: cy - hh),
            FlatGreekPoint(x: cx + hw, y: cy - hh),
            FlatGreekPoint(x: cx + hw, y: cy + hh),
            FlatGreekPoint(x: cx - hw, y: cy + hh),
        ]
    }

    /// Alternating star polygon; `rotationDegrees: 90` puts the first point up.
    public static func star(
        cx: Double, cy: Double, outerRadius: Double, innerRadius: Double,
        points: Int = 4, rotationDegrees: Double = 0
    ) -> [FlatGreekPoint] {
        let n = max(3, points)
        var pts: [FlatGreekPoint] = []
        pts.reserveCapacity(n * 2)
        for i in 0..<(n * 2) {
            let a = (rotationDegrees + Double(i) * 180.0 / Double(n)) * deg2rad
            let r = i % 2 == 0 ? outerRadius : innerRadius
            pts.append(FlatGreekPoint(x: cx + r * cos(a), y: cy + r * sin(a)))
        }
        return pts
    }

    public static func roundRect(
        cx: Double, cy: Double, width: Double, height: Double, radius: Double, segments: Int = 5
    ) -> [FlatGreekPoint] {
        let hw = width * 0.5
        let hh = height * 0.5
        let r = min(radius, hw, hh)
        let n = max(1, segments)
        let corners: [(Double, Double, Double)] = [
            (hw - r, hh - r, 0),
            (-(hw - r), hh - r, 90),
            (-(hw - r), -(hh - r), 180),
            (hw - r, -(hh - r), 270),
        ]
        var pts: [FlatGreekPoint] = []
        for (x, y, start) in corners {
            for i in 0...n {
                let a = (start + Double(i) / Double(n) * 90) * deg2rad
                pts.append(FlatGreekPoint(x: cx + x + r * cos(a), y: cy + y + r * sin(a)))
            }
        }
        return pts
    }

    /// Curved annulus sector centered at (cx, cy), spanning `centerDeg ± halfDeg`
    /// counter-clockwise (90 = top).
    public static func arcBand(
        cx: Double, cy: Double, radius: Double, thickness: Double,
        centerDeg: Double, halfDeg: Double, segments: Int = 24
    ) -> [FlatGreekPoint] {
        let r0 = radius - thickness * 0.5
        let r1 = radius + thickness * 0.5
        let a0 = (centerDeg - halfDeg) * deg2rad
        let a1 = (centerDeg + halfDeg) * deg2rad
        let n = max(2, segments)
        var outer: [FlatGreekPoint] = []
        var inner: [FlatGreekPoint] = []
        for i in 0...n {
            let a = a0 + (a1 - a0) * Double(i) / Double(n)
            outer.append(FlatGreekPoint(x: cx + r1 * cos(a), y: cy + r1 * sin(a)))
            inner.append(FlatGreekPoint(x: cx + r0 * cos(a), y: cy + r0 * sin(a)))
        }
        return outer + inner.reversed()
    }

    static func sampleArc(
        cx: Double, cy: Double, radius: Double, startAngle: Double, endAngle: Double, segments: Int
    ) -> [FlatGreekPoint] {
        var pts: [FlatGreekPoint] = []
        let n = max(2, segments)
        for i in 0...n {
            let a = startAngle + (endAngle - startAngle) * Double(i) / Double(n)
            pts.append(FlatGreekPoint(x: cx + radius * cos(a), y: cy + radius * sin(a)))
        }
        return pts
    }

    /// Outer circle (cx, cy, R) minus a bite circle centered at (cx + sx, cy + sy).
    public static func crescent(
        cx: Double, cy: Double, outerRadius R: Double, biteRadius r: Double,
        sx: Double, sy: Double
    ) -> [FlatGreekPoint] {
        let d = (sx * sx + sy * sy).squareRoot()
        if d < 1e-6 || d + r <= R + 1e-6 || d >= R + r - 1e-6 {
            return ellipse(cx: cx, cy: cy, rx: R, ry: R, rotationDegrees: 0, segments: 44)
        }
        let a = (R * R - r * r + d * d) / (2 * d)
        let h = max(0, R * R - a * a).squareRoot()
        let thetaq = atan2(sy, sx)
        let phi = atan2(h, a)
        let twoPi = 2 * Double.pi
        let outer = sampleArc(cx: 0, cy: 0, radius: R, startAngle: thetaq + phi, endAngle: thetaq + twoPi - phi, segments: 36)
        let bAngle = thetaq + twoPi - phi
        let bx = R * cos(bAngle)
        let by = R * sin(bAngle)
        let vx = bx - sx
        let vy = by - sy
        let alphaB = atan2(vy, vx)
        let alphaA = atan2(-vy, -vx)
        func norm(_ value: Double) -> Double {
            var x = value.truncatingRemainder(dividingBy: twoPi)
            if x < 0 { x += twoPi }
            return x
        }
        let through = norm(thetaq + Double.pi - alphaB)
        let ccwToA = norm(alphaA - alphaB)
        let aEnd = through <= ccwToA ? alphaB + ccwToA : alphaB - (twoPi - ccwToA)
        let inner = sampleArc(cx: sx, cy: sy, radius: r, startAngle: alphaB, endAngle: aEnd, segments: 24)
        let pts = Array(outer.dropLast()) + Array(inner.dropLast())
        return pts.map { FlatGreekPoint(x: $0.x + cx, y: $0.y + cy) }
    }

    /// Radial crown spike rooted at polar (cx + rRoot at angleDeg) pointing outward.
    public static func radialPoint(
        cx: Double, cy: Double, angleDeg: Double, rRoot: Double, length: Double,
        halfWidth: Double, taper: Double = 0.72, roundTip: Bool = false
    ) -> [FlatGreekPoint] {
        let a = angleDeg * deg2rad
        let ux = cos(a)
        let uy = sin(a)
        let nx = -uy
        let ny = ux
        var left: [FlatGreekPoint] = []
        var right: [FlatGreekPoint] = []
        let n = 12
        for i in 0...n {
            let t = Double(i) / Double(n)
            let hw: Double
            if roundTip {
                hw = halfWidth * pow(max(0, 1 - pow(t, 2.3)), 0.58)
            } else {
                hw = halfWidth * pow(max(0, 1 - t), taper)
            }
            let rx = cx + ux * (rRoot + length * t)
            let ry = cy + uy * (rRoot + length * t)
            left.append(FlatGreekPoint(x: rx + nx * hw, y: ry + ny * hw))
            right.append(FlatGreekPoint(x: rx - nx * hw, y: ry - ny * hw))
        }
        let tail = Array(right.reversed().dropFirst().dropLast())
        return left + tail
    }

    /// Kite-shaped crystal shard from root along a radial direction.
    public static func crystalPoint(
        cx: Double, cy: Double, angleDeg: Double, rRoot: Double, length: Double, halfWidth: Double
    ) -> [FlatGreekPoint] {
        let a = angleDeg * deg2rad
        let ux = cos(a)
        let uy = sin(a)
        let nx = -uy
        let ny = ux
        var left: [FlatGreekPoint] = []
        var right: [FlatGreekPoint] = []
        let n = 12
        for i in 0...n {
            let t = Double(i) / Double(n)
            let hw: Double
            if t < 0.28 {
                hw = halfWidth * (0.55 + 0.45 * sin((t / 0.28) * Double.pi / 2))
            } else {
                hw = halfWidth * cos(((t - 0.28) / 0.72) * Double.pi / 2)
            }
            let rx = cx + ux * (rRoot + length * t)
            let ry = cy + uy * (rRoot + length * t)
            left.append(FlatGreekPoint(x: rx + nx * hw, y: ry + ny * hw))
            right.append(FlatGreekPoint(x: rx - nx * hw, y: ry - ny * hw))
        }
        let tail = Array(right.reversed().dropFirst().dropLast())
        return left + tail
    }

    /// Wheat ear: a chunky stalk with paired grains along the top portion.
    public static func wheatEar(
        rootX: Double, rootY: Double, tipX: Double, tipY: Double,
        grainLength: Double, grainWidth: Double, pairs: Int
    ) -> [[FlatGreekPoint]] {
        var out: [[FlatGreekPoint]] = []
        let dx = tipX - rootX
        let dy = tipY - rootY
        let len = max(1e-9, (dx * dx + dy * dy).squareRoot())
        let ux = dx / len
        let uy = dy / len
        let ang = atan2(dy, dx) * 180 / Double.pi
        out.append(capsule(
            rootX, rootY,
            rootX + ux * len * 0.86, rootY + uy * len * 0.86,
            radius: max(0.028, grainWidth * 0.26), capSegments: 6
        ))
        let count = max(1, pairs)
        for i in 0..<count {
            let t = 0.42 + (Double(i) / Double(max(1, count - 1))) * 0.44
            let bx = rootX + ux * len * t
            let by = rootY + uy * len * t
            for side in [-1.0, 1.0] {
                let ga = (ang + side * 34) * deg2rad
                let gx = bx + cos(ga) * grainLength * 0.55
                let gy = by + sin(ga) * grainLength * 0.55
                out.append(petal(
                    rootX: bx, rootY: by, tipX: gx, tipY: gy,
                    halfWidth: grainWidth, profile: .grain, bend: side * 0.04, segments: 10
                ))
            }
        }
        out.append(petal(
            rootX: rootX + ux * len * 0.80, rootY: rootY + uy * len * 0.80,
            tipX: tipX, tipY: tipY,
            halfWidth: grainWidth * 0.9, profile: .grain, bend: 0, segments: 10
        ))
        return out
    }

    // MARK: - Crescent lobe shadow

    /// Hard-edged crescent for a clay lobe: the lobe ellipse minus a
    /// light-shifted inner ellipse (`innerScale`, 0.93 by default), with
    /// thickness `lobe.shade` (fraction of radius) on the side opposite
    /// `light`. With the default light (upper left) this is the shadow
    /// crescent on the lower right. Passing a negated light and a tighter
    /// `innerScale` yields the thin lit-side rim highlight.
    public static func shadePolygon(
        for lobe: FlatGreekLobe,
        light: FlatGreekPoint = FlatGreekRig.lightDirection,
        innerScale: Double = 0.93
    ) -> [FlatGreekPoint] {
        let k = clamp(innerScale, 0.5, 0.995)
        let shift = (1 - k) + max(0, lobe.shade)
        let r = lobe.rotationDegrees * deg2rad
        let c = cos(r)
        let s = sin(r)
        let lx = light.x * c + light.y * s
        let ly = -light.x * s + light.y * c
        var dx = lx / max(1e-9, lobe.rx)
        var dy = ly / max(1e-9, lobe.ry)
        let dl = (dx * dx + dy * dy).squareRoot()
        if dl > 1e-9 { dx /= dl; dy /= dl }
        let d = clamp(shift, abs(1 - k) + 0.02, (1 + k) * 0.985)
        let qx = dx * d
        let qy = dy * d
        let thetaq = atan2(qy, qx)
        let a = (1 - k * k + d * d) / (2 * d)
        let h = max(0, 1 - a * a).squareRoot()
        let phi = atan2(h, a)
        let twoPi = 2 * Double.pi
        let outer = sampleArc(cx: 0, cy: 0, radius: 1, startAngle: thetaq + phi, endAngle: thetaq + twoPi - phi, segments: 28)
        let bAngle = thetaq + twoPi - phi
        let bpx = cos(bAngle)
        let bpy = sin(bAngle)
        let vx = bpx - qx
        let vy = bpy - qy
        let alphaB = atan2(vy, vx)
        let alphaA = atan2(-vy, -vx)
        func norm(_ value: Double) -> Double {
            var x = value.truncatingRemainder(dividingBy: twoPi)
            if x < 0 { x += twoPi }
            return x
        }
        let through = norm(thetaq + Double.pi - alphaB)
        let ccwToA = norm(alphaA - alphaB)
        let aEnd = through <= ccwToA ? alphaB + ccwToA : alphaB - (twoPi - ccwToA)
        let inner = sampleArc(cx: qx, cy: qy, radius: k, startAngle: alphaB, endAngle: aEnd, segments: 20)
        let unitPts = Array(outer.dropLast()) + Array(inner.dropLast())
        return unitPts.map { p in
            FlatGreekPoint(
                x: lobe.x + (p.x * lobe.rx) * c - (p.y * lobe.ry) * s,
                y: lobe.y + (p.x * lobe.rx) * s + (p.y * lobe.ry) * c
            )
        }
    }
}
