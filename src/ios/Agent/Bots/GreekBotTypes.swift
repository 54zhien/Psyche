//
//  GreekBotTypes.swift
//  Psyche - Greek Bot animated avatars
//
//  Shared model types + decoded GrokBot recipe data used by the animated
//  Greek avatar engine. Static SVG source files live in
//  D:/PiDev/projects/greek-bot-avatars; GreekBotData.swift embeds the
//  normalized motion recipes and body silhouettes.
//

import Foundation
import SwiftUI

// MARK: - Bot identity

enum GreekBotID: String, CaseIterable, Identifiable, Sendable {
    case zeus
    case poseidon
    case athena
    case apollo
    case hermes
    case medusa

    var id: String { rawValue }

    /// The string stored in `BotProfile.icon` for an animated Greek avatar.
    var token: String { "greek:\(rawValue)" }

    static func parse(_ raw: String) -> GreekBotID? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = "greek:"
        guard s.hasPrefix(prefix) else { return nil }
        return GreekBotID(rawValue: String(s.dropFirst(prefix.count)))
    }

    static func isGreekIcon(_ raw: String) -> Bool { parse(raw) != nil }

    var displayName: String {
        switch self {
        case .zeus: return "宙斯 Zeus"
        case .poseidon: return "波塞冬 Poseidon"
        case .athena: return "雅典娜 Athena"
        case .apollo: return "阿波罗 Apollo"
        case .hermes: return "赫尔墨斯 Hermes"
        case .medusa: return "美杜莎 Medusa"
        }
    }

    var shortName: String {
        switch self {
        case .zeus: return "Zeus"
        case .poseidon: return "Poseidon"
        case .athena: return "Athena"
        case .apollo: return "Apollo"
        case .hermes: return "Hermes"
        case .medusa: return "Medusa"
        }
    }

    /// Flat silhouette color of the approved avatar set.
    var color: Color {
        switch self {
        case .zeus: return Color(red: 0.2941, green: 0.3569, blue: 0.9373)       // #4B5BEF
        case .poseidon: return Color(red: 0.0863, green: 0.5765, blue: 0.9176)   // #1693EA
        case .athena: return Color(red: 0.5255, green: 0.4706, blue: 0.8706)     // #8678DE
        case .apollo: return Color(red: 0.9608, green: 0.6078, blue: 0.1176)     // #F59B1E
        case .hermes: return Color(red: 0.1176, green: 0.7843, blue: 0.7176)     // #1EC8B7
        case .medusa: return Color(red: 1.0, green: 0.4196, blue: 0.5490)        // #FF6B8C
        }
    }

    var shapeKey: String { rawValue }
}

// MARK: - Small geometry primitives

/// 2D point/vector stored as JSON `[x, y]`. Coordinates inside eye descriptors
/// are unit-sphere coordinates (y up); canvas points are 512-space (y down).
struct G2: Equatable, Codable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    init(array: [Double]) {
        self.x = array.first ?? 0
        self.y = array.count > 1 ? array[1] : 0
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        self.x = try c.decode(Double.self)
        self.y = try c.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
    var length: Double { (x * x + y * y).squareRoot() }
    var array: [Double] { [x, y] }
}

struct G3: Equatable {
    var x: Double
    var y: Double
    var z: Double

    init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    static func + (a: G3, b: G3) -> G3 { G3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: G3, b: G3) -> G3 { G3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: G3, s: Double) -> G3 { G3(a.x * s, a.y * s, a.z * s) }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
    var array: [Double] { [x, y, z] }
}

struct GMat3 {
    // Row-major 3×3, matching the official row-vector convention (v' = v * M).
    var e: [Double] // 9 entries: r0c0 r0c1 r0c2 r1c0 ...

    init(_ e: [Double]) { self.e = e }

    /// Row-major matrix × column vector, matching the official `Et` helper.
    func apply(_ v: G3) -> G3 {
        G3(
            v.x * e[0] + v.y * e[1] + v.z * e[2],
            v.x * e[3] + v.y * e[4] + v.z * e[5],
            v.x * e[6] + v.y * e[7] + v.z * e[8]
        )
    }

    func apply(_ v: G2) -> G2 {
        G2(v.x * e[0] + v.y * e[1], v.x * e[3] + v.y * e[4])
    }
}

struct GQuat: Equatable {
    var w: Double
    var x: Double
    var y: Double
    var z: Double

    static let identity = GQuat(w: 1, x: 0, y: 0, z: 0)

