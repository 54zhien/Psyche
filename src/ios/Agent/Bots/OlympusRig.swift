//
//  OlympusRig.swift
//  Psyche - Greek avatar roster, palette and parametric rig data.
//
//  Every god is data: a flat three-ink palette and a small set of 3D parts
//  (ellipsoid body lobes, an extruded accessory crown, one extruded prop and
//  two ellipsoid hands). The renderer knows nothing about any individual god,
//  so adding a new figure means adding a palette and a rig here.
//
//  Foundation only (compiled by the standalone CI checks without SwiftUI).
//

import Foundation

// MARK: - Paint

struct OlympusRGB: Equatable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
    }
}

/// Three flat inks per avatar: the body, the light facial fill, and the
/// accent used by props / crowns / decor. No gradients, strokes or shading.
enum OlympusInk: Hashable, Sendable {
    case body
    case ivory
    case accent
}

struct OlympusPalette: Equatable, Sendable {
    let body: OlympusRGB
    let ivory: OlympusRGB
    let accent: OlympusRGB

    func color(for ink: OlympusInk) -> OlympusRGB {
        switch ink {
        case .body: return body
        case .ivory: return ivory
        case .accent: return accent
        }
    }

    /// Ink for secondary decor strokes. The source decoration layer was drawn
    /// in ivory on dark chrome; on a cream page ivory disappears, so lines take
    /// the body ink instead — except for very dark bodies (Hades), where the
    /// accent stays readable on both backgrounds.
    var decorInk: OlympusInk {
        let luminance = 0.2126 * body.r + 0.7152 * body.g + 0.0722 * body.b
        return luminance < 0.28 ? .accent : .body
    }
}

// MARK: - Rig

struct OlympusLobe: Equatable, Sendable {
    let center: OlympusVec3
    let radii: OlympusVec3
    let isMain: Bool

    init(_ x: Double, _ y: Double, _ z: Double, _ rx: Double, _ ry: Double, _ rz: Double, main: Bool = false) {
        self.center = OlympusVec3(x: x, y: y, z: z)
        self.radii = OlympusVec3(x: rx, y: ry, z: rz)
        self.isMain = main
    }
}

struct OlympusPropSpec: Equatable, Sendable {
    /// Outlines normalised to roughly [-1, 1] in X and Y, all extruded along Z.
    let outlines: [OlympusPolygon]
    let center: OlympusVec3
    let rotationZDegrees: Double
    let scaleX: Double
    let scaleY: Double
    let halfThickness: Double
}

struct OlympusRig: Equatable, Sendable {
    let body: [OlympusLobe]
    /// Flat-in-model polygons extruded at `accessoryZ` (crowns, plumes, rays).
    let accessory: [OlympusPolygon]
    let accessoryZ: Double
    let prop: OlympusPropSpec?
    let handLeft: OlympusLobe
    let handRight: OlympusLobe
    let eyes: OlympusEyePlacement
    let balanceX: Double
}

struct OlympusEyePlacement: Equatable, Sendable {
    var gap: Double
    var y: Double
    var z: Double

    init(gap: Double = 34, y: Double = 26, z: Double = 82) {
        self.gap = gap
        self.y = y
        self.z = z
    }
}

// MARK: - Roster

/// The available Greek avatars. The raw value is the canonical token suffix:
/// `SOUL.md` stores `icon: "greek:<rawValue>"`.
enum OlympusGod: String, CaseIterable, Identifiable, Sendable {
    case zeus
    case hera
    case poseidon
    case demeter
    case athena
    case apollo
    case artemis
    case ares
    case aphrodite
    case hephaestus
    case hermes
    case dionysus
    case hades
    case persephone
    case hestia

    static let tokenPrefix = "greek:"

    var id: String { rawValue }

