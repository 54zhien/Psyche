//
//  GrokDecorKit.swift
//  Psyche - Grok Bot morph decor layer (official geometry and timing).
//
//  Foundation-only port of the 13 Grok Bot morph states from the readable
//  official player port (`D:/PiDev/.tmp/grok-ref/motion/grok-player.js`,
//  lines ~1130-1745: `Lh`, `eE`, `oE`..`mE`, `yE`, `TE`, `ME`, outline helpers
//  `yM/us/mM/EM/PM/AM/gM/IM/kM/SM`, `buildModel`). The numeric constants come
//  from `grok-recipes.json` (`constants.morph`, `constants.runtime.zoomDefault`)
//  through the generated block at the bottom of this file's `Constants` enum.
//
//  NOTHING here is shared with `OlympusDecor.swift`; this is the real
//  procedural decor port. It is pure, value-typed, and designed for Swift 6
//  strict concurrency (all public value types are Sendable; the only static
//  storage is immutable lookup/table data).
//
//  ## Coordinate system
//
//  `compose(_:)` works in an output canvas of `input.canvasSize` square units
//  (default **512 x 512**, origin top-left, y down). `canvasSize` is the side
//  of the coordinate box, not the on-screen point size. `displaySize` only
//  feeds the small-size zoom polish (`overallZoom` attenuation below ~134
//  units; pass the same value as `canvasSize` unless you are deliberately
//  modeling the official small-renderer damping, in which case pass the
//  on-screen side).
//
//  Official renderer coordinate pipeline (mirrored here):
//
//      designCenter = 114.2705                     (Constants.canvasCenter)
//      zoomDefault  = 0.6                          (Constants.zoomDefault)
//      markOffset   = 114.5                        (Constants.markOffset)
//      markScale    = zoomDefault * canvasSize / 2 / designCenter
//
//      partsG: translate(c/2, c/2) scale(markScale) translate(-designCenter, -designCenter)
//      headG:  translate(cx + headTranslate.x, cy + headTranslate.y)
//              rotate(headRotationDegrees)
//              scale(headScale)
//              translate(-cx, -cy)
//      zoomG:  if zoom != 1: translate(p,p) scale(zoom) translate(-p,-p)
//              p = c/2 + (markOffset - designCenter) * markScale
//
//  `parts` and `core.polygon` / `core.ringPolygon` below already have ALL of
//  that baked into canvas coordinates (mark mapping, head transform and
//  overall zoom), so a renderer can fill/stroke those polygons directly.
//  Raw core values (`core.baseScale`, `core.dx`, `core.dy`,
//  `core.rotationDegrees`, `core.opacity`, `core.round`, `core.ringDesign`),
//  plus the pre-head `core.bodyOutline`, `core.center`, `core.headScale`,
//  `core.headTranslate` and `overallZoom` / `zoomPivot`, are exposed for an
//  engine that wants to integrate the core with its own body/eye geometry.
//
//  ## Official drawing order and color roles
//
//  In morph mode the official renderer draws, back to front:
//
//    1. `parts` (all of them, in array order = z-order) inside partsG.
//       Every official part is painted with the body/ink color (`fill` for
//       discs/shapes, `stroke` for rings/strokes, with `linecap=round` and
//       `linejoin=round` on strokes). All parts sit BEHIND the core; the
//       official layer has no front/overlay parts.
//    2. The body/core silhouette inside headG, filled with the ink color.
//       Its geometry is the official `bodyPts`: the base ellipse outline
//       blended by `core.round` toward the round 96-gon core ring (see
//       `core.bodyOutline` for the pre-head outline and `core.polygon` for
//       the final transformed polygon). In the official engine the eyes
//       are NOT drawn in morph mode once `amount >= 0.5`
//       (`isFaceVisible == false`); they are drawn inside headG before the
//       body opacity is applied (so eyes are only visible while
//       `core.opacity` is > 0).
//    3. Eyes: in morph mode eyes use the `.spot` color if `cutout == false`
//       (clipped to the body), or they are holes masked out of the body if
//       `cutout == true` (`GrokDecorPaintRole.cutout` describes that
//       option; no part paints with it). `eyesPaint` is always `.spot`.
//       Parts are not masked by the eye holes.
//
//  `core.opacity` applies only to the core body/eyes (headG), not to the
//  decor parts; each part carries its own `opacity`. `core.dx/dy` are in
//  design units; `core.headTranslate` is the same displacement mapped
//  through `markScale` (canvas units before `overallZoom`). `overallZoom`
//  is the official `zoom` factor applied by zoomG after both partsG and
//  headG (including the `kindZoom` small-size polish and the damping for
//  small display sizes).
//
//  ## Parts representation
//
//  Each `GrokDecorPart` has both structured `geometry` and a ready-to-fill
//  `polygon`:
//    * `.disc`: filled circle center/radius (48-gon polygon).
//    * `.ring`: a stroked circle of center/radius/width. A full ring's
//      `polygon` is a keyhole annulus (outer contour plus reversed inner
//      contour bridged at angle 0) and must be filled even-odd or non-zero.
//      A partial arc (`arcFraction != nil`, e.g. progress) is a band with
//      radial flat ends; `startDegrees` is the SVG-style start angle
//      (-90 = 12 o'clock, positive clockwise in y-down coords).
//    * `.shape`: closed polygon in canvas coords (pencil shaft, bang bar).
//    * `.stroke`: dense Catmull-Rom-sampled centerline plus width; since
//      official ink uses round line caps/joins, a FILLED round-join ribbon
//      outline is also supplied as `polygon`. You may instead stroke
//      `geometry.points` with width `geometry.width`, lineCap/lineJoin round.
//
//  Arc/cap geometry is polygonized (96-segment rings, 48-segment discs,
//  sampled semicircular caps), matching the official vector paths to well
//  under 0.1 px at 512 unless noted in the report. Original SVG transform
//  strings serialized some values with fixed rounding (0.1 design units for
//  translates/rotations, 0.001 for scale); this port keeps full Double
//  precision.
//
//  `spin` in `GrokMorphInput` is accepted for API parity with the runtime
//  morph snapshot but is not consumed by the official decor composer.
//
//  ## Timing inputs
//
//  All times are in seconds. `stateTime` and `shotTime` drive the current
//  kind; `outgoingStateTime` / `outgoingShotTime` drive the outgoing kind
//  during a swap (`swap < 0.999`). Internal generators convert to
//  milliseconds where the official code does (`* 1000`).
//

import Foundation

// MARK: - Public kinds and value types

/// The 13 Grok Bot states that use the procedural morph decor layer.
public enum GrokMorphKind: String, CaseIterable, Sendable {
    case dots
    case orbit
    case radar
    case progress
    case gather
    case wave
    case send
    case receive
    case dock
    case ball
    case pencil
    case bang
    case standby
}

/// A point in either design space or canvas space; the owning API always
/// documents which space its coordinates are in.
public struct GrokDecorPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Color role for a decor shape. Official morph mode has one body/ink color
/// and one spot color for the eyes; `cutout` is only an eye-hole option.
public enum GrokDecorPaintRole: String, Sendable {
    /// Body/ink color: core silhouette and every decor part.
    case body
    /// Spot color: eyes (when not cut out).
    case spot
    /// Cutout eye option; not used as a paint fill by any part.
    case cutout
}

/// Z-order relative to the morph core body. The official renderer always
/// paints every decor part behind the core; `.inFront` is reserved so callers
/// can model future overlay layers without changing the part model.
public enum GrokDecorLayer: String, Sendable {
    case behindCore
    case inFront
}

public enum GrokDecorPartType: String, Sendable {
    case disc
    case ring
    case shape
    case stroke
}

/// Structured, canvas-space geometry of a decor part. All coordinates are
/// final output-canvas coordinates (mark mapping + overall zoom baked in).
public enum GrokDecorGeometry: Sendable {
    case disc(center: GrokDecorPoint, radius: Double)
    case ring(
        center: GrokDecorPoint,
        radius: Double,
        width: Double,
        arcFraction: Double?,
        startDegrees: Double
    )
    case shape(polygon: [GrokDecorPoint])
    case stroke(points: [GrokDecorPoint], width: Double)
}

/// One procedural decoration, in final canvas coordinates.
public struct GrokDecorPart: Sendable {
    /// Stable official key, e.g. `dots.0`, `radar.2`, `progress.arc`,
    /// `pencil.ink`, `wave.-2`. Keys are unique within a composition except
    /// when an outgoing and current kind are the same kind during a swap.
    public let key: String
    public let type: GrokDecorPartType
    public let geometry: GrokDecorGeometry
    /// Ready-to-fill outline polygon in canvas coordinates. For full rings
    /// this is a keyhole annulus (use even-odd or non-zero fill); for strokes
    /// this is a round-cap/round-join ribbon equivalent to stroking
    /// `geometry.points`.
    public let polygon: [GrokDecorPoint]
    /// Part opacity, independent of `GrokMorphComposition.core.opacity`.
    public let opacity: Double
    /// Paint role; always `.body` in the official morph decor layer.
    public let paint: GrokDecorPaintRole
    /// Z-order; always `.behindCore` in the official morph decor layer.
    public let layer: GrokDecorLayer
    /// Which generator produced this part (outgoing kind during a swap).
    public let sourceKind: GrokMorphKind
}

/// Core/body information for the round morph silhouette.
public struct GrokDecorCore: Sendable {
    /// The official 96-gon design ring (`$h`) at 2.0 scale around the design
    /// center, in raw design coordinates (not canvas coordinates).
    public let ringDesign: [GrokDecorPoint]

    /// Raw composer `core.scale` (normalized body/core scale before the
    /// head pose ratio). `headScale` is the final TE scale.
    public let baseScale: Double
    /// Raw composer core dx in design units (before `markScale`).
    public let dx: Double
    /// Raw composer core dy in design units (before `markScale`).
    public let dy: Double
    /// Core rotation in degrees (applied to the head/body transform).
    public let rotationDegrees: Double
    /// Core body/eyes opacity (`headG` opacity); does not multiply parts.
    public let opacity: Double
    /// 0...1 blend from the base body outline toward the round core ring.
    public let round: Double