    func toMat3() -> GMat3 {
        // Column-vector style matrix (v' = M · v) for quaternion rotation.
        let xx = x * x, yy = y * y, zz = z * z
        let xy = x * y, xz = x * z, yz = y * z
        let wx = w * x, wy = w * y, wz = w * z
        return GMat3([
            1 - 2 * (yy + zz), 2 * (xy - wz),     2 * (xz + wy),
            2 * (xy + wz),     1 - 2 * (xx + zz), 2 * (yz - wx),
            2 * (xz - wy),     2 * (yz + wx),     1 - 2 * (xx + yy)
        ])
    }
}

// MARK: - Eye descriptors

struct GEyeDesc: Equatable, Codable {
    var off: G2
    var tilt: Double       // radians
    var wid: Double
    var lidY: Double
    var oval: G2
    var ovalMix: Double
    var pts: [G2]

    var isOval: Bool { oval.x > 1e-4 && oval.y > 1e-4 }

    static let neutralBase: GEyeDesc = {
        // A compact copy of the neutral descriptor shape; real values are
        // decoded from GreekBotData and cached in GFaceMachine.
        var pts: [G2] = []
        for i in 0..<21 { pts.append(G2(0, -0.155 + Double(i) * 0.0155)) }
        return GEyeDesc(off: G2(0, 0), tilt: 0, wid: 0.13, lidY: 1, oval: G2(0, 0), ovalMix: 0, pts: pts)
    }()
}

struct GEyeBasis: Codable {
    var M: [Double]
    var T: [Double]
    var C: [Double]

    var matrix: GMat3 { GMat3([M[0], M[1], M[2], T[0], T[1], T[2], C[0], C[1], C[2]]) }
}

// MARK: - Motion recipe models

struct GTrack: Codable {
    var t: Double
    var v: [Double]
    var ease: [Double]
}

struct GExprEvent: Codable, Equatable {
    var t: Double
    var name: String
    var isThroughBlink: Bool
}

struct GClip: Codable {
    var duration: Double
    var squashAnchor: Double
    var restTime: Double
    var position: [GTrack]
    var rotation: [GTrack]
    var squash: [GTrack]
    var zoom: [GTrack]
    var lids: [GTrack]
    var expression: [GExprEvent]
}

struct GStateDef: Codable {
    var clips: [String]
    var compactClips: [String]?
    var face: String?
    var morph: String?
    var next: String?
    var holdSeconds: Double?
}

struct GDurations: Codable {
    var blink: Double
    var morph: Double
    var lidMorph: Double
    var blinkClose: Double
    var blinkHold: Double
    var blinkOvershoot: Double
}

struct GEaseConst: Codable {
    var nr: [Double]
    var tb: [Double]
    var dx: [Double]
    var vx: [Double]
}

struct GRuntimeConst: Codable {
    var zoomDefault: Double
    var maxAdvance: Double
    var morphHideEyes: Double
}

struct GEyesConst: Codable {
    var Eb: Double
    var Pb: Double
    var Ab: Double
    var Ib: Double
}

struct GBridgeTolerance: Codable {
    var rotDeg: Double
    var pos: Double
    var scl: Double
    var zoom: Double
    var lids: Double
}

struct GBridgeConst: Codable {
    var duration: Double
    var tolerance: GBridgeTolerance
}

struct GMorphConst: Codable {
    var stateMap: [String: String]
    var kindZoom: [String: Double]
    var baseRadius: [String: Double]
    var weightsFull: Double
    var canvasCenter: Double
    var markOffset: Double
    var discR: Double
    var dotsGap: Double
    var dotsStagger: Double
    var liftAmp: Double
    var liftPeriodMs: Double
    var liftBoost: Double
    var sendPeriodMs: Double
    var receivePeriodMs: Double
    var pencilPeriodMs: Double
    var pencilDrawFrac: Double
    var pencilTrailMs: Double
    var trailMinStep: Double
    var trailSampleMsPerFrame: Double
    var progressShotMs: Double
    var gatherShotMs: Double
    var waveOffsets: [Double]
    var orbitRadPerMs: Double
    var standbyRadPerMs: Double
    var zoomFloor: Double
    var zoomFloorAmt: Double
}

struct GConstants: Codable {
    var durations: GDurations
    var ease: GEaseConst
    var runtime: GRuntimeConst
    var eyes: GEyesConst
    var bridge: GBridgeConst
    var morph: GMorphConst
}

struct GShapeData: Decodable {
    var name: String
    var body: [G2]
    var eyeAffines: [[Double]] // per eye: [a, b, c, d, e, f]

    private enum CodingKeys: String, CodingKey { case name, body, eyeAffines }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        let rawBody = try c.decode([[Double]].self, forKey: .body)
        body = rawBody.map { G2(array: $0) }
        eyeAffines = try c.decode([[Double]].self, forKey: .eyeAffines)
    }
}