    var displayName: String {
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

    var title: String {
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

    /// Canonical value persisted in `SoulMetadata.icon`.
    var iconToken: String { Self.tokenPrefix + rawValue }

    /// Parses an icon value into a god, or returns nil when the value is an
    /// emoji, a data URI, empty, or an unknown/retired god token. Trims and
    /// ignores case so a hand-typed `Greek:Zeus` still works.
    static func parse(icon: String) -> OlympusGod? {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix(tokenPrefix) else { return nil }
        let suffix = String(trimmed.dropFirst(tokenPrefix.count))
        return OlympusGod(rawValue: suffix)
    }

    var palette: OlympusPalette {
        switch self {
        case .zeus: return OlympusPalette(body: OlympusRGB(hex: 0x4B5BEF), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF5B93B))
        case .hera: return OlympusPalette(body: OlympusRGB(hex: 0x2F7F86), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF3C35B))
        case .poseidon: return OlympusPalette(body: OlympusRGB(hex: 0x1F6F8B), ivory: OlympusRGB(hex: 0xF5FAF8), accent: OlympusRGB(hex: 0xF2C14E))
        case .demeter: return OlympusPalette(body: OlympusRGB(hex: 0xB98A3C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF4D06F))
        case .athena: return OlympusPalette(body: OlympusRGB(hex: 0x5D7F78), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF2C14E))
        case .apollo: return OlympusPalette(body: OlympusRGB(hex: 0xE2923A), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xFFE08A))
        case .artemis: return OlympusPalette(body: OlympusRGB(hex: 0x6F95AD), ivory: OlympusRGB(hex: 0xF5FAFD), accent: OlympusRGB(hex: 0xE2B85C))
        case .ares: return OlympusPalette(body: OlympusRGB(hex: 0xB6453C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF2C14E))
        case .aphrodite: return OlympusPalette(body: OlympusRGB(hex: 0xD9789A), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF2B677))
        case .hephaestus: return OlympusPalette(body: OlympusRGB(hex: 0xA75D2B), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF0B35A))
        case .hermes: return OlympusPalette(body: OlympusRGB(hex: 0x2F9E7C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF5D27A))
        case .dionysus: return OlympusPalette(body: OlympusRGB(hex: 0x7A4C9C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0x9BCB6B))
        case .hades: return OlympusPalette(body: OlympusRGB(hex: 0x3B3269), ivory: OlympusRGB(hex: 0xF2EEFF), accent: OlympusRGB(hex: 0xA98BFF))
        case .persephone: return OlympusPalette(body: OlympusRGB(hex: 0xB0639F), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0x9CCB78))
        case .hestia: return OlympusPalette(body: OlympusRGB(hex: 0xC96A3D), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF6C56B))
        }
    }

    var rig: OlympusRig {
        switch self {
        case .zeus: return Self.zeusRig
        case .hera: return Self.heraRig
        case .poseidon: return Self.poseidonRig
        case .demeter: return Self.demeterRig
        case .athena: return Self.athenaRig
        case .apollo: return Self.apolloRig
        case .artemis: return Self.artemisRig
        case .ares: return Self.aresRig
        case .aphrodite: return Self.aphroditeRig
        case .hephaestus: return Self.hephaestusRig
        case .hermes: return Self.hermesRig
        case .dionysus: return Self.dionysusRig
        case .hades: return Self.hadesRig
        case .persephone: return Self.persephoneRig
        case .hestia: return Self.hestiaRig
        }
    }

    // MARK: Shared rig defaults

    private static let handLeftDefault = OlympusLobe(-134, -36, 4, 20, 21, 18)
    private static let handRightDefault = OlympusLobe(132, -34, 8, 20, 21, 18)
    private static let standardEyes = OlympusEyePlacement(gap: 34, y: 26, z: 82)

    // MARK: Zeus — storm cloud, three-point crown, lightning bolt

    private static let zeusRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 4, 0, 98, 88, 82, main: true),
            OlympusLobe(-52, 62, 2, 50, 50, 46),
            OlympusLobe(4, 78, 4, 56, 50, 50),
            OlympusLobe(55, 60, 2, 48, 46, 44),
            OlympusLobe(-86, 6, 0, 38, 50, 42),
            OlympusLobe(86, 4, 0, 36, 48, 40),
            OlympusLobe(-34, -72, 4, 38, 42, 38),
            OlympusLobe(0, -92, 6, 40, 46, 40),
            OlympusLobe(34, -72, 4, 38, 42, 38),
        ]
        let crown: [OlympusPolygon] = [
            [o2(-42, 122), o2(-45, 128), o2(-45, 134), o2(-39, 139),
             o2(39, 139), o2(45, 134), o2(45, 128), o2(42, 122)],
            [o2(-39, 139), o2(-40, 150), o2(-27, 153), o2(-15, 139)],
            [o2(39, 139), o2(40, 150), o2(27, 153), o2(15, 139)],
            [o2(0, 171), o2(10, 154), o2(13, 139), o2(-13, 139), o2(-10, 154)],
        ]
        let bolt: OlympusPolygon = [
            o2(0.15, 1.0), o2(-0.55, 0.0), o2(-0.10, 0.0),
            o2(-0.20, -1.0), o2(0.55, 0.12), o2(0.10, 0.12),
        ]
        let prop = OlympusPropSpec(
            outlines: [bolt],
            center: OlympusVec3(x: 158, y: 12, z: 16),
            rotationZDegrees: -10,
            scaleX: 1.05 * 52,
            scaleY: 1.05 * 62,
            halfThickness: 7
        )
        return OlympusRig(
            body: body,
            accessory: crown,
            accessoryZ: 86,
            prop: prop,
            handLeft: handLeftDefault,
            handRight: OlympusLobe(138, -38, 10, 21, 22, 19),
            eyes: OlympusEyePlacement(gap: 34, y: 28, z: 82),
            balanceX: -18
        )
    }()

    // MARK: Hera — peacock fan crown, lotus scepter

    private static let heraRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 88, 80, main: true),
            OlympusLobe(-74, 0, 0, 36, 48, 38),
            OlympusLobe(74, 0, 0, 36, 48, 38),
            OlympusLobe(0, 72, 2, 44, 36, 40),
        ]
        var crown = fanFeathers(count: 5, baseY: 104, inner: 6, outer: 88, width: 28, spreadDeg: 120)
        crown.append(roundedBand(width: 96, height: 15, y: 108))
        let scepter = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.10, w: 0.11, h: 1.9),
                normalized([o2(0, 0.92), o2(0.20, 0.78), o2(0, 0.62), o2(-0.20, 0.78)]),
                circle(center: o2(0, 0.76), radius: 0.15, samples: 20),
            ],
            center: OlympusVec3(x: 150, y: 4, z: 14),
            rotationZDegrees: 0,
            scaleX: 58,
            scaleY: 104,
            halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: scepter,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: -14
        )
    }()

    // MARK: Poseidon — wave beard, crest crown, trident

    private static let poseidonRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 96, 84, 82, main: true),
            OlympusLobe(-62, -58, 2, 36, 42, 38),
            OlympusLobe(0, -76, 4, 40, 46, 40),
            OlympusLobe(62, -58, 2, 36, 42, 38),
            OlympusLobe(-30, 68, 0, 36, 32, 34),
            OlympusLobe(30, 68, 0, 36, 32, 34),
        ]
        var crown = pointedCrown(count: 3, width: 104, baseY: 112, peakHeight: 48)
        crown.append(roundedBand(width: 108, height: 16, y: 112))
        let trident = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.08, w: 0.12, h: 1.84),
                bar(x: 0, y: 0.55, w: 0.72, h: 0.10),
                // centre prong
                normalized([o2(0, 0.99), o2(0.13, 0.80), o2(0.07, 0.60), o2(-0.07, 0.60), o2(-0.13, 0.80)]),
                // side prongs
                normalized([o2(-0.36, 0.98), o2(-0.25, 0.98), o2(-0.25, 0.70), o2(-0.10, 0.62), o2(-0.10, 0.54), o2(-0.36, 0.62)]),
                normalized([o2(0.36, 0.98), o2(0.25, 0.98), o2(0.25, 0.70), o2(0.10, 0.62), o2(0.10, 0.54), o2(0.36, 0.62)]),
            ],
            center: OlympusVec3(x: 150, y: 6, z: 14),
            rotationZDegrees: 0,
            scaleX: 62,
            scaleY: 98,
            halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: trident,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 28, z: 82), balanceX: -14
        )
    }()

    // MARK: Demeter — wheat crown, sheaf of grain

    private static let demeterRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-68, -8, 0, 34, 42, 36),
            OlympusLobe(68, -8, 0, 34, 42, 36),
            OlympusLobe(-32, -68, 2, 32, 34, 32),
            OlympusLobe(32, -68, 2, 32, 34, 32),
        ]
        var crown = wheatStalks(baseY: 108, height: 84, spreadDeg: 34)
        crown.append(roundedBand(width: 86, height: 14, y: 110))
        var sheaf: [OlympusPolygon] = []
        for i in (-1...1) {
            let tilt = Double(i) * 10
            sheaf.append(rotated(bar(x: 0, y: -0.1, w: 0.08, h: 1.7, extra: 0), degrees: tilt, around: o2(0, -0.1)))
            for k in 0..<3 {
                let gy = 0.42 + Double(k) * 0.19
                sheaf.append(circle(center: o2(Double(i) * 0.18 + Double(k) * 0.02 * Double(i), gy), radius: 0.12, samples: 16))
            }
        }
        let prop = OlympusPropSpec(
            outlines: sheaf, center: OlympusVec3(x: 144, y: 0, z: 14),
            rotationZDegrees: 0, scaleX: 58, scaleY: 92, halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: prop,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()

    // MARK: Athena — owl tufts, laurel crest, spear

    private static let athenaRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-62, 74, 2, 30, 40, 32),
            OlympusLobe(62, 74, 2, 30, 40, 32),
            OlympusLobe(-40, -68, 2, 34, 36, 34),
            OlympusLobe(40, -68, 2, 34, 36, 34),
        ]
        var crown = fanFeathers(count: 5, baseY: 108, inner: 6, outer: 72, width: 24, spreadDeg: 150)
        crown.append(roundedBand(width: 92, height: 14, y: 112))
        let spear = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.06, w: 0.07, h: 1.82),
                normalized([o2(0, 1.0), o2(0.15, 0.84), o2(0, 0.72), o2(-0.15, 0.84)]),
            ],
            center: OlympusVec3(x: 152, y: 6, z: 12),
            rotationZDegrees: 0, scaleX: 46, scaleY: 114, halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: spear,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: -14
        )
    }()

    // MARK: Apollo — sun-ray crown, lyre

    private static let apolloRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-64, -10, 0, 34, 40, 36),
            OlympusLobe(64, -10, 0, 34, 40, 36),
            OlympusLobe(0, 70, 2, 32, 28, 30),
        ]
        let crown = rayCrown(count: 7, pivotY: 48, inner: 58, outer: 126, spreadDeg: 150, halfAngleDeg: 7.5)
        let lyre = OlympusPropSpec(
            outlines: [
                bar(x: -0.48, y: 0.02, w: 0.12, h: 1.25),
                bar(x: 0.48, y: 0.02, w: 0.12, h: 1.25),
                bar(x: 0, y: 0.62, w: 1.08, h: 0.12),
                bar(x: 0, y: -0.62, w: 1.04, h: 0.16),
                bar(x: -0.20, y: 0.02, w: 0.05, h: 1.0),
                bar(x: 0, y: 0.02, w: 0.05, h: 1.0),
                bar(x: 0.20, y: 0.02, w: 0.05, h: 1.0),
            ],
            center: OlympusVec3(x: 144, y: 0, z: 14),
            rotationZDegrees: 0, scaleX: 66, scaleY: 76, halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: lyre,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()

    // MARK: Artemis — crescent moon crown, bow

    private static let artemisRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-66, 0, 0, 34, 44, 36),
            OlympusLobe(66, 0, 0, 34, 44, 36),
            OlympusLobe(-30, -66, 2, 30, 34, 32),
            OlympusLobe(30, -66, 2, 30, 34, 32),
        ]
        var crown: [OlympusPolygon] = [
            crescent(centerX: 0, centerY: 136, outer: 58, inner: 48, shiftY: 20),
            roundedBand(width: 74, height: 13, y: 112),
        ]
        let bowOuter = arcBand(center: o2(-0.34, 0), radius: 0.95, width: 0.13,
                               startDeg: -62, fraction: 124.0 / 360.0, samples: 36)
        let string = bar(x: 0.12, y: 0, w: 0.035, h: 1.66)
        let bowProp = OlympusPropSpec(
            outlines: [bowOuter, string],
            center: OlympusVec3(x: 142, y: 0, z: 14),
            rotationZDegrees: 0, scaleX: 64, scaleY: 98, halfThickness: 5
        )
        crown.removeAll { $0.isEmpty }
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: bowProp,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: -14
        )
    }()

    // MARK: Ares — tall helmet crest, war spear

    private static let aresRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 94, 86, 82, main: true),
            OlympusLobe(-82, 4, 0, 42, 50, 44),
            OlympusLobe(82, 4, 0, 42, 50, 44),
            OlympusLobe(-34, -70, 2, 36, 38, 36),
            OlympusLobe(34, -70, 2, 36, 38, 36),
        ]
        var crown = fanFeathers(count: 4, baseY: 106, inner: 8, outer: 92, width: 20, spreadDeg: 58)
        crown.append(roundedBand(width: 98, height: 15, y: 108))
        let spear = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.06, w: 0.09, h: 1.8),
                normalized([o2(0, 1.0), o2(0.20, 0.82), o2(0, 0.68), o2(-0.20, 0.82)]),
                normalized([o2(0, 0.60), o2(0.12, 0.52), o2(0, 0.44), o2(-0.12, 0.52)]),
            ],
            center: OlympusVec3(x: 152, y: 6, z: 12),
            rotationZDegrees: 0, scaleX: 50, scaleY: 112, halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: spear,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 26, z: 82), balanceX: -14
        )
    }()

    // MARK: Aphrodite — scallop fan, hand mirror

    private static let aphroditeRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-70, -6, 0, 34, 42, 36),
            OlympusLobe(70, -6, 0, 34, 42, 36),
            OlympusLobe(0, -70, 2, 34, 36, 32),
        ]
        var crown = fanFeathers(count: 5, baseY: 102, inner: 8, outer: 76, width: 36, spreadDeg: 150)
        crown.append(roundedBand(width: 88, height: 13, y: 106))
        let mirror = OlympusPropSpec(
            outlines: [
                circle(center: o2(0, 0.36), radius: 0.46, samples: 28),
                bar(x: 0, y: -0.55, w: 0.16, h: 0.74),
                circle(center: o2(0, -0.95), radius: 0.12, samples: 14),
            ],
            center: OlympusVec3(x: 142, y: -6, z: 14),
            rotationZDegrees: 0, scaleX: 54, scaleY: 82, halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: mirror,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()

    // MARK: Hephaestus — forge flame, hammer

    private static let hephaestusRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 94, 86, 82, main: true),
            OlympusLobe(-80, -8, 0, 40, 46, 42),
            OlympusLobe(80, -8, 0, 40, 46, 42),
            OlympusLobe(-36, -68, 2, 36, 38, 36),
            OlympusLobe(36, -68, 2, 36, 38, 36),
        ]
        let crown = flameCluster(count: 3, baseY: 98, height: 68, spread: 56)
        let hammer = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.22, w: 0.13, h: 1.5),
                roundedBar(width: 0.96, height: 0.34, radius: 0.10).map { p in OlympusVec2(x: p.x, y: p.y + 0.62) },
                normalized([o2(-0.48, 0.62), o2(-0.36, 0.45), o2(-0.38, 0.79)]),
                normalized([o2(0.48, 0.62), o2(0.36, 0.45), o2(0.38, 0.79)]),
            ],
            center: OlympusVec3(x: 146, y: 2, z: 14),
            rotationZDegrees: 0, scaleX: 62, scaleY: 98, halfThickness: 7
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: hammer,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 26, z: 82), balanceX: -14
        )
    }()

    // MARK: Hermes — winged cap, caduceus

    private static let hermesRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-68, -4, 0, 32, 40, 34),
            OlympusLobe(68, -4, 0, 32, 40, 34),
            OlympusLobe(0, -68, 2, 32, 34, 30),
        ]
        var crown: [OlympusPolygon] = []
        crown.append(wing(rootX: -22, rootY: 98, length: 88, height: 52, side: -1))
        crown.append(wing(rootX: 22, rootY: 98, length: 88, height: 52, side: 1))
        crown.append(roundedBand(width: 72, height: 14, y: 108))
        let caduceus = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.12, w: 0.09, h: 1.76),
                circle(center: o2(0, 0.80), radius: 0.15, samples: 18),
                wing(rootX: -0.05, rootY: 0.62, length: 0.42, height: 0.26, side: -1),
                wing(rootX: 0.05, rootY: 0.62, length: 0.42, height: 0.26, side: 1),
                normalized([o2(0, 0.32), o2(0.16, 0.12), o2(0, -0.08), o2(-0.16, 0.12)]),
            ],
            center: OlympusVec3(x: 150, y: 6, z: 14),
            rotationZDegrees: 0, scaleX: 56, scaleY: 100, halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: caduceus,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()

    // MARK: Dionysus — vine crown, thyrsus

    private static let dionysusRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-68, -10, 0, 36, 44, 38),
            OlympusLobe(68, -10, 0, 36, 44, 38),
            OlympusLobe(-30, -72, 2, 30, 34, 32),
            OlympusLobe(0, -84, 4, 32, 34, 32),
            OlympusLobe(30, -72, 2, 30, 34, 32),
        ]
        var crown = fanFeathers(count: 5, baseY: 104, inner: 8, outer: 62, width: 26, spreadDeg: 158)
        crown.append(roundedBand(width: 82, height: 13, y: 108))
        for i in 0..<5 {
            let a = Double(i) / 5.0 * Double.pi * 1.5 + 0.4
            crown.append(circle(center: o2(cos(a) * 52, 124 + sin(a) * 16), radius: 7, samples: 12))
        }
        let thyrsus = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.26, w: 0.08, h: 1.46),
                normalized([o2(0, 1.0), o2(0.16, 0.78), o2(0.06, 0.66), o2(0.18, 0.48), o2(-0.18, 0.48), o2(-0.06, 0.66), o2(-0.16, 0.78)]),
                bar(x: 0, y: 0.42, w: 0.44, h: 0.07),
            ],
            center: OlympusVec3(x: 150, y: 4, z: 14),
            rotationZDegrees: 0, scaleX: 52, scaleY: 102, halfThickness: 5
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: thyrsus,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()

    // MARK: Hades — hooded shadow, violet flame, bident

    private static let hadesRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 92, 88, 82, main: true),
            OlympusLobe(-58, 64, 0, 38, 46, 40),
            OlympusLobe(58, 64, 0, 38, 46, 40),
            OlympusLobe(-30, -72, 2, 36, 40, 36),
            OlympusLobe(30, -72, 2, 36, 40, 36),
        ]
        let crown = flameCluster(count: 3, baseY: 96, height: 78, spread: 64)
        let bident = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.10, w: 0.12, h: 1.78),
                bar(x: 0, y: 0.54, w: 0.66, h: 0.11),
                normalized([o2(-0.36, 1.0), o2(-0.24, 1.0), o2(-0.24, 0.64), o2(-0.10, 0.64), o2(-0.10, 0.56), o2(-0.36, 0.56)]),
                normalized([o2(0.36, 1.0), o2(0.24, 1.0), o2(0.24, 0.64), o2(0.10, 0.64), o2(0.10, 0.56), o2(0.36, 0.56)]),
            ],
            center: OlympusVec3(x: 150, y: 6, z: 14),
            rotationZDegrees: 0, scaleX: 62, scaleY: 100, halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: bident,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 32, y: 24, z: 82), balanceX: -14
        )
    }()

    // MARK: Persephone — flower crown, pomegranate

    private static let persephoneRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 86, 84, 78, main: true),
            OlympusLobe(-66, -4, 0, 32, 40, 34),
            OlympusLobe(66, -4, 0, 32, 40, 34),
            OlympusLobe(0, -68, 2, 34, 34, 30),
        ]
        var crown = fanFeathers(count: 5, baseY: 102, inner: 8, outer: 68, width: 32, spreadDeg: 168)
        crown.append(roundedBand(width: 80, height: 12, y: 106))
        let pomegranate = OlympusPropSpec(
            outlines: [
                circle(center: o2(0, -0.12), radius: 0.48, samples: 28),
                normalized([o2(-0.24, 0.28), o2(-0.20, 0.52), o2(-0.08, 0.38), o2(0, 0.60), o2(0.08, 0.38), o2(0.20, 0.52), o2(0.24, 0.28)]),
                rotated(OlympusGeometry.roundedRect(width: 0.34, height: 0.14, radius: 0.07, cornerSamples: 4), degrees: 30)
                    .map { p in OlympusVec2(x: p.x + 0.32, y: p.y + 0.26) },
            ],
            center: OlympusVec3(x: 142, y: -4, z: 14),
            rotationZDegrees: 0, scaleX: 58, scaleY: 74, halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: pomegranate,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: -14
        )
    }()

    // MARK: Hestia — hearth flame crown, torch

    private static let hestiaRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-40, 66, 2, 38, 40, 38),
            OlympusLobe(40, 66, 2, 38, 40, 38),
            OlympusLobe(-32, -68, 2, 32, 34, 32),
            OlympusLobe(32, -68, 2, 32, 34, 32),
        ]
        let crown = flameCluster(count: 3, baseY: 96, height: 72, spread: 50)
        let torch = OlympusPropSpec(
            outlines: [
                bar(x: 0, y: -0.50, w: 0.14, h: 1.0),
                normalized([o2(-0.32, 0.20), o2(0.32, 0.20), o2(0.22, 0.40), o2(-0.22, 0.40)]),
                normalized([o2(0, 1.0), o2(0.26, 0.70), o2(0.18, 0.52), o2(0.08, 0.62), o2(0, 0.46), o2(-0.10, 0.64), o2(-0.22, 0.54), o2(-0.20, 0.74)]),
            ],
            center: OlympusVec3(x: 148, y: 6, z: 14),
            rotationZDegrees: 0, scaleX: 54, scaleY: 100, halfThickness: 6
        )
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84, prop: torch,
            handLeft: handLeftDefault, handRight: handRightDefault,
            eyes: standardEyes, balanceX: -14
        )
    }()
}

