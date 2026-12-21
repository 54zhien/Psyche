//
//  GrokFaceKit.swift
//  Psyche — Grok Bot face/eye module (9 expressions, morphs, blinks, lids, gaze,
//  spherical projection, squash clipping, shape-dependent eye layout).
//
//  Ported from the official Grok Bot web runtime:
//    * motion/grok-player.js (createFace Bb, ST/RM/$M/OM, al gaze, makeConfig)
//    * motion/grok-recipes.json (descriptors, eye bases, eyeMetrics, constants)
//    * body/skywt-js/module-945506.pretty.js (eyeMetrics layout scaling)
//
//  Foundation only · iOS 16+ · Swift 6 Sendable-safe · no mutable globals.
//
//  ── Coordinate system ──────────────────────────────────────────────────────
//  All returned polygons are in 512×512 canvas coordinates by default
//  (+x right, +y DOWN). Descriptor geometry is in normalised "sphere eye"
//  units (+x right, +y UP, body radius = 1, eye centres at `GrokFaceData.eyeBasis`).
//
//  The body is the sphere/ellipse cutout drawn by the host:
//      o        = zoom * canvasSize / 2
//      center.x = canvasSize/2 + o * effectiveOffsetX
//      center.y = canvasSize/2 - o * (squashAnchor*(1 - squashY) + effectiveOffsetY)
//      radius   = abs(o)
//  Eyes are cutout holes: the host paints returned polygons on top of the body
//  with the background colour. When the body is squashed (|squashX| or |squashY|
//  < 1), each eye loop is clipped against the same unit-sphere body ellipse
//  (radii |squashX|, |squashY|) using the original $M ellipse-clip algorithm, so
//  returned polygons never leave the body ellipse.
//
//  ── Rotation and gaze ───────────────────────────────────────────────────────
//  Pose rotation is in DEGREES: pitch around +X, yaw around +Y, roll around +Z.
//  Euler order is the official Qz·Qy·Qx quaternion (`lb`), then eyes are mapped
//  with the original spherical Rodrigues projection (`ST`), front-hemisphere
//  clipping (`RM`), and horizon arcs.
//
//  Gaze (x, y) is expected already clamped to [-1, 1] (values are clamped again
//  defensively). It is applied exactly like the official runtime's additive
//  "gaze always / follow" path at steady hold: `q = constants.gaze.Zb = 0.55`,
//      pitch += -(shape ? 19 : 14) * shapeMul * gazeY * q
//      yaw   +=  (shape ? 26 : 18) * shapeMul * gazeX * q
//      offsetX += (shape ? 0.07 : 0.03) * gazeX * q      (body-radius units)
//      offsetY += (shape ? 0.055 : 0.024) * gazeY * q    (body-radius units)
//  where `shape` is true for any canonical shape other than "sphere" and
//  `shapeMul = constants.gaze.Qb[shape] ?? 1` (heartChubby 0.6, wedge 0.55).
//  `GrokFaceKit.gazeDelta(shape:gazeX:gazeY:)` exposes the same deltas so the
//  host can rotate the body consistently. Pass gazeX = gazeY = 0 if your engine
//  already folds gaze into `pitch/yaw/offset`.
//
//  ── Shape metrics ───────────────────────────────────────────────────────────
//  `shapes.eyeMetrics` scales the neutral descriptor as follows:
//      geometry x × (width / 0.26), geometry y × (height / 0.57)
//      eye centre x gap × (gap / 0.64) around the sphere eye bases
//      eye centre y += -sin(shiftY) (matching the official rw() layout)
//  Sphere uses the baseline metrics (0.26, 0.57, 0.64, 0.0). Unknown names and
//  aliases resolve like the official `bodyAlias` (aliases → canonical → sphere).
//
//  ── Expressions / state machine ─────────────────────────────────────────────
//  Nine expressions: neutral, happy, surprised, sad, sleepy, squinted, calm,
//  inspecting, confused. Aliases: thinking→sad, strange/inspect→inspecting,
//  angry/idle→neutral, squint→squinted, smile→happy, sleep→sleepy.
//
//  `GrokFaceState` mirrors the official face player createFace (`Bb`):
//    * setExpression(_:throughBlink:at:) starts a `.28s` descriptor morph
//      (eased with cubic-bezier [0.4, 0.06, 0.18, 1]), choosing the official
//      path: ellipse morph (oval), spine morph (arc/sleepy), or stadium morph.
//      With `throughBlink: true` and neither the current nor target expression
//      blink-blocking, a `.35s` lid morph is used instead (eyes squeeze closed,
//      then reopen with the 1.06 overshoot curve).
//    * blink(at:) starts the `.26s` blink (close .0708s, hold .0333s, reopen),
//      ignored while another transition is active. During a blink the
//      descriptor is the pre-blink eye and `blinkAmount(at:)` drives a squeeze
//      to a horizontal slit (42% of the eye bbox width) and back.
//    * advance(to:poseLids:) settles transitions and updates the official pose
//      lid suppression latch (blink-blocking expressions, oval expressions such
//      as calm, and active morphs suppress the clip's `lids` track until it
//      reaches 0). `advance(to:)` works with the default poseLids = 0.
//    * eyes(at:) / inspectWeight(at:) / blinkAmount(at:) are pure samplers.
//    * reset(at:) returns to neutral.
//  Calling setExpression while a transition is running morphs from the current
//  sampled shape (the official createFace allows interruption). Calling
//  setExpression with the already-settled expression is a no-op.
//
//  `GrokFaceKit.eyeLoops(state:at:parameters:)` is the pure renderer:
//      1. sample morphing descriptors from the state (raw eyes());
//      2. apply inspecting asymmetry (`jb`: ratio of expressions.inspecting
//         widths 0.27 / 0.18, driven by effective yaw/20 or bias while weight>0);
//      3. apply lid squeeze: `blinkAmount ?? effective poseLids` (`rl`);
//      4. project each descriptor's SDF contour onto the sphere with the
//         original marching-squares contour extractor and ST/RM horizon arcs;
//      5. clip each path loop to the squashed body ellipse ($M);
//      6. flatten arcs at π/48 step and map to canvas coordinates.
//  `eyeLoops(expression:at:parameters:)` is a convenience for a settled
//  expression with no transition.
//
//  ── Integration notes ───────────────────────────────────────────────────────
//    * Drive `setExpression` only on expression state changes (it is idempotent
//      when already settled on the same name). Example:
//          if state.expressionName != GrokFaceKit.canonicalExpression(next) {
//              state.setExpression(next, throughBlink: throughBlink, at: clipTime)
//          }
//    * Feed clip-track `lids` (0...1 at clip time) into `parameters.poseLids`;
//      the module applies the official suppression rules (happy/sad/confused/
//      squinted/sleepy/calm and morphs ignore the lids track until it returns
//      to 0). `advance(to:poseLids:)` updates that latch; sampling is pure.
//    * Call `state.blink(at: clipTime)` on blink events/cut blink tracks;
//      call `state.advance(to: clipTime, poseLids: rawLids)` every frame/seek.
//    * Gaze: clamp cursor to [-1,1] before passing. `GrokFaceKit.gazeDelta`
//      gives the un-weighted official `al` values if the host wants to apply
//      the same gaze offset/rotation to the body; the renderer applies them
//      multiplied by `gazeHoldWeight` (0.55, steady held gaze). If your engine
//      already adds gaze to the pose rotation/offset, pass gaze = 0 here.
//    * Rotation units are degrees; zoom default 0.6 (runtime clamps .25...2.5);
//      offsetX/Y are in body-radius units; squashAnchor is 0...1; squashX/Y are
//      raw body scales; canvasSize defaults to 512.
//    * Shape names are canonical recipe shape names (`GrokFaceKit.canonicalShape`);
//      aliases such as heart→heartChubby work. Expression names are trimmed,
//      lower-cased, alias-resolved, unknown → neutral.
//    * `time` is the player/clip time in seconds. `setExpression`/`blink` record
//      the absolute `at` time; all progress is computed from `time - startTime`.
//    * No mutable static state is used; static recipe tables live in
//      `GrokFaceData` and `static let`s.
//
//  ── Public API summary ──────────────────────────────────────────────────────
//    GrokFacePoint { x, y }
//    GrokFaceState
//        init(expression: String = "neutral", at: Double = 0)
//        setExpression(_:throughBlink:at:), blink(at:), advance(to:), advance(to:poseLids:), reset(at:expression:)
//        eyes(at:) -> [GrokFaceKit.Descriptor]
//        eyeLoops(at:parameters:) -> [[GrokFacePoint]]
//        inspectWeight(at:) -> Double
//        blinkAmount(at:) -> Double?
//        isMorphing(at:) -> Bool
//        effectivePoseLids(raw:at:) -> Double
//    GrokFaceKit
//        eyeLoops(state:at:parameters:) -> [[GrokFacePoint]]
//        eyeLoops(expression:at:parameters:) -> [[GrokFacePoint]]
//        Descriptor, Basis, EyeMetrics, Parameters
//        canonicalExpression(_:), canonicalShape(_:), eyeNameIsBlinkBlocking(_:)
//        eyeMetrics(forShape:), gazeDelta(shape:gazeX:gazeY:)
//        static constants (durations etc. are in GrokFaceData)
//

import Foundation

// MARK: - Public value types

/// A single point in canvas coordinates (512×512 design canvas, +y down).
public struct GrokFacePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Mutable face-transition state (value type, Sendable). Mirrors the official
/// createFace player: expression morphs, through-blink lid morphs and blinks.
/// All sampling methods are pure and take an absolute clip time in seconds.
public struct GrokFaceState: Sendable, Equatable {
    /// Canonical name of the current (or target, while transitioning) expression.
    public internal(set) var expressionName: String

    var settledEyes: [GrokFaceKit.Descriptor]
    var settledInspectWeight: Double
    var transition: GrokFaceKit.Transition?
    var lidsSuppressed: Bool

    /// Creates a settled state. `expression` is canonicalised (alias/unknown rules).
    public init(expression: String = "neutral", at time: Double = 0) {
        let name = GrokFaceKit.canonicalExpression(expression)
        let descriptors = GrokFaceData.expressions[name] ?? GrokFaceData.expressions["neutral"] ?? []
        self.expressionName = name
        self.settledEyes = descriptors.map { GrokFaceKit.descriptorResettingOvalMix($0) }
        self.settledInspectWeight = name == "inspecting" ? 1 : 0
        self.transition = nil
        self.lidsSuppressed = false
    }
}

// MARK: - Kit

public enum GrokFaceKit {

    // MARK: Official rest orientation

    /// Official rest Euler angles (degrees) from `eyes.baseEulerDeg` in
    /// grok-recipes.json. Grok Bot's eyes are not projected straight-on: the
    /// resting face is tilted up and to the side (`pitch -15.90°, yaw 33.29°,
    /// roll 25.38°`), which is what gives the original its upward gaze.
    /// The body silhouette tables already bake this orientation into the rest
    /// pose, so callers add these to the pose rotation when projecting eyes.
    public static let basePitchDegrees: Double = -15.896271043294888
    public static let baseYawDegrees: Double = 33.29315635042974
    public static let baseRollDegrees: Double = 25.38480127460161

    // MARK: Public descriptor / configuration types

