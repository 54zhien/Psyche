import UIKit

extension BloubPortrait.Shape {
    var path: CGPath {
        let path = CGMutablePath()
        for segment in segments {
            switch segment {
            case let .move(x, y): path.move(to: CGPoint(x: x, y: y))
            case let .line(x, y): path.addLine(to: CGPoint(x: x, y: y))
            case let .quad(x, y, a, b):
                path.addQuadCurve(to: CGPoint(x: a, y: b), control: CGPoint(x: x, y: y))
            case let .cubic(x, y, a, b, c, d):
                path.addCurve(to: CGPoint(x: c, y: d), control1: CGPoint(x: x, y: y), control2: CGPoint(x: a, y: b))
            case .oval(let rect): path.addEllipse(in: rect)
            }
        }
        path.closeSubpath()
        return path
    }
}

/// Cache the portrait independently of the animated facial features. Export and historical
/// rows draw the same shapes into a complete still, including in SwiftUI ImageRenderer.
struct BloubStyle: Equatable {
    let id: BloubProfile.Identity
    let size, scale: CGFloat
    let border: UIColor
    let width: CGFloat
    var unit: CGFloat { max(1, size - width * 2) / 100 }
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 128
        return cache
    }()

    static func color(_ rgb: Int) -> CGColor {
        CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func circleBounds(x: CGFloat, y: CGFloat, radius: CGFloat) -> CGRect {
        let origin = CGPoint(x: x - radius, y: y - radius)
        let diameter = radius + radius
        return CGRect(origin: origin, size: CGSize(width: diameter, height: diameter))
    }

    static func highlight(_ rect: CGRect) -> CGRect {
        let origin = CGPoint(x: rect.minX + 1.4, y: rect.minY + 1.6)
        return CGRect(origin: origin, size: CGSize(width: 2.6, height: 2.6))
    }

    static func eye(_ rect: CGRect) -> CGPath {
        let r = min(rect.width, rect.height) / 2
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func mouth(_ activity: BloubActivity) -> CGPath {
        switch activity {
        case .alert, .exclaim, .wide, .thinking, .sleep:
            let r: CGFloat = activity == .thinking || activity == .sleep ? 2 : 3.4
            let box = circleBounds(x: 50, y: 69, radius: r)
            return CGPath(ellipseIn: box, transform: nil)
        default:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 44, y: 68))
            path.addQuadCurve(to: CGPoint(x: 56, y: 68), control: CGPoint(x: 50, y: activity == .play ? 65 : 73))
            path.addQuadCurve(to: CGPoint(x: 44, y: 68), control: CGPoint(x: 50, y: 78))
            path.closeSubpath()
            return path
        }
    }

    func image(face: BloubActivity?) -> UIImage {
        let key = "\(id.kind.rawValue):\(id.variation):\(size):\(scale):\(border):\(width):\(face?.rawValue ?? -1)" as NSString
        if let hit = Self.cache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        let image = renderer.image { output in
            let context = output.cgContext
            context.translateBy(x: width, y: width)
            context.scaleBy(x: unit, y: unit)
            let shapes = BloubPortrait(id).shapes.map { ($0.path, Self.color($0.color)) }
            if width > 0 {
                context.setLineJoin(.round)
                context.setLineWidth(2 * width / unit)
                context.setStrokeColor(border.cgColor)
                for (path, _) in shapes { context.addPath(path) }
                context.strokePath()
            }
            for (path, color) in shapes {
                context.setFillColor(color)
                context.addPath(path)
                context.fillPath()
            }
            if let face {
                for eye in BloubProfile.eyes(id, face) {
                    context.setFillColor(Self.color(0x282038))
                    context.addPath(Self.eye(eye))
                    context.fillPath()
                    if eye.height > 3 {
                        context.setFillColor(UIColor.white.cgColor)
                        context.fillEllipse(in: Self.highlight(eye))
                    }
                }
                context.setFillColor(Self.color(0x572438))
                context.addPath(Self.mouth(face))
                context.fillPath()
            }
        }
        let pixels = Int(size * scale)
        Self.cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }
}