// MARK: - Rig construction helpers

private func o2(_ x: Double, _ y: Double) -> OlympusVec2 {
    OlympusVec2(x: x, y: y)
}

private func normalized(_ polygon: OlympusPolygon) -> OlympusPolygon {
    OlympusGeometry.normalized(polygon)
}

private func circle(center: OlympusVec2, radius: Double, samples: Int = 28) -> OlympusPolygon {
    OlympusGeometry.circle(center: center, radius: radius, samples: samples)
}

private func rotated(_ polygon: OlympusPolygon, degrees: Double, around center: OlympusVec2 = .zero) -> OlympusPolygon {
    OlympusGeometry.rotated(polygon, degrees: degrees, around: center)
}

private func arcBand(center: OlympusVec2, radius: Double, width: Double,
                     startDeg: Double, fraction: Double, samples: Int) -> OlympusPolygon {
    OlympusGeometry.arcBand(center: center, radius: radius, width: width,
                            startDeg: startDeg, fraction: fraction, samples: samples)
}

private func roundedBar(width: Double, height: Double, radius: Double, samples: Int = 6) -> OlympusPolygon {
    OlympusGeometry.roundedBar(width: width, height: height, radius: radius, samples: samples)
}

/// A flat bar outline in normalised prop space.
private func bar(x: Double, y: Double, w: Double, h: Double, extra: Double = 0) -> OlympusPolygon {
    normalized([
        o2(x - w / 2, y - h / 2), o2(x + w / 2, y - h / 2),
        o2(x + w / 2, y + h / 2), o2(x - w / 2, y + h / 2),
    ])
}