    /// One eye descriptor: a polyline spine with a round pen (`wid`), or an
    /// ellipse (oval) when `ovalX/ovalY > 1e-4` (blended by `ovalMix`).
    /// Units are normalised sphere-eye units; `tilt` is in radians.
    public struct Descriptor: Equatable, Sendable {
        public var offX: Double
        public var offY: Double
        public var tilt: Double
        public var wid: Double
        public var lidY: Double
        public var ovalX: Double
        public var ovalY: Double
        public var ovalMix: Double
        public var points: [GrokFacePoint]
        public var path: [Double]

        /// Array-based initialiser used by the generated recipe data. `pts` is a
        /// flat [x0,y0,x1,y1,...] list. Invalid/odd input degrades safely.
        public init(
            off: [Double],
            tilt: Double,
            wid: Double,
            lidY: Double,
            oval: [Double],
            ovalMix: Double,
            pts: [Double],
            path: [Double]
        ) {
            self.offX = off.count > 0 ? off[0] : 0
            self.offY = off.count > 1 ? off[1] : 0
            self.tilt = tilt
            self.wid = wid
            self.lidY = lidY
            self.ovalX = oval.count > 0 ? oval[0] : 0
            self.ovalY = oval.count > 1 ? oval[1] : 0
            self.ovalMix = ovalMix
            var ptsOut: [GrokFacePoint] = []
            ptsOut.reserveCapacity((pts.count + 1) / 2)
            var i = 0
            while i + 1 < pts.count {
                ptsOut.append(GrokFacePoint(x: pts[i], y: pts[i + 1]))
                i += 2
            }
            self.points = ptsOut
            self.path = path
        }

        public init(
            offX: Double,
            offY: Double,
            tilt: Double,
            wid: Double,
            lidY: Double,
            ovalX: Double,
            ovalY: Double,
            ovalMix: Double,
            points: [GrokFacePoint],
            path: [Double]
        ) {
            self.offX = offX
            self.offY = offY
            self.tilt = tilt
            self.wid = wid
            self.lidY = lidY
            self.ovalX = ovalX
            self.ovalY = ovalY
            self.ovalMix = ovalMix
            self.points = points
            self.path = path
        }
    }

    /// Per-eye spherical basis (M = eye centre on the unit sphere, T = tangent
    /// +y axis, C = tangent +x axis).
    public struct Basis: Equatable, Sendable {
        public var M: [Double]
        public var T: [Double]
        public var C: [Double]

        public init(M: [Double], T: [Double], C: [Double]) {
            self.M = M
            self.T = T
            self.C = C
        }
    }

    /// Shape-dependent eye layout metrics (recipe units; baseline is
    /// width 0.26, height 0.57, gap 100% 0.64, shiftY 0).
    public struct EyeMetrics: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var gap: Double
        public var shiftY: Double

