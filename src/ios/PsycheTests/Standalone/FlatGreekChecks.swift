import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Standalone contract checks for the Flat Greek v2 avatar catalog, face
/// presets and engine.
///
/// Compile together with FlatGreekModel.swift, FlatGreekGeometry.swift,
/// FlatGreekFace.swift, FlatGreekEngine.swift and FlatGreekCatalog.swift.
@main
enum FlatGreekChecks {
    private static let forbiddenNameFragments: [String] = [
        "hand", "weapon", "spear", "trident", "bow", "arrow",
        "hammer", "sword", "staff", "club", "shield"
    ]

    private struct Report {
        var total = 0
        var failures: [String] = []

        mutating func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
            total += 1
            if !condition {
                failures.append(message())
            }
        }
    }

    static func main() {
        var report = Report()

        print("Flat Greek v2 checks")
        print("")
        checkCatalog(&report)
        checkPalettes(&report)
        checkSpecs(&report)
        checkRestFramesAndReadability(&report)
        checkGazeFollow(&report)
        checkLightMotion(&report)
        checkExpressions(&report)
        checkStates(&report)
        checkIdleCycleAndBlink(&report)
        checkActivityMapping(&report)
        checkLerp(&report)

        print("")
        if report.failures.isEmpty {
            print("OK: \(report.total) checks passed")
        } else {
            print("FAILED: \(report.failures.count) of \(report.total) checks")
            for failure in report.failures {
                print("  - \(failure)")
            }
            exit(1)
        }
    }

    // MARK: - Catalog & tokens

    private static func checkCatalog(_ report: inout Report) {
        report.expect(FlatGreekGod.allCases.count == 15, "expected 15 gods, got \(FlatGreekGod.allCases.count)")
        report.expect(FlatGreekExpression.allCases.count == 16, "expected 16 expressions")
        report.expect(FlatGreekState.allCases.count == 13, "expected 13 states")

        var tokens = Set<String>()
        var names = Set<String>()
        for god in FlatGreekGod.allCases {
            report.expect(!god.displayName.isEmpty, "\(god.rawValue) displayName empty")
            report.expect(!god.title.isEmpty, "\(god.rawValue) title empty")
            report.expect(god.iconToken == "greek:\(god.rawValue)", "\(god.rawValue) iconToken mismatch")
            report.expect(tokens.insert(god.iconToken).inserted, "duplicate token \(god.iconToken)")
            report.expect(names.insert(god.displayName).inserted, "duplicate displayName \(god.displayName)")
            report.expect(FlatGreekGod.parse(icon: god.iconToken) == god, "parse roundtrip failed for \(god.iconToken)")
            report.expect(FlatGreekGod.parse(icon: "  Greek:\(god.rawValue.uppercased())  ") == god, "parse tolerant failed for \(god.iconToken)")
            let text = (god.rawValue + god.displayName + god.title).lowercased()
            for fragment in forbiddenNameFragments {
                report.expect(!text.contains(fragment), "\(god.rawValue) contains forbidden fragment \(fragment)")
            }
        }
        report.expect(FlatGreekGod.parse(icon: "greek:") == nil, "empty god should not parse")
        report.expect(FlatGreekGod.parse(icon: "greek:odin") == nil, "unknown god should not parse")
        report.expect(FlatGreekGod.parse(icon: "emoji:zeus") == nil, "wrong prefix should not parse")

        for state in FlatGreekState.allCases {
            report.expect(FlatGreekState.activity(state.rawValue) == state, "activity(\(state.rawValue)) != \(state)")
        }
    }

    // MARK: - Palettes

    private static func checkPalettes(_ report: inout Report) {
        var bodies: [(FlatGreekGod, FlatGreekRGB)] = []
        for god in FlatGreekGod.allCases {
            let colors = FlatGreekCatalog.colors(for: god)
            let all: [(String, FlatGreekRGB)] = [
                ("body", colors.body), ("shade", colors.shade), ("light", colors.light),
                ("bodyLight", colors.bodyLight), ("accent", colors.accent),
                ("accentShade", colors.accentShade), ("accentLight", colors.accentLight),
                ("ink", colors.ink), ("ivory", colors.ivory),
            ]
            for (name, c) in all {
                let valid = c.r.isFinite && c.g.isFinite && c.b.isFinite
                    && (0...1).contains(c.r) && (0...1).contains(c.g) && (0...1).contains(c.b)
                report.expect(valid, "\(god.rawValue).\(name) out of range")
            }
            report.expect(colors.ivory.luminance >= 0.85, "\(god.rawValue) ivory too dark")
            report.expect(contrast(colors.body, colors.ivory) >= 2.0, "\(god.rawValue) body/ivory contrast too low")
            report.expect(rgbDistance(colors.body, colors.ivory) >= 0.45, "\(god.rawValue) ivory too close to body")
            report.expect(colors.shade.luminance < colors.body.luminance * 0.85, "\(god.rawValue) shade not darker than body")
            report.expect(colors.light.luminance > colors.body.luminance, "\(god.rawValue) light not lighter than body")
            report.expect(colors.accentShade.luminance < colors.accent.luminance * 0.92, "\(god.rawValue) accentShade not darker than accent")
            report.expect(colors.accentLight.luminance > colors.accent.luminance, "\(god.rawValue) accentLight not lighter than accent")
            report.expect(rgbDistance(colors.body, colors.accent) >= 0.12, "\(god.rawValue) accent too close to body")
            bodies.append((god, colors.body))
        }
        for i in 0..<bodies.count {
            for j in (i + 1)..<bodies.count {
                let d = rgbDistance(bodies[i].1, bodies[j].1)
                report.expect(
                    d >= 0.10,
                    "\(bodies[i].0.rawValue) and \(bodies[j].0.rawValue) body colors too similar (\(fixed2(d)))"
                )
            }
        }
    }

    // MARK: - Spec geometry

    private static func checkSpecs(_ report: inout Report) {
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            report.expect(spec.god == god, "\(god.rawValue) spec god mismatch")
            report.expect(spec.lobes.count >= 4, "\(god.rawValue) needs at least 4 clay lobes")
            report.expect(spec.lobes.count <= 10, "\(god.rawValue) has too many clay lobes (\(spec.lobes.count))")
            report.expect(spec.parts.count >= 2, "\(god.rawValue) needs at least 2 accent parts")
            report.expect(spec.parts.count <= 26, "\(god.rawValue) has too many accent parts (\(spec.parts.count))")
            report.expect(spec.cycle.count >= 3, "\(god.rawValue) idle cycle too short")
            let cycleTotal = spec.cycle.reduce(0) { $0 + $1.duration }
            report.expect(cycleTotal >= 8, "\(god.rawValue) idle cycle shorter than 8s")

            for (i, lobe) in spec.lobes.enumerated() {
                let finite = lobe.x.isFinite && lobe.y.isFinite && lobe.rx.isFinite && lobe.ry.isFinite
                report.expect(finite, "\(god.rawValue) lobe \(i) not finite")
                report.expect(lobe.rx > 0.1 && lobe.rx < 1.4, "\(god.rawValue) lobe \(i) rx out of range")
                report.expect(lobe.ry > 0.1 && lobe.ry < 1.4, "\(god.rawValue) lobe \(i) ry out of range")
                report.expect(lobe.shade >= 0.2 && lobe.shade <= 0.42, "\(god.rawValue) lobe \(i) shade out of range")
                let base = FlatGreekRig.ellipse(cx: lobe.x, cy: lobe.y, rx: lobe.rx, ry: lobe.ry, rotationDegrees: lobe.rotationDegrees)
                let shadow = FlatGreekRig.shadePolygon(for: lobe)
                report.expect(allFinite(shadow), "\(god.rawValue) lobe \(i) shadow not finite")
                let baseArea = polygonArea(base)
                let shadowArea = polygonArea(shadow)
                report.expect(shadowArea > 0.05 * baseArea, "\(god.rawValue) lobe \(i) shadow degenerate")
                report.expect(shadowArea < 0.62 * baseArea, "\(god.rawValue) lobe \(i) shadow covers too much")
            }

            var names = Set<String>()
            for (i, part) in spec.parts.enumerated() {
                report.expect(!part.name.isEmpty, "\(god.rawValue) part \(i) has empty name")
                report.expect(names.insert(part.name).inserted, "\(god.rawValue) duplicate part name \(part.name)")
                report.expect(!part.polygons.isEmpty, "\(god.rawValue).\(part.name) has no polygons")
                report.expect(part.swing.isFinite, "\(god.rawValue).\(part.name) swing not finite")
                for poly in part.polygons {
                    report.expect(poly.count >= 3, "\(god.rawValue).\(part.name) polygon too small")
                    report.expect(allFinite(poly), "\(god.rawValue).\(part.name) polygon not finite")
                }
                for fragment in forbiddenNameFragments {
                    report.expect(!part.name.lowercased().contains(fragment), "\(god.rawValue).\(part.name) forbidden fragment \(fragment)")
                }
            }
            report.expect(spec.face.x.isFinite && spec.face.y.isFinite, "\(god.rawValue) face anchor not finite")
            report.expect(abs(spec.face.x) <= 0.03, "\(god.rawValue) face anchor x should be centred (\(fixed2(spec.face.x)))")
            report.expect(spec.face.y >= 0.10 && spec.face.y <= 0.18, "\(god.rawValue) face anchor y out of range (\(fixed2(spec.face.y)))")
            if let main = spec.lobes.max(by: { $0.rx * $0.ry < $1.rx * $1.ry }) {
                let nx = (spec.face.x - main.x) / main.rx
                let ny = (spec.face.y - main.y) / main.ry
                report.expect(nx * nx + ny * ny <= 0.35, "\(god.rawValue) face anchor outside main lobe")
            }
            report.expect(spec.leanDegrees <= 0 && spec.leanDegrees >= -8, "\(god.rawValue) lean should be a gentle rightward lean")
        }
    }

    // MARK: - Rest frames, eyes, readability, uniqueness

    private static func checkRestFramesAndReadability(_ report: inout Report) {
        var masks: [(FlatGreekGod, [Bool])] = []
        var maxAccentFailure = 0.0
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let colors = FlatGreekCatalog.colors(for: god)
            // Clean rest still: resting expression, no blink or idle-cycle
            // phase, so eye geometry and the auto-fit box can be measured
            // exactly. Animated idle output is checked separately below.
            let restPose = FlatGreekPose(state: .idle, expression: spec.restingExpression)
            let frame = FlatGreekEngine.render(spec: spec, pose: restPose, time: 0)
            report.expect(!frame.fills.isEmpty, "\(god.rawValue) rest frame has no fills")
            report.expect(frame.expression == spec.restingExpression, "\(god.rawValue) rest expression mismatch")
            report.expect(frame.state == .idle, "\(god.rawValue) rest state mismatch")
            report.expect(frame.fills.allSatisfy { !$0.evenOdd }, "\(god.rawValue) uses even-odd fills")
            report.expect(allFillsFinite(frame), "\(god.rawValue) rest frame has non-finite points")

            // Eyes: always two solid ivory fills, drawn last, never overdrawn.
            report.expect(frame.eyes.count == 2, "\(god.rawValue) should have exactly 2 eyes")
            report.expect(frame.fills.count >= 2, "\(god.rawValue) too few fills")
            if frame.fills.count >= 2 && frame.eyes.count == 2 {
                let n = frame.fills.count
                report.expect(frame.fills[n - 1].color == colors.ivory, "\(god.rawValue) last fill is not ivory eye")
                report.expect(frame.fills[n - 2].color == colors.ivory, "\(god.rawValue) second-last fill is not ivory eye")
                report.expect(frame.fills[n - 1].polygons == [frame.eyes[1]], "\(god.rawValue) right eye fill mismatch")
                report.expect(frame.fills[n - 2].polygons == [frame.eyes[0]], "\(god.rawValue) left eye fill mismatch")
                for fill in frame.fills.dropLast(2) {
                    report.expect(fill.color != colors.ivory, "\(god.rawValue) non-eye fill uses ivory (eyes must not be holes)")
                }
            }
            // Every shaded lobe emits a lit-side rim highlight in the light tone.
            let shadedLobeCount = spec.lobes.filter { $0.shade > 0 }.count
            let lightFillCount = frame.fills.filter { $0.color == colors.light }.count
            report.expect(
                lightFillCount >= shadedLobeCount,
                "\(god.rawValue) should paint a rim highlight on every shaded lobe (\(lightFillCount)/\(shadedLobeCount))"
            )
            for (i, eye) in frame.eyes.enumerated() {
                report.expect(eye.count >= 16, "\(god.rawValue) eye \(i) too coarse")
                report.expect(allFinite(eye), "\(god.rawValue) eye \(i) not finite")
                if let box = FlatGreekRect(points: eye) {
                    report.expect(box.width >= 28, "\(god.rawValue) eye \(i) too narrow (\(fixed1(box.width))px)")
                    report.expect(box.height >= 36, "\(god.rawValue) eye \(i) too short (\(fixed1(box.height))px)")
                    report.expect(box.width <= 110 && box.height <= 130, "\(god.rawValue) eye \(i) oversized")
                } else {
                    report.expect(false, "\(god.rawValue) eye \(i) has no bbox")
                }
            }

            // Rest gaze: the eye pair is side by side and level on screen.
            // The engine cancels the god's lean in the pair tilt, so the
            // resting eyes are never permanently staggered one high one low.
            if frame.eyes.count == 2 {
                let left = centroid(frame.eyes[0])
                let right = centroid(frame.eyes[1])
                report.expect(right.x > left.x + 10, "\(god.rawValue) eyes not side by side")
                report.expect(abs(right.y - left.y) <= 0.8, "\(god.rawValue) resting eyes should sit level (\(fixed1(right.y - left.y))px off)")
            }

            // Fit box: rest silhouette fills the 448pt square, centered with margin.
            let b = frame.bounds
            report.expect(b.isFinite, "\(god.rawValue) bounds not finite")
            let maxSide = max(b.width, b.height)
            let minSide = min(b.width, b.height)
            report.expect(abs(maxSide - FlatGreekEngine.fitSize) <= 1.0, "\(god.rawValue) rest silhouette does not fit the 448pt box (\(fixed1(maxSide)))")
            report.expect(minSide >= 130, "\(god.rawValue) rest silhouette too thin (\(fixed1(minSide)))")
            report.expect(abs(b.center.x - FlatGreekEngine.fitCenterX) <= 1.0 && abs(b.center.y - FlatGreekEngine.fitCenterY) <= 1.0, "\(god.rawValue) rest silhouette not centered")
            report.expect(b.minX >= 16 && b.minY >= 16 && b.maxX <= 496 && b.maxY <= 496, "\(god.rawValue) rest silhouette too close to canvas edge")

            // Determinism + animated idle sanity (breathing/sway stays on canvas).
            let again = FlatGreekEngine.render(spec: spec, pose: restPose, time: 0)
            report.expect(frame == again, "\(god.rawValue) rest frame not deterministic")
            let livePose = FlatGreekEngine.pose(spec: spec, state: .idle, time: 0.6)
            let live = FlatGreekEngine.render(spec: spec, pose: livePose, time: 0.6)
            let preview = FlatGreekEngine.previewFrame(god: god, state: .idle, time: 0.6)
            report.expect(live == preview, "\(god.rawValue) previewFrame mismatch")
            report.expect(preview.state == .idle, "\(god.rawValue) animated idle state mismatch")
            report.expect(preview.eyes.count == 2, "\(god.rawValue) animated idle lost an eye")
            report.expect(allFillsFinite(preview), "\(god.rawValue) animated idle non-finite points")
            let lb = preview.bounds
            report.expect(lb.minX >= 8 && lb.minY >= 8 && lb.maxX <= 504 && lb.maxY <= 504, "\(god.rawValue) animated idle leaves the canvas")

            // Visible-pixel proxy grid: eyes + accent must read at small sizes.
            let grid = classifyGrid(frame: frame, colors: colors, n: 40)
            masks.append((god, grid.filled))
            let filledCount = grid.filled.filter { $0 }.count
            report.expect(filledCount > 250, "\(god.rawValue) silhouette too small in grid (\(filledCount) cells)")
            let ivoryRatio = Double(grid.ivoryCount) / Double(max(1, filledCount))
            let accentRatio = Double(grid.accentCount) / Double(max(1, filledCount))
            let bodyRatio = Double(grid.bodyCount) / Double(max(1, filledCount))
            report.expect(ivoryRatio >= 0.025, "\(god.rawValue) visible ivory eyes too small (\(fixed3(ivoryRatio)))")
            report.expect(accentRatio >= 0.03, "\(god.rawValue) visible accent crown too small (\(fixed3(accentRatio)))")
            report.expect(bodyRatio >= 0.45, "\(god.rawValue) body should dominate the silhouette (\(fixed2(bodyRatio)))")
            maxAccentFailure = max(maxAccentFailure, 0.03 - accentRatio)

            print("  \(pad(god.rawValue, 11)) lobes=\(String(format: "%2d", spec.lobes.count)) parts=\(String(format: "%2d", spec.parts.count)) bounds=\(Int(b.width.rounded()))x\(Int(b.height.rounded())) eyes=\(fixed2(ivoryRatio)) accent=\(fixed2(accentRatio))")
        }
        report.expect(maxAccentFailure <= 0, "an accent crown is too small to read")

        // Silhouette uniqueness across all 15 gods.
        var maxIoU = 0.0
        var maxPair = ""
        for i in 0..<masks.count {
            for j in (i + 1)..<masks.count {
                let iou = intersectionOverUnion(masks[i].1, masks[j].1)
                if iou > maxIoU {
                    maxIoU = iou
                    maxPair = "\(masks[i].0.rawValue)/\(masks[j].0.rawValue)"
                }
            }
        }
        print("  max silhouette IoU: \(fixed3(maxIoU)) (\(maxPair))")
        report.expect(maxIoU <= 0.88, "silhouettes too similar: \(maxPair) IoU \(fixed3(maxIoU))")
    }

    // MARK: - Eye placement, gaze travel & gaze-following body/light

    private static func eyePairMid(_ frame: FlatGreekFrame) -> FlatGreekPoint {
        guard frame.eyes.count == 2 else { return .zero }
        let a = centroid(frame.eyes[0])
        let b = centroid(frame.eyes[1])
        return FlatGreekPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
    }

    private static func nonEyeBounds(_ frame: FlatGreekFrame) -> FlatGreekRect? {
        let drop = min(2, frame.fills.count)
        let polys = frame.fills.dropLast(drop).flatMap { $0.polygons }
        return FlatGreekRect(polygons: polys)
    }

    /// Signed angular difference in degrees, wrapped to (-180, 180].
    private static func angleDeltaDegrees(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    private static func checkGazeFollow(_ report: inout Report) {
        // 1. Synthetic single-lobe rig: exact numbers for gaze travel, partial
        // body follow and the swinging key light.
        let unit = FlatGreekSpec(
            god: .zeus,
            palette: FlatGreekPalette(
                body: 0x4B5BEF, accent: 0xF5B93B, ink: 0x1E1B4B, ivory: 0xFFF7E8,
                accentShade: 0xD98F22, accentLight: 0xF7DF9E
            ),
            lobes: [FlatGreekLobe(x: 0, y: 0, rx: 1, ry: 1, rotationDegrees: 0, shade: 0.30)],
            parts: [],
            face: FlatGreekPoint(x: 0, y: 0),
            leanDegrees: 0
        )
        let unitScale = FlatGreekEngine.fitSize / 2 // circle of radius 1 in the 448 box
        let poseLeft = FlatGreekPose(state: .idle, expression: .neutral, gaze: FlatGreekPoint(x: -0.6, y: 0))
        let poseRight = FlatGreekPose(state: .idle, expression: .neutral, gaze: FlatGreekPoint(x: 0.6, y: 0))
        let unitLeft = FlatGreekEngine.render(spec: unit, pose: poseLeft, time: 0)
        let unitRight = FlatGreekEngine.render(spec: unit, pose: poseRight, time: 0)
        report.expect(unitLeft.fills.count == 5, "synthetic rig should have base, highlight, shadow and two eyes")

        let unitEyeShift = eyePairMid(unitRight).x - eyePairMid(unitLeft).x
        let expectedEyeShift = 1.2 * FlatGreekFace.gazeTravel.x * unitScale
        report.expect(
            abs(unitEyeShift - expectedEyeShift) <= 1.5,
            "gaze should translate the eye pair by gazeTravel (\(fixed1(unitEyeShift))px vs \(fixed1(expectedEyeShift))px)"
        )

        if unitLeft.fills.count == 5 && unitRight.fills.count == 5 {
            let bodyL = centroid(unitLeft.fills[0].polygons[0])
            let bodyR = centroid(unitRight.fills[0].polygons[0])
            let shadowL = centroid(unitLeft.fills[2].polygons[0])
            let shadowR = centroid(unitRight.fills[2].polygons[0])
            let bodyShift = bodyR.x - bodyL.x
            report.expect(bodyShift > 0, "body should lean after the gaze")
            let ratio = bodyShift / max(1e-6, unitEyeShift)
            report.expect(ratio >= 0.18 && ratio <= 0.40, "body should follow the gaze partially (ratio \(fixed3(ratio)))")

            // Crescent shadows re-aim with the light when the eyes slide.
            let angleL = atan2(shadowL.y - bodyL.y, shadowL.x - bodyL.x) * 180 / Double.pi
            let angleR = atan2(shadowR.y - bodyR.y, shadowR.x - bodyR.x) * 180 / Double.pi
            let lightDelta = angleDeltaDegrees(angleR, angleL)
            report.expect(abs(lightDelta) >= 8, "crescent shadow should swing with the gaze (\(fixed1(lightDelta))°)")
            // Rest shadow sits lower-right of the lit form (canvas +y is down).
            let restAngle = atan2(shadowR.y - bodyR.y, shadowR.x - bodyR.x) * 180 / Double.pi
            report.expect(restAngle > 20 && restAngle < 85, "rest shadow should sit on the lower-right side (\(fixed1(restAngle))°)")

            // Key light counter-rotates pose tilt, so a tilted pale rig keeps
            // its shadow in the same screen direction.
            let tilted = FlatGreekEngine.render(
                spec: unit,
                pose: FlatGreekPose(state: .idle, expression: .neutral, rotationDegrees: 8),
                time: 0
            )
            let flat = FlatGreekEngine.render(
                spec: unit,
                pose: FlatGreekPose(state: .idle, expression: .neutral),
                time: 0
            )
            if tilted.fills.count == 5 && flat.fills.count == 5 {
                let bT = centroid(tilted.fills[0].polygons[0])
                let sT = centroid(tilted.fills[2].polygons[0])
                let bF = centroid(flat.fills[0].polygons[0])
                let sF = centroid(flat.fills[2].polygons[0])
                let aT = atan2(sT.y - bT.y, sT.x - bT.x) * 180 / Double.pi
                let aF = atan2(sF.y - bF.y, sF.x - bF.x) * 180 / Double.pi
                report.expect(abs(angleDeltaDegrees(aT, aF)) <= 2.0, "key light should stay screen-fixed under pose tilt (\(fixed1(angleDeltaDegrees(aT, aF)))°)")
            }
        }

        // 2. Every god: eyes centred on the main lobe and sliding with gaze,
        // body leaning after them, crescents changing, and lively idle eyes.
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let colors = FlatGreekCatalog.colors(for: god)
            let expr = spec.restingExpression
            if let main = spec.lobes.max(by: { $0.rx * $0.ry < $1.rx * $1.ry }) {
                // Rest eye-pair midpoint in rig space should sit over the
                // centre of the main head lobe, not drift to its upper-right.
                let rigEyes = FlatGreekFace.eyePolygons(face: spec.face, expression: expr)
                let mid = FlatGreekPoint(
                    x: (centroid(rigEyes[0]).x + centroid(rigEyes[1]).x) * 0.5,
                    y: (centroid(rigEyes[0]).y + centroid(rigEyes[1]).y) * 0.5
                )
                let nx = (mid.x - main.x) / main.rx
                let ny = (mid.y - main.y) / main.ry
                report.expect(abs(nx) <= 0.12, "\(god.rawValue) eyes should sit centred on the main lobe (nx \(fixed2(nx)))")
                report.expect(ny >= 0.10 && ny <= 0.42, "\(god.rawValue) eyes should sit in the upper face of the main lobe (ny \(fixed2(ny)))")
            }

            let left = FlatGreekEngine.render(
                spec: spec,
                pose: FlatGreekPose(state: .idle, expression: expr, gaze: FlatGreekPoint(x: -0.6, y: 0)),
                time: 3.3
            )
            let right = FlatGreekEngine.render(
                spec: spec,
                pose: FlatGreekPose(state: .idle, expression: expr, gaze: FlatGreekPoint(x: 0.6, y: 0)),
                time: 3.3
            )
            let eyeShift = eyePairMid(right).x - eyePairMid(left).x
            report.expect(eyeShift >= 18, "\(god.rawValue) gaze should slide eyes across the face (\(fixed1(eyeShift))px)")
            if let lb = nonEyeBounds(left), let rb = nonEyeBounds(right) {
                let bodyShift = rb.center.x - lb.center.x
                report.expect(bodyShift >= 2.0, "\(god.rawValue) body should lean after the gaze (\(fixed1(bodyShift))px)")
                report.expect(bodyShift < eyeShift * 0.7, "\(god.rawValue) body should follow eyes partially, not fully")
            } else {
                report.expect(false, "\(god.rawValue) missing non-eye bounds")
            }
            let shadeL = left.fills.filter { $0.color == colors.shade }
            let shadeR = right.fills.filter { $0.color == colors.shade }
            report.expect(!shadeL.isEmpty && shadeL != shadeR, "\(god.rawValue) crescent shadows should re-aim with the gaze")
            report.expect(left != right, "\(god.rawValue) gaze frames should differ")

            // Idle animation: eyes keep travelling across the face and stay
            // inside the body silhouette for the whole cycle.
            let total = spec.cycle.reduce(0) { $0 + max(0.05, $1.duration) }
            var minMidX = Double.infinity
            var maxMidX = -Double.infinity
            var minMidY = Double.infinity
            var maxMidY = -Double.infinity
            let steps = 24
            for i in 0..<steps {
                let t = total * Double(i) / Double(steps) + 0.03
                let pose = FlatGreekEngine.pose(spec: spec, state: .idle, time: t)
                let frame = FlatGreekEngine.render(spec: spec, pose: pose, time: t)
                guard frame.eyes.count == 2, let bounds = nonEyeBounds(frame) else {
                    report.expect(false, "\(god.rawValue) idle gaze frame malformed at t=\(fixed1(t))")
                    continue
                }
                let mid = eyePairMid(frame)
                minMidX = min(minMidX, mid.x)
                maxMidX = max(maxMidX, mid.x)
                minMidY = min(minMidY, mid.y)
                maxMidY = max(maxMidY, mid.y)
                let insetX = bounds.width * 0.10
                let insetY = bounds.height * 0.10
                for eye in frame.eyes {
                    guard let eb = FlatGreekRect(points: eye) else {
                        report.expect(false, "\(god.rawValue) idle eye has no bbox")
                        continue
                    }
                    let inside = eb.minX >= bounds.minX + insetX && eb.maxX <= bounds.maxX - insetX
                        && eb.minY >= bounds.minY + insetY && eb.maxY <= bounds.maxY - insetY
                    report.expect(inside, "\(god.rawValue) idle eye leaves the body at t=\(fixed1(t))")
                }
            }
            report.expect(maxMidX - minMidX >= 12.0, "\(god.rawValue) idle eyes should travel horizontally (\(fixed1(maxMidX - minMidX))px)")
            report.expect(maxMidY - minMidY >= 3.0, "\(god.rawValue) idle eyes should drift vertically (\(fixed1(maxMidY - minMidY))px)")
        }
    }

    // MARK: - Moving key light

    private static func checkLightMotion(_ report: inout Report) {
        // Synthetic one-lobe rig plus a square extruded accent: every path of
        // the moving key light (orbit, gain, rim highlight, bevel) produces an
        // exact, verifiable change.
        let unit = FlatGreekSpec(
            god: .zeus,
            palette: FlatGreekPalette(
                body: 0x4B5BEF, accent: 0xF5B93B, ink: 0x1E1B4B, ivory: 0xFFF7E8,
                accentShade: 0xD98F22, accentLight: 0xF7DF9E
            ),
            lobes: [FlatGreekLobe(x: 0, y: 0, rx: 1, ry: 1, rotationDegrees: 0, shade: 0.30)],
            parts: [
                FlatGreekRigPart(
                    name: "block",
                    layer: .front,
                    ink: .accent,
                    polygon: [
                        FlatGreekPoint(x: 0.42, y: 0.58), FlatGreekPoint(x: 0.78, y: 0.58),
                        FlatGreekPoint(x: 0.78, y: 0.94), FlatGreekPoint(x: 0.42, y: 0.94),
                    ],
                    extrude: true,
                    swing: 0
                )
            ],
            face: FlatGreekPoint(x: 0, y: 0),
            leanDegrees: 0
        )
        let cols = FlatGreekRig.deriveColors(unit.palette)
        func render(swing: Double = 0, gain: Double = 1) -> FlatGreekFrame {
            FlatGreekEngine.render(
                spec: unit,
                pose: FlatGreekPose(
                    state: .idle, expression: .neutral,
                    lightSwing: swing, lightGain: gain
                ),
                time: 0
            )
        }
        func canvasAngle(_ p: FlatGreekPoint, _ origin: FlatGreekPoint) -> Double {
            atan2(p.y - origin.y, p.x - origin.x) * 180 / Double.pi
        }
        func bevelVector(_ frame: FlatGreekFrame) -> FlatGreekPoint {
            let beveled = centroid(frame.fills[3].polygons[0])
            let base = centroid(frame.fills[4].polygons[0])
            return FlatGreekPoint(x: beveled.x - base.x, y: beveled.y - base.y)
        }

        // Fill order with one lobe + one extruded part: body, highlight,
        // shadow, part bevel, part base, left eye, right eye.
        let rest = render()
        report.expect(rest.fills.count == 7, "light rig should have base/highlight/shadow + bevel/base + two eyes")
        guard rest.fills.count == 7 else { return }
        report.expect(rest.fills[0].color == cols.body, "light rig base fill should be body tone")
        report.expect(rest.fills[1].color == cols.light, "rim highlight should use the light tone")
        report.expect(rest.fills[2].color == cols.shade, "crescent shadow should use the shade tone")
        report.expect(rest.fills[3].color == cols.accentShade, "part bevel should use accentShade")
        report.expect(rest.fills[4].color == cols.accent, "part base should use accent")

        let body0 = centroid(rest.fills[0].polygons[0])
        let hi0 = centroid(rest.fills[1].polygons[0])
        let sh0 = centroid(rest.fills[2].polygons[0])
        let hiArea0 = polygonArea(rest.fills[1].polygons[0])
        let shArea0 = polygonArea(rest.fills[2].polygons[0])
        report.expect(hiArea0 > 0 && shArea0 > 0, "highlight and shadow should have area")
        report.expect(hiArea0 < shArea0, "rim highlight should be slimmer than the shadow crescent")
        let restShadowAngle = canvasAngle(sh0, body0)
        report.expect(restShadowAngle > 20 && restShadowAngle < 85, "rest shadow should sit lower-right of the form (\(fixed1(restShadowAngle))°)")
        let dShX = (sh0.x - body0.x) / max(1e-9, ((sh0.x - body0.x) * (sh0.x - body0.x) + (sh0.y - body0.y) * (sh0.y - body0.y)).squareRoot())
        let dShY = (sh0.y - body0.y) / max(1e-9, ((sh0.x - body0.x) * (sh0.x - body0.x) + (sh0.y - body0.y) * (sh0.y - body0.y)).squareRoot())
        let dHiX = (hi0.x - body0.x) / max(1e-9, ((hi0.x - body0.x) * (hi0.x - body0.x) + (hi0.y - body0.y) * (hi0.y - body0.y)).squareRoot())
        let dHiY = (hi0.y - body0.y) / max(1e-9, ((hi0.x - body0.x) * (hi0.x - body0.x) + (hi0.y - body0.y) * (hi0.y - body0.y)).squareRoot())
        let opposing = dShX * dHiX + dShY * dHiY
        report.expect(opposing <= -0.85, "lit highlight should sit opposite the shadow (cos \(fixed2(opposing)))")

        // Orbit: the shadow and the highlight both sweep around the form, and
        // the accent bevel rotates with them.
        let swingL = render(swing: -30)
        let swingR = render(swing: 30)
        let shLAngle = canvasAngle(centroid(swingL.fills[2].polygons[0]), centroid(swingL.fills[0].polygons[0]))
        let shRAngle = canvasAngle(centroid(swingR.fills[2].polygons[0]), centroid(swingR.fills[0].polygons[0]))
        let shadowSwing = abs(angleDeltaDegrees(shRAngle, shLAngle))
        report.expect(shadowSwing >= 45, "shadow should swing with the key light (\(fixed1(shadowSwing))°)")
        let hiLAngle = canvasAngle(centroid(swingL.fills[1].polygons[0]), centroid(swingL.fills[0].polygons[0]))
        let hiRAngle = canvasAngle(centroid(swingR.fills[1].polygons[0]), centroid(swingR.fills[0].polygons[0]))
        let highlightSwing = abs(angleDeltaDegrees(hiRAngle, hiLAngle))
        report.expect(highlightSwing >= 45, "rim highlight should travel with the key light (\(fixed1(highlightSwing))°)")
        let bvL = bevelVector(swingL)
        let bvR = bevelVector(swingR)
        let bevelSwing = abs(angleDeltaDegrees(
            atan2(bvR.y, bvR.x) * 180 / Double.pi,
            atan2(bvL.y, bvL.x) * 180 / Double.pi
        ))
        report.expect(bevelSwing >= 45, "accent bevel should rotate with the key light (\(fixed1(bevelSwing))°)")

        // Gain: stronger light grows the shadow, thins the highlight and
        // lengthens the bevel.
        let soft = render(gain: 0.72)
        let hard = render(gain: 1.32)
        let softSh = polygonArea(soft.fills[2].polygons[0])
        let hardSh = polygonArea(hard.fills[2].polygons[0])
        report.expect(hardSh >= softSh * 1.2, "stronger light should thicken the shadow crescent (\(fixed2(hardSh / max(1e-9, softSh)))×)")
        let softHi = polygonArea(soft.fills[1].polygons[0])
        let hardHi = polygonArea(hard.fills[1].polygons[0])
        report.expect(softHi >= hardHi * 1.05, "stronger light should thin the rim highlight (\(fixed2(softHi / max(1e-9, hardHi)))×)")
        let bvSoft = bevelVector(soft)
        let bvHard = bevelVector(hard)
        let lenSoft = (bvSoft.x * bvSoft.x + bvSoft.y * bvSoft.y).squareRoot()
        let lenHard = (bvHard.x * bvHard.x + bvHard.y * bvHard.y).squareRoot()
        report.expect(lenHard >= lenSoft * 1.5, "accent bevel should lengthen with light gain (\(fixed2(lenHard / max(1e-9, lenSoft)))×)")

        // Clamps keep wild inputs deterministic and bounded.
        report.expect(render(swing: 200) == render(swing: 48), "lightSwing should clamp to ±48°")
        report.expect(render(swing: -200) == render(swing: -48), "lightSwing should clamp at -48°")
        report.expect(render(gain: 3.0) == render(gain: 1.35), "lightGain should clamp at 1.35")
        report.expect(render(gain: 0.1) == render(gain: 0.70), "lightGain should clamp at 0.70")
    }

    // MARK: - Expressions

    private static func checkExpressions(_ report: inout Report) {
        for god in [FlatGreekGod.zeus, .athena, .hades] {
            let spec = FlatGreekCatalog.spec(for: god)
            let colors = FlatGreekCatalog.colors(for: god)
            var signatures = Set<String>()
            for expression in FlatGreekExpression.allCases {
                let pose = FlatGreekPose(state: .idle, expression: expression)
                let frame = FlatGreekEngine.render(spec: spec, pose: pose, time: 0)
                report.expect(frame.expression == expression, "\(god.rawValue) \(expression.rawValue) expression not applied")
                report.expect(frame.eyes.count == 2, "\(god.rawValue) \(expression.rawValue) lost an eye")
                var areaTotal = 0.0
                var sig = expression.rawValue + ":"
                for eye in frame.eyes {
                    let area = polygonArea(eye)
                    areaTotal += area
                    let c = centroid(eye)
                    let box = FlatGreekRect(points: eye) ?? .zero
                    sig += "\(Int((c.x * 10).rounded())),\(Int((c.y * 10).rounded())),\(Int((area / 50).rounded())),\(Int((box.width).rounded()))x\(Int((box.height).rounded()));"
                }
                report.expect(areaTotal >= 350, "\(god.rawValue) \(expression.rawValue) eyes too small (area \(Int(areaTotal)))")
                report.expect(allFinite(frame.eyes.flatMap { $0 }), "\(god.rawValue) \(expression.rawValue) eye points not finite")
                // The two eyes must never merge: measured shortest boundary
                // distance between the rendered left and right polygons.
                if frame.eyes.count == 2 {
                    let gap = polygonGap(frame.eyes[0], frame.eyes[1])
                    report.expect(gap >= 4.0, "\(god.rawValue) \(expression.rawValue) eyes overlap or touch (gap \(fixed1(gap))px)")
                    if expression == .neutral || expression == .happy || expression == .laughing {
                        let lc = centroid(frame.eyes[0]).y
                        let rc = centroid(frame.eyes[1]).y
                        report.expect(abs(rc - lc) <= 1.0, "\(god.rawValue) \(expression.rawValue) eyes should sit level (\(fixed1(rc - lc))px off)")
                    }
                }
                if frame.fills.count >= 2 {
                    report.expect(frame.fills[frame.fills.count - 1].color == colors.ivory, "\(god.rawValue) \(expression.rawValue) eye not solid ivory")
                }
                signatures.insert(sig)
                if expression == .happy || expression == .laughing {
                    if let box = FlatGreekRect(polygons: frame.eyes) {
                        report.expect(box.width > box.height * 1.15, "\(god.rawValue) \(expression.rawValue) should be wide ∩ arches")
                    }
                }
                if expression == .neutral, let box = FlatGreekRect(points: frame.eyes[0]) {
                    report.expect(box.height > box.width * 1.5, "\(god.rawValue) neutral eyes should be tall pills")
                }
                if expression == .unimpressed, let box = FlatGreekRect(polygons: frame.eyes) {
                    report.expect(box.width > box.height * 1.6, "\(god.rawValue) unimpressed eyes should be flat dashes")
                }
            }
            report.expect(signatures.count == FlatGreekExpression.allCases.count, "\(god.rawValue) expression presets should all render differently (\(signatures.count) unique)")
        }
    }

    // MARK: - States

    private static func checkStates(_ report: inout Report) {
        let sampleTimes: [Double] = [0.0, 0.3, 26.135, 69.62, 115.3, 119.9, 224.4]
        for god in [FlatGreekGod.zeus, .hades] {
            let spec = FlatGreekCatalog.spec(for: god)
            var signatures = Set<String>()
            for state in FlatGreekState.allCases {
                // Every state keeps the key light moving: orbit + strength.
                var minSwing = Double.infinity
                var maxSwing = -Double.infinity
                var minGain = Double.infinity
                var maxGain = -Double.infinity
                for i in 0..<24 {
                    let lp = FlatGreekEngine.pose(spec: spec, state: state, time: Double(i) * 0.33 + 0.05)
                    minSwing = min(minSwing, lp.lightSwing)
                    maxSwing = max(maxSwing, lp.lightSwing)
                    minGain = min(minGain, lp.lightGain)
                    maxGain = max(maxGain, lp.lightGain)
                }
                report.expect(maxSwing - minSwing >= 5.0, "\(god.rawValue) \(state.rawValue) light should orbit (span \(fixed1(maxSwing - minSwing))°)")
                report.expect(maxGain - minGain >= 0.02, "\(god.rawValue) \(state.rawValue) light gain should vary (\(fixed3(maxGain - minGain)))")
                let poseAt = FlatGreekEngine.pose(spec: spec, state: state, time: 0.9)
                report.expect(poseAt.state == state, "\(god.rawValue) \(state.rawValue) pose.state mismatch")
                var span = 0.0
                var minRot = Double.infinity
                var maxRot = -Double.infinity
                var minTY = Double.infinity
                var maxTY = -Double.infinity
                var avgSY = 0.0
                var avgTY = 0.0
                var avgGazeY = 0.0
                var avgRot = 0.0
                for t in sampleTimes {
                    let p = FlatGreekEngine.pose(spec: spec, state: state, time: t)
                    let frame = FlatGreekEngine.frame(spec: spec, state: state, time: t)
                    report.expect(frame.state == state, "\(god.rawValue) \(state.rawValue) frame.state mismatch")
                    report.expect(frame.eyes.count == 2, "\(god.rawValue) \(state.rawValue) lost an eye at t=\(t)")
                    report.expect(allFillsFinite(frame), "\(god.rawValue) \(state.rawValue) non-finite fill at t=\(t)")
                    report.expect(frame.bounds.isFinite, "\(god.rawValue) \(state.rawValue) non-finite bounds")
                    report.expect(frame.bounds.minX >= -12 && frame.bounds.minY >= -12 && frame.bounds.maxX <= 524 && frame.bounds.maxY <= 524, "\(god.rawValue) \(state.rawValue) leaves canvas at t=\(t)")
                    var eyeArea = 0.0
                    for eye in frame.eyes { eyeArea += polygonArea(eye) }
                    report.expect(eyeArea >= 220, "\(god.rawValue) \(state.rawValue) eyes too small at t=\(t) (\(Int(eyeArea)))")
                    span = max(span, abs(p.rotationDegrees - poseAt.rotationDegrees))
                    span = max(span, abs(p.scaleX - poseAt.scaleX) * 100)
                    span = max(span, abs(p.scaleY - poseAt.scaleY) * 100)
                    span = max(span, abs(p.translation.x - poseAt.translation.x) * 100)
                    span = max(span, abs(p.translation.y - poseAt.translation.y) * 100)
                    span = max(span, abs(p.gaze.x - poseAt.gaze.x) * 100)
                    span = max(span, abs(p.partSway - poseAt.partSway) * 10)
                    span = max(span, abs(p.eyeOpenRight - poseAt.eyeOpenRight) * 100)
                    minRot = min(minRot, p.rotationDegrees)
                    maxRot = max(maxRot, p.rotationDegrees)
                    minTY = min(minTY, p.translation.y)
                    maxTY = max(maxTY, p.translation.y)
                    avgSY += p.scaleY
                    avgTY += p.translation.y
                    avgGazeY += p.gaze.y
                    avgRot += p.rotationDegrees
                }
                let n = Double(sampleTimes.count)
                avgSY /= n
                avgTY /= n
                avgGazeY /= n
                avgRot /= n
                report.expect(span > 0.15, "\(god.rawValue) \(state.rawValue) should animate (span \(fixed3(span)))")
                let sig = "\(poseAt.expression.rawValue)|\(Int((poseAt.rotationDegrees * 10).rounded()))|\(Int((poseAt.gaze.x * 100).rounded()))|\(Int((poseAt.gaze.y * 100).rounded()))|\(Int((poseAt.scaleX * 100).rounded()))|\(Int((poseAt.scaleY * 100).rounded()))|\(Int((poseAt.translation.y * 100).rounded()))|\(Int((poseAt.eyeOpenRight * 100).rounded()))"
                signatures.insert(sig)

                switch state {
                case .wink:
                    report.expect(poseAt.eyeOpenRight <= 0.25, "\(god.rawValue) wink should close the right eye")
                    report.expect(poseAt.eyeOpenLeft >= 0.9, "\(god.rawValue) wink should keep the left eye open")
                case .celebrate:
                    report.expect(maxTY - minTY >= 0.035, "\(god.rawValue) celebrate should hop")
                case .sleeping:
                    report.expect(poseAt.expression == .sleepy, "\(god.rawValue) sleeping uses sleepy eyes")
                    report.expect(avgSY < 0.995, "\(god.rawValue) sleeping should look settled/squashed")
                    report.expect(avgRot >= 1.5, "\(god.rawValue) sleeping should droop")
                case .surprised:
                    report.expect(avgSY > 1.02, "\(god.rawValue) surprised should puff up")
                    report.expect(poseAt.eyeScale >= 1.02, "\(god.rawValue) surprised should widen eyes")
                case .sad:
                    report.expect(avgTY < -0.02, "\(god.rawValue) sad should sink")
                    report.expect(avgGazeY < -0.15, "\(god.rawValue) sad should look down")
                    report.expect(poseAt.expression == .sad, "\(god.rawValue) sad uses sad eyes")
                case .confused:
                    report.expect(maxRot - minRot >= 4.0, "\(god.rawValue) confused should tilt side to side")
                    report.expect(poseAt.expression == .confused, "\(god.rawValue) confused uses confused eyes")
                case .curious:
                    report.expect(maxRot - minRot >= 2.5, "\(god.rawValue) curious should tilt")
                    report.expect(poseAt.expression == .curious, "\(god.rawValue) curious uses curious eyes")
                case .thinking:
                    report.expect(poseAt.gaze.x > 0.25 && poseAt.gaze.y > 0.25, "\(god.rawValue) thinking should gaze up-right")
                case .happy:
                    report.expect(poseAt.expression == .happy, "\(god.rawValue) happy uses happy eyes")
                default:
                    break
                }
            }
            report.expect(signatures.count == FlatGreekState.allCases.count, "\(god.rawValue) states should pose differently (\(signatures.count) unique)")
        }
    }

    // MARK: - Idle cycle, blink & determinism

    private static func checkIdleCycleAndBlink(_ report: inout Report) {
        let spec = FlatGreekCatalog.spec(for: .zeus)
        let total = spec.cycle.reduce(0) { $0 + $1.duration }
        report.expect(total >= 8 && total <= 16, "idle cycle duration out of range (\(fixed2(total)))")
        report.expect(spec.cycle.contains { $0.state == .wink }, "idle cycle should include a wink block")
        report.expect(spec.cycle.contains { $0.state == .curious }, "idle cycle should include a curious block")

        var seenBlocks = Set<Int>()
        var seenExpressions = Set<String>()
        var minOpenLeft = Double.infinity
        var minOpenRight = Double.infinity
        var idleRotations: [Double] = []
        var stillFrames = 0
        var previousFrame: FlatGreekFrame?
        var t = 0.0
        while t < total {
            let frame = FlatGreekEngine.frame(spec: spec, state: .idle, time: t)
            let pose = FlatGreekEngine.pose(spec: spec, state: .idle, time: t)
            report.expect(frame.state == .idle, "idle cycle should keep state idle")
            if let idx = frame.blockIndex {
                seenBlocks.insert(idx)
                let blockState = spec.cycle[idx].state
                if blockState == .idle {
                    idleRotations.append(pose.rotationDegrees)
                }
            } else {
                report.expect(false, "idle cycle frame missing blockIndex")
            }
            seenExpressions.insert(frame.expression.rawValue)
            minOpenLeft = min(minOpenLeft, pose.eyeOpenLeft)
            minOpenRight = min(minOpenRight, pose.eyeOpenRight)
            if let prev = previousFrame {
                let windowsSame = (Int(t * 10) / 2) == (Int((t - 0.05) * 10) / 2)
                if windowsSame && frame == prev { stillFrames += 1 }
            }
            previousFrame = frame
            t += 0.05
        }
        report.expect(seenBlocks.count == spec.cycle.count, "idle cycle should visit every block (saw \(seenBlocks.count)/\(spec.cycle.count))")
        report.expect(seenExpressions.contains(FlatGreekExpression.curious.rawValue), "idle cycle should include a curious block")
        report.expect(minOpenRight < 0.3, "idle cycle should contain a wink (min right openness \(fixed2(minOpenRight)))")
        report.expect(minOpenLeft < 0.25, "idle base should auto-blink (min left openness \(fixed2(minOpenLeft)))")
        if let lo = idleRotations.min(), let hi = idleRotations.max() {
            report.expect(hi - lo > 1.0, "idle base should sway gently")
        }
        report.expect(stillFrames < 12, "idle animation should not freeze (\(stillFrames) repeated frames)")

        // Moving key light: idle orbits the light and breathes its strength.
        var minSwing = Double.infinity
        var maxSwing = -Double.infinity
        var minGain = Double.infinity
        var maxGain = -Double.infinity
        var tt = 0.0
        while tt < total {
            let p = FlatGreekEngine.pose(spec: spec, state: .idle, time: tt)
            minSwing = min(minSwing, p.lightSwing)
            maxSwing = max(maxSwing, p.lightSwing)
            minGain = min(minGain, p.lightGain)
            maxGain = max(maxGain, p.lightGain)
            tt += 0.05
        }
        report.expect(maxSwing - minSwing >= 40.0, "idle key light should sweep across the form (span \(fixed1(maxSwing - minSwing))°)")
        report.expect(maxGain - minGain >= 0.24, "idle light gain should breathe shadows (\(fixed2(maxGain - minGain)))")

        // Asymmetric Grok-style blink curve: snap shut to 0.10, brief hold,
        // reopen with a ~+6% overshoot; closing is faster than reopening.
        let window = 0.26
        let samples = (0..<100).map { FlatGreekEngine.blinkFactor(time: Double($0) * window / 100, phase: 0) }
        report.expect(abs(samples[0] - 1.0) < 1e-9, "blink should start fully open")
        report.expect((samples.min() ?? 1) <= 0.101, "blink should close to ~0.10 openness")
        report.expect((samples.max() ?? 1) >= 1.04, "blink reopen should overshoot above open")
        if let closedIndex = samples.firstIndex(where: { $0 <= 0.11 }),
           let closeHalf = samples.firstIndex(where: { $0 <= 0.5 }),
           let reopenHalf = samples[closedIndex...].firstIndex(where: { $0 >= 0.5 }) {
            let reopenOffset = reopenHalf - closedIndex
            report.expect(closeHalf < reopenOffset, "blink should snap shut faster than it reopens")
        } else {
            report.expect(false, "blink curve should close and reopen")
        }

        // Deterministic preview matches frame(); no botId fallback is idle.
        let preview = FlatGreekEngine.previewFrame(god: .zeus, state: .idle, time: 0.6)
        let direct = FlatGreekEngine.frame(spec: spec, state: .idle, time: 0.6)
        report.expect(preview == direct, "previewFrame should match frame()")
        report.expect(FlatGreekState.activity("") == .idle, "empty activity falls back to idle")
        report.expect(FlatGreekState.activity("something-new") == .idle, "unknown activity falls back to idle")

        // Every god's idle cycle runs and stays on-canvas.
        for god in FlatGreekGod.allCases {
            let s = FlatGreekCatalog.spec(for: god)
            for time in [0.0, 1.3, 3.5, 5.4, 7.1] {
                let f = FlatGreekEngine.frame(spec: s, state: .idle, time: time)
                report.expect(f.eyes.count == 2, "\(god.rawValue) idle frame lost eyes")
                report.expect(f.bounds.minX >= -12 && f.bounds.minY >= -12 && f.bounds.maxX <= 524 && f.bounds.maxY <= 524, "\(god.rawValue) idle frame leaves canvas")
            }
        }
    }

    // MARK: - Activity mapping

    private static func checkActivityMapping(_ report: inout Report) {
        let cases: [(String, FlatGreekState)] = [
            ("thinking", .thinking), ("planning", .thinking), ("inspecting", .thinking),
            ("downloading", .thinking), ("searching", .thinking),
            ("working", .working), ("coding", .working), ("writing", .working),
            ("running", .working), ("controlling", .working), ("computing", .working),
            ("reading", .working),
            ("streaming", .streaming), ("uploading", .streaming),
            ("waiting", .waiting), ("blocked", .waiting), ("queued", .waiting),
            ("finished", .happy), ("done", .happy), ("happy", .happy),
            ("wave", .celebrate), ("celebrate", .celebrate),
            ("sleeping", .sleeping), ("sleepy", .sleeping), ("sleep", .sleeping),
            ("failed", .sad), ("error", .sad), ("sad", .sad),
            ("wink", .wink),
            ("surprised", .surprised), ("confused", .confused), ("curious", .curious),
            ("idle", .idle), ("", .idle), ("mystery", .idle),
        ]
        var covered = Set<FlatGreekState>()
        for (raw, expected) in cases {
            let got = FlatGreekState.activity(raw)
            report.expect(got == expected, "activity(\(raw)) = \(got.rawValue), expected \(expected.rawValue)")
            covered.insert(got)
        }
        report.expect(covered.count == FlatGreekState.allCases.count, "activity mapping should cover all 13 states (covers \(covered.count))")
        report.expect(FlatGreekState.activity("  STREAMING \n") == .streaming, "activity should trim & lowercase")
    }

    // MARK: - Pose lerp

    private static func checkLerp(_ report: inout Report) {
        let a = FlatGreekPose(
            state: .idle, expression: .neutral, rotationDegrees: 0,
            scaleX: 1, scaleY: 1, translation: FlatGreekPoint(x: 0, y: 0),
            gaze: FlatGreekPoint(x: 0, y: 0), partSway: 0
        )
        let b = FlatGreekPose(
            state: .celebrate, expression: .laughing, rotationDegrees: 6,
            scaleX: 1.2, scaleY: 0.8, translation: FlatGreekPoint(x: 0.1, y: 0.2),
            gaze: FlatGreekPoint(x: 0.4, y: -0.4), partSway: 5,
            lightSwing: 4, lightGain: 0.8
        )
        let q = FlatGreekPose.lerp(a, b, t: 0.25)
        report.expect(q.state == .idle, "lerp t=0.25 should keep state A")
        report.expect(q.expression == .neutral, "lerp t=0.25 should keep expression A")
        report.expect(abs(q.rotationDegrees - 1.5) < 1e-9, "lerp rotation at 0.25")
        report.expect(abs(q.scaleX - 1.05) < 1e-9, "lerp scaleX at 0.25")
        report.expect(abs(q.translation.x - 0.025) < 1e-9, "lerp translation at 0.25")
        report.expect(abs(q.gaze.y - (-0.1)) < 1e-9, "lerp gaze at 0.25")
        report.expect(abs(q.partSway - 1.25) < 1e-9, "lerp partSway at 0.25")
        report.expect(abs(q.lightSwing - 1) < 1e-9, "lerp lightSwing at 0.25")
        report.expect(abs(q.lightGain - 0.95) < 1e-9, "lerp lightGain at 0.25")
        let h = FlatGreekPose.lerp(a, b, t: 0.5)
        report.expect(h.state == .celebrate, "lerp t=0.5 should switch state to B")
        report.expect(h.expression == .laughing, "lerp t=0.5 should switch expression to B")
        let clamped = FlatGreekPose.lerp(a, b, t: 2.0)
        report.expect(clamped.scaleX == 1.2 && clamped.expression == .laughing, "lerp should clamp t")
        let r = FlatGreekPose.lerp(b, a, t: 0.5)
        report.expect(r.state == .idle && abs(r.scaleY - 0.9) < 1e-9, "lerp is symmetric in value")
    }

    // MARK: - Helpers

    private struct ClassGrid {
        var filled: [Bool]
        var ivoryCount: Int
        var accentCount: Int
        var bodyCount: Int
    }

    private static func classifyGrid(frame: FlatGreekFrame, colors: FlatGreekColors, n: Int) -> ClassGrid {
        let bodyHex = colors.body.hex
        let shadeHex = colors.shade.hex
        let lightHex = colors.light.hex
        let bodyLightHex = colors.bodyLight.hex
        let accentHex = colors.accent.hex
        let accentShadeHex = colors.accentShade.hex
        let accentLightHex = colors.accentLight.hex
        let inkHex = colors.ink.hex
        let ivoryHex = colors.ivory.hex

        var cats = [Int8](repeating: 0, count: n * n)
        let b = frame.bounds
        guard b.width > 1e-6, b.height > 1e-6 else {
            return ClassGrid(filled: [], ivoryCount: 0, accentCount: 0, bodyCount: 0)
        }
        let cw = b.width / Double(n)
        let ch = b.height / Double(n)

        for fill in frame.fills {
            let hex = fill.color.hex
            let cat: Int8
            if hex == ivoryHex { cat = 3 }
            else if hex == accentHex || hex == accentLightHex { cat = 2 }
            else if hex == accentShadeHex { cat = 2 }
            else if hex == bodyHex || hex == shadeHex || hex == lightHex || hex == bodyLightHex { cat = 1 }
            else if hex == inkHex { cat = 4 }
            else { continue }
            for poly in fill.polygons {
                guard let pb = FlatGreekRect(points: poly) else { continue }
                let ix0 = max(0, Int(floor((pb.minX - b.minX) / cw)))
                let ix1 = min(n - 1, Int(floor((pb.maxX - b.minX) / cw)))
                let iy0 = max(0, Int(floor((pb.minY - b.minY) / ch)))
                let iy1 = min(n - 1, Int(floor((pb.maxY - b.minY) / ch)))
                if ix0 > ix1 || iy0 > iy1 { continue }
                for iy in iy0...iy1 {
                    let py = b.minY + (Double(iy) + 0.5) * ch
                    for ix in ix0...ix1 {
                        let px = b.minX + (Double(ix) + 0.5) * cw
                        if pointInPolygon(x: px, y: py, poly: poly) {
                            cats[iy * n + ix] = cat
                        }
                    }
                }
            }
        }
        var filled = [Bool](repeating: false, count: n * n)
        var ivory = 0
        var accent = 0
        var body = 0
        for i in 0..<(n * n) {
            let c = cats[i]
            filled[i] = c != 0
            if c == 3 { ivory += 1 }
            else if c == 2 { accent += 1 }
            else if c == 1 { body += 1 }
        }
        return ClassGrid(filled: filled, ivoryCount: ivory, accentCount: accent, bodyCount: body)
    }

    private static func pointInPolygon(x: Double, y: Double, poly: [FlatGreekPoint]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let pi = poly[i]
            let pj = poly[j]
            if (pi.y > y) != (pj.y > y) {
                let t = (y - pi.y) / (pj.y - pi.y)
                let xi = pi.x + (pj.x - pi.x) * t
                if x < xi { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    private static func intersectionOverUnion(_ a: [Bool], _ b: [Bool]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var inter = 0
        var union = 0
        for i in 0..<a.count {
            if a[i] && b[i] { inter += 1 }
            if a[i] || b[i] { union += 1 }
        }
        return union == 0 ? 0 : Double(inter) / Double(union)
    }

    private static func allFinite(_ pts: [FlatGreekPoint]) -> Bool {
        pts.allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }

    private static func allFillsFinite(_ frame: FlatGreekFrame) -> Bool {
        frame.fills.allSatisfy { fill in
            fill.polygons.allSatisfy(allFinite)
        }
    }

    private static func polygonArea(_ poly: [FlatGreekPoint]) -> Double {
        guard poly.count >= 3 else { return 0 }
        var sum = 0.0
        var j = poly.count - 1
        for i in 0..<poly.count {
            sum += poly[j].x * poly[i].y - poly[i].x * poly[j].y
            j = i
        }
        return abs(sum) * 0.5
    }

    private static func centroid(_ poly: [FlatGreekPoint]) -> FlatGreekPoint {
        guard !poly.isEmpty else { return .zero }
        var sx = 0.0
        var sy = 0.0
        for p in poly {
            sx += p.x
            sy += p.y
        }
        return FlatGreekPoint(x: sx / Double(poly.count), y: sy / Double(poly.count))
    }

    /// Shortest distance between the boundaries of two closed polygons,
    /// sampled every ~2pt along each edge. Used to prove the two eyes never
    /// touch or merge in any expression.
    private static func polygonGap(_ a: [FlatGreekPoint], _ b: [FlatGreekPoint]) -> Double {
        func samples(_ poly: [FlatGreekPoint]) -> [FlatGreekPoint] {
            var pts: [FlatGreekPoint] = []
            guard poly.count >= 2 else { return poly }
            for i in 0..<poly.count {
                let p0 = poly[i]
                let p1 = poly[(i + 1) % poly.count]
                let dx = p1.x - p0.x
                let dy = p1.y - p0.y
                let steps = max(1, Int((dx * dx + dy * dy).squareRoot() / 2.0).rounded(.up))
                for s in 0..<steps {
                    let k = Double(s) / Double(steps)
                    pts.append(FlatGreekPoint(x: p0.x + dx * k, y: p0.y + dy * k))
                }
            }
            return pts
        }
        let sa = samples(a)
        let sb = samples(b)
        var best = Double.infinity
        for pa in sa {
            for pb in sb {
                let dx = pa.x - pb.x
                let dy = pa.y - pb.y
                let d = dx * dx + dy * dy
                if d < best { best = d }
            }
        }
        return best.isFinite ? best.squareRoot() : 0
    }

    private static func rgbDistance(_ a: FlatGreekRGB, _ b: FlatGreekRGB) -> Double {
        let dr = a.r - b.r
        let dg = a.g - b.g
        let db = a.b - b.b
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    private static func contrast(_ a: FlatGreekRGB, _ b: FlatGreekRGB) -> Double {
        let la = a.luminance
        let lb = b.luminance
        let hi = max(la, lb)
        let lo = min(la, lb)
        return (hi + 0.05) / (lo + 0.05)
    }

    private static func fixed1(_ value: Double) -> String {
        fixed(value, decimals: 1)
    }

    private static func fixed2(_ value: Double) -> String {
        fixed(value, decimals: 2)
    }

    private static func fixed3(_ value: Double) -> String {
        fixed(value, decimals: 3)
    }

    private static func fixed(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "nan" }
        var scale = 1.0
        for _ in 0..<decimals { scale *= 10.0 }
        let rounded = (value * scale).rounded() / scale
        let negative = rounded < 0
        let magnitude = abs(rounded)
        let whole = Int(magnitude)
        let fractionValue = Int(((magnitude - Double(whole)) * scale).rounded())
        var fraction = String(fractionValue)
        while fraction.count < decimals { fraction = "0" + fraction }
        let sign = negative ? "-" : ""
        return decimals == 0 ? "\(sign)\(whole)" : "\(sign)\(whole).\(fraction)"
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        if text.count >= width { return text }
        return text + String(repeating: " ", count: width - text.count)
    }
}