/// Horizontal band in model XY for a crown base; y is the centre of the band.
private func roundedBand(width: Double, height: Double, y: Double) -> OlympusPolygon {
    let pts = OlympusGeometry.roundedRect(width: width, height: height, radius: height / 2, cornerSamples: 5)
    return normalized(pts.map { OlympusVec2(x: $0.x, y: $0.y + y) })
}

/// Petals radiating upward from a base point. Angle is measured from vertical.
private func fanFeathers(count: Int, baseY: Double, inner: Double, outer: Double, width: Double, spreadDeg: Double) -> [OlympusPolygon] {
    var result: [OlympusPolygon] = []
    let n = max(1, count)
    for i in 0..<n {
        let t = n == 1 ? 0.5 : Double(i) / Double(n - 1)
        let angle = (t - 0.5) * spreadDeg
        let rad = angle * OlympusGeometry.deg
        let length = outer - inner
        let mid = inner + length / 2
        // Local ellipse with its long axis along Y, then rotate by `angle`
        // around the base and translate so the petal starts at (0, baseY).
        let local = OlympusGeometry.ellipse(origin: .zero, ax: o2(1, 0), ay: o2(0, 1),
                                             rx: width / 2, ry: length / 2, samples: 18)
        let rotated = OlympusGeometry.rotated(local, degrees: -angle)
        let pts = rotated.map { p in
            OlympusVec2(x: sin(rad) * mid + p.x, y: baseY + cos(rad) * mid + p.y)
        }
        result.append(OlympusGeometry.normalized(pts))
    }
    return result
}