        public init(width: Double, height: Double, gap: Double, shiftY: Double) {
            self.width = width
            self.height = height
            self.gap = gap
            self.shiftY = shiftY
        }
    }

    /// Gaze-derived pose deltas, matching the official `al()` function before
    /// the runtime hold weight (`constants.gaze.Zb = 0.55`). Rotations in
    /// degrees; px/py in body-radius units.
    public struct GazeDelta: Equatable, Sendable {
        public var pitch: Double
        public var yaw: Double
        public var px: Double
        public var py: Double

        public init(pitch: Double, yaw: Double, px: Double, py: Double) {
            self.pitch = pitch
            self.yaw = yaw
            self.px = px
            self.py = py
        }
    }

    /// Seconds / normalised units for the pure renderer.
    public struct Parameters: Equatable, Sendable {
        /// Pose lid value from the clip's `lids` track at the sampled time
        /// (0 open … 1 closed). Suppressed for blink-blocking / oval expressions
        /// and during morphs, matching the official runtime.
        public var poseLids: Double
        /// Gaze vector, already clamped to [-1, 1] (x right, y up).
        public var gazeX: Double
        public var gazeY: Double
        /// Body shape name (recipe name or alias; unknown → "sphere").
        public var shape: String
        /// Pose rotation in degrees: pitch (X), yaw (Y), roll (Z).
        public var pitch: Double
        public var yaw: Double
        public var roll: Double
        /// Body squash scales (raw values; body ellipse radii use their abs).
        public var squashX: Double
        public var squashY: Double
        /// Squash anchor (0 = bottom? official: center y shifts by anchor*(1-sy)).
        public var squashAnchor: Double
        /// Zoom multiplier (runtime default 0.6; clamped .25...2.5 by the player).
        public var zoom: Double
        /// Pose translation in body-radius units.
        public var offsetX: Double
        public var offsetY: Double
        /// Square canvas size in points (default 512).
        public var canvasSize: Double
        /// Inspecting asymmetry: true → use effective yaw / 20; false → bias.
        public var inspectFollowingTurn: Bool
        /// Inspecting asymmetry bias in [-1, 1] when followingTurn is false.
        public var inspectBias: Double

        public init(
            poseLids: Double = 0,
            gazeX: Double = 0,
            gazeY: Double = 0,
            shape: String = "sphere",
            pitch: Double = 0,
            yaw: Double = 0,
            roll: Double = 0,
            squashX: Double = 1,
            squashY: Double = 1,
            squashAnchor: Double = 0,
            zoom: Double = 0.6,
            offsetX: Double = 0,
            offsetY: Double = 0,
            canvasSize: Double = 512,
            inspectFollowingTurn: Bool = true,
            inspectBias: Double = -1
        ) {
            self.poseLids = poseLids
            self.gazeX = gazeX
            self.gazeY = gazeY
            self.shape = shape
            self.pitch = pitch
            self.yaw = yaw
            self.roll = roll
            self.squashX = squashX
            self.squashY = squashY
            self.squashAnchor = squashAnchor
            self.zoom = zoom
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.canvasSize = canvasSize
            self.inspectFollowingTurn = inspectFollowingTurn
            self.inspectBias = inspectBias
        }
    }

    // MARK: Internal state types

    struct Transition: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case morph
            case lidMorph
            case blink
        }

        enum MorphPath: Equatable, Sendable {
            case oval
            case spine
            case stadium
        }

        var kind: Kind
        var morphPath: MorphPath
        var fromInspect: Double
        var toName: String
        var from: [Descriptor]
        var to: [Descriptor]
        var startTime: Double
        var duration: Double
    }

    struct EyeLayout: Equatable, Sendable {
        var scaleX: Double
        var scaleY: Double
        var gapScale: Double
        var shiftY: Double
    }

    struct Vec2: Equatable, Sendable {
        var x: Double
        var y: Double
    }

    struct Vec3: Equatable, Sendable {
        var x: Double
        var y: Double
        var z: Double
    }

    struct Mat3: Equatable, Sendable {
        /// Row-major 9 values, matching official ir()/Et().
        var m: [Double]
    }

    struct Quat: Equatable, Sendable {
        var w: Double
        var x: Double
        var y: Double
        var z: Double
    }

    enum ArcKind: Equatable, Sendable {
        case line
        case arc
    }

    struct ArcSeg: Equatable, Sendable {
        var kind: ArcKind
        var to: Vec2
        var radii: Vec2
        var sweep: Double

        static func line(to p: Vec2) -> ArcSeg {
            ArcSeg(kind: .line, to: p, radii: Vec2(x: 0, y: 0), sweep: 0)
        }

        static func arc(to p: Vec2, radii r: Vec2, sweep: Double) -> ArcSeg {
            ArcSeg(kind: .arc, to: p, radii: r, sweep: sweep)
        }
    }

    // MARK: Constants / cached tables

    static let twoPi = Double.pi * 2
    static let deg = Double.pi / 180
    static let baseHalfPi = Double.pi / 2
    static let arcStep = Double.pi / 48
    static let eyeCenterTangent = 0.32
    static let curveCurvatureGuard = 0.2

    static let blinkBlockingSet: Set<String> = Set(GrokFaceData.blinkBlockingExpressions)
    static let expressionNameSet: Set<String> = Set(GrokFaceData.expressionNames)
    static let shapeNameSet: Set<String> = Set(GrokFaceData.shapeNames)

    static let baselineMetrics = EyeMetrics(width: 0.26, height: 0.57, gap: 0.64, shiftY: 0)
    static let allShapeMetrics: [String: EyeMetrics] = {
        var table = GrokFaceData.eyeMetrics
        table["sphere"] = GrokFaceKit.baselineMetrics
        return table
    }()

    static let neutralFallback: [Descriptor] = GrokFaceData.expressions["neutral"] ?? []

    // MARK: Public helpers

    /// Trims / lower-cases, resolves aliases, and falls back to "neutral" for
    /// unknown expression names (official Mb).
    public static func canonicalExpression(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolved = GrokFaceData.expressionAliases[trimmed] ?? trimmed
        return expressionNameSet.contains(resolved) ? resolved : "neutral"
    }

    /// Resolves recipe shape names and aliases; unknown names fall back to
    /// "sphere" (official bodyAlias semantics: alias lookup FIRST, then membership
    /// in `shapes.names`, else "sphere"). Note the recipe alias `arch` →
    /// `horseshoe` therefore shadows the raw `arch` entry and resolves to sphere,
    /// exactly like the official `bodyAlias`.
    public static func canonicalShape(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let aliased = GrokFaceData.shapeAliases[t] {
            return shapeNameSet.contains(aliased) ? aliased : "sphere"
        }
        return shapeNameSet.contains(t) ? t : "sphere"
    }

    /// True for the official blink-blocking expressions (sad, happy, confused,
    /// squinted, sleepy). Accepts aliases/unknown names via canonicalExpression.
    public static func eyeNameIsBlinkBlocking(_ name: String) -> Bool {
        blinkBlockingSet.contains(canonicalExpression(name))
    }

    /// Blink-blocking is checked on a canonical name without re-canonicalising
    /// (used internally for already-canonical state names).
    static func isBlinkBlockingName(_ canonicalName: String) -> Bool {
        blinkBlockingSet.contains(canonicalName)
    }

    /// Shape eye metrics. Unknown/aliased shapes resolve via canonicalShape.
    public static func eyeMetrics(forShape shape: String) -> EyeMetrics {
        let name = canonicalShape(shape)
        return allShapeMetrics[name] ?? baselineMetrics
    }

    /// Official `al()` gaze deltas (un-weighted by the runtime hold weight).
    /// `shape` is resolved to its canonical name; any non-"sphere" shape uses
    /// the shape constants and `constants.gaze.Qb[shape] ?? 1`.
    public static func gazeDelta(shape: String, gazeX: Double, gazeY: Double) -> GazeDelta {
        let name = canonicalShape(shape)
        return gazeDelta(canonicalShape: name, x: clamp(gazeX, -1, 1), y: clamp(gazeY, -1, 1))
    }

    static func gazeDelta(canonicalShape name: String, x: Double, y: Double) -> GazeDelta {
        let nonSphere = name != "sphere"
        let mul = GrokFaceData.gazeShapeMultiplier[name] ?? 1
        let rxBase = nonSphere ? GrokFaceData.gazeRxShape : GrokFaceData.gazeRxSphere
        let ryBase = nonSphere ? GrokFaceData.gazeRyShape : GrokFaceData.gazeRySphere
        let pxBase = nonSphere ? GrokFaceData.gazePxShape : GrokFaceData.gazePxSphere
        let pyBase = nonSphere ? GrokFaceData.gazePyShape : GrokFaceData.gazePySphere
        return GazeDelta(
            pitch: -rxBase * mul * y,
            yaw: ryBase * mul * x,
            px: pxBase * x,
            py: pyBase * y
        )
    }

    /// Descriptor with `ovalMix` reset to 0 (official `wt`).
    static func descriptorResettingOvalMix(_ d: Descriptor) -> Descriptor {
        var out = d
        out.ovalMix = 0
        return out
    }

    // MARK: Pure rendering entry points

    /// Renders the eye loops for a transition state at an absolute clip time.
    /// Returns one polygon per visible eye contour loop, in canvas coordinates,
    /// already clipped to the squashed body ellipse.
    public static func eyeLoops(state: GrokFaceState, at time: Double, parameters p: Parameters) -> [[GrokFacePoint]] {
        let raw = sampleEyes(settled: state.settledEyes, transition: state.transition, at: time)
        let inspectWeight = sampleInspectWeight(
            settled: state.settledInspectWeight,
            transition: state.transition,
            at: time
        )
        let blink = state.blinkAmount(at: time)
        let poseLids = state.effectivePoseLids(raw: p.poseLids, at: time)
        let effectiveLids = blink ?? poseLids

        let shapeName = canonicalShape(p.shape)
        let metrics = allShapeMetrics[shapeName] ?? baselineMetrics
        let gx = clamp(p.gazeX, -1, 1)
        let gy = clamp(p.gazeY, -1, 1)
        let gd = gazeDelta(canonicalShape: shapeName, x: gx, y: gy)
        let hold = GrokFaceData.gazeHoldWeight
        let effPitch = p.pitch + gd.pitch * hold
        let effYaw = p.yaw + gd.yaw * hold
        let effRoll = p.roll
        let effOffsetX = p.offsetX + gd.px * hold
        let effOffsetY = p.offsetY + gd.py * hold

        let inspected = applyInspect(
            raw,
            yawDegrees: effYaw,
            weight: inspectWeight,
            bias: p.inspectBias,
            followingTurn: p.inspectFollowingTurn
        )
        let squeezed: [Descriptor]
        if effectiveLids <= 1e-4 {
            squeezed = inspected
        } else {
            squeezed = inspected.map { rl($0, effectiveLids) }
        }

        let layout = EyeLayout(
            scaleX: metrics.width / 0.26,
            scaleY: metrics.height / 0.57,
            gapScale: metrics.gap / 0.64,
            shiftY: metrics.shiftY
        )
        let quat = eulerQuaternion(pitch: effPitch * deg, yaw: effYaw * deg, roll: effRoll * deg)
        let rotation = quatToMat3(quat)

        let o = p.zoom * p.canvasSize / 2
        if o == 0 || p.squashX == 0 || p.squashY == 0 || p.canvasSize <= 0 {
            return []
        }
        let radius = abs(o)
        let center = Vec2(
            x: p.canvasSize / 2 + o * effOffsetX,
            y: p.canvasSize / 2 - o * (p.squashAnchor * (1 - p.squashY) + effOffsetY)
        )
        let squash = Vec2(x: abs(p.squashX), y: abs(p.squashY))
        return renderLoops(
            descriptors: squeezed,
            layout: layout,
            rotation: rotation,
            radius: radius,
            squash: squash,
            center: center,
            projectionScale: o
        )
    }

    /// Convenience: renders a settled expression (no transition) at `time`.
    public static func eyeLoops(expression: String, at time: Double = 0, parameters: Parameters) -> [[GrokFacePoint]] {
        let state = GrokFaceState(expression: expression, at: time)
        return eyeLoops(state: state, at: time, parameters: parameters)
    }

    // MARK: State transition implementation

    static func beginSetExpression(_ state: inout GrokFaceState, target: String, throughBlink: Bool, at time: Double) {
        let oldName = state.expressionName
        if target == oldName && state.transition == nil {
            return
        }
        let currentRaw = sampleEyes(settled: state.settledEyes, transition: state.transition, at: time)
        let from = currentRaw.map { descriptorResettingOvalMix($0) }
        let fromInspect = sampleInspectWeight(settled: state.settledInspectWeight, transition: state.transition, at: time)
        let targetRaw = GrokFaceData.expressions[target] ?? neutralFallback

        let targetBlocks = isBlinkBlockingName(target)
        let oldBlocks = isBlinkBlockingName(oldName)

        if throughBlink && !targetBlocks && !oldBlocks {
            state.transition = Transition(
                kind: .lidMorph,
                morphPath: .stadium,
                fromInspect: fromInspect,
                toName: target,
                from: from,
                to: targetRaw,
                startTime: time,
                duration: GrokFaceData.lidMorphDuration
            )
        } else {
            let fromHasArc = from.contains { ts($0) }
            let toHasArc = targetRaw.contains { ts($0) }
            let fromHasOval = from.contains { jt($0) }
            let toHasOval = targetRaw.contains { jt($0) }
            let path: Transition.MorphPath
            if !fromHasArc && !toHasArc && (fromHasOval || toHasOval) {
                path = .oval
            } else if fromHasArc || toHasArc || oldName == "sleepy" || target == "sleepy" {
                path = .spine
            } else {
                path = .stadium
            }
            state.transition = Transition(
                kind: .morph,
                morphPath: path,
                fromInspect: fromInspect,
                toName: target,
                from: from,
                to: targetRaw,
                startTime: time,
                duration: GrokFaceData.morphDuration
            )
        }
        state.expressionName = target
    }

    static func beginBlink(_ state: inout GrokFaceState, at time: Double) {
        guard state.transition == nil else { return }
        let from = state.settledEyes.map { descriptorResettingOvalMix($0) }
        let to = GrokFaceData.expressions[state.expressionName] ?? neutralFallback
        state.transition = Transition(
            kind: .blink,
            morphPath: .stadium,
            fromInspect: state.settledInspectWeight,
            toName: state.expressionName,
            from: from,
            to: to,
            startTime: time,
            duration: GrokFaceData.blinkDuration
        )
    }

    static func advanceState(_ state: inout GrokFaceState, to time: Double, poseLids: Double) {
        if let tr = state.transition, time - tr.startTime >= tr.duration {
            state.settledEyes = tr.to.map { descriptorResettingOvalMix($0) }
            state.settledInspectWeight = tr.toName == "inspecting" ? 1 : 0
            state.transition = nil
        }
        let allows = allowsPoseLids(name: state.expressionName)
        let morphing = isMorphing(transition: state.transition, at: time)
        if !allows || morphing {
            state.lidsSuppressed = true
        } else if state.lidsSuppressed && clamp(poseLids, 0, 1) == 0 {
            state.lidsSuppressed = false
        }
    }

    static func resetState(_ state: inout GrokFaceState, at time: Double, expression: String) {
        let name = canonicalExpression(expression)
        let descriptors = GrokFaceData.expressions[name] ?? neutralFallback
        state.expressionName = name
        state.settledEyes = descriptors.map { descriptorResettingOvalMix($0) }
        state.settledInspectWeight = name == "inspecting" ? 1 : 0
        state.transition = nil
        state.lidsSuppressed = false
    }

    static func allowsPoseLids(name: String) -> Bool {
        if blinkBlockingSet.contains(name) { return false }
        let descriptors = GrokFaceData.expressions[name] ?? []
        return !descriptors.contains { jt($0) }
    }

    static func isMorphing(transition: Transition?, at time: Double) -> Bool {
        guard let tr = transition, tr.kind != .blink else { return false }
        return time - tr.startTime < tr.duration
    }

    // MARK: Face sampling (pure)

    static func sampleEyes(settled: [Descriptor], transition: Transition?, at time: Double) -> [Descriptor] {
        guard let tr = transition else { return settled }
        switch tr.kind {
        case .blink:
            return tr.from
        case .morph:
            let m = morphProgress(tr, at: time)
            return zipPairs(tr.from, tr.to) { from, to in
                switch tr.morphPath {
                case .oval:
                    return morphOval(from, to, m)
                case .spine:
                    return morphSpine(from, to, m)
                case .stadium:
                    return morphStadium(from, to, m)
                }
            }
        case .lidMorph:
            let f = clamp((time - tr.startTime) / max(tr.duration, 1e-9), 0, 1)
            let w = phaseWindow(isBlink: false, duration: tr.duration)
            if f < w.u1 {
                let amount = smoothstep(f / w.u1)
                return tr.from.map { lidMorphClose($0, amount) }
            }
            if f <= w.u2 {
                return tr.to.map { fullyClosed($0) }
            }
            let g = openOvershoot((f - w.u2) / max(1e-6, 1 - w.u2))
            return tr.to.map { lidMorphClose($0, 1 - g) }
        }
    }

    static func sampleInspectWeight(settled: Double, transition: Transition?, at time: Double) -> Double {
        guard let tr = transition else { return settled }
        switch tr.kind {
        case .blink:
            return tr.fromInspect
        case .morph:
            let m = morphProgress(tr, at: time)
            let target = tr.toName == "inspecting" ? 1.0 : 0.0
            return tr.fromInspect + (target - tr.fromInspect) * m
        case .lidMorph:
            let f = clamp((time - tr.startTime) / max(tr.duration, 1e-9), 0, 1)
            let w = phaseWindow(isBlink: false, duration: tr.duration)
            if f <= w.u1 { return tr.fromInspect }
            if f < w.u2 { return 0 }
            return tr.toName == "inspecting" ? 1.0 : 0.0
        }
    }

    static func sampleBlinkAmount(transition: Transition?, at time: Double) -> Double? {
        guard let tr = transition, tr.kind == .blink else { return nil }
        let elapsed = time - tr.startTime
        if elapsed >= tr.duration { return nil }
        let f = clamp(elapsed / max(tr.duration, 1e-9), 0, 1)
        let w = phaseWindow(isBlink: true, duration: tr.duration)
        return clamp(blinkCurve(f, w), 0, 1)
    }

    static func morphProgress(_ tr: Transition, at time: Double) -> Double {
        let t = clamp((time - tr.startTime) / max(tr.duration, 1e-9), 0, 1)
        return bezierEase(t, GrokFaceData.easeTB)
    }

    struct PhaseWindow {
        var u1: Double
        var u2: Double
    }

    /// Official `ii(isBlink, dur)`: transition phase window inside a blink or
    /// morph/lidMorph duration.
    static func phaseWindow(isBlink: Bool, duration: Double) -> PhaseWindow {
        let close = isBlink ? GrokFaceData.blinkCloseDuration : GrokFaceData.blinkHoldDuration
        let t = min(0.28, close / max(duration, 0.05))
        let u1 = (1 - t) * 0.42
        return PhaseWindow(u1: u1, u2: u1 + t)
    }

    /// Official `ab(e, window)`: blink squeeze amount 0→1→0.
    static func blinkCurve(_ e: Double, _ w: PhaseWindow) -> Double {
        if e < w.u1 { return smoothstep(e / w.u1) }
        if e <= w.u2 { return 1 }
        return 1 - smoothstep((e - w.u2) / max(1e-6, 1 - w.u2))
    }

    /// Official `ib(e)`: reopen overshoot curve (peak 1.06, settle to 1).
    static func openOvershoot(_ e: Double) -> Double {
        let t = clamp(e, 0, 1)
        let si = GrokFaceData.blinkOvershoot
        if t < 0.7 {
            let n = t / 0.7
            return (1 - (1 - n) * (1 - n)) * si
        }
        return si + (1 - si) * smoothstep((t - 0.7) / 0.3)
    }

    static func zipPairs<T>(_ a: [T], _ b: [T], _ f: (T, T) -> T) -> [T] {
        let n = min(a.count, b.count)
        var out: [T] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            out.append(f(a[i], b[i]))
        }
        return out
    }

    // MARK: Descriptor morphs

    static func morphOval(_ from: Descriptor, _ to: Descriptor, _ n: Double) -> Descriptor {
        if n <= 1e-4 { return descriptorResettingOvalMix(from) }
        if n >= 0.995 { return descriptorResettingOvalMix(to) }
        let r = ellipseParams(from)
        let o = ellipseParams(to)
        let s = angleWrapHalfPi(r.ang, o.ang)
        let toIsOval = jt(to)
        let a = toIsOval ? 1 - pow(1 - n, 3) : n * n * n
        let ang = r.ang + s * n
        let halfLen = max(lerp(r.halfLen, o.halfLen, n), 1e-4)
        let halfW = max(lerp(r.halfW, o.halfW, n), 1e-4)
        let fromOval = jt(from) ? 1.0 : 0.0
        let f = fromOval + ((toIsOval ? 1.0 : 0.0) - fromOval) * a
        let cx = lerp(r.cx, o.cx, n)
        let cy = lerp(r.cy, o.cy, n)
        var h = oaDescriptor(width: 2 * halfW, height: 2 * halfLen, tilt: ang, off: Vec2(x: cx, y: cy))
        if f > 1e-4 {
            h.ovalX = halfW
            h.ovalY = halfLen
            h.ovalMix = f
        }
        return h
    }

    static func morphSpine(_ from: Descriptor, _ to: Descriptor, _ n: Double) -> Descriptor {
        var out = Descriptor(
            offX: lerp(from.offX, to.offX, n),
            offY: lerp(from.offY, to.offY, n),
            tilt: lerp(from.tilt, to.tilt, n),
            wid: lerp(from.wid, to.wid, n),
            lidY: lerp(from.lidY, to.lidY, n),
            ovalX: lerp(from.ovalX, to.ovalX, n),
            ovalY: lerp(from.ovalY, to.ovalY, n),
            ovalMix: 0,
            points: [],
            path: []
        )
        if !from.path.isEmpty && from.path.count == to.path.count {
            var path = [Double](repeating: 0, count: from.path.count)
            for i in 0..<path.count {
                path[i] = lerp(from.path[i], to.path[i], n)
            }
            out.path = path
            out.points = gf(path)
            return out
        }
        let count = max(max(from.points.count, to.points.count), 2)
        var pts: [GrokFacePoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let a = resampleSpine(from.points, index: i, count: count)
            let b = resampleSpine(to.points, index: i, count: count)
            pts.append(GrokFacePoint(x: lerp(a.x, b.x, n), y: lerp(a.y, b.y, n)))
        }
        out.points = pts
        out.path = []
        return out
    }

    static func morphStadium(_ from: Descriptor, _ to: Descriptor, _ n: Double) -> Descriptor {
        if n >= 1 - 1e-4 { return descriptorResettingOvalMix(to) }
        let r = ellipseParams(from)
        let o = ellipseParams(to)
        let ang = r.ang + angleWrapHalfPi(r.ang, o.ang) * n
        let halfW = max(1e-4, lerp(r.halfW, o.halfW, n))
        let capLen = max(0, r.halfLen - r.halfW) * (1 - n) + max(0, o.halfLen - o.halfW) * n
        let cx = lerp(r.cx, o.cx, n)
        let cy = lerp(r.cy, o.cy, n)
        return makeStadiumDescriptor(
            width: 2 * halfW,
            height: 2 * (capLen + halfW),
            pathAngleDegrees: ang / deg,
            off: Vec2(x: cx, y: cy),
            tiltRadians: 0
        )
    }

    struct EllipseParams {
        var cx: Double
        var cy: Double
        var ang: Double
        var halfLen: Double
        var halfW: Double
    }

    static func ellipseParams(_ d: Descriptor) -> EllipseParams {
        if jt(d) {
            let x = d.ovalX
            let y = d.ovalY
            return EllipseParams(
                cx: d.offX,
                cy: d.offY,
                ang: x >= y ? Double.pi / 2 : 0,
                halfLen: max(x, y),
                halfW: min(x, y)
            )
        }
        let w = d.wid
        if d.points.count < 2 {
            return EllipseParams(cx: d.offX, cy: d.offY, ang: d.tilt, halfLen: w, halfW: w)
        }
        let first = d.points[0]
        let last = d.points[d.points.count - 1]
        return EllipseParams(
            cx: d.offX + (first.x + last.x) / 2,
            cy: d.offY + (first.y + last.y) / 2,
            ang: atan2(last.x - first.x, last.y - first.y) + d.tilt,
            halfLen: hypot(last.x - first.x, last.y - first.y) / 2 + w,
            halfW: w
        )
    }

    static func angleWrapHalfPi(_ a: Double, _ b: Double) -> Double {
        var n = b - a
        while n > Double.pi / 2 { n -= Double.pi }
        while n < -Double.pi / 2 { n += Double.pi }
        return n
    }

    static func resampleSpine(_ pts: [GrokFacePoint], index: Int, count: Int) -> GrokFacePoint {
        if pts.isEmpty { return GrokFacePoint(x: 0, y: 0) }
        if pts.count == 1 || count <= 1 { return pts[0] }
        let r = Double(index) / Double(count - 1) * Double(pts.count - 1)
        let o = min(Int(floor(r)), pts.count - 2)
        let f = r - Double(o)
        return GrokFacePoint(
            x: lerp(pts[o].x, pts[o + 1].x, f),
            y: lerp(pts[o].y, pts[o + 1].y, f)
        )
    }

    // MARK: Descriptor predicates / builders

    static func jt(_ d: Descriptor) -> Bool {
        d.ovalX > 1e-4 && d.ovalY > 1e-4
    }

    static func ts(_ d: Descriptor) -> Bool {
        if jt(d) || d.points.count < 3 { return false }
        let t = d.points[0]
        let n = d.points[d.points.count - 1]
        let r = n.x - t.x
        let o = n.y - t.y
        let s = r * r + o * o
        if s < 1e-8 { return false }
        var maxDist = 0.0
        for a in d.points {
            let c = ((a.x - t.x) * r + (a.y - t.y) * o) / s
            let u = t.x + c * r
            let l = t.y + c * o
            let dist = hypot(a.x - u, a.y - l)
            if dist > maxDist { maxDist = dist }
        }
        return maxDist > max(0.012, d.wid * 0.2)
    }

    static func fullyClosed(_ d: Descriptor) -> Descriptor {
        var out = d
        out.wid = 0
        out.ovalX = 0
        out.ovalY = 0
        return out
    }

    // MARK: Spine path <-> sampled points

    static func gf(_ path: [Double]) -> [GrokFacePoint] {
        let samples = GrokFaceData.spineSamples
        let t = (samples + 1) >> 1
        if t < 2 || path.count < 18 { return [] }
        var out: [GrokFacePoint] = []
        out.reserveCapacity(samples)
        func anchor(_ i: Int) -> (Double, Double) {
            (path[i * 6], path[i * 6 + 1])
        }
        func handle(_ i: Int, outHandle: Bool) -> (Double, Double) {
            let off = outHandle ? 4 : 2
            return (path[i * 6] + path[i * 6 + off], path[i * 6 + 1] + path[i * 6 + off + 1])
        }
        func segment(_ p0: (Double, Double), _ c1: (Double, Double), _ c2: (Double, Double), _ p3: (Double, Double), start: Int) {
            var u = start
            while u < t {
                let l = Double(u) / Double(t - 1)
                let d = 1 - l
                let f = d * d * d
                let h = 3 * d * d * l
                let p = 3 * d * l * l
                let g = l * l * l
                out.append(GrokFacePoint(
                    x: f * p0.0 + h * c1.0 + p * c2.0 + g * p3.0,
                    y: f * p0.1 + h * c1.1 + p * c2.1 + g * p3.1
                ))
                u += 1
            }
        }
        let a0 = anchor(0)
        let a1 = anchor(1)
        let a2 = anchor(2)
        segment(a0, handle(0, outHandle: true), handle(1, outHandle: false), a1, start: 0)
        segment(a1, handle(1, outHandle: true), handle(2, outHandle: false), a2, start: 1)
        return out
    }

    /// Builds the 18-float cubic path for a quadratic Bézier p0/p1/p2.
    /// Matches the official original bundle path layout (verified against the
    /// recipe descriptors): each slot is [anchorX, anchorY, inDx, inDy, outDx, outDy].
    static func buildEyePath(p0: Vec2, p1: Vec2, p2: Vec2, isArc: Bool) -> [Double] {
        var l = [Double](repeating: 0, count: 18)
        func setAnchor(_ y: Int, _ w: Vec2) {
            l[y * 6] = w.x
            l[y * 6 + 1] = w.y
        }
        func setIn(_ y: Int, _ w: Vec2) {
            l[y * 6 + 2] = w.x - l[y * 6]
            l[y * 6 + 3] = w.y - l[y * 6 + 1]
        }
        func setOut(_ y: Int, _ w: Vec2) {
            l[y * 6 + 4] = w.x - l[y * 6]
            l[y * 6 + 5] = w.y - l[y * 6 + 1]
        }
        if isArc {
            let o = p0.x
            let s = p0.y
            let i = p1.x
            let a = p1.y
            let c = p2.x
            let u = p2.y
            let y = 2 * (o * (a - u) + i * (u - s) + c * (s - a))
            if abs(y) > 1e-9 {
                let S = o * o + s * s
                let b = i * i + a * a
                let v = c * c + u * u
                let T = (S * (a - u) + b * (u - s) + v * (s - a)) / y
                let A = (S * (c - i) + b * (o - c) + v * (i - o)) / y
                let F = hypot(o - T, s - A)
                let N = atan2(s - A, o - T)
                let R2 = atan2(u - A, c - T)
                let B2 = atan2(a - A, i - T)
                let E = twoPi
                let I = ((R2 - N + E).truncatingRemainder(dividingBy: E) + E).truncatingRemainder(dividingBy: E)
                let mid = ((B2 - N + E).truncatingRemainder(dividingBy: E) + E).truncatingRemainder(dividingBy: E)
                let O = mid <= I ? I : I - E
                let H = { (k: Double) -> Vec2 in Vec2(x: T + F * cos(k), y: A + F * sin(k)) }
                let L = { (k: Double) -> Vec2 in Vec2(x: -sin(k), y: cos(k)) }
                let j = O / 2
                let J = 4.0 / 3.0 * tan(j / 4) * F
                let fe = [N, N + j, N + O]
                for k in 0..<3 {
                    let te = H(fe[k])
                    let Z = L(fe[k])
                    setAnchor(k, te)
                    if k > 0 {
                        setIn(k, Vec2(x: te.x - J * Z.x, y: te.y - J * Z.y))
                    }
                    if k < 2 {
                        setOut(k, Vec2(x: te.x + J * Z.x, y: te.y + J * Z.y))
                    }
                }
                return l
            }
            let mid = Vec2(x: (p0.x + p2.x) / 2, y: (p0.y + p2.y) / 2)
            setAnchor(0, p0)
            setAnchor(1, mid)
            setAnchor(2, p2)
            setOut(0, Vec2(x: p0.x + (mid.x - p0.x) / 3, y: p0.y + (mid.y - p0.y) / 3))
            setIn(1, Vec2(x: mid.x - (mid.x - p0.x) / 3, y: mid.y - (mid.y - p0.y) / 3))
            setOut(1, Vec2(x: mid.x + (p2.x - mid.x) / 3, y: mid.y + (p2.y - mid.y) / 3))
            setIn(2, Vec2(x: p2.x - (p2.x - mid.x) / 3, y: p2.y - (p2.y - mid.y) / 3))
            return l
        }
        let p = Vec2(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let g = Vec2(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
        let m = Vec2(x: (p.x + g.x) / 2, y: (p.y + g.y) / 2)
        setAnchor(0, p0)
        setAnchor(1, m)
        setAnchor(2, p2)
        setOut(0, Vec2(x: p0.x + 2.0 / 3.0 * (p.x - p0.x), y: p0.y + 2.0 / 3.0 * (p.y - p0.y)))
        setIn(1, Vec2(x: m.x + 2.0 / 3.0 * (p.x - m.x), y: m.y + 2.0 / 3.0 * (p.y - m.y)))
        setOut(1, Vec2(x: m.x + 2.0 / 3.0 * (g.x - m.x), y: m.y + 2.0 / 3.0 * (g.y - m.y)))
        setIn(2, Vec2(x: p2.x + 2.0 / 3.0 * (g.x - p2.x), y: p2.y + 2.0 / 3.0 * (g.y - p2.y)))
        return l
    }

    /// Descriptor builder mirroring official `ec/Pr` (non-arc path).
    static func makeStadiumDescriptor(
        width: Double,
        height: Double,
        pathAngleDegrees: Double,
        off: Vec2,
        tiltRadians: Double
    ) -> Descriptor {
        let s = max(0, (height - width) / 2)
        let i = pathAngleDegrees * deg
        let a = sin(i) * s
        let c = cos(i) * s
        let path = buildEyePath(p0: Vec2(x: -a, y: -c), p1: Vec2(x: 0, y: 0), p2: Vec2(x: a, y: c), isArc: false)
        let pts = gf(path)
        return Descriptor(
            offX: off.x,
            offY: off.y,
            tilt: tiltRadians,
            wid: width / 2,
            lidY: 1,
            ovalX: 0,
            ovalY: 0,
            ovalMix: 0,
            points: pts,
            path: path
        )
    }

    /// Official `oa`.
    static func oaDescriptor(width: Double, height: Double, tilt: Double, off: Vec2) -> Descriptor {
        makeStadiumDescriptor(
            width: max(width, 1e-4),
            height: max(height, width),
            pathAngleDegrees: 0,
            off: off,
            tiltRadians: tilt
        )
    }

    /// Official `Nb`: eye squeezed to a stadium with bbox width/height.
    static func nbDescriptor(width: Double, height: Double, cx: Double, cy: Double) -> Descriptor {
        if height >= width {
            return oaDescriptor(width: width, height: height, tilt: 0, off: Vec2(x: cx, y: cy))
        }
        return oaDescriptor(width: height, height: width, tilt: Double.pi / 2, off: Vec2(x: cx, y: cy))
    }

    // MARK: Lid squeeze / lid-morph closure

    struct BBox {
        var width: Double
        var height: Double
        var tiltDeg: Double
        var cx: Double
        var cy: Double
    }

    static func boundingBox(_ d: Descriptor) -> BBox? {
        let oval = jt(d)
        if !(d.wid > 0) && !oval { return nil }
        let lidY = d.lidY
        let tiltDeg = d.tilt / deg
        if oval {
            return BBox(
                width: 2 * d.ovalX,
                height: 2 * d.ovalY * lidY,
                tiltDeg: tiltDeg,
                cx: d.offX,
                cy: d.offY
            )
        }
        if d.points.count < 2 { return nil }
        let first = d.points[0]
        let last = d.points[d.points.count - 1]
        let dx = last.x - first.x
        let dy = last.y - first.y
        let chord = hypot(dx, dy)
        let u = 2 * d.wid
        return BBox(
            width: u,
            height: (chord + u) * lidY,
            tiltDeg: atan2(dx, dy) / deg + tiltDeg,
            cx: d.offX + (first.x + last.x) / 2,
            cy: d.offY + (first.y + last.y) / 2 * lidY
        )
    }

    static func bboxRotated(_ d: Descriptor) -> BBox {
        let t: BBox
        if let b = boundingBox(d) {
            t = b
        } else {
            return BBox(width: GrokFaceData.defaultWidth, height: 0.57, tiltDeg: 0, cx: d.offX, cy: d.offY)
        }
        let ang = t.tiltDeg * deg
        let r = abs(cos(ang))
        let o = abs(sin(ang))
        return BBox(
            width: t.width * r + t.height * o,
            height: t.width * o + t.height * r,
            tiltDeg: t.tiltDeg,
            cx: t.cx,
            cy: t.cy
        )
    }

    /// Official `rl`: squeeze the eye toward a horizontal slit as lid amount
    /// goes 0 → 1 (final height = 42% of bbox width).
    static func rl(_ d: Descriptor, _ amount: Double) -> Descriptor {
        if amount <= 0 { return d }
        let n = min(1, amount)
        let b = bboxRotated(d)
        let o = max(b.width, 1e-4)
        let s = max(b.height, o)
        let i = o * GrokFaceData.lidSquashMin
        return nbDescriptor(width: o, height: s + (i - s) * n, cx: b.cx, cy: b.cy)
    }

    /// Official `Db`: normalise the spine chord to vertical, folding the angle
    /// into `tilt` (used only by the lid-morph closure).
    static func normalizeSpine(_ d: Descriptor) -> Descriptor {
        if d.points.count < 2 { return d }
        let first = d.points[0]
        let last = d.points[d.points.count - 1]
        let r = last.x - first.x
        let o = last.y - first.y
        if abs(o) < abs(r) { return d }
        let s = atan2(r, o)
        if abs(s) < 1e-5 { return d }
        let c = cos(s)
        let a = sin(s)
        var out = d
        out.tilt = d.tilt + s
        out.points = d.points.map { p in
            GrokFacePoint(x: p.x * c - p.y * a, y: p.x * a + p.y * c)
        }
        return out
    }

    /// Official `zb`: vertical lid pivot in descriptor units.
    static func lidPivotY(_ d: Descriptor) -> Double {
        let bottom: Double
        let top: Double
        if jt(d) {
            bottom = -d.ovalY
            top = d.ovalY
        } else {
            var minY = Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for p in d.points {
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            bottom = minY - d.wid
            top = maxY + d.wid
        }
        return bottom + (1 - GrokFaceData.lidPivot) * (top - bottom)
    }

    /// Official `ol`: lid-morph closure amount (0 = untouched, 1 = closed to
    /// the minimum open factor Eb). Offsets the eye along its tilt and scales
    /// `lidY`.
    static func lidMorphClose(_ d: Descriptor, _ t: Double) -> Descriptor {
        if t == 0 { return d }
        let n = normalizeSpine(d)
        let r = max(GrokFaceData.lidClosedMin, 1 - t)
        let o = lidPivotY(n) * (1 - r)
        let s = cos(-n.tilt)
        let i = sin(-n.tilt)
        var out = n
        out.offX = n.offX - i * o
        out.offY = n.offY + s * o
        out.lidY = n.lidY * r
        return out
    }

    // MARK: Inspecting asymmetry (jb)

    static func applyInspect(
        _ descriptors: [Descriptor],
        yawDegrees: Double,
        weight: Double,
        bias: Double,
        followingTurn: Bool
    ) -> [Descriptor] {
        if weight < 0.001 || descriptors.count < 2 { return descriptors }
        let raw = GrokFaceData.expressions["inspecting"] ?? []
        let left = raw.count > 0 ? raw[0] : descriptors[0]
        let right = raw.count > 1 ? raw[1] : descriptors[1]
        let a = max(1e-4, left.wid)
        let c = max(1e-4, right.wid)
        let o = followingTurn ? clamp(yawDegrees / max(1e-4, GrokFaceData.inspectYawScale), -1, 1) : clamp(bias, -1, 1)
        let u = (1 + o) / 2
        func scale(_ d: Descriptor, _ factor: Double) -> Descriptor {
            let h = 1 + (factor - 1) * weight
            var out = descriptorResettingOvalMix(d)
            out.wid = d.wid * h
            out.points = d.points.map { GrokFacePoint(x: $0.x * h, y: $0.y * h) }
            return out
        }
        var result = descriptors
        result[0] = scale(descriptors[0], pow(c / a, u))
        result[1] = scale(descriptors[1], pow(a / c, u))
        return result
    }

    // MARK: Rotation / quaternion

    static func axisAngleQuat(axis: Vec3, angle: Double) -> Quat {
        let n = sin(angle / 2)
        return Quat(w: cos(angle / 2), x: axis.x * n, y: axis.y * n, z: axis.z * n)
    }

    static func quatMul(_ e: Quat, _ t: Quat) -> Quat {
        Quat(
            w: e.w * t.w - e.x * t.x - e.y * t.y - e.z * t.z,
            x: e.w * t.x + e.x * t.w + e.y * t.z - e.z * t.y,
            y: e.w * t.y - e.x * t.z + e.y * t.w + e.z * t.x,
            z: e.w * t.z + e.x * t.y - e.y * t.x + e.z * t.w
        )
    }

    /// Official `lb`: Euler(pitch X, yaw Y, roll Z) → quaternion Qz·Qy·Qx.
    static func eulerQuaternion(pitch: Double, yaw: Double, roll: Double) -> Quat {
        let qz = axisAngleQuat(axis: Vec3(x: 0, y: 0, z: 1), angle: roll)
        let qy = axisAngleQuat(axis: Vec3(x: 0, y: 1, z: 0), angle: yaw)
        let qx = axisAngleQuat(axis: Vec3(x: 1, y: 0, z: 0), angle: pitch)
        return quatMul(qz, quatMul(qy, qx))
    }

    /// Official `ir`: quaternion → row-major 3×3 matrix.
    static func quatToMat3(_ q: Quat) -> Mat3 {
        let w = q.w
        let n = q.x
        let r = q.y
        let o = q.z
        return Mat3(m: [
            1 - 2 * (r * r + o * o), 2 * (n * r - w * o), 2 * (n * o + w * r),
            2 * (n * r + w * o), 1 - 2 * (n * n + o * o), 2 * (r * o - w * n),
            2 * (n * o - w * r), 2 * (r * o + w * n), 1 - 2 * (n * n + r * r)
        ])
    }

    static func matMulVec(_ e: Mat3, _ t: Vec3) -> Vec3 {
        Vec3(
            x: e.m[0] * t.x + e.m[1] * t.y + e.m[2] * t.z,
            y: e.m[3] * t.x + e.m[4] * t.y + e.m[5] * t.z,
            z: e.m[6] * t.x + e.m[7] * t.y + e.m[8] * t.z
        )
    }

    static func matMulVec(_ e: Mat3, _ t: [Double]) -> Vec3 {
        let x = t.count > 0 ? t[0] : 0
        let y = t.count > 1 ? t[1] : 0
        let z = t.count > 2 ? t[2] : 0
        return matMulVec(e, Vec3(x: x, y: y, z: z))
    }

    // MARK: SDF contour extraction

    struct SDLSegment {
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        var invLen2: Double
    }

    struct SDFShape {
        var segments: [SDLSegment]
        var halfWidth: Double
        var rx: Double
        var ry: Double
        var ellipseMix: Double
    }

    struct SDFTolerance {
        var deviation: Double
        var edge: Double
    }

    struct SDFGrid {
        var x0: Double
        var y0: Double
        var step: Double
        var nx: Int
        var ny: Int
    }

    struct SDFContext {
        var shape: SDFShape
        var tolerance: SDFTolerance
        var root: Double
        var reach: Double
        var grid: SDFGrid

        func field(_ x: Double, _ y: Double) -> Double {
            GrokFaceKit.sdfValue(shape, x, y)
        }
    }

    static func makeSDFShape(_ d: Descriptor) -> SDFShape {
        let rx = d.ovalX
        let ry = d.ovalY
        var mix = 0.0
        if rx > 1e-5 && ry > 1e-5 {
            if d.ovalMix > 1e-4 {
                mix = min(1, d.ovalMix)
            } else {
                mix = smoothstep(0, 0.08, min(rx, ry))
            }
        }
        var segs: [SDLSegment] = []
        if d.points.count > 1 {
            segs.reserveCapacity(d.points.count - 1)
            for i in 0..<(d.points.count - 1) {
                let c = d.points[i]
                let u = d.points[i + 1]
                let l = u.x - c.x
                let dd = u.y - c.y
                let f = l * l + dd * dd
                segs.append(SDLSegment(x: c.x, y: c.y, dx: l, dy: dd, invLen2: f > 0 ? 1 / f : 0))
            }
        }
        return SDFShape(
            segments: segs,
            halfWidth: d.wid > 0 ? d.wid : -1,
            rx: rx,
            ry: ry,
            ellipseMix: mix
        )
    }

    static func polylineDistance(_ segments: [SDLSegment], _ x: Double, _ y: Double) -> Double {
        var best = 1e6
        for s in segments {
            let px = x - s.x
            let py = y - s.y
            let u = (px * s.dx + py * s.dy) * s.invLen2
            let l = u < 0 ? 0 : (u > 1 ? 1 : u)
            let dx = px - s.dx * l
            let dy = py - s.dy * l
            let h = dx * dx + dy * dy
            if h < best { best = h }
        }
        return sqrt(best)
    }

    static func sdfValue(_ shape: SDFShape, _ x: Double, _ y: Double) -> Double {
        let r = polylineDistance(shape.segments, x, y) - shape.halfWidth
        if shape.ellipseMix == 0 { return r }
        let rx = shape.rx
        let ry = shape.ry
        if rx == 0 || ry == 0 { return r }
        let ox = x / rx
        let oy = y / ry
        let ellipse = (sqrt(ox * ox + oy * oy) - 1) * min(rx, ry)
        return r * (1 - shape.ellipseMix) + ellipse * shape.ellipseMix
    }

    static func contourPaths(descriptor: Descriptor, radius: Double) -> [[Vec2]] {
        let maxLevel = GrokFaceData.contourMaxLevel
        let level = min(maxLevel, max(0, Int(ceil(log2(max(radius, 1))))))
        let deviation = GrokFaceData.contourBaseDeviation / pow(2.0, Double(level))
        let shape = makeSDFShape(descriptor)
        return contourPaths(shape: shape, deviation: deviation)
    }

    static func contourPaths(shape: SDFShape, deviation: Double) -> [[Vec2]] {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        var minR = Double.infinity

        let halfWidth = shape.halfWidth
        if halfWidth > 0 && shape.ellipseMix < 1 && !shape.segments.isEmpty {
            for s in shape.segments {
                let pts = [(s.x, s.y), (s.x + s.dx, s.y + s.dy)]
                for (fx, fy) in pts {
                    minX = min(minX, fx - halfWidth)
                    minY = min(minY, fy - halfWidth)
                    maxX = max(maxX, fx + halfWidth)
                    maxY = max(maxY, fy + halfWidth)
                }
            }
            minR = halfWidth
        }
        if shape.ellipseMix > 0 {
            minX = min(minX, -shape.rx)
            minY = min(minY, -shape.ry)
            maxX = max(maxX, shape.rx)
            maxY = max(maxY, shape.ry)
            minR = min(minR, min(shape.rx, shape.ry))
        }
        if !(maxX > minX && maxY > minY) { return [] }

        let step = max(
            min(GrokFaceData.contourStepCap, minR / 3),
            max(maxX - minX, maxY - minY) / Double(GrokFaceData.contourGridCount)
        )
        if !(step > 0) || !step.isFinite { return [] }
        let grid = SDFGrid(
            x0: minX - 2 * step,
            y0: minY - 2 * step,
            step: step,
            nx: Int(ceil((maxX - minX) / step)) + 4,
            ny: Int(ceil((maxY - minY) / step)) + 4
        )
        let tolerance = SDFTolerance(deviation: deviation, edge: sqrt(4 * deviation))
        let ctx = SDFContext(
            shape: shape,
            tolerance: tolerance,
            root: deviation * 0.001,
            reach: step * hypot(Double(grid.nx), Double(grid.ny)),
            grid: grid
        )
        return marchingContours(ctx)
    }

    static func marchingContours(_ ctx: SDFContext) -> [[Vec2]] {
        let grid = ctx.grid
        let nx = grid.nx
        let ny = grid.ny
        let cols = nx + 1
        let rows = ny + 1
        let nodeCount = cols * rows
        var values = [Double](repeating: 0, count: nodeCount)
        var b = 0
        while b < rows {
            var v = 0
            while v < cols {
                values[b * cols + v] = ctx.field(grid.x0 + Double(v) * grid.step, grid.y0 + Double(b) * grid.step)
                v += 1
            }
            b += 1
        }

        let edgeCount = 2 * cols * (rows + 1)
        var links = [Int](repeating: -1, count: edgeCount)
        var edgeCache = [Vec2?](repeating: nil, count: edgeCount)

        func edgePoint(_ edgeId: Int) -> Vec2 {
            if let cached = edgeCache[edgeId] { return cached }
            let T = edgeId >> 1
            let A = (edgeId & 1) != 0 ? T + cols : T + 1
            let colT = T % cols
            let rowT = T / cols
            let colA = A % cols
            let rowA = A / cols
            let Fx = grid.x0 + Double(colT) * grid.step
            let Fy = grid.y0 + Double(rowT) * grid.step
            let Rx = grid.x0 + Double(colA) * grid.step
            let Ry = grid.y0 + Double(rowA) * grid.step
            let E = edgeRoot(ctx, a: Vec2(x: Fx, y: Fy), va: values[T], b: Vec2(x: Rx, y: Ry), vb: values[A])
            let point = Vec2(x: Fx + (Rx - Fx) * E, y: Fy + (Ry - Fy) * E)
            edgeCache[edgeId] = point
            return point
        }

        var corner = [0, 0, 0, 0]
        var edgeIds = [0, 4000, 0, 0]
        var insideStart = [false, false, false, false]
        var cellCases: [Int] = []
        var caseInside: [Bool] = []
        cellCases.reserveCapacity(4)
        caseInside.reserveCapacity(4)

        var row = 0
        while row < ny {
            var col = 0
            while col < nx {
                let T = row * cols + col
                corner[0] = T
                corner[1] = T + 1
                corner[2] = T + 1 + cols
                corner[3] = T + cols
                edgeIds[0] = 2 * T
                edgeIds[1] = 2 * (T + 1) + 1
                edgeIds[2] = 2 * (T + cols)
                edgeIds[3] = 2 * T + 1
                cellCases.removeAll(keepingCapacity: true)
                caseInside.removeAll(keepingCapacity: true)
                for A in 0..<4 {
                    let F = values[corner[A]] < 0
                    let N = values[corner[(A + 1) & 3]] < 0
                    if F != N {
                        cellCases.append(edgeIds[A])
                        caseInside.append(F)
                    }
                }
                if cellCases.count == 2 {
                    let A = caseInside[0] ? 0 : 1
                    links[cellCases[A]] = cellCases[1 - A]
                } else if cellCases.count == 4 {
                    let centerVal = ctx.field(
                        grid.x0 + (Double(col) + 0.5) * grid.step,
                        grid.y0 + (Double(row) + 0.5) * grid.step
                    )
                    let A = centerVal < 0
                    for F in 0..<4 where caseInside[F] {
                        links[cellCases[F]] = cellCases[(F + (A ? 1 : 3)) & 3]
                    }
                }
                col += 1
            }
            row += 1
        }

        var used = [Bool](repeating: false, count: edgeCount)
        var rings: [[Vec2]] = []
        var startEdge = 0
        while startEdge < edgeCount {
            if links[startEdge] >= 0 && !used[startEdge] {
                var ring: [Vec2] = []
                var T = startEdge
                while T >= 0 && !used[T] {
                    used[T] = true
                    ring.append(edgePoint(T))
                    T = links[T]
                }
                if T == startEdge {
                    let subdivided = subdivideRing(ctx, ring)
                    let simplified = simplifyRing(subdivided, tolerance: ctx.tolerance)
                    if simplified.count >= 3 {
                        rings.append(simplified)
                    }
                }
            }
            startEdge += 1
        }
        return rings
    }

    static func edgeRoot(_ ctx: SDFContext, a: Vec2, va: Double, b: Vec2, vb: Double) -> Double {
        var aa = 0.0
        var c = va
        var u = 1.0
        var l = vb
        var d = 0
        var f = 0.0
        for _ in 0..<60 {
            let denom = l - c
            if abs(denom) < 1e-300 { break }
            f = (aa * l - u * c) / denom
            let p = ctx.field(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)
            if abs(p) <= ctx.root || u - aa <= 1e-15 { break }
            if (p < 0) == (l < 0) {
                u = f
                l = p
                if d == -1 { c /= 2 }
                d = -1
            } else {
                aa = f
                c = p
                if d == 1 { l /= 2 }
                d = 1
            }
        }
        return f
    }

    static func subdivideRing(_ ctx: SDFContext, _ ring: [Vec2]) -> [Vec2] {
        var out: [Vec2] = []
        if ring.isEmpty { return out }
        out.reserveCapacity(ring.count * 2)
        for r in 0..<ring.count {
            let o = ring[r]
            let s = ring[(r + 1) % ring.count]
            if o.x == s.x && o.y == s.y { continue }
            out.append(o)
            refineSegment(ctx, o, s, 0, &out)
        }
        return out
    }

    static func refineSegment(_ ctx: SDFContext, _ t: Vec2, _ n: Vec2, _ depth: Int, _ out: inout [Vec2]) {
        if out.count >= 20000 { return }
        let sx = n.x - t.x
        let sy = n.y - t.y
        let len = sqrt(sx * sx + sy * sy)
        if len == 0 || depth >= 24 { return }
        let cx = (t.x + n.x) / 2
        let cy = (t.y + n.y) / 2
        let value = ctx.field(cx, cy)
        if !value.isFinite { return }
        let d = value > 0 ? 1.0 : -1.0
        let fx = -sy / len * d
        let fy = sx / len * d
        guard let p = normalMarch(ctx, x: cx, y: cy, value: value, nx: fx, ny: fy) else { return }
        if p <= ctx.tolerance.deviation / 2 && len <= ctx.tolerance.edge { return }
        let g: Vec2
        if value > 0 {
            g = curvatureRefine(ctx, x: cx, y: cy, value: value, nx: fx, ny: fy, p: p)
        } else {
            g = Vec2(x: cx + fx * p, y: cy + fy * p)
        }
        refineSegment(ctx, t, g, depth + 1, &out)
        out.append(g)
        refineSegment(ctx, g, n, depth + 1, &out)
    }

    static func curvatureRefine(_ ctx: SDFContext, x: Double, y: Double, value: Double, nx: Double, ny: Double, p: Double) -> Vec2 {
        let fallback = Vec2(x: x + nx * p, y: y + ny * p)
        let c = p * 0.001
        let u = ctx.field(x + c, y) - ctx.field(x - c, y)
        let l = ctx.field(x, y + c) - ctx.field(x, y - c)
        let d = sqrt(u * u + l * l)
        if d == 0 { return fallback }
        let f = u * ny - l * nx < 0 ? -1.0 : 1.0
        let hx = -l / d * f
        let hy = u / d * f
        if hx * nx + hy * ny < curveCurvatureGuard { return fallback }
        guard let g = normalMarch(ctx, x: x, y: y, value: value, nx: hx, ny: hy) else { return fallback }
        if g * (hx * nx + hy * ny) <= p { return fallback }
        return Vec2(x: x + hx * g, y: y + hy * g)
    }

    static func normalMarch(_ ctx: SDFContext, x: Double, y: Double, value: Double, nx: Double, ny: Double) -> Double? {
        if value == 0 { return 0 }
        var i = 0.0
        var a = value
        for _ in 0..<256 {
            let u = i + max(abs(a), ctx.root)
            if u > ctx.reach { return nil }
            let px = x + nx * u
            let py = y + ny * u
            let f = ctx.field(px, py)
            if (f < 0) != (value < 0) {
                let first = Vec2(x: x + nx * i, y: y + ny * i)
                let second = Vec2(x: px, y: py)
                let root = edgeRoot(ctx, a: first, va: a, b: second, vb: f)
                return i + (u - i) * root
            }
            i = u
            a = f
        }
        return nil
    }

    static func simplifyRing(_ ring: [Vec2], tolerance: SDFTolerance) -> [Vec2] {
        let n = ring.count
        if n < 4 { return ring }
        var mark = [Bool](repeating: false, count: n)
        var farthest = 0
        var best = -1.0
        for a in 1..<n {
            let c = dist2(ring[0], ring[a])
            if c > best {
                best = c
                farthest = a
            }
        }
        mark[0] = true
        mark[farthest] = true

        func recurse(_ a: Int, _ c: Int) {
            if c - a < 2 { return }
            let u = ring[a]
            let l = ring[c % n]
            var d = -1.0
            var f = a
            if a + 1 < c {
                for p in (a + 1)..<c {
                    let g = pointSegmentDistance(ring[p], u, l)
                    if g > d {
                        d = g
                        f = p
                    }
                }
            }
            let h = d > tolerance.deviation / 2
            if !h && sqrt(dist2(u, l)) <= tolerance.edge { return }
            if !h {
                f = (a + c) >> 1
            }
            mark[f] = true
            recurse(a, f)
            recurse(f, c)
        }
        recurse(0, farthest)
        recurse(farthest, n)
        var out: [Vec2] = []
        out.reserveCapacity(n)
        for i in 0..<n where mark[i] {
            out.append(ring[i])
        }
        return out
    }

    // MARK: Spherical eye projection (ST / RM)

    struct SurfacePath {
        var segments: [ArcSeg]
    }

    static func sphericalPaths(
        descriptor: Descriptor,
        basis: Basis,
        mirror: Bool,
        rotation: Mat3,
        radius: Double,
        layout: EyeLayout
    ) -> [SurfacePath] {
        let contours = contourPaths(descriptor: descriptor, radius: radius * max(1, descriptor.lidY))
        if contours.isEmpty { return [] }
        let m = matMulVec(rotation, basis.M)
        let cAxis = matMulVec(rotation, basis.C)
        let tAxis = matMulVec(rotation, basis.T)
        let horizonStart = atan2(m.y, m.x)
        let cosTilt = cos(descriptor.tilt)
        let sinTilt = sin(descriptor.tilt)

        let centerX = descriptor.offX * layout.gapScale + eyeCenterTangent * (layout.gapScale - 1)
        let centerY = -sin(layout.shiftY) + descriptor.offY * layout.scaleY

        var result: [SurfacePath] = []
        for contour in contours {
            var pts3: [Vec3] = []
            pts3.reserveCapacity(contour.count)
            for pt in contour {
                let w = pt.y * descriptor.lidY
                let lx = cosTilt * pt.x + sinTilt * w
                let ly = -sinTilt * pt.x + cosTilt * w
                let S = centerX + layout.scaleX * lx
                let B = centerY + layout.scaleY * ly
                let v = sqrt(S * S + B * B)
                let Tf = v > 1e-12 ? sin(v) / v : 1
                let A = cos(v)
                pts3.append(Vec3(
                    x: A * m.x + Tf * (S * cAxis.x + B * tAxis.x),
                    y: A * m.y + Tf * (S * cAxis.y + B * tAxis.y),
                    z: A * m.z + Tf * (S * cAxis.z + B * tAxis.z)
                ))
            }
            if mirror {
                pts3.reverse()
            }
            if let path = clipFrontHemisphere(pts3, horizonStart: horizonStart) {
                result.append(SurfacePath(segments: path))
            }
        }
        return result
    }

    static func horizonIntersection(_ e: Vec3, _ t: Vec3) -> Vec2 {
        let denom = e.z - t.z
        let n = denom == 0 ? 0 : e.z / denom
        let x = e.x + (t.x - e.x) * n
        let y = e.y + (t.y - e.y) * n
        let s = sqrt(x * x + y * y)
        if s == 0 { return Vec2(x: 1, y: 0) }
        return Vec2(x: x / s, y: y / s)
    }

    static func wrappedPi(_ e: Double) -> Double {
        var n = e.truncatingRemainder(dividingBy: twoPi)
        if n < 0 { n += twoPi }
        return n
    }

    static func wrappedPiCentered(_ e: Double) -> Double {
        e - twoPi * floor(e / twoPi + 0.5)
    }

    static func horizonArc(from e: Vec2, to t: Vec2, start: Double) -> ArcSeg {
        let r = wrappedPiCentered(atan2(t.y, t.x) - start) - wrappedPiCentered(atan2(e.y, e.x) - start)
        return ArcSeg.arc(to: t, radii: Vec2(x: 1, y: 1), sweep: r)
    }

    /// Official `RM`: clip a closed polygon against the front hemisphere z > 0.
    /// Returns nil if the polygon is empty or entirely on/behind the horizon.
    static func clipFrontHemisphere(_ points: [Vec3], horizonStart: Double) -> [ArcSeg]? {
        let n = points.count
        if n == 0 { return nil }
        var r = -1
        var a = 0
        while a < n && r < 0 {
            if points[a].z <= 0 && points[(a + 1) % n].z > 0 {
                r = a
            }
            a += 1
        }
        if r < 0 {
            if points[0].z <= 0 { return nil }
            return points.map { ArcSeg.line(to: Vec2(x: $0.x, y: $0.y)) }
        }
        var out: [ArcSeg] = []
        var start = Vec2(x: 1, y: 0)
        var lastIntersection: Vec2? = nil
        var hasStart = false
        for a in 0..<n {
            let c = points[(r + a) % n]
            let u = points[(r + a + 1) % n]
            let l = c.z > 0
            let d = u.z > 0
            if l && d {
                out.append(.line(to: Vec2(x: u.x, y: u.y)))
            } else if l {
                let i = horizonIntersection(c, u)
                lastIntersection = i
                out.append(.line(to: i))
            } else if d {
                let f = horizonIntersection(c, u)
                if !hasStart {
                    start = f
                    hasStart = true
                } else if let i = lastIntersection {
                    out.append(horizonArc(from: i, to: f, start: horizonStart))
                }
                out.append(.line(to: Vec2(x: u.x, y: u.y)))
            }
        }
        if let i = lastIntersection {
            out.append(horizonArc(from: i, to: start, start: horizonStart))
        }
        return out
    }

    // MARK: Squash clipping ($M)

    struct ClipPiece {
        var from: Vec2
        var segment: ArcSeg
        var sweep: Double
        var isInside: Bool
    }

    static func segmentEllipseRoots(_ e: Vec2, _ t: Vec2, _ invX: Double, _ invY: Double) -> [Double] {
        let o = t.x - e.x
        let s = t.y - e.y
        let i = invX * o * o + invY * s * s
        let a = invX * e.x * o + invY * e.y * s
        let c = invX * e.x * e.x + invY * e.y * e.y - 1
        let u = a * a - i * c
        if i == 0 || u <= 0 { return [] }
        let l = sqrt(u)
        let d = -(a + (a < 0 ? -l : l))
        var roots: [Double] = []
        if i != 0 {
            roots.append(d / i)
        }
        if d != 0 && abs(d) > 1e-300 {
            roots.append(c / d)
        }
        return roots.filter { $0 > 0 && $0 < 1 }.sorted()
    }

    static func arcEllipseRoots(circleRadius e: Double, start t: Double, sweep n: Double, invX: Double, invY: Double) -> [Double] {
        if invX == invY || n == 0 { return [] }
        let s = (1 / (e * e) - invY) / (invX - invY)
        if !(s > 0 && s < 1) { return [] }
        let i = acos(sqrt(s))
        var out: [Double] = []
        for c in [i, -i, Double.pi - i, Double.pi + i] {
            let l = (n > 0 ? positiveMod(c - t) : positiveMod(t - c)) / abs(n)
            if l > 0 && l < 1 {
                out.append(l)
            }
        }
        return out.sorted()
    }

    static func positiveMod(_ e: Double) -> Double {
        let t = e.truncatingRemainder(dividingBy: twoPi)
        return t < 0 ? t + twoPi : t
    }

    static func ellipseOutline(_ radii: Vec2, sweepSign: Double) -> [ArcSeg] {
        let s = sweepSign * Double.pi
        return [
            ArcSeg.arc(to: Vec2(x: -radii.x, y: 0), radii: radii, sweep: s),
            ArcSeg.arc(to: Vec2(x: radii.x, y: 0), radii: radii, sweep: s)
        ]
    }

    static func splitPathByEllipse(_ path: [ArcSeg], _ radii: Vec2) -> [ClipPiece] {
        let invX = 1 / (radii.x * radii.x)
        let invY = 1 / (radii.y * radii.y)
        func outside(_ p: Vec2) -> Double {
            invX * p.x * p.x + invY * p.y * p.y - 1
        }
        var pieces: [ClipPiece] = []
        guard let lastSeg = path.last else { return pieces }
        var from = lastSeg.to
        for seg in path {
            if seg.kind == .line {
                let roots = segmentEllipseRoots(from, seg.to, invX, invY)
                var u = from
                let count = roots.count
                for l in 0...count {
                    let d = l == 0 ? 0 : roots[l - 1]
                    let f = l == count ? 1 : roots[l]
                    let h = l == count ? seg.to : Vec2(x: from.x + (seg.to.x - from.x) * f, y: from.y + (seg.to.y - from.y) * f)
                    let mid = Vec2(x: from.x + (seg.to.x - from.x) * (d + f) / 2, y: from.y + (seg.to.y - from.y) * (d + f) / 2)
                    let sweep = atan2(u.x * h.y - u.y * h.x, u.x * h.x + u.y * h.y)
                    pieces.append(ClipPiece(
                        from: u,
                        segment: ArcSeg.line(to: h),
                        sweep: sweep,
                        isInside: outside(mid) < 0
                    ))
                    u = h
                }
            } else {
                let c = seg.radii.x
                let startAngle = atan2(from.y, from.x)
                let roots = arcEllipseRoots(circleRadius: c, start: startAngle, sweep: seg.sweep, invX: invX, invY: invY)
                var d = from
                let count = roots.count
                for f in 0...count {
                    let h = f == 0 ? 0 : roots[f - 1]
                    let p = f == count ? 1 : roots[f]
                    let g = startAngle + seg.sweep * p
                    let m = f == count ? seg.to : Vec2(x: c * cos(g), y: c * sin(g))
                    let y = startAngle + seg.sweep * (h + p) / 2
                    let w = seg.sweep * (p - h)
                    let mid = Vec2(x: c * cos(y), y: c * sin(y))
                    pieces.append(ClipPiece(
                        from: d,
                        segment: ArcSeg.arc(to: m, radii: seg.radii, sweep: w),
                        sweep: w,
                        isInside: outside(mid) < 0
                    ))
                    d = m
                }
            }
            from = seg.to
        }
        return pieces
    }

    /// Official `$M`: keep the part of a path loop inside the body ellipse and
    /// connect the outside gaps with ellipse arcs. Returns nil if the loop is
    /// completely outside and does not enclose the ellipse.
    static func clipPathToEllipse(_ path: [ArcSeg], radii: Vec2) -> [ArcSeg]? {
        let pieces = splitPathByEllipse(path, radii)
        let r = pieces.count
        if r == 0 { return path }
        if pieces.allSatisfy({ $0.isInside }) { return path }
        var o = -1
        for c in 0..<r {
            if pieces[c].isInside && !pieces[(c + r - 1) % r].isInside {
                o = c
                break
            }
        }
        if o < 0 {
            let total = pieces.reduce(0) { $0 + $1.sweep }
            if abs(total) > Double.pi {
                return ellipseOutline(radii, sweepSign: total < 0 ? -1 : (total > 0 ? 1 : 0))
            }
            return nil
        }
        var out: [ArcSeg] = []
        var outsideStart: Vec2? = nil
        var arcSweep = 0.0
        for c in 0..<r {
            let u = pieces[(o + c) % r]
            if u.isInside {
                if outsideStart != nil {
                    out.append(ArcSeg.arc(to: u.from, radii: radii, sweep: arcSweep))
                }
                outsideStart = nil
                out.append(u.segment)
            } else {
                if outsideStart == nil {
                    outsideStart = u.from
                    arcSweep = 0
                }
                arcSweep += u.sweep
            }
        }
        if outsideStart != nil {
            out.append(ArcSeg.arc(to: pieces[o].from, radii: radii, sweep: arcSweep))
        }
        return out
    }

    // MARK: Path flattening / projection

    static func ellipsePoint(_ radii: Vec2, _ angle: Double) -> Vec2 {
        let c = cos(angle)
        let s = sin(angle)
        let rx = radii.x
        let ry = radii.y
        if rx == 0 || ry == 0 { return Vec2(x: 0, y: 0) }
        let denom = sqrt(c * c / (rx * rx) + s * s / (ry * ry))
        let o = denom != 0 ? 1 / denom : 0
        return Vec2(x: o * c, y: o * s)
    }

    /// Flattens a path of lines/arcs into a dense polygon in unit-sphere
    /// coordinates. Starts at the last segment's `to` (like official `ha`) and
    /// drops the duplicated closing point. Arc step = π/48.
    static func flattenPath(_ path: [ArcSeg]) -> [Vec2] {
        guard let last = path.last else { return [] }
        var start = last.to
        var pts: [Vec2] = [start]
        var current = start
        for seg in path {
            switch seg.kind {
            case .line:
                current = seg.to
                pts.append(current)
            case .arc:
                let angle = atan2(current.y, current.x)
                let steps = max(1, Int(ceil(abs(seg.sweep) / arcStep)))
                if steps > 1 {
                    for i in 1..<steps {
                        let a = angle + seg.sweep * Double(i) / Double(steps)
                        pts.append(ellipsePoint(seg.radii, a))
                    }
                }
                current = seg.to
                pts.append(current)
            }
        }
        if pts.count > 1, let f = pts.first, let l = pts.last, hypot(f.x - l.x, f.y - l.y) < 1e-9 {
            pts.removeLast()
        }
        // collapse exact consecutive duplicates (marching squares can repeat a
        // closing vertex); keeps polygon winding intact.
        if pts.count > 2 {
            var dedup: [Vec2] = []
            dedup.reserveCapacity(pts.count)
            for p in pts {
                if let prev = dedup.last, abs(prev.x - p.x) < 1e-12, abs(prev.y - p.y) < 1e-12 {
                    continue
                }
                dedup.append(p)
            }
            if let f = dedup.first, let l = dedup.last, hypot(f.x - l.x, f.y - l.y) < 1e-9 {
                dedup.removeLast()
            }
            pts = dedup
        }
        return pts
    }

    static func renderLoops(
        descriptors: [Descriptor],
        layout: EyeLayout,
        rotation: Mat3,
        radius: Double,
        squash: Vec2,
        center: Vec2,
        projectionScale: Double
    ) -> [[GrokFacePoint]] {
        var polygons: [[GrokFacePoint]] = []
        let clipped = squash.x < 1 || squash.y < 1
        let bases = GrokFaceData.eyeBasis
        let mirrors = GrokFaceData.eyeMirror
        for (idx, descriptor) in descriptors.enumerated() {
            let basis = bases.isEmpty ? Basis(M: [0, 0, 1], T: [0, 1, 0], C: [1, 0, 0]) : bases[min(idx, bases.count - 1)]
            let mirror = mirrors.isEmpty ? false : mirrors[min(idx, mirrors.count - 1)]
            let paths = sphericalPaths(
                descriptor: descriptor,
                basis: basis,
                mirror: mirror,
                rotation: rotation,
                radius: radius,
                layout: layout
            )
            for path in paths {
                let finalPath: [ArcSeg]
                if clipped {
                    guard let c = clipPathToEllipse(path.segments, radii: squash) else { continue }
                    finalPath = c
                } else {
                    finalPath = path.segments
                }
                let flat = flattenPath(finalPath)
                if flat.count >= 3 {
                    polygons.append(flat.map { p in
                        GrokFacePoint(x: center.x + p.x * projectionScale, y: center.y - p.y * projectionScale)
                    })
                }
            }
        }
        return polygons
    }

    // MARK: Small math helpers

    static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, x))
    }

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    static func smoothstep(_ e: Double) -> Double {
        let t = clamp(e, 0, 1)
        return t * t * (3 - 2 * t)
    }

    static func smoothstep(_ e: Double, _ t: Double, _ n: Double) -> Double {
        smoothstep((n - e) / (t - e))
    }

    static func cubic(_ e: Double, _ t: Double, _ n: Double) -> Double {
        let r = 1 - e
        return 3 * r * r * e * t + 3 * r * e * e * n + e * e * e
    }

    static func cubicDerivative(_ e: Double, _ t: Double, _ n: Double) -> Double {
        let r = 1 - e
        return 3 * r * r * t + 6 * r * e * (n - t) + 3 * e * e * (1 - n)
    }

    /// Official `Qa`: cubic-bezier ease with Newton solve of x, then y.
    static func bezierEase(_ e: Double, _ c: [Double]) -> Double {
        guard c.count >= 4 else { return e }
        let x1 = c[0]
        let y1 = c[1]
        let x2 = c[2]
        let y2 = c[3]
        var i = e
        for _ in 0..<8 {
            let cv = cubic(i, x1, x2) - e
            let u = cubicDerivative(i, x1, x2)
            if abs(cv) < 1e-6 || abs(u) < 1e-6 { break }
            i = clamp(i - cv / u, 0, 1)
        }
        return cubic(i, y1, y2)
    }

    static func dist2(_ a: Vec2, _ b: Vec2) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        return dx * dx + dy * dy
    }

    static func pointSegmentDistance(_ e: Vec2, _ t: Vec2, _ n: Vec2) -> Double {
        let r = n.x - t.x
        let o = n.y - t.y
        let s = e.x - t.x
        let i = e.y - t.y
        let a = r * r + o * o
        let c = a > 0 ? clamp((s * r + i * o) / a, 0, 1) : 0
        let u = s - r * c
        let l = i - o * c
        return sqrt(u * u + l * l)
    }
}

