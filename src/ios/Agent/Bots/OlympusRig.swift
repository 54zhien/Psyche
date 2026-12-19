//
//  OlympusRig.swift
//  Psyche - Greek avatar roster, palette and parametric rig data.
//
//  A god is data: a palette plus a list of 3D parts (ellipsoid lobes, an
//  extruded accessory such as Zeus's crown, an extruded prop such as his
//  bolt, and two ellipsoid hands). The renderer itself knows nothing about
//  Zeus — adding Poseidon or Athena means adding a case and a rig here.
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

/// Three flat inks per avatar: the body, the light facial fill (eyes), and
/// the accent used by props / crowns. No gradients, strokes or shading.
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
}

// MARK: - Rig

struct OlympusEyePlacement: Equatable, Sendable {
    var gap: Double
    var y: Double
    var z: Double
    var width: Double
    var height: Double
}

enum OlympusPartRole: Hashable, Sendable {
    case body
    case accessory
    case prop
    case handLeft
    case handRight
}

enum OlympusShape: Equatable, Sendable {
    /// Ellipsoid in the part's local space (body lobes, hands, optional
    /// accessory blobs).
    case ellipsoid(center: OlympusVec3, radii: OlympusVec3)

    /// Flat-in-model polygons extruded along Z, placed at `planeZ`.
    /// Used for the crown; each outline becomes a small solid.
    case planarOutlines(polygons: [OlympusPolygon], planeZ: Double, halfThickness: Double)

    /// A single outline extruded around its own centre, with a base rotation
    /// and scale. `pose.propRotation` adds to `rotationZDegrees`. Used for
    /// held props such as Zeus's bolt.
    case prop(
        outline: OlympusPolygon,
        center: OlympusVec3,
        rotationZDegrees: Double,
        scale: OlympusVec3,
        halfThickness: Double
    )
}

struct OlympusPart: Equatable, Sendable {
    let role: OlympusPartRole
    let ink: OlympusInk
    let shape: OlympusShape
}

struct OlympusRig: Equatable, Sendable {
    let parts: [OlympusPart]
    let eyes: OlympusEyePlacement
}

// MARK: - Roster

/// The available Greek avatars. The raw value is the canonical token suffix:
/// `SOUL.md` stores `icon: "greek:<rawValue>"`.
enum OlympusGod: String, CaseIterable, Identifiable, Sendable {
    case zeus

    static let tokenPrefix = "greek:"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zeus: return "Zeus"
        }
    }

    var title: String {
        switch self {
        case .zeus: return "King of Olympus"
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
        case .zeus:
            return OlympusPalette(
                body: OlympusRGB(hex: 0x4B5BEF),
                ivory: OlympusRGB(hex: 0xFFF7E8),
                accent: OlympusRGB(hex: 0xF5B93B)
            )
        }
    }

    var rig: OlympusRig {
        switch self {
        case .zeus: return Self.zeusRig
        }
    }

    // MARK: Zeus

    private static let zeusRig: OlympusRig = {
        let body: [OlympusPart] = [
            // Storm-cloud body: a central mass, three crown bumps and two
            // side shoulders. All body cones share one fill, so overlaps
            // union into a single cloud silhouette.
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(0, 4, 0), radii: o3(98, 88, 82))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(-52, 62, 2), radii: o3(50, 50, 46))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(4, 78, 4), radii: o3(56, 50, 50))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(55, 60, 2), radii: o3(48, 46, 44))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(-86, 6, 0), radii: o3(38, 50, 42))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(86, 4, 0), radii: o3(36, 48, 40))),
            // Three lower lobes read as the beard at large sizes and as a
            // scalloped cloud bottom at 18pt.
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(-34, -72, 4), radii: o3(38, 42, 38))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(0, -92, 6), radii: o3(40, 46, 40))),
            OlympusPart(role: .body, ink: .body, shape: .ellipsoid(center: o3(34, -72, 4), radii: o3(38, 42, 38))),
        ]

        // A clean three-point gold crown resting on the top cloud bump.
        // Drawn as extruded planks at z = 86 so it stays in front of the
        // body yet moves with it in 3D.
        let crown: [OlympusPolygon] = [
            [o2(-42, 122), o2(-45, 128), o2(-45, 134), o2(-39, 139),
             o2(39, 139), o2(45, 134), o2(45, 128), o2(42, 122)],
            [o2(-39, 139), o2(-40, 150), o2(-27, 153), o2(-15, 139)],
            [o2(39, 139), o2(40, 150), o2(27, 153), o2(15, 139)],
            [o2(0, 171), o2(10, 154), o2(13, 139), o2(-13, 139), o2(-10, 154)],
        ]
        let crownPart = OlympusPart(
            role: .accessory,
            ink: .accent,
            shape: .planarOutlines(polygons: crown, planeZ: 86, halfThickness: 2)
        )

        // Classic zig-zag lightning bolt, extruded for thickness. The right
        // hand is drawn after it and covers the lower tip, reading as a grip.
        let boltOutline: OlympusPolygon = [
            o2(0.15, 1.0), o2(-0.55, 0.0), o2(-0.10, 0.0),
            o2(-0.20, -1.0), o2(0.55, 0.12), o2(0.10, 0.12),
        ]
        let boltScale = 1.05
        let boltPart = OlympusPart(
            role: .prop,
            ink: .accent,
            shape: .prop(
                outline: boltOutline,
                center: o3(160, 12, 16),
                rotationZDegrees: -10,
                scale: o3(boltScale * 52, boltScale * 62, boltScale),
                halfThickness: 7
            )
        )

        // Two detached round "cloud" hands. The right one sits over the
        // bolt's base; the left one floats free and does the waving.
        let hands: [OlympusPart] = [
            OlympusPart(role: .handLeft, ink: .body, shape: .ellipsoid(center: o3(-139, -42, 0), radii: o3(21, 22, 19))),
            OlympusPart(role: .handRight, ink: .body, shape: .ellipsoid(center: o3(138, -38, 10), radii: o3(21, 22, 19))),
        ]

        return OlympusRig(
            parts: body + [crownPart, boltPart] + hands,
            eyes: OlympusEyePlacement(gap: 34, y: 28, z: 82, width: 22, height: 47)
        )
    }()
}

// MARK: - Terse constructors for rig literals

private func o2(_ x: Double, _ y: Double) -> OlympusVec2 {
    OlympusVec2(x: x, y: y)
}

private func o3(_ x: Double, _ y: Double, _ z: Double) -> OlympusVec3 {
    OlympusVec3(x: x, y: y, z: z)
}