/// Zig-zag crown: a band plus triangular peaks.
private func pointedCrown(count: Int, width: Double, baseY: Double, peakHeight: Double) -> [OlympusPolygon] {
    var result: [OlympusPolygon] = []
    let n = max(1, count)
    let step = width / Double(n)
    for i in 0..<n {
        let x0 = -width / 2 + step * Double(i)
        let x1 = x0 + step
        let apexX = (x0 + x1) / 2 + (i % 2 == 0 ? 0 : 0)
        result.append(OlympusGeometry.normalized([
            o2(x0, baseY), o2(apexX, baseY + peakHeight * (i % 2 == 0 ? 1.0 : 0.78)), o2(x1, baseY),
        ]))
    }
    return result
}

/// Thin triangular rays fanning from a crest arc.
private func rayCrown(count: Int, pivotY: Double, inner: Double, outer: Double, spreadDeg: Double, halfAngleDeg: Double) -> [OlympusPolygon] {
    var result: [OlympusPolygon] = []
    let n = max(1, count)
    for i in 0..<n {
        let t = n == 1 ? 0.5 : Double(i) / Double(n - 1)
        let a = (t - 0.5) * spreadDeg * OlympusGeometry.deg
        let a0 = a - halfAngleDeg * OlympusGeometry.deg
        let a1 = a + halfAngleDeg * OlympusGeometry.deg
        result.append(OlympusGeometry.normalized([
            o2(sin(a0) * inner, pivotY + cos(a0) * inner),
            o2(sin(a) * outer, pivotY + cos(a) * outer),
            o2(sin(a1) * inner, pivotY + cos(a1) * inner),
        ]))
    }
    return result
}

