import SwiftUI

extension BotAvatarShape: Shape {
    var label: LocalizedStringKey {
        switch self {
        case .circle: "Circle"
        case .roundedSquare: "Rounded square"
        case .hexagon: "Hexagon"
        case .flower: "Flower"
        case .robot: "Robot"
        }
    }

    func path(in rect: CGRect) -> Path {
        let d = min(rect.width, rect.height)
        let r = d / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        switch self {
        case .circle:
            return Circle().path(in: rect)
        case .roundedSquare:
            return RoundedRectangle(cornerRadius: d * 0.26, style: .continuous).path(in: rect)
        case .robot:
            var path = Path()
            path.move(to: CGPoint(x: 0.5, y: 0.04))
            path.addCurve(to: CGPoint(x: 0.56, y: 0.15),
                          control1: CGPoint(x: 0.58, y: 0.04), control2: CGPoint(x: 0.59, y: 0.12))
            path.addLine(to: CGPoint(x: 0.56, y: 0.2))
            path.addLine(to: CGPoint(x: 0.7, y: 0.2))
            path.addQuadCurve(to: CGPoint(x: 0.91, y: 0.41), control: CGPoint(x: 0.91, y: 0.2))
            path.addLine(to: CGPoint(x: 0.91, y: 0.46))
            path.addCurve(to: CGPoint(x: 0.91, y: 0.68),
                          control1: CGPoint(x: 1.03, y: 0.46), control2: CGPoint(x: 1.03, y: 0.68))
            path.addLine(to: CGPoint(x: 0.91, y: 0.73))
            path.addQuadCurve(to: CGPoint(x: 0.7, y: 0.94), control: CGPoint(x: 0.91, y: 0.94))
            path.addLine(to: CGPoint(x: 0.3, y: 0.94))
            path.addQuadCurve(to: CGPoint(x: 0.09, y: 0.73), control: CGPoint(x: 0.09, y: 0.94))
            path.addLine(to: CGPoint(x: 0.09, y: 0.68))
            path.addCurve(to: CGPoint(x: 0.09, y: 0.46),
                          control1: CGPoint(x: -0.03, y: 0.68), control2: CGPoint(x: -0.03, y: 0.46))
            path.addLine(to: CGPoint(x: 0.09, y: 0.41))
            path.addQuadCurve(to: CGPoint(x: 0.3, y: 0.2), control: CGPoint(x: 0.09, y: 0.2))
            path.addLine(to: CGPoint(x: 0.44, y: 0.2))
            path.addLine(to: CGPoint(x: 0.44, y: 0.15))
            path.addCurve(to: CGPoint(x: 0.5, y: 0.04),
                          control1: CGPoint(x: 0.41, y: 0.12), control2: CGPoint(x: 0.42, y: 0.04))
            path.closeSubpath()
            return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: d, y: d))
        case .hexagon, .flower:
            var path = Path()
            let steps = self == .hexagon ? 6 : 120
            for index in 0..<steps {
                let angle = CGFloat(index) * 2 * .pi / CGFloat(steps) - .pi / 2
                let radius = self == .hexagon ? r : r * (0.91 + 0.09 * cos(8 * angle))
                let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        }
    }
}

struct BotAvatarView: View {
    let name: String
    let size: CGFloat
    var shape: BotAvatarShape = .circle
    var accentHex: String? = nil
    var ringColor: Color? = nil
    var ringWidth: CGFloat = 0

    init(bot: BotProfile?, size: CGFloat, ringColor: Color? = nil, ringWidth: CGFloat = 0) {
        self.init(name: bot?.name ?? "", size: size, shape: bot?.avatarShape ?? .circle,
                  accentHex: bot?.accentHex, ringColor: ringColor, ringWidth: ringWidth)
    }

    init(name: String, size: CGFloat, shape: BotAvatarShape = .circle, accentHex: String? = nil,
         ringColor: Color? = nil, ringWidth: CGFloat = 0) {
        self.name = name
        self.size = size
        self.shape = shape
        self.accentHex = accentHex
        self.ringColor = ringColor
        self.ringWidth = ringWidth
    }

    var body: some View {
        ZStack {
            shape.fill(Self.color(hex: accentHex ?? Self.defaultHex(for: name)))
            Group {
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || shape == .robot {
                    HStack(spacing: size * 0.14) {
                        Capsule().frame(width: size * 0.09, height: size * 0.19)
                        Capsule().frame(width: size * 0.09, height: size * 0.19)
                    }
                } else {
                    Text(verbatim: Self.initial(for: name))
                        .font(.system(size: max(7, size * 0.44), weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(.white)
            .offset(y: shape == .robot ? size * 0.07 : 0)
            if let ringColor, ringWidth > 0 {
                shape.stroke(ringColor, lineWidth: ringWidth * 2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
    }

    /// First character of the trimmed name, uppercased for Latin letters.
    /// Falls back to "?" for an empty name.
    static func initial(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        let upper = String(first).uppercased()
        return upper.isEmpty ? String(first) : String(upper.prefix(1))
    }

    /// Deterministic palette pick. Uses FNV-1a instead of Swift's randomized
    /// `hashValue` so a Bot's color does not change between app launches.
    static func color(for name: String) -> Color { color(hex: defaultHex(for: name)) }

    static func defaultHex(for name: String) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return paletteHex[Int(hash % UInt64(paletteHex.count))]
    }

    static func color(hex value: String) -> Color {
        let hex = UInt32(value.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x2563EB
        return Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// Solid, mid-to-dark colors chosen for white-text contrast in both light
    /// and dark appearance.
    static let paletteHex = [
        "#DC2626", "#C2410C", "#B45309", "#15803D", "#0F766E", "#0E7490",
        "#2563EB", "#4F46E5", "#7C3AED", "#A21CAF", "#DB2777", "#475569"
    ]
    static let colorNames: [LocalizedStringKey] = [
        "Red", "Orange", "Amber", "Green", "Teal", "Cyan",
        "Blue", "Indigo", "Violet", "Fuchsia", "Pink", "Slate"
    ]
}
