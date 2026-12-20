import Foundation

// MARK: - Flat Greek Catalog (v2 — cel-shaded clay / enamel relics)
//
// Rig specs for all 15 gods. Every god is built from:
//   1. a handful of clay lobes (cloud puffs, robes, waves, wings…),
//   2. a few beveled accent solids that hug the silhouette and brow,
//   3. one signature crown ornament rising above the head.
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

    // MARK: - Zeus — storm cloud + curved three-point crown

    private static func zeus() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.48, 0.56, 0.44, 0.40, rot: -10),
            lobe(0.44, 0.58, 0.36, 0.34, rot: 8),
            lobe(-0.92, 0.04, 0.40, 0.36, rot: -12),
            lobe(0.90, -0.08, 0.34, 0.32, rot: 10),
            lobe(-0.62, -0.50, 0.48, 0.44, rot: -6),
            lobe(0.54, -0.56, 0.38, 0.34, rot: 8),
            lobe(-0.04, -0.76, 0.42, 0.36, rot: 0),
            lobe(-0.02, -0.04, 0.90, 0.78, rot: 3, s: 0.34),
        ]
        let bcx = -0.02
        let bcy = -1.30
        let bandR = 2.10
        let bandPoly = band(bcx, bcy, bandR, 0.23, 90, 16, 26)
        let bandShine = band(bcx, bcy, bandR + 0.02, 0.05, 101, 4.2, 8)
        let points = [
            spike(bcx, bcy, 90 + 11.5, bandR + 0.02, 0.44, 0.098),
            spike(bcx, bcy, 90 - 11.5, bandR + 0.02, 0.44, 0.098),
            spike(bcx, bcy, 90, bandR + 0.02, 0.68, 0.125),
        ]
        var parts: [FlatGreekRigPart] = []
        for (i, p) in points.enumerated() {
            parts.append(fPart(.accent, p, name: "crownPoint\(i)"))
        }
        parts.append(fPart(.accent, bandPoly, name: "crownBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "crownShine"))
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

    // MARK: - Hera — draped teal queen + peacock feather fan

    private static func hera() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.62, -0.34, 0.42, 0.56, rot: 14),
            lobe(0.60, -0.38, 0.40, 0.54, rot: -12),
            lobe(-0.02, -0.78, 0.40, 0.32, rot: 0, s: 0.26),
            lobe(0.0, -0.04, 0.86, 0.80, rot: 0, s: 0.34),
        ]
        let fcx = 0.0
        let fcy = 0.16
        let fanAngles: [Double] = [-80, -42, 0, 42, 80]
        let fanTips: [Double] = [1.32, 1.76, 2.00, 1.76, 1.32]
        var feathers: [[FlatGreekPoint]] = []
        var eyes: [[FlatGreekPoint]] = []
        var seeds: [[FlatGreekPoint]] = []
        for i in 0..<fanAngles.count {
            let a = fanAngles[i]
            let tipR = fanTips[i]
            feathers.append(rleaf(fcx, fcy, a, 0.36, tipR, 0.185, .feather))
            let tipPos = Rig.polar(cx: fcx, cy: fcy, angleFromUpDegrees: a, radius: tipR - 0.27)
            let tipIn = Rig.polar(cx: fcx, cy: fcy, angleFromUpDegrees: a, radius: tipR - 0.10)
            eyes.append(leaf(tipIn.x, tipIn.y, tipPos.x, tipPos.y, 0.115, .drop, 0, 10))
            seeds.append(Rig.ellipse(cx: tipPos.x, cy: tipPos.y, rx: 0.052, ry: 0.052, rotationDegrees: 0, segments: 14))
        }
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.165, 90, 13, 24)
        let bandShine = band(0, bcy, bandR + 0.018, 0.042, 99, 4.4, 8)
        let jewel = leaf(0, 0.70, 0, 0.92, 0.085, .drop, 0, 10)

        var parts: [FlatGreekRigPart] = []
        for (i, p) in feathers.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "feather\(i)"))
        }
        for (i, p) in eyes.enumerated() {
            parts.append(fPart(.accentLight, p, layer: .back, extrude: false, name: "featherEye\(i)"))
        }
        for (i, p) in seeds.enumerated() {
            parts.append(fPart(.accentShade, p, layer: .back, extrude: false, name: "featherSeed\(i)"))
        }
        parts.append(fPart(.accent, jewel, name: "jewel"))
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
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

    // MARK: - Poseidon — ocean clay + breaking seafoam wave crest

    private static func poseidon() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.52, -0.58, 0.42, 0.40, rot: 20),
            lobe(-0.02, -0.78, 0.42, 0.38, rot: 0),
            lobe(0.50, -0.60, 0.40, 0.38, rot: -16),
            lobe(-0.86, -0.10, 0.34, 0.36, rot: -18, s: 0.26),
            lobe(0.84, -0.14, 0.32, 0.34, rot: 14, s: 0.26),
            lobe(0.0, -0.02, 0.86, 0.82, rot: 0, s: 0.34),
        ]
        let curlBig = leaf(-0.16, 0.56, 0.54, 1.46, 0.27, .flame, 0.30, 16)
        let curlLeft = leaf(-0.46, 0.50, -0.94, 1.06, 0.20, .flame, -0.18, 14)
        let curlRight = leaf(0.34, 0.50, 0.99, 0.92, 0.18, .flame, 0.14, 14)
        let curlShine = leaf(-0.06, 0.78, 0.34, 1.32, 0.065, .leaf, 0.2, 12)
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.16, 90, 12.5, 24)
        let bandShine = band(0, bcy, bandR + 0.018, 0.04, 99, 4.2, 8)
        let parts = [
            fPart(.accent, curlLeft, layer: .back, name: "waveLeft"),
            fPart(.accent, curlRight, layer: .back, name: "waveRight"),
            fPart(.accent, curlBig, layer: .back, name: "waveCrest"),
            fPart(.accentLight, curlShine, layer: .back, extrude: false, name: "waveShine"),
            fPart(.accent, bandPoly, name: "foamBand"),
            fPart(.accentLight, bandShine, extrude: false, name: "bandShine"),
        ]
        return FlatGreekSpec(
            god: .poseidon,
            palette: FlatGreekPalette(
                body: 0x2E6FB8, accent: 0x8AE6DA, ink: 0x12325A, ivory: 0xF5FAF8,
                accentShade: 0x3FA9AC, accentLight: 0xD8FCF6
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.15),
            leanDegrees: -5
        )
    }

    // MARK: - Demeter — harvest green + golden wheat sheaf

    private static func demeter() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.54, -0.46, 0.40, 0.46, rot: 32),
            lobe(0.52, -0.50, 0.38, 0.44, rot: -30),
            lobe(-0.02, -0.72, 0.38, 0.32, rot: 0, s: 0.26),
            lobe(0.0, -0.02, 0.84, 0.82, rot: 0, s: 0.34),
        ]
        var ears: [[FlatGreekPoint]] = []
        ears += Rig.wheatEar(rootX: 0.0, rootY: 0.40, tipX: 0.0, tipY: 1.46, grainLength: 0.21, grainWidth: 0.118, pairs: 2)
        ears += Rig.wheatEar(rootX: -0.14, rootY: 0.36, tipX: -0.60, tipY: 1.24, grainLength: 0.19, grainWidth: 0.106, pairs: 2)
        ears += Rig.wheatEar(rootX: 0.14, rootY: 0.38, tipX: 0.58, tipY: 1.20, grainLength: 0.19, grainWidth: 0.106, pairs: 2)
        let earShine = leaf(0.045, 0.92, 0.04, 1.28, 0.028, .leaf, 0, 8)
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.16, 90, 13, 24)
        let bandShine = band(0, bcy, bandR + 0.018, 0.04, 98, 4.2, 8)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in ears.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "wheat\(i)"))
        }
        parts.append(fPart(.accentLight, earShine, layer: .back, extrude: false, name: "wheatShine"))
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
        return FlatGreekSpec(
            god: .demeter,
            palette: FlatGreekPalette(
                body: 0x5F7A33, accent: 0xFFD666, ink: 0x2C3C16, ivory: 0xFFF7E8,
                accentShade: 0xC9932C, accentLight: 0xFFF0B5
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.15),
            leanDegrees: -4
        )
    }

    // MARK: - Athena — slate owl + ear tufts + golden olive wreath

    private static func athena() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.72, -0.34, 0.36, 0.40, rot: 12, s: 0.26),
            lobe(0.70, -0.36, 0.35, 0.38, rot: -10, s: 0.26),
            lobe(-0.02, -0.70, 0.34, 0.26, rot: 0, s: 0.25),
            lobe(0.0, -0.04, 0.84, 0.80, rot: 0, s: 0.34),
        ]
        let tuftL = leaf(-0.42, 0.38, -0.92, 1.24, 0.25, .spike, -0.04, 12)
        let tuftR = leaf(0.40, 0.38, 0.88, 1.20, 0.24, .spike, 0.04, 12)
        let bcy = -1.22
        let bandR = 1.98
        let bandPoly = band(0, bcy, bandR, 0.17, 90, 15, 24)
        let bandShine = band(0, bcy, bandR + 0.018, 0.042, 100, 4.4, 8)
        let leafSpecs: [(Double, Double, Double, Double, Double, Double)] = [
            (-0.48, 0.46, -0.94, 0.92, 0.108, -0.05),
            (0.48, 0.46, 0.94, 0.92, 0.108, 0.05),
            (-0.27, 0.56, -0.52, 1.20, 0.112, -0.04),
            (0.27, 0.56, 0.52, 1.20, 0.112, 0.04),
            (0.0, 0.62, 0.0, 1.30, 0.118, 0.0),
        ]
        let wreath = leafSpecs.map { leaf($0.0, $0.1, $0.2, $0.3, $0.4, .leaf, $0.5, 14) }
        let leafShine = leaf(-0.03, 0.86, -0.03, 1.14, 0.028, .leaf, 0, 8)
        var parts: [FlatGreekRigPart] = [
            fPart(.body, tuftL, layer: .back, name: "earTuftLeft"),
            fPart(.body, tuftR, layer: .back, name: "earTuftRight"),
        ]
        for (i, p) in wreath.enumerated() {
            parts.append(fPart(.accent, p, name: "laurelLeaf\(i)"))
        }
        parts.append(fPart(.accentLight, leafShine, extrude: false, name: "laurelShine"))
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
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

    // MARK: - Apollo — sun clay + nine-ray sunburst + slim circlet

    private static func apollo() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.62, -0.44, 0.38, 0.36, rot: -14, s: 0.26),
            lobe(0.62, -0.46, 0.38, 0.36, rot: 12, s: 0.26),
            lobe(-0.02, -0.74, 0.38, 0.32, rot: 0, s: 0.26),
            lobe(0.0, -0.04, 0.86, 0.80, rot: 0, s: 0.34),
        ]
        let rcx = 0.0
        let rcy = 0.04
        let rayAngles: [Double] = [186, 162, 138, 114, 90, 66, 42, 18, -6]
        let rayTips: [Double] = [1.22, 1.46, 1.28, 1.50, 1.72, 1.50, 1.28, 1.46, 1.22]
        var parts: [FlatGreekRigPart] = []
        for i in 0..<rayAngles.count {
            let long = i % 2 == 1 || i == 4
            let ray = spike(
                rcx, rcy, rayAngles[i], 0.56, rayTips[i] - 0.56,
                long ? 0.14 : 0.115, taper: 0.82, roundTip: true
            )
            parts.append(fPart(.accent, ray, layer: .back, name: "ray\(i)"))
        }
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.15, 90, 11.5, 22)
        let bandShine = band(0, bcy, bandR + 0.016, 0.038, 99, 4, 8)
        parts.append(fPart(.accent, bandPoly, name: "circlet"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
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

    // MARK: - Artemis — moonlit silver + chunky crescent diadem

    private static func artemis() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.64, -0.30, 0.34, 0.50, rot: 16, s: 0.26),
            lobe(0.62, -0.32, 0.33, 0.48, rot: -14, s: 0.26),
            lobe(-0.02, -0.74, 0.34, 0.32, rot: 0, s: 0.25),
            lobe(0.0, -0.04, 0.80, 0.84, rot: 0, s: 0.34),
        ]
        let moon = Rig.crescent(cx: 0, cy: 1.30, outerRadius: 0.68, biteRadius: 0.56, sx: 0, sy: 0.20)
        let moonShine = Rig.crescent(cx: 0, cy: 1.315, outerRadius: 0.60, biteRadius: 0.525, sx: 0, sy: 0.165)
        let parts = [
            fPart(.accent, moon, layer: .back, name: "moonCrescent"),
            fPart(.accentLight, moonShine, layer: .back, extrude: false, name: "moonShine"),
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

    // MARK: - Ares — crimson helmet clay + swept gold crest + brow gem

    private static func ares() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.66, -0.40, 0.40, 0.46, rot: 14),
            lobe(0.64, -0.42, 0.39, 0.44, rot: -12),
            lobe(-0.02, -0.76, 0.34, 0.26, rot: 0, s: 0.25),
            lobe(0.0, -0.02, 0.84, 0.80, rot: 0, s: 0.34),
        ]
        let crest = [
            leaf(-0.56, 0.34, -1.06, 0.90, 0.125, .feather, -0.10),
            leaf(-0.42, 0.46, -0.90, 1.22, 0.155, .feather, -0.15),
            leaf(-0.22, 0.54, -0.56, 1.48, 0.175, .feather, -0.17),
            leaf(0.02, 0.56, -0.10, 1.62, 0.19, .feather, -0.14),
            leaf(0.30, 0.50, 0.18, 1.32, 0.14, .feather, -0.06),
        ]
        let crestShine = leaf(0.16, 0.76, 0.12, 1.24, 0.042, .leaf, 0, 10)
        let crestShine2 = leaf(-0.14, 0.78, -0.30, 1.32, 0.04, .leaf, -0.05, 10)
        let bcy = -1.22
        let bandR = 1.98
        let bandPoly = band(0, bcy, bandR, 0.175, 90, 14.5, 24)
        let bandShine = band(0, bcy, bandR + 0.02, 0.045, 99, 4.8, 8)
        let browGem = Rig.diamond(cx: 0, cy: 0.785, rx: 0.085, ry: 0.115)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in crest.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "crest\(i)"))
        }
        parts.append(fPart(.accentLight, crestShine, layer: .back, extrude: false, name: "crestShine"))
        parts.append(fPart(.accentLight, crestShine2, layer: .back, extrude: false, name: "crestShine2"))
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
        parts.append(fPart(.accentLight, browGem, name: "browGem"))
        return FlatGreekSpec(
            god: .ares,
            palette: FlatGreekPalette(
                body: 0xC0453A, accent: 0xF2B13E, ink: 0x4A1414, ivory: 0xFFF7E8,
                accentShade: 0xC58022, accentLight: 0xF9DA96
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.15),
            leanDegrees: -4
        )
    }

    // MARK: - Aphrodite — rose clay + scallop shell fan + pearl band

    private static func aphrodite() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.62, -0.42, 0.36, 0.46, rot: 16, s: 0.26),
            lobe(0.60, -0.44, 0.35, 0.44, rot: -14, s: 0.26),
            lobe(-0.02, -0.74, 0.36, 0.30, rot: 0, s: 0.25),
            lobe(0.0, -0.04, 0.84, 0.80, rot: 0, s: 0.34),
        ]
        let scx = 0.0
        let scy = 0.10
        let shellAngles: [Double] = [-72, -36, 0, 36, 72]
        let shellTips: [Double] = [1.42, 1.58, 1.66, 1.58, 1.42]
        let ribs = (0..<shellAngles.count).map { i in
            rleaf(scx, scy, shellAngles[i], 0.24, shellTips[i], 0.235, .round)
        }
        let grooveAngles: [Double] = [-54, -18, 18, 54]
        let grooves = grooveAngles.map { a -> [FlatGreekPoint] in
            let root = Rig.polar(cx: scx, cy: scy, angleFromUpDegrees: a, radius: 0.50)
            let tip = Rig.polar(cx: scx, cy: scy, angleFromUpDegrees: a, radius: 1.26)
            return leaf(root.x, root.y, tip.x, tip.y, 0.048, .leaf, 0, 8)
        }
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.16, 90, 12.5, 24)
        let pearl = Rig.ellipse(cx: 0, cy: 0.79, rx: 0.095, ry: 0.095, rotationDegrees: 0, segments: 22)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in ribs.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "shellRib\(i)"))
        }
        for (i, p) in grooves.enumerated() {
            parts.append(fPart(.accentShade, p, layer: .back, extrude: false, name: "shellGroove\(i)"))
        }
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, pearl, name: "pearl"))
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

    // MARK: - Hephaestus — copper forge clay + anvil crown

    private static func hephaestus() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.82, -0.12, 0.34, 0.40, rot: 8, s: 0.26),
            lobe(0.80, -0.14, 0.33, 0.38, rot: -8, s: 0.26),
            lobe(-0.50, -0.60, 0.46, 0.34, rot: 4),
            lobe(0.48, -0.62, 0.44, 0.32, rot: -4),
            lobe(-0.02, -0.80, 0.40, 0.26, rot: 0, s: 0.25),
            lobe(0.0, -0.04, 0.86, 0.76, rot: 0, s: 0.34),
        ]
        let anvilFoot = Rig.roundRect(cx: 0, cy: 0.76, width: 0.74, height: 0.17, radius: 0.06, segments: 5)
        let anvilWaist = Rig.roundRect(cx: 0, cy: 0.92, width: 0.28, height: 0.20, radius: 0.03, segments: 4)
        let anvilTop = Rig.roundRect(cx: 0.04, cy: 1.10, width: 0.78, height: 0.21, radius: 0.065, segments: 5)
        let anvilHorn = [
            FlatGreekPoint(x: -0.30, y: 1.205),
            FlatGreekPoint(x: -0.80, y: 1.17),
            FlatGreekPoint(x: -0.34, y: 1.045),
        ]
        let anvilShine = Rig.roundRect(cx: -0.14, cy: 1.155, width: 0.30, height: 0.045, radius: 0.02, segments: 4)
        let anvilShine2 = Rig.roundRect(cx: -0.20, cy: 0.775, width: 0.24, height: 0.04, radius: 0.02, segments: 4)
        let parts = [
            fPart(.accent, anvilFoot, name: "anvilFoot"),
            fPart(.accent, anvilWaist, name: "anvilWaist"),
            fPart(.accent, anvilHorn, name: "anvilHorn"),
            fPart(.accent, anvilTop, name: "anvilTop"),
            fPart(.accentLight, anvilShine, extrude: false, name: "anvilShine"),
            fPart(.accentLight, anvilShine2, extrude: false, name: "anvilShine2"),
        ]
        return FlatGreekSpec(
            god: .hephaestus,
            palette: FlatGreekPalette(
                body: 0x9A4A22, accent: 0xF2AE45, ink: 0x3E1D0E, ivory: 0xFFF7E8,
                accentShade: 0xC47C24, accentLight: 0xF9D79A
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.13),
            leanDegrees: -4
        )
    }

    // MARK: - Hermes — jade messenger clay + twin feather wings + band

    private static func hermes() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.70, -0.36, 0.42, 0.38, rot: 18),
            lobe(-0.10, -0.76, 0.38, 0.32, rot: 0, s: 0.26),
            lobe(0.60, -0.46, 0.34, 0.32, rot: -12, s: 0.26),
            lobe(0.82, 0.04, 0.30, 0.30, rot: 8, s: 0.26),
            lobe(0.0, -0.02, 0.86, 0.80, rot: 0, s: 0.34),
        ]
        let wingSpecs: [(Double, Double, Double, Double)] = [
            (0.34, 1.58, 0.155, 0.05),
            (0.96, 1.40, 0.16, 0.04),
            (1.30, 0.92, 0.14, 0.0),
        ]
        var wings: [[FlatGreekPoint]] = []
        for side in [-1.0, 1.0] {
            let rootX = side * 0.24
            let rootY = 0.44
            for spec in wingSpecs {
                wings.append(leaf(
                    rootX, rootY, side * spec.0, spec.1,
                    spec.2, .feather, side * spec.3, 14
                ))
            }
        }
        let wingShineL = leaf(-0.28, 0.76, -0.44, 1.36, 0.036, .leaf, 0, 10)
        let wingShineR = leaf(0.28, 0.76, 0.44, 1.34, 0.036, .leaf, 0, 10)
        let bcy = -1.25
        let bandR = 2.0
        let bandPoly = band(0, bcy, bandR, 0.165, 90, 13, 24)
        let bandShine = band(0, bcy, bandR + 0.018, 0.042, 98, 4.4, 8)
        let gem = Rig.diamond(cx: 0, cy: 0.79, rx: 0.075, ry: 0.10)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in wings.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "wing\(i)"))
        }
        parts.append(fPart(.accentLight, wingShineL, layer: .back, extrude: false, name: "wingShineLeft"))
        parts.append(fPart(.accentLight, wingShineR, layer: .back, extrude: false, name: "wingShineRight"))
        parts.append(fPart(.accent, bandPoly, name: "browBand"))
        parts.append(fPart(.accentLight, bandShine, extrude: false, name: "bandShine"))
        parts.append(fPart(.accentLight, gem, name: "browGem"))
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

    // MARK: - Dionysus — vine purple + leaves + hanging grape bunch

    private static func dionysus() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.68, -0.32, 0.38, 0.44, rot: 14, s: 0.26),
            lobe(0.66, -0.34, 0.36, 0.42, rot: -12, s: 0.26),
            lobe(-0.02, -0.76, 0.40, 0.32, rot: 0, s: 0.26),
            lobe(0.0, -0.04, 0.84, 0.80, rot: 0, s: 0.34),
        ]
        let vine = band(0, -0.10, 0.92, 0.075, 90, 46, 26)
        let leaves = [
            leaf(0.40, 0.68, 0.94, 1.14, 0.17, .leaf, 0.10, 14),
            leaf(0.12, 0.80, 0.48, 1.46, 0.16, .leaf, -0.08, 14),
            leaf(-0.60, 0.60, -0.96, 0.46, 0.14, .leaf, -0.10, 12),
        ]
        let gcx = -0.34
        let gcy = 1.08
        let grapeOffsets: [(Double, Double)] = [
            (-0.155, 0.115), (0.0, 0.13), (0.155, 0.115),
            (-0.08, -0.02), (0.08, -0.02),
            (0.0, -0.165),
        ]
        let grapes = grapeOffsets.map { off in
            Rig.ellipse(cx: gcx + off.0, cy: gcy + off.1, rx: 0.118, ry: 0.118, rotationDegrees: 0, segments: 20)
        }
        let leafShine = leaf(0.42, 0.78, 0.74, 1.06, 0.032, .leaf, 0.03, 8)
        var parts: [FlatGreekRigPart] = [fPart(.accent, vine, layer: .back, name: "vineArc")]
        for (i, g) in grapes.enumerated() {
            parts.append(fPart(.bodyLight, g, name: "grape\(i)"))
        }
        for (i, l) in leaves.enumerated() {
            parts.append(fPart(.accent, l, name: "vineLeaf\(i)"))
        }
        parts.append(fPart(.accentLight, leafShine, extrude: false, name: "leafShine"))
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

    // MARK: - Hades — hooded indigo cowl + five violet crystals

    private static func hades() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.60, 0.34, 0.40, 0.54, rot: 16),
            lobe(0.58, 0.34, 0.38, 0.52, rot: -14),
            lobe(-0.58, -0.54, 0.46, 0.38, rot: 6),
            lobe(0.56, -0.56, 0.44, 0.36, rot: -6),
            lobe(-0.02, -0.82, 0.40, 0.28, rot: 0, s: 0.25),
            lobe(0.0, -0.06, 0.82, 0.80, rot: 0, s: 0.34),
        ]
        let ccx = 0.0
        let ccy = 0.26
        let cAngles: [Double] = [144, 117, 90, 63, 36]
        let cLens: [Double] = [0.66, 1.04, 1.34, 1.04, 0.66]
        let cWidths: [Double] = [0.10, 0.135, 0.155, 0.135, 0.10]
        var crystals: [[FlatGreekPoint]] = []
        for i in 0..<cAngles.count {
            crystals.append(Rig.crystalPoint(
                cx: ccx, cy: ccy, angleDeg: cAngles[i], rRoot: 0.42,
                length: cLens[i], halfWidth: cWidths[i]
            ))
        }
        let shine1 = spike(ccx, ccy, 94, 0.72, 0.42, 0.028, taper: 0.5, roundTip: true)
        let shine2 = spike(ccx, ccy, 121, 0.66, 0.26, 0.024, taper: 0.5, roundTip: true)
        let shine3 = spike(ccx, ccy, 59, 0.66, 0.26, 0.024, taper: 0.5, roundTip: true)
        let bandPoly = band(0, -1.2, 1.94, 0.14, 90, 12, 22)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in crystals.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "crystal\(i)"))
        }
        parts.append(fPart(.accentLight, shine1, layer: .back, extrude: false, name: "crystalShine1"))
        parts.append(fPart(.accentLight, shine2, layer: .back, extrude: false, name: "crystalShine2"))
        parts.append(fPart(.accentLight, shine3, layer: .back, extrude: false, name: "crystalShine3"))
        parts.append(fPart(.accent, bandPoly, name: "hoodRim"))
        return FlatGreekSpec(
            god: .hades,
            palette: FlatGreekPalette(
                body: 0x4E3DA6, accent: 0xB49BFF, ink: 0x15102E, ivory: 0xF2EEFF,
                accentShade: 0x6C50D8, accentLight: 0xE4DAFF
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.13),
            leanDegrees: -4
        )
    }

    // MARK: - Persephone — spring orchid clay + leaf fan + pomegranate

    private static func persephone() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.56, -0.46, 0.42, 0.44, rot: 22),
            lobe(0.54, -0.48, 0.40, 0.42, rot: -20),
            lobe(0.0, -0.76, 0.38, 0.30, rot: 0, s: 0.25),
            lobe(0.0, -0.04, 0.82, 0.80, rot: 0, s: 0.34),
        ]
        let lcx = 0.0
        let lcy = 0.15
        let lAngles: [Double] = [-76, -42, 0, 42, 76]
        let lTips: [Double] = [1.10, 1.38, 1.60, 1.38, 1.10]
        var leaves: [[FlatGreekPoint]] = []
        for i in 0..<lAngles.count {
            leaves.append(rleaf(
                lcx, lcy, lAngles[i], 0.36, lTips[i], 0.155, .leaf,
                i % 2 == 0 ? -0.05 : 0.05
            ))
        }
        let fruit = Rig.ellipse(cx: 0, cy: 0.98, rx: 0.34, ry: 0.32, rotationDegrees: 0, segments: 34)
        let calyx = [
            spike(0, 1.26, 90, 0.0, 0.18, 0.065, taper: 0.6, roundTip: false),
            spike(0, 1.26, 60, 0.0, 0.15, 0.055, taper: 0.6, roundTip: false),
            spike(0, 1.26, 120, 0.0, 0.15, 0.055, taper: 0.6, roundTip: false),
        ]
        let fruitShine = Rig.ellipse(cx: -0.12, cy: 1.08, rx: 0.075, ry: 0.045, rotationDegrees: -35, segments: 14)
        var parts: [FlatGreekRigPart] = []
        for (i, p) in leaves.enumerated() {
            parts.append(fPart(.accent, p, layer: .back, name: "springLeaf\(i)"))
        }
        parts.append(fPart(.bodyLight, fruit, name: "pomegranate"))
        for (i, p) in calyx.enumerated() {
            parts.append(fPart(.bodyLight, p, name: "calyx\(i)"))
        }
        parts.append(fPart(.accentLight, fruitShine, extrude: false, name: "fruitShine"))
        return FlatGreekSpec(
            god: .persephone,
            palette: FlatGreekPalette(
                body: 0xA4549C, accent: 0x9BD07A, ink: 0x3A1640, ivory: 0xFFF7E8,
                shade: 0x7A3A7E, bodyLight: 0xE7B0DE,
                accentShade: 0x5F9E4A, accentLight: 0xD9F2BC
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.13),
            leanDegrees: -4
        )
    }

    // MARK: - Hestia — hearth terracotta + three-flame crown + band

    private static func hestia() -> FlatGreekSpec {
        let lobes = [
            lobe(-0.58, 0.40, 0.40, 0.44, rot: 14, s: 0.26),
            lobe(0.56, 0.40, 0.38, 0.42, rot: -12, s: 0.26),
            lobe(-0.60, -0.50, 0.44, 0.36, rot: 8),
            lobe(0.58, -0.52, 0.42, 0.34, rot: -8),
            lobe(-0.02, -0.78, 0.40, 0.28, rot: 0, s: 0.25),
            lobe(0.0, -0.06, 0.82, 0.80, rot: 0, s: 0.34),
        ]
        let flameL = leaf(-0.24, 0.56, -0.52, 1.24, 0.19, .flame, -0.12, 14)
        let flameR = leaf(0.26, 0.54, 0.52, 1.22, 0.18, .flame, 0.12, 14)
        let flameC = leaf(0.0, 0.56, 0.06, 1.66, 0.27, .flame, 0.04, 16)
        let flameCore = leaf(0.02, 0.66, 0.04, 1.32, 0.115, .flame, 0.03, 12)
        let bcy = -1.22
        let bandR = 1.98
        let bandPoly = band(0, bcy, bandR, 0.175, 90, 14, 24)
        let bandShine = band(0, bcy, bandR + 0.02, 0.045, 98.5, 4.6, 8)
        let parts = [
            fPart(.accent, flameL, name: "flameLeft"),
            fPart(.accent, flameR, name: "flameRight"),
            fPart(.accent, flameC, name: "flameCenter"),
            fPart(.accentLight, flameCore, extrude: false, name: "flameCore"),
            fPart(.accent, bandPoly, name: "hearthBand"),
            fPart(.accentLight, bandShine, extrude: false, name: "bandShine"),
        ]
        return FlatGreekSpec(
            god: .hestia,
            palette: FlatGreekPalette(
                body: 0xB45E42, accent: 0xFFC45A, ink: 0x5A2416, ivory: 0xFFF7E8,
                accentShade: 0xD08A2C, accentLight: 0xFFE9B0
            ),
            lobes: lobes,
            parts: parts,
            face: FlatGreekPoint(x: 0.00, y: 0.13),
            leanDegrees: -4
        )
    }
}