/// Stylised flame shapes. Each flame is a pointed teardrop rising from baseY.
private func flameCluster(count: Int, baseY: Double, height: Double, spread: Double) -> [OlympusPolygon] {
    var result: [OlympusPolygon] = []
    let n = max(1, count)
    for i in 0..<n {
        let t = n == 1 ? 0.5 : Double(i) / Double(n - 1)
        let angle = (t - 0.5) * spread * OlympusGeometry.deg
        let h = height * (i == n / 2 ? 1.0 : 0.78)
        let w = height * 0.40
        // teardrop in local coords (origin at its base, rising up)
        let local: OlympusPolygon = [
            o2(0, 0), o2(-w, h * 0.36), o2(-w * 0.72, h * 0.68),
            o2(-w * 0.30, h * 0.84), o2(0, h),
            o2(w * 0.26, h * 0.78), o2(w * 0.58, h * 0.72),
            o2(w, h * 0.38),
        ]
        let rotated = OlympusGeometry.rotated(local, degrees: angle / OlympusGeometry.deg * 0.55)
        let cx = (t - 0.5) * spread * 0.9
        let pts = rotated.map { o2($0.x + cx, $0.y + baseY) }
        result.append(OlympusGeometry.normalized(pts))
    }
    return result
}

/// Stylised wheat ears: stalks plus grain ellipses.
private func wheatStalks(baseY: Double, height: Double, spreadDeg: Double) -> [OlympusPolygon] {
    var result: [OlympusPolygon] = []
    for i in -1...1 {
        let angle = Double(i) * spreadDeg * 0.5 * OlympusGeometry.deg
        let topX = sin(angle) * height * 0.9
        let topY = baseY + cos(angle) * height
        result.append(OlympusGeometry.normalized([
            o2(-3 + Double(i) * 2, baseY), o2(3 + Double(i) * 2, baseY),
            o2(topX + 3, topY), o2(topX - 3, topY),
        ]))
        for k in 0..<4 {
            let f = 0.48 + Double(k) * 0.15
            let gx = topX * f
            let gy = baseY + (topY - baseY) * f
            let grain = OlympusGeometry.ellipse(origin: .zero, ax: o2(1, 0), ay: o2(0, 1),
                                                 rx: 8, ry: 15, samples: 14)
            let rotated = OlympusGeometry.rotated(grain, degrees: Double(i) * 9 + (k % 2 == 0 ? -18 : 18))
            result.append(OlympusGeometry.normalized(rotated.map { o2($0.x + gx, $0.y + gy) }))
        }
    }
    return result
}

