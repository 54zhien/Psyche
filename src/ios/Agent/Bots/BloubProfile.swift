import Foundation

/// Port of Bloub's engine/shapes, contour, face and expressions. Coordinates
/// use a body radius of one. Shape tables are built once, independent of size.
enum BloubProfile {
    enum Kind: Int, CaseIterable { case butterfly, cloud, pebble, ghost, petal }
    struct Identity: Equatable {
        let kind: Kind
        let color: Int
        let expression: Int
    }
    struct Curve {
        let start, first, second, end: CGPoint
    }
    struct Face {
        let left, right: CGRect
        let offset: CGPoint
        let roll: Double
    }

    static func identity(_ name: String) -> Identity {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
        if key.isEmpty || key == "psyche" || key == "普绪克" || key == "ψυχή" {
            return Identity(kind: .butterfly, color: 0, expression: 0)
        }
        let seed = key.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
        let mixed = (seed ^ (seed >> 16)) &* 0x9e3779b9
        return Identity(kind: Kind.allCases[Int(mixed % UInt32(Kind.allCases.count))],
                        color: Int((mixed >> 8) % 12), expression: Int((mixed >> 16) % 5))
    }

    static func face(_ expression: Int) -> Face {
        func eyes(_ split: Double, _ w: CGFloat, _ h: CGFloat, _ x: CGFloat, _ y: CGFloat,
                  _ roll: Double, rightWidth: CGFloat? = nil, rightHeight: CGFloat? = nil) -> Face {
            let dx = CGFloat(sin(split * .pi / 180))
            let rw = rightWidth ?? w, rh = rightHeight ?? h
            return Face(left: CGRect(x: -dx - w / 2, y: -h / 2, width: w, height: h),
                        right: CGRect(x: dx - rw / 2, y: -rh / 2, width: rw, height: rh),
                        offset: CGPoint(x: x, y: y), roll: roll)
        }
        switch expression {
        case 1: return eyes(16.5, 0.24, 0.46, 0.1, -0.04, -12, rightWidth: 0.2, rightHeight: 0.38)
        case 2: return eyes(15.46, 0.186, 0.412, -0.08, 0.02, 6)
        case 3: return eyes(16, 0.21, 0.44, 0.04, 0.02, -4, rightWidth: 0.27, rightHeight: 0.11)
        case 4: return eyes(17, 0.26, 0.26, 0, 0.02, 0)
        default: return eyes(16, 0.21, 0.44, 0.02, 0, -4)
        }
    }

    static func curves(_ kind: Kind) -> [Curve] {
        typealias Disk = (x: CGFloat, y: CGFloat, r: CGFloat)
        let disks: [Disk]
        switch kind {
        case .butterfly:
            disks = [(-0.49, -0.34, 0.51), (0.49, -0.34, 0.51), (-0.38, 0.42, 0.41),
                     (0.38, 0.42, 0.41), (0, 0, 0.54)]
        case .cloud:
            disks = [(-0.44, 0.2, 0.54), (0.46, 0.2, 0.5), (0.02, 0.3, 0.6),
                     (-0.24, -0.3, 0.48), (0.3, -0.24, 0.44)]
        case .ghost:
            disks = [(0, -0.12, 0.8), (-0.54, 0.66, 0.27), (0, 0.66, 0.27), (0.54, 0.66, 0.27)]
        case .pebble, .petal: disks = []
        }

        let count = 64
        var points: [CGPoint] = []
        for i in 0..<count {
            let a = CGFloat(i) * 2 * .pi / CGFloat(count)
            let dx = cos(a), dy = sin(a)
            var radius: CGFloat = 0
            for disk in disks {
                let b = dx * disk.x + dy * disk.y
                let disc = b * b - (disk.x * disk.x + disk.y * disk.y - disk.r * disk.r)
                if disc >= 0 { radius = max(radius, b + sqrt(disc)) }
            }
            switch kind {
            case .pebble: radius = 1 + 0.075 * cos(2 * a + 0.5) + 0.035 * cos(3 * a + 2.1)
            case .petal: radius = 0.88 - 0.09 * sin(5 * a)
            case .ghost:
                let edge = dy < 0 ? -0.12 / dy : 0.62 / dy
                radius = max(radius, min(0.8 / abs(dx), edge))
            default: break
            }
            points.append(CGPoint(x: radius * dx, y: radius * dy))
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        let minX = xs.min() ?? -1, maxX = xs.max() ?? 1
        let minY = ys.min() ?? -1, maxY = ys.max() ?? 1
        let scale = 1.98 / max(maxX - minX, maxY - minY)
        let p = points.map { CGPoint(x: ($0.x - (minX + maxX) / 2) * scale,
                                     y: ($0.y - (minY + maxY) / 2) * scale) }
        return (0..<count).map { i in
            let a = p[(i + count - 1) % count], b = p[i], c = p[(i + 1) % count], d = p[(i + 2) % count]
            return Curve(start: b,
                         first: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                         second: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6), end: c)
        }
    }
}