    /// Body pose center in output canvas coordinates BEFORE the head
    /// transform and overall zoom (official `buildModel.center`, normalized).
    public let center: GrokDecorPoint
    /// Final TE head scale (includes the `zoomDefault / poseZoom` ratio).
    public let headScale: Double
    /// TE head translation in canvas units before overall zoom.
    public let headTranslate: GrokDecorPoint
    /// Blended pre-head, pre-zoom body outline in canvas coordinates
    /// (official `bodyPts` normalized to canvasSize). Length equals
    /// `ringPolygon`'s underlying angle count (typically 192).
    public let bodyOutline: [GrokDecorPoint]
    /// Final core polygon in canvas coordinates: head transform applied to
    /// `bodyOutline`, then the overall zoom about `zoomPivot`.
    public let polygon: [GrokDecorPoint]
    /// Final transformed raw 96-gon core ring polygon in canvas coordinates
    /// (head transform + overall zoom; not resampled to `bodyOutline` angles).
    public let ringPolygon: [GrokDecorPoint]

    /// Convenience: head rotation in radians.
    public var headRotationRadians: Double { rotationDegrees * Double.pi / 180.0 }
}

/// Everything needed to draw one frame of the morph decor layer.
public struct GrokMorphComposition: Sendable {
    /// Current morph kind (`nil` means no morph).
    public let kind: GrokMorphKind?
    /// Effective outgoing kind: `nil` when `swap >= 0.999`.
    public let outgoing: GrokMorphKind?
    /// Clamped amount (0...1).
    public let amount: Double
    /// Clamped swap (0...1).
    public let swap: Double
    /// Official `isFaceVisible`: eyes are drawn in morph mode only when
    /// `amount < 0.5` (the runtime drops the eye geometry at/after 0.5).
    public let isFaceVisible: Bool

    /// Official overall morph zoom factor (zoomG), including kindZoom and
    /// small-display damping.
    public let overallZoom: Double
    /// Zoom pivot in canvas coordinates (zoomG translate pivot).
    public let zoomPivot: GrokDecorPoint
    /// Output coordinate side (default `512`).
    public let canvasSize: Double
    /// `zoomDefault * canvasSize / 2 / designCenter`, in canvas units per
    /// design unit. Note this does NOT include `poseZoom`.
    public let markScale: Double
    /// Design-space center (`114.2705`) used by parts and ring geometry.
    public let designCenter: Double
    /// Pose center in canvas coords before head transform/overall zoom
    /// (same value as `core.center`).
    public let center: GrokDecorPoint

    /// Decor parts in z-order (paint in array order). All official parts are
    /// behind the core.
    public let parts: [GrokDecorPart]
    /// Core body silhouette, round ring, transform and opacity data.
    public let core: GrokDecorCore
    /// Paint role for eyes: always `.spot`.
    public let eyesPaint: GrokDecorPaintRole
    /// Whether eye holes are cut out of the body (`input.cutout`).
    public let cutout: Bool
}

/// Inputs for `GrokDecorKit.compose(_:)`.
///
/// Use `stateTime`/`shotTime` for the current `kind`, and
/// `outgoingStateTime`/`outgoingShotTime` for `outgoing` while `swap < 1`.
/// `poseZoom` is the body pose scale (the official `frame.zoom`, default
/// `zoomDefault = 0.6`); it affects the core radius and pose but, like the
/// official code, not `markScale` (decor part spacing is tied to the canvas).
public struct GrokMorphInput: Sendable {
    /// Current morph kind. `nil` with `amount == 0` is the non-morph pose.
    public var kind: GrokMorphKind?
    /// Outgoing kind during a swap (`swap < 0.999`); ignored otherwise.
    public var outgoing: GrokMorphKind?
    /// Morph amount, clamped to 0...1.
    public var amount: Double
    /// Split weight between outgoing and current kind, clamped to 0...1.
    public var swap: Double
    /// Accepted for parity with the runtime snapshot; not used by decor.
    public var spin: Double
    /// Current kind state time in seconds (drives loops/phases).
    public var stateTime: Double
    /// Current kind shot time in seconds (progress, gather).
    public var shotTime: Double
    /// Outgoing kind state time in seconds during a swap.
    public var outgoingStateTime: Double
    /// Outgoing kind shot time in seconds during a swap.
    public var outgoingShotTime: Double
    /// Reduced-motion flag: removes dots lift motion / pop/tone animation.
    public var reducedMotion: Bool
    /// On-screen side used ONLY for the small-size zoom damping in
    /// `overallZoom`; default 512 (no damping for >= 134).
    public var displaySize: Double
    /// Side of the square output coordinate box; default 512.
    public var canvasSize: Double
    /// Body pose scale (official frame.zoom); default 0.6. Affects core
    /// radius/center and the TE head transform but not decor markScale.
    public var poseZoom: Double
    /// Body squash multipliers (x, y); default 1, 1.
    public var squashX: Double
    public var squashY: Double
    /// Body pose offset in pose-radius units; default 0, 0.
    public var poseOffsetX: Double
    public var poseOffsetY: Double
    /// Y squash anchor (0 = top-ish anchor math from official bT).
    public var squashAnchor: Double
    /// Eye cutout option copied into the composition for the renderer.
    public var cutout: Bool

    public init(
        kind: GrokMorphKind? = nil,
        outgoing: GrokMorphKind? = nil,
        amount: Double = 1.0,
        swap: Double = 1.0,
        spin: Double = 0.0,
        stateTime: Double = 0.0,
        shotTime: Double = 0.0,
        outgoingStateTime: Double = 0.0,
        outgoingShotTime: Double = 0.0,
        reducedMotion: Bool = false,
        displaySize: Double = 512.0,
        canvasSize: Double = 512.0,
        poseZoom: Double = 0.6,
        squashX: Double = 1.0,
        squashY: Double = 1.0,
        poseOffsetX: Double = 0.0,
        poseOffsetY: Double = 0.0,
        squashAnchor: Double = 0.0,
        cutout: Bool = true
    ) {
        self.kind = kind
        self.outgoing = outgoing
        self.amount = amount
        self.swap = swap
        self.spin = spin
        self.stateTime = stateTime
        self.shotTime = shotTime
        self.outgoingStateTime = outgoingStateTime
        self.outgoingShotTime = outgoingShotTime
        self.reducedMotion = reducedMotion
        self.displaySize = displaySize
        self.canvasSize = canvasSize
        self.poseZoom = poseZoom
        self.squashX = squashX
        self.squashY = squashY
        self.poseOffsetX = poseOffsetX
        self.poseOffsetY = poseOffsetY
        self.squashAnchor = squashAnchor
        self.cutout = cutout
    }
}

// MARK: - Namespace

/// Grok Bot morph decor: 13 procedural generators + official composer.
public enum GrokDecorKit {

    // MARK: Public constants

    /// Official design-space center of the mark field (`114.2705`).
    public static let designCenter: Double = 114.2705
    /// Official `zoomDefault` / `frame.zoom` default (`0.6`).
    public static let zoomDefault: Double = 0.6
    /// Official mark offset (`114.5`) used by the small-size zoom pivot.
    public static let markOffset: Double = 114.5
    /// `zoomDefault * canvasSize / 2 / designCenter`.
    public static func markScale(forCanvasSize canvasSize: Double) -> Double {
        return zoomDefault * canvasSize / 2.0 / designCenter
    }

    // MARK: Public polygon helpers

    /// Generic polygon builders equivalent to the original SVG path shapes
    /// used by the morph decorations (circles/dots, rings/arcs, capsules and
    /// rounded bars, triangles, Catmull-Rom trail and round stroke ribbon).
    /// All functions return closed polygons in whatever coordinate space
    /// their inputs are given in.
    public enum Polygons {

        /// Circle/dot polygon. Returns `[]` for non-positive radius or
        /// non-positive segment count. With 48 segments the bounding box is
        /// exact because cardinal angles are included.
        public static func circle(center: GrokDecorPoint, radius: Double, segments: Int = 48) -> [GrokDecorPoint] {
            guard radius > 0.0 && segments > 0 else { return [] }
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(segments)
            let twoPi = Double.pi * 2.0
            for i in 0..<segments {
                let a = Double(i) / Double(segments) * twoPi
                pts.append(GrokDecorPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius))
            }
            return pts
        }

        /// Standard parametric ellipse polygon (x = cx + rx*cos, y = cy + ry*sin).
        public static func ellipse(
            center: GrokDecorPoint,
            rx: Double,
            ry: Double,
            segments: Int = 64
        ) -> [GrokDecorPoint] {
            let n = max(3, segments)
            let twoPi = Double.pi * 2.0
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(n)
            for i in 0..<n {
                let a = Double(i) / Double(n) * twoPi
                pts.append(GrokDecorPoint(x: center.x + cos(a) * rx, y: center.y + sin(a) * ry))
            }
            return pts
        }

        /// Capsule (stadium) from `start` to `end` with the given radius.
        /// Semicircular end caps are sampled with `capSegments` steps.
        public static func capsule(
            start: GrokDecorPoint,
            end: GrokDecorPoint,
            radius: Double,
            capSegments: Int = 16
        ) -> [GrokDecorPoint] {
            guard radius > 0.0 else { return [] }
            let seg = max(1, capSegments)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let len = (dx * dx + dy * dy).squareRoot()
            let phi = len > 1e-12 ? atan2(dy, dx) : 0.0
            let halfPi = Double.pi / 2.0
            let pi = Double.pi
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(2 * (seg + 1))
            // End cap around `end`: phi - pi/2 ... phi + pi/2.
            for k in 0...seg {
                let a = phi - halfPi + pi * Double(k) / Double(seg)
                pts.append(GrokDecorPoint(x: end.x + cos(a) * radius, y: end.y + sin(a) * radius))
            }
            // Start cap around `start`: phi + pi/2 ... phi + 3*pi/2.
            for k in 0...seg {
                let a = phi + halfPi + pi * Double(k) / Double(seg)
                pts.append(GrokDecorPoint(x: start.x + cos(a) * radius, y: start.y + sin(a) * radius))
            }
            return pts
        }

        /// Vertical fully-rounded bar whose centre is `(centerX, centerY)`
        /// (equivalent to the original GT rounded shaft path). Width is
        /// the bar width, cap radius is width/2.
        public static func verticalRoundedBar(
            centerX: Double,
            centerY: Double,
            width: Double,
            height: Double,
            capSegments: Int = 16
        ) -> [GrokDecorPoint] {
            let w = abs(width)
            let h = max(abs(height), w)
            let radius = w / 2.0
            let halfSpan = (h - w) / 2.0
            let start = GrokDecorPoint(x: centerX, y: centerY - halfSpan)
            let end = GrokDecorPoint(x: centerX, y: centerY + halfSpan)
            return capsule(start: start, end: end, radius: radius, capSegments: capSegments)
        }

