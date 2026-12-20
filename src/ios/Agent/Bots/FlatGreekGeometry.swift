import Foundation

// MARK: - Flat Greek Geometry
//
// Pure-Foundation geometry helpers for the Flat Greek avatar renderer.
//
// Coordinate systems
// ------------------
// * Local / body units: +x right, +y UP, origin at the body centre, body
//   radius = 1. Shapes, anchors, eyes and poses are authored in body units.
// * Canvas units: 512x512 design canvas, +x right, +y DOWN, body centre at
//   `designCenter` (256, 278). `BodyTransform` projects body-unit points to
//   canvas coordinates:
//       1. scale local point by (pose.scaleX, pose.scaleY)
//       2. rotate by pose.rotationDegrees (CCW in +y-up model space, which
//          reads as visually CCW on screen after the y flip)
//       3. multiply by spec.radius
//       4. add designCenter and pose.translation * spec.radius
//       5. flip y: canvasY = designCenter.y - totalY
//
// Every tessellated shape yields zero or more simple closed polygons. A
// polygon is implicitly closed (its first point is NOT repeated at the end)
// and is expected to be filled with non-zero winding (`evenOdd = false`).

enum FlatGreekGeometry {
    static let canvasSize: Double = 512
    static let designCenter = FlatGreekPoint(x: 256, y: 278)

    // MARK: - Scalar helpers

