import Foundation

// MARK: - Flat Greek catalog

/// Hand-authored catalog of the fifteen Flat Greek Olympians.
///
/// Every god is a pure flat emblem: a radial-harmonic body silhouette, three
/// inks (`body`, `accent`, `ink`) plus shared ivory eyes, and four to eight
/// embedded motif parts. No hands, no weapons, no outlines, no gradients.
///
/// `spec(for:)` and `all` are computed fresh on every access: no mutable
/// global state, fully deterministic and `Sendable`-safe.
public enum FlatGreekCatalog {
    /// All fifteen gods in `FlatGreekGod.allCases` order.
    public static var all: [FlatGreekSpec] {
        FlatGreekGod.allCases.map { spec(for: $0) }
    }

    /// Returns the deterministic avatar spec for `god`.
    public static func spec(for god: FlatGreekGod) -> FlatGreekSpec {
        switch god {
        case .zeus: return zeus
        case .hera: return hera
        case .poseidon: return poseidon
        case .demeter: return demeter
        case .athena: return athena
        case .apollo: return apollo
        case .artemis: return artemis
        case .ares: return ares
        case .aphrodite: return aphrodite
        case .hephaestus: return hephaestus
        case .hermes: return hermes
        case .dionysus: return dionysus
        case .hades: return hades
        case .persephone: return persephone
        case .hestia: return hestia
        }
    }

    // MARK: - Construction helpers

    private static func palette(
        body: UInt32,
        accent: UInt32,
        ink: UInt32,
        ivory: UInt32 = 0xF7F2E8
    ) -> FlatGreekPalette {
        FlatGreekPalette(
            body: FlatGreekRGB(hex: body),
            accent: FlatGreekRGB(hex: accent),
            ink: FlatGreekRGB(hex: ink),
            ivory: FlatGreekRGB(hex: ivory)
        )
    }

    /// Grok-like up-right eye pair shared by all fifteen gods: pair centre
    /// (0.14, 0.10) body units, gap 0.42, 0.21 x 0.46 pills, +24 degree tilt.
    private static var standardEye: FlatGreekEyeSpec {
        FlatGreekEyeSpec(
            center: FlatGreekPoint(x: 0.14, y: 0.10),
            gap: 0.42,
            size: FlatGreekPoint(x: 0.21, y: 0.46),
            tiltDegrees: 24
        )
    }

    private static func makeSpec(
        god: FlatGreekGod,
        palette: FlatGreekPalette,
        radius: Double,
        harmonics: [FlatGreekHarmonic],
        wobble: Double,
        parts: [FlatGreekPart],
        cycle: [FlatGreekBlock],
        restingExpression: FlatGreekExpression,
        bobAmplitude: Double
    ) -> FlatGreekSpec {
        FlatGreekSpec(
            god: god,
            palette: palette,
            radius: radius,
            harmonics: harmonics,
            wobble: wobble,
            parts: parts,
            eye: standardEye,
            cycle: cycle,
            restingExpression: restingExpression,
            bobAmplitude: bobAmplitude
        )
    }

    private static func harmonic(_ frequency: Int, _ amplitude: Double, _ phase: Double = 0) -> FlatGreekHarmonic {
        FlatGreekHarmonic(frequency: frequency, amplitude: amplitude, phase: phase)
    }

    private static func part(
        _ name: String,
        _ layer: FlatGreekPartLayer,
        _ ink: FlatGreekInk,
        _ angle: Double,
        _ radial: Double,
        _ shapes: [FlatGreekShape]
    ) -> FlatGreekPart {
        FlatGreekPart(
            name: name,
            layer: layer,
            ink: ink,
            anchor: FlatGreekAnchor(angleDegrees: angle, radial: radial),
            shapes: shapes
        )
    }

    private static func polygon(_ points: (Double, Double)...) -> FlatGreekShape {
        .polygon(points.map { FlatGreekPoint(x: $0.0, y: $0.1) })
    }

    private static func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> FlatGreekShape {
        .ellipse(center: FlatGreekPoint(x: x, y: y), radii: FlatGreekPoint(x: rx, y: ry))
    }

    private static func capsule(
        _ ax: Double,
        _ ay: Double,
        _ bx: Double,
        _ by: Double,
        _ radius: Double
    ) -> FlatGreekShape {
        .capsule(a: FlatGreekPoint(x: ax, y: ay), b: FlatGreekPoint(x: bx, y: by), radius: radius)
    }

    private static func crescent(
        _ x: Double,
        _ y: Double,
        _ radius: Double,
        _ ox: Double,
        _ oy: Double,
        _ bite: Double
    ) -> FlatGreekShape {
        .crescent(
            center: FlatGreekPoint(x: x, y: y),
            radius: radius,
            offset: FlatGreekPoint(x: ox, y: oy),
            biteRadius: bite
        )
    }

    private static func block(_ state: FlatGreekState, _ duration: Double) -> FlatGreekBlock {
        FlatGreekBlock(state: state, duration: duration)
    }

    // MARK: - Gods

    // MARK: - Zeus
    // Intent: King of Olympus: cloud-lobe silhouette with a golden thunder-crown woven behind the brow; ink cloud-belly swirl and cheek bolts.
    // Motifs: bolt-crown, cloud-puffs, cloud-belly, brow-gem, cheek-bolts, crown-band.
    private static var zeus: FlatGreekSpec {
        makeSpec(
            god: .zeus,
            palette: palette(body: 0x4B5BEF, accent: 0xF5C24A, ink: 0x1E2466),
            radius: 126,
            harmonics: [
                harmonic(2, 0.055, 0.4),
                harmonic(3, 0.06, 1.2),
                harmonic(5, 0.035, 0.2),
            ],
            wobble: 1.0,
            parts: [
                part("bolt-crown", .back, .accent, 90, 0.86, [
                    polygon(
                        (-0.075, -0.06), (0.06, -0.06), (0.02, 0.1), (0.12, 0.1), (-0.02, 0.44), (0.01, 0.18),
                        (-0.09, 0.18),
                    ),
                    polygon(
                        (-0.24, -0.04), (-0.15, -0.04), (-0.18, 0.08), (-0.1, 0.08), (-0.24, 0.34),
                        (-0.21, 0.16), (-0.29, 0.16),
                    ),
                    polygon(
                        (0.24, -0.04), (0.15, -0.04), (0.18, 0.08), (0.29, 0.16), (0.21, 0.16), (0.24, 0.34),
                        (0.1, 0.08),
                    ),
                ]),
                part("cloud-puffs", .back, .accent, 90, 0.86, [
                    ellipse(-0.34, 0.06, 0.15, 0.13),
                    ellipse(0.34, 0.06, 0.15, 0.13),
                ]),
                part("cloud-belly", .body, .ink, 270, 0.52, [
                    ellipse(0.0, -0.02, 0.3, 0.17),
                    ellipse(-0.17, 0.07, 0.15, 0.11),
                    ellipse(0.16, 0.05, 0.16, 0.11),
                ]),
                part("brow-gem", .front, .accent, 90, 0.72, [
                    polygon((0.0, 0.11), (0.075, 0.01), (0.0, -0.09), (-0.075, 0.01)),
                ]),
                part("cheek-bolts", .front, .ink, 270, 0.42, [
                    polygon(
                        (-0.4, -0.02), (-0.34, -0.02), (-0.36, 0.04), (-0.31, 0.04), (-0.4, 0.16),
                        (-0.38, 0.09), (-0.43, 0.09),
                    ),
                    polygon(
                        (0.4, -0.02), (0.34, -0.02), (0.36, 0.04), (0.31, 0.04), (0.4, 0.16), (0.38, 0.09),
                        (0.43, 0.09),
                    ),
                ]),
                part("crown-band", .front, .ink, 90, 0.62, [capsule(-0.36, 0.0, 0.36, 0.0, 0.035)]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.34),
                block(.idle, 1.8),
                block(.curious, 1.4),
                block(.idle, 1.8),
                block(.celebrate, 1.3),
            ],
            restingExpression: .attentive,
            bobAmplitude: 0.04
        )
    }

