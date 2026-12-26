import SwiftUI

struct HomeTemplePulse: Equatable {
    let start = Date()
    var origin: CGPoint?
}

/// The artwork lives in the star strip's scroll coordinates. Only this canvas
/// gets the short timeline, never the conversation list or the avatar views.
struct HomeTempleBackdrop: View, Equatable {
    static let headroom: CGFloat = 76
    private static let duration = 1.95
    private static let overlap: CGFloat = 12
    let pulse: HomeTemplePulse
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.pulse == rhs.pulse }

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [HomeGold.header, HomeGold.header.opacity(0.8), .clear],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -52)

            if reduceMotion || phase == .background {
                artwork(progress: 1)
            } else {
                // A finite schedule leaves no display link running after the last frame.
                let dates = (0...59).map { pulse.start.addingTimeInterval(Self.duration * Double($0) / 59) }
                TimelineView(.explicit(dates)) { clock in
                    let elapsed = clock.date.timeIntervalSince(pulse.start)
                    artwork(progress: CGFloat(min(1, max(0, elapsed / Self.duration))))
                }
                .id(pulse.start)
            }
        }
        .frame(height: 185)
    }

    private func artwork(progress: CGFloat) -> some View {
        let dark = scheme == .dark
        let origin = pulse.origin
        return Canvas(rendersAsynchronously: true) { context, size in
            let width = min(size.width, 540)
            guard width > 0 else { return }
            let inset = (size.width - width) / 2
            let center = origin.map {
                CGPoint(x: ($0.x - inset) * 384 / width, y: $0.y + Self.overlap)
            } ?? CGPoint(x: 192, y: 105)

            context.withCGContext { cg in
                cg.translateBy(x: inset, y: -Self.overlap)
                cg.scaleBy(x: width / 384, y: 1)
                HomeTempleField.draw(in: cg, dark: dark, origin: center, progress: progress)
            }
        }
    }
}

/// Point samples of the cornice, pitched roof, recessed doorway and steps.
/// Reference coordinates are 384 × 169. Keep the seed and grid fixed across
/// resizes, theme changes and new messages, so dots never jump at rest.
private enum HomeTempleField {
    struct Dot {
        let x, y, radius, opacity, seed: CGFloat
    }

    static let points: [Dot] = {
        var seed = 19331
        func random() -> CGFloat {
            seed = seed * 16807 % 2147483647
            return CGFloat(seed - 1) / 2147483646
        }
        var result = [Dot]()
        result.reserveCapacity(3900)
        for row in 0..<66 {
            let y = 2 + CGFloat(row) * 2.52
            for column in -75...75 {
                let x = CGFloat(column) * 2.51
                let edge = 1 - fade(122, 168, abs(x))
                let weight = relief(abs(x), y, column) * edge * (1 - fade(94, 162, y))
                let alpha = weight * (0.71 + 0.29 * random())
                if alpha > 0.06, random() < 0.63 + weight * 0.62 {
                    let px = x + 192 + (random() - 0.5) * 0.31
                    let py = y + (random() - 0.5) * 0.27
                    let r = 0.41 + 0.56 * sqrt(weight) + random() * 0.1
                    result.append(Dot(x: px, y: py, radius: r, opacity: alpha, seed: random()))
                } else if random() < 0.105 * edge * (1 - fade(59, 169, y)) {
                    result.append(Dot(x: 192 + x + random() * 1.5, y: y + random() * 1.7,
                                      radius: 0.25 + random() * 0.5, opacity: 0.055 + random() * 0.23,
                                      seed: random()))
                }
            }
        }
        return result
    }()

