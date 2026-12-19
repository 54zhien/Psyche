//
//  GreekBotMath.swift
//  Psyche - pure math port of the official GrokBot avatar engine:
//  bezier easing, quaternion rotation, eye descriptor geometry, analytic
//  eye contours and spherical projection + calibrated canvas affines.
//

import Foundation

enum GMath {
    static let pi = Double.pi
    static let tau = Double.pi * 2
    static let deg = Double.pi / 180

    @inline(__always) static func clamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double {
        min(hi, max(lo, x))
    }

    @inline(__always) static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    @inline(__always) static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let r = clamp((x - a) / (b - a))
        return r * r * (3 - 2 * r)
    }

    /// Wrap into (-pi, pi].
    static func wrapPi(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: tau)
        if x <= -pi { x += tau }
        if x > pi { x -= tau }
        return x
    }

    /// `cd` in the official engine: center around zero in [-pi, pi].
    static func centeredAngle(_ a: Double) -> Double {
        a - tau * (a / tau).rounded()
    }

    // MARK: Bezier easing (Newton iteration on x, then evaluate y)

    private static func bez(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let r = 1 - t
        return 3 * r * r * t * p1 + 3 * r * t * t * p2 + t * t * t
    }

    private static func bezDeriv(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let r = 1 - t
        return 3 * r * r * p1 + 6 * r * t * (p2 - p1) + 3 * t * t * (1 - p2)
    }

    static func ease(_ x: Double, _ curve: [Double]) -> Double {
        guard curve.count == 4 else { return clamp(x) }
        let x1 = curve[0], y1 = curve[1], x2 = curve[2], y2 = curve[3]
        let e = clamp(x)
        var s = e
        for _ in 0..<8 {
            let cx = bez(s, x1, x2) - e
            let dx = bezDeriv(s, x1, x2)
            if abs(cx) < 1e-6 || abs(dx) < 1e-6 { break }
            s = clamp(s - cx / dx)
        }
        return bez(s, y1, y2)
    }

    /// Smoothed step used by the official visibility helpers.
    static func smoothGate(_ value: Double, _ start: Double, _ end: Double) -> Double {
        if value <= start || value >= end { return 0 }
        let s = sin(pi * (value - start) / (end - start))
        return s * s
    }

    // MARK: Quaternion helpers matching the official `lb` / `ir` / `Po`

    static func axisQuat(_ axis: G3, _ angle: Double) -> GQuat {
        let s = sin(angle / 2)
        return GQuat(w: cos(angle / 2), x: axis.x * s, y: axis.y * s, z: axis.z * s)
    }

    static func mul(_ a: GQuat, _ b: GQuat) -> GQuat {
        GQuat(
            w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
            x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
        )
    }

    /// Euler XYZ in radians → quaternion, matching official Qz · Qy · Qx.
    static func eulerQuat(x: Double, y: Double, z: Double) -> GQuat {
        let qx = axisQuat(G3(1, 0, 0), x)
        let qy = axisQuat(G3(0, 1, 0), y)
        let qz = axisQuat(G3(0, 0, 1), z)
        return mul(qz, mul(qy, qx))
    }

    static func mat3(_ q: GQuat) -> GMat3 {
        q.toMat3()
    }

    // MARK: Eye descriptor constructors / analysis

    /// Circular-spine descriptor `ec` from the official engine.
    static func ec(diameter: Double, height: Double, rotationDeg: Double, off: G2, tilt: Double) -> GEyeDesc {
        let s = max(0, (height - diameter) / 2)
        let r = rotationDeg * deg
        let ax = sin(r) * s
        let ay = cos(r) * s
        var pts: [G2] = []
        pts.reserveCapacity(21)
        for i in 0..<21 {
            let t = Double(i) / 20
            pts.append(G2(-ax + 2 * ax * t, -ay + 2 * ay * t))
        }
        return GEyeDesc(off: off, tilt: tilt, wid: diameter / 2, lidY: 1, oval: G2(0, 0), ovalMix: 0, pts: pts)
    }

    static func oa(_ w: Double, _ h: Double, _ tilt: Double, _ off: G2) -> GEyeDesc {
        let ww = max(w, 1e-4)
        let hh = max(h, ww)
        return ec(diameter: ww, height: hh, rotationDeg: 0, off: off, tilt: tilt)
    }

    static func nb(_ w: Double, _ h: Double, _ cx: Double, _ cy: Double) -> GEyeDesc {
        if h >= w { return oa(w, h, 0, G2(cx, cy)) }
        return oa(h, w, pi / 2, G2(cx, cy))
    }

    static func isOval(_ d: GEyeDesc) -> Bool {
        d.oval.x > 1e-4 && d.oval.y > 1e-4
    }

    static func isArcSpine(_ d: GEyeDesc) -> Bool {
        if isOval(d) || d.pts.count < 3 { return false }
        let p0 = d.pts[0], p1 = d.pts[d.pts.count - 1]
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let len = max(1e-9, (dx * dx + dy * dy).squareRoot())
        var maxDist = 0.0
        for p in d.pts.dropFirst().dropLast() {
            let dist = abs((p.x - p0.x) * dy - (p.y - p0.y) * dx) / len
            maxDist = max(maxDist, dist)
        }
        return maxDist > max(0.012, d.wid * 0.2)
    }

    static func resampleLinear(_ pts: [G2], _ count: Int) -> [G2] {
        guard pts.count >= 2, count >= 2 else { return pts }
        var out: [G2] = []
        out.reserveCapacity(count)
        let n = pts.count - 1
        for i in 0..<count {
            let pos = Double(i) / Double(count - 1) * Double(n)
            let j = min(n - 1, max(0, Int(floor(pos))))
            let t = pos - Double(j)
            let a = pts[j], b = pts[j + 1]
            out.append(G2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t))
        }
        return out
    }

    struct GSpine {
        var cx: Double
        var cy: Double
        var ang: Double
        var halfLen: Double
        var halfW: Double
    }

    static func spine(_ d: GEyeDesc) -> GSpine {
        if isOval(d) {
            return GSpine(
                cx: d.off.x, cy: d.off.y,
                ang: d.oval.x >= d.oval.y ? pi / 2 : 0,
                halfLen: max(d.oval.x, d.oval.y),
                halfW: min(d.oval.x, d.oval.y)
            )
        }
        guard d.pts.count >= 2 else {
            return GSpine(cx: d.off.x, cy: d.off.y, ang: d.tilt, halfLen: d.wid, halfW: d.wid)
        }
        let p0 = d.pts[0], p1 = d.pts[d.pts.count - 1]
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        return GSpine(
            cx: d.off.x + (p0.x + p1.x) / 2,
            cy: d.off.y + (p0.y + p1.y) / 2,
            ang: atan2(dx, dy) + d.tilt,
            halfLen: (dx * dx + dy * dy).squareRoot() / 2 + d.wid,
            halfW: d.wid
        )
    }

    /// Wrap an angle difference into (-pi/2, pi/2] for undirected oval axes.
    static func wrapAxisDiff(_ a: Double, _ b: Double) -> Double {
        var d = b - a
        while d > pi / 2 { d -= pi }
        while d <= -pi / 2 { d += pi }
        return d
    }

    // MARK: Eye descriptor interpolation (`_b`, `Rb`, `$b`)

    /// Spine lerp with tilted-offset origin handling (matches official `_b`).
    static func lerpSpine(_ a: GEyeDesc, _ b: GEyeDesc, _ t: Double) -> GEyeDesc {
        var out = a
        out.off = G2(mix(a.off.x, b.off.x, t), mix(a.off.y, b.off.y, t))
        out.tilt = mix(a.tilt, b.tilt, t)
        out.wid = mix(a.wid, b.wid, t)
        out.lidY = mix(a.lidY, b.lidY, t)
        out.oval = G2(mix(a.oval.x, b.oval.x, t), mix(a.oval.y, b.oval.y, t))
        out.ovalMix = 0
        let count = max(2, max(a.pts.count, b.pts.count))
        let pa = resampleLinear(a.pts, count)
        let pb = resampleLinear(b.pts, count)
        var pts: [G2] = []
        pts.reserveCapacity(pa.count)
        for i in 0..<pa.count {
            pts.append(G2(mix(pa[i].x, pb[i].x, t), mix(pa[i].y, pb[i].y, t)))
        }
        out.pts = pts
        return out
    }

    /// Oval ↔ spine blend (matches official `Rb`).
    static func blendOval(_ a: GEyeDesc, _ b: GEyeDesc, _ t: Double) -> GEyeDesc {
        if t <= 1e-4 { var x = a; x.ovalMix = 0; return x }
        if t >= 0.995 { var x = b; x.ovalMix = 0; return x }
        let sa = spine(a), sb = spine(b)
        let ang = sa.ang + wrapAxisDiff(sa.ang, sb.ang) * t
        let halfLen = max(1e-4, mix(sa.halfLen, sb.halfLen, t))
        let halfW = max(1e-4, mix(sa.halfW, sb.halfW, t))
        let isA = isOval(a) ? 1.0 : 0.0
        let isB = isOval(b) ? 1.0 : 0.0
        let f = isA + (isB - isA) * (isB > 0 ? 1 - pow(1 - t, 3) : t * t * t)
        var out = oa(2 * halfW, 2 * halfLen, ang, G2(mix(sa.cx, sb.cx, t), mix(sa.cy, sb.cy, t)))
        if f > 1e-4 {
            out.oval = G2(halfW, halfLen)
            out.ovalMix = f
        } else {
            out.oval = G2(0, 0)
            out.ovalMix = 0
        }
        return out
    }

    /// Stadium lerp (matches official `$b`): keeps thickness and interpolates extra spine length.
    static func lerpStadium(_ a: GEyeDesc, _ b: GEyeDesc, _ t: Double) -> GEyeDesc {
        if t >= 1 - 1e-4 { var x = b; x.ovalMix = 0; return x }
        let sa = spine(a), sb = spine(b)
        let ang = sa.ang + wrapAxisDiff(sa.ang, sb.ang) * t
        let halfW = max(1e-4, mix(sa.halfW, sb.halfW, t))
        let extraA = max(0, sa.halfLen - sa.halfW)
        let extraB = max(0, sb.halfLen - sb.halfW)
        let extra = extraA * (1 - t) + extraB * t
        let c = G2(mix(sa.cx, sb.cx, t), mix(sa.cy, sb.cy, t))
        return ec(diameter: 2 * halfW, height: 2 * (extra + halfW), rotationDeg: ang / deg, off: c, tilt: 0)
    }

    // MARK: Descriptor box / lid geometry (`Ob`, `Lb`, `rl`, `Fb`, `zb`, `Db`, `ol`)

    struct GBox {
        var w: Double
        var h: Double
        var cx: Double
        var cy: Double
        var tilt: Double
    }

    static func orientedBox(_ d: GEyeDesc) -> GBox? {
        if d.wid <= 0 && !isOval(d) { return nil }
        if isOval(d) {
            return GBox(w: 2 * d.oval.x, h: 2 * d.oval.y * d.lidY, cx: d.off.x, cy: d.off.y, tilt: d.tilt)
        }
        guard d.pts.count >= 2 else { return nil }
        let p0 = d.pts[0], p1 = d.pts[d.pts.count - 1]
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let c = (dx * dx + dy * dy).squareRoot()
        let w = 2 * d.wid
        let h = (c + w) * d.lidY
        return GBox(
            w: w, h: h,
            cx: d.off.x + (p0.x + p1.x) / 2,
            cy: d.off.y + (p0.y + p1.y) / 2 * d.lidY,
            tilt: atan2(dx, dy) + d.tilt
        )
    }

    static func bounds(_ d: GEyeDesc) -> GBox {
        let box = orientedBox(d)
        let ct = abs(cos(d.tilt)), st = abs(sin(d.tilt))
        if let box {
            return GBox(
                w: box.w * ct + box.h * st,
                h: box.w * st + box.h * ct,
                cx: box.cx, cy: box.cy, tilt: 0
            )
        }
        let width = max(0, d.oval.x) * 2
        let height = max(0, d.oval.y * d.lidY) * 2
        return GBox(
            w: width * ct + height * st,
            h: width * st + height * ct,
            cx: d.off.x, cy: d.off.y, tilt: 0
        )
    }

    /// Squash lids toward the resting open-fraction (`rl`).
    static func lidSquash(_ d: GEyeDesc, _ t: Double, constants: GConstants) -> GEyeDesc {
        if t <= 0 { return d }
        let n = min(1, t)
        let box = bounds(d)
        let w = max(box.w, 1e-4)
        let s = max(box.h, w)
        let target = w * constants.eyes.Ab
        return nb(w, s + (target - s) * n, box.cx, box.cy)
    }

    static func closedEye(_ d: GEyeDesc) -> GEyeDesc {
        var x = d
        x.wid = 0
        x.oval = G2(0, 0)
        return x
    }

    static func lidPivotY(_ d: GEyeDesc, constants: GConstants) -> Double {
        let low: Double
        let high: Double
        if isOval(d) {
            low = -d.oval.y
            high = d.oval.y
        } else if let first = d.pts.first, let last = d.pts.last {
            let ys = d.pts.map(\.y)
            _ = first; _ = last
            low = (ys.min() ?? 0) - d.wid
            high = (ys.max() ?? 0) + d.wid
        } else {
            low = -d.lidY * 0.2
            high = d.lidY * 0.2
        }
        return low + (1 - constants.eyes.Pb) * (high - low)
    }

    /// Rotate a diagonal spine to vertical and fold the rotation into `tilt` (`Db`).
    static func normalizeSpine(_ d: GEyeDesc) -> GEyeDesc {
        guard d.pts.count >= 2 else { return d }
        let p0 = d.pts[0], p1 = d.pts[d.pts.count - 1]
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        if abs(dy) >= abs(dx) { return d }
        let s = atan2(dx, dy)
        if abs(s) < 1e-5 { return d }
        let cs = cos(s), sn = sin(s)
        var out = d
        out.pts = d.pts.map { G2($0.x * cs - $0.y * sn, $0.x * sn + $0.y * cs) }
        out.tilt += s
        return out
    }

    /// Lid morph (`ol`): t=0 no-op, t→1 closed.
    static func lidMorph(_ d: GEyeDesc, _ t: Double, constants: GConstants) -> GEyeDesc {
        if t == 0 { return d }
        var n = normalizeSpine(d)
        let r = max(constants.eyes.Eb, 1 - t)
        let o = lidPivotY(n, constants: constants) * (1 - r)
        let s = cos(-n.tilt), i = sin(-n.tilt)
        n.off = G2(n.off.x - i * o, n.off.y + s * o)
        n.lidY *= r
        return n
    }

    // MARK: Analytic eye contour

    static func ovalMix(_ d: GEyeDesc) -> Double {
        if d.oval.x > 1e-5 && d.oval.y > 1e-5 {
            if d.ovalMix > 1e-4 { return min(1, d.ovalMix) }
            return smoothstep(0, 0.08, min(d.oval.x, d.oval.y))
        }
        return 0
    }

    static func ellipseRing(rx: Double, ry: Double, count: Int = 56) -> [G2] {
        (0..<count).map { i in
            let a = Double(i) / Double(count) * tau
            return G2(rx * cos(a), ry * sin(a))
        }
    }

    static func resampleClosed(_ poly: [G2], count: Int) -> [G2] {
        guard poly.count >= 2 else { return poly }
        var p: [G2] = []
        for q in poly {
            if let last = p.last, hypot(q.x - last.x, q.y - last.y) <= 1e-7 { continue }
            p.append(q)
        }
        if p.count < 3 { return p }
        var lens: [Double] = []
        var total = 0.0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            let l = hypot(b.x - a.x, b.y - a.y)
            lens.append(l)
            total += l
        }
        guard total > 0 else { return p }
        var out: [G2] = []
        out.reserveCapacity(count)
        var seg = 0
        var acc = 0.0
        let step = total / Double(count)
        for k in 0..<count {
            let target = Double(k) * step
            while seg < p.count - 1 && acc + lens[seg] < target {
                acc += lens[seg]
                seg += 1
            }
            let t = lens[seg] > 0 ? min(1, (target - acc) / lens[seg]) : 0
            let a = p[seg], b = p[(seg + 1) % p.count]
            out.append(G2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t))
        }
        return out
    }

    static func resampleByAngle(_ poly: [G2], count: Int) -> (center: G2, pts: [G2]) {
        guard !poly.isEmpty else { return (G2(0, 0), []) }
        var cx = 0.0, cy = 0.0
        for p in poly { cx += p.x; cy += p.y }
        cx /= Double(poly.count); cy /= Double(poly.count)
        let n = poly.count
        var out: [G2] = []
        out.reserveCapacity(count)
        for k in 0..<count {
            let ang = -pi + tau * Double(k) / Double(count)
            let dx = cos(ang), dy = sin(ang)
            var hit: Double?
            for i in 0..<n {
                let a = poly[i], b = poly[(i + 1) % n]
                let ex = b.x - a.x, ey = b.y - a.y
                let den = dx * ey - dy * ex
                if abs(den) < 1e-12 { continue }
                let px = a.x - cx, py = a.y - cy
                let t = (px * ey - py * ex) / den
                let u = (px * dy - py * dx) / den
                if t > 0 && u >= -1e-6 && u <= 1 + 1e-6 {
                    if let h = hit { hit = min(h, t) } else { hit = t }
                }
            }
            if let hit {
                out.append(G2(cx + dx * hit, cy + dy * hit))
            } else {
                out.append(G2(cx, cy))
            }
        }
        return (G2(cx, cy), out)
    }

    private static func sweepFor(_ a0: Double, _ a1: Double, _ through: Double) -> Double {
        var d = a1 - a0
        while d <= -pi { d += tau }
        while d > pi { d -= tau }
        var t = through - a0
        while t > pi { t -= tau }
        while t <= -pi { t += tau }
        if (d > 0 && t > 0 && t < d) || (d < 0 && t < 0 && t > d) { return d }
        return d > 0 ? d - tau : d + tau
    }

    static func offsetStadium(_ pts: [G2], wid: Double, count: Int = 56) -> [G2] {
        var p: [G2] = []
        for q in pts {
            if let last = p.last, hypot(q.x - last.x, q.y - last.y) <= 1e-9 { continue }
            p.append(q)
        }
        guard !p.isEmpty else { return [] }
        if p.count == 1 || wid <= 0 {
            let c = p[0]
            return ellipseRing(rx: wid, ry: wid, count: count).map { G2(c.x + $0.x, c.y + $0.y) }
        }
        let n = p.count
        var left: [G2] = [], right: [G2] = []
        var normals: [G2] = []
        left.reserveCapacity(n); right.reserveCapacity(n); normals.reserveCapacity(n)
        for i in 0..<n {
            let a = p[max(0, i - 1)]
            let b = p[min(n - 1, i + 1)]
            var tx = b.x - a.x, ty = b.y - a.y
            let l = hypot(tx, ty)
            if l > 1e-12 { tx /= l; ty /= l } else { tx = 0; ty = 1 }
            let nx = -ty, ny = tx
            normals.append(G2(nx, ny))
            left.append(G2(p[i].x + nx * wid, p[i].y + ny * wid))
            right.append(G2(p[i].x - nx * wid, p[i].y - ny * wid))
        }
        var out: [G2] = []
        out.append(contentsOf: left)

        let capN = 12
        // End cap: left[n-1] → right[n-1] around p[n-1], sweeping through tangent.
        let nEnd = normals[n - 1]
        let a0 = atan2(nEnd.y, nEnd.x)
        let a1 = atan2(-nEnd.y, -nEnd.x)
        let midEnd = atan2(-nEnd.x, nEnd.y) // -tangent angle: tangent = (ny, -nx)? see below
        // Official tEnd=[normals[1], -normals[0]] = (ny, -nx).
        let sw = sweepFor(a0, a1, atan2(-nEnd.x, nEnd.y))
        _ = midEnd
        for i in 1..<capN {
            let a = a0 + sw * Double(i) / Double(capN)
            out.append(G2(p[n - 1].x + cos(a) * wid, p[n - 1].y + sin(a) * wid))
        }
        for i in stride(from: n - 1, through: 0, by: -1) { out.append(right[i]) }

        // Start cap: right[0] → left[0], sweeping through -tangent.
        // tStart=(ny,-nx); through = angle(-tStart) = atan2(nx, -ny).
        let nStart = normals[0]
        let b0 = atan2(-nStart.y, -nStart.x)
        let b1 = atan2(nStart.y, nStart.x)
        let sw2 = sweepFor(b0, b1, atan2(nStart.x, -nStart.y))
        for i in 1..<capN {
            let a = b0 + sw2 * Double(i) / Double(capN)
            out.append(G2(p[0].x + cos(a) * wid, p[0].y + sin(a) * wid))
        }
        return resampleClosed(out, count: count)
    }

    static func descriptorContour(_ d: GEyeDesc, count: Int = 56) -> [G2] {
        let mix = ovalMix(d)
        if mix >= 0.999 { return ellipseRing(rx: d.oval.x, ry: d.oval.y, count: count) }
        let stadium = offsetStadium(d.pts, wid: d.wid, count: count)
        if mix <= 0.001 || stadium.isEmpty { return stadium }
        let e = ellipseRing(rx: d.oval.x, ry: d.oval.y, count: count)
        let s = resampleByAngle(stadium, count: count)
        let ec = resampleByAngle(e, count: count)
        var out: [G2] = []
        out.reserveCapacity(count)
        for i in 0..<min(s.pts.count, ec.pts.count) {
            let p = s.pts[i], q = ec.pts[i]
            out.append(G2(p.x + (q.x - p.x) * mix, p.y + (q.y - p.y) * mix))
        }
        return out
    }

    /// Official spherical projection of the 2D descriptor contour onto the
    /// unit sphere, clipped to z > 0 and returned as y-up plane coordinates.
    static func projectEye(desc d: GEyeDesc, basis: GEyeBasis, quatMat r: GMat3, contour: [G2]) -> [G2] {
        let iM = r.apply(G3(basis.M[0], basis.M[1], basis.M[2]))
        let iC = r.apply(G3(basis.C[0], basis.C[1], basis.C[2]))
        let iT = r.apply(G3(basis.T[0], basis.T[1], basis.T[2]))
        let co = cos(d.tilt), si = sin(d.tilt)
        let ox = d.off.x, oy = d.off.y, lid = d.lidY

        var p3: [G3] = []
        p3.reserveCapacity(contour.count)
        for q in contour {
            let w = q.y * lid
            let S = ox + co * q.x + si * w
            let b = oy - si * q.x + co * w
            let v = hypot(S, b)
            let s = v > 1e-12 ? sin(v) / v : 1
            let cv = cos(v)
            p3.append(G3(
                cv * iM.x + s * (S * iC.x + b * iT.x),
                cv * iM.y + s * (S * iC.y + b * iT.y),
                cv * iM.z + s * (S * iC.z + b * iT.z)
            ))
        }
        guard p3.count > 1 else { return [] }
        var out: [G2] = []
        let n = p3.count
        out.reserveCapacity(n + 4)
        for k in 0..<n {
            let P = p3[k], Q = p3[(k + 1) % n]
            let pin = P.z > 0, qin = Q.z > 0
            if pin { out.append(G2(P.x, P.y)) }
            if pin != qin {
                let denom = P.z - Q.z
                let t = abs(denom) > 1e-12 ? P.z / denom : 0
                let x = P.x + (Q.x - P.x) * t
                let y = P.y + (Q.y - P.y) * t
                if hypot(x, y) > 1e-9 { out.append(G2(x, y)) }
            }
        }
        return out
    }

    // MARK: Canvas conversion

    /// Transform calibrated normalized eye coordinates (y-up, 512-center
    /// space before scaling) to canvas 512-space via the calibrated affine.
    static func applyAffine(_ p: G2, _ m: [Double]) -> G2 {
        guard m.count >= 6 else { return p }
        return G2(
            m[0] * p.x + m[1] * p.y + m[2],
            m[3] * p.x + m[4] * p.y + m[5]
        )
    }
}
