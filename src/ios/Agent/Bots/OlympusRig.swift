//
//  OlympusRig.swift
//  Psyche - Greek avatar roster, palette and parametric rig data.
//
//  Every god is data: a flat two-ink palette (body + embedded accent) and a
//  small set of 3D parts: ellipsoid body lobes and an extruded accent
//  headpiece. Crowns, wreaths, emblems and identity motifs are all part of
//  `accessory`; their roots are authored below the body's top silhouette so
//  the accent reads as part of the creature instead of floating above it.
//  There are no held props and no hands. The renderer knows nothing about any
//  individual god, so adding a figure means adding a palette and a rig here.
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
/// accent used by embedded headpieces and decor. No gradients, strokes or shading.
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
        return luminance < 0.34 ? .accent : .body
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

struct OlympusRig: Equatable, Sendable {
    let body: [OlympusLobe]
    /// Flat-in-model accent polygons extruded at `accessoryZ`. Headpieces and
    /// body emblems share this layer; roots overlap the body silhouette.
    let accessory: [OlympusPolygon]
    let accessoryZ: Double
    let eyes: OlympusEyePlacement
    /// Horizontal optical offset in model units. Zero for all roster gods now
    /// that no prop pulls the composition to the right.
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
        case .demeter: return OlympusPalette(body: OlympusRGB(hex: 0xB98A3C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xFFDD7A))
        case .athena: return OlympusPalette(body: OlympusRGB(hex: 0x5D7F78), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF2C14E))
        case .apollo: return OlympusPalette(body: OlympusRGB(hex: 0xE2923A), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xFFCF5C))
        case .artemis: return OlympusPalette(body: OlympusRGB(hex: 0x6F95AD), ivory: OlympusRGB(hex: 0xF5FAFD), accent: OlympusRGB(hex: 0xE2B85C))
        case .ares: return OlympusPalette(body: OlympusRGB(hex: 0xB6453C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF2C14E))
        case .aphrodite: return OlympusPalette(body: OlympusRGB(hex: 0xD9789A), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF3B36A))
        case .hephaestus: return OlympusPalette(body: OlympusRGB(hex: 0xA75D2B), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF0B35A))
        case .hermes: return OlympusPalette(body: OlympusRGB(hex: 0x2F9E7C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0xF5D27A))
        case .dionysus: return OlympusPalette(body: OlympusRGB(hex: 0x7A4C9C), ivory: OlympusRGB(hex: 0xFFF7E8), accent: OlympusRGB(hex: 0x9BCB6B))
        case .hades: return OlympusPalette(body: OlympusRGB(hex: 0x5648AC), ivory: OlympusRGB(hex: 0xF2EEFF), accent: OlympusRGB(hex: 0xA98BFF))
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

    private static let standardEyes = OlympusEyePlacement(gap: 34, y: 26, z: 82)

    // MARK: Zeus — storm cloud, deeply embedded three-point crown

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
            // Crown band buried across the top lobe (y 105...125 vs head top 128).
            roundedBand(width: 98, height: 20, y: 115),
            // Side points start inside the band.
            normalized([o2(-56, 104), o2(-44, 156), o2(-28, 108)]),
            normalized([o2(56, 104), o2(44, 156), o2(28, 108)]),
            // Tall centre point rooted at y = 106, deep in the head.
            normalized([
                o2(-17, 106), o2(-15, 136), o2(-7, 158), o2(0, 182),
                o2(7, 158), o2(15, 136), o2(17, 106),
            ]),
        ]
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 86,
            eyes: OlympusEyePlacement(gap: 34, y: 28, z: 82), balanceX: 0
        )
    }()

    // MARK: Hera — peacock fan crown fused to the head

    private static let heraRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 88, 80, main: true),
            OlympusLobe(-74, 0, 0, 36, 48, 38),
            OlympusLobe(74, 0, 0, 36, 48, 38),
            OlympusLobe(0, 72, 2, 44, 36, 40),
        ]
        var crown = fanFeathers(count: 5, baseY: 84, inner: 2, outer: 82, width: 32, spreadDeg: 118)
        // Band sits across the top lobe, well under the crown roots.
        crown.append(roundedBand(width: 80, height: 18, y: 92))
        // Peacock "eyes": round knobs at the fan tips (same-ink union bumps).
        for i in 0..<5 {
            let t = Double(i) / 4.0
            let angle = (t - 0.5) * 118 * OlympusGeometry.deg
            crown.append(circle(center: o2(sin(angle) * 84, 84 + cos(angle) * 84), radius: 7.5, samples: 16))
        }
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: 0
        )
    }()

    // MARK: Poseidon — wave-crest crown rooted in the brow

    private static let poseidonRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 96, 84, 82, main: true),
            OlympusLobe(-62, -58, 2, 36, 42, 38),
            OlympusLobe(0, -76, 4, 40, 46, 40),
            OlympusLobe(62, -58, 2, 36, 42, 38),
            OlympusLobe(-30, 68, 0, 36, 32, 34),
            OlympusLobe(30, 68, 0, 36, 32, 34),
        ]
        var crown: [OlympusPolygon] = [
            roundedBand(width: 88, height: 16, y: 90),
            waveCurl(cx: 0, baseY: 80, width: 54, height: 66, flip: false),
            waveCurl(cx: -32, baseY: 80, width: 42, height: 50, flip: true),
            waveCurl(cx: 32, baseY: 80, width: 42, height: 50, flip: false),
        ]
        crown.removeAll { $0.isEmpty }
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 28, z: 82), balanceX: 0
        )
    }()

    // MARK: Demeter — wheat sheaf crown, stalks rooted under the brow

    private static let demeterRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-68, -8, 0, 34, 42, 36),
            OlympusLobe(68, -8, 0, 34, 42, 36),
            OlympusLobe(-32, -68, 2, 32, 34, 32),
            OlympusLobe(32, -68, 2, 32, 34, 32),
        ]
        var crown = wheatStalks(baseY: 72, height: 98, spreadDeg: 36)
        crown.append(roundedBand(width: 82, height: 16, y: 80))
        // A shorter middle ear ties the three stalks into one sheaf.
        crown.append(roundedBand(width: 9, height: 56, y: 104))
        for k in 0..<3 {
            crown.append(leaf(x: 0, y: 116 + Double(k) * 15, rx: 9, ry: 14, degrees: 0))
        }
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
        )
    }()

    // MARK: Athena — olive wreath wrapped around the owl tufts

    private static let athenaRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-62, 74, 2, 30, 40, 32),
            OlympusLobe(62, 74, 2, 30, 40, 32),
            OlympusLobe(-40, -68, 2, 34, 36, 34),
            OlympusLobe(40, -68, 2, 34, 36, 34),
        ]
        var crown: [OlympusPolygon] = [roundedBand(width: 70, height: 14, y: 88)]
        // Laurel leaves hug the head contour, riding up over the two tufts.
        let count = 9
        for i in 0..<count {
            let t = Double(i) / Double(count - 1)
            let x = (t - 0.5) * 128
            let spread = abs(x) / 64
            let y = 86 + 26 * pow(spread, 1.5)
            let side: Double = x < 0 ? -1 : 1
            let angle = -side * (14 + 38 * spread)
            crown.append(leaf(x: x, y: y + 8, rx: 9.5, ry: 20, degrees: angle))
        }
        // Central olive sprig sits in the valley between the tufts.
        crown.append(leaf(x: 0, y: 110, rx: 9, ry: 22, degrees: 0))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: 0
        )
    }()

    // MARK: Apollo — sun-ray crown with lyre emblem

    private static let apolloRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-64, -10, 0, 34, 40, 36),
            OlympusLobe(64, -10, 0, 34, 40, 36),
            OlympusLobe(0, 70, 2, 32, 28, 30),
        ]
        var crown = rayCrown(count: 7, pivotY: 48, inner: 46, outer: 122, spreadDeg: 150, halfAngleDeg: 8)
        // A low sun-disc cap ties the ray roots together inside the head.
        crown.append(roundedBand(width: 68, height: 16, y: 92))
        // Lyre folded into the belly as a flat accent emblem.
        let lyre: [OlympusPolygon] = [
            bar(x: -0.48, y: 0.02, w: 0.12, h: 1.25),
            bar(x: 0.48, y: 0.02, w: 0.12, h: 1.25),
            bar(x: 0, y: 0.62, w: 1.08, h: 0.12),
            bar(x: 0, y: -0.62, w: 1.04, h: 0.16),
            bar(x: -0.20, y: 0.02, w: 0.05, h: 1.0),
            bar(x: 0, y: 0.02, w: 0.05, h: 1.0),
            bar(x: 0.20, y: 0.02, w: 0.05, h: 1.0),
        ]
        crown.append(contentsOf: emblem(lyre, center: o2(0, -46), scaleX: 21, scaleY: 25))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
        )
    }()

    // MARK: Artemis — crescent moon sinking into the crown of the head

    private static let artemisRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-66, 0, 0, 34, 44, 36),
            OlympusLobe(66, 0, 0, 34, 44, 36),
            OlympusLobe(-30, -66, 2, 30, 34, 32),
            OlympusLobe(30, -66, 2, 30, 34, 32),
        ]
        // The crescent's legs drop to y ≈ 53, deep inside the body; its inner
        // arc crosses the head top, so the moon reads as a notch of the body.
        let crown: [OlympusPolygon] = [
            crescent(centerX: 0, centerY: 86, outer: 64, inner: 50, shiftY: 42),
        ]
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: 0
        )
    }()

    // MARK: Ares — mo-hawk plume and brow band on the helmet brow

    private static let aresRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 94, 86, 82, main: true),
            OlympusLobe(-82, 4, 0, 42, 50, 44),
            OlympusLobe(82, 4, 0, 42, 50, 44),
            OlympusLobe(-34, -70, 2, 36, 38, 36),
            OlympusLobe(34, -70, 2, 36, 38, 36),
        ]
        var crown = fanFeathers(count: 5, baseY: 72, inner: 4, outer: 66, width: 24, spreadDeg: 54)
        crown.append(roundedBand(width: 84, height: 18, y: 78))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 26, z: 82), balanceX: 0
        )
    }()

    // MARK: Aphrodite — scallop shell crown with hand-mirror emblem

    private static let aphroditeRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-70, -6, 0, 34, 42, 36),
            OlympusLobe(70, -6, 0, 34, 42, 36),
            OlympusLobe(0, -70, 2, 34, 36, 32),
        ]
        var crown = fanFeathers(count: 5, baseY: 74, inner: 4, outer: 58, width: 40, spreadDeg: 138)
        crown.append(roundedBand(width: 80, height: 16, y: 78))
        let mirror: [OlympusPolygon] = [
            circle(center: o2(0, 0.36), radius: 0.46, samples: 24),
            bar(x: 0, y: -0.55, w: 0.16, h: 0.74),
            circle(center: o2(0, -0.95), radius: 0.12, samples: 12),
        ]
        crown.append(contentsOf: emblem(mirror, center: o2(0, -46), scaleX: 20, scaleY: 24))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
        )
    }()

    // MARK: Hephaestus — anvil crown with hammer emblem

    private static let hephaestusRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 94, 86, 82, main: true),
            OlympusLobe(-80, -8, 0, 40, 46, 42),
            OlympusLobe(80, -8, 0, 40, 46, 42),
            OlympusLobe(-36, -68, 2, 36, 38, 36),
            OlympusLobe(36, -68, 2, 36, 38, 36),
        ]
        // Anvil assembled from overlapping blocks: foot buried at y 69...83,
        // waist, top block, left horn and right heel.
        let crown: [OlympusPolygon] = [
            roundedBar(width: 96, height: 14, radius: 4, samples: 4).map { p in o2(p.x, p.y + 76) },
            bar(x: 0, y: 92, w: 34, h: 30),
            roundedBar(width: 86, height: 16, radius: 4, samples: 4).map { p in o2(p.x + 4, p.y + 114) },
            normalized([o2(-36, 105), o2(-78, 111), o2(-36, 123)]),
            roundedBar(width: 14, height: 12, radius: 3, samples: 4).map { p in o2(p.x + 50, p.y + 114) },
        ]
        var all = crown
        let hammer: [OlympusPolygon] = [
            bar(x: 0, y: -0.22, w: 0.13, h: 1.5),
            roundedBar(width: 0.96, height: 0.34, radius: 0.10, samples: 4).map { p in o2(p.x, p.y + 0.62) },
            normalized([o2(-0.48, 0.62), o2(-0.36, 0.45), o2(-0.38, 0.79)]),
            normalized([o2(0.48, 0.62), o2(0.36, 0.45), o2(0.38, 0.79)]),
        ]
        all.append(contentsOf: emblem(hammer, center: o2(0, -44), scaleX: 20, scaleY: 26))
        return OlympusRig(
            body: body, accessory: all, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 26, z: 82), balanceX: 0
        )
    }()

    // MARK: Hermes — winged cap with caduceus emblem

    private static let hermesRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-68, -4, 0, 32, 40, 34),
            OlympusLobe(68, -4, 0, 32, 40, 34),
            OlympusLobe(0, -68, 2, 32, 34, 30),
        ]
        var crown: [OlympusPolygon] = []
        crown.append(wing(rootX: -20, rootY: 72, length: 92, height: 58, side: -1))
        crown.append(wing(rootX: 20, rootY: 72, length: 92, height: 58, side: 1))
        crown.append(roundedBand(width: 70, height: 16, y: 78))
        let caduceus: [OlympusPolygon] = [
            bar(x: 0, y: -0.12, w: 0.09, h: 1.76),
            circle(center: o2(0, 0.80), radius: 0.15, samples: 16),
            wing(rootX: -0.05, rootY: 0.62, length: 0.42, height: 0.26, side: -1),
            wing(rootX: 0.05, rootY: 0.62, length: 0.42, height: 0.26, side: 1),
            normalized([o2(0, 0.32), o2(0.16, 0.12), o2(0, -0.08), o2(-0.16, 0.12)]),
        ]
        crown.append(contentsOf: emblem(caduceus, center: o2(0, -46), scaleX: 20, scaleY: 25))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
        )
    }()

    // MARK: Dionysus — vine-and-pinecone crown with hanging grape bunches

    private static let dionysusRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 90, 86, 80, main: true),
            OlympusLobe(-68, -10, 0, 36, 44, 38),
            OlympusLobe(68, -10, 0, 36, 44, 38),
            OlympusLobe(-30, -72, 2, 30, 34, 32),
            OlympusLobe(0, -84, 4, 32, 34, 32),
            OlympusLobe(30, -72, 2, 30, 34, 32),
        ]
        var crown = fanFeathers(count: 4, baseY: 72, inner: 4, outer: 46, width: 26, spreadDeg: 112)
        // Thyrsus finial folded into the crown: a tall pinecone tip rooted at y 82.
        crown.append(normalized([
            o2(0, 154), o2(10, 138), o2(15, 120), o2(16, 102),
            o2(10, 88), o2(0, 80), o2(-10, 88), o2(-16, 102),
            o2(-15, 120), o2(-10, 138),
        ]))
        crown.append(roundedBand(width: 80, height: 16, y: 78))
        // Hanging grape bunches at both temples, touching the band/head edge.
        for side in [-1.0, 1.0] {
            crown.append(circle(center: o2(side * 43, 76), radius: 8, samples: 14))
            crown.append(circle(center: o2(side * 51, 64), radius: 7.5, samples: 14))
            crown.append(circle(center: o2(side * 37, 62), radius: 7.5, samples: 14))
            crown.append(circle(center: o2(side * 46, 52), radius: 7, samples: 14))
        }
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
        )
    }()

    // MARK: Hades — crystal crown sunk into the hooded shadow

    private static let hadesRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 92, 88, 82, main: true),
            OlympusLobe(-58, 64, 0, 38, 46, 40),
            OlympusLobe(58, 64, 0, 38, 46, 40),
            OlympusLobe(-30, -72, 2, 36, 40, 36),
            OlympusLobe(30, -72, 2, 36, 40, 36),
        ]
        let crown: [OlympusPolygon] = [
            roundedBand(width: 76, height: 16, y: 92),
            // Five crystal shards; roots at y 76...84 sit inside the head.
            normalized([o2(0, 180), o2(17, 122), o2(0, 82), o2(-17, 122)]),
            normalized([o2(-26, 152), o2(-40, 108), o2(-28, 78), o2(-16, 110)]),
            normalized([o2(26, 152), o2(40, 108), o2(28, 78), o2(16, 110)]),
            normalized([o2(-48, 132), o2(-62, 100), o2(-51, 74), o2(-39, 99)]),
            normalized([o2(48, 132), o2(62, 100), o2(51, 74), o2(39, 99)]),
        ]
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 32, y: 24, z: 82), balanceX: 0
        )
    }()

    // MARK: Persephone — pomegranate nested in leaves

    private static let persephoneRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 86, 84, 78, main: true),
            OlympusLobe(-66, -4, 0, 32, 40, 34),
            OlympusLobe(66, -4, 0, 32, 40, 34),
            OlympusLobe(0, -68, 2, 34, 34, 30),
        ]
        var crown = fanFeathers(count: 4, baseY: 70, inner: 4, outer: 50, width: 30, spreadDeg: 140)
        crown.append(roundedBand(width: 74, height: 16, y: 76))
        // Pomegranate fruit sits in the head (bottom at y 75, head top 84)
        // with a pointed calyx.
        crown.append(circle(center: o2(0, 102), radius: 27, samples: 26))
        crown.append(normalized([
            o2(-11, 124), o2(-13, 142), o2(-5, 131), o2(0, 148),
            o2(5, 131), o2(13, 142), o2(11, 124),
        ]))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: OlympusEyePlacement(gap: 34, y: 24, z: 82), balanceX: 0
        )
    }()

    // MARK: Hestia — hearth bowl and flame crown

    private static let hestiaRig: OlympusRig = {
        let body: [OlympusLobe] = [
            OlympusLobe(0, 0, 0, 88, 86, 80, main: true),
            OlympusLobe(-40, 66, 2, 38, 40, 38),
            OlympusLobe(40, 66, 2, 38, 40, 38),
            OlympusLobe(-32, -68, 2, 32, 34, 32),
            OlympusLobe(32, -68, 2, 32, 34, 32),
        ]
        var crown = flameCluster(count: 3, baseY: 78, height: 80, spread: 50)
        // Hearth bowl band crossing the two side lobes and dipping into the centre.
        crown.append(roundedBand(width: 76, height: 18, y: 84))
        return OlympusRig(
            body: body, accessory: crown, accessoryZ: 84,
            eyes: standardEyes, balanceX: 0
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

private func roundedBar(width: Double, height: Double, radius: Double, samples: Int = 6) -> OlympusPolygon {
    OlympusGeometry.roundedBar(width: width, height: height, radius: radius, samples: samples)
}

/// A flat bar outline.
private func bar(x: Double, y: Double, w: Double, h: Double) -> OlympusPolygon {
    normalized([
        o2(x - w / 2, y - h / 2), o2(x + w / 2, y - h / 2),
        o2(x + w / 2, y + h / 2), o2(x - w / 2, y + h / 2),
    ])
}

/// Horizontal band in model XY; y is the centre of the band.
private func roundedBand(width: Double, height: Double, y: Double) -> OlympusPolygon {
    let pts = OlympusGeometry.roundedRect(width: width, height: height, radius: height / 2, cornerSamples: 5)
    return normalized(pts.map { OlympusVec2(x: $0.x, y: $0.y + y) })
}

/// A single leaf / grain ellipse in model space, centred at (x, y).
private func leaf(x: Double, y: Double, rx: Double, ry: Double, degrees: Double) -> OlympusPolygon {
    let base = OlympusGeometry.ellipse(origin: .zero, ax: o2(1, 0), ay: o2(0, 1), rx: rx, ry: ry, samples: 16)
    return normalized(OlympusGeometry.rotated(base, degrees: degrees).map { o2($0.x + x, $0.y + y) })
}

/// Maps normalised motif outlines into a flat emblem on the body.
private func emblem(_ outlines: [OlympusPolygon], center: OlympusVec2, scaleX: Double, scaleY: Double) -> [OlympusPolygon] {
    outlines.map { outline in
        normalized(outline.map { o2(center.x + $0.x * scaleX, center.y + $0.y * scaleY) })
    }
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

/// A curling wave crest with its root buried at `baseY`.
private func waveCurl(cx: Double, baseY: Double, width: Double, height: Double, flip: Bool) -> OlympusPolygon {
    let pts: [(Double, Double)] = [
        (0.12, 0.0), (0.36, 0.26), (0.38, 0.54), (0.20, 0.78),
        (-0.08, 0.93), (-0.38, 0.90), (-0.14, 0.76), (-0.04, 0.60),
        (-0.06, 0.42), (-0.26, 0.22), (-0.34, 0.0),
    ]
    let dir = flip ? -1.0 : 1.0
    let mapped = pts.map { o2(cx + dir * $0.0 * width, baseY + $0.1 * height) }
    return OlympusGeometry.normalized(mapped)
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

/// A crescent crown formed by two arcs.
private func crescent(centerX: Double, centerY: Double, outer: Double, inner: Double, shiftY: Double) -> OlympusPolygon {
    var pts: OlympusPolygon = []
    let n = 26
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

/// A side wing (three feather scallops) rooted inside the head.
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
