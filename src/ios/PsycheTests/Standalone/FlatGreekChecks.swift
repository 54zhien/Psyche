import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Standalone contract checks for the Flat Greek avatar catalog and engine.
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

        print("Flat Greek catalog")
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let total = totalCycleDuration(spec)
            print("  \(pad(god.rawValue, 11)) radius=\(Int(spec.radius.rounded())) parts=\(spec.parts.count) cycle=\(fixed2(total))s")
        }

        checkCatalog(&report)
        checkPalettes(&report)
        checkParts(&report)
        checkRestFrames(&report)
        checkGazeAndReadability(&report)
        checkExpressions(&report)
        checkSilhouettes(&report)
        checkIdleCycles(&report)
        checkActivityMapping(&report)

        if !report.failures.isEmpty {
            for failure in report.failures {
                print("FAIL  \(failure)")
            }
            print("Flat Greek checks: \(report.failures.count) failure(s) out of \(report.total) checks")
            exit(1)
        }

        print("Flat Greek checks: \(report.total)/\(report.total) passed")
        print("FLAT GREEK CHECKS PASSED")
    }

    // MARK: - Catalog & palette

    private static func checkCatalog(_ report: inout Report) {
        let gods = FlatGreekGod.allCases
        report.expect(gods.count == 15, "expected 15 FlatGreekGod cases, got \(gods.count)")

        let all = FlatGreekCatalog.all
        report.expect(all.count == 15, "FlatGreekCatalog.all should contain 15 specs, got \(all.count)")

        var seen: [String: Int] = [:]
        for god in gods {
            let spec = FlatGreekCatalog.spec(for: god)
            report.expect(spec.god == god, "\(god.rawValue): spec.god is \(spec.god.rawValue)")
            report.expect(FlatGreekCatalog.spec(for: god) == spec, "\(god.rawValue): spec(for:) is not deterministic")
            report.expect(all.contains(where: { $0.god == god }), "\(god.rawValue): missing from FlatGreekCatalog.all")
            seen[spec.god.rawValue, default: 0] += 1

            report.expect(
                spec.radius.isFinite && spec.radius >= 90.0 && spec.radius <= 140.0,
                "\(god.rawValue): radius \(fixed2(spec.radius)) outside 90...140"
            )
            report.expect(
                spec.wobble.isFinite && spec.wobble >= 0.8 && spec.wobble <= 1.2,
                "\(god.rawValue): wobble \(fixed2(spec.wobble)) outside 0.8...1.2"
            )
            report.expect(
                spec.bobAmplitude.isFinite && spec.bobAmplitude >= 0.03 && spec.bobAmplitude <= 0.045,
                "\(god.rawValue): bobAmplitude \(fixed4(spec.bobAmplitude)) outside 0.03...0.045"
            )

            report.expect(
                spec.harmonics.count >= 1 && spec.harmonics.count <= 3,
                "\(god.rawValue): harmonic count \(spec.harmonics.count) outside 1...3"
            )
            for harmonic in spec.harmonics {
                report.expect(harmonic.frequency >= 2, "\(god.rawValue): harmonic frequency \(harmonic.frequency) < 2")
                report.expect(
                    harmonic.amplitude.isFinite && harmonic.amplitude >= 0.025 && harmonic.amplitude <= 0.14,
                    "\(god.rawValue): harmonic amplitude \(fixed4(harmonic.amplitude)) outside 0.025...0.14"
                )
                report.expect(harmonic.phase.isFinite, "\(god.rawValue): harmonic phase not finite")
            }
        }
        report.expect(seen.count == 15, "specs cover \(seen.count) distinct gods (expected 15)")
        for god in gods where seen[god.rawValue] != 1 {
            report.expect(false, "\(god.rawValue): expected exactly one spec entry, got \(seen[god.rawValue] ?? 0)")
        }
    }

    private static func checkPalettes(_ report: inout Report) {
        for god in FlatGreekGod.allCases {
            let palette = FlatGreekCatalog.spec(for: god).palette
            let entries: [(String, FlatGreekRGB)] = [
                ("body", palette.body),
                ("accent", palette.accent),
                ("ink", palette.ink),
                ("ivory", palette.ivory)
            ]
            for (name, color) in entries {
                report.expect(
                    colorComponentsValid(color),
                    "\(god.rawValue): \(name) components must be finite and within 0...1"
                )
            }
            report.expect(palette.accent != palette.body, "\(god.rawValue): accent equals body")
            report.expect(palette.ink != palette.body, "\(god.rawValue): ink equals body")
        }
    }

    // MARK: - Parts

    private static func checkParts(_ report: inout Report) {
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let parts = spec.parts
            report.expect(parts.count >= 4 && parts.count <= 8, "\(god.rawValue): part count \(parts.count) outside 4...8")

            var backCount = 0
            var bodyCount = 0
            var frontCount = 0
            var hasAccentInk = false
            var hasInkInk = false
            var names: Set<String> = []

            for part in parts {
                report.expect(!part.name.isEmpty, "\(god.rawValue): part has an empty name")
                if !part.name.isEmpty {
                    report.expect(names.insert(part.name).inserted, "\(god.rawValue): duplicate part name '\(part.name)'")
                }
                let lowered = part.name.lowercased()
                for fragment in forbiddenNameFragments {
                    report.expect(
                        !lowered.contains(fragment),
                        "\(god.rawValue)/\(part.name): forbidden name fragment '\(fragment)'"
                    )
                }

                switch part.layer {
                case .back: backCount += 1
                case .body: bodyCount += 1
                case .front: frontCount += 1
                }
                switch part.ink {
                case .accent: hasAccentInk = true
                case .ink: hasInkInk = true
                case .ivory: break
                }

                report.expect(!part.shapes.isEmpty, "\(god.rawValue)/\(part.name): part has no shapes")
                report.expect(part.rotationDegrees.isFinite, "\(god.rawValue)/\(part.name): rotation is not finite")
                report.expect(
                    part.anchor.angleDegrees.isFinite && part.anchor.radial.isFinite && isFinite(part.anchor.offset),
                    "\(god.rawValue)/\(part.name): anchor is not finite"
                )
                report.expect(
                    part.anchor.radial > 0.0 && part.anchor.radial <= 1.0,
                    "\(god.rawValue)/\(part.name): anchor radial \(fixed4(part.anchor.radial)) outside 0...1"
                )
                for shape in part.shapes {
                    report.expect(validateShape(shape), "\(god.rawValue)/\(part.name): invalid or empty shape")
                }
            }

            report.expect(backCount >= 1 && backCount <= 3, "\(god.rawValue): back part count \(backCount) outside 1...3")
            report.expect(bodyCount >= 1 && bodyCount <= 3, "\(god.rawValue): body part count \(bodyCount) outside 1...3")
            report.expect(frontCount >= 2 && frontCount <= 4, "\(god.rawValue): front part count \(frontCount) outside 2...4")
            report.expect(backCount >= 1, "\(god.rawValue): missing .back layer part")
            report.expect(frontCount >= 1, "\(god.rawValue): missing .front layer part")
            report.expect(hasAccentInk, "\(god.rawValue): no part uses the accent ink")
            report.expect(hasInkInk, "\(god.rawValue): no part uses the ink ink")
        }
    }

    private static func validateShape(_ shape: FlatGreekShape) -> Bool {
        switch shape {
        case .polygon(let points):
            return points.count >= 3 && points.allSatisfy({ isFinite($0) }) && polygonArea(points) > 1e-9
        case .ellipse(let center, let radii):
            return isFinite(center) && radii.x.isFinite && radii.y.isFinite && radii.x > 0 && radii.y > 0
        case .capsule(let a, let b, let radius):
            return isFinite(a) && isFinite(b) && radius.isFinite && radius > 0 && distance(a, b) > 1e-9
        case .ring(let center, let radius, let thickness):
            return isFinite(center) && radius.isFinite && thickness.isFinite && radius > 0 && thickness > 0 && thickness < radius
        case .crescent(let center, let radius, let offset, let biteRadius):
            return isFinite(center) && radius.isFinite && radius > 0 && isFinite(offset)
                && biteRadius.isFinite && biteRadius > 0 && biteRadius < radius
        }
    }

    // MARK: - Frames (god x state x time)

    private static func checkRestFrames(_ report: inout Report) {
        let times: [Double] = [0.45, 1.37]
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            for state in FlatGreekState.allCases {
                for time in times {
                    let frame = FlatGreekEngine.frame(god: god, state: state, time: time)
                    let label = "\(god.rawValue) \(state.rawValue) t=\(fixed2(time))"
                    checkFrame(frame, spec: spec, label: label, report: &report)
                }
            }
        }
    }

    private static func checkFrame(_ frame: FlatGreekFrame, spec: FlatGreekSpec, label: String, report: inout Report) {
        let palette = spec.palette
        let bodyLabel = "\(label) [\(spec.god.rawValue)]"

        report.expect(frame.fills.count >= 3, "\(bodyLabel): expected at least 3 fills, got \(frame.fills.count)")

        var colorsValid = true
        for fill in frame.fills where !isPaletteColor(fill.color, palette) {
            colorsValid = false
            break
        }
        report.expect(colorsValid, "\(bodyLabel): fill color outside palette {body, accent, ink, ivory}")

        var polygonsValid = true
        var pointsFinite = true
        for fill in frame.fills {
            if fill.polygons.isEmpty { polygonsValid = false }
            for polygon in fill.polygons {
                if polygon.count < 3 { polygonsValid = false }
                for point in polygon where !isFinite(point) {
                    pointsFinite = false
                }
            }
        }
        report.expect(polygonsValid, "\(bodyLabel): fill polygon missing or has fewer than 3 points")
        report.expect(pointsFinite, "\(bodyLabel): non-finite point in fill polygons")

        let bounds = frame.bounds
        report.expect(bounds.isFinite, "\(bodyLabel): frame bounds not finite")
        let tolerance = 1e-6
        report.expect(
            bounds.minX >= 4.0 - tolerance && bounds.maxX <= 508.0 + tolerance &&
            bounds.minY >= 4.0 - tolerance && bounds.maxY <= 508.0 + tolerance,
            "\(bodyLabel): bounds \(rectDescription(bounds)) exceed canvas 4...508"
        )

        // Body fill.
        var bodyIndex: Int?
        var bodyPolygon: [FlatGreekPoint]?
        var bodyFillCount = 0
        for (index, fill) in frame.fills.enumerated() where fill.color == palette.body {
            bodyFillCount += 1
            if bodyIndex == nil {
                bodyIndex = index
                bodyPolygon = fill.polygons.first
            }
        }
        report.expect(bodyFillCount == 1, "\(bodyLabel): expected exactly one body fill, got \(bodyFillCount)")
        if let polygon = bodyPolygon {
            report.expect(polygon.count >= 64, "\(bodyLabel): body polygon has \(polygon.count) points (< 64)")
            report.expect(polygonArea(polygon) > 100.0, "\(bodyLabel): body polygon area too small")
        } else {
            report.expect(false, "\(bodyLabel): missing body polygon")
        }

        // Eyes.
        report.expect(frame.eyes.count == 2, "\(bodyLabel): expected 2 eye polygons, got \(frame.eyes.count)")
        var eyePointCountsValid = true
        var eyesFinite = true
        var eyesAreaValid = true
        for eye in frame.eyes {
            if eye.count < 12 { eyePointCountsValid = false }
            for point in eye where !isFinite(point) { eyesFinite = false }
            if !(polygonArea(eye) > 1e-6) { eyesAreaValid = false }
        }
        report.expect(eyePointCountsValid, "\(bodyLabel): each eye polygon must have at least 12 points")
        report.expect(eyesFinite, "\(bodyLabel): eye polygon contains non-finite point")
        report.expect(eyesAreaValid, "\(bodyLabel): eye polygon has zero area")

        // Eye ivory fill must exist and be drawn after the body fill.
        var eyeFillIndex: Int?
        for (index, fill) in frame.fills.enumerated() where fill.color == palette.ivory && samePolygons(fill.polygons, frame.eyes) {
            eyeFillIndex = index
            break
        }
        report.expect(eyeFillIndex != nil, "\(bodyLabel): no ivory fill containing the eye polygons")
        if let fillIndex = eyeFillIndex, let bodyStart = bodyIndex {
            report.expect(
                fillIndex > bodyStart,
                "\(bodyLabel): eye ivory fill index \(fillIndex) must be after body fill index \(bodyStart)"
            )
        }
    }

    // MARK: - Gaze & 20px readability

    private static func checkGazeAndReadability(_ report: inout Report) {
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)

            report.expect(spec.radius >= 100.0, "\(god.rawValue): radius \(fixed2(spec.radius)) < 100 (20px readability guard)")
            report.expect(spec.parts.count <= 8, "\(god.rawValue): part count \(spec.parts.count) > 8")

            let eye = spec.eye
            report.expect(
                eye.center.x >= 0.11 && eye.center.x <= 0.17 && eye.center.y >= 0.08 && eye.center.y <= 0.13,
                "\(god.rawValue): eye center (\(fixed2(eye.center.x)), \(fixed2(eye.center.y))) outside expected range"
            )
            report.expect(eye.gap >= 0.40 && eye.gap <= 0.44, "\(god.rawValue): eye gap \(fixed2(eye.gap)) outside 0.40...0.44")
            report.expect(
                eye.size.x >= 0.19 && eye.size.x <= 0.23 && eye.size.y >= 0.42 && eye.size.y <= 0.50,
                "\(god.rawValue): eye size (\(fixed3(eye.size.x)), \(fixed3(eye.size.y))) outside expected range"
            )
            report.expect(eye.tiltDegrees >= 22.0 && eye.tiltDegrees <= 26.0, "\(god.rawValue): eye tilt \(fixed2(eye.tiltDegrees)) outside 22...26")

            let frame = FlatGreekEngine.frame(god: god, state: .idle, time: 0.6)
            checkFrame(frame, spec: spec, label: "\(god.rawValue) idle t=0.60", report: &report)

            guard let bodyFill = frame.fills.first(where: { $0.color == spec.palette.body }),
                  let bodyPolygon = bodyFill.polygons.first,
                  let bodyRect = FlatGreekRect(points: bodyPolygon),
                  frame.eyes.count == 2,
                  let eyeRect = FlatGreekRect(polygons: frame.eyes) else {
                report.expect(false, "\(god.rawValue): idle t=0.60 frame missing body or eye geometry")
                continue
            }

            let bodyCenter = bodyRect.center
            let eyeCenter = eyeRect.center
            report.expect(
                eyeCenter.x > bodyCenter.x + 4.0,
                "\(god.rawValue): eye centre x \(fixed2(eyeCenter.x)) must be right of body centre \(fixed2(bodyCenter.x)) + 4"
            )
            report.expect(
                eyeCenter.y < bodyCenter.y - 1.0,
                "\(god.rawValue): eye centre y \(fixed2(eyeCenter.y)) must be above body centre \(fixed2(bodyCenter.y)) - 1"
            )
            report.expect(eyeRect.width >= 45.0, "\(god.rawValue): eye bbox width \(fixed2(eyeRect.width)) < 45")
            report.expect(eyeRect.height >= 35.0, "\(god.rawValue): eye bbox height \(fixed2(eyeRect.height)) < 35")

            let centroids = frame.eyes.map { polygonCentroid($0) }.sorted { $0.x < $1.x }
            if centroids.count == 2 {
                let dx = centroids[1].x - centroids[0].x
                let dy = centroids[1].y - centroids[0].y
                report.expect(dx > 1.0, "\(god.rawValue): left-to-right eye axis dx \(fixed2(dx)) too small")
                if dx > 1e-6 {
                    let slope = dy / dx
                    report.expect(
                        slope < -0.07 && slope > -0.8,
                        "\(god.rawValue): eye axis slope \(fixed3(slope)) outside -0.8...-0.07 (up-right tilt)"
                    )
                }
            }
        }
    }

    // MARK: - Expressions

    private static func checkExpressions(_ report: inout Report) {
        let god = FlatGreekGod.zeus
        let spec = FlatGreekCatalog.spec(for: god)
        let expressions = FlatGreekExpression.allCases
        report.expect(expressions.count == 16, "expected 16 FlatGreekExpression cases, got \(expressions.count)")

        let basePose = FlatGreekEngine.pose(spec: spec, state: .idle, time: 0.6)
        var signatures: Set<String> = []

        for expression in expressions {
            var pose = basePose
            pose.expression = expression
            pose.eyeOpenLeft = 1
            pose.eyeOpenRight = 1
            pose.blockIndex = nil
            let frame = FlatGreekEngine.render(spec: spec, pose: pose, time: 0.6)
            let label = "\(god.rawValue) expression \(expression.rawValue)"

            report.expect(frame.expression == expression, "\(label): frame.expression is \(frame.expression.rawValue)")
            report.expect(frame.eyes.count == 2, "\(label): expected 2 eye polygons, got \(frame.eyes.count)")

            var eyesValid = true
            var areaSum = 0.0
            for eye in frame.eyes {
                if eye.count < 3 { eyesValid = false }
                if !eye.allSatisfy({ isFinite($0) }) { eyesValid = false }
                let area = polygonArea(eye)
                if !(area > 1e-6) { eyesValid = false }
                areaSum += area
            }
            report.expect(eyesValid, "\(label): eye polygons must be non-empty, finite and have positive area")
            report.expect(
                frame.fills.contains(where: { $0.color == spec.palette.ivory && samePolygons($0.polygons, frame.eyes) }),
                "\(label): missing ivory eye fill"
            )

            guard frame.eyes.count == 2 else { continue }
            let sortedEyes = frame.eyes.map { eye -> (count: Int, area: Double, centroid: FlatGreekPoint) in
                (eye.count, polygonArea(eye), polygonCentroid(eye))
            }.sorted { $0.centroid.x < $1.centroid.x }

            let left = sortedEyes[0]
            let right = sortedEyes[1]
            var cx = (left.centroid.x + right.centroid.x) * 0.5
            var cy = (left.centroid.y + right.centroid.y) * 0.5
            if areaSum > 1e-9 {
                cx = (left.centroid.x * left.area + right.centroid.x * right.area) / areaSum
                cy = (left.centroid.y * left.area + right.centroid.y * right.area) / areaSum
            }
            let signature = [
                "pts=\(left.count + right.count)",
                "lpts=\(left.count)",
                "rpts=\(right.count)",
                "la=\(roundedInt(left.area, scale: 10))",
                "ra=\(roundedInt(right.area, scale: 10))",
                "cx=\(roundedInt(cx, scale: 10))",
                "cy=\(roundedInt(cy, scale: 10))",
                "area=\(roundedInt(areaSum, scale: 10))"
            ].joined(separator: "|")
            signatures.insert(signature)
        }

        print("Flat Greek expressions: \(signatures.count)/\(expressions.count) distinct Zeus eye signatures")
        report.expect(
            signatures.count >= 12,
            "Zeus: expected at least 12 distinct eye geometry signatures across 16 expressions, got \(signatures.count)"
        )
    }

    // MARK: - Silhouettes

    private static func checkSilhouettes(_ report: inout Report) {
        var silhouetteSignatures: Set<String> = []
        var bodyHexValues: Set<String> = []

        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            bodyHexValues.insert(rgbKey(spec.palette.body))

            let frame = FlatGreekEngine.frame(god: god, state: .idle, time: 0.6)
            guard let bodyFill = frame.fills.first(where: { $0.color == spec.palette.body }),
                  let bodyPolygon = bodyFill.polygons.first,
                  bodyPolygon.count >= 8,
                  spec.radius > 0,
                  let rect = FlatGreekRect(points: bodyPolygon) else {
                report.expect(false, "\(god.rawValue): missing body polygon for silhouette signature")
                continue
            }

            let center = rect.center
            let radii: [String] = bodyPolygon.map { point in
                let dx = point.x - center.x
                let dy = point.y - center.y
                let distanceFromCenter = (dx * dx + dy * dy).squareRoot()
                let normalized = distanceFromCenter / spec.radius
                return String(roundedInt(normalized, scale: 100))
            }
            let signature = "\(bodyPolygon.count):" + radii.joined(separator: ",")
            report.expect(
                silhouetteSignatures.insert(signature).inserted,
                "\(god.rawValue): body silhouette signature duplicates another god"
            )
        }

        report.expect(silhouetteSignatures.count == 15, "expected 15 distinct body silhouettes, got \(silhouetteSignatures.count)")
        report.expect(bodyHexValues.count == 15, "expected 15 distinct body palette hex values, got \(bodyHexValues.count)")
    }

    // MARK: - Idle cycle

    private static func checkIdleCycles(_ report: inout Report) {
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let cycle = spec.cycle
            let total = totalCycleDuration(spec)

            report.expect(cycle.count >= 4 && cycle.count <= 6, "\(god.rawValue): cycle block count \(cycle.count) outside 4...6")
            report.expect(
                total.isFinite && total >= 9.0 && total <= 12.0,
                "\(god.rawValue): cycle duration \(fixed2(total))s outside 9...12s"
            )

            var durationsValid = true
            for block in cycle where !(block.duration.isFinite && block.duration >= 0.3) {
                durationsValid = false
            }
            report.expect(durationsValid, "\(god.rawValue): every cycle block duration must be finite and >= 0.3s")

            let winks = cycle.filter { $0.state == .wink }
            report.expect(!winks.isEmpty, "\(god.rawValue): cycle has no wink block")
            for block in winks {
                report.expect(
                    block.duration >= 0.3 - 1e-9 && block.duration <= 0.4 + 1e-9,
                    "\(god.rawValue): wink duration \(fixed2(block.duration))s outside 0.3...0.4s"
                )
            }
            let curiousBlocks = cycle.filter { $0.state == .curious }
            report.expect(!curiousBlocks.isEmpty, "\(god.rawValue): cycle has no curious block")
            for block in curiousBlocks {
                report.expect(
                    block.duration >= 1.2 - 1e-9 && block.duration <= 1.8 + 1e-9,
                    "\(god.rawValue): curious duration \(fixed2(block.duration))s outside 1.2...1.8s"
                )
            }

            // cyclePosition at each block midpoint and after one full wrap.
            var start = 0.0
            for (index, block) in cycle.enumerated() {
                let mid = start + block.duration * 0.5
                if let position = FlatGreekEngine.cyclePosition(spec: spec, time: mid) {
                    report.expect(position.index == index, "\(god.rawValue): cyclePosition index \(position.index) != \(index) at \(fixed2(mid))s")
                    report.expect(position.block.state == block.state, "\(god.rawValue): cyclePosition state mismatch at \(fixed2(mid))s")
                    report.expect(
                        position.elapsed >= -1e-9 && position.elapsed <= block.duration + 1e-9,
                        "\(god.rawValue): cyclePosition elapsed \(fixed3(position.elapsed)) out of range at \(fixed2(mid))s"
                    )
                } else {
                    report.expect(false, "\(god.rawValue): cyclePosition nil at block \(index) midpoint")
                }
                if let wrapped = FlatGreekEngine.cyclePosition(spec: spec, time: total + mid) {
                    report.expect(wrapped.index == index, "\(god.rawValue): wrapped cyclePosition index \(wrapped.index) != \(index) at +\(fixed2(mid))s")
                } else {
                    report.expect(false, "\(god.rawValue): cyclePosition nil on wrapped time")
                }
                start += block.duration
            }

            // Sample the full cycle and verify idle-frame resolution.
            let sampleCount = 40
            var sampledStates: Set<String> = []
            var nonIdleStates: Set<String> = []
            var blockResolved = true
            var stateConsistent = true
            for sample in 0..<sampleCount {
                let time = total * (Double(sample) + 0.25) / Double(sampleCount)
                let frame = FlatGreekEngine.frame(god: god, state: .idle, time: time)
                if frame.blockIndex == nil {
                    blockResolved = false
                } else if let index = frame.blockIndex {
                    if index >= 0 && index < cycle.count {
                        if frame.state != cycle[index].state {
                            stateConsistent = false
                        }
                    } else {
                        stateConsistent = false
                    }
                }
                if FlatGreekEngine.cyclePosition(spec: spec, time: time) == nil {
                    blockResolved = false
                }
                sampledStates.insert(frame.state.rawValue)
                if frame.state != .idle {
                    nonIdleStates.insert(frame.state.rawValue)
                }
            }
            report.expect(blockResolved, "\(god.rawValue): idle cycle samples must resolve blockIndex and cyclePosition")
            report.expect(stateConsistent, "\(god.rawValue): idle frame state/blockIndex inconsistent with cycle block")
            report.expect(sampledStates.count >= 3, "\(god.rawValue): idle cycle sampling yielded only \(sampledStates.count) distinct states (< 3)")
            report.expect(sampledStates.contains(FlatGreekState.idle.rawValue), "\(god.rawValue): idle cycle sampling never hit .idle")
            report.expect(nonIdleStates.count >= 2, "\(god.rawValue): idle cycle sampling yielded only \(nonIdleStates.count) distinct non-idle states (< 2)")
        }
    }

    // MARK: - Activity mapping

    private static func checkActivityMapping(_ report: inout Report) {
        let mappings: [(String, FlatGreekState)] = [
            ("thinking", .thinking),
            ("streaming", .streaming),
            ("working", .working),
            ("finished", .happy),
            ("failed", .sad),
            ("blocked", .waiting),
            ("sleeping", .sleeping),
            ("wave", .celebrate),
            ("searching", .thinking),
            ("coding", .working),
            ("unknown-activity", .idle),
            ("", .idle)
        ]
        for (raw, expected) in mappings {
            let actual = FlatGreekState.activity(raw)
            report.expect(
                actual == expected,
                "activity(\"\(raw)\") == .\(actual.rawValue), expected .\(expected.rawValue)"
            )
        }
    }

    // MARK: - Helpers

    private static func totalCycleDuration(_ spec: FlatGreekSpec) -> Double {
        spec.cycle.reduce(0.0) { $0 + ($1.duration.isFinite ? $1.duration : 0.0) }
    }

    private static func colorComponentsValid(_ color: FlatGreekRGB) -> Bool {
        func valid(_ value: Double) -> Bool {
            value.isFinite && value >= 0.0 && value <= 1.0
        }
        return valid(color.r) && valid(color.g) && valid(color.b)
    }

    private static func isPaletteColor(_ color: FlatGreekRGB, _ palette: FlatGreekPalette) -> Bool {
        color == palette.body || color == palette.accent || color == palette.ink || color == palette.ivory
    }

    private static func isFinite(_ point: FlatGreekPoint) -> Bool {
        point.x.isFinite && point.y.isFinite
    }

    private static func distance(_ a: FlatGreekPoint, _ b: FlatGreekPoint) -> Double {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func polygonArea(_ polygon: [FlatGreekPoint]) -> Double {
        guard polygon.count >= 3, let last = polygon.last else { return 0.0 }
        var sum = 0.0
        var previous = last
        for point in polygon {
            sum += previous.x * point.y - point.x * previous.y
            previous = point
        }
        return abs(sum) * 0.5
    }

    private static func polygonCentroid(_ polygon: [FlatGreekPoint]) -> FlatGreekPoint {
        guard !polygon.isEmpty else { return .zero }
        guard polygon.count >= 3 else {
            var sx = 0.0
            var sy = 0.0
            for point in polygon {
                sx += point.x
                sy += point.y
            }
            let count = Double(polygon.count)
            return FlatGreekPoint(x: sx / count, y: sy / count)
        }
        var crossSum = 0.0
        var cx = 0.0
        var cy = 0.0
        var previous = polygon[polygon.count - 1]
        for point in polygon {
            let cross = previous.x * point.y - point.x * previous.y
            crossSum += cross
            cx += (previous.x + point.x) * cross
            cy += (previous.y + point.y) * cross
            previous = point
        }
        if abs(crossSum) < 1e-9 {
            var sx = 0.0
            var sy = 0.0
            for point in polygon {
                sx += point.x
                sy += point.y
            }
            let count = Double(polygon.count)
            return FlatGreekPoint(x: sx / count, y: sy / count)
        }
        return FlatGreekPoint(x: cx / (3.0 * crossSum), y: cy / (3.0 * crossSum))
    }

    private static func samePolygons(_ lhs: [[FlatGreekPoint]], _ rhs: [[FlatGreekPoint]]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices {
            let a = lhs[index]
            let b = rhs[index]
            guard a.count == b.count else { return false }
            for pointIndex in a.indices {
                if abs(a[pointIndex].x - b[pointIndex].x) > 1e-6 { return false }
                if abs(a[pointIndex].y - b[pointIndex].y) > 1e-6 { return false }
            }
        }
        return true
    }

    private static func roundedInt(_ value: Double, scale: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int((value * scale).rounded())
    }

    private static func rgbKey(_ color: FlatGreekRGB) -> String {
        func byte(_ value: Double) -> Int {
            max(0, min(255, Int((value * 255.0).rounded())))
        }
        return "\(byte(color.r)),\(byte(color.g)),\(byte(color.b))"
    }

    private static func rectDescription(_ rect: FlatGreekRect) -> String {
        "(\(fixed2(rect.minX)), \(fixed2(rect.minY))) - (\(fixed2(rect.maxX)), \(fixed2(rect.maxY)))"
    }

    private static func fixed2(_ value: Double) -> String {
        fixed(value, decimals: 2)
    }

    private static func fixed3(_ value: Double) -> String {
        fixed(value, decimals: 3)
    }

    private static func fixed4(_ value: Double) -> String {
        fixed(value, decimals: 4)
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