// MARK: - GrokFaceState methods

public extension GrokFaceState {
    /// Resets to a settled expression (default neutral).
    mutating func reset(at time: Double = 0, expression: String = "neutral") {
        GrokFaceKit.resetState(&self, at: time, expression: expression)
    }

    /// Starts an expression transition at absolute clip time `time`.
    /// `throughBlink: true` uses the official .35s lid morph when neither the
    /// current nor the target expression is blink-blocking; otherwise a .28s
    /// descriptor morph is used. Interrupting an active transition morphs from
    /// the currently sampled shape. Already-settled same expression is a no-op.
    mutating func setExpression(_ name: String, throughBlink: Bool = false, at time: Double) {
        let target = GrokFaceKit.canonicalExpression(name)
        GrokFaceKit.beginSetExpression(&self, target: target, throughBlink: throughBlink, at: time)
    }

    /// Starts a .26s blink at absolute clip time `time` (ignored while another
    /// transition is active, like the official createFace).
    mutating func blink(at time: Double) {
        GrokFaceKit.beginBlink(&self, at: time)
    }

    /// Advances/settles the state to absolute clip time `time`. `poseLids` is
    /// the clip's raw lid track value (0...1) at that time and updates the
    /// official lid-suppression latch; default 0.
    mutating func advance(to time: Double, poseLids: Double = 0) {
        GrokFaceKit.advanceState(&self, to: time, poseLids: poseLids)
    }