    // MARK: - Hera
    // Intent: Queen of Olympus: stately wide silhouette with a peacock-feather fan and ink feather-eyes behind the head; diadem and embedded peacock rings.
    // Motifs: peacock-fan, peacock-eyes, peacock-rings, peacock-pupils, diadem, diadem-gem, diadem-ribbons.
    private static var hera: FlatGreekSpec {
        makeSpec(
            god: .hera,
            palette: palette(body: 0x2F7F86, accent: 0xF3C35B, ink: 0x123540),
            radius: 118,
            harmonics: [
                harmonic(2, 0.06, 0.0),
                harmonic(6, 0.03, 0.5),
            ],
            wobble: 0.9,
            parts: [
                part("peacock-fan", .back, .accent, 90, 0.84, [
                    capsule(0.0, -0.04, -0.4, 0.16, 0.065),
                    capsule(0.0, -0.04, -0.21, 0.35, 0.07),
                    capsule(0.0, -0.04, 0.0, 0.44, 0.075),
                    capsule(0.0, -0.04, 0.21, 0.35, 0.07),
                    capsule(0.0, -0.04, 0.4, 0.16, 0.065),
                    ellipse(0.0, 0.0, 0.22, 0.1),
                ]),
                part("peacock-eyes", .back, .ink, 90, 0.84, [
                    ellipse(-0.34, 0.18, 0.042, 0.048),
                    ellipse(0.34, 0.18, 0.042, 0.048),
                    ellipse(0.0, 0.38, 0.046, 0.052),
                    ellipse(-0.19, 0.32, 0.038, 0.044),
                    ellipse(0.19, 0.32, 0.038, 0.044),
                    ellipse(-0.13, 0.15, 0.038, 0.044),
                    ellipse(0.13, 0.15, 0.038, 0.044),
                ]),
                part("peacock-rings", .body, .accent, 270, 0.55, [
                    ellipse(-0.35, 0.02, 0.095, 0.115),
                    ellipse(0.35, 0.02, 0.095, 0.115),
                ]),
                part("peacock-pupils", .body, .ink, 270, 0.55, [
                    ellipse(-0.35, 0.02, 0.048, 0.062),
                    ellipse(0.35, 0.02, 0.048, 0.062),
                ]),
                part("diadem", .front, .accent, 90, 0.7, [
                    capsule(-0.4, 0.0, 0.4, 0.0, 0.045),
                    polygon((0.0, 0.17), (0.085, 0.05), (0.0, -0.05), (-0.085, 0.05)),
                    polygon((-0.24, 0.15), (-0.18, 0.05), (-0.12, 0.15)),
                    polygon((0.24, 0.15), (0.18, 0.05), (0.12, 0.15)),
                ]),
                part("diadem-gem", .front, .ink, 90, 0.7, [ellipse(0.0, 0.0, 0.055, 0.07)]),
                part("diadem-ribbons", .front, .ink, 90, 0.7, [
                    capsule(-0.42, 0.0, -0.5, -0.24, 0.032),
                    capsule(0.42, 0.0, 0.5, -0.24, 0.032),
                ]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.5),
                block(.idle, 1.6),
                block(.happy, 1.6),
            ],
            restingExpression: .proud,
            bobAmplitude: 0.034
        )
    }

    // MARK: - Poseidon
    // Intent: Lord of the Seas: wave-curl silhouette; three-pronged wave crest merged into the forehead contour, curling ink wave chest and accent foam.
    // Motifs: wave-crest, wave-chest, chest-foam, brow-wave, brow-wave-core, cheek-foam.
    private static var poseidon: FlatGreekSpec {
        makeSpec(
            god: .poseidon,
            palette: palette(body: 0x1F6F8B, accent: 0xF2C14E, ink: 0x0C2C3E),
            radius: 124,
            harmonics: [
                harmonic(3, 0.075, 0.8),
                harmonic(5, 0.045, 2.1),
                harmonic(2, 0.03, 0.2),
            ],
            wobble: 1.15,
            parts: [
                part("wave-crest", .back, .accent, 90, 0.84, [
                    ellipse(0.0, -0.02, 0.27, 0.11),
                    capsule(0.0, -0.06, 0.05, 0.46, 0.085),
                    capsule(-0.12, -0.04, -0.32, 0.28, 0.07),
                    capsule(0.12, -0.04, 0.32, 0.28, 0.07),
                ]),
                part("wave-chest", .body, .ink, 270, 0.45, [
                    crescent(0.02, 0.02, 0.22, -0.1, -0.06, 0.17),
                    capsule(-0.34, -0.06, -0.12, -0.02, 0.045),
                    capsule(-0.3, -0.17, -0.08, -0.13, 0.04),
                ]),
                part("chest-foam", .body, .accent, 270, 0.52, [
                    ellipse(-0.31, 0.1, 0.05, 0.05),
                    ellipse(-0.21, 0.19, 0.035, 0.035),
                    ellipse(0.28, 0.06, 0.045, 0.045),
                    ellipse(0.37, 0.15, 0.03, 0.03),
                ]),
                part("brow-wave", .front, .accent, 90, 0.62, [
                    crescent(0.0, 0.01, 0.1, -0.055, -0.02, 0.075),
                    ellipse(0.07, 0.04, 0.03, 0.03),
                ]),
                part("brow-wave-core", .front, .ink, 90, 0.62, [ellipse(-0.02, 0.0, 0.032, 0.032)]),
                part("cheek-foam", .front, .accent, 270, 0.44, [
                    ellipse(-0.42, 0.05, 0.045, 0.045),
                    ellipse(0.42, 0.05, 0.045, 0.045),
                    ellipse(-0.33, -0.06, 0.028, 0.028),
                    ellipse(0.33, -0.06, 0.028, 0.028),
                ]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.36),
                block(.idle, 2.0),
                block(.curious, 1.4),
                block(.idle, 1.8),
                block(.streaming, 1.6),
            ],
            restingExpression: .proud,
            bobAmplitude: 0.042
        )
    }