        /// Axis-aligned rounded rectangle (a general "rounded bar" builder).
        /// `cornerRadius` is clamped to half the shorter side; four corner
        /// arcs are sampled with `cornerSegments` subdivisions each.
        public static func roundedRect(
            center: GrokDecorPoint,
            width: Double,
            height: Double,
            cornerRadius: Double,
            cornerSegments: Int = 8
        ) -> [GrokDecorPoint] {
            let w = abs(width)
            let h = abs(height)
            let r = max(0.0, min(cornerRadius, min(w, h) / 2.0))
            if r <= 0.0 {
                return [
                    GrokDecorPoint(x: center.x - w / 2.0, y: center.y - h / 2.0),
                    GrokDecorPoint(x: center.x + w / 2.0, y: center.y - h / 2.0),
                    GrokDecorPoint(x: center.x + w / 2.0, y: center.y + h / 2.0),
                    GrokDecorPoint(x: center.x - w / 2.0, y: center.y + h / 2.0),
                ]
            }
            let seg = max(1, cornerSegments)
            let halfPi = Double.pi / 2.0
            let corners: [(cx: Double, cy: Double, start: Double)] = [
                (center.x - w / 2.0 + r, center.y - h / 2.0 + r, Double.pi),
                (center.x + w / 2.0 - r, center.y - h / 2.0 + r, Double.pi * 1.5),
                (center.x + w / 2.0 - r, center.y + h / 2.0 - r, 0.0),
                (center.x - w / 2.0 + r, center.y + h / 2.0 - r, halfPi),
            ]
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(4 * (seg + 1))
            for corner in corners {
                for k in 0...seg {
                    let a = corner.start + halfPi * Double(k) / Double(seg)
                    pts.append(GrokDecorPoint(x: corner.cx + cos(a) * r, y: corner.cy + sin(a) * r))
                }
            }
            return pts
        }

        /// Triangle polygon (closed by the renderer/fill).
        public static func triangle(
            _ p0: GrokDecorPoint,
            _ p1: GrokDecorPoint,
            _ p2: GrokDecorPoint
        ) -> [GrokDecorPoint] {
            return [p0, p1, p2]
        }

        /// Annulus/partial-arc band polygon for rings and progress arcs.
        ///
        /// - If `arcFraction == nil` or `>= 1`, returns a keyhole annulus
        ///   polygon (outer contour, bridge, reversed inner contour, bridge)
        ///   intended for even-odd or non-zero fill.
        /// - Otherwise returns a band swept clockwise in y-down coords from
        ///   `startDegrees` through `arcFraction * 360` degrees, with flat
        ///   radial ends (matching SVG butt-capped dash arcs).
        /// - `segments` is the full-circle segment count (default 96).
        public static func ringBand(
            center: GrokDecorPoint,
            radius: Double,
            width: Double,
            arcFraction: Double? = nil,
            startDegrees: Double = 0.0,
            segments: Int = 96
        ) -> [GrokDecorPoint] {
            let seg = max(1, segments)
            let rOut = radius + width / 2.0
            let rIn = max(0.0, radius - width / 2.0)
            guard rOut > 0.0 && width > 0.0 else { return [] }
            let isFull: Bool
            if let f = arcFraction {
                isFull = f >= 1.0
            } else {
                isFull = true
            }
            let twoPi = Double.pi * 2.0
            if isFull {
                var outer: [GrokDecorPoint] = []
                var inner: [GrokDecorPoint] = []
                outer.reserveCapacity(seg)
                inner.reserveCapacity(seg)
                for i in 0..<seg {
                    let a = Double(i) / Double(seg) * twoPi
                    let c = cos(a)
                    let s = sin(a)
                    outer.append(GrokDecorPoint(x: center.x + c * rOut, y: center.y + s * rOut))
                    inner.append(GrokDecorPoint(x: center.x + c * rIn, y: center.y + s * rIn))
                }
                var pts: [GrokDecorPoint] = []
                pts.reserveCapacity(2 * seg + 4)
                pts.append(contentsOf: outer)
                pts.append(outer[0])
                pts.append(inner[0])
                for i in stride(from: seg - 1, through: 0, by: -1) {
                    pts.append(inner[i])
                }
                pts.append(inner[0])
                return pts
            }
            let frac = max(0.0, arcFraction ?? 0.0)
            if frac <= 0.0 { return [] }
            let steps = max(6, Int((Double(seg) * frac).rounded(.up)))
            let a0 = startDegrees * Double.pi / 180.0
            let sweep = frac * twoPi
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(2 * (steps + 1))
            for k in 0...steps {
                let a = a0 + sweep * Double(k) / Double(steps)
                pts.append(GrokDecorPoint(x: center.x + cos(a) * rOut, y: center.y + sin(a) * rOut))
            }
            for k in stride(from: steps, through: 0, by: -1) {
                let a = a0 + sweep * Double(k) / Double(steps)
                pts.append(GrokDecorPoint(x: center.x + cos(a) * rIn, y: center.y + sin(a) * rIn))
            }
            return pts
        }

        /// Dense uniform Catmull-Rom sampling of a centerline (the official
        /// pencil trail path builder). For 0/1/2 points the input is returned
        /// unchanged; for n >= 3 each segment contributes `samplesPerSegment`
        /// samples (first segment includes both endpoints, later segments
        /// start at k = 1 to avoid duplicates).
        public static func catmullRomSamples(
            points: [GrokDecorPoint],
            samplesPerSegment: Int = 4
        ) -> [GrokDecorPoint] {
            let n = points.count
            if n <= 2 { return points }
            let per = max(1, samplesPerSegment)
            var out: [GrokDecorPoint] = []
            out.reserveCapacity((n - 1) * per + 1)
            for r in 0..<(n - 1) {
                let p0 = points[max(r - 1, 0)]
                let p1 = points[r]
                let p2 = points[r + 1]
                let p3 = points[min(r + 2, n - 1)]
                let c1x = p1.x + (p2.x - p0.x) / 6.0
                let c1y = p1.y + (p2.y - p0.y) / 6.0
                let c2x = p2.x - (p3.x - p1.x) / 6.0
                let c2y = p2.y - (p3.y - p1.y) / 6.0
                let startK = r == 0 ? 0 : 1
                if startK <= per {
                    for k in startK...per {
                        let t = Double(k) / Double(per)
                        let d = 1.0 - t
                        let f0 = d * d * d
                        let f1 = 3.0 * d * d * t
                        let f2 = 3.0 * d * t * t
                        let f3 = t * t * t
                        out.append(GrokDecorPoint(
                            x: f0 * p1.x + f1 * c1x + f2 * c2x + f3 * p2.x,
                            y: f0 * p1.y + f1 * c1y + f2 * c2y + f3 * p2.y
                        ))
                    }
                }
            }
            return out
        }

