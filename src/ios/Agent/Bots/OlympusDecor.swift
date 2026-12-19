//
//  OlympusDecor.swift
//  Psyche - thirteen procedural morph decorations for the Olympus avatars.
//
//  Ported from the Grok Bot morph layer: while a state carrying a `morph`
//  is active the badge shrinks to a compact core and one of the procedural
//  decorations takes over the canvas. Every micro-animation is a pure
//  function of time (seconds), drawn around `center` at `scale` pixels per
//  model unit. No images, no external assets.
//
//  Foundation only.
//

import Foundation

struct OlympusDecorShape: Sendable {
    enum Layer: Int, Sendable { case back = 0, front = 1 }
    let polygon: OlympusPolygon
    let ink: OlympusInk
    let layer: Layer
}

enum OlympusDecor {
    /// Animation loop length hints (seconds); UI timelines can use the
    /// longest loop to schedule redraws, though morphs are continuous.
    static func shapes(
        kind: OlympusMorph,
        time: Double,
        center: OlympusVec2,
        scale: Double
    ) -> [OlympusDecorShape] {
        let s = max(0.05, scale)
        let t = time
        var out: [OlympusDecorShape] = []

        func back(_ poly: OlympusPolygon, _ ink: OlympusInk) {
            guard poly.count >= 3 else { return }
            out.append(OlympusDecorShape(polygon: poly, ink: ink, layer: .back))
        }
        func front(_ poly: OlympusPolygon, _ ink: OlympusInk) {
            guard poly.count >= 3 else { return }
            out.append(OlympusDecorShape(polygon: poly, ink: ink, layer: .front))
        }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ ink: OlympusInk, layer: OlympusDecorShape.Layer = .back) {
            let p = OlympusGeometry.circle(center: OlympusVec2(x: center.x + x * s, y: center.y + y * s), radius: max(0.5, r * s), samples: 18)
            if layer == .front { front(p, ink) } else { back(p, ink) }
        }
        func placed(_ bar: OlympusPolygon, x: Double, y: Double, rotation: Double) -> OlympusPolygon {
            let r = OlympusGeometry.rotated(bar, degrees: rotation)
            return OlympusGeometry.translated(r, center.x + x * s, center.y + y * s)
        }
        func ring(_ radius: Double, _ width: Double, _ ink: OlympusInk, layer: OlympusDecorShape.Layer = .back) {
            let p = OlympusGeometry.ringBand(center: center, radius: radius * s, width: max(1, width * s), samples: 44)
            if layer == .front { front(p, ink) } else { back(p, ink) }
        }
        func arc(_ radius: Double, _ width: Double, startDeg: Double, fraction: Double, _ ink: OlympusInk) {
            let p = OlympusGeometry.arcBand(center: center, radius: radius * s, width: max(1, width * s),
                                            startDeg: startDeg, fraction: fraction, samples: 36)
            back(p, ink)
        }