    // MARK: - Demeter
    // Intent: Bringer of Harvest: gentle pear silhouette; wheat-ear crown of capsule grains, ink sheaf belly and harvest dots.
    // Motifs: wheat-ears, wheat-grains, sheaf-belly, harvest-dots, brow-band, cheek-leaves.
    private static var demeter: FlatGreekSpec {
        makeSpec(
            god: .demeter,
            palette: palette(body: 0xB98A3C, accent: 0xFFDD7A, ink: 0x573A15),
            radius: 116,
            harmonics: [
                harmonic(2, 0.05, 3.14),
                harmonic(3, 0.045, 0.2),
                harmonic(5, 0.025, 1.0),
            ],
            wobble: 0.95,
            parts: [
                part("wheat-ears", .back, .ink, 90, 0.82, [
                    capsule(0.0, -0.06, -0.24, 0.4, 0.032),
                    capsule(0.0, -0.06, 0.0, 0.46, 0.035),
                    capsule(0.0, -0.06, 0.24, 0.4, 0.032),
                    capsule(-0.13, 0.16, -0.19, 0.27, 0.055),
                    capsule(-0.18, 0.28, -0.24, 0.39, 0.05),
                    capsule(0.0, 0.13, 0.0, 0.24, 0.06),
                    capsule(0.0, 0.27, 0.0, 0.38, 0.058),
                    capsule(0.0, 0.41, 0.0, 0.5, 0.052),
                    capsule(0.13, 0.16, 0.19, 0.27, 0.055),
                    capsule(0.18, 0.28, 0.24, 0.39, 0.05),
                ]),
                part("wheat-grains", .back, .accent, 90, 0.82, [
                    capsule(-0.13, 0.175, -0.185, 0.27, 0.03),
                    capsule(-0.175, 0.295, -0.235, 0.385, 0.028),
                    capsule(0.0, 0.14, 0.0, 0.235, 0.034),
                    capsule(0.0, 0.28, 0.0, 0.37, 0.033),
                    capsule(0.0, 0.42, 0.0, 0.49, 0.03),
                    capsule(0.13, 0.175, 0.185, 0.27, 0.03),
                    capsule(0.175, 0.295, 0.235, 0.385, 0.028),
                ]),
                part("sheaf-belly", .body, .ink, 270, 0.44, [
                    capsule(-0.12, -0.16, -0.18, 0.14, 0.032),
                    capsule(0.0, -0.18, 0.0, 0.16, 0.032),
                    capsule(0.12, -0.16, 0.18, 0.14, 0.032),
                    capsule(-0.26, 0.0, 0.26, 0.0, 0.04),
                ]),
                part("harvest-dots", .body, .accent, 270, 0.56, [
                    ellipse(-0.26, 0.12, 0.045, 0.045),
                    ellipse(0.24, 0.1, 0.045, 0.045),
                    ellipse(-0.1, -0.02, 0.036, 0.036),
                    ellipse(0.1, 0.2, 0.036, 0.036),
                ]),
                part("brow-band", .front, .ink, 90, 0.62, [
                    capsule(-0.3, 0.0, 0.3, 0.0, 0.04),
                    ellipse(0.0, 0.02, 0.06, 0.075),
                ]),
                part("cheek-leaves", .front, .accent, 270, 0.44, [
                    capsule(-0.42, -0.04, -0.31, 0.05, 0.05),
                    capsule(0.42, -0.04, 0.31, 0.05, 0.05),
                ]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.5),
                block(.idle, 1.5),
                block(.happy, 1.6),
            ],
            restingExpression: .happy,
            bobAmplitude: 0.036
        )
    }

    // MARK: - Athena
    // Intent: Goddess of Wisdom: owl-wide aegis-like silhouette; embedded owl eyes and beak on the chest, olive sprig at the temple, low helmet crest.
    // Motifs: helmet-crest, owl-discs, owl-pupils, olive-sprig, brow-gem, helmet-brow-band.
    private static var athena: FlatGreekSpec {
        makeSpec(
            god: .athena,
            palette: palette(body: 0x5D7F78, accent: 0xF2C14E, ink: 0x1F3533),
            radius: 120,
            harmonics: [
                harmonic(2, 0.045, 0.0),
                harmonic(4, 0.055, 0.0),
                harmonic(6, 0.025, 0.4),
            ],
            wobble: 0.85,
            parts: [
                part("helmet-crest", .back, .accent, 90, 0.86, [
                    ellipse(0.0, 0.0, 0.36, 0.12),
                    capsule(-0.32, 0.02, 0.0, 0.28, 0.085),
                    capsule(0.0, 0.28, 0.32, 0.02, 0.085),
                ]),
                part("owl-discs", .body, .accent, 270, 0.4, [
                    ellipse(-0.16, 0.02, 0.13, 0.14),
                    ellipse(0.16, 0.02, 0.13, 0.14),
                ]),
                part("owl-pupils", .body, .ink, 270, 0.4, [
                    ellipse(-0.16, 0.02, 0.062, 0.072),
                    ellipse(0.16, 0.02, 0.062, 0.072),
                    polygon((0.0, 0.02), (-0.055, -0.07), (0.055, -0.07)),
                ]),
                part("olive-sprig", .front, .accent, 165, 0.73, [
                    capsule(-0.1, -0.1, -0.04, 0.06, 0.028),
                    capsule(-0.1, -0.08, -0.18, -0.01, 0.05),
                    capsule(-0.07, -0.01, 0.0, 0.06, 0.05),
                    capsule(-0.09, -0.11, -0.03, -0.06, 0.04),
                ]),
                part("brow-gem", .front, .ink, 90, 0.6, [
                    polygon((0.0, 0.09), (0.06, 0.0), (0.0, -0.09), (-0.06, 0.0)),
                ]),
                part("helmet-brow-band", .front, .ink, 90, 0.56, [capsule(-0.32, 0.0, 0.32, 0.0, 0.035)]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.thinking, 1.8),
                block(.idle, 1.8),
                block(.curious, 1.3),
            ],
            restingExpression: .attentive,
            bobAmplitude: 0.033
        )
    }