    /// Pure sampler: current morphing eye descriptor pair at `time`.
    func eyes(at time: Double) -> [GrokFaceKit.Descriptor] {
        GrokFaceKit.sampleEyes(settled: settledEyes, transition: transition, at: time)
    }

    /// Pure sampler: current morphing eye loops rendered to canvas polygons at
    /// `time`, already projected and clipped to the squashed body ellipse.
    func eyeLoops(at time: Double, parameters: GrokFaceKit.Parameters = GrokFaceKit.Parameters()) -> [[GrokFacePoint]] {
        GrokFaceKit.eyeLoops(state: self, at: time, parameters: parameters)
    }

    /// Pure sampler: current inspecting weight (0...1).
    func inspectWeight(at time: Double) -> Double {
        GrokFaceKit.sampleInspectWeight(settled: settledInspectWeight, transition: transition, at: time)
    }

    /// Pure sampler: active blink amount (0...1), or nil when no blink is active.
    func blinkAmount(at time: Double) -> Double? {
        GrokFaceKit.sampleBlinkAmount(transition: transition, at: time)
    }

    /// True while an expression morph or lid morph is in progress at `time`.
    func isMorphing(at time: Double) -> Bool {
        GrokFaceKit.isMorphing(transition: transition, at: time)
    }

    /// Official pose lid suppression: 0 while suppressed (blink-blocking / oval
    /// expressions, active morphs, or the latch until the track returns to 0).
    func effectivePoseLids(raw: Double, at time: Double) -> Double {
        if lidsSuppressed || !GrokFaceKit.allowsPoseLids(name: expressionName) || isMorphing(at: time) {
            return 0
        }
        return GrokFaceKit.clamp(raw, 0, 1)
    }

    /// True when the current expression accepts pose lid squeezes (not
    /// blink-blocking and not an oval expression such as calm).
    var allowsPoseLids: Bool {
        GrokFaceKit.allowsPoseLids(name: expressionName)
    }
}