/// A crescent crown formed by two arcs (opening upwards).
private func crescent(centerX: Double, centerY: Double, outer: Double, inner: Double, shiftY: Double) -> OlympusPolygon {
    var pts: OlympusPolygon = []
    let n = 26
    // outer arc: lower half plus horns reaching up
    for i in 0...n {
        let a = Double.pi * (0.08 + 0.84 * Double(i) / Double(n))
        let x = centerX + cos(a) * outer
        let y = centerY + sin(a) * outer * 0.72
        pts.append(o2(x, y))
    }
    for i in stride(from: n, through: 0, by: -1) {
        let a = Double.pi * (0.08 + 0.84 * Double(i) / Double(n))
        let x = centerX + cos(a) * inner
        let y = centerY - shiftY + sin(a) * inner * 0.72
        pts.append(o2(x, y))
    }
    return OlympusGeometry.normalized(pts)
}

/// A side wing (three feather scallops) rooted near the top of the head.
private func wing(rootX: Double, rootY: Double, length: Double, height: Double, side: Double) -> OlympusPolygon {
    let dir = side
    let pts: OlympusPolygon = [
        o2(rootX, rootY),
        o2(rootX + dir * length * 0.30, rootY + height * 0.55),
        o2(rootX + dir * length * 0.62, rootY + height * 0.74),
        o2(rootX + dir * length * 0.52, rootY + height * 0.42),
        o2(rootX + dir * length * 0.92, rootY + height * 0.32),
        o2(rootX + dir * length * 0.64, rootY + height * 0.08),
        o2(rootX + dir * length, rootY - height * 0.12),
        o2(rootX + dir * length * 0.44, rootY - height * 0.28),
        o2(rootX, rootY - height * 0.22),
    ]
    return OlympusGeometry.normalized(pts)
}
