//
//  GrokAvatarCatalog.swift
//  Psyche - Grok Bot avatar identities and the official color table.
//
//  Official Grok Bots are single-ink, flat-color characters with cutout eyes:
//  one color paints the body and every decor part, while the eyes are holes
//  showing the page background. The 11 colors below come from the Grok Bot
//  0.78.1 client bundle, corroborated by the SDK palette and the gateway API:
//
//    black  brown  red  orange  yellow  green  cyan  blue  violet  magenta  gray
//
//  Black is the default avatar color and is excluded from the random pool.
//  Brown/red/orange/yellow/green/cyan/blue/violet/magenta/gray are the ten
//  random-pool colors, in picker order.
//
//  A stored icon token has the form `grok:<shape>:<color>`
//  (e.g. `grok:cloud:orange`). `grok:<shape>` is accepted and resolves to the
//  official default black. Shape aliases (`heart`, `star`, `hexagon`, `blob`,
//  `spark`) are accepted for convenience and canonicalize on write.
//
//  Foundation only so the standalone CI checks compile it without SwiftUI.
//

import Foundation

// MARK: - Color

struct GrokRGB: Equatable, Hashable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255
        self.g = Double((hex >> 8) & 0xFF) / 255
        self.b = Double(hex & 0xFF) / 255
    }

    /// Upper-case `#RRGGBB` for docs, contact sheets and diagnostics.
    var hexString: String {
        let rr = max(0, min(255, Int((r * 255).rounded())))
        let gg = max(0, min(255, Int((g * 255).rounded())))
        let bb = max(0, min(255, Int((b * 255).rounded())))
        return String(format: "#%02X%02X%02X", rr, gg, bb)
    }
}

// MARK: - Colorways

struct GrokColorway: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
    let body: GrokRGB

    var hex: String { body.hexString }
}

enum GrokColorways {
    /// The official default for a Bot without an explicit color.
    static let defaultID = "black"

    /// Picker order from the Grok Bot client. All eleven are official; the
    /// ten non-black colors form the random pool.
    static let all: [GrokColorway] = [
        GrokColorway(id: "black", displayName: "Black", body: GrokRGB(hex: 0x000000)),
        GrokColorway(id: "brown", displayName: "Brown", body: GrokRGB(hex: 0x936439)),
        GrokColorway(id: "red", displayName: "Red", body: GrokRGB(hex: 0xFF263C)),
        GrokColorway(id: "orange", displayName: "Orange", body: GrokRGB(hex: 0xFF6700)),
        GrokColorway(id: "yellow", displayName: "Yellow", body: GrokRGB(hex: 0xFF9800)),
        GrokColorway(id: "green", displayName: "Green", body: GrokRGB(hex: 0x00C972)),
        GrokColorway(id: "cyan", displayName: "Cyan", body: GrokRGB(hex: 0x00BCA6)),
        GrokColorway(id: "blue", displayName: "Blue", body: GrokRGB(hex: 0x1084FE)),
        GrokColorway(id: "violet", displayName: "Violet", body: GrokRGB(hex: 0x9159FE)),
        GrokColorway(id: "magenta", displayName: "Magenta", body: GrokRGB(hex: 0xFF309B)),
        GrokColorway(id: "gray", displayName: "Gray", body: GrokRGB(hex: 0x777777)),
    ]

    static let defaultColorway: GrokColorway = all[0]

    static func named(_ raw: String) -> GrokColorway? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first { $0.id == key }
    }
}

// MARK: - Shape token aliases

extension GrokShape {
    /// Official shape names are camelCase (`heartChubby`, `starFlower`);
    /// match case-insensitively and accept the recipe aliases plus the
    /// common English spelling `horseshoe` for `arch`.
    init?(token raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let exact = GrokShape.allCases.first(where: { $0.rawValue.lowercased() == key }) {
            self = exact
            return
        }
        switch key {
        case "blob", "spherewide": self = .sphere
        case "spark": self = .sparkle
        case "star": self = .star6
        case "heart": self = .heartChubby
        case "hexagon": self = .hex
        case "horseshoe": self = .arch
        default: return nil
        }
    }

    /// Display label for pickers, e.g. `heartChubby` → `Heart Chubby`.
    var displayName: String {
        switch self {
        case .sphere: return "Sphere"
        case .cloud: return "Cloud"
        case .square: return "Square"
        case .sparkle: return "Sparkle"
        case .clover: return "Clover"
        case .heartChubby: return "Heart"
        case .starFlower: return "Star Flower"
        case .teardrop: return "Teardrop"
        case .tablet: return "Tablet"
        case .wedge: return "Wedge"
        case .house: return "House"
        case .star6: return "Star"
        case .pebble: return "Pebble"
        case .bean: return "Bean"
        case .egg: return "Egg"
        case .squircle: return "Squircle"
        case .capsule: return "Capsule"
        case .cylinder: return "Cylinder"
        case .hex: return "Hexagon"
        case .gem: return "Gem"
        case .crystal: return "Crystal"
        case .shield: return "Shield"
        case .dome: return "Dome"
        case .arch: return "Arch"
        case .leaf: return "Leaf"
        }
    }
}

// MARK: - Identity

struct GrokAvatarIdentity: Equatable, Hashable, Sendable {
    let shape: GrokShape
    let colorway: GrokColorway

    init(shape: GrokShape, colorway: GrokColorway) {
        self.shape = shape
        self.colorway = colorway
    }

    init(shape: GrokShape, colorID: String = GrokColorways.defaultID) {
        self.shape = shape
        self.colorway = GrokColorways.named(colorID) ?? GrokColorways.defaultColorway
    }

    /// Canonical token stored in SOUL.md frontmatter (`icon`).
    var token: String { "grok:\(shape.rawValue):\(colorway.id)" }

    /// Parse `grok:<shape>:<color>` or `grok:<shape>` from a stored icon.
    /// Returns nil for emoji, images and every other icon form.
    static func parse(icon: String) -> GrokAvatarIdentity? {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 5, trimmed.lowercased().hasPrefix("grok:") else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard (parts.count == 2 || parts.count == 3),
              parts[0].lowercased() == "grok",
              let shape = GrokShape(token: parts[1]) else { return nil }
        if parts.count == 3, !parts[2].isEmpty {
            guard let color = GrokColorways.named(parts[2]) else { return nil }
            return GrokAvatarIdentity(shape: shape, colorway: color)
        }
        return GrokAvatarIdentity(shape: shape, colorway: GrokColorways.defaultColorway)
    }
}
