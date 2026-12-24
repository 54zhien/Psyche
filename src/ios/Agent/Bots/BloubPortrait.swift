import UIKit
import JavaScriptCore

/// All JS values stay on the same serial queue. Each live portrait owns its
/// own engine clock and transition history. Web views and network are unused.
final class BloubEngine: @unchecked Sendable {
    static let queue = DispatchQueue(label: "psyche.bloub.frames", qos: .userInitiated)
    private static let factory: JSValue = {
        let context = JSContext()!
        context.evaluateScript(BloubFlatCore.script)
        return context.objectForKeyedSubscript("PsycheFlat").objectForKeyedSubscript("create")
    }()
    private var sample: JSValue?
    private let decoder = JSONDecoder()
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var renderer: UIGraphicsImageRenderer?
    private var rendererScale: CGFloat = 0
    private var rendererSize: CGFloat = 0

    struct Still: Equatable {
        let style: BloubStyle
        let face: BloubActivity
        private let key: String

        init(_ style: BloubStyle, _ face: BloubActivity) {
            self.style = style
            self.face = face
            key = "\(style.shape.rawValue):\(style.expression.rawValue):\(face.rawValue):\(style.ink):\(style.paper):\(style.size):\(style.scale):\(style.border):\(style.width)"
        }

        var cached: UIImage? { BloubEngine.cache.object(forKey: key as NSString) }

        /// Export must draw a complete frame immediately. Normal scrolling
        /// always uses load() so JS and rasterization stay off the main thread.
        func snapshot() -> UIImage {
            cached ?? BloubEngine.queue.sync { renderIfNeeded() }
        }

        func load() async -> UIImage {
            if let cached { return cached }
            return await withCheckedContinuation { continuation in
                BloubEngine.queue.async {
                    continuation.resume(returning: self.renderIfNeeded())
                }
            }
        }

        private func renderIfNeeded() -> UIImage {
            // A second cell may already have requested the same face.
            if let cached { return cached }
            let image = BloubEngine().render(style, face, time: -1)
            if let cg = image.cgImage {
                BloubEngine.cache.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
            }
            return image
        }
    }

    func render(_ style: BloubStyle, _ face: BloubActivity, time: Double) -> UIImage {
        let args = [style.shape.rawValue, style.expression.rawValue, face.rawValue]
        if sample == nil { sample = Self.factory.call(withArguments: args) }
        guard let json = sample?.call(withArguments: [time, args[0], args[1], args[2]])?.toString(),
              let frame = try? decoder.decode(BloubFrame.self, from: Data(json.utf8)) else {
            assertionFailure("Invalid Bloub Flat frame")
            return UIImage()
        }
        if renderer == nil || rendererSize != style.size || rendererScale != style.scale {
            let format = UIGraphicsImageRendererFormat()
            format.scale = style.scale
            renderer = UIGraphicsImageRenderer(size: CGSize(width: style.size, height: style.size), format: format)
            rendererScale = style.scale
            rendererSize = style.size
        }
        return renderer?.image { frame.draw(in: $0.cgContext, style: style) } ?? UIImage()
    }
}

struct BloubFrame: Decodable {
    struct Circle: Decodable {
        let x, y, r: CGFloat
        var rect: CGRect { CGRect(x: x-r, y: y-r, width: r*2, height: r*2) }
    }
    struct Eye: Decodable {
        let coefficients: [CGFloat]
        let w, h, alpha: CGFloat
    }
    struct Dot: Decodable {
        let x, y, r, opacity: CGFloat
        let depth, rot: CGFloat?
        let polygon: [CGFloat]?
        let color: String?
    }
    struct Arc: Decodable {
        struct Gradient: Decodable {
            let x1, y1, x2, y2: CGFloat
            let stops: [String]
        }
        let front, back: [[CGFloat]]
        let width, opacity: CGFloat
        let grad: Gradient
    }

    let body: [CGFloat]
    let bodyAlpha: CGFloat
    let eyes: [Eye]
    let dots: [Dot]
    let dotsBehind: Bool
    let notch, notif: Circle?
    let arcs: [Arc]