    private static func fade(_ a: CGFloat, _ b: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, (value - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func near(_ value: CGFloat, _ target: CGFloat, _ width: CGFloat) -> CGFloat {
        1 - fade(0, width, abs(value - target))
    }

    private static func relief(_ u: CGFloat, _ y: CGFloat, _ column: Int) -> CGFloat {
        let slope = y - (19 + 0.241 * u)
        var v: CGFloat = 0
        if u < 152, slope > -3, y < 59 {
            v = max(near(slope, 0, 3.45) * 0.83, near(slope, 5.4, 2.35) * 0.69)
            if slope > 3, y < 53 {
                let grain = 0.18 + 0.045 * sin(CGFloat(column) * 2.51 * 0.15 + y * 0.44)
                v = max(v, grain * (1 - fade(88, 160, u)) + 0.16 * near(slope, 7, 20))
            }
            if slope > 9, y < 54 { v = max(v, near(slope, 12, 2.4) * 0.58) }
            if y > 51, slope > 6 { v = max(v, near(y, 53.1, 2.1) * 0.5) }
            let crest = hypot(u * 0.84, y - 41)
            if crest < 10.9 { v = max(v, near(crest, 7, 2.7) * 0.5, 0.23) }
            if crest < 2 { v = 0.95 }
        }
        if y > 54, y < 74 {
            if u < 152 { v = max(v, near(y, 57.4, 2.6) * 0.78, near(y, 61.6, 2.1) * 0.58) }
            if u < 140, y > 62, y < 70 { v = max(v, column.isMultiple(of: 4) ? 0.55 : 0.16) }
            if u < 144 { v = max(v, near(y, 70.1, 2.4) * 0.7, near(y, 73.6, 1.6) * 0.37) }
        }
        if y > 72, y < 143 {
            let px = u - (y - 72) * 0.031
            if px < 133, px > 34 {
                v = max(v, 0.12 + 0.06 * (cos(px * 0.22) + 1))
                if px > 52, px < 131 {
                    let side = abs((px - 53).truncatingRemainder(dividingBy: 30) - 15)
                    let breadth = 7 + (y - 72) * 0.025
                    var ridge: CGFloat = side < breadth ? 0.38 + 0.17 * cos((px - 53) * 1.24) : 0.08
                    if y < 80, side < 12 { ridge = 0.58 }
                    v = max(v, ridge, near(side, breadth, 1.95) * 0.62)
                }
            }
            if px < 51 {
                let door = max(px - 29, 79 - y)
                if door > 0 { v = max(v, 0.28 + cos(door * 0.48) * 0.11) }
                v = max(v, near(door, 1, 2) * 0.95, near(door, 6, 2.4) * 0.66, near(door, 15, 2.6) * 0.61)
                if door < -1.8 { v *= 0.2 }
            }
            if px < 42, y >= 74, y < 78 { v = max(v, 0.82) }
        }
        if y > 133, y < 157, u < 143 + (y - 133) * 1.7 {
            v = max(v, near(y, 135.5, 1.9) * 0.7, near(y, 140.6, 2) * 0.59, near(y, 148, 2.8) * 0.48)
        }
        return v
    }

    static func draw(in cg: CGContext, dark: Bool, origin: CGPoint, progress t: CGFloat) {
        let base = dark ? CGColor(red: 1, green: 0.824, blue: 0.431, alpha: 1)
                        : CGColor(red: 0.678, green: 0.455, blue: 0.063, alpha: 1)
        let hot = dark ? CGColor(red: 1, green: 0.957, blue: 0.741, alpha: 1)
                       : CGColor(red: 0.925, green: 0.675, blue: 0.098, alpha: 1)
        let active = t < 1
        let energy: CGFloat = active ? 0.85 * pow(sin(.pi * t), 0.63) : 0
        let front: CGFloat = 260 * (1 - pow(1 - t, 1.6)) - 26
        let scatter = (1 - fade(0, 0.54, t)) * 4
        let density: CGFloat = 0.67 * (dark ? 1.05 : 0.99)

        glow(in: cg, center: CGPoint(x: 192, y: 101), width: 150, height: 92,
             color: CGColor(red: 1, green: 0.76, blue: 0.20, alpha: dark ? 0.18 : 0.25))
        glow(in: cg, center: CGPoint(x: 192, y: 114), width: 42, height: 72,
             color: CGColor(red: 1, green: 0.956, blue: 0.77, alpha: 0.36))
        cg.setFillColor(base)
        guard active else {
            for point in points {
                let r = point.radius
                cg.setAlpha(density * point.opacity)
                cg.fillEllipse(in: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
            }
            return
        }
        glow(in: cg, center: origin, width: 45, height: 45,
             color: hot.copy(alpha: 0.32 * energy) ?? hot)
        let sparkle = CGColor(gray: 1, alpha: 1)
        for point in points {
            let distance = hypot(point.x - origin.x, (point.y - origin.y) * 0.86)
            let heat = near(distance, front, 29) * energy
            let ripple = near(distance, front - 19, 26) * 0.85 * (1 - t)
            let x = point.x + (point.seed - 0.5) * (scatter * 2 + heat * 1.45)
            let y = point.y + (point.seed - 0.52) * scatter + 2.3 * ripple
            let r = point.radius * (1 + 0.34 * heat)
            cg.setFillColor(heat > 0.26 ? hot : base)
            cg.setAlpha(min(1, density * point.opacity * (1 + 0.65 * heat) + 0.12 * heat))
            cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            if heat > 0.35, point.seed > 0.79 {
                cg.setFillColor(sparkle)
                cg.setAlpha(heat * 0.64)
                let spark = 0.5 + heat
                cg.fillEllipse(in: CGRect(x: x - spark, y: y - spark, width: 2 * spark, height: 2 * spark))
            }
        }
    }

    private static func glow(in cg: CGContext, center: CGPoint, width: CGFloat, height: CGFloat, color: CGColor) {
        guard let clear = color.copy(alpha: 0),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [color, clear] as CFArray, locations: [0, 1]) else { return }
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.scaleBy(x: width, y: height)
        cg.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        cg.restoreGState()
    }
}