struct GreekBotBook: Decodable {
    var baseEulerDeg: [Double]
    var eyeBasis: [GEyeBasis]
    var eyeMirror: [Bool]
    var eyeDefaultWidth: Double
    var expressions: [String: [GEyeDesc]]
    var expressionNames: [String]
    var expressionAliases: [String: String]
    var blinkBlockingExpressions: [String]
    var clips: [String: GClip]
    var states: [String: GStateDef]
    var constants: GConstants
    var shapes: [String: GShapeData]

    func normalizedExpression(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = expressionAliases[key] ?? key
        return expressions[name] != nil ? name : "neutral"
    }

    func expressionAllowsLids(_ name: String) -> Bool {
        if blinkBlockingExpressions.contains(name) { return false }
        return !(expressions[name]?.contains(where: { $0.isOval }) ?? false)
    }
}

// MARK: - Resource loading

enum GreekBotResources {
    /// Decoded once; the embedded JSON is generated by scripts/gen-data.mjs
    /// and is guaranteed to be valid.
    static let book: GreekBotBook = {
        do {
            return try JSONDecoder().decode(GreekBotBook.self, from: Data(GreekBotData.json.utf8))
        } catch {
            assertionFailure("GreekBotData decode failed: \(error)")
            // Minimal safe fallback is not expected to be reached; build an
            // empty-but-valid book so debug builds still render.
            let clip = GClip(duration: 1, squashAnchor: 0, restTime: 0, position: [], rotation: [], squash: [], zoom: [], lids: [], expression: [])
            let morph = GMorphConst(stateMap: [:], kindZoom: [:], baseRadius: [:], weightsFull: 0.62, canvasCenter: 114.2705, markOffset: 114.5, discR: 22, dotsGap: 62, dotsStagger: 0.12, liftAmp: 9, liftPeriodMs: 1400, liftBoost: 1.02, sendPeriodMs: 1500, receivePeriodMs: 1700, pencilPeriodMs: 2500, pencilDrawFrac: 0.68, pencilTrailMs: 1700, trailMinStep: 2.4, trailSampleMsPerFrame: 120, progressShotMs: 2500, gatherShotMs: 2000, waveOffsets: [], orbitRadPerMs: 0.0017, standbyRadPerMs: 0.0016, zoomFloor: 0.84, zoomFloorAmt: 0.22)
            let constants = GConstants(
                durations: GDurations(blink: 0.26, morph: 0.28, lidMorph: 0.35, blinkClose: 0.07, blinkHold: 0.03, blinkOvershoot: 1.06),
                ease: GEaseConst(nr: [0.42, 0, 0.58, 1], tb: [0.4, 0.06, 0.18, 1], dx: [0.4, 0, 0.2, 1], vx: [0.42, 0, 0.58, 1]),
                runtime: GRuntimeConst(zoomDefault: 0.6, maxAdvance: 0.1, morphHideEyes: 0.5),
                eyes: GEyesConst(Eb: 0.03, Pb: 0.6, Ab: 0.42, Ib: 20),
                bridge: GBridgeConst(duration: 0.35, tolerance: GBridgeTolerance(rotDeg: 4, pos: 0.015, scl: 0.02, zoom: 0.02, lids: 0.05)),
                morph: morph
            )
            return GreekBotBook(
                baseEulerDeg: [-15.9, 33.3, 25.4],
                eyeBasis: [GEyeBasis(M: [-0.315, 0.0, 0.949], T: [-0.001, 1.0, -0.001], C: [-0.949, -0.001, -0.315]), GEyeBasis(M: [0, 0, 0], T: [0, 0, 0], C: [0, 0, 0])],
                eyeMirror: [false, true],
                eyeDefaultWidth: 0.26,
                expressions: [:], expressionNames: [], expressionAliases: [:], blinkBlockingExpressions: [],
                clips: ["Idle_B": clip], states: ["idle": GStateDef(clips: ["Idle_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil)],
                constants: constants, shapes: [:]
            )
        }
    }()

    /// Cached identity-smooth short names for shapes when the book contains a
    /// shape entry for the avatar id; always non-nil in normal builds.
    static func shape(for avatar: GreekBotID) -> GShapeData? {
        book.shapes[avatar.shapeKey]
    }
}

// MARK: - Color helpers

extension Color {
    init(grayHex: UInt32) {
        self.init(
            red: Double((grayHex >> 16) & 0xFF) / 255.0,
            green: Double((grayHex >> 8) & 0xFF) / 255.0,
            blue: Double(grayHex & 0xFF) / 255.0
        )
    }
}