    private func path(_ coords: [CGFloat], curved: Bool) -> CGPath {
        let path = CGMutablePath()
        guard coords.count >= 2 else { return path }
        path.move(to: CGPoint(x: coords[0], y: coords[1]))
        let n = curved ? 6 : 2
        for i in stride(from: 2, through: coords.count-n, by: n) {
            let end = CGPoint(x: coords[i+n-2], y: coords[i+n-1])
            if curved {
                path.addCurve(to: end, control1: CGPoint(x: coords[i], y: coords[i+1]),
                              control2: CGPoint(x: coords[i+2], y: coords[i+3]))
            } else { path.addLine(to: end) }
        }
        path.closeSubpath()
        return path
    }

    func draw(in c: CGContext, style: BloubStyle) {
        let scale = style.size / 316
        c.translateBy(x: style.size/2, y: style.size/2)
        c.scaleBy(x: scale, y: scale)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        func drawArcs(front: Bool) {
            for arc in arcs {
                let g = arc.grad
                let segments = front ? arc.front : arc.back
                guard !segments.isEmpty, arc.width > 0, let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                    colors: g.stops.map { BloubStyle.color($0).cgColor } as CFArray, locations: nil) else { continue }
                c.saveGState()
                c.setAlpha(arc.opacity)
                c.setLineWidth(arc.width)
                for a in segments {
                    if a.count == 2 { c.move(to: CGPoint(x: a[0], y: a[1])) }
                    if a.count == 6 {
                        c.addCurve(to: CGPoint(x: a[4], y: a[5]), control1: CGPoint(x: a[0], y: a[1]),
                                   control2: CGPoint(x: a[2], y: a[3]))
                    }
                }
                c.replacePathWithStrokedPath()
                c.clip()
                c.drawLinearGradient(gradient, start: CGPoint(x: g.x1, y: g.y1), end: CGPoint(x: g.x2, y: g.y2),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                c.restoreGState()
            }
        }
        func drawDots() {
            for dot in dots {
                c.saveGState()
                c.setAlpha(dot.opacity)
                c.translateBy(x: dot.x, y: dot.y)
                if let depth = dot.depth {
                    c.setFillColor(style.paper.cgColor)
                    c.fillEllipse(in: CGRect(x: -dot.r, y: -dot.r, width: dot.r*2, height: dot.r*2))
                    c.setAlpha(dot.opacity * depth)
                }
                c.setFillColor((dot.color.map(BloubStyle.color) ?? style.ink).cgColor)
                if let polygon = dot.polygon {
                    c.rotate(by: (dot.rot ?? 0) * .pi / 180)
                    c.scaleBy(x: 100, y: 100)
                    c.addPath(path(polygon, curved: false))
                    c.fillPath()
                } else {
                    c.fillEllipse(in: CGRect(x: -dot.r, y: -dot.r, width: dot.r*2, height: dot.r*2))
                }
                c.restoreGState()
            }
        }
        drawArcs(front: false)
        if dotsBehind { drawDots() }
        if bodyAlpha > 0 {
            let outline = path(body, curved: true)
            c.saveGState()
            c.setAlpha(bodyAlpha)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            if style.width > 0 {
                c.setStrokeColor(style.border.cgColor)
                c.setLineWidth(style.width * 2 / scale)
                c.addPath(outline)
                c.strokePath()
            }
            c.addPath(outline)
            c.clip()
            c.setFillColor(style.ink.cgColor)
            c.fill(CGRect(x: -158, y: -158, width: 316, height: 316))
            c.setFillColor(style.paper.cgColor)
            for eye in eyes where eye.alpha > 0 {
                let a = eye.coefficients
                c.saveGState()
                c.setAlpha(eye.alpha)
                c.concatenate(CGAffineTransform(a: a[0], b: a[1], c: a[2], d: a[3], tx: a[4], ty: a[5]))
                let rect = CGRect(x: -eye.w/2, y: -eye.h/2, width: eye.w, height: eye.h)
                let radius = min(eye.w, eye.h)/2
                c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                c.fillPath()
                c.restoreGState()
            }
            if let notch { c.fillEllipse(in: notch.rect) }
            c.endTransparencyLayer()
            c.restoreGState()
        }
        if !dotsBehind { drawDots() }
        if let notif {
            c.setFillColor(BloubStyle.color("#2496E8").cgColor)
            c.fillEllipse(in: notif.rect)
        }
        drawArcs(front: true)
    }
}