    // MARK: - Apollo
    // Intent: Lord of the Sun: sun-star silhouette with capsule ray crown; ink sun-disc with an embedded accent lyre motif and brow sun.
    // Motifs: sun-rays, sun-disc, lyre-motif, brow-sun, brow-sun-core, cheek-freckles.
    private static var apollo: FlatGreekSpec {
        makeSpec(
            god: .apollo,
            palette: palette(body: 0xE2923A, accent: 0xFFD45C, ink: 0x5E2E0E),
            radius: 120,
            harmonics: [
                harmonic(2, 0.025, 0.0),
                harmonic(8, 0.06, 0.0),
                harmonic(10, 0.03, 0.2),
            ],
            wobble: 1.05,
            parts: [
                part("sun-rays", .back, .accent, 90, 0.84, [
                    capsule(0.0, -0.08, -0.46, 0.19, 0.06),
                    capsule(0.0, -0.08, -0.28, 0.4, 0.06),
                    capsule(0.0, -0.08, 0.0, 0.5, 0.065),
                    capsule(0.0, -0.08, 0.28, 0.4, 0.06),
                    capsule(0.0, -0.08, 0.46, 0.19, 0.06),
                    ellipse(0.0, -0.02, 0.24, 0.1),
                ]),
                part("sun-disc", .body, .ink, 270, 0.42, [ellipse(0.0, 0.0, 0.24, 0.2)]),
                part("lyre-motif", .body, .accent, 270, 0.42, [
                    capsule(-0.12, -0.1, -0.14, 0.1, 0.035),
                    capsule(0.12, -0.1, 0.14, 0.1, 0.035),
                    capsule(-0.17, -0.12, 0.17, -0.12, 0.038),
                    capsule(-0.16, 0.12, 0.16, 0.12, 0.03),
                    capsule(0.0, -0.08, 0.0, 0.08, 0.02),
                    capsule(-0.065, -0.08, -0.065, 0.08, 0.018),
                    capsule(0.065, -0.08, 0.065, 0.08, 0.018),
                ]),
                part("brow-sun", .front, .accent, 90, 0.6, [
                    ellipse(0.0, 0.0, 0.06, 0.06),
                    ellipse(-0.13, 0.0, 0.026, 0.026),
                    ellipse(0.13, 0.0, 0.026, 0.026),
                    ellipse(0.0, 0.13, 0.026, 0.026),
                    ellipse(0.0, -0.13, 0.026, 0.026),
                ]),
                part("brow-sun-core", .front, .ink, 90, 0.6, [ellipse(0.0, 0.0, 0.032, 0.032)]),
                part("cheek-freckles", .front, .accent, 270, 0.5, [
                    ellipse(-0.38, 0.1, 0.036, 0.036),
                    ellipse(0.38, 0.1, 0.036, 0.036),
                    ellipse(-0.44, -0.02, 0.026, 0.026),
                    ellipse(0.44, -0.02, 0.026, 0.026),
                ]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.34),
                block(.idle, 1.8),
                block(.curious, 1.4),
                block(.idle, 1.6),
                block(.celebrate, 1.6),
            ],
            restingExpression: .happy,
            bobAmplitude: 0.043
        )
    }

    // MARK: - Artemis
    // Intent: Goddess of the Hunt: slender crescent silhouette; crescent-moon crown, moon-phase dots and ink moon slivers, with a star motif.
    // Motifs: crescent-moon, moon-phases, moon-slivers, star-motif, star-core, temple-stars.
    private static var artemis: FlatGreekSpec {
        makeSpec(
            god: .artemis,
            palette: palette(body: 0x6F95AD, accent: 0xF2D488, ink: 0x263D50),
            radius: 116,
            harmonics: [
                harmonic(2, 0.07, 3.1416),
                harmonic(6, 0.03, 0.4),
                harmonic(4, 0.025, 0.0),
            ],
            wobble: 0.9,
            parts: [
                part("crescent-moon", .back, .accent, 90, 0.82, [crescent(0.0, 0.08, 0.4, 0.0, 0.2, 0.33)]),
                part("moon-phases", .body, .accent, 270, 0.42, [
                    ellipse(-0.24, 0.1, 0.065, 0.065),
                    ellipse(0.0, 0.16, 0.055, 0.055),
                    ellipse(0.24, 0.1, 0.042, 0.055),
                ]),
                part("moon-slivers", .body, .ink, 270, 0.35, [
                    crescent(-0.38, 0.06, 0.1, 0.05, 0.0, 0.085),
                    crescent(0.38, 0.06, 0.1, -0.05, 0.0, 0.085),
                ]),
                part("star-motif", .front, .accent, 90, 0.56, [
                    polygon(
                        (0.0, 0.12), (0.035, 0.035), (0.12, 0.0), (0.035, -0.035), (0.0, -0.12),
                        (-0.035, -0.035), (-0.12, 0.0), (-0.035, 0.035),
                    ),
                ]),
                part("star-core", .front, .ink, 90, 0.56, [ellipse(0.0, 0.0, 0.032, 0.032)]),
                part("temple-stars", .front, .accent, 270, 0.42, [
                    ellipse(-0.36, -0.06, 0.035, 0.035),
                    ellipse(0.36, -0.04, 0.03, 0.03),
                    ellipse(0.28, 0.1, 0.025, 0.025),
                ]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.5),
                block(.idle, 1.8),
                block(.sleeping, 1.6),
            ],
            restingExpression: .curious,
            bobAmplitude: 0.038
        )
    }

