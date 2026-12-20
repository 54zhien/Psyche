import Foundation

// MARK: - Flat Greek Catalog (v3 — domain-form clay bodies + body regalia)
//
// Rig specs for all 15 gods. Every god is built from:
//   1. 4–10 clay lobes whose overall silhouette IS its domain symbol
//      (Apollo's sun, Poseidon's water drop, Dionysus's amphora…),
//   2. beveled accent solids for the crown / brow,
//   3. body-level regalia — garments, sashes, pleats, badges and brooches
//      pinned to the body (swing: 0 so they stay on the clay instead of
//      swinging around the crown pivot).
// Coordinates are rig units (+x right, +y up, body radius ~1). The engine
// auto-fits every god into the same 448pt box on the 512 canvas.
//
// Materials: body / bodyLight share the base clay; accent / accentLight are
// the "enamel" ornament tones. No hands, no weapons — decorations grow out
// of the body, brow or crown.

private typealias Rig = FlatGreekRig

private func lobe(
    _ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
    rot: Double = 0, s: Double = 0.27
) -> FlatGreekLobe {
    FlatGreekLobe(x: x, y: y, rx: rx, ry: ry, rotationDegrees: rot, shade: s)
}

private func fPart(
    _ ink: FlatGreekInk = .accent,
    _ polygon: [FlatGreekPoint],
    layer: FlatGreekPartLayer = .front,
    extrude: Bool = true,
    swing: Double = 1,
    name: String = "part"
) -> FlatGreekRigPart {
    FlatGreekRigPart(
        name: name, layer: layer, ink: ink,
        polygon: polygon, extrude: extrude, swing: swing
    )
}

private func backPart(
    _ ink: FlatGreekInk, _ polygon: [FlatGreekPoint],
    extrude: Bool = true, swing: Double = 1, name: String
) -> FlatGreekRigPart {
    fPart(ink, polygon, layer: .back, extrude: extrude, swing: swing, name: name)
}

private func frontPart(
    _ ink: FlatGreekInk, _ polygon: [FlatGreekPoint],
    extrude: Bool = true, name: String
) -> FlatGreekRigPart {
    fPart(ink, polygon, layer: .front, extrude: extrude, swing: 1, name: name)
}

/// Body regalia: front layer, pinned to the clay (no crown-pivot swing).
private func bodyPart(
    _ ink: FlatGreekInk, _ polygon: [FlatGreekPoint],
    extrude: Bool = true, name: String
) -> FlatGreekRigPart {
    fPart(ink, polygon, layer: .front, extrude: extrude, swing: 0, name: name)
}

private func leaf(
    _ rootX: Double, _ rootY: Double, _ tipX: Double, _ tipY: Double,
    _ halfWidth: Double, _ profile: Rig.PetalProfile = .leaf,
    _ bend: Double = 0, _ segments: Int = 14
) -> [FlatGreekPoint] {
    Rig.petal(
        rootX: rootX, rootY: rootY, tipX: tipX, tipY: tipY,
        halfWidth: halfWidth, profile: profile, bend: bend, segments: segments
    )
}

private func rleaf(
    _ cx: Double, _ cy: Double, _ angleFromUp: Double,
    _ rootRadius: Double, _ tipRadius: Double, _ halfWidth: Double,
    _ profile: Rig.PetalProfile = .leaf, _ bend: Double = 0
) -> [FlatGreekPoint] {
    Rig.radiatingLeaf(
        cx: cx, cy: cy, angleFromUp: angleFromUp,
        rootRadius: rootRadius, tipRadius: tipRadius,
        halfWidth: halfWidth, profile: profile, bend: bend
    )
}

private func band(
    _ cx: Double, _ cy: Double, _ radius: Double, _ thickness: Double,
    _ centerDeg: Double, _ halfDeg: Double, _ segments: Int = 24
) -> [FlatGreekPoint] {
    Rig.arcBand(
        cx: cx, cy: cy, radius: radius, thickness: thickness,
        centerDeg: centerDeg, halfDeg: halfDeg, segments: segments
    )
}

private func spike(
    _ cx: Double, _ cy: Double, _ angleDeg: Double, _ rRoot: Double,
    _ length: Double, _ halfWidth: Double,
    taper: Double = 0.72, roundTip: Bool = true
) -> [FlatGreekPoint] {
    Rig.radialPoint(
        cx: cx, cy: cy, angleDeg: angleDeg, rRoot: rRoot, length: length,
        halfWidth: halfWidth, taper: taper, roundTip: roundTip
    )
}

private func disc(
    _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double,
    _ rot: Double = 0, _ segments: Int = 20
) -> [FlatGreekPoint] {
    Rig.ellipse(cx: cx, cy: cy, rx: rx, ry: ry, rotationDegrees: rot, segments: segments)
}

private func point(_ x: Double, _ y: Double) -> FlatGreekPoint {
    FlatGreekPoint(x: x, y: y)
}

public enum FlatGreekCatalog {

    public static func spec(for god: FlatGreekGod) -> FlatGreekSpec {
        switch god {
        case .zeus: return zeus()
        case .hera: return hera()
        case .poseidon: return poseidon()
        case .demeter: return demeter()
        case .athena: return athena()
        case .apollo: return apollo()
        case .artemis: return artemis()
        case .ares: return ares()
        case .aphrodite: return aphrodite()
        case .hephaestus: return hephaestus()
        case .hermes: return hermes()
        case .dionysus: return dionysus()
        case .hades: return hades()
        case .persephone: return persephone()
        case .hestia: return hestia()
        }
    }

    public static func allSpecs() -> [FlatGreekSpec] {
        FlatGreekGod.allCases.map { spec(for: $0) }
    }

    /// Resolved 8-tone palette for a god.
    public static func colors(for god: FlatGreekGod) -> FlatGreekColors {
        FlatGreekRig.deriveColors(spec(for: god).palette)
    }

    // MARK: - Zeus — storm cloud + lightning bolt sash + three-point crown

