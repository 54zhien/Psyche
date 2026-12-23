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

    private mutating func add(_ ink: Int, _ segments: Segment...) {
        shapes.append(Shape(color: ink, segments: segments))
    }

    private mutating func oval(_ ink: Int, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
        let origin = CGPoint(x: x - rx, y: y - ry)
        let size = CGSize(width: rx + rx, height: ry + ry)
        add(ink, .oval(CGRect(origin: origin, size: size)))
    }

    private static let curls: [[Segment]] = BloubProfile.Kind.allCases.map(makeCurls)

    private static func makeCurls(_ kind: BloubProfile.Kind) -> [Segment] {
        func project(_ point: CGPoint) -> CGPoint {
            let x: CGFloat = point.x * 44 + 50
            let y: CGFloat = point.y * 40 + 49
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
        let kind = identity.kind
        let palette = [
            (0x443273, 0x7254AC, 0x9D7BD2, 0xFFD5B0, 0xEF987C),
            (0xA94E21, 0xEB892B, 0xFFC551, 0xF6B880, 0xD87C55),
            (0x123E55, 0x237287, 0x55A6AE, 0xE89E72, 0xBF624C),
            (0x5A2838, 0x9E393C, 0xDE5950, 0xBB714F, 0x904031),
            (0x123B68, 0x267EAB, 0x52B6C7, 0xF5B685, 0xCE7653)
        ][kind.rawValue]
        let (baseDark, baseHair, baseLight, skin, blush) = palette
        let (dark, hair, light) = [
            (baseDark, baseHair, baseLight), (0x642039, 0xBC4661, 0xEB8592),
            (0x203F72, 0x4072B8, 0x79ACDE), (0x164041, 0x217D74, 0x5DC1A0),
            (0x4B224B, 0x994B93, 0xDA7FBC), (0x31265D, 0x5A48AE, 0xA187E8),
            (0x67301D, 0xAD532B, 0xE88A4A), (0x38425A, 0x717E9B, 0xB6BCD4)
        ][identity.variation]
        let gold = 0xFFCB55, glint = 0xFFF2A7, bronze = 0xBC6A23
        let cloth = identity.variation == 0 ? hair : baseHair
        let gem = identity.variation == 0 ? light : cloth
        shapes.append(Shape(color: dark, segments: Self.curls[kind.rawValue]))
        switch kind {
        case .psyche:
            for x: CGFloat in [17, 83] {
                oval(dark, x, 70, 12, 14)
                oval(hair, x, 71, 8, 9)
                oval(dark, x, 73, 4, 5)
            }
        case .apollo:
            for i in -3...3 {
                let t = CGFloat(i) * 0.39
                let x: CGFloat = sin(t), y: CGFloat = -cos(t)
                let cx: CGFloat = 50 + 37 * x, cy: CGFloat = 52 + 37 * y
                let dx: CGFloat = 7 * y, dy: CGFloat = 7 * x
                let tip = Segment.line(50 + 50 * x, 52 + 50 * y)
                add(gold, .move(cx + dx, cy - dy), tip, .line(cx - dx, cy + dy))
            }
        case .artemis:
            oval(dark, 50, 16, 22, 16)
            oval(hair, 48, 14, 17, 12)
            add(light, .move(35, 14), .quad(40, 2, 56, 5), .quad(43, 7, 35, 14))
            oval(gold, 50, 23, 22, 5)
        case .athena:
            add(hair, .move(21, 34), .cubic(23, -6, 84, -13, 93, 35),
                .quad(79, 19, 61, 24), .line(52, 35))
            add(light, .move(23, 27), .cubic(33, -8, 79, -5, 92, 28),
                .quad(57, -3, 23, 27))
        case .poseidon: break
        }

        // A folded chiton, pinned over one shoulder.
        add(0xFFFAE6, .move(17, 88), .quad(20, 74, 50, 74), .quad(80, 74, 83, 88),
            .quad(50, 108, 17, 88))
        add(cloth, .move(21, 81), .quad(37, 92, 70, 94), .quad(43, 105, 17, 88))
        add(gold, .move(24, 79), .quad(42, 91, 70, 94), .quad(46, 95, 21, 82))
        oval(bronze, 27, 85, 5, 5)
        oval(gold, 27, 84, 4.3, 4.3)
        oval(glint, 26, 83, 1.7, 1.7)

        for x: CGFloat in [19, 81] {
            oval(skin, x, 55, 7, 9)
            oval(blush, x, 56, 3.7, 4)
            if kind == .psyche || kind == .artemis { oval(gold, x, 65, 3, 4.8) }
        }
        add(skin, .move(20, 46), .cubic(20, 10, 80, 10, 80, 46), .line(79, 58),
            .cubic(78, 88, 22, 88, 21, 58))
        oval(blush, 31, 63, 5, 2.6)
        oval(blush, 69, 63, 5, 2.6)
        add(blush, .move(50, 57), .line(53, 63), .quad(52, 65, 48, 63))

        switch kind {
        case .psyche, .artemis:
            add(hair, .move(14, 52), .cubic(3, 4, 93, -6, 87, 51),
                .quad(63, 47, 50, 30), .quad(35, 49, 14, 52))
            add(dark, .move(15, 54), .quad(47, 47, 50, 28), .quad(60, 47, 85, 53),
                .quad(67, 53, 50, 36), .quad(35, 52, 15, 54))
            add(light, .move(20, 40), .quad(26, 20, 47, 20), .quad(29, 28, 20, 40))
            add(light, .move(80, 40), .quad(74, 20, 53, 20), .quad(71, 28, 80, 40))
            add(gold, .move(15, 39), .quad(51, 7, 85, 39), .quad(50, 15, 15, 39))
            if kind == .psyche {
                for sign: CGFloat in [-1, 1] {
                    for i in 0..<3 {
                        let x: CGFloat = 50 + sign * (35 - CGFloat(i) * 5)
                        let y: CGFloat = 44 - CGFloat(i) * 8
                        let outer = Segment.quad(x + sign * 2, y - 11, x + sign * 11, y - 14)
                        let inner = Segment.quad(x - sign * 8, y - 1, x - sign * 10, y - 8)
                        add(i == 1 ? glint : gold, .move(x, y), outer, .quad(x + sign * 10, y - 4, x, y))
                        add(gold, .move(x, y), inner, .quad(x, y - 7, x, y))
                    }
                }
                add(gold, .move(50, 14), .line(58, 24), .line(50, 36), .line(42, 24))
                add(gem, .move(50, 19), .line(54, 24), .line(50, 31), .line(46, 24))
            } else {
                add(glint, .move(36, 15), .cubic(31, 43, 69, 43, 64, 15),
                    .cubic(60, 32, 40, 32, 36, 15))
                oval(gold, 50, 19, 3.7, 3.7)
            }
        case .apollo:
            for i in -3...3 {
                let x = 50 + 10 * CGFloat(i), y = 24 + CGFloat(i*i) * 1.6
                oval(hair, x, y, 10, 11)
                oval(light, x - 1, y - 2, 7.8, 7)
                oval(hair, x + 2, y + 1, 4.2, 4)
            }
            add(glint, .move(15, 40), .quad(50, 13, 85, 40), .quad(50, 23, 15, 40))
            oval(bronze, 50, 25, 8, 8)
            oval(gold, 50, 24, 6.5, 6.5)
            oval(glint, 49, 22, 3.8, 3.8)
        case .athena:
            add(bronze, .move(10, 52), .cubic(8, 0, 92, 0, 90, 52), .line(86, 76),
                .line(74, 82), .line(79, 45), .quad(63, 37, 50, 51), .quad(37, 37, 21, 45),
                .line(26, 82), .line(14, 76))
            add(gold, .move(11, 45), .cubic(12, 4, 88, 4, 89, 45), .quad(70, 25, 50, 46),
                .quad(30, 25, 11, 45))
            add(glint, .move(17, 33), .quad(28, 17, 48, 17), .quad(27, 23, 17, 33))
            add(bronze, .move(50, 15), .line(56, 33), .line(50, 42), .line(44, 33))
            oval(gem, 50, 32, 3.6, 4.4)
            for x: CGFloat in [17, 83] { oval(gold, x, 53, 3.5, 4) }
        case .poseidon:
            add(hair, .move(12, 48), .cubic(8, 1, 92, 1, 88, 48), .quad(67, 49, 50, 33),
                .quad(33, 49, 12, 48))
            add(light, .move(14, 43), .quad(27, 33, 42, 36), .quad(31, 45, 14, 43))
            add(gold, .move(22, 16), .line(39, 26), .line(50, 4), .line(61, 26),
                .line(78, 16), .line(73, 38), .quad(50, 28, 27, 38))
            add(gem, .move(50, 16), .line(55, 25), .line(50, 31), .line(45, 25))
            add(hair, .move(19, 57), .quad(27, 72, 42, 66), .quad(50, 79, 58, 66),
                .quad(73, 72, 81, 57), .quad(83, 82, 65, 82), .quad(63, 91, 50, 94),
                .quad(37, 91, 35, 82), .quad(17, 82, 19, 57))
            add(light, .move(31, 72), .quad(35, 82, 46, 82), .quad(39, 79, 31, 72))
            add(light, .move(69, 72), .quad(65, 82, 54, 82), .quad(61, 79, 69, 72))
        }
        add(dark, .move(30, 47), .quad(35, 41, 42, 46), .quad(35, 45, 30, 47))
        add(dark, .move(70, 47), .quad(65, 41, 58, 46), .quad(65, 45, 70, 47))
    }
}