    // MARK: - Ares
    // Intent: God of War: wide-jawed silhouette; Corinthian helmet crest merged into the crown, ink cheek guards, brow guard and war chevron.
    // Motifs: helmet-crest, cheek-guards, temple-studs, brow-guard, brow-rivet, war-chevron.
    private static var ares: FlatGreekSpec {
        makeSpec(
            god: .ares,
            palette: palette(body: 0xB6453C, accent: 0xF2C14E, ink: 0x521411),
            radius: 122,
            harmonics: [
                harmonic(4, 0.06, 0.0),
                harmonic(2, 0.045, 0.0),
                harmonic(3, 0.025, 1.0),
            ],
            wobble: 1.0,
            parts: [
                part("helmet-crest", .back, .accent, 90, 0.84, [
                    ellipse(0.0, 0.02, 0.34, 0.14),
                    capsule(-0.34, 0.04, -0.1, 0.26, 0.1),
                    capsule(-0.1, 0.26, 0.1, 0.26, 0.11),
                    capsule(0.1, 0.26, 0.34, 0.04, 0.1),
                ]),
                part("cheek-guards", .body, .ink, 270, 0.45, [
                    polygon(
                        (-0.46, 0.24), (-0.62, 0.16), (-0.68, -0.02), (-0.6, -0.18), (-0.5, -0.1),
                        (-0.48, 0.08),
                    ),
                    polygon((0.46, 0.24), (0.62, 0.16), (0.68, -0.02), (0.6, -0.18), (0.5, -0.1), (0.48, 0.08)),
                ]),
                part("temple-studs", .body, .accent, 90, 0.62, [
                    ellipse(-0.56, -0.24, 0.055, 0.075),
                    ellipse(0.56, -0.24, 0.055, 0.075),
                ]),
                part("brow-guard", .front, .accent, 90, 0.58, [
                    capsule(-0.34, 0.02, 0.0, -0.08, 0.055),
                    capsule(0.0, -0.08, 0.34, 0.02, 0.055),
                ]),
                part("brow-rivet", .front, .ink, 90, 0.58, [
                    polygon((0.0, 0.01), (0.05, -0.06), (0.0, -0.13), (-0.05, -0.06)),
                ]),
                part("war-chevron", .front, .ink, 270, 0.4, [
                    capsule(-0.14, 0.1, 0.0, -0.01, 0.045),
                    capsule(0.0, -0.01, 0.14, 0.1, 0.045),
                    capsule(-0.09, -0.04, 0.0, -0.12, 0.032),
                    capsule(0.0, -0.12, 0.09, -0.04, 0.032),
                ]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.3),
                block(.idle, 1.8),
                block(.working, 1.6),
            ],
            restingExpression: .unimpressed,
            bobAmplitude: 0.036
        )
    }

    // MARK: - Aphrodite
    // Intent: Goddess of Love: soft scalloped silhouette; scallop-shell fan behind the head, shell ridges on the body and ivory pearl dots.
    // Motifs: shell-fan, shell-corset, shell-ribs, brow-shell, brow-gem, pearl-dots.
    private static var aphrodite: FlatGreekSpec {
        makeSpec(
            god: .aphrodite,
            palette: palette(body: 0xD9789A, accent: 0xFFCF8F, ink: 0x6E2A43),
            radius: 116,
            harmonics: [
                harmonic(2, 0.045, 0.0),
                harmonic(6, 0.04, 0.3),
                harmonic(8, 0.025, 0.0),
            ],
            wobble: 0.9,
            parts: [
                part("shell-fan", .back, .accent, 90, 0.84, [
                    ellipse(0.0, 0.02, 0.26, 0.12),
                    capsule(0.0, -0.06, -0.42, 0.14, 0.06),
                    capsule(0.0, -0.06, -0.32, 0.29, 0.062),
                    capsule(0.0, -0.06, -0.17, 0.4, 0.064),
                    capsule(0.0, -0.06, 0.0, 0.44, 0.066),
                    capsule(0.0, -0.06, 0.17, 0.4, 0.064),
                    capsule(0.0, -0.06, 0.32, 0.29, 0.062),
                    capsule(0.0, -0.06, 0.42, 0.14, 0.06),
                ]),
                part("shell-corset", .body, .accent, 270, 0.42, [
                    capsule(0.0, 0.1, -0.26, -0.16, 0.045),
                    capsule(0.0, 0.1, -0.14, -0.22, 0.045),
                    capsule(0.0, 0.1, 0.0, -0.24, 0.045),
                    capsule(0.0, 0.1, 0.14, -0.22, 0.045),
                    capsule(0.0, 0.1, 0.26, -0.16, 0.045),
                ]),
                part("shell-ribs", .body, .ink, 270, 0.42, [
                    capsule(0.0, 0.0, -0.2, -0.18, 0.022),
                    capsule(0.0, 0.0, 0.0, -0.2, 0.022),
                    capsule(0.0, 0.0, 0.2, -0.18, 0.022),
                ]),
                part("brow-shell", .front, .accent, 90, 0.6, [
                    ellipse(-0.08, 0.02, 0.06, 0.075),
                    ellipse(0.08, 0.02, 0.06, 0.075),
                    ellipse(0.0, 0.08, 0.07, 0.08),
                ]),
                part("brow-gem", .front, .ink, 90, 0.6, [ellipse(0.0, 0.04, 0.035, 0.04)]),
                part("pearl-dots", .front, .ivory, 270, 0.55, [
                    ellipse(-0.36, 0.1, 0.04, 0.04),
                    ellipse(0.36, 0.1, 0.04, 0.04),
                    ellipse(0.0, 0.22, 0.03, 0.03),
                ]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.4),
                block(.idle, 1.6),
                block(.happy, 1.6),
            ],
            restingExpression: .happy,
            bobAmplitude: 0.042
        )
    }

