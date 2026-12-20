import Foundation

// MARK: - Flat Greek Avatar Model (shared contract)
//
// A pure, flat, Bloub-style vector avatar system for Greek gods.
// Coordinates used by shapes/anchors/poses are in "body units" with
// +x right and +y up, origin at the body centre. The body radius is 1.
// `FlatGreekEngine` projects everything to a 512x512 design canvas with
// +y down, body centre at (256, 278).
//
// No hands, no weapons. Accessories are accent/ink parts that sit deeply
// embedded in the body silhouette. Eyes are solid ivory shapes with the
// official Grok rest gaze (tilted up-right).

// MARK: - Basics

public struct FlatGreekPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = FlatGreekPoint(x: 0, y: 0)

    public static func + (lhs: FlatGreekPoint, rhs: FlatGreekPoint) -> FlatGreekPoint {
        FlatGreekPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: FlatGreekPoint, rhs: FlatGreekPoint) -> FlatGreekPoint {
        FlatGreekPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: FlatGreekPoint, rhs: Double) -> FlatGreekPoint {
        FlatGreekPoint(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    public var length: Double {
        (x * x + y * y).squareRoot()
    }
}

public struct FlatGreekRect: Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public static let zero = FlatGreekRect(minX: 0, minY: 0, maxX: 0, maxY: 0)

    public init?(points: [FlatGreekPoint]) {
        guard let first = points.first else { return nil }
        var loX = first.x
        var loY = first.y
        var hiX = first.x
        var hiY = first.y
        for index in 1..<points.count {
            let p = points[index]
            loX = min(loX, p.x)
            loY = min(loY, p.y)
            hiX = max(hiX, p.x)
            hiY = max(hiY, p.y)
        }
        self.init(minX: loX, minY: loY, maxX: hiX, maxY: hiY)
    }

    public init?(polygons: [[FlatGreekPoint]]) {
        var result: FlatGreekRect?
        for polygon in polygons {
            guard let box = FlatGreekRect(points: polygon) else { continue }
            if var current = result {
                current.include(box)
                result = current
            } else {
                result = box
            }
        }
        guard let result else { return nil }
        self = result
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var center: FlatGreekPoint {
        FlatGreekPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
    }

    public var isFinite: Bool {
        minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite
    }

    public mutating func include(_ point: FlatGreekPoint) {
        minX = min(minX, point.x)
        minY = min(minY, point.y)
        maxX = max(maxX, point.x)
        maxY = max(maxY, point.y)
    }

    public mutating func include(_ other: FlatGreekRect) {
        minX = min(minX, other.minX)
        minY = min(minY, other.minY)
        maxX = max(maxX, other.maxX)
        maxY = max(maxY, other.maxY)
    }
}

/// sRGB components in 0...1.
public struct FlatGreekRGB: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
    }
}

public struct FlatGreekPalette: Equatable, Sendable {
    public var body: FlatGreekRGB
    public var accent: FlatGreekRGB
    public var ink: FlatGreekRGB
    public var ivory: FlatGreekRGB

    public static let defaultIvory = FlatGreekRGB(hex: 0xF7F2E8)

    public init(
        body: FlatGreekRGB,
        accent: FlatGreekRGB,
        ink: FlatGreekRGB,
        ivory: FlatGreekRGB = FlatGreekPalette.defaultIvory
    ) {
        self.body = body
        self.accent = accent
        self.ink = ink
        self.ivory = ivory
    }
}

// MARK: - Gods

