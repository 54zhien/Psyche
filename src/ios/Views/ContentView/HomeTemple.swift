import SwiftUI
import MetalKit

/// Resolve the heading in the background's coordinates. Dynamic Type, paging
/// and scrolling all change the boundary without changing the temple geometry.
struct HomeTempleHeaderBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct HomeTempleScene: ViewModifier {
    static let headroom: CGFloat = 44

    let visible: Bool
    let topInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @State private var impulses: [TempleImpulse] = []

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                guard visible, !reduceMotion, phase == .active else { return }
                let now = CACurrentMediaTime()
                let impulse = TempleImpulse(origin: tap.location, start: now, phase: .random(in: 0...6.2832))
                impulses = Array(impulses.filter { $0.isLive(at: now) }.suffix(7)) + [impulse]
            })
            .backgroundPreferenceValue(HomeTempleHeaderBounds.self) { heading in
                if visible {
                    GeometryReader { proxy in
                        TempleParticleSurface(
                            topInset: topInset,
                            blurStart: heading.map { proxy[$0].minY } ?? 0,
                            dark: scheme == .dark,
                            impulses: impulses
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: visible) { if !$0 { impulses = [] } }
            .onChange(of: reduceMotion) { if $0 { impulses = [] } }
            .onChange(of: phase) { if $0 != .active { impulses = [] } }
            .onDisappear { impulses = [] }
    }
}

private struct TempleImpulse: Equatable {
    let origin: CGPoint
    let start: CFTimeInterval
    let phase: Float

    func isLive(at now: CFTimeInterval) -> Bool { now - start < 1 }
}

private struct TempleParticleSurface: UIViewRepresentable, Equatable {
    let topInset: CGFloat
    let blurStart: CGFloat
    let dark: Bool
    let impulses: [TempleImpulse]

    func makeUIView(context: Context) -> TempleParticleView {
        let view = TempleParticleView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.configure()
        return view
    }

    func updateUIView(_ view: TempleParticleView, context: Context) {
        view.update(self)
    }

    static func dismantleUIView(_ view: TempleParticleView, coordinator: ()) {
        view.isPaused = true
    }
}

/// The GPU moves individual dots. The roster, glass controls and portraits
/// remain native views, and the display link sleeps between taps.
private final class TempleParticleView: MTKView {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var surface: TempleParticleSurface?
    private var vertices: MTLBuffer?
    private var count = 0
    private var plateSize = CGSize.zero

    func configure() {
        isOpaque = false
        backgroundColor = .clear
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        isUserInteractionEnabled = false
        isPaused = true
        enableSetNeedsDisplay = true
        preferredFramesPerSecond = 60
        guard let device, let library = device.makeDefaultLibrary() else { return }
        queue = device.makeCommandQueue()
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "psycheTempleParticles")
        descriptor.fragmentFunction = library.makeFunction(name: "psycheTempleDot")
        descriptor.inputPrimitiveTopology = .point
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = colorPixelFormat
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    func update(_ next: TempleParticleSurface) {
        guard surface != next else { return }
        if surface?.topInset != next.topInset { plateSize = .zero }
        surface = next
        let animate = next.impulses.last?.isLive(at: CACurrentMediaTime()) == true
        if animate && pipeline != nil {
            enableSetNeedsDisplay = false
            isPaused = false
        } else {
            pauseDrawing()
            setNeedsDisplay()
        }
    }

    private func pauseDrawing() {
        if !isPaused { isPaused = true }
        if !enableSetNeedsDisplay { enableSetNeedsDisplay = true }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if plateSize != bounds.size && isPaused { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        let now = CACurrentMediaTime()
        guard let surface else { return }
        let taps = surface.impulses.filter { $0.isLive(at: now) }
        if taps.isEmpty { pauseDrawing() }

        let size = bounds.size
        guard let device, let pipeline, size.width > 0, size.height > 0 else { return }
        if plateSize != size {
            let points = HomeTempleField.points(width: size.width, topInset: surface.topInset)
            count = points.count
            vertices = points.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
            }
            plateSize = size
        }
        guard let vertices, let command = queue?.makeCommandBuffer(),
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

        let ink = surface.dark ? SIMD3<Float>(1, 0.83, 0.41) : SIMD3<Float>(0.76, 0.54, 0.09)
        var frameData = [
            SIMD4<Float>(Float(size.width), Float(size.height),
                         Float(drawableSize.width / size.width), Float(surface.blurStart)),
            SIMD4<Float>(ink, Float(taps.count))
        ]
        for tap in taps {
            frameData.append(SIMD4<Float>(Float(tap.origin.x), Float(tap.origin.y),
                                          Float(now - tap.start), tap.phase))
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        frameData.withUnsafeBytes { bytes in
            encoder.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

private enum HomeTempleField {
    /// Model coordinates share a single zoom factor. Crop the two wings at
    /// the viewport edges, leaving the full apex below the navigation fade.
    static func points(width: CGFloat, topInset: CGFloat) -> [SIMD4<Float>] {
        let scale = min(width / 196, max(2.6, width / 290))
        let step = max(2.75, width / 184)
        let rows = Int(ceil(148 * scale / step))
        let columns = Int(ceil((width / 2 + 22) / step))
        var points: [SIMD4<Float>] = []
        points.reserveCapacity(rows * columns)
        for row in 0...rows {
            let y = CGFloat(row) * step
            let sampleY = 12 + y / scale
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
                points.append(SIMD4<Float>(Float(px), Float(py), Float(r), Float(alpha)))
            }
        }
        return points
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