        switch kind {
        case .dots:
            // Three orbiting thought-dots.
            let r: Double = 132
            for i in 0..<3 {
                let a = t * 1.9 + Double(i) * 2 * Double.pi / 3
                let pulse = 0.85 + 0.2 * sin(t * 3.1 + Double(i) * 1.3)
                dot(cos(a) * r, sin(a) * r, 8.5 * pulse, i == 1 ? .accent : .ivory)
            }
            ring(132, 1.5, .ivory)

        case .orbit:
            // Elliptical-ish orbit: two rings + a moon.
            ring(138, 3, .ivory)
            let tilt = OlympusGeometry.deg * 18
            for i in 0..<48 {
                let a = Double(i) / 48 * 2 * Double.pi
                let ex = cos(a) * 164
                let ey = sin(a) * 58
                let px = ex * cos(tilt) - ey * sin(tilt)
                let py = ex * sin(tilt) + ey * cos(tilt)
                if i % 2 == 0 {
                    dot(px, py, 2.4, .ivory)
                }
            }
            for i in 0..<2 {
                let a = t * 1.6 + Double(i) * Double.pi
                let ex = cos(a) * 158
                let ey = sin(a) * 54
                let px = ex * cos(tilt) - ey * sin(tilt)
                let py = ex * sin(tilt) + ey * cos(tilt)
                dot(px, py, i == 0 ? 11 : 7, i == 0 ? .accent : .ivory)
            }

        case .radar:
            ring(126, 2.4, .ivory)
            ring(152, 2.0, .ivory)
            ring(178, 1.6, .ivory)
            let sweep = (t * 140).truncatingRemainder(dividingBy: 360)
            arc(148, 30, startDeg: sweep, fraction: 0.22, .accent)
            arc(148, 9, startDeg: sweep + 70, fraction: 0.05, .ivory)
            dot(cos(OlympusGeometry.deg * (sweep + 60)) * 148, sin(OlympusGeometry.deg * (sweep + 60)) * 148, 6, .accent)

        case .progress:
            ring(140, 15, .ivory)
            let spin = (t * 210).truncatingRemainder(dividingBy: 360)
            arc(140, 15, startDeg: spin, fraction: 0.28, .accent)
            arc(140, 15, startDeg: spin + 132, fraction: 0.08, .accent)
            dot(0, 0, 5.5, .ivory)

        case .gather:
            // Dots spiral inward and respawn at the rim.
            let count = 9
            for i in 0..<count {
                let phase = (t * 0.55 + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1)
                let radius = 172 - 108 * phase
                let a = Double(i) * 2 * Double.pi / Double(count) + t * 0.7
                let size = 4.0 + 5.5 * phase
                dot(cos(a) * radius, sin(a) * radius, size, i % 3 == 0 ? .accent : .ivory)
            }
            ring(172, 1.6, .ivory)

        case .wave:
            // Seven dictation bars below the core.
            let barCount = 7
            for i in 0..<barCount {
                let x = Double(i - barCount / 2) * 21
                let amp = 12 + 36 * abs(sin(t * 5.2 + Double(i) * 1.15))
                let bar = OlympusGeometry.roundedBar(width: 9, height: amp, radius: 4.5)
                back(placed(bar, x: x, y: -146, rotation: 0), i % 2 == 0 ? .accent : .ivory)
            }

        case .send:
            // Chevrons travelling out toward the upper right.
            for i in 0..<3 {
                let phase = (t * 0.8 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                let x = -58 + phase * 144
                let y = 118 - phase * 144
                let chevron = chevronPolygon(size: 26 - Double(i) * 3, thickness: 9)
                let r = OlympusGeometry.rotated(chevron, degrees: -45)
                let p = OlympusGeometry.translated(r, center.x + x * s, center.y - y * s)
                back(p, i == 2 ? .ivory : .accent)
            }

        case .receive:
            // Chevrons travelling from the upper right into the core.
            for i in 0..<3 {
                let phase = (t * 0.8 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                let x = 100 - phase * 150
                let y = 70 - phase * 150
                let chevron = chevronPolygon(size: 24 - Double(i) * 2, thickness: 9)
                let r = OlympusGeometry.rotated(chevron, degrees: 135)
                let p = OlympusGeometry.translated(r, center.x + x * s, center.y - y * s)
                back(p, i == 2 ? .ivory : .accent)
            }
            ring(126, 2.4, .ivory)

        case .dock:
            // Upload tray at the bottom with a rising packet.
            let base = OlympusGeometry.roundedBar(width: 116, height: 11, radius: 5.5)
            back(placed(base, x: 0, y: -144, rotation: 0), .ivory)
            let left = OlympusGeometry.roundedBar(width: 11, height: 38, radius: 5.5)
            back(placed(left, x: -58, y: -124, rotation: -8), .ivory)
            back(placed(left, x: 58, y: -124, rotation: 8), .ivory)
            let phase = (t * 0.85).truncatingRemainder(dividingBy: 1)
            let y = -70 - phase * 52
            let packet = OlympusGeometry.rotated(
                OlympusGeometry.roundedBar(width: 28, height: 28, radius: 8),
                degrees: 45
            )
            back(OlympusGeometry.translated(packet, center.x, center.y - y * s), .accent)

        case .ball:
            // Bouncing ball above the core with motion dashes.
            let phase = abs(sin(t * 4.2))
            let y = 118 + phase * 66
            dot(0, y, 20, .accent)
            dot(-6, y + 6, 5, .ivory)
            for i in 0..<2 {
                let bar = OlympusGeometry.roundedBar(width: 6, height: 18, radius: 3)
                back(placed(bar, x: 34 + Double(i) * 14, y: y - 12 - Double(i) * 4, rotation: 22), .ivory)
            }
            // Ground shadow squashes as the ball rises.
            let shadow = OlympusGeometry.ellipse(origin: OlympusVec2(x: center.x, y: center.y + 150 * s),
                                                 ax: OlympusVec2(x: 1, y: 0), ay: OlympusVec2(x: 0, y: 1),
                                                 rx: (34 - 14 * phase) * s, ry: (7 - 3 * phase) * s, samples: 22)
            back(shadow, .ivory)

        case .pencil:
            // A pencil scribbling a line under the core.
            let wobble = sin(t * 7.5) * 8
            let body = OlympusGeometry.roundedBar(width: 15, height: 68, radius: 4)
            let tip = OlympusGeometry.normalized([
                OlympusVec2(x: -7.5, y: 34),
                OlympusVec2(x: 7.5, y: 34),
                OlympusVec2(x: 0, y: 52),
            ])
            let eraser = OlympusGeometry.roundedBar(width: 15, height: 12, radius: 4)
            let pencilX = 98.0
            let pencilY = 36.0
            let rotation = -32 + wobble
            back(placed(body, x: pencilX, y: pencilY, rotation: rotation), .accent)
            back(placed(tip, x: pencilX, y: pencilY, rotation: rotation), .ivory)
            back(placed(eraser, x: pencilX, y: pencilY, rotation: rotation), .ivory)

            var line: [OlympusVec2] = []
            for i in 0...24 {
                let u = Double(i) / 24
                let x = -118 + 196 * u
                let y = -142 + sin(u * 9 + t * 6.8) * 7 + sin(u * 4 - t * 2.1) * 3
                line.append(OlympusVec2(x: center.x + x * s, y: center.y - y * s))
            }
            front(OlympusGeometry.stroke(points: line, width: 5.5 * s), .ivory)

        case .bang:
            // Exclamation mark with a pulse.
            let pulse = 1 + 0.08 * sin(t * 7)
            let bang = OlympusGeometry.normalized([
                OlympusVec2(x: -2, y: 42), OlympusVec2(x: 16, y: 42),
                OlympusVec2(x: 12, y: 96), OlympusVec2(x: 2, y: 96),
            ])
            let rot = 14.0
            front(placed(bang, x: 74, y: 74, rotation: rot), .accent)
            front(placed(OlympusGeometry.roundedBar(width: 18 * pulse, height: 18 * pulse, radius: 9), x: 62, y: 46, rotation: rot), .accent)
            // Small rays.
            for i in 0..<3 {
                let a = OlympusGeometry.deg * (-140 + Double(i) * 28)
                let cx = 92 + cos(a) * 36
                let cy = 128 + sin(a) * 36
                let ray = OlympusGeometry.roundedBar(width: 5, height: 16, radius: 2.5)
                front(placed(ray, x: cx, y: cy, rotation: -140 + Double(i) * 28), .ivory)
            }

        case .standby:
            // Thin power ring with a gap and a sleeping dash.
            ring(124, 3, .ivory)
            let spin = (t * 24).truncatingRemainder(dividingBy: 360)
            arc(148, 2.2, startDeg: spin, fraction: 0.62, .accent)
            arc(148, 2.2, startDeg: spin + 170, fraction: 0.18, .accent)
            let dash = OlympusGeometry.roundedBar(width: 40, height: 8, radius: 4)
            back(placed(dash, x: 0, y: -150, rotation: 0), .ivory)
            dot(-74, -150, 4, .ivory)
            dot(74, -150, 4, .ivory)
        }

        return out
    }

    private static func chevronPolygon(size: Double, thickness: Double) -> OlympusPolygon {
        // An open "greater-than" chevron pointing up, in local y-up coordinates.
        let pts = [
            OlympusVec2(x: -size * 0.5, y: -size * 0.45),
            OlympusVec2(x: 0, y: size * 0.35),
            OlympusVec2(x: size * 0.5, y: -size * 0.45),
        ]
        return OlympusGeometry.stroke(points: pts, width: thickness)
    }
}
