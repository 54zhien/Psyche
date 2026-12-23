import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Native adaptation of meowsora/bloub at 83cfdbc8 (see Bloub-LICENSE.txt).
/// The radial contour defines the curls. Eye spacing follows Bloub's facial projection.
enum BloubProfile {
    enum Kind: Int, CaseIterable { case psyche, apollo, artemis, athena, poseidon }
    struct Identity: Hashable {
        let kind: Kind
        let variation: Int
    }
    struct Curve {
        let start, first, second, end: CGPoint
    }
    static func identity(_ name: String) -> Identity {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
        let kind: Kind
        switch key {
        case "", "psyche", "普绪克", "普赛克", "ψυχή": kind = .psyche
        case "apollo", "阿波罗", "απόλλων": kind = .apollo
        case "artemis", "阿耳忒弥斯", "阿尔忒弥斯", "άρτεμις": kind = .artemis
        case "athena", "雅典娜", "αθηνά": kind = .athena
        case "poseidon", "波塞冬", "波塞顿", "ποσειδών": kind = .poseidon
        default:
            let seed = key.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
            let mixed = (seed ^ (seed >> 16)) &* 0x9e3779b9
            return Identity(kind: Kind.allCases[Int(mixed % UInt32(Kind.allCases.count))],
                            variation: Int((mixed >> 8) % 8))
        }
        return Identity(kind: kind, variation: 0)
    }

    static func eyes(_ identity: Identity, _ activity: BloubActivity) -> [CGRect] {
        let split: Double = [16.0, 16.5, 15.46, 16.0, 17.0][identity.kind.rawValue]
        let dx: CGFloat = CGFloat(sin(split * Double.pi / 180)) * 46
        let centerX: CGFloat = activity == .thinking ? 52 : (activity == .comet ? 48.2 : 50)
        let centerY: CGFloat = activity == .thinking ? 53 : 55
        let wide = activity == .wide || activity == .exclaim || activity == .alert
        let open = wide ? CGSize(width: 8.8, height: 13.4) : CGSize(width: 7.4, height: 10.8)
        let closed = CGSize(width: 9, height: 2.5)
        func eye(at x: CGFloat, shut: Bool) -> CGRect {
            let size = shut ? closed : open
            let left: CGFloat = x - size.width * 0.5
            let top: CGFloat = centerY - size.height * 0.5
            return CGRect(origin: CGPoint(x: left, y: top), size: size)
        }
        return [
            eye(at: centerX - dx, shut: activity == .sleep),
            eye(at: centerX + dx, shut: activity == .sleep || activity == .wink)
        ]
    }

    static func curves(_ kind: Kind) -> [Curve] {
        typealias Disk = (x: CGFloat, y: CGFloat, r: CGFloat)
        var disks: [Disk] = [(0, 0, 0.84)]
        let waves = [10, 12, 7, 8, 11][kind.rawValue]
        for i in 0..<waves {
            let angle = CGFloat(i) * 2 * .pi / CGFloat(waves)
            disks.append((0.71 * cos(angle), 0.71 * sin(angle), i.isMultiple(of: 2) ? 0.315 : 0.28))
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

/// Bloub state cycle with the upstream duration and entry timings in seconds.
enum BloubActivity: Int, CaseIterable {
    case idle, thinking, wink, wide, alert, notify, exclaim, sleep
    case egg, hexagon, play, orbit, burst, comet, swirl

    var duration: Double {
        [2.4, 2.6, 1.6, 1.8, 2.4, 2.2, 2, 2.4, 1.8, 1.6, 2, 3.4, 2.6, 2.4, 1.3][rawValue]
    }

    var morph: Double {
        [0.45, 0.4, 0.3, 0.55, 0.45, 0.5, 0.45, 0.5, 0.4, 0.4, 0.5, 0.6, 0.4, 0.45, 0.3][rawValue]
    }

    var blinkIn: Bool {
        switch self {
        case .idle, .alert, .exclaim, .sleep, .orbit, .burst, .comet: return false
        default: return true
        }
    }
}