public enum FlatGreekGod: String, CaseIterable, Identifiable, Sendable {
    case zeus, hera, poseidon, demeter, athena, apollo, artemis, ares
    case aphrodite, hephaestus, hermes, dionysus, hades, persephone, hestia

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zeus: return "Zeus"
        case .hera: return "Hera"
        case .poseidon: return "Poseidon"
        case .demeter: return "Demeter"
        case .athena: return "Athena"
        case .apollo: return "Apollo"
        case .artemis: return "Artemis"
        case .ares: return "Ares"
        case .aphrodite: return "Aphrodite"
        case .hephaestus: return "Hephaestus"
        case .hermes: return "Hermes"
        case .dionysus: return "Dionysus"
        case .hades: return "Hades"
        case .persephone: return "Persephone"
        case .hestia: return "Hestia"
        }
    }

    public var title: String {
        switch self {
        case .zeus: return "King of Olympus"
        case .hera: return "Queen of Olympus"
        case .poseidon: return "Lord of the Seas"
        case .demeter: return "Bringer of Harvest"
        case .athena: return "Goddess of Wisdom"
        case .apollo: return "Lord of the Sun"
        case .artemis: return "Goddess of the Hunt"
        case .ares: return "God of War"
        case .aphrodite: return "Goddess of Love"
        case .hephaestus: return "Master of the Forge"
        case .hermes: return "Messenger of the Gods"
        case .dionysus: return "God of the Vine"
        case .hades: return "Keeper of the Underworld"
        case .persephone: return "Queen of the Spring"
        case .hestia: return "Keeper of the Hearth"
        }
    }

    public var iconToken: String { "greek:\(rawValue)" }

    /// Parses `greek:<god>` (case-insensitive, whitespace tolerant).
    public static func parse(icon: String) -> FlatGreekGod? {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("greek:") else { return nil }
        let name = String(trimmed.dropFirst("greek:".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FlatGreekGod(rawValue: name)
    }
}

// MARK: - Expression & state

public enum FlatGreekExpression: String, CaseIterable, Sendable {
    case neutral, attentive, surprised, excited, happy, laughing, angry, sad
    case scared, wary, confused, curious, proud, shy, unimpressed, sleepy
}

public enum FlatGreekState: String, CaseIterable, Sendable {
    case idle, thinking, working, streaming, waiting, happy, celebrate
    case sleeping, wink, curious, surprised, confused, sad

    /// Maps a `SoulActivityCenter` raw kind (e.g. "thinking", "streaming",
    /// "finished", "blocked") to one of the 13 Bloub states.
    public static func activity(_ raw: String) -> FlatGreekState {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sleeping", "sleepy", "sleep": return .sleeping
        case "waiting", "blocked", "queued": return .waiting
        case "failed", "error": return .sad
        case "finished", "done", "happy": return .happy
        case "wave", "celebrate": return .celebrate
        case "streaming", "uploading": return .streaming
        case "working", "coding", "writing", "running", "controlling",
             "computing", "reading", "searching":
            return raw.lowercased() == "searching" ? .thinking : .working
        case "thinking", "planning", "inspecting", "downloading":
            return .thinking
        case "surprised": return .surprised
        case "confused": return .confused
        case "curious": return .curious
        default: return .idle
        }
    }
}

// MARK: - Vector shapes (local coordinates, body units, +y up)

public enum FlatGreekShape: Equatable, Sendable {
    /// A simple closed polygon (at least 3 points).
    case polygon([FlatGreekPoint])
    /// Axis-aligned ellipse: `radii.x` horizontal, `radii.y` vertical.
    case ellipse(center: FlatGreekPoint, radii: FlatGreekPoint)
    /// Thick line with round caps.
    case capsule(a: FlatGreekPoint, b: FlatGreekPoint, radius: Double)
    /// Ring/donut outline (e.g. wreath, halo, trim).
    case ring(center: FlatGreekPoint, radius: Double, thickness: Double)
    /// Crescent moon: outer circle minus a shifted inner circle.
    /// `offset` points from the outer circle's centre to the bite circle's
    /// centre; `biteRadius` is the bite circle radius (must be < radius).
    case crescent(center: FlatGreekPoint, radius: Double, offset: FlatGreekPoint, biteRadius: Double)
}

public struct FlatGreekAnchor: Equatable, Sendable {
    /// Polar angle on the body contour in model space: 90 = top, 0 = right.
    public var angleDegrees: Double
    /// 0 = body centre, 1 = rest contour, >1 floats outside, <1 embeds.
    public var radial: Double
    /// Additional offset in body units, applied before the body transform.
    public var offset: FlatGreekPoint

    public init(angleDegrees: Double = 90, radial: Double = 1, offset: FlatGreekPoint = .zero) {
        self.angleDegrees = angleDegrees
        self.radial = radial
        self.offset = offset
    }
}

public enum FlatGreekPartLayer: String, Equatable, Sendable {
    case back, body, front
}

public enum FlatGreekInk: String, Equatable, Sendable {
    case accent, ink, ivory
}

public struct FlatGreekPart: Equatable, Sendable {
    public var name: String
    public var layer: FlatGreekPartLayer
    public var ink: FlatGreekInk
    public var anchor: FlatGreekAnchor
    public var shapes: [FlatGreekShape]
    /// Rotation around the anchor (degrees, CCW in +y-up model space).
    public var rotationDegrees: Double