    // MARK: - Hephaestus
    // Intent: Master of the Forge: blocky hex silhouette; forge-flame crown, anvil ink emblem on the chest, ember dots and rivets.
    // Motifs: forge-flames, anvil-motif, ember-dots, brow-flame, brow-ember, cheek-rivets.
    private static var hephaestus: FlatGreekSpec {
        makeSpec(
            god: .hephaestus,
            palette: palette(body: 0xA75D2B, accent: 0xF0B35A, ink: 0x3F1D0A),
            radius: 118,
            harmonics: [
                harmonic(6, 0.075, 0.0),
                harmonic(2, 0.035, 0.0),
            ],
            wobble: 0.8,
            parts: [
                part("forge-flames", .back, .accent, 90, 0.82, [
                    polygon(
                        (-0.11, -0.1), (0.11, -0.1), (0.13, 0.08), (0.05, 0.2), (0.1, 0.28), (0.0, 0.44),
                        (-0.06, 0.3), (-0.03, 0.18), (-0.13, 0.06),
                    ),
                    polygon((-0.34, -0.08), (-0.22, -0.08), (-0.2, 0.06), (-0.3, 0.2), (-0.4, 0.06)),
                    polygon((0.34, -0.08), (0.22, -0.08), (0.2, 0.06), (0.3, 0.2), (0.4, 0.06)),
                ]),
                part("anvil-motif", .body, .ink, 270, 0.4, [
                    polygon((-0.38, 0.12), (-0.16, 0.12), (-0.16, 0.03), (-0.28, -0.02), (-0.34, 0.03)),
                    polygon((-0.26, 0.12), (0.26, 0.12), (0.22, 0.03), (-0.22, 0.03)),
                    polygon((-0.1, 0.03), (0.1, 0.03), (0.08, -0.1), (-0.08, -0.1)),
                    polygon((-0.22, -0.1), (0.22, -0.1), (0.18, -0.22), (-0.18, -0.22)),
                ]),
                part("ember-dots", .body, .accent, 270, 0.55, [
                    ellipse(-0.32, 0.14, 0.045, 0.045),
                    ellipse(0.3, 0.16, 0.04, 0.04),
                    ellipse(0.24, -0.02, 0.03, 0.03),
                    ellipse(-0.28, -0.04, 0.03, 0.03),
                ]),
                part("brow-flame", .front, .accent, 90, 0.58, [
                    polygon((-0.07, -0.06), (0.07, -0.06), (0.09, 0.06), (0.0, 0.2), (-0.09, 0.06)),
                ]),
                part("brow-ember", .front, .ink, 90, 0.58, [ellipse(0.0, 0.04, 0.03, 0.045)]),
                part("cheek-rivets", .front, .ink, 270, 0.44, [
                    ellipse(-0.4, 0.04, 0.035, 0.035),
                    ellipse(0.4, 0.04, 0.035, 0.035),
                ]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.34),
                block(.idle, 1.8),
                block(.curious, 1.4),
                block(.idle, 1.6),
                block(.working, 1.8),
            ],
            restingExpression: .attentive,
            bobAmplitude: 0.032
        )
    }

    // MARK: - Hermes
    // Intent: Messenger of the Gods: wind-swept silhouette; winged circlet with ink wing tips and intertwined caduceus waves on the chest.
    // Motifs: winged-circlet, wing-tips, caduceus-waves, side-feathers, brow-gem, brow-gem-core, cheek-winds.
    private static var hermes: FlatGreekSpec {
        makeSpec(
            god: .hermes,
            palette: palette(body: 0x2F9E7C, accent: 0xF5D27A, ink: 0x0C4032),
            radius: 116,
            harmonics: [
                harmonic(3, 0.07, 0.9),
                harmonic(5, 0.04, 1.8),
                harmonic(2, 0.03, 2.2),
            ],
            wobble: 1.2,
            parts: [
                part("winged-circlet", .back, .accent, 90, 0.86, [
                    ellipse(0.0, -0.04, 0.34, 0.1),
                    capsule(-0.22, -0.02, -0.56, 0.06, 0.07),
                    capsule(-0.22, 0.02, -0.5, 0.22, 0.06),
                    capsule(-0.22, 0.06, -0.4, 0.34, 0.055),
                    capsule(0.22, -0.02, 0.56, 0.06, 0.07),
                    capsule(0.22, 0.02, 0.5, 0.22, 0.06),
                    capsule(0.22, 0.06, 0.4, 0.34, 0.055),
                ]),
                part("wing-tips", .back, .ink, 90, 0.86, [
                    ellipse(0.0, -0.04, 0.3, 0.075),
                    ellipse(-0.55, 0.07, 0.045, 0.038),
                    ellipse(0.55, 0.07, 0.045, 0.038),
                    ellipse(-0.39, 0.32, 0.04, 0.036),
                    ellipse(0.39, 0.32, 0.04, 0.036),
                    ellipse(-0.49, 0.21, 0.036, 0.032),
                    ellipse(0.49, 0.21, 0.036, 0.032),
                ]),
                part("caduceus-waves", .body, .ink, 270, 0.42, [
                    capsule(-0.16, 0.18, -0.04, 0.06, 0.04),
                    capsule(-0.04, 0.06, 0.12, -0.02, 0.04),
                    capsule(0.12, -0.02, 0.02, -0.14, 0.04),
                    capsule(0.16, 0.18, 0.04, 0.06, 0.04),
                    capsule(0.04, 0.06, -0.12, -0.02, 0.04),
                    capsule(-0.12, -0.02, -0.02, -0.14, 0.04),
                ]),
                part("side-feathers", .body, .accent, 270, 0.52, [
                    capsule(-0.4, 0.08, -0.26, 0.14, 0.035),
                    capsule(0.4, 0.08, 0.26, 0.14, 0.035),
                ]),
                part("brow-gem", .front, .ink, 90, 0.62, [
                    polygon((0.0, 0.09), (0.07, 0.0), (0.0, -0.09), (-0.07, 0.0)),
                ]),
                part("brow-gem-core", .front, .accent, 90, 0.62, [ellipse(0.0, 0.0, 0.035, 0.045)]),
                part("cheek-winds", .front, .accent, 270, 0.46, [
                    ellipse(-0.38, 0.08, 0.035, 0.035),
                    ellipse(0.38, 0.08, 0.035, 0.035),
                ]),
            ],
            cycle: [
                block(.idle, 2.8),
                block(.wink, 0.32),
                block(.idle, 1.8),
                block(.curious, 1.3),
                block(.idle, 1.4),
                block(.streaming, 1.8),
            ],
            restingExpression: .excited,
            bobAmplitude: 0.045
        )
    }

