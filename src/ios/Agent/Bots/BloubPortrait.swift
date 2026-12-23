import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Coordinates are in a 100-point portrait. The eyes and mouth are separate moving layers.
struct BloubPortrait {
    enum Segment {
        case move(CGFloat, CGFloat), line(CGFloat, CGFloat)
        case quad(CGFloat, CGFloat, CGFloat, CGFloat)
        case cubic(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case oval(CGRect)
    }
    struct Shape {
        let color: Int
        let segments: [Segment]
    }
    private(set) var shapes: [Shape] = []

    private static let outlines: [[Segment]] = BloubProfile.Kind.allCases.map(makeOutline)

    private static func makeOutline(_ kind: BloubProfile.Kind) -> [Segment] {
        func project(_ point: CGPoint) -> CGPoint {
            let x: CGFloat = point.x * 49 + 50
            let y: CGFloat = point.y * 49 + 50
            return CGPoint(x: x, y: y)
        }
        let curves = BloubProfile.curves(kind)
        let start = project(curves[0].start)
        var segments: [Segment] = [.move(start.x, start.y)]
        for curve in curves {
            let a = project(curve.first)
            let b = project(curve.second)
            let p = project(curve.end)
            segments.append(.cubic(a.x, a.y, b.x, b.y, p.x, p.y))
        }
        return segments
    }

    init(_ identity: BloubProfile.Identity) {
        let colors = [0x7561EE, 0x449BEE, 0x17B49A, 0xFFA32B, 0xF46179,
                      0x8B5CF6, 0x2FBFA0, 0xF08A24, 0x3ECF8E, 0x3B93F0]
        shapes = [Shape(color: colors[identity.variation], segments: Self.outlines[identity.kind.rawValue])]
    }
}