    private static func zeus() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.52, 0.50, 0.44, 0.40, rot: -10, s: 0.28),
            lobe(0.50, 0.52, 0.42, 0.38, rot: 8, s: 0.28),
            lobe(-0.86, -0.04, 0.40, 0.36, rot: -12, s: 0.27),
            lobe(0.84, -0.08, 0.38, 0.34, rot: 10, s: 0.27),
            lobe(-0.44, -0.62, 0.46, 0.40, rot: -6, s: 0.27),
            lobe(0.42, -0.66, 0.44, 0.36, rot: 8, s: 0.27),
            lobe(0.0, -0.86, 0.42, 0.32, rot: 0, s: 0.26),
            lobe(0.0, -0.04, 0.88, 0.78, rot: 0, s: 0.34),
        ]
        let bcx = -0.02
        let bcy = -1.30
        let bandR = 2.10
        let bandPoly = band(bcx, bcy, bandR, 0.23, 90, 16, 26)
        let bandShine = band(bcx, bcy, bandR + 0.02, 0.05, 101, 4.2, 8)
        let bolt = [
            point(0.065, -0.12), point(-0.265, -0.12), point(0.065, -0.615),
            point(-0.155, -0.615), point(0.505, -1.22), point(0.285, -0.725),
            point(0.505, -0.725),
        ]
        let parts: [FlatGreekRigPart] = [
            frontPart(.accent, bandPoly, name: "browBand"),
            frontPart(.accentLight, bandShine, extrude: false, name: "browBandShine"),
            frontPart(.accent, spike(bcx, bcy, 78.5, bandR + 0.02, 0.44, 0.098), name: "crownPointL"),
            frontPart(.accent, spike(bcx, bcy, 101.5, bandR + 0.02, 0.44, 0.098), name: "crownPointR"),
            frontPart(.accent, spike(bcx, bcy, 90, bandR + 0.02, 0.68, 0.125), name: "crownPointC"),
            bodyPart(.accentLight, bolt, name: "lightningBolt"),
        ]
        return FlatGreekSpec(
            god: .zeus,
            palette: FlatGreekPalette(
                body: 0x4B5BEF, accent: 0xF5B93B, ink: 0x1E1B4B, ivory: 0xFFF7E8,
                accentShade: 0xD98F22, accentLight: 0xF7DF9E
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -5
        )
    }

    // MARK: - Hera — peacock fan gown + bell peplos + belt, hem, brooch

    private static func hera() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.56, 0.18, 0.34, 0.36, rot: 14, s: 0.26),
            lobe(0.56, 0.18, 0.34, 0.36, rot: -14, s: 0.26),
            lobe(-0.50, -0.58, 0.44, 0.44, rot: 18, s: 0.28),
            lobe(0.50, -0.58, 0.44, 0.44, rot: -18, s: 0.28),
            lobe(0.0, -0.80, 0.46, 0.32, rot: 0, s: 0.27),
            lobe(-0.82, -0.32, 0.28, 0.32, rot: 26, s: 0.26),
            lobe(0.82, -0.32, 0.28, 0.32, rot: -26, s: 0.26),
            lobe(0.0, -0.02, 0.80, 0.76, rot: 0, s: 0.34),
        ]
        let fcx = 0.0
        let fcy = 0.02
        let fanAngles: [Double] = [-80, -42, 0, 42, 80]
        let fanTips: [Double] = [1.20, 1.48, 1.68, 1.48, 1.20]
        var feathers: [FlatGreekRigPart] = []
        var eyes: [FlatGreekRigPart] = []
        var seeds: [FlatGreekRigPart] = []
        for i in 0..<fanAngles.count {
            let a = fanAngles[i]
            let tipR = fanTips[i]
            let feather = rleaf(fcx, fcy, a, 0.24, tipR, 0.24, .feather, 0)
            let tipPos = Rig.polar(cx: fcx, cy: fcy, angleFromUpDegrees: a, radius: tipR - 0.30)
            let tipIn = Rig.polar(cx: fcx, cy: fcy, angleFromUpDegrees: a, radius: tipR - 0.12)
            let eye = leaf(tipIn.x, tipIn.y, tipPos.x, tipPos.y, 0.125, .drop, 0, 10)
            let seed = disc(tipPos.x, tipPos.y, 0.058, 0.058, 0, 14)
            feathers.append(backPart(.accent, feather, name: "fanFeather\(i)"))
            eyes.append(backPart(.accentLight, eye, extrude: false, name: "fanEye\(i)"))
            seeds.append(backPart(.accentShade, seed, extrude: false, name: "fanSeed\(i)"))
        }
        var parts: [FlatGreekRigPart] = feathers + eyes + seeds
        parts += [
            frontPart(.accent, band(0, -1.25, 2.0, 0.16, 90, 13, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.25, 2.016, 0.042, 99, 4.4, 8), extrude: false, name: "browBandShine"),
            frontPart(.accent, leaf(0, 0.70, 0, 0.92, 0.085, .drop, 0, 10), name: "browJewel"),
            bodyPart(.accent, band(0, 0.70, 1.20, 0.12, 270, 34, 26), name: "peplosBelt"),
            bodyPart(.accentShade, leaf(-0.30, -0.54, -0.46, -1.04, 0.04, .leaf, -0.03, 10), extrude: false, name: "peplosPleatL"),
            bodyPart(.accentShade, leaf(0.0, -0.54, 0.0, -1.08, 0.04, .leaf, 0, 10), extrude: false, name: "peplosPleatC"),
            bodyPart(.accentShade, leaf(0.30, -0.54, 0.46, -1.04, 0.04, .leaf, 0.03, 10), extrude: false, name: "peplosPleatR"),
            bodyPart(.accent, band(0, 0.62, 1.74, 0.10, 270, 30, 26), name: "peplosHem"),
            bodyPart(.accent, disc(-0.54, 0.08, 0.095, 0.095, 0, 20), name: "peplosBrooch"),
            bodyPart(.accentLight, disc(-0.54, 0.08, 0.042, 0.042, 0, 14), name: "peplosBroochCore"),
        ]
        return FlatGreekSpec(
            god: .hera,
            palette: FlatGreekPalette(
                body: 0x1E8290, accent: 0xF3C45A, ink: 0x0F3A44, ivory: 0xFFF7E8,
                accentShade: 0xCE902B, accentLight: 0xF8E1A6
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Poseidon — water-drop body + breaking wave crest + shell medallion

    private static func poseidon() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.70, -0.56, 0.40, 0.24, rot: -12, s: 0.27),
            lobe(0.70, -0.56, 0.40, 0.24, rot: 12, s: 0.27),
            lobe(0.01, 1.02, 0.17, 0.26, rot: -4, s: 0.26),
            lobe(0.0, 0.70, 0.34, 0.48, rot: -3, s: 0.27),
            lobe(0.0, -0.12, 0.86, 0.80, rot: 0, s: 0.34),
        ]
        let parts: [FlatGreekRigPart] = [
            backPart(.accent, leaf(-0.40, 0.56, -0.94, 0.84, 0.19, .flame, -0.14, 14), name: "waveCurlL"),
            backPart(.accent, leaf(0.30, 0.56, 0.92, 0.68, 0.17, .flame, 0.12, 14), name: "waveCurlR"),
            backPart(.accent, leaf(-0.18, 0.62, 0.72, 1.06, 0.24, .flame, 0.24, 16), name: "waveCurlMain"),
            backPart(.accentLight, leaf(0.10, 0.78, 0.48, 0.96, 0.06, .leaf, 0.10, 10), extrude: false, name: "waveCurlShine"),
            bodyPart(.accentLight, leaf(-0.40, 0.24, -0.54, -0.50, 0.07, .leaf, -0.06, 12), extrude: false, name: "waterShine"),
            bodyPart(.accentLight, leaf(0, -0.80, 0, -0.54, 0.085, .round, 0, 12), name: "shellBadgeC"),
            bodyPart(.accentLight, leaf(0, -0.80, -0.18, -0.60, 0.08, .round, -0.03, 10), name: "shellBadgeL"),
            bodyPart(.accentLight, leaf(0, -0.80, 0.18, -0.60, 0.08, .round, 0.03, 10), name: "shellBadgeR"),
            bodyPart(.accentLight, disc(-0.46, -0.36, 0.055, 0.055, 0, 14), extrude: false, name: "foamBubbleL"),
            bodyPart(.accentLight, disc(0.50, -0.58, 0.05, 0.05, 0, 14), extrude: false, name: "foamBubbleM"),
            bodyPart(.accentLight, disc(0.32, -0.76, 0.04, 0.04, 0, 12), extrude: false, name: "foamBubbleR"),
        ]
        return FlatGreekSpec(
            god: .poseidon,
            palette: FlatGreekPalette(
                body: 0x2E6FB8, accent: 0x8AE6DA, ink: 0x12325A, ivory: 0xF5FAF8,
                accentShade: 0x3FA9AC, accentLight: 0xD8FCF6
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -5
        )
    }

    // MARK: - Demeter — wheat-ear sheaf body + husk leaves + grain crown & harvest medallion

    private static func demeter() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -1.02, 0.26, 0.24, rot: 0, s: 0.26),
            lobe(-0.24, -0.82, 0.34, 0.32, rot: 20, s: 0.27),
            lobe(0.24, -0.82, 0.34, 0.32, rot: -20, s: 0.27),
            lobe(-0.44, -0.44, 0.36, 0.40, rot: 24, s: 0.27),
            lobe(0.44, -0.44, 0.36, 0.40, rot: -24, s: 0.27),
            lobe(0.0, -0.02, 0.80, 0.74, rot: 0, s: 0.34),
        ]
        let earPolys = Rig.wheatEar(
            rootX: 0.0, rootY: 0.38, tipX: 0.0, tipY: 1.48,
            grainLength: 0.20, grainWidth: 0.112, pairs: 3
        )
        var parts: [FlatGreekRigPart] = []
        for (i, p) in earPolys.enumerated() {
            parts.append(backPart(.accent, p, name: "crownEar\(i)"))
        }
        parts += [
            backPart(.accent, leaf(-0.10, 0.40, -0.56, 1.16, 0.12, .grain, -0.03, 12), name: "crownGrainL"),
            backPart(.accent, leaf(0.10, 0.40, 0.56, 1.14, 0.12, .grain, 0.03, 12), name: "crownGrainR"),
            frontPart(.accent, band(0, -1.25, 2.0, 0.16, 90, 13, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.25, 2.016, 0.04, 98, 4.2, 8), extrude: false, name: "browBandShine"),
            bodyPart(.bodyLight, leaf(-0.14, -0.96, -0.90, -0.56, 0.17, .leaf, -0.05, 14), name: "huskL"),
            bodyPart(.bodyLight, leaf(0.14, -0.96, 0.90, -0.56, 0.17, .leaf, 0.05, 14), name: "huskR"),
            bodyPart(.accent, disc(0.34, -0.46, 0.145, 0.145, 0, 24), name: "harvestBadge"),
            bodyPart(.accentLight, disc(0.34, -0.46, 0.065, 0.065, 0, 16), name: "harvestCore"),
        ]
        return FlatGreekSpec(
            god: .demeter,
            palette: FlatGreekPalette(
                body: 0x5F7A33, accent: 0xFFD666, ink: 0x2C3C16, ivory: 0xFFF7E8,
                accentShade: 0xC9932C, accentLight: 0xFFF0B5
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Athena — owl body (ear tufts, wings, tail) + olive wreath + aegis badge

    private static func athena() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.90, 0.36, 0.24, rot: 0, s: 0.26),
            lobe(-0.46, 0.60, 0.28, 0.42, rot: 24, s: 0.27),
            lobe(0.46, 0.60, 0.28, 0.42, rot: -24, s: 0.27),
            lobe(-0.70, -0.22, 0.28, 0.50, rot: 8, s: 0.27),
            lobe(0.70, -0.22, 0.28, 0.50, rot: -8, s: 0.27),
            lobe(0.0, -0.04, 0.80, 0.80, rot: 0, s: 0.34),
        ]
        let wreathSpecs: [(Double, Double, Double, Double, Double, Double)] = [
            (-0.48, 0.46, -0.94, 0.92, 0.108, -0.05),
            (0.48, 0.46, 0.94, 0.92, 0.108, 0.05),
            (-0.27, 0.56, -0.52, 1.20, 0.112, -0.04),
            (0.27, 0.56, 0.52, 1.20, 0.112, 0.04),
            (0.0, 0.62, 0.0, 1.30, 0.118, 0.0),
        ]
        var parts: [FlatGreekRigPart] = []
        for (i, w) in wreathSpecs.enumerated() {
            let p = leaf(w.0, w.1, w.2, w.3, w.4, .leaf, w.5, 14)
            parts.append(frontPart(.accent, p, name: "wreathLeaf\(i)"))
        }
        parts += [
            frontPart(.accentLight, leaf(-0.03, 0.86, -0.03, 1.14, 0.028, .leaf, 0, 8), extrude: false, name: "wreathShine"),
            frontPart(.accent, band(0, -1.22, 1.98, 0.17, 90, 15, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.22, 1.998, 0.042, 100, 4.4, 8), extrude: false, name: "browBandShine"),
            bodyPart(.bodyLight, leaf(-0.66, -0.06, -0.86, -0.48, 0.15, .feather, -0.04, 14), name: "wingPanelL"),
            bodyPart(.bodyLight, leaf(0.66, -0.06, 0.86, -0.48, 0.15, .feather, 0.04, 14), name: "wingPanelR"),
            bodyPart(.accentLight, leaf(-0.74, -0.02, -0.84, -0.32, 0.04, .leaf, -0.02, 10), extrude: false, name: "wingMarkL"),
            bodyPart(.accentLight, leaf(0.74, -0.02, 0.84, -0.32, 0.04, .leaf, 0.02, 10), extrude: false, name: "wingMarkR"),
            bodyPart(.accent, disc(0, -0.58, 0.155, 0.155, 0, 24), name: "aegisBadge"),
            bodyPart(.accentLight, Rig.diamond(cx: 0, cy: -0.58, rx: 0.065, ry: 0.095), name: "aegisCore"),
        ]
        return FlatGreekSpec(
            god: .athena,
            palette: FlatGreekPalette(
                body: 0x59727B, accent: 0xF2C14E, ink: 0x20343C, ivory: 0xFFF7E8,
                accentShade: 0xCA8E27, accentLight: 0xF7DE9E
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Apollo — sun disc ringed by eight ray lobes + slim circlet + lyre medallion

    private static func apollo() -> FlatGreekSpec {
        var lobes: [FlatGreekLobe] = []
        for i in 0..<8 {
            let theta = Double(i) * 45
            let isLong = i % 2 == 0
            let radius = isLong ? 0.90 : 0.84
            let rx = isLong ? 0.19 : 0.16
            let ry = isLong ? 0.44 : 0.27
            let c = Rig.polar(cx: 0, cy: 0, angleFromUpDegrees: theta, radius: radius)
            lobes.append(lobe(c.x, c.y, rx, ry, rot: -theta, s: 0.26))
        }
        lobes.append(lobe(0.0, 0.0, 0.82, 0.80, rot: 0, s: 0.34))
        let lx = 0.34
        let ly = -0.48
        let parts: [FlatGreekRigPart] = [
            frontPart(.accent, band(0, -1.25, 2.0, 0.15, 90, 12, 22), name: "browBand"),
            frontPart(.accentLight, band(0, -1.25, 2.016, 0.038, 99, 4, 8), extrude: false, name: "browBandShine"),
            frontPart(.accentLight, Rig.diamond(cx: 0, cy: 0.785, rx: 0.07, ry: 0.10), name: "browGem"),
            bodyPart(.accentLight, disc(lx, ly, 0.15, 0.15, 0, 24), name: "lyreBase"),
            bodyPart(.accentShade, leaf(lx - 0.045, ly - 0.10, lx - 0.115, ly + 0.10, 0.031, .round, -0.045, 8), extrude: false, name: "lyreArmL"),
            bodyPart(.accentShade, leaf(lx + 0.045, ly - 0.10, lx + 0.115, ly + 0.10, 0.031, .round, 0.045, 8), extrude: false, name: "lyreArmR"),
            bodyPart(.accentShade, Rig.capsule(lx - 0.062, ly - 0.115, lx + 0.062, ly - 0.115, radius: 0.031, capSegments: 6), extrude: false, name: "lyreBox"),
            bodyPart(.accentShade, Rig.rect(cx: lx, cy: ly + 0.035, width: 0.20, height: 0.031), extrude: false, name: "lyreBar"),
            bodyPart(.accentShade, Rig.capsule(lx, ly - 0.10, lx, ly + 0.035, radius: 0.010, capSegments: 4), extrude: false, name: "lyreString"),
        ]
        return FlatGreekSpec(
            god: .apollo,
            palette: FlatGreekPalette(
                body: 0xB46218, accent: 0xFFD65C, ink: 0x5A2A14, ivory: 0xFFF7E8,
                accentShade: 0xD08124, accentLight: 0xFFF0B0
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Artemis — crescent-moon cradle horns + star constellation + phase medallion

    private static func artemis() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.72, 0.56, 0.36, rot: 0, s: 0.27),
            lobe(-0.70, 0.34, 0.19, 0.80, rot: -30, s: 0.27),
            lobe(0.70, 0.34, 0.19, 0.80, rot: 30, s: 0.27),
            lobe(0.0, -0.10, 0.78, 0.74, rot: 0, s: 0.34),
        ]
        let parts: [FlatGreekRigPart] = [
            frontPart(.accent, Rig.crescent(cx: 0, cy: 0.82, outerRadius: 0.22, biteRadius: 0.197, sx: 0, sy: 0.068), name: "moonDiadem"),
            frontPart(.accentLight, Rig.crescent(cx: 0, cy: 0.827, outerRadius: 0.178, biteRadius: 0.165, sx: 0, sy: 0.054), extrude: false, name: "moonShine"),
            frontPart(.accentLight, Rig.star(cx: 0, cy: 1.36, outerRadius: 0.11, innerRadius: 0.046, points: 4, rotationDegrees: 90), name: "starTop"),
            frontPart(.accentLight, Rig.star(cx: -0.56, cy: 1.22, outerRadius: 0.078, innerRadius: 0.032, points: 4, rotationDegrees: 90), name: "starLeft"),
            frontPart(.accentLight, Rig.star(cx: 0.56, cy: 1.22, outerRadius: 0.078, innerRadius: 0.032, points: 4, rotationDegrees: 90), name: "starRight"),
            bodyPart(.accentLight, Rig.star(cx: -0.38, cy: -0.44, outerRadius: 0.06, innerRadius: 0.026, points: 4, rotationDegrees: 90), name: "starMarkL"),
            bodyPart(.accentLight, Rig.star(cx: 0.40, cy: -0.36, outerRadius: 0.05, innerRadius: 0.022, points: 4, rotationDegrees: 90), name: "starMarkR"),
            bodyPart(.accent, disc(0, -0.62, 0.145, 0.145, 0, 24), name: "moonBadge"),
            bodyPart(.accentShade, Rig.crescent(cx: 0, cy: -0.603, outerRadius: 0.105, biteRadius: 0.096, sx: 0, sy: 0.035), extrude: false, name: "moonInlay"),
        ]
        return FlatGreekSpec(
            god: .artemis,
            palette: FlatGreekPalette(
                body: 0x5F6D99, accent: 0xF6DA8E, ink: 0x2B3A5C, ivory: 0xF8FBFF,
                accentShade: 0xCFA44B, accentLight: 0xFFF1C9
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Ares — war-helm bust (pauldrons, cheek guards, chin) + swept crest + baldric & war boss

    private static func ares() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.86, 0.36, 0.32, rot: 0, s: 0.26),
            lobe(-0.56, -0.52, 0.34, 0.42, rot: 8, s: 0.27),
            lobe(0.56, -0.52, 0.34, 0.42, rot: -8, s: 0.27),
            lobe(-0.80, 0.10, 0.34, 0.40, rot: 16, s: 0.27),
            lobe(0.80, 0.10, 0.34, 0.40, rot: -16, s: 0.27),
            lobe(0.0, -0.04, 0.82, 0.80, rot: 0, s: 0.34),
        ]
        let crest = [
            leaf(-0.56, 0.34, -1.06, 0.90, 0.125, .feather, -0.10, 14),
            leaf(-0.42, 0.46, -0.90, 1.22, 0.155, .feather, -0.15, 14),
            leaf(-0.22, 0.54, -0.56, 1.46, 0.175, .feather, -0.17, 14),
            leaf(0.02, 0.56, -0.10, 1.60, 0.19, .feather, -0.14, 14),
            leaf(0.30, 0.50, 0.18, 1.32, 0.14, .feather, -0.06, 14),
        ]
        var parts: [FlatGreekRigPart] = []
        for (i, p) in crest.enumerated() {
            parts.append(backPart(.accent, p, name: "crestPlume\(i)"))
        }
        parts += [
            backPart(.accentLight, leaf(0.16, 0.76, 0.12, 1.24, 0.042, .leaf, 0, 10), extrude: false, name: "crestShineR"),
            backPart(.accentLight, leaf(-0.14, 0.78, -0.30, 1.32, 0.04, .leaf, -0.05, 10), extrude: false, name: "crestShineL"),
            frontPart(.accent, band(0, -1.22, 1.98, 0.175, 90, 14.5, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.22, 2.0, 0.045, 99, 4.8, 8), extrude: false, name: "browBandShine"),
            frontPart(.accentLight, Rig.diamond(cx: 0, cy: 0.785, rx: 0.085, ry: 0.115), name: "browGem"),
            bodyPart(.accent, Rig.capsule(-0.52, 0.02, 0.54, -0.66, radius: 0.065, capSegments: 8), name: "baldric"),
            bodyPart(.accent, disc(0, -0.56, 0.155, 0.155, 0, 24), name: "warBoss"),
            bodyPart(.accentLight, Rig.star(cx: 0, cy: -0.56, outerRadius: 0.085, innerRadius: 0.036, points: 4, rotationDegrees: 90), extrude: false, name: "warBossCore"),
            bodyPart(.accentLight, disc(-0.80, 0.14, 0.06, 0.06, 0, 14), name: "pauldronStudL"),
            bodyPart(.accentLight, disc(0.80, 0.14, 0.06, 0.06, 0, 14), name: "pauldronStudR"),
        ]
        return FlatGreekSpec(
            god: .ares,
            palette: FlatGreekPalette(
                body: 0xC0453A, accent: 0xF2B13E, ink: 0x4A1414, ivory: 0xFFF7E8,
                accentShade: 0xC58022, accentLight: 0xF9DA96
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Aphrodite — scallop-shell fan body + pearl sash + rose brooch + pearl tiara

    private static func aphrodite() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.88, 0.26, 0.20, rot: 0, s: 0.26),
            lobe(-0.82, -0.30, 0.27, 0.60, rot: 46, s: 0.27),
            lobe(0.82, -0.30, 0.27, 0.60, rot: -46, s: 0.27),
            lobe(-0.46, -0.06, 0.36, 0.74, rot: 22, s: 0.28),
            lobe(0.46, -0.06, 0.36, 0.74, rot: -22, s: 0.28),
            lobe(0.0, 0.0, 0.64, 0.80, rot: 0, s: 0.34),
        ]
        let grooves = [
            rleaf(0, -0.74, -42, 0.42, 1.10, 0.032, .leaf, 0),
            rleaf(0, -0.74, 42, 0.42, 1.10, 0.032, .leaf, 0),
        ]
        var parts: [FlatGreekRigPart] = []
        for (i, p) in grooves.enumerated() {
            parts.append(bodyPart(.accentShade, p, extrude: false, name: "shellGroove\(i)"))
        }
        for i in 0..<6 {
            let t = Double(i) / 5
            let x = -0.46 + 0.84 * t
            let y = 0.06 - 0.50 * t - 0.10 * sin(Double.pi * t)
            parts.append(bodyPart(.accentLight, disc(x, y, 0.052, 0.052, 0, 16), name: "pearl\(i)"))
        }
        let rx0 = 0.34
        let ry0 = -0.62
        for (i, a) in [0.0, 72, 144, 216, 288].enumerated() {
            let petal = rleaf(rx0, ry0, a, 0.03, 0.17, 0.08, .round, 0)
            parts.append(bodyPart(.accent, petal, name: "rosePetal\(i)"))
        }
        parts += [
            bodyPart(.accentLight, disc(rx0, ry0, 0.055, 0.055, 0, 16), name: "roseCenter"),
            frontPart(.accent, band(0, -1.25, 2.0, 0.15, 90, 12.5, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.25, 2.016, 0.04, 99, 4.2, 8), extrude: false, name: "browBandShine"),
            frontPart(.accentLight, disc(0, 0.79, 0.085, 0.085, 0, 20), name: "tiaraPearl"),
        ]
        return FlatGreekSpec(
            god: .aphrodite,
            palette: FlatGreekPalette(
                body: 0xA75C77, accent: 0xF4C08F, ink: 0x5C1F3E, ivory: 0xFFF7E8,
                accentShade: 0xCB8A56, accentLight: 0xFDE7D2
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Hephaestus — anvil body (horn, waist, base) + forge flame crest + rivets & ember bed

    private static func hephaestus() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.88, 0.06, 0.44, 0.24, rot: 6, s: 0.27),
            lobe(-0.46, -0.74, 0.46, 0.30, rot: 0, s: 0.27),
            lobe(0.46, -0.74, 0.46, 0.30, rot: 0, s: 0.27),
            lobe(0.0, -0.80, 0.40, 0.28, rot: 0, s: 0.26),
            lobe(0.0, -0.40, 0.46, 0.34, rot: 0, s: 0.28),
            lobe(0.06, 0.0, 0.86, 0.52, rot: 0, s: 0.34),
        ]
        let parts: [FlatGreekRigPart] = [
            backPart(.accent, leaf(-0.30, 0.40, -0.66, 1.02, 0.17, .flame, -0.10, 14), name: "forgeFlameL"),
            backPart(.accent, leaf(0.36, 0.40, 0.70, 0.98, 0.16, .flame, 0.10, 14), name: "forgeFlameR"),
            backPart(.accent, leaf(0.02, 0.42, 0.10, 1.28, 0.22, .flame, 0.03, 16), name: "forgeFlameC"),
            backPart(.accentLight, leaf(0.03, 0.50, 0.08, 1.02, 0.09, .flame, 0.02, 12), extrude: false, name: "forgeCore"),
            bodyPart(.accent, band(0, -1.08, 1.50, 0.11, 90, 20, 22), name: "anvilTrim"),
            bodyPart(.accentLight, band(0, -1.08, 1.498, 0.032, 100, 4, 8), extrude: false, name: "anvilTrimShine"),
            bodyPart(.accentLight, disc(0, -0.84, 0.15, 0.07, 0, 20), name: "forgeGlow"),
            bodyPart(.accentLight, disc(-0.54, -0.76, 0.055, 0.055, 0, 14), name: "rivetL"),
            bodyPart(.accentLight, disc(0.54, -0.76, 0.055, 0.055, 0, 14), name: "rivetR"),
        ]
        return FlatGreekSpec(
            god: .hephaestus,
            palette: FlatGreekPalette(
                body: 0x9A4A22, accent: 0xF2AE45, ink: 0x3E1D0E, ivory: 0xFFF7E8,
                accentShade: 0xC47C24, accentLight: 0xF9D79A
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Hermes — spread-wing body + chlamys drape, clasp & herald badge

    private static func hermes() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.10, -0.80, 0.36, 0.32, rot: 0, s: 0.26),
            lobe(-0.92, -0.22, 0.28, 0.44, rot: 56, s: 0.27),
            lobe(0.92, -0.22, 0.28, 0.44, rot: -56, s: 0.27),
            lobe(-0.72, 0.44, 0.40, 0.58, rot: 34, s: 0.28),
            lobe(0.72, 0.44, 0.40, 0.58, rot: -34, s: 0.28),
            lobe(0.0, -0.04, 0.80, 0.78, rot: 0, s: 0.34),
        ]
        let parts: [FlatGreekRigPart] = [
            frontPart(.accent, band(0, -1.25, 2.0, 0.16, 90, 13, 24), name: "browBand"),
            frontPart(.accentLight, band(0, -1.25, 2.016, 0.042, 98, 4.4, 8), extrude: false, name: "browBandShine"),
            frontPart(.accentLight, Rig.diamond(cx: 0, cy: 0.79, rx: 0.075, ry: 0.10), name: "browGem"),
            bodyPart(.accentLight, leaf(-0.82, 0.52, -1.04, 0.86, 0.065, .leaf, 0.03, 12), extrude: false, name: "wingShineL1"),
            bodyPart(.accentLight, leaf(-1.02, -0.08, -1.26, -0.18, 0.055, .leaf, -0.03, 12), extrude: false, name: "wingShineL2"),
            bodyPart(.accentLight, leaf(0.82, 0.52, 1.04, 0.86, 0.065, .leaf, -0.03, 12), extrude: false, name: "wingShineR1"),
            bodyPart(.accentLight, leaf(1.02, -0.08, 1.26, -0.18, 0.055, .leaf, 0.03, 12), extrude: false, name: "wingShineR2"),
            bodyPart(.bodyLight, leaf(-0.50, 0.04, 0.36, -0.56, 0.21, .round, 0.06, 16), name: "chlamysDrape"),
            bodyPart(.accent, disc(-0.46, 0.02, 0.10, 0.10, 0, 20), name: "cloakClasp"),
            bodyPart(.accentLight, disc(-0.46, 0.02, 0.045, 0.045, 0, 14), name: "claspCore"),
            bodyPart(.accent, disc(0.38, -0.42, 0.15, 0.15, 0, 24), name: "heraldBadge"),
            bodyPart(.accentLight, Rig.diamond(cx: 0.38, cy: -0.42, rx: 0.065, ry: 0.095), name: "heraldCore"),
        ]
        return FlatGreekSpec(
            god: .hermes,
            palette: FlatGreekPalette(
                body: 0x228062, accent: 0xF5D88A, ink: 0x0F3B2C, ivory: 0xFFF7E8,
                accentShade: 0xC79A45, accentLight: 0xFBEBC0
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -5
        )
    }

    // MARK: - Dionysus — amphora body (lip, neck, shoulders, belly, foot, loops) + grapes, leaves & belly band

    private static func dionysus() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.92, 0.52, 0.20, rot: 0, s: 0.27),
            lobe(0.0, 1.02, 0.50, 0.18, rot: 0, s: 0.27),
            lobe(0.0, 0.66, 0.34, 0.32, rot: 0, s: 0.27),
            lobe(-0.42, 0.20, 0.40, 0.34, rot: 12, s: 0.27),
            lobe(0.42, 0.20, 0.40, 0.34, rot: -12, s: 0.27),
            lobe(0.0, -0.12, 0.84, 0.72, rot: 0, s: 0.34),
        ]
        let gcx = -0.50
        let gcy = 0.50
        let grapeOffsets: [(Double, Double)] = [
            (-0.135, 0.10), (0.0, 0.115), (0.135, 0.10),
            (-0.068, -0.01), (0.068, -0.01), (0.0, -0.135),
        ]
        var parts: [FlatGreekRigPart] = [
            backPart(.accent, band(-0.46, 0.60, 0.30, 0.095, 180, 78, 18), swing: 0, name: "jugLoopL"),
            backPart(.accent, band(0.46, 0.60, 0.30, 0.095, 0, 78, 18), swing: 0, name: "jugLoopR"),
            bodyPart(.accent, Rig.roundRect(cx: 0, cy: -0.56, width: 1.10, height: 0.12, radius: 0.055, segments: 5), name: "bellyBand"),
            bodyPart(.accentLight, Rig.roundRect(cx: -0.01, cy: -0.475, width: 0.94, height: 0.032, radius: 0.015, segments: 4), extrude: false, name: "bellyBandShine"),
        ]
        for (i, off) in grapeOffsets.enumerated() {
            let g = disc(gcx + off.0, gcy + off.1, 0.105, 0.105, 0, 18)
            parts.append(bodyPart(.bodyLight, g, name: "grape\(i)"))
        }
        parts += [
            bodyPart(.accent, leaf(-0.30, 0.94, -0.68, 1.24, 0.13, .leaf, -0.08, 14), name: "rimLeafL"),
            bodyPart(.accent, leaf(0.26, 0.96, 0.64, 1.26, 0.12, .leaf, 0.08, 14), name: "rimLeafR"),
            bodyPart(.accent, leaf(0.0, 0.98, 0.04, 1.34, 0.115, .leaf, 0, 14), name: "rimLeafC"),
            bodyPart(.accentLight, leaf(0.02, 1.02, 0.04, 1.26, 0.028, .leaf, 0, 8), extrude: false, name: "leafShine"),
        ]
        return FlatGreekSpec(
            god: .dionysus,
            palette: FlatGreekPalette(
                body: 0x7A4BA8, accent: 0xA8D26C, ink: 0x2E164A, ivory: 0xFFF7E8,
                accentShade: 0x5E9C3E, accentLight: 0xDDF3B8
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Hades — tall hooded cloak body + violet crystal tiara + clasp chain & wisps

    private static func hades() -> FlatGreekSpec {
        let lobes = [
            lobe(0.0, -0.92, 0.36, 0.26, rot: 0, s: 0.26),
            lobe(-0.36, -0.86, 0.42, 0.30, rot: 6, s: 0.27),
            lobe(0.36, -0.86, 0.40, 0.28, rot: -6, s: 0.27),
            lobe(-0.66, -0.38, 0.42, 0.56, rot: 8, s: 0.28),
            lobe(0.64, -0.40, 0.40, 0.54, rot: -8, s: 0.28),
            lobe(0.0, 0.58, 0.52, 0.50, rot: 0, s: 0.28),
            lobe(0.05, 1.06, 0.26, 0.34, rot: 6, s: 0.27),
            lobe(0.0, -0.06, 0.80, 0.76, rot: 0, s: 0.34),
        ]
        let cAngles: [Double] = [142, 116, 90, 64, 38]
        let cLens: [Double] = [0.30, 0.42, 0.56, 0.42, 0.30]
        let cWidths: [Double] = [0.075, 0.095, 0.11, 0.095, 0.075]
        var parts: [FlatGreekRigPart] = []
        for i in 0..<cAngles.count {
            let crystal = Rig.crystalPoint(
                cx: 0, cy: 0.12, angleDeg: cAngles[i], rRoot: 0.54,
                length: cLens[i], halfWidth: cWidths[i]
            )
            parts.append(frontPart(.accent, crystal, name: "crystal\(i)"))
        }
        parts += [
            frontPart(.accentLight, spike(0, 0.12, 94, 0.68, 0.38, 0.026, taper: 0.5, roundTip: true), extrude: false, name: "crystalShineC"),
            frontPart(.accentLight, spike(0, 0.12, 119, 0.64, 0.24, 0.022, taper: 0.5, roundTip: true), extrude: false, name: "crystalShineL"),
            frontPart(.accentLight, spike(0, 0.12, 61, 0.64, 0.24, 0.022, taper: 0.5, roundTip: true), extrude: false, name: "crystalShineR"),
            bodyPart(.accent, Rig.capsule(-0.44, 0.04, -0.02, -0.46, radius: 0.032, capSegments: 6), name: "claspChainL"),
            bodyPart(.accent, Rig.capsule(0.44, 0.04, 0.02, -0.46, radius: 0.032, capSegments: 6), name: "claspChainR"),
            bodyPart(.accent, disc(0, -0.50, 0.145, 0.145, 0, 24), name: "cloakClasp"),
            bodyPart(.accentLight, Rig.diamond(cx: 0, cy: -0.50, rx: 0.07, ry: 0.10), name: "cloakClaspGem"),
            bodyPart(.accentLight, leaf(-0.64, -0.94, -0.84, -0.52, 0.075, .flame, -0.06, 12), extrude: false, name: "specterWispL"),
            bodyPart(.accentLight, leaf(0.62, -0.94, 0.82, -0.54, 0.07, .flame, 0.06, 12), extrude: false, name: "specterWispR"),
        ]
        return FlatGreekSpec(
            god: .hades,
            palette: FlatGreekPalette(
                body: 0x4E3DA6, accent: 0xB49BFF, ink: 0x15102E, ivory: 0xF2EEFF,
                accentShade: 0x6C50D8, accentLight: 0xE4DAFF
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Persephone — six-petal blossom body + spring leaves + pomegranate brooch + blossom

    private static func persephone() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.42, 0.50, 0.34, 0.42, rot: 26, s: 0.27),
            lobe(0.42, 0.50, 0.34, 0.42, rot: -26, s: 0.27),
            lobe(-0.64, -0.16, 0.32, 0.42, rot: 60, s: 0.27),
            lobe(0.64, -0.16, 0.32, 0.42, rot: -60, s: 0.27),
            lobe(-0.38, -0.62, 0.36, 0.40, rot: 26, s: 0.27),
            lobe(0.38, -0.62, 0.36, 0.40, rot: -26, s: 0.27),
            lobe(0.0, 0.0, 0.68, 0.68, rot: 0, s: 0.34),
        ]
        let leafAngles: [Double] = [-70, -35, 35, 70]
        let leafTips: [Double] = [1.02, 1.12, 1.12, 1.02]
        var parts: [FlatGreekRigPart] = []
        for i in 0..<leafAngles.count {
            let p = rleaf(0, 0, leafAngles[i], 0.58, leafTips[i], 0.135, .leaf, i < 2 ? 0.05 : -0.05)
            parts.append(backPart(.accent, p, swing: 0, name: "springLeaf\(i)"))
        }
        parts.append(backPart(.accentLight, rleaf(0, 0, 35, 0.86, 1.08, 0.028, .leaf, 0), extrude: false, swing: 0, name: "leafShine"))
        let fx = 0.36
        let fy = -0.52
        let calyx = [
            point(fx - 0.105, fy + 0.15), point(fx - 0.155, fy + 0.29), point(fx - 0.062, fy + 0.24),
            point(fx, fy + 0.38), point(fx + 0.062, fy + 0.24), point(fx + 0.155, fy + 0.29),
            point(fx + 0.105, fy + 0.15),
        ]
        parts += [
            bodyPart(.bodyLight, disc(fx, fy, 0.17, 0.155, 0, 22), name: "fruitBrooch"),
            bodyPart(.accent, calyx, name: "fruitCalyx"),
            bodyPart(.accentLight, disc(fx - 0.065, fy + 0.055, 0.06, 0.037, -35, 12), extrude: false, name: "fruitShine"),
            bodyPart(.accentLight, rleaf(0, 0.64, -34, 0.04, 0.26, 0.095, .round, 0), extrude: false, name: "browPetal0"),
            bodyPart(.accentLight, rleaf(0, 0.64, 34, 0.04, 0.26, 0.095, .round, 0), extrude: false, name: "browPetal1"),
            bodyPart(.accentLight, rleaf(0, 0.64, 0, 0.04, 0.32, 0.095, .round, 0), extrude: false, name: "browPetal2"),
            bodyPart(.accent, disc(0, 0.62, 0.05, 0.05, 0, 14), name: "browDot"),
        ]
        return FlatGreekSpec(
            god: .persephone,
            palette: FlatGreekPalette(
                body: 0xA4549C, accent: 0x9BD07A, ink: 0x3A1640, ivory: 0xFFF7E8,
                shade: 0x7A3A7E, bodyLight: 0xE7B0DE,
                accentShade: 0x5F9E4A, accentLight: 0xD9F2BC
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }

    // MARK: - Hestia — hearth flame body (tongues, ember base) + flame plumes, woven shawl & badge

    private static func hestia() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.52, -0.62, 0.42, 0.32, rot: 8, s: 0.27),
            lobe(0.50, -0.64, 0.40, 0.30, rot: -8, s: 0.27),
            lobe(0.0, -0.86, 0.44, 0.30, rot: 0, s: 0.26),
            lobe(-0.42, 0.50, 0.28, 0.46, rot: 10, s: 0.27),
            lobe(0.44, 0.46, 0.26, 0.42, rot: -12, s: 0.27),
            lobe(0.03, 0.78, 0.36, 0.62, rot: -4, s: 0.28),
            lobe(0.0, -0.08, 0.82, 0.74, rot: 0, s: 0.34),
        ]
        let parts: [FlatGreekRigPart] = [
            backPart(.accent, leaf(-0.34, 0.30, -0.68, 1.06, 0.17, .flame, -0.10, 14), name: "flamePlumeL"),
            backPart(.accent, leaf(0.36, 0.28, 0.70, 1.02, 0.16, .flame, 0.10, 14), name: "flamePlumeR"),
            backPart(.accent, leaf(0.02, 0.36, 0.06, 1.60, 0.24, .flame, 0.04, 16), name: "flamePlumeC"),
            frontPart(.accentLight, leaf(0.02, 0.42, 0.05, 1.16, 0.10, .flame, 0.02, 12), extrude: false, name: "flameCore"),
            bodyPart(.bodyLight, leaf(-0.62, -0.04, 0.46, -0.74, 0.17, .round, 0.05, 16), name: "wovenShawl"),
            bodyPart(.accent, disc(0, -0.64, 0.145, 0.145, 0, 24), name: "hearthBadge"),
            bodyPart(.accentLight, leaf(0, -0.705, 0, -0.565, 0.043, .flame, 0.01, 10), extrude: false, name: "hearthFlame"),
            bodyPart(.accentLight, Rig.diamond(cx: -0.86, cy: 0.84, rx: 0.065, ry: 0.09), name: "sparkA"),
            bodyPart(.accentLight, Rig.diamond(cx: 0.84, cy: 0.94, rx: 0.055, ry: 0.075), name: "sparkB"),
            bodyPart(.accentLight, Rig.star(cx: 0.62, cy: 1.28, outerRadius: 0.065, innerRadius: 0.026, points: 4, rotationDegrees: 90), extrude: false, name: "sparkC"),
        ]
        return FlatGreekSpec(
            god: .hestia,
            palette: FlatGreekPalette(
                body: 0xB45E42, accent: 0xFFC45A, ink: 0x5A2416, ivory: 0xFFF7E8,
                accentShade: 0xD08A2C, accentLight: 0xFFE9B0
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.14),
            leanDegrees: -4
        )
    }
}
