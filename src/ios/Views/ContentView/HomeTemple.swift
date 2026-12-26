import SwiftUI

/// Stay in viewport coordinates even when the first pinned row scrolls away.
/// A simultaneous tap observes the scroll view without becoming a hit-test layer.
struct HomeTempleScene: ViewModifier {
    static let headroom: CGFloat = 96
    private static let duration: TimeInterval = 1.65

    let visible: Bool
    let topInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var wave: TempleWave?

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                guard visible, !reduceMotion, phase == .active, wave == nil else { return }
                wave = TempleWave(origin: tap.location, duration: Self.duration)
            })
            .background {
                if visible {
                    HomeTemplePlate(topInset: topInset)
                        .equatable()
                        .modifier(TempleRefraction(wave: wave))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .task(id: wave?.start) {
                guard let current = wave else { return }
                do {
                    try await Task.sleep(for: .seconds(current.duration))
                    if wave?.start == current.start { wave = nil }
                } catch { return }
            }
            .onChange(of: visible) { if !$0 { wave = nil } }
            .onChange(of: reduceMotion) { if $0 { wave = nil } }
            .onChange(of: phase) { if $0 != .active { wave = nil } }
            .onDisappear { wave = nil }
    }
}

private struct TempleWave {
    let start = Date()
    let origin: CGPoint
    let duration: TimeInterval
}

/// The static canvas is the only input to the shader. No scroll content,
/// text, live avatars or interactive glass is rasterized by this effect.
private struct TempleRefraction: ViewModifier {
    let wave: TempleWave?

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let origin = wave?.origin ?? .zero
            let reach = hypot(max(origin.x, size.width - origin.x),
                              max(origin.y, size.height - origin.y))
            TimelineView(.animation(paused: wave == nil)) { clock in
                let t = wave.map { min(1, max(0, clock.date.timeIntervalSince($0.start) / $0.duration)) } ?? 1
                if #available(iOS 17.0, *) {
                    // These are uniform across the entire viewport for this frame.
                    let front = (Double(reach) + 140) * (1 - pow(1 - t, 1.45)) - 28
                    let attack = min(1, t / 0.06)
                    content.layerEffect(
                        ShaderLibrary.psycheTempleWave(
                            .float2(origin), .float(Float(front)), .float(Float(attack)), .float(Float(t * 9))
                        ),
                        maxSampleOffset: CGSize(width: 9, height: 9),
                        isEnabled: wave != nil
                    )
                } else {
                    // Older devices can brighten the moving band without re-sampling the grid.
                    content.overlay {
                        if wave != nil {
                            let radius = CGFloat(t) * (reach + 80)
                            Circle()
                                .stroke(Color.white, lineWidth: 52)
                                .frame(width: radius * 2, height: radius * 2)
                                .position(origin)
                                .opacity(0.52 * sin(.pi * t))
                                .mask(content)
                        }
                    }
                }
            }
        }
    }
}

/// Sample in display points, with denser rows on the long doorway and shafts.
/// The pediment keeps its own proportions and clears the entire top fade.
private struct HomeTemplePlate: View, Equatable {
    let topInset: CGFloat
    @Environment(\.colorScheme) private var scheme

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.topInset == rhs.topInset }

    var body: some View {
        let dark = scheme == .dark
        let top = topInset
        Canvas(rendersAsynchronously: true) { context, size in
            context.withCGContext { cg in
                HomeTempleField.draw(in: cg, size: size, topInset: top, dark: dark)
            }
        }
    }
}

private enum HomeTempleField {
    static func draw(in cg: CGContext, size: CGSize, topInset: CGFloat, dark: Bool) {
        let width = size.width
        let height = size.height - topInset - HomeDockMetrics.pillHeight - 38
        guard width > 0, height > 0 else { return }
        let scale = width / 320
        let roof = min(height * 0.34, min(94, width * 0.225))
        let base = min(height * 0.17, 62)
        let step = max(2.75, sqrt(width * height / 30_000))
        let rows = Int(height / step)
        let columns = Int(ceil(width / (2 * step)))
        let ink = dark ? CGColor(red: 1, green: 0.83, blue: 0.41, alpha: 1)
                       : CGColor(red: 0.76, green: 0.54, blue: 0.09, alpha: 1)
        cg.setFillColor(ink)
        for row in 0...rows {
            let y = CGFloat(row) * step
            let sampleY: CGFloat
            if y < roof {
                sampleY = 11 + 69 * y / roof
            } else if y < height - base {
                sampleY = 80 + 53 * (y - roof) / (height - base - roof)
            } else {
                sampleY = 133 + 25 * (y - height + base) / base
            }
            // Give the list its own quiet contrast even on a very tall screen.
            let quiet = fade(roof * 0.8, roof + 112, y)
            let density = (dark ? 0.72 : 0.61) * (1 - 0.78 * quiet)
            for column in -columns...columns {
                let x = CGFloat(column) * step
                let u = abs(x / scale)
                let edge = 1 - fade(139, 161, u)
                let weight = relief(u, sampleY, column) * edge
                var seed = (row + 1) * 104729 + (column + columns + 1) * 7919
                func random() -> CGFloat {
                    seed = seed * 16807 % 2147483647
                    return CGFloat(seed - 1) / 2147483646
                }
                let alpha: CGFloat
                if weight > 0.06, random() < 0.62 + weight * 0.63 {
                    alpha = weight * (0.70 + 0.30 * random())
                } else if random() < 0.064 * edge {
                    alpha = 0.07 + 0.21 * random()
                } else {
                    continue
                }
                let jitter: CGFloat = weight > 0.06 ? 0.45 : 2.4
                let px = width / 2 + x + (random() - 0.5) * jitter
                let py = topInset + y + (random() - 0.5) * jitter
                let r = (0.38 + 0.55 * sqrt(weight) + random() * 0.14) * min(1.8, step / 2.65)
                cg.setAlpha(density * alpha)
                cg.fillEllipse(in: CGRect(x: px - r, y: py - r, width: 2 * r, height: 2 * r))
            }
        }
    }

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
}