        /// Closed round-cap, round-join ribbon outline for a stroked
        /// centerline. This is the fill equivalent of the official
        /// `stroke-linecap=round; stroke-linejoin=round` trail stroke.
        /// Returns `[]` for non-positive width or empty input; a single
        /// (distinct) point returns a circle of radius width/2.
        public static func strokeRibbon(
            points: [GrokDecorPoint],
            width: Double,
            capSegments: Int = 10
        ) -> [GrokDecorPoint] {
            guard width > 0.0 else { return [] }
            // Drop consecutive near-duplicates (threshold 1e-9 in canvas units).
            var clean: [GrokDecorPoint] = []
            clean.reserveCapacity(points.count)
            for p in points {
                if let last = clean.last {
                    let dx = p.x - last.x
                    let dy = p.y - last.y
                    if (dx * dx + dy * dy).squareRoot() > 1e-9 {
                        clean.append(p)
                    }
                } else {
                    clean.append(p)
                }
            }
            if clean.isEmpty { return [] }
            if clean.count == 1 {
                return circle(center: clean[0], radius: width / 2.0, segments: 24)
            }
            let n = clean.count
            let half = width / 2.0
            // Per-vertex unit normals (left-hand normal = (-ty, tx)).
            var normals = [GrokDecorPoint](repeating: GrokDecorPoint(x: 0.0, y: 0.0), count: n)
            for i in 0..<n {
                var tx: Double = 0.0
                var ty: Double = 0.0
                if i == 0 {
                    tx = clean[1].x - clean[0].x
                    ty = clean[1].y - clean[0].y
                } else if i == n - 1 {
                    tx = clean[n - 1].x - clean[n - 2].x
                    ty = clean[n - 1].y - clean[n - 2].y
                } else {
                    tx = clean[i + 1].x - clean[i - 1].x
                    ty = clean[i + 1].y - clean[i - 1].y
                }
                let len = (tx * tx + ty * ty).squareRoot()
                if len > 0.0 {
                    tx /= len
                    ty /= len
                }
                normals[i] = GrokDecorPoint(x: -ty, y: tx)
            }
            var left: [GrokDecorPoint] = []
            var right: [GrokDecorPoint] = []
            left.reserveCapacity(n)
            right.reserveCapacity(n)
            for i in 0..<n {
                var nx = normals[i].x
                var ny = normals[i].y
                var scale = 1.0
                if i > 0 && i < n - 1 {
                    let ax = normals[i - 1].x + normals[i].x
                    let ay = normals[i - 1].y + normals[i].y
                    let al = (ax * ax + ay * ay).squareRoot()
                    if al > 1e-9 {
                        nx = ax / al
                        ny = ay / al
                        let d = nx * normals[i].x + ny * normals[i].y
                        scale = 1.0 / max(d, 0.4)
                    }
                }
                left.append(GrokDecorPoint(
                    x: clean[i].x + nx * half * scale,
                    y: clean[i].y + ny * half * scale
                ))
                right.append(GrokDecorPoint(
                    x: clean[i].x - nx * half * scale,
                    y: clean[i].y - ny * half * scale
                ))
            }
            var pts: [GrokDecorPoint] = []
            pts.reserveCapacity(2 * n + 2 * max(0, capSegments - 1) + 4)
            pts.append(contentsOf: left)
            // End cap (around clean[n-1], from +normal to -normal via forward).
            let endAngle = atan2(normals[n - 1].y, normals[n - 1].x)
            if capSegments > 1 {
                for k in 1..<capSegments {
                    let a = endAngle - Double.pi * Double(k) / Double(capSegments)
                    pts.append(GrokDecorPoint(
                        x: clean[n - 1].x + cos(a) * half,
                        y: clean[n - 1].y + sin(a) * half
                    ))
                }
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                pts.append(right[i])
            }
            // Start cap (around clean[0], from -normal to +normal via backward).
            let startAngle = atan2(normals[0].y, normals[0].x) + Double.pi
            if capSegments > 1 {
                for k in 1..<capSegments {
                    let a = startAngle - Double.pi * Double(k) / Double(capSegments)
                    pts.append(GrokDecorPoint(
                        x: clean[0].x + cos(a) * half,
                        y: clean[0].y + sin(a) * half
                    ))
                }
            }
            return pts
        }
    }

    // MARK: Public composer

    /// Compose one frame of morph decor + core silhouette.
    ///
    /// The returned polygons are in `input.canvasSize` square canvas coords
    /// (default 512 x 512) with the official transform pipeline baked in:
    /// mark mapping (`markScale`, `designCenter`), head transform (TE), and
    /// overall morph zoom about `zoomPivot`. See the file header for drawing
    /// order, color roles, and how to blend the core with a custom body.
    public static func compose(_ input: GrokMorphInput) -> GrokMorphComposition {
        let x = Constants.canvasCenter
        let o = clamp(input.amount, 0.0, 1.0)
        let s = clamp(input.swap, 0.0, 1.0)
        let outgoing: GrokMorphKind? = s < 0.999 ? input.outgoing : nil

        let currentClock = MorphClock(stateTime: input.stateTime, shotTime: input.shotTime)
        let outgoingClock = MorphClock(stateTime: input.outgoingStateTime, shotTime: input.outgoingShotTime)

        // Official weight function: current kind gets o*s, outgoing gets
        // o*(1-s). Both null-safe; a kind equal to the current kind resolves
        // as current first (its clock is the current clock).
        let weight: (GrokMorphKind) -> Double = { j in
            if let k = input.kind, j == k { return o * s }
            if let out = outgoing, j == out { return o * (1.0 - s) }
            return 0.0
        }
        let clockFor: (GrokMorphKind) -> MorphClock = { j in
            if let k = input.kind, j == k { return currentClock }
            return outgoingClock
        }

        // Core round blend and base radius.
        let u = clamp(o / Constants.weightsFull, 0.0, 1.0)
        let round = easeInOutCubic(u)

        let baseRadius: Double
        if let kind = input.kind {
            let currentBase = Constants.baseRadius[kind] ?? 19.0
            var outgoingBase = currentBase
            if let out = outgoing, let rb = Constants.baseRadius[out] {
                outgoingBase = rb
            }
            baseRadius = currentBase * s + outgoingBase * (1.0 - s)
        } else {
            baseRadius = 19.0
        }

        // Dots lane and core scale/offset modulation from all active kinds.
        let dotsWeight = weight(.dots)
        let hasDots = input.kind == .dots || outgoing == .dots
        let dotsLane: LiftState
        if hasDots {
            dotsLane = liftState(
                clock: clockFor(.dots),
                lane: 1,
                weight: o,
                reducedMotion: input.reducedMotion
            )
        } else {
            dotsLane = LiftState(lift: 0.0, pop: 1.0, tone: 1.0)
        }
        var m: Double = hasDots
            ? 1.0 + (dotsLane.pop - 1.0) * (dotsWeight / max(o, 0.001))
            : 1.0

        // Receive pulse (1700 ms period): slight squash as the packet arrives.
        let receiveWeight = weight(.receive)
        if receiveWeight > 0.004 {
            let rClock = clockFor(.receive)
            let j = wrap01(rClock.stateTime * 1000.0 / Constants.receivePeriodMs)
            let pulse = clamp((j - 0.58) / 0.34, 0.0, 1.0)
            m *= 1.0 + 0.11 * sin(pulse * Double.pi) * receiveWeight
        }

        // Send kick (1500 ms period): brief squash then rebound.
        let sendWeight = weight(.send)
        if sendWeight > 0.004 {
            let sClock = clockFor(.send)
            let j = wrap01(sClock.stateTime * 1000.0 / Constants.sendPeriodMs)
            var squash: Double = 0.0
            if j < 0.18 {
                squash = -0.06 * sin(j / 0.18 * Double.pi)
            }
            var rebound: Double = 0.0
            if j >= 0.18 && j < 0.42 {
                rebound = 0.05 * sin((j - 0.18) / 0.24 * Double.pi)
            }
            m *= 1.0 + (squash + rebound) * sendWeight
        }

        // Bang impact pulse on core.
        let bangWeight = weight(.bang)
        if bangWeight > 0.004 {
            let bClock = clockFor(.bang)
            let decay = exp(-jsMod(bClock.stateTime, 2.2) * 5.5)
            m *= 1.0 + 0.04 * decay * bangWeight
        }

        // Core translation / rotation accumulators in design units.
        var dxAcc = 0.0
        var dyAcc = 0.0
        var rotAcc = 0.0
        let pencilWeight = weight(.pencil)
        if pencilWeight > 0.004 {
            let pClock = clockFor(.pencil)
            let pose = pencilControl(pClock.stateTime * 1000.0)
            dxAcc += pose.x * pencilWeight
            dyAcc += (pose.y + pose.wig * 0.5) * pencilWeight
            rotAcc += pose.rot * pencilWeight
        }
        if bangWeight > 0.004 {
            dyAcc += 58.0 * bangWeight
        }
        let ballWeight = weight(.ball)
        if ballWeight > 0.004 {
            let ballClock = clockFor(.ball)
            dyAcc += ballHeight(ballClock.stateTime) * ballWeight
        }

        let scaleNoise = baseRadius / x * m
        let baseScale = 1.0 - o + scaleNoise * o
        let standbyWeight = weight(.standby)
        var standbyDim: Double = 0.0
        if standbyWeight > 0.0 {
            let standbyClock = clockFor(.standby)
            standbyDim = (0.28 + 0.2 * sin(standbyClock.stateTime * 1000.0 * 0.0016)) * standbyWeight
        }
        let coreDx = dxAcc * o
        let coreDy = -dotsLane.lift * dotsWeight + dyAcc * o
        let coreRotation = rotAcc * o
        let coreOpacity = (1.0 - (1.0 - dotsLane.tone) * dotsWeight) * (1.0 - standbyDim)

        // Overall morph zoom (kindZoom + small-size damping).
        let damping = 1.0 - smoothstep(clamp((input.displaySize - 44.0) / 90.0, 0.0, 1.0))
        var currentKindZoom = 1.0
        if let kind = input.kind, let z = Constants.kindZoom[kind] {
            currentKindZoom = z
        }
        var outgoingKindZoom = currentKindZoom
        if let out = outgoing, let z = Constants.kindZoom[out] {
            outgoingKindZoom = z
        }
        let overallZoom = 1.0 + (currentKindZoom * s + outgoingKindZoom * (1.0 - s) - 1.0) * o * damping

        // Output coordinate mapping context.
        let canvasSize = input.canvasSize
        let c0 = canvasSize / 2.0
        let markScale = Constants.zoomDefault * c0 / x
        let pivot = GrokDecorPoint(
            x: c0 + (Constants.markOffset - x) * markScale,
            y: c0 + (Constants.markOffset - x) * markScale
        )

        // Decor parts: outgoing generator first, then current generator, in
        // generator order; drop non-positive opacity parts.
        var parts: [GrokDecorPart] = []
        let sequence: [GrokMorphKind?] = [outgoing, input.kind]
        for optKind in sequence {
            guard let j = optKind else { continue }
            let wj = weight(j)
            if wj > 0.004 {
                let ctx = RenderContext(
                    canvasSize: canvasSize,
                    center: c0,
                    designCenter: x,
                    markScale: markScale,
                    pivot: pivot,
                    zoom: overallZoom,
                    sourceKind: j
                )
                parts.append(contentsOf: generate(
                    kind: j,
                    weight: wj,
                    clock: clockFor(j),
                    baseRadius: baseRadius,
                    reducedMotion: input.reducedMotion,
                    ctx: ctx
                ))
            }
        }
        parts = parts.filter { $0.opacity > 0.0 }

        // Core pose and official bodyPts outline blend.
        let R = abs(input.poseZoom) * canvasSize / 2.0
        let poseCenter = GrokDecorPoint(
            x: c0 + input.poseZoom * c0 * input.poseOffsetX,
            y: c0 - input.poseZoom * c0 * (
                input.squashAnchor * (1.0 - input.squashY) + input.poseOffsetY
            )
        )
        let shapePts = morphEllipsePoints(
            center: poseCenter,
            rx: abs(input.squashX) * R,
            ry: abs(input.squashY) * R,
            count: 192
        )
        var rawAngles = angles192
        rawAngles.reserveCapacity(angles192.count + shapePts.count)
        for p in shapePts {
            rawAngles.append(polarAngle(center: poseCenter, point: p))
        }
        let angles = uniqueSortedAngles(rawAngles)
        let baseOutline = resampleByAngles(polygons: [shapePts], center: poseCenter, angles: angles)
        let ringScale = R / x
        var ringTarget: [GrokDecorPoint] = []
        ringTarget.reserveCapacity(ring96.count)
        for p in ring96 {
            ringTarget.append(GrokDecorPoint(
                x: poseCenter.x + (p.x - x) * ringScale,
                y: poseCenter.y + (p.y - x) * ringScale
            ))
        }
        let ringResampled = resamplePolar(points: ringTarget, center: poseCenter, angles: angles)
        let bodyOutline = blend(baseOutline, ringResampled, round)

        // Official TE head transform, then overall zoom.
        let sA = 1.0 - o
        let iA = o > 0.0 ? (baseScale - sA) / o : 0.0
        let zoomRatio = input.poseZoom == 0.0 ? 1.0 : Constants.zoomDefault / input.poseZoom
        let headScale = sA + iA * zoomRatio * o
        let headTx = coreDx * markScale
        let headTy = coreDy * markScale
        let rotRad = coreRotation * deg
        let cosRot = cos(rotRad)
        let sinRot = sin(rotRad)
        let transformCore: (GrokDecorPoint) -> GrokDecorPoint = { p in
            let qx = (p.x - poseCenter.x) * headScale
            let qy = (p.y - poseCenter.y) * headScale
            let rx = qx * cosRot - qy * sinRot
            let ry = qx * sinRot + qy * cosRot
            let p1x = rx + poseCenter.x + headTx
            let p1y = ry + poseCenter.y + headTy
            let fx = pivot.x + (p1x - pivot.x) * overallZoom
            let fy = pivot.y + (p1y - pivot.y) * overallZoom
            return GrokDecorPoint(x: fx, y: fy)
        }
        let corePolygon = bodyOutline.map(transformCore)
        let ringPolygon = ringTarget.map(transformCore)

        let core = GrokDecorCore(
            ringDesign: ring96,
            baseScale: baseScale,
            dx: coreDx,
            dy: coreDy,
            rotationDegrees: coreRotation,
            opacity: coreOpacity,
            round: round,
            center: poseCenter,
            headScale: headScale,
            headTranslate: GrokDecorPoint(x: headTx, y: headTy),
            bodyOutline: bodyOutline,
            polygon: corePolygon,
            ringPolygon: ringPolygon
        )

        return GrokMorphComposition(
            kind: input.kind,
            outgoing: outgoing,
            amount: o,
            swap: s,
            isFaceVisible: o < 0.5,
            overallZoom: overallZoom,
            zoomPivot: pivot,
            canvasSize: canvasSize,
            markScale: markScale,
            designCenter: x,
            center: poseCenter,
            parts: parts,
            core: core,
            eyesPaint: .spot,
            cutout: input.cutout
        )
    }

    // MARK: Generated data (recipes JSON)

    // Populated by `node D:/PiDev/.tmp/grok-decor/gen-constants.mjs --inject`.
    enum Constants {
        // [GROK-DECOR-CONSTANTS-BEGIN]
    // Generated from grok-recipes.json by D:/PiDev/.tmp/grok-decor/gen-constants.mjs.
    // Do not edit by hand; re-run the script with --inject to refresh.

    /// recipes.constants.runtime.zoomDefault (G.$n).
    static let zoomDefault: Double = 0.6

    /// recipes.constants.morph.canvasCenter (G.x) — design-space centre of the mark field.
    static let canvasCenter: Double = 114.2705

    /// recipes.constants.morph.markOffset (G.IT) — pivot of the small-size zoom transform.
    static let markOffset: Double = 114.5

    /// recipes.constants.morph.weightsFull (G._T) — amount at which the round-core blend is complete.
    static let weightsFull: Double = 0.62

    // Geometry / timing constants used by the thirteen generators and the composer.
    static let discR: Double = 22.0
    static let dotsGap: Double = 62.0
    static let dotsStagger: Double = 0.12 // present in recipes; readable player uses literal 0.12
    static let liftAmp: Double = 9.0
    static let liftPeriodMs: Double = 1400.0
    static let liftBoost: Double = 1.02
    static let sendPeriodMs: Double = 1500.0
    static let receivePeriodMs: Double = 1700.0
    static let pencilPeriodMs: Double = 2500.0
    static let pencilDrawFrac: Double = 0.68
    static let pencilTrailMs: Double = 1700.0000000000002
    static let trailMinStep: Double = 2.4
    static let trailSampleMsPerFrame: Double = 120.0
    static let progressShotMs: Double = 2500.0
    static let gatherShotMs: Double = 2000.0
    static let waveOffsets: [Double] = [-2.0, -1.0, 1.0, 2.0]
    static let orbitRadPerMs: Double = 0.0017 // present in recipes; readable player uses literal 0.0017
    static let standbyRadPerMs: Double = 0.0016 // present in recipes; readable player uses literal 0.0016
    static let zoomFloor: Double = 0.84
    static let zoomFloorAmt: Double = 0.22

    /// recipes.constants.morph.kindZoom (G.gd): small-size zoom factor per kind.
    static let kindZoom: [GrokMorphKind: Double] = [
        .dots: 1.5,
        .orbit: 1.14,
        .radar: 1.14,
        .progress: 1.32,
        .gather: 1.15,
        .wave: 1.42,
        .send: 1.12,
        .receive: 1.12,
        .dock: 1.3,
        .ball: 1.22,
        .pencil: 1.18,
        .bang: 1.28,
        .standby: 1.75,
    ]

    /// recipes.constants.morph.baseRadius (G.Si): rest core radius in design units.
    static let baseRadius: [GrokMorphKind: Double] = [
        .dots: 22.0,
        .orbit: 19.0,
        .radar: 19.0,
        .progress: 19.0,
        .gather: 19.0,
        .wave: 16.0,
        .send: 20.0,
        .receive: 20.0,
        .dock: 20.0,
        .ball: 18.0,
        .pencil: 17.0,
        .bang: 13.0,
        .standby: 13.0,
    ]

    /// recipes.constants.morph.stateMap: bot state name -> morph kind.
    static let stateMorphMap: [String: GrokMorphKind] = [
        "thinking": .dots,
        "orbit": .orbit,
        "radar": .radar,
        "progress": .progress,
        "spawning": .gather,
        "dictating": .wave,
        "sending": .send,
        "receiving": .receive,
        "uploading": .dock,
        "bouncing": .ball,
        "writing": .pencil,
        "alerting": .bang,
        "powering-down": .standby,
    ]
    // [GROK-DECOR-CONSTANTS-END]
    }

    // MARK: Static immutable lookup tables

    static let tau: Double = Double.pi * 2.0
    static let deg: Double = Double.pi / 180.0

    struct MorphClock: Sendable {
        let stateTime: Double
        let shotTime: Double
    }

    struct LiftState: Sendable {
        let lift: Double
        let pop: Double
        let tone: Double
    }

    struct PencilPose: Sendable {
        let x: Double
        let y: Double
        let wig: Double
        let rot: Double
    }

    struct TrailEntry: Sendable {
        let at: Double
        let point: GrokDecorPoint
    }

    struct EdgePair: Sendable {
        let ax: Double
        let ay: Double
        let bx: Double
        let by: Double
    }

    struct PolarSample: Sendable {
        let angle: Double
        let reach: Double
    }

    struct RenderContext: Sendable {
        let canvasSize: Double
        let center: Double
        let designCenter: Double
        let markScale: Double
        let pivot: GrokDecorPoint
        let zoom: Double
        let sourceKind: GrokMorphKind

        func mapDesign(_ px: Double, _ py: Double) -> GrokDecorPoint {
            let cx = center + (px - designCenter) * markScale
            let cy = center + (py - designCenter) * markScale
            let fx = pivot.x + (cx - pivot.x) * zoom
            let fy = pivot.y + (cy - pivot.y) * zoom
            return GrokDecorPoint(x: fx, y: fy)
        }

        func scaleLength(_ value: Double) -> Double {
            return value * markScale * zoom
        }

        func disc(
            _ key: String,
            cx: Double,
            cy: Double,
            radius: Double,
            opacity: Double
        ) -> GrokDecorPart {
            let c = mapDesign(cx, cy)
            let r = scaleLength(radius)
            let poly = GrokDecorKit.Polygons.circle(center: c, radius: r, segments: 48)
            return GrokDecorPart(
                key: key,
                type: .disc,
                geometry: .disc(center: c, radius: r),
                polygon: poly,
                opacity: opacity,
                paint: .body,
                layer: .behindCore,
                sourceKind: sourceKind
            )
        }

        func ring(
            _ key: String,
            cx: Double,
            cy: Double,
            radius: Double,
            width: Double,
            opacity: Double,
            arcFraction: Double? = nil,
            startDegrees: Double = 0.0
        ) -> GrokDecorPart {
            let c = mapDesign(cx, cy)
            let rr = scaleLength(radius)
            let ww = scaleLength(width)
            let start = arcFraction == nil ? 0.0 : startDegrees
            let poly = GrokDecorKit.Polygons.ringBand(
                center: c,
                radius: rr,
                width: ww,
                arcFraction: arcFraction,
                startDegrees: start,
                segments: 96
            )
            return GrokDecorPart(
                key: key,
                type: .ring,
                geometry: .ring(
                    center: c,
                    radius: rr,
                    width: ww,
                    arcFraction: arcFraction,
                    startDegrees: start
                ),
                polygon: poly,
                opacity: opacity,
                paint: .body,
                layer: .behindCore,
                sourceKind: sourceKind
            )
        }

        func shape(
            _ key: String,
            designPolygon: [GrokDecorPoint],
            opacity: Double
        ) -> GrokDecorPart {
            var poly: [GrokDecorPoint] = []
            poly.reserveCapacity(designPolygon.count)
            for p in designPolygon {
                poly.append(mapDesign(p.x, p.y))
            }
            return GrokDecorPart(
                key: key,
                type: .shape,
                geometry: .shape(polygon: poly),
                polygon: poly,
                opacity: opacity,
                paint: .body,
                layer: .behindCore,
                sourceKind: sourceKind
            )
        }

        func stroke(
            _ key: String,
            designCenterline: [GrokDecorPoint],
            width: Double,
            opacity: Double
        ) -> GrokDecorPart {
            let dense = GrokDecorKit.Polygons.catmullRomSamples(
                points: designCenterline,
                samplesPerSegment: 4
            )
            var canvasPts: [GrokDecorPoint] = []
            canvasPts.reserveCapacity(dense.count)
            for p in dense {
                canvasPts.append(mapDesign(p.x, p.y))
            }
            let w = scaleLength(width)
            let poly = GrokDecorKit.Polygons.strokeRibbon(points: canvasPts, width: w, capSegments: 10)
            return GrokDecorPart(
                key: key,
                type: .stroke,
                geometry: .stroke(points: canvasPts, width: w),
                polygon: poly,
                opacity: opacity,
                paint: .body,
                layer: .behindCore,
                sourceKind: sourceKind
            )
        }
    }

    // MARK: PRNG and small math helpers

    struct PRNG {
        var state: Int32

        init(seed: Int) {
            state = Int32(truncatingIfNeeded: seed)
        }

        /// Exact JS `tc(e)()`: xorshift-like generator used for receive angles.
        mutating func next() -> Double {
            state = state &+ 1831565813
            let u0 = UInt32(bitPattern: state)
            let shifted = Int32(bitPattern: u0 ^ (u0 >> 15))
            var n = shifted &* (state | 1)
            let un = UInt32(bitPattern: n)
            let x = Int32(bitPattern: un ^ (un >> 7))
            let add = n &+ (x &* (n | 61))
            n = n ^ add
            let un2 = UInt32(bitPattern: n)
            let res = un2 ^ (un2 >> 14)
            return Double(res) / 4294967296.0
        }
    }

    static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        if value < lo { return lo }
        if value > hi { return hi }
        return value
    }

    static func clamp01(_ value: Double) -> Double {
        return clamp(value, 0.0, 1.0)
    }

    /// JS `(e % 1 + 1) % 1`.
    static func wrap01(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 1.0)
        return (r + 1.0).truncatingRemainder(dividingBy: 1.0)
    }

    /// JS `%` for finite Doubles (sign follows dividend).
    static func jsMod(_ value: Double, _ modulus: Double) -> Double {
        return value.truncatingRemainder(dividingBy: modulus)
    }

    /// Smoothstep (Jo).
    static func smoothstep(_ value: Double) -> Double {
        let t = clamp01(value)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Ease-in-out cubic (Qo).
    static func easeInOutCubic(_ value: Double) -> Double {
        if value < 0.5 {
            return 4.0 * value * value * value
        }
        let t = -2.0 * value + 2.0
        return 1.0 - (t * t * t) / 2.0
    }

    /// Ease-out cubic (Ye).
    static func easeOutCubic(_ value: Double) -> Double {
        let t = 1.0 - value
        return 1.0 - t * t * t
    }

    /// Ease-out back (Es).
    static func easeOutBack(_ value: Double) -> Double {
        let t = value - 1.0
        return 1.0 + 2.70158 * t * t * t + 1.70158 * t * t
    }

    /// JS `Math.hypot` equivalent for small finite values.
    static func hypot2(_ a: Double, _ b: Double) -> Double {
        return (a * a + b * b).squareRoot()
    }

    static func cube(_ value: Double) -> Double {
        return value * value * value
    }

    /// Receive-angle PRNG angle for a 1700 ms cycle (JT).
    static func jt(cycle: Int) -> Double {
        var rng = PRNG(seed: cycle)
        return -Double.pi * 1.25 + rng.next() * Double.pi * 1.5
    }

    // MARK: Core timing functions

    static func liftState(
        clock: MorphClock,
        lane: Int,
        weight: Double,
        reducedMotion: Bool
    ) -> LiftState {
        let o = wrap01(clock.stateTime * 1000.0 / Constants.liftPeriodMs + 0.119)
        let s = abs(o - Double(lane) / 3.0)
        let i = min(s, 1.0 - s)
        let a = reducedMotion ? 1.0 : exp(-(i * i) / (2.0 * 0.15 * 0.15))
        let c = reducedMotion ? 0.0 : 1.0
        return LiftState(
            lift: a * Constants.liftAmp * weight * c,
            pop: 1.0 + c * (Constants.zoomFloor + Constants.zoomFloorAmt * a - 1.0),
            tone: 1.0 - c * 0.5 * (1.0 - a)
        )
    }

    /// Ball bounce height in design units (40 px drop, 0.62 s bounce).
    static func ballHeight(_ e: Double) -> Double {
        let r = 1082.2060353798126
        let o = 40.0
        let s = (2.0 * o / r).squareRoot()
        if e < s {
            return 0.5 * r * e * e
        }
        let i = wrap01((e - s) / 0.62)
        return o - 208.0 * i * (1.0 - i)
    }

    /// Pencil pencil-control curve: draws left-to-right (0..68% of the
    /// period, slight wiggle) then returns right-to-left with a lift arc.
    static func pencilControl(_ ms: Double) -> PencilPose {
        let t = wrap01(ms / Constants.pencilPeriodMs)
        if t < Constants.pencilDrawFrac {
            let r = t / Constants.pencilDrawFrac
            let o = r * r * (3.0 - 2.0 * r)
            let s = clamp(r / 0.08, 0.0, 1.0) * clamp((1.0 - r) / 0.08, 0.0, 1.0)
            return PencilPose(
                x: -54.0 + 118.0 * o,
                y: 26.0,
                wig: sin(r * 24.0) * 3.2 * s,
                rot: 17.0 + sin(ms * 0.0006)
            )
        }
        let n = easeInOutCubic((t - Constants.pencilDrawFrac) / (1.0 - Constants.pencilDrawFrac))
        return PencilPose(
            x: 64.0 - 118.0 * n,
            y: 26.0 - 20.0 * sin(n * Double.pi),
            wig: 0.0,
            rot: 17.0 - 2.0 * sin(n * Double.pi) + sin(ms * 0.0006)
        )
    }

    /// Trail control point at `ms` (Nh): pencil contact point + vertical ink offset 19.
    static func pencilControlPoint(_ ms: Double) -> GrokDecorPoint {
        let p = pencilControl(ms)
        return GrokDecorPoint(x: Constants.canvasCenter + p.x, y: Constants.canvasCenter + p.y + p.wig + 19.0)
    }

    static func buildRing96() -> [GrokDecorPoint] {
        let x = Constants.canvasCenter
        var pts: [GrokDecorPoint] = []
        pts.reserveCapacity(96)
        for i in 0..<96 {
            let a = Double(i) / 96.0 * (Double.pi * 2.0)
            pts.append(GrokDecorPoint(x: x + cos(a) * x, y: x + sin(a) * x))
        }
        return pts
    }

    static func buildTrailTable() -> [TrailEntry] {
        var out: [TrailEntry] = []
        var t = 0.0
        while t < Constants.pencilTrailMs {
            let n = pencilControlPoint(t)
            if let last = out.last {
                let dx = n.x - last.point.x
                let dy = n.y - last.point.y
                if hypot2(dx, dy) > Constants.trailMinStep {
                    out.append(TrailEntry(at: t, point: n))
                }
            } else {
                out.append(TrailEntry(at: t, point: n))
            }
            t += 1.0
        }
        return out
    }

    /// Cached official trail control points (built once, immutable) and
    /// other fixed tables used by the generators/composer.
    static let trailTable: [TrailEntry] = GrokDecorKit.buildTrailTable()
    static let ring96: [GrokDecorPoint] = GrokDecorKit.buildRing96()
    static let angles192: [Double] = (0..<192).map { Double($0) / 192.0 * (Double.pi * 2.0) }

    /// Trail points in design coordinates for the pencil at elapsed ms (nE).
    static func pencilTrailPath(_ ms: Double) -> [GrokDecorPoint] {
        let t = wrap01(ms / Constants.pencilPeriodMs) * Constants.pencilPeriodMs
        let n = min(t, Constants.pencilTrailMs)
        var r: [TrailEntry] = []
        for entry in trailTable where entry.at <= n {
            r.append(entry)
        }
        let o = r.last?.at ?? n
        var pts: [GrokDecorPoint] = r.map { $0.point }
        if n > o {
            pts.append(pencilControlPoint(n))
        }
        if pts.count > 64 {
            pts = Array(pts.suffix(64))
        }
        if t < Constants.pencilTrailMs {
            return pts
        }
        let startD = ((t - Constants.pencilTrailMs) / 1000.0 * Constants.trailSampleMsPerFrame).rounded(.down)
        if startD <= 0.0 { return pts }
        if startD >= Double(pts.count) { return [] }
        let start = Int(startD)
        return Array(pts[start...])
    }

    // MARK: Generators (13 official kinds)

    static func generate(
        kind: GrokMorphKind,
        weight: Double,
        clock: MorphClock,
        baseRadius: Double,
        reducedMotion: Bool,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        switch kind {
        case .dots:
            return makeDotsParts(weight: weight, clock: clock, reducedMotion: reducedMotion, ctx: ctx)
        case .orbit:
            return makeOrbitParts(weight: weight, clock: clock, ctx: ctx)
        case .radar:
            return makeRadarParts(weight: weight, clock: clock, baseRadius: baseRadius, ctx: ctx)
        case .progress:
            return makeProgressParts(weight: weight, clock: clock, ctx: ctx)
        case .gather:
            return makeGatherParts(weight: weight, clock: clock, ctx: ctx)
        case .wave:
            return makeWaveParts(weight: weight, clock: clock, ctx: ctx)
        case .send:
            return makeSendParts(weight: weight, clock: clock, ctx: ctx)
        case .receive:
            return makeReceiveParts(weight: weight, clock: clock, ctx: ctx)
        case .dock:
            return makeDockParts(weight: weight, clock: clock, ctx: ctx)
        case .ball:
            return []
        case .pencil:
            return makePencilParts(weight: weight, clock: clock, ctx: ctx)
        case .bang:
            return makeBangParts(weight: weight, clock: clock, ctx: ctx)
        case .standby:
            return makeStandbyParts(weight: weight, clock: clock, ctx: ctx)
        }
    }

    /// dots: two staggered dots that alternate vertical lift and pop.
    static func makeDotsParts(
        weight: Double,
        clock: MorphClock,
        reducedMotion: Bool,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let xs = [x - Constants.dotsGap, x + Constants.dotsGap]
        var out: [GrokDecorPart] = []
        for s in 0..<2 {
            let stagger = Double(s) * Constants.dotsStagger
            let i = clamp01((weight - stagger) / (1.0 - stagger))
            if i <= 0.004 { continue }
            let a = easeOutCubic(i)
            let c = easeOutBack(i)
            let lane = liftState(
                clock: clock,
                lane: s == 0 ? 0 : 2,
                weight: weight,
                reducedMotion: reducedMotion
            )
            let cx = x + (xs[s] - x) * c
            let cy = x - lane.lift
            let radius = Constants.discR * a * lane.pop * Constants.liftBoost
            out.append(ctx.disc(
                "dots.\(s)",
                cx: cx,
                cy: cy,
                radius: radius,
                opacity: a * lane.tone
            ))
        }
        return out
    }

    /// orbit: five dots on a tilted ellipse, front dots larger/brighter.
    static func makeOrbitParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        let r = 52.0 * easeOutBack(weight)
        let phase = clock.stateTime * 1000.0 * 0.0017
        let twoPi = Double.pi * 2.0
        var out: [GrokDecorPart] = []
        for a in 0..<5 {
            let c = phase + Double(a) * twoPi / 5.0
            let u = cos(c)
            let l = 0.5 + 0.5 * clamp(u, 0.0, 1.0)
            let radius = max(12.0 * l * n, 0.3)
            let opacity = clamp((u + 0.4) / 0.6, 0.18, 1.0) * n
            out.append(ctx.disc(
                "orbit.\(a)",
                cx: x + r * sin(c),
                cy: x - r * 0.42 * cos(c),
                radius: radius,
                opacity: opacity
            ))
        }
        return out
    }

    /// radar: three expanding rings, fading and thinning as they travel out.
    static func makeRadarParts(
        weight: Double,
        clock: MorphClock,
        baseRadius: Double,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let r = easeOutCubic(weight)
        let period = 1300.0
        let maxRadius = 104.0
        var out: [GrokDecorPart] = []
        for a in 0..<3 {
            let c = wrap01(clock.stateTime * 1000.0 / period + Double(a) / 3.0)
            out.append(ctx.ring(
                "radar.\(a)",
                cx: x,
                cy: x,
                radius: baseRadius + (maxRadius - baseRadius) * c,
                width: 3.4 * (1.0 - c * 0.55),
                opacity: r * (1.0 - c) * 0.9
            ))
        }
        return out
    }

    /// progress: track ring + clockwise arc driven by shotTime (2500 ms).
    static func makeProgressParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        let r = 62.0 * easeOutBack(weight)
        let shot = clamp01(clock.shotTime * 1000.0 / Constants.progressShotMs)
        let s = clamp01(shot / 0.85)
        var out: [GrokDecorPart] = [
            ctx.ring(
                "progress.track",
                cx: x,
                cy: x,
                radius: r,
                width: 5.0,
                opacity: n * 0.16
            )
        ]
        if s > 0.0 {
            out.append(ctx.ring(
                "progress.arc",
                cx: x,
                cy: x,
                radius: r,
                width: 5.0,
                opacity: n,
                arcFraction: s,
                startDegrees: -90.0
            ))
        }
        return out
    }

    /// gather: five particles spiral inward to the center on shotTime (2000 ms).
    static func makeGatherParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        var out: [GrokDecorPart] = []
        for o in 0..<5 {
            let s = clamp01(
                (clock.shotTime * 1000.0 / Constants.gatherShotMs - Double(o) * 0.09) / 0.62
            )
            if s >= 1.0 { continue }
            let i = 1.0 - cube(1.0 - s)
            let a = Double(o) * 2.4 + s * 2.2
            let c = 96.0 * (1.0 - i)
            out.append(ctx.disc(
                "gather.\(o)",
                cx: x + c * cos(a),
                cy: x + c * sin(a) * 0.8,
                radius: 9.0 * (0.5 + 0.5 * i) * n,
                opacity: n * clamp01(s * 5.0) * (1.0 - i * 0.25)
            ))
        }
        return out
    }

    /// Wave emitter value (QT): per-dot oscillation phase/amplitude.
    static func waveValue(_ e: Double, _ t: Double) -> Double {
        let z = 0.42
            + 0.29 * sin(e * 0.0021) * sin(e * 0.0034)
            + 0.29 * sin(e * 0.0013 + 1.7)
        return z * (0.55 + 0.45 * sin(e * 0.012 - abs(t) * 1.05))
    }

    /// wave: four dots spaced [-2,-1,1,2] * 44, bouncing vertically in a wave.
    static func makeWaveParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = clock.stateTime * 1000.0
        let spacing = 44.0
        var out: [GrokDecorPart] = []
        for s in Constants.waveOffsets {
            let absS = abs(s)
            let i = clamp01((weight - absS * 0.1) / (1.0 - absS * 0.1))
            if i <= 0.004 { continue }
            let a = easeOutBack(i)
            let c = waveValue(n, s)
            let u = (7.0 + 9.0 * clamp(c, 0.08, 1.0)) * easeOutCubic(i)
            let l = 6.0 * clamp(c, 0.0, 1.0) * i
            out.append(ctx.disc(
                "wave.\(Int(s))",
                cx: x + s * spacing * a,
                cy: x - l,
                radius: u,
                opacity: i
            ))
        }
        return out
    }

    /// send: packet and streak fly up-right; launch ring pulse; core kicks.
    static func makeSendParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        let r = wrap01(clock.stateTime * 1000.0 / Constants.sendPeriodMs)
        var out: [GrokDecorPart] = []
        let o = clamp01((r - 0.18) / 0.55)
        let s = o * o * (0.4 + 0.6 * o)
        if o > 0.0 && o < 1.0 {
            let f = 108.0 * s
            out.append(ctx.disc(
                "send.packet",
                cx: x + 0.74 * f,
                cy: x - 0.62 * f,
                radius: 10.0 * (1.0 - s * 0.55) * n,
                opacity: n * (1.0 - s * s)
            ))
        }
        let u = clamp01((r - 0.26) / 0.55)
        let l = u * u * (0.4 + 0.6 * u)
        if o > 0.0 && u > 0.0 && u < 1.0 {
            let f = 108.0 * l
            out.append(ctx.disc(
                "send.streak",
                cx: x + 0.74 * f,
                cy: x - 0.62 * f,
                radius: 5.0 * (1.0 - l * 0.6) * n,
                opacity: n * 0.3 * (1.0 - l)
            ))
        }
        let d = clamp01((r - 0.18) / 0.3)
        if d > 0.0 && d < 1.0 {
            out.append(ctx.ring(
                "send.launch",
                cx: x,
                cy: x,
                radius: 20.0 + 34.0 * easeOutCubic(d),
                width: 2.8 * (1.0 - d),
                opacity: n * (1.0 - d) * 0.8
            ))
        }
        return out
    }

    /// receive: packet arcs in from a seeded random direction each 1700 ms cycle.
    static func makeReceiveParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        let r = clock.stateTime * 1000.0
        let cycle = Int((r / Constants.receivePeriodMs).rounded(.down))
        let angle = jt(cycle: cycle)
        let s = wrap01(r / Constants.receivePeriodMs)
        let i = clamp01(s / 0.6)
        let a = 1.0 - cube(1.0 - i)
        let c = cos(angle)
        let u = sin(angle)
        let l = 108.0 * (1.0 - a)
        var out: [GrokDecorPart] = []
        if i < 1.0 {
            let h = 18.0 * sin(i * Double.pi) * (1.0 - a * 0.7)
            out.append(ctx.disc(
                "receive.packet",
                cx: x + c * l - u * h,
                cy: x + u * l + c * h,
                radius: 3.5 + 6.5 * a,
                opacity: n * clamp01(i * 3.5) * (0.3 + 0.7 * a)
            ))
        }
        let f = clamp01((s - 0.58) / 0.32)
        if f > 0.0 && f < 1.0 {
            out.append(ctx.ring(
                "receive.absorb",
                cx: x,
                cy: x,
                radius: 20.0 + 26.0 * easeOutCubic(f),
                width: 2.8 * (1.0 - f),
                opacity: n * (1.0 - f) * 0.8
            ))
        }
        return out
    }

    /// dock: two packets fly from the sides into the center, then orbit.
    static func makeDockParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = easeOutCubic(weight)
        let r = clock.stateTime * 1000.0
        let o = 42.0
        let speed = 1.1
        var out: [GrokDecorPart] = []
        for a in 0..<2 {
            let c = clamp01((clock.stateTime - (0.2 + Double(a) * 1.3)) / 0.9)
            if c <= 0.0 { continue }
            let u = 1.0 - cube(1.0 - c)
            let phase = r * 0.001 * speed + Double(a) * Double.pi
            let d = x + o * sin(phase)
            let f = x + o * 0.5 * cos(phase) + sin(r * 0.003 + Double(a)) * 2.0
            let h = x - 120.0 + Double(a) * 30.0
            let p = x + 95.0
            out.append(ctx.disc(
                "dock.\(a)",
                cx: h + (d - h) * u,
                cy: p + (f - p) * u,
                radius: (7.0 + 3.0 * u) * n,
                opacity: n * clamp01(c * 4.0)
            ))
        }
        return out
    }

    /// pencil: rounded shaft (GT 30x88 capsule) follows the pencil pose;
    /// round-capped ink trail is the sampled Catmull-Rom playhead (2500 ms loop).
    static func makePencilParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let r = clock.stateTime * 1000.0
        let pose = pencilControl(r)
        let s2 = (pose.rot - 90.0) * Double.pi / 180.0
        let i = 68.0
        let a = cos(s2) * i
        let c = sin(s2) * i
        let u = x + (pose.x + a) * weight
        let l = x + (pose.y + pose.wig * 0.15 + c) * weight

        // Local GT(30, 88, x): capsule from (x, x-29) to (x, x+29), radius 15.
        let local = GrokDecorKit.Polygons.capsule(
            start: GrokDecorPoint(x: x, y: x - 29.0),
            end: GrokDecorPoint(x: x, y: x + 29.0),
            radius: 15.0,
            capSegments: 16
        )
        let scale = easeOutCubic(weight)
        let rot = pose.rot * weight * Double.pi / 180.0
        let cosR = cos(rot)
        let sinR = sin(rot)
        var shaftDesign: [GrokDecorPoint] = []
        shaftDesign.reserveCapacity(local.count)
        for p in local {
            let qx = (p.x - x) * scale
            let qy = (p.y - x) * scale
            let rx = qx * cosR - qy * sinR
            let ry = qx * sinR + qy * cosR
            shaftDesign.append(GrokDecorPoint(x: rx + u, y: ry + l))
        }
        var out: [GrokDecorPart] = [
            ctx.shape(
                "pencil.shaft",
                designPolygon: shaftDesign,
                opacity: clamp01(weight * 1.6 - 0.3)
            )
        ]
        let trail = pencilTrailPath(r)
        if trail.count >= 2 {
            out.append(ctx.stroke(
                "pencil.ink",
                designCenterline: trail,
                width: 6.0,
                opacity: clamp01(weight * 1.2)
            ))
        }
        return out
    }

    /// Local WT(30, 17, 96, x) tapered bar used by bang: top semicircle
    /// radius 15 centered at y = cy - 33, bottom semicircle radius 8.5
    /// centered at y = cy + 39.5.
    static func bangBarLocalPolygon(
        centerX: Double,
        centerY: Double,
        topWidth: Double,
        bottomWidth: Double,
        height: Double,
        capSegments: Int
    ) -> [GrokDecorPoint] {
        let r = topWidth / 2.0
        let o = bottomWidth / 2.0
        let yTop = centerY - height / 2.0 + r
        let yBot = centerY + height / 2.0 - o
        let seg = max(1, capSegments)
        var pts: [GrokDecorPoint] = []
        pts.reserveCapacity(2 * (seg + 1))
        // Top semicircle: left -> up -> right.
        for k in 0...seg {
            let a = Double.pi + Double.pi * Double(k) / Double(seg)
            pts.append(GrokDecorPoint(x: centerX + cos(a) * r, y: yTop + sin(a) * r))
        }
        // Bottom semicircle: right -> down -> left.
        for k in 0...seg {
            let a = Double.pi * Double(k) / Double(seg)
            pts.append(GrokDecorPoint(x: centerX + cos(a) * o, y: yBot + sin(a) * o))
        }
        return pts
    }

    /// bang: exclamation bar drops 70 px with an ease-out-back and quivers
    /// with a fast decaying impact pulse.
    static func makeBangParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = clock.stateTime
        let r = easeOutCubic(clamp01(weight * 1.1))
        let o = exp(-jsMod(n, 2.2) * 5.5)
        let sDeg = sin(n * 42.0) * 2.2 * o
        let y = -26.0 - (1.0 - r) * 70.0
        let scale = clamp01(weight * 1.2)
        let local = bangBarLocalPolygon(
            centerX: x,
            centerY: x,
            topWidth: 30.0,
            bottomWidth: 17.0,
            height: 96.0,
            capSegments: 20
        )
        let rot = sDeg * Double.pi / 180.0
        let cosR = cos(rot)
        let sinR = sin(rot)
        var design: [GrokDecorPoint] = []
        design.reserveCapacity(local.count)
        for p in local {
            // translate(-x,-x) scale(scale) translate(x,x)
            var qx = (p.x - x) * scale + x
            var qy = (p.y - x) * scale + x
            // rotate about (x, x - 74)
            let px = qx - x
            let py = qy - (x - 74.0)
            let rx = px * cosR - py * sinR
            let ry = px * sinR + py * cosR
            qx = rx + x
            qy = ry + (x - 74.0)
            // translate(0, y)
            qy += y
            design.append(GrokDecorPoint(x: qx, y: qy))
        }
        return [
            ctx.shape(
                "bang.bar",
                designPolygon: design,
                opacity: clamp01(weight * 1.5 - 0.2)
            )
        ]
    }

    /// standby: soft breathing halo behind the core (body opacity handled by composer).
    static func makeStandbyParts(
        weight: Double,
        clock: MorphClock,
        ctx: RenderContext
    ) -> [GrokDecorPart] {
        let x = Constants.canvasCenter
        let n = 0.5 + 0.5 * sin(clock.stateTime * 1000.0 * 0.0016)
        return [
            ctx.disc(
                "standby.halo",
                cx: x,
                cy: x,
                radius: 26.0 + 7.0 * n,
                opacity: easeOutCubic(weight) * (0.06 + 0.1 * n)
            )
        ]
    }

    // MARK: Core outline machinery (official bodyPts helpers)

    /// Official `yM`: polar-angle parametrised ellipse (ray at angle a hits
    /// the ellipse rx,ry at distance 1/hypot(cos a/rx, sin a/ry)).
    static func morphEllipsePoints(
        center: GrokDecorPoint,
        rx: Double,
        ry: Double,
        count: Int
    ) -> [GrokDecorPoint] {
        guard count > 0 else { return [] }
        var pts: [GrokDecorPoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let a = Double(i) / Double(count) * tau
            let c = cos(a)
            let u = sin(a)
            let l: Double
            if rx == 0.0 || ry == 0.0 {
                l = 0.0
            } else {
                l = 1.0 / hypot2(c / rx, u / ry)
            }
            pts.append(GrokDecorPoint(x: center.x + c * l, y: center.y + u * l))
        }
        return pts
    }

    static func polarAngle(center: GrokDecorPoint, point: GrokDecorPoint) -> Double {
        var r = atan2(point.y - center.y, point.x - center.x)
        if r < 0.0 { r += tau }
        return r
    }

    /// Official `mM`: numeric sort then keep values separated from the
    /// immediately preceding SORTED element by > 1e-7 (first always kept).
    static func uniqueSortedAngles(_ values: [Double]) -> [Double] {
        let sorted = values.sorted()
        if sorted.isEmpty { return [] }
        var out: [Double] = []
        out.reserveCapacity(sorted.count)
        out.append(sorted[0])
        if sorted.count > 1 {
            for i in 1..<sorted.count {
                if sorted[i] - sorted[i - 1] > 0.0000001 {
                    out.append(sorted[i])
                }
            }
        }
        return out
    }

    /// Official `EM`: bucket polygon edges into 720 angular bins around center.
    static func buildEdgeBuckets(
        polygons: [[GrokDecorPoint]],
        center: GrokDecorPoint,
        bucketCount: Int = 720
    ) -> [[EdgePair]] {
        var buckets = [[EdgePair]](repeating: [], count: bucketCount)
        for poly in polygons {
            let count = poly.count
            if count == 0 { continue }
            for o in 0..<count {
                let s = poly[o]
                let i = poly[(o + 1) % count]
                let a = polarAngle(center: center, point: s)
                var c = polarAngle(center: center, point: i) - a
                if c > Double.pi { c -= tau }
                if c < -Double.pi { c += tau }
                let lower = Int(((c < 0.0 ? a + c : a) / tau * Double(bucketCount)).rounded(.down)) - 1
                let upper = Int(((c < 0.0 ? a : a + c) / tau * Double(bucketCount)).rounded(.down)) + 1
                var d = lower
                while d <= upper {
                    let idx = ((d % bucketCount) + bucketCount) % bucketCount
                    buckets[idx].append(EdgePair(ax: s.x, ay: s.y, bx: i.x, by: i.y))
                    d += 1
                }
            }
        }
        return buckets
    }

    /// Official `PM`: ray/edge intersection distance (nearest hit along ray).
    static func rayBoundary(
        edges: [EdgePair],
        center: GrokDecorPoint,
        angle: Double
    ) -> Double {
        let o = cos(angle)
        let s = sin(angle)
        var best: Double? = nil
        for e in edges {
            let dx = e.bx - e.ax
            let dy = e.by - e.ay
            let h = o * dy - s * dx
            if abs(h) < 1e-12 { continue }
            let p = e.ax - center.x
            let g = e.ay - center.y
            let m = (p * dy - g * dx) / h
            let y = (p * s - g * o) / h
            if m >= 0.0 && y >= -1e-9 && y <= 1.0 + 1e-9 {
                if best == nil || m > (best ?? 0.0) {
                    best = m
                }
            }
        }
        return best ?? Double.nan
    }

    /// Official `AM`: fill NaN radii by circular interpolation between
    /// neighbouring valid samples; all-NaN returns zeros.
    static func fillMissingRadii(_ values: [Double]) -> [Double] {
        let len = values.count
        if len == 0 { return [] }
        var valid: [Int] = []
        valid.reserveCapacity(len)
        for i in 0..<len where !values[i].isNaN {
            valid.append(i)
        }
        if valid.isEmpty {
            return [Double](repeating: 0.0, count: len)
        }
        var out = [Double](repeating: 0.0, count: len)
        for idx in 0..<len {
            let v = values[idx]
            if !v.isNaN {
                out[idx] = v
                continue
            }
            var next: Int? = nil
            for c in valid where c > idx {
                next = c
                break
            }
            if next == nil {
                next = valid[0] + len
            }
            var prev: Int? = nil
            var k = valid.count - 1
            while k >= 0 {
                if valid[k] < idx {
                    prev = valid[k]
                    break
                }
                k -= 1
            }
            if prev == nil {
                prev = valid[valid.count - 1] - len
            }
            let p = prev ?? 0
            let q = next ?? 0
            let a = Double(idx - p) / Double(q - p)
            let pi = ((p + len) % len + len) % len
            let ni = ((q % len) + len) % len
            out[idx] = values[pi] * (1.0 - a) + values[ni] * a
        }
        return out
    }

    /// Official `gM`/`Th`: resample polygon(s) by casting a ray at each angle.
    static func resampleByAngles(
        polygons: [[GrokDecorPoint]],
        center: GrokDecorPoint,
        angles: [Double]
    ) -> [GrokDecorPoint] {
        if angles.isEmpty { return [] }
        let buckets = buildEdgeBuckets(polygons: polygons, center: center)
        var raw: [Double] = []
        raw.reserveCapacity(angles.count)
        for a in angles {
            let bucketIndex = Int((a / tau * 720.0).rounded(.down))
            let idx = ((bucketIndex % 720) + 720) % 720
            raw.append(rayBoundary(edges: buckets[idx], center: center, angle: a))
        }
        let dist = fillMissingRadii(raw)
        var out: [GrokDecorPoint] = []
        out.reserveCapacity(angles.count)
        for i in 0..<angles.count {
            let a = angles[i]
            out.append(GrokDecorPoint(
                x: center.x + cos(a) * dist[i],
                y: center.y + sin(a) * dist[i]
            ))
        }
        return out
    }

    /// Official `IM`: circular interpolation of reach over sorted polar samples.
    static func interpolateReach(_ pairs: [PolarSample], _ angle: Double) -> Double {
        let n = pairs.count
        if n == 0 { return 0.0 }
        var r = 0
        for i in 0..<n {
            if pairs[i].angle >= angle {
                r = i
                break
            }
        }
        let o = pairs[r]
        let s = pairs[(r - 1 + n) % n]
        let diff = (o.angle - s.angle + tau).truncatingRemainder(dividingBy: tau)
        if diff == 0.0 { return o.reach }
        let a = (angle - s.angle + tau).truncatingRemainder(dividingBy: tau) / diff
        return s.reach + (o.reach - s.reach) * a
    }

    /// Official `kM`: resample polar samples to the requested angles.
    static func resamplePolar(
        points: [GrokDecorPoint],
        center: GrokDecorPoint,
        angles: [Double]
    ) -> [GrokDecorPoint] {
        var pairs: [PolarSample] = []
        pairs.reserveCapacity(points.count)
        for p in points {
            let dx = p.x - center.x
            let dy = p.y - center.y
            pairs.append(PolarSample(
                angle: polarAngle(center: center, point: p),
                reach: hypot2(dx, dy)
            ))
        }
        pairs.sort { $0.angle < $1.angle }
        var out: [GrokDecorPoint] = []
        out.reserveCapacity(angles.count)
        for a in angles {
            let s = interpolateReach(pairs, a)
            out.append(GrokDecorPoint(x: center.x + cos(a) * s, y: center.y + sin(a) * s))
        }
        return out
    }

    /// Official `SM`: pointwise linear blend between matching outlines.
    static func blend(
        _ a: [GrokDecorPoint],
        _ b: [GrokDecorPoint],
        _ t: Double
    ) -> [GrokDecorPoint] {
        let count = min(a.count, b.count)
        var out: [GrokDecorPoint] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(GrokDecorPoint(
                x: a[i].x + (b[i].x - a[i].x) * t,
                y: a[i].y + (b[i].y - a[i].y) * t
            ))
        }
        return out
    }
}