    public init(
        name: String,
        layer: FlatGreekPartLayer = .front,
        ink: FlatGreekInk = .accent,
        anchor: FlatGreekAnchor = FlatGreekAnchor(),
        shapes: [FlatGreekShape],
        rotationDegrees: Double = 0
    ) {
        self.name = name
        self.layer = layer
        self.ink = ink
        self.anchor = anchor
        self.shapes = shapes
        self.rotationDegrees = rotationDegrees
    }
}

/// Radial harmonic: `r(θ) = 1 + amplitude * cos(frequency * θ - phase)`.
/// The rest contour multiplies this by `spec.radius` in design units.
public struct FlatGreekHarmonic: Equatable, Sendable {
    /// Integer frequency >= 2.
    public var frequency: Int
    public var amplitude: Double
    public var phase: Double

    public init(frequency: Int, amplitude: Double, phase: Double = 0) {
        self.frequency = frequency
        self.amplitude = amplitude
        self.phase = phase
    }
}

public struct FlatGreekEyeSpec: Equatable, Sendable {
    /// Centre of the eye pair in body units (+x right, +y up).
    public var center: FlatGreekPoint
    /// Centre-to-centre distance between the two eyes, in body units.
    public var gap: Double
    /// Full width / height of a neutral eye, in body units.
    public var size: FlatGreekPoint
    /// Rest tilt of the eye axis: +24° = right eye raised (official Grok gaze).
    public var tiltDegrees: Double

    public init(
        center: FlatGreekPoint = FlatGreekPoint(x: 0.14, y: 0.10),
        gap: Double = 0.42,
        size: FlatGreekPoint = FlatGreekPoint(x: 0.21, y: 0.46),
        tiltDegrees: Double = 24
    ) {
        self.center = center
        self.gap = gap
        self.size = size
        self.tiltDegrees = tiltDegrees
    }
}

/// One block of the idle `cycle` list: play `state` for `duration` seconds.
public struct FlatGreekBlock: Equatable, Sendable {
    public var state: FlatGreekState
    public var duration: Double

    public init(state: FlatGreekState, duration: Double) {
        self.state = state
        self.duration = duration
    }
}

public struct FlatGreekSpec: Equatable, Sendable {
    public var god: FlatGreekGod
    public var palette: FlatGreekPalette
    /// Rest body radius in design units (512 canvas).
    public var radius: Double
    public var harmonics: [FlatGreekHarmonic]
    /// Wobble amount multiplier: 1 = standard, 0 = rigid.
    public var wobble: Double
    public var parts: [FlatGreekPart]
    public var eye: FlatGreekEyeSpec
    /// Idle cycle blocks (played in order when the requested state is `.idle`).
    public var cycle: [FlatGreekBlock]
    public var restingExpression: FlatGreekExpression
    /// Vertical bob amplitude in body units (e.g. 0.035).
    public var bobAmplitude: Double

    public init(
        god: FlatGreekGod,
        palette: FlatGreekPalette,
        radius: Double = 122,
        harmonics: [FlatGreekHarmonic] = [],
        wobble: Double = 1,
        parts: [FlatGreekPart] = [],
        eye: FlatGreekEyeSpec = FlatGreekEyeSpec(),
        cycle: [FlatGreekBlock] = FlatGreekSpec.defaultCycle,
        restingExpression: FlatGreekExpression = .neutral,
        bobAmplitude: Double = 0.035
    ) {
        self.god = god
        self.palette = palette
        self.radius = radius
        self.harmonics = harmonics
        self.wobble = wobble
        self.parts = parts
        self.eye = eye
        self.cycle = cycle
        self.restingExpression = restingExpression
        self.bobAmplitude = bobAmplitude
    }

    public static let defaultCycle: [FlatGreekBlock] = [
        FlatGreekBlock(state: .idle, duration: 3.2),
        FlatGreekBlock(state: .wink, duration: 0.34),
        FlatGreekBlock(state: .idle, duration: 2.2),
        FlatGreekBlock(state: .curious, duration: 1.5),
        FlatGreekBlock(state: .idle, duration: 2.8)
    ]
}

// MARK: - Pose & frame