    // MARK: - Dionysus
    // Intent: God of the Vine: plump grape-cluster silhouette; ivy-leaf crown with ink berries, grape dots and a vine stem on the body.
    // Motifs: ivy-crown, ivy-berries, grape-dots, vine-stem, ivy-leaf-forehead, brow-gem.
    private static var dionysus: FlatGreekSpec {
        makeSpec(
            god: .dionysus,
            palette: palette(body: 0x7A4C9C, accent: 0x9BCB6B, ink: 0x2A173F),
            radius: 118,
            harmonics: [
                harmonic(2, 0.035, 0.0),
                harmonic(5, 0.04, 0.6),
                harmonic(7, 0.03, 0.3),
            ],
            wobble: 1.1,
            parts: [
                part("ivy-crown", .back, .accent, 90, 0.84, [
                    ellipse(0.0, -0.04, 0.26, 0.1),
                    capsule(0.0, 0.02, 0.0, 0.26, 0.07),
                    capsule(-0.16, 0.0, -0.28, 0.22, 0.065),
                    capsule(0.16, 0.0, 0.28, 0.22, 0.065),
                    capsule(-0.3, -0.02, -0.44, 0.12, 0.06),
                    capsule(0.3, -0.02, 0.44, 0.12, 0.06),
                ]),
                part("ivy-berries", .back, .ink, 90, 0.84, [
                    ellipse(0.0, -0.04, 0.24, 0.08),
                    ellipse(0.0, 0.27, 0.032, 0.032),
                    ellipse(-0.28, 0.22, 0.03, 0.03),
                    ellipse(0.28, 0.22, 0.03, 0.03),
                    ellipse(-0.44, 0.12, 0.028, 0.028),
                    ellipse(0.44, 0.12, 0.028, 0.028),
                ]),
                part("grape-dots", .body, .accent, 270, 0.42, [
                    ellipse(-0.36, 0.14, 0.05, 0.05),
                    ellipse(-0.3, 0.06, 0.055, 0.055),
                    ellipse(-0.42, 0.06, 0.045, 0.045),
                    ellipse(-0.36, -0.04, 0.05, 0.05),
                    ellipse(0.34, 0.14, 0.05, 0.05),
                    ellipse(0.28, 0.06, 0.05, 0.05),
                    ellipse(0.4, 0.06, 0.045, 0.045),
                    ellipse(0.34, -0.04, 0.05, 0.05),
                ]),
                part("vine-stem", .body, .ink, 270, 0.54, [
                    capsule(-0.32, 0.1, -0.14, 0.04, 0.035),
                    capsule(-0.14, 0.04, 0.04, 0.1, 0.035),
                    capsule(0.04, 0.1, 0.2, 0.02, 0.035),
                    capsule(0.2, 0.02, 0.1, -0.08, 0.03),
                    capsule(0.1, -0.08, -0.06, -0.04, 0.03),
                ]),
                part("ivy-leaf-forehead", .front, .accent, 90, 0.58, [
                    polygon((-0.1, 0.02), (-0.04, 0.1), (0.0, 0.16), (0.04, 0.1), (0.1, 0.02), (0.0, -0.04)),
                    capsule(0.0, -0.06, 0.0, 0.02, 0.025),
                ]),
                part("brow-gem", .front, .ink, 90, 0.58, [ellipse(0.0, 0.05, 0.03, 0.03)]),
            ],
            cycle: [
                block(.idle, 3.0),
                block(.wink, 0.36),
                block(.idle, 2.0),
                block(.curious, 1.5),
                block(.idle, 1.4),
                block(.celebrate, 1.8),
            ],
            restingExpression: .happy,
            bobAmplitude: 0.044
        )
    }

    // MARK: - Hades
    // Intent: Keeper of the Underworld: flame silhouette; accent flame crown with ink cores, pomegranate motif and seeds on the chest, brow gem.
    // Motifs: flame-crown, flame-cores, pomegranate-motif, pomegranate-seeds, brow-gem, brow-gem-core.
    private static var hades: FlatGreekSpec {
        makeSpec(
            god: .hades,
            palette: palette(body: 0x5648AC, accent: 0xA98BFF, ink: 0x1E1652, ivory: 0xF2EEFF),
            radius: 120,
            harmonics: [
                harmonic(3, 0.075, 0.9),
                harmonic(6, 0.04, 0.3),
                harmonic(2, 0.03, 0.0),
            ],
            wobble: 0.85,
            parts: [
                part("flame-crown", .back, .accent, 90, 0.84, [
                    polygon(
                        (-0.14, -0.1), (0.14, -0.1), (0.1, 0.08), (0.16, 0.16), (0.04, 0.3), (0.07, 0.46),
                        (-0.02, 0.36), (-0.07, 0.22), (-0.04, 0.12), (-0.16, 0.06),
                    ),
                    polygon(
                        (-0.42, -0.08), (-0.24, -0.08), (-0.2, 0.1), (-0.28, 0.22), (-0.3, 0.34), (-0.36, 0.18),
                        (-0.44, 0.08),
                    ),
                    polygon(
                        (0.42, -0.08), (0.24, -0.08), (0.2, 0.1), (0.28, 0.22), (0.3, 0.34), (0.36, 0.18),
                        (0.44, 0.08),
                    ),
                ]),
                part("flame-cores", .back, .ink, 90, 0.84, [
                    polygon((-0.06, -0.04), (0.06, -0.04), (0.03, 0.1), (0.02, 0.22), (-0.03, 0.12), (-0.06, 0.06)),
                    polygon(
                        (-0.32, -0.04), (-0.26, -0.04), (-0.27, 0.08), (-0.3, 0.18), (-0.33, 0.1),
                        (-0.35, 0.04),
                    ),
                    polygon((0.32, -0.04), (0.26, -0.04), (0.27, 0.08), (0.3, 0.18), (0.33, 0.1), (0.35, 0.04)),
                ]),
                part("pomegranate-motif", .body, .accent, 270, 0.44, [
                    ellipse(0.0, -0.02, 0.18, 0.18),
                    polygon(
                        (-0.07, 0.14), (-0.05, 0.24), (-0.015, 0.17), (0.0, 0.26), (0.015, 0.17), (0.05, 0.24),
                        (0.07, 0.14),
                    ),
                ]),
                part("pomegranate-seeds", .body, .ink, 270, 0.44, [
                    ellipse(-0.08, -0.04, 0.026, 0.03),
                    ellipse(0.08, -0.04, 0.026, 0.03),
                    ellipse(0.0, 0.04, 0.026, 0.03),
                    ellipse(-0.04, -0.1, 0.024, 0.028),
                    ellipse(0.04, -0.1, 0.024, 0.028),
                ]),
                part("brow-gem", .front, .accent, 90, 0.6, [
                    polygon((0.0, 0.1), (0.07, 0.0), (0.0, -0.1), (-0.07, 0.0)),
                ]),
                part("brow-gem-core", .front, .ink, 90, 0.6, [ellipse(0.0, 0.0, 0.03, 0.045)]),
            ],
            cycle: [
                block(.idle, 3.4),
                block(.wink, 0.34),
                block(.idle, 2.2),
                block(.curious, 1.4),
                block(.idle, 2.0),
                block(.sleeping, 1.8),
            ],
            restingExpression: .wary,
            bobAmplitude: 0.03
        )
    }