    static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        if value.isNaN { return lower }
        return min(upper, max(lower, value))
    }

    static func rotate(_ point: FlatGreekPoint, radians: Double) -> FlatGreekPoint {
        let c = cos(radians)
        let s = sin(radians)
        return FlatGreekPoint(
            x: point.x * c - point.y * s,
            y: point.x * s + point.y * c
        )
    }

    // MARK: - Body projection

    /// Projects body-unit points (+y up, relative to body centre) into the
    /// 512x512 canvas (+y down). Pose translation is in body units and is
    /// applied around `designCenter` in design units (`translation * radius`),
    /// outside pose scale/rotation.
    struct BodyTransform: Sendable {
        let radius: Double
        let scaleX: Double
        let scaleY: Double
        let cosRotation: Double
        let sinRotation: Double
        let translationX: Double
        let translationY: Double
        let centerX: Double
        let centerY: Double

        init(spec: FlatGreekSpec, pose: FlatGreekPose) {
            self.radius = spec.radius.isFinite ? spec.radius : 122
            self.scaleX = pose.scaleX.isFinite ? pose.scaleX : 1
            self.scaleY = pose.scaleY.isFinite ? pose.scaleY : 1
            let degrees = pose.rotationDegrees.isFinite ? pose.rotationDegrees : 0
            let radians = degrees * Double.pi / 180
            self.cosRotation = cos(radians)
            self.sinRotation = sin(radians)
            self.translationX = pose.translation.x.isFinite ? pose.translation.x : 0
            self.translationY = pose.translation.y.isFinite ? pose.translation.y : 0
            self.centerX = FlatGreekGeometry.designCenter.x
            self.centerY = FlatGreekGeometry.designCenter.y
        }

        func apply(_ point: FlatGreekPoint) -> FlatGreekPoint {
            let sx = point.x * scaleX
            let sy = point.y * scaleY
            let rx = sx * cosRotation - sy * sinRotation
            let ry = sx * sinRotation + sy * cosRotation
            let canvasX = centerX + (translationX + rx) * radius
            let canvasY = centerY - (translationY + ry) * radius
            return FlatGreekPoint(
                x: canvasX.isFinite ? canvasX : centerX,
                y: canvasY.isFinite ? canvasY : centerY
            )
        }
    }

    // MARK: - Rest contour & harmonics

    /// Radial harmonic profile at `theta` (radians, +y-up model space):
    /// `r(theta) = 1 + sum(amplitude * cos(frequency * theta - phase))`,
    /// clamped to >= 0.35 for safety. Does not include `spec.radius`.
    static func restRadius(spec: FlatGreekSpec, theta: Double) -> Double {
        var value = 1.0
        for harmonic in spec.harmonics {
            let amplitude = harmonic.amplitude.isFinite ? harmonic.amplitude : 0
            let phase = harmonic.phase.isFinite ? harmonic.phase : 0
            let frequency = Double(harmonic.frequency)
            value += amplitude * cos(frequency * theta - phase)
        }
        if !value.isFinite { return 1 }
        return max(0.35, value)
    }

    /// Rest contour point in BODY UNITS (+x right, +y up), without
    /// `spec.radius` multiplication and without wobble.
    static func contourPoint(spec: FlatGreekSpec, angleRadians: Double) -> FlatGreekPoint {
        let theta = angleRadians.isFinite ? angleRadians : 0
        let r = restRadius(spec: spec, theta: theta)
        return FlatGreekPoint(x: r * cos(theta), y: r * sin(theta))
    }

    /// Anchor position in body units: rest-contour point at the polar angle,
    /// scaled by `radial`, plus `offset` (both applied before the body
    /// transform). Accessories stay attached to the rest silhouette.
    static func anchorPoint(spec: FlatGreekSpec, anchor: FlatGreekAnchor) -> FlatGreekPoint {
        let angleDegrees = anchor.angleDegrees.isFinite ? anchor.angleDegrees : 90
        let angleRadians = angleDegrees * Double.pi / 180
        let base = contourPoint(spec: spec, angleRadians: angleRadians)
        let radial = anchor.radial.isFinite ? anchor.radial : 1
        let offsetX = anchor.offset.x.isFinite ? anchor.offset.x : 0
        let offsetY = anchor.offset.y.isFinite ? anchor.offset.y : 0
        return FlatGreekPoint(
            x: base.x * radial + offsetX,
            y: base.y * radial + offsetY
        )
    }

    // MARK: - Body silhouette

    static let bodySegmentCount = 96

    /// Wobbling body silhouette in body units (+y up): 96 samples around the
    /// full circle (implicitly closed). Effective wobble amplitude is
    /// `w = (0.015 + pose.wobbleAmount) * spec.wobble` and
    /// `r(theta, t) = profile(theta) + w * (0.62*cos(2*theta - 1.9*t + 0.4)
    /// + 0.38*cos(3*theta + 1.3*t + 1.1) + 0.22*cos(5*theta - 0.7*t))`.
    static func bodyLocalPoints(spec: FlatGreekSpec, pose: FlatGreekPose, time: Double) -> [FlatGreekPoint] {
        let count = bodySegmentCount
        let t = time.isFinite ? time : 0
        let wobbleMultiplier = spec.wobble.isFinite ? spec.wobble : 1
        let wobbleAmount = pose.wobbleAmount.isFinite ? pose.wobbleAmount : 0
        let w = (0.015 + wobbleAmount) * wobbleMultiplier
        var points: [FlatGreekPoint] = []
        points.reserveCapacity(count)
        let step = 2 * Double.pi / Double(count)
        for index in 0..<count {
            let theta = step * Double(index)
            let profile = restRadius(spec: spec, theta: theta)
            let wobble = 0.62 * cos(2 * theta - t * 1.9 + 0.4) +
                0.38 * cos(3 * theta + t * 1.3 + 1.1) +
                0.22 * cos(5 * theta - t * 0.7)
            var r = profile + w * wobble
            if !r.isFinite { r = profile }
            r = max(0.2, r)
            points.append(FlatGreekPoint(x: r * cos(theta), y: r * sin(theta)))
        }
        return points
    }

    // MARK: - Shape tessellation

    /// Tessellates a `FlatGreekShape` (local body units, +y up) into zero or
    /// more simple closed polygons.
    static func tessellate(_ shape: FlatGreekShape) -> [[FlatGreekPoint]] {
        switch shape {
        case .polygon(let points):
            guard points.count >= 3,
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                return []
            }
            return [points]

        case .ellipse(let center, let radii):
            let rx = abs(radii.x)
            let ry = abs(radii.y)
            guard center.x.isFinite, center.y.isFinite,
                  rx.isFinite, ry.isFinite, rx > 1e-6, ry > 1e-6 else {
                return []
            }
            return [ellipseOutline(center: center, rx: rx, ry: ry, segments: 40)]

        case .capsule(let a, let b, let radius):
            let r = abs(radius)
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
                  r.isFinite, r > 1e-6 else {
                return []
            }
            let outline = capsuleOutline(a: a, b: b, radius: r, capSegments: 16)
            return outline.count >= 3 ? [outline] : []

        case .ring(let center, let radius, let thickness):
            return ringPolygons(center: center, radius: radius, thickness: thickness)

        case .crescent(let center, let radius, let offset, let biteRadius):
            return crescentPolygons(center: center, radius: radius, offset: offset, biteRadius: biteRadius)
        }
    }

    /// Axis-aligned ellipse with `segments` samples, CCW in +y-up space.
    static func ellipseOutline(center: FlatGreekPoint, rx: Double, ry: Double, segments: Int) -> [FlatGreekPoint] {
        let count = max(8, segments)
        var points: [FlatGreekPoint] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            let angle = 2 * Double.pi * Double(index) / Double(count)
            points.append(FlatGreekPoint(
                x: center.x + rx * cos(angle),
                y: center.y + ry * sin(angle)
            ))
        }
        return points
    }

    /// Thick round-capped line (stadium/capsule) outline: two half-circles
    /// (one per cap) connected by the two tangent lines, CCW in +y-up space.
    /// `capSegments` is the number of arc segments per cap (16 by default).
    static func capsuleOutline(a: FlatGreekPoint, b: FlatGreekPoint, radius: Double, capSegments: Int) -> [FlatGreekPoint] {
        let r = abs(radius)
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = (dx * dx + dy * dy).squareRoot()
        let segments = max(2, capSegments)
        if !length.isFinite || length < 1e-9 {
            let circleSegments = max(24, segments * 2 + 8)
            return ellipseOutline(center: a, rx: r, ry: r, segments: circleSegments)
        }
        let phi = atan2(dy, dx)
        var points: [FlatGreekPoint] = []
        points.reserveCapacity(2 * (segments + 1))
        // Cap around `b`: from phi - pi/2 to phi + pi/2 (CCW, through the front).
        for index in 0...segments {
            let angle = phi - Double.pi / 2 + Double.pi * Double(index) / Double(segments)
            points.append(FlatGreekPoint(
                x: b.x + r * cos(angle),
                y: b.y + r * sin(angle)
            ))
        }
        // Cap around `a`: from phi + pi/2 to phi + 3*pi/2 (CCW, through the back).
        for index in 0...segments {
            let angle = phi + Double.pi / 2 + Double.pi * Double(index) / Double(segments)
            points.append(FlatGreekPoint(
                x: a.x + r * cos(angle),
                y: a.y + r * sin(angle)
            ))
        }
        return points
    }

    /// Upright (or flat, when height < width) rounded pill outline centered at
    /// the origin, CCW in +y-up space. When the height is at least the width
    /// this is a vertical capsule with cap radius width/2 and total height
    /// `height`; when the width exceeds the height it smoothly becomes a
    /// horizontal capsule (a squashed stadium / slit) so the shape never
    /// degenerates. `taper` (0...0.55) narrows the top half horizontally.
    static func pillOutline(width: Double, height: Double, taper: Double) -> [FlatGreekPoint] {
        let w = max(1e-5, abs(width))
        let h = max(1e-5, abs(height))
        let halfWidth = w * 0.5
        let halfHeight = h * 0.5
        var points: [FlatGreekPoint]
        if halfHeight >= halfWidth {
            let halfSegment = halfHeight - halfWidth
            points = capsuleOutline(
                a: FlatGreekPoint(x: 0, y: -halfSegment),
                b: FlatGreekPoint(x: 0, y: halfSegment),
                radius: halfWidth,
                capSegments: 16
            )
        } else {
            let halfSegment = halfWidth - halfHeight
            points = capsuleOutline(
                a: FlatGreekPoint(x: -halfSegment, y: 0),
                b: FlatGreekPoint(x: halfSegment, y: 0),
                radius: halfHeight,
                capSegments: 16
            )
        }
        let taperAmount = clamp(taper.isFinite ? taper : 0, 0, 0.55)
        if taperAmount > 0.001 && halfHeight > 1e-6 {
            var tapered: [FlatGreekPoint] = []
            tapered.reserveCapacity(points.count)
            for point in points {
                if point.y > 0 {
                    let ratio = min(1.0, point.y / halfHeight)
                    let factor = 1 - taperAmount * ratio
                    tapered.append(FlatGreekPoint(x: point.x * factor, y: point.y))
                } else {
                    tapered.append(point)
                }
            }
            points = tapered
        }
        return points
    }

    /// Thick circular arc stroke as a simple annular-sector polygon centered
    /// at the origin in +y-up space. `archUp == true` produces a ∩ arch (an
    /// upside-down U, opening down); `archUp == false` produces a ∪ arch
    /// (opening up). `halfSpanRadians` is half of the angular sweep around the
    /// top/bottom; `outerRadius` is the outer circle radius and `thickness` is
    /// the radial stroke thickness (clamped to a sane fraction of the radius
    /// so the inner arc always remains non-degenerate).
    static func arcStrokeOutline(outerRadius: Double, thickness: Double, halfSpanRadians: Double, archUp: Bool) -> [FlatGreekPoint] {
        let ro = max(1e-5, abs(outerRadius))
        let requestedThickness = abs(thickness)
        let effectiveThickness = clamp(requestedThickness, ro * 0.12, ro * 0.84)
        let ri = ro - effectiveThickness
        let span = clamp(halfSpanRadians, 0.25, Double.pi * 0.62)
        let drop = ro * (1 + cos(span)) * 0.5
        let count = 20
        let start = Double.pi * 0.5 - span
        let end = Double.pi * 0.5 + span
        var points: [FlatGreekPoint] = []
        points.reserveCapacity(2 * (count + 1))
        // Outer arc: CCW from start to end around the arc centre (0, -drop).
        for index in 0...count {
            let angle = start + (end - start) * Double(index) / Double(count)
            points.append(FlatGreekPoint(
                x: ro * cos(angle),
                y: -drop + ro * sin(angle)
            ))
        }
        // Inner arc: back from end to start (CW), closing the annular sector.
        for index in 0...count {
            let angle = end - (end - start) * Double(index) / Double(count)
            points.append(FlatGreekPoint(
                x: ri * cos(angle),
                y: -drop + ri * sin(angle)
            ))
        }
        guard !archUp else { return points }
        // Mirror across the x axis, reversing order to keep CCW winding.
        var mirrored: [FlatGreekPoint] = []
        mirrored.reserveCapacity(points.count)
        for point in points.reversed() {
            mirrored.append(FlatGreekPoint(x: point.x, y: -point.y))
        }
        return mirrored
    }

    /// Annulus (ring) as one polygon: outer arc 0 -> 2*pi (CCW, 64 segments)
    /// followed by the inner arc 2*pi -> 0 (CW, 64 segments), connected by a
    /// zero-width radial slit at angle 0. Under non-zero winding the band has
    /// winding 1 and the hole has winding 0, so no even-odd fill is needed.
    /// `radius` is the outer radius and `thickness` the radial band width; if
    /// the band is at least the radius the result falls back to a full disc.
    private static func ringPolygons(center: FlatGreekPoint, radius: Double, thickness: Double) -> [[FlatGreekPoint]] {
        let outer = abs(radius)
        let band = abs(thickness)
        guard center.x.isFinite, center.y.isFinite,
              outer.isFinite, band.isFinite,
              outer > 1e-6, band > 1e-6 else {
            return []
        }
        let inner = outer - band
        let segments = 64
        if inner <= outer * 1e-4 {
            return [ellipseOutline(center: center, rx: outer, ry: outer, segments: segments)]
        }
        var points: [FlatGreekPoint] = []
        points.reserveCapacity((segments + 1) * 2)
        for index in 0...segments {
            let angle = 2 * Double.pi * Double(index) / Double(segments)
            points.append(FlatGreekPoint(
                x: center.x + outer * cos(angle),
                y: center.y + outer * sin(angle)
            ))
        }
        for index in stride(from: segments, through: 0, by: -1) {
            let angle = 2 * Double.pi * Double(index) / Double(segments)
            points.append(FlatGreekPoint(
                x: center.x + inner * cos(angle),
                y: center.y + inner * sin(angle)
            ))
        }
        return [points]
    }

    /// Crescent: outer circle (radius `radius` at `center`) minus a bite circle
    /// (radius `biteRadius` at `center + offset`). Traces the outer arc that
    /// stays outside the bite circle plus the bite arc that falls inside the
    /// outer circle, forming one simple concave polygon (CCW in +y-up space).
    /// Works for any `|offset| < radius + biteRadius`. Graceful fallbacks:
    ///   * bite radius <= 0 / disjoint / contained inside outer -> full disc
    ///   * bite circle covers the entire outer disc -> empty (no polygons)
    private static func crescentPolygons(center: FlatGreekPoint, radius: Double, offset: FlatGreekPoint, biteRadius: Double) -> [[FlatGreekPoint]] {
        let outer = abs(radius)
        let r = abs(biteRadius)
        guard center.x.isFinite, center.y.isFinite,
              offset.x.isFinite, offset.y.isFinite,
              outer.isFinite, r.isFinite, outer > 1e-6 else {
            return []
        }
        let disc = ellipseOutline(center: center, rx: outer, ry: outer, segments: 48)
        if r <= 1e-9 { return [disc] }
        let d = (offset.x * offset.x + offset.y * offset.y).squareRoot()
        if d < 1e-9 {
            if r >= outer { return [] }
            return [disc]
        }
        // Bite circle contains the entire outer disc.
        if d + outer <= r + 1e-9 { return [] }
        // Disjoint or tangent externally: nothing is cut.
        if d >= outer + r - 1e-9 { return [disc] }
        // Bite circle sits entirely inside the outer circle (or contains it,
        // already handled): cannot carve a simple crescent -> full disc.
        if d <= abs(outer - r) + 1e-9 { return [disc] }

        let alpha = atan2(offset.y, offset.x)
        let cosBeta = clamp((d * d + outer * outer - r * r) / (2 * d * outer), -1, 1)
        let beta = acos(cosBeta)
        let cosGamma = clamp((d * d + r * r - outer * outer) / (2 * d * r), -1, 1)
        let gamma = acos(cosGamma)
        let sweepOuter = 2 * Double.pi - 2 * beta
        let sweepInner = 2 * gamma
        guard sweepOuter.isFinite, sweepInner.isFinite,
              sweepOuter > 1e-4, sweepInner > 1e-4 else {
            return [disc]
        }
        let outerCount = max(6, min(96, Int((64 * sweepOuter / (2 * Double.pi)).rounded(.up))))
        let innerCount = max(4, min(96, Int((64 * sweepInner / (2 * Double.pi)).rounded(.up))))
        let biteCenter = FlatGreekPoint(x: center.x + offset.x, y: center.y + offset.y)
        var points: [FlatGreekPoint] = []
        points.reserveCapacity(outerCount + innerCount + 2)

        // Retained outer arc: from the first intersection (alpha + beta) CCW
        // around the far side of the outer circle to the second (alpha + 2pi - beta).
        let outerStart = alpha + beta
        for index in 0...outerCount {
            let angle = outerStart + sweepOuter * Double(index) / Double(outerCount)
            points.append(FlatGreekPoint(
                x: center.x + outer * cos(angle),
                y: center.y + outer * sin(angle)
            ))
        }
        // Bite arc inside the outer circle: from angle (alpha + pi + gamma) on
        // the bite circle back (decreasing angle) to (alpha + pi - gamma),
        // skipping both endpoints since they coincide with the outer arc ends.
        let innerStart = alpha + Double.pi + gamma
        for index in 1..<innerCount {
            let angle = innerStart - sweepInner * Double(index) / Double(innerCount)
            points.append(FlatGreekPoint(
                x: biteCenter.x + r * cos(angle),
                y: biteCenter.y + r * sin(angle)
            ))
        }
        return points.count >= 3 ? [points] : [disc]
    }

    // MARK: - Parts

    /// Tessellates and transforms all shapes of a part into canvas polygons.
    /// Each shape polygon is rotated around the part's anchor origin
    /// (`part.rotationDegrees`, CCW in +y-up), translated by `anchor`, then
    /// projected with the body transform.
    static func partPolygons(part: FlatGreekPart, anchor: FlatGreekPoint, transform: BodyTransform) -> [[FlatGreekPoint]] {
        let rotationRadians = (part.rotationDegrees.isFinite ? part.rotationDegrees : 0) * Double.pi / 180
        let c = cos(rotationRadians)
        let s = sin(rotationRadians)
        var polygons: [[FlatGreekPoint]] = []
        for shape in part.shapes {
            let tessellated = tessellate(shape)
            for polygon in tessellated {
                guard polygon.count >= 3 else { continue }
                var mapped: [FlatGreekPoint] = []
                mapped.reserveCapacity(polygon.count)
                for point in polygon {
                    let lx = point.x * c - point.y * s + anchor.x
                    let ly = point.x * s + point.y * c + anchor.y
                    mapped.append(transform.apply(FlatGreekPoint(x: lx, y: ly)))
                }
                polygons.append(mapped)
            }
        }
        return polygons
    }

    // MARK: - Bounds

    /// Bounding box over all polygon points in canvas coordinates. Always
    /// returns a finite rectangle (falls back to a zero-size box at
    /// `designCenter` when no finite points exist).
    static func bounds(of polygons: [[FlatGreekPoint]]) -> FlatGreekRect {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var found = false
        for polygon in polygons {
            for point in polygon {
                guard point.x.isFinite, point.y.isFinite else { continue }
                found = true
                if point.x < minX { minX = point.x }
                if point.y < minY { minY = point.y }
                if point.x > maxX { maxX = point.x }
                if point.y > maxY { maxY = point.y }
            }
        }
        if !found {
            let c = FlatGreekGeometry.designCenter
            return FlatGreekRect(minX: c.x, minY: c.y, maxX: c.x, maxY: c.y)
        }
        return FlatGreekRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }
}
