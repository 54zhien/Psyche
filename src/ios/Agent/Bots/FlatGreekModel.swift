import Foundation

// MARK: - Flat Greek Avatar Model (v3 — domain-form clay / enamel relics)
//
// Pure, flat vector avatars for the Greek gods. Every god is sculpted from
// a handful of soft "clay" lobes (a storm cloud, a draped robe, a wave
// beard, an owl body…) plus a small number of beveled accent solids (crown
// bands, laurel leaves, wheat ears, crystals…) that hug the body silhouette.
//
// Coordinates in specs are "rig units" with +x right and +y up, body radius
// ~1. Each lobe is drawn as a flat base ellipse plus a hard-edged crescent
// shadow (no gradients, blur or filters). Accent parts get a hard bevel copy
// offset down-right. Light always comes from the upper left.
//
// `FlatGreekEngine` rotates the rig by the god's lean, auto-fits the rest
// pose into a 448pt box on the 512x512 design canvas and applies the pose
// transform. Eyes are solid ivory bent capsules drawn last, always visible.
//
// No hands, no weapons. Accessories live on the body, brow or crown.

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

    /// Rotates this point around `pivot` by `degrees` counter-clockwise in
    /// +y-up coordinates.
    public func rotated(around pivot: FlatGreekPoint, degrees: Double) -> FlatGreekPoint {
        let r = degrees * Double.pi / 180
        let c = cos(r)
        let s = sin(r)
        let dx = x - pivot.x
        let dy = y - pivot.y
        return FlatGreekPoint(x: pivot.x + dx * c - dy * s, y: pivot.y + dx * s + dy * c)
    }

    public func translated(dx: Double, dy: Double) -> FlatGreekPoint {
        FlatGreekPoint(x: x + dx, y: y + dy)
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

    public var hex: UInt32 {
        let rv = UInt32(max(0, min(255, (r * 255).rounded())))
        let gv = UInt32(max(0, min(255, (g * 255).rounded())))
        let bv = UInt32(max(0, min(255, (b * 255).rounded())))
        return (rv << 16) | (gv << 8) | bv
    }

    /// Relative luminance (Rec. 709), useful for contrast checks.
    public var luminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

public struct FlatGreekPalette: Equatable, Sendable {
    public var body: FlatGreekRGB
    public var accent: FlatGreekRGB
    public var ink: FlatGreekRGB
    public var ivory: FlatGreekRGB
    /// Optional explicit overrides; `FlatGreekRig.deriveColors` fills the rest.
    public var shade: FlatGreekRGB?
    public var light: FlatGreekRGB?
    public var bodyLight: FlatGreekRGB?
    public var accentShade: FlatGreekRGB?
    public var accentLight: FlatGreekRGB?

    public static let defaultIvory = FlatGreekRGB(hex: 0xF7F2E8)

    public init(
        body: FlatGreekRGB,
        accent: FlatGreekRGB,
        ink: FlatGreekRGB,
        ivory: FlatGreekRGB = FlatGreekPalette.defaultIvory,
        shade: FlatGreekRGB? = nil,
        light: FlatGreekRGB? = nil,
        bodyLight: FlatGreekRGB? = nil,
        accentShade: FlatGreekRGB? = nil,
        accentLight: FlatGreekRGB? = nil
    ) {
        self.body = body
        self.accent = accent
        self.ink = ink
        self.ivory = ivory
        self.shade = shade
        self.light = light
        self.bodyLight = bodyLight
        self.accentShade = accentShade
        self.accentLight = accentLight
    }

    public init(
        body: UInt32,
        accent: UInt32,
        ink: UInt32,
        ivory: UInt32 = 0xFFF7E8,
        shade: UInt32? = nil,
        light: UInt32? = nil,
        bodyLight: UInt32? = nil,
        accentShade: UInt32? = nil,
        accentLight: UInt32? = nil
    ) {
        self.init(
            body: FlatGreekRGB(hex: body),
            accent: FlatGreekRGB(hex: accent),
            ink: FlatGreekRGB(hex: ink),
            ivory: FlatGreekRGB(hex: ivory),
            shade: shade.map { FlatGreekRGB(hex: $0) },
            light: light.map { FlatGreekRGB(hex: $0) },
            bodyLight: bodyLight.map { FlatGreekRGB(hex: $0) },
            accentShade: accentShade.map { FlatGreekRGB(hex: $0) },
            accentLight: accentLight.map { FlatGreekRGB(hex: $0) }
        )
    }
}

/// Fully resolved 8-tone rendering palette for a god.
public struct FlatGreekColors: Equatable, Sendable {
    public var body: FlatGreekRGB
    public var shade: FlatGreekRGB
    public var light: FlatGreekRGB
    public var bodyLight: FlatGreekRGB
    public var accent: FlatGreekRGB
    public var accentShade: FlatGreekRGB
    public var accentLight: FlatGreekRGB
    public var ink: FlatGreekRGB
    public var ivory: FlatGreekRGB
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

    /// Maps an `OlympusActivityCenter` raw kind (e.g. "thinking", "streaming",
    /// "finished", "blocked") to one of the 13 states.
    public static func activity(_ raw: String) -> FlatGreekState {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sleeping", "sleepy", "sleep": return .sleeping
        case "waiting", "blocked", "queued": return .waiting
        case "sad", "failed", "error": return .sad
        case "finished", "done", "happy": return .happy
        case "wink": return .wink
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

// MARK: - Rig spec (clay lobes + beveled accents)

public enum FlatGreekPartLayer: String, Equatable, Sendable {
    case back, front
}

/// Material used by an accent solid. `body` shares the body clay (owl ear
/// tufts); `bodyLight` is a paler body tone (pomegranate skin, grapes);
/// `accentShade` is the deep enamel tone (feather eyes, shell grooves).
public enum FlatGreekInk: String, Equatable, Sendable {
    case accent, accentLight, accentShade, body, bodyLight
}

/// A soft clay lobe: ellipse in rig units (+x right, +y up).
/// It is painted base color first, then a hard crescent shadow of thickness
/// `shade` (fraction of the radius) on the side away from the upper-left light.
public struct FlatGreekLobe: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var rx: Double
    public var ry: Double
    public var rotationDegrees: Double
    public var shade: Double

    public init(
        x: Double,
        y: Double,
        rx: Double,
        ry: Double,
        rotationDegrees: Double = 0,
        shade: Double = 0.28
    ) {
        self.x = x
        self.y = y
        self.rx = rx
        self.ry = ry
        self.rotationDegrees = rotationDegrees
        self.shade = shade
    }
}

/// A beveled accent solid: base polygons + a hard shade copy offset by the
/// bevel vector (down-right). `swing` scales the secondary sway around the
/// crown pivot while the avatar animates.
public struct FlatGreekRigPart: Equatable, Sendable {
    public var name: String
    public var layer: FlatGreekPartLayer
    public var ink: FlatGreekInk
    public var polygons: [[FlatGreekPoint]]
    public var extrude: Bool
    public var swing: Double

    public init(
        name: String,
        layer: FlatGreekPartLayer = .front,
        ink: FlatGreekInk = .accent,
        polygons: [[FlatGreekPoint]],
        extrude: Bool = true,
        swing: Double = 1
    ) {
        self.name = name
        self.layer = layer
        self.ink = ink
        self.polygons = polygons
        self.extrude = extrude
        self.swing = swing
    }

    public init(
        name: String,
        layer: FlatGreekPartLayer = .front,
        ink: FlatGreekInk = .accent,
        polygon: [FlatGreekPoint],
        extrude: Bool = true,
        swing: Double = 1
    ) {
        self.init(
            name: name,
            layer: layer,
            ink: ink,
            polygons: [polygon],
            extrude: extrude,
            swing: swing
        )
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
    /// Rig-space list of clay lobes, painted back to front.
    public var lobes: [FlatGreekLobe]
    /// Beveled accent solids (crowns, wreaths, plumes, crystals…).
    public var parts: [FlatGreekRigPart]
    /// Eye-pair anchor in rig units (centre of the resting eye pair). Eye
    /// presets and gaze offsets are applied relative to this point.
    public var face: FlatGreekPoint
    /// Whole-body attitude: negative leans the top toward the right.
    public var leanDegrees: Double
    public var restingExpression: FlatGreekExpression
    /// Idle cycle blocks (played in order while the requested state is `.idle`).
    public var cycle: [FlatGreekBlock]

    public init(
        god: FlatGreekGod,
        palette: FlatGreekPalette,
        lobes: [FlatGreekLobe],
        parts: [FlatGreekRigPart] = [],
        face: FlatGreekPoint = .zero,
        leanDegrees: Double = -4,
        restingExpression: FlatGreekExpression = .neutral,
        cycle: [FlatGreekBlock] = FlatGreekSpec.defaultCycle
    ) {
        self.god = god
        self.palette = palette
        self.lobes = lobes
        self.parts = parts
        self.face = face
        self.leanDegrees = leanDegrees
        self.restingExpression = restingExpression
        self.cycle = cycle
    }

    public static let defaultCycle: [FlatGreekBlock] = [
        FlatGreekBlock(state: .idle, duration: 3.2),
        FlatGreekBlock(state: .wink, duration: 0.42),
        FlatGreekBlock(state: .idle, duration: 2.2),
        FlatGreekBlock(state: .curious, duration: 1.6),
        FlatGreekBlock(state: .idle, duration: 2.8)
    ]
}

// MARK: - Pose & frame

/// All continuous channels that drive a frame. Discrete channels (state,
/// expression, cycle block) are stepped by `lerp` at the halfway point.
public struct FlatGreekPose: Equatable, Sendable {
    public var state: FlatGreekState
    public var expression: FlatGreekExpression
    /// Extra rotation on top of the god's lean (degrees, CCW in rig space).
    public var rotationDegrees: Double
    public var scaleX: Double
    public var scaleY: Double
    /// Translation in rig units (+x right, +y up).
    public var translation: FlatGreekPoint
    /// 0 = closed, 1 = neutral open, >1 wide.
    public var eyeOpenLeft: Double
    public var eyeOpenRight: Double
    /// Overall eye scale (1 = neutral).
    public var eyeScale: Double
    /// Gaze offset in -1...1 for x (right) and y (up). Translates the eye pair
    /// across the face by `FlatGreekFace.gazeTravel` rig units per 1.0; the
    /// clay body leans after it and the key light swings with it.
    public var gaze: FlatGreekPoint
    /// Additive pair-tilt (degrees), gap scale and per-eye roll (degrees).
    public var eyeTilt: Double
    public var eyeGapScale: Double
    public var eyeRoll: Double
    /// Extra face-pair offset in rig units (shifts the eyes; body and light
    /// follow the combined displacement just like gaze).
    public var faceOffset: FlatGreekPoint
    /// Secondary sway of accent parts around the crown pivot (degrees).
    public var partSway: Double
    /// Key-light orbit in degrees (counter-clockwise from the upper-left rest
    /// direction). Every crescent shadow, lit-side highlight and accent bevel
    /// re-aims with it; the light stays screen-fixed while the body rotates.
    public var lightSwing: Double
    /// Key-light strength multiplier: 1 = rest. Scales crescent-shadow
    /// thickness and bevel length (thins the lit-side highlight) so shadows
    /// grow and shrink as the light moves.
    public var lightGain: Double
    /// Index into `spec.cycle` when the idle cycle is active.
    public var blockIndex: Int?

    public init(
        state: FlatGreekState = .idle,
        expression: FlatGreekExpression = .neutral,
        rotationDegrees: Double = 0,
        scaleX: Double = 1,
        scaleY: Double = 1,
        translation: FlatGreekPoint = .zero,
        eyeOpenLeft: Double = 1,
        eyeOpenRight: Double = 1,
        eyeScale: Double = 1,
        gaze: FlatGreekPoint = .zero,
        eyeTilt: Double = 0,
        eyeGapScale: Double = 1,
        eyeRoll: Double = 0,
        faceOffset: FlatGreekPoint = .zero,
        partSway: Double = 0,
        lightSwing: Double = 0,
        lightGain: Double = 1,
        blockIndex: Int? = nil
    ) {
        self.state = state
        self.expression = expression
        self.rotationDegrees = rotationDegrees
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.translation = translation
        self.eyeOpenLeft = eyeOpenLeft
        self.eyeOpenRight = eyeOpenRight
        self.eyeScale = eyeScale
        self.gaze = gaze
        self.eyeTilt = eyeTilt
        self.eyeGapScale = eyeGapScale
        self.eyeRoll = eyeRoll
        self.faceOffset = faceOffset
        self.partSway = partSway
        self.lightSwing = lightSwing
        self.lightGain = lightGain
        self.blockIndex = blockIndex
    }

    /// Linear interpolation for continuous channels, step for discrete ones.
    public static func lerp(_ a: FlatGreekPose, _ b: FlatGreekPose, t: Double) -> FlatGreekPose {
        let k = max(0, min(1, t))
        let discrete = k >= 0.5
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * k }
        return FlatGreekPose(
            state: discrete ? b.state : a.state,
            expression: discrete ? b.expression : a.expression,
            rotationDegrees: mix(a.rotationDegrees, b.rotationDegrees),
            scaleX: mix(a.scaleX, b.scaleX),
            scaleY: mix(a.scaleY, b.scaleY),
            translation: FlatGreekPoint(
                x: mix(a.translation.x, b.translation.x),
                y: mix(a.translation.y, b.translation.y)
            ),
            eyeOpenLeft: mix(a.eyeOpenLeft, b.eyeOpenLeft),
            eyeOpenRight: mix(a.eyeOpenRight, b.eyeOpenRight),
            eyeScale: mix(a.eyeScale, b.eyeScale),
            gaze: FlatGreekPoint(
                x: mix(a.gaze.x, b.gaze.x),
                y: mix(a.gaze.y, b.gaze.y)
            ),
            eyeTilt: mix(a.eyeTilt, b.eyeTilt),
            eyeGapScale: mix(a.eyeGapScale, b.eyeGapScale),
            eyeRoll: mix(a.eyeRoll, b.eyeRoll),
            faceOffset: FlatGreekPoint(
                x: mix(a.faceOffset.x, b.faceOffset.x),
                y: mix(a.faceOffset.y, b.faceOffset.y)
            ),
            partSway: mix(a.partSway, b.partSway),
            lightSwing: mix(a.lightSwing, b.lightSwing),
            lightGain: mix(a.lightGain, b.lightGain),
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

    public init(color: FlatGreekRGB, polygon: [FlatGreekPoint], evenOdd: Bool = false) {
        self.init(color: color, polygons: [polygon], evenOdd: evenOdd)
    }
}

public struct FlatGreekFrame: Equatable, Sendable {
    public var fills: [FlatGreekFill]
    /// Ivory eye polygons (also present in `fills`), in canvas coordinates.
    public var eyes: [[FlatGreekPoint]]
    /// Canvas-space bounding box of every fill.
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