    // MARK: - Persephone
    // Intent: Queen of the Spring: soft blossom silhouette; blossom crown with ink centres, pomegranate-and-leaf chest motif and spring dots.
    // Motifs: blossom-crown, blossom-eyes, pomegranate, pomegranate-leaves, spring-dots, brow-blossom, brow-blossom-core.
    private static var persephone: FlatGreekSpec {
        makeSpec(
            god: .persephone,
            palette: palette(body: 0xB0639F, accent: 0x9CCB78, ink: 0x52224A),
            radius: 116,
            harmonics: [
                harmonic(2, 0.035, 0.0),
                harmonic(4, 0.05, 0.25),
                harmonic(7, 0.035, 0.6),
            ],
            wobble: 0.95,
            parts: [
                part("blossom-crown", .back, .accent, 90, 0.84, [
                    ellipse(0.0, -0.04, 0.26, 0.11),
                    capsule(0.0, 0.0, 0.0, 0.32, 0.085),
                    capsule(-0.1, -0.02, -0.26, 0.24, 0.08),
                    capsule(0.1, -0.02, 0.26, 0.24, 0.08),
                    capsule(-0.24, -0.06, -0.44, 0.06, 0.07),
                    capsule(0.24, -0.06, 0.44, 0.06, 0.07),
                ]),
                part("blossom-eyes", .back, .ink, 90, 0.84, [
                    ellipse(0.0, 0.3, 0.045, 0.045),
                    ellipse(-0.24, 0.2, 0.04, 0.04),
                    ellipse(0.24, 0.2, 0.04, 0.04),
                    ellipse(-0.4, 0.05, 0.035, 0.035),
                    ellipse(0.4, 0.05, 0.035, 0.035),
                ]),
                part("pomegranate", .body, .accent, 270, 0.42, [
                    ellipse(0.0, -0.02, 0.16, 0.17),
                    polygon((-0.06, 0.12), (-0.04, 0.21), (-0.01, 0.15), (0.01, 0.15), (0.04, 0.21), (0.06, 0.12)),
                ]),
                part("pomegranate-leaves", .body, .ink, 270, 0.42, [
                    capsule(-0.24, 0.02, -0.36, 0.12, 0.045),
                    capsule(0.24, 0.02, 0.36, 0.12, 0.045),
                    ellipse(-0.05, 0.03, 0.024, 0.028),
                    ellipse(0.05, -0.03, 0.024, 0.028),
                    ellipse(0.05, 0.06, 0.022, 0.026),
                    ellipse(-0.05, -0.06, 0.022, 0.026),
                ]),
                part("spring-dots", .body, .accent, 270, 0.55, [
                    ellipse(-0.3, 0.12, 0.04, 0.04),
                    ellipse(0.3, 0.1, 0.04, 0.04),
                    ellipse(0.24, -0.02, 0.03, 0.03),
                ]),
                part("brow-blossom", .front, .accent, 90, 0.58, [
                    ellipse(0.0, 0.09, 0.055, 0.06),
                    ellipse(0.0, -0.09, 0.055, 0.06),
                    ellipse(0.09, 0.0, 0.06, 0.055),
                    ellipse(-0.09, 0.0, 0.06, 0.055),
                ]),
                part("brow-blossom-core", .front, .ink, 90, 0.58, [ellipse(0.0, 0.0, 0.04, 0.04)]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.6),
                block(.idle, 1.6),
                block(.happy, 1.5),
            ],
            restingExpression: .curious,
            bobAmplitude: 0.038
        )
    }

    // MARK: - Hestia
    // Intent: Keeper of the Hearth: gentle rounded silhouette with rising hearth flames; ink inner embers, veil arc and ember dots.
    // Motifs: hearth-flames, inner-ember, veil-arc, ember-dots, brow-flame, brow-ember.
    private static var hestia: FlatGreekSpec {
        makeSpec(
            god: .hestia,
            palette: palette(body: 0xC96A3D, accent: 0xF6C56B, ink: 0x61250F),
            radius: 118,
            harmonics: [
                harmonic(3, 0.07, 0.6),
                harmonic(5, 0.035, 0.2),
                harmonic(2, 0.03, 0.0),
            ],
            wobble: 1.05,
            parts: [
                part("hearth-flames", .back, .accent, 90, 0.84, [
                    polygon(
                        (-0.15, -0.1), (0.15, -0.1), (0.11, 0.08), (0.16, 0.16), (0.04, 0.34), (0.06, 0.48),
                        (-0.03, 0.36), (-0.08, 0.2), (-0.05, 0.1), (-0.17, 0.04),
                    ),
                    polygon(
                        (-0.44, -0.06), (-0.24, -0.06), (-0.2, 0.12), (-0.28, 0.24), (-0.3, 0.36),
                        (-0.36, 0.18), (-0.44, 0.08),
                    ),
                    polygon(
                        (0.44, -0.06), (0.24, -0.06), (0.2, 0.12), (0.28, 0.24), (0.3, 0.36), (0.36, 0.18),
                        (0.44, 0.08),
                    ),
                ]),
                part("inner-ember", .back, .ink, 90, 0.84, [
                    polygon((-0.06, -0.04), (0.06, -0.04), (0.03, 0.1), (0.02, 0.24), (-0.04, 0.12), (-0.06, 0.06)),
                    polygon((-0.33, -0.02), (-0.27, -0.02), (-0.28, 0.1), (-0.3, 0.2), (-0.33, 0.12), (-0.36, 0.06)),
                    polygon((0.33, -0.02), (0.27, -0.02), (0.28, 0.1), (0.3, 0.2), (0.33, 0.12), (0.36, 0.06)),
                ]),
                part("veil-arc", .body, .ink, 270, 0.38, [
                    capsule(-0.34, 0.12, -0.18, 0.02, 0.035),
                    capsule(-0.18, 0.02, 0.0, -0.02, 0.035),
                    capsule(0.0, -0.02, 0.18, 0.02, 0.035),
                    capsule(0.18, 0.02, 0.34, 0.12, 0.035),
                ]),
                part("ember-dots", .body, .accent, 270, 0.55, [
                    ellipse(-0.34, 0.1, 0.045, 0.045),
                    ellipse(0.34, 0.08, 0.045, 0.045),
                    ellipse(0.26, -0.02, 0.03, 0.03),
                    ellipse(-0.26, -0.02, 0.03, 0.03),
                ]),
                part("brow-flame", .front, .accent, 90, 0.58, [
                    polygon((-0.07, -0.06), (0.07, -0.06), (0.08, 0.06), (0.0, 0.2), (-0.08, 0.06)),
                ]),
                part("brow-ember", .front, .ink, 90, 0.58, [ellipse(0.0, 0.05, 0.03, 0.05)]),
            ],
            cycle: [
                block(.idle, 3.2),
                block(.wink, 0.34),
                block(.idle, 2.0),
                block(.curious, 1.4),
                block(.idle, 1.8),
                block(.happy, 1.6),
            ],
            restingExpression: .happy,
            bobAmplitude: 0.036
        )
    }
}