public struct FlatGreekPose: Equatable, Sendable {
    public var state: FlatGreekState
    public var expression: FlatGreekExpression
    public var scaleX: Double
    public var scaleY: Double
    public var rotationDegrees: Double
    /// Translation in body units (+x right, +y up).
    public var translation: FlatGreekPoint
    /// Additive radial wobble amplitude (e.g. 0.03).
    public var wobbleAmount: Double
    /// 0 = closed, 1 = neutral open, >1 wide.
    public var eyeOpenLeft: Double
    public var eyeOpenRight: Double
    /// Overall eye scale (1 = neutral).
    public var eyeScale: Double
    /// Gaze offset in -1...1 for x (right) and y (up).
    public var gaze: FlatGreekPoint
    /// Index into `spec.cycle` when the idle cycle is active.
    public var blockIndex: Int?

    public init(
        state: FlatGreekState = .idle,
        expression: FlatGreekExpression = .neutral,
        scaleX: Double = 1,
        scaleY: Double = 1,
        rotationDegrees: Double = 0,
        translation: FlatGreekPoint = .zero,
        wobbleAmount: Double = 0,
        eyeOpenLeft: Double = 1,
        eyeOpenRight: Double = 1,
        eyeScale: Double = 1,
        gaze: FlatGreekPoint = .zero,
        blockIndex: Int? = nil
    ) {
        self.state = state
        self.expression = expression
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.rotationDegrees = rotationDegrees
        self.translation = translation
        self.wobbleAmount = wobbleAmount
        self.eyeOpenLeft = eyeOpenLeft
        self.eyeOpenRight = eyeOpenRight
        self.eyeScale = eyeScale
        self.gaze = gaze
        self.blockIndex = blockIndex
    }

    /// Linear interpolation for continuous values, step for discrete ones.
    public static func lerp(_ a: FlatGreekPose, _ b: FlatGreekPose, t: Double) -> FlatGreekPose {
        let k = max(0, min(1, t))
        let discrete = k >= 0.5
        return FlatGreekPose(
            state: discrete ? b.state : a.state,
            expression: discrete ? b.expression : a.expression,
            scaleX: a.scaleX + (b.scaleX - a.scaleX) * k,
            scaleY: a.scaleY + (b.scaleY - a.scaleY) * k,
            rotationDegrees: a.rotationDegrees + (b.rotationDegrees - a.rotationDegrees) * k,
            translation: FlatGreekPoint(
                x: a.translation.x + (b.translation.x - a.translation.x) * k,
                y: a.translation.y + (b.translation.y - a.translation.y) * k
            ),
            wobbleAmount: a.wobbleAmount + (b.wobbleAmount - a.wobbleAmount) * k,
            eyeOpenLeft: a.eyeOpenLeft + (b.eyeOpenLeft - a.eyeOpenLeft) * k,
            eyeOpenRight: a.eyeOpenRight + (b.eyeOpenRight - a.eyeOpenRight) * k,
            eyeScale: a.eyeScale + (b.eyeScale - a.eyeScale) * k,
            gaze: FlatGreekPoint(
                x: a.gaze.x + (b.gaze.x - a.gaze.x) * k,
                y: a.gaze.y + (b.gaze.y - a.gaze.y) * k
            ),
            blockIndex: discrete ? b.blockIndex : a.blockIndex
        )
    }
}

public struct FlatGreekFill: Equatable, Sendable {
    public var color: FlatGreekRGB
    public var polygons: [[FlatGreekPoint]]
    public var evenOdd: Bool

    public init(color: FlatGreekRGB, polygons: [[FlatGreekPoint]], evenOdd: Bool = false) {
        self.color = color
        self.polygons = polygons
        self.evenOdd = evenOdd
    }
}

public struct FlatGreekFrame: Equatable, Sendable {
    public var fills: [FlatGreekFill]
    /// Ivory eye polygons (also present in `fills`), in canvas coordinates.
    public var eyes: [[FlatGreekPoint]]
    public var bounds: FlatGreekRect
    public var expression: FlatGreekExpression
    public var state: FlatGreekState
    public var blockIndex: Int?

    public init(
        fills: [FlatGreekFill],
        eyes: [[FlatGreekPoint]],
        bounds: FlatGreekRect,
        expression: FlatGreekExpression,
        state: FlatGreekState,
        blockIndex: Int?
    ) {
        self.fills = fills
        self.eyes = eyes
        self.bounds = bounds
        self.expression = expression
        self.state = state
        self.blockIndex = blockIndex
    }
}
