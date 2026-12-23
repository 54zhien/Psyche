import SwiftUI

/// Native flat renderer ported from meowsora/bloub at 83cfdbc8d8df77d43145796a80608363c0780134.
/// See Bloub-LICENSE.txt. The butterfly is Psyche's own radial profile.
struct BloubAvatar: View {
    let name: String
    let size: CGFloat
    var ringColor: Color? = nil
    var ringWidth: CGFloat = 0

    private static let palette: [UInt32] = [
        0x8B5CF6, 0x3B93F0, 0xE152B0, 0x2FBFA0, 0xE8483F, 0xEC853A,
        0x7064E8, 0x3587C1, 0xB354BD, 0x168F85, 0xE76284, 0x8B5E3C
    ]
    private static let contours = BloubProfile.Kind.allCases.map { kind -> Path in
        let segments = BloubProfile.curves(kind)
        var path = Path()
        path.move(to: segments[0].start)
        for curve in segments {
            path.addCurve(to: curve.end, control1: curve.first, control2: curve.second)
        }
        path.closeSubpath()
        return path
    }

    var body: some View {
        let identity = BloubProfile.identity(name)
        let hex = Self.palette[identity.color % Self.palette.count]
        let ink = Color(red: Double((hex >> 16) & 255) / 255,
                        green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        let outline = Self.contours[identity.kind.rawValue]
        let ring = ringColor ?? PsycheColors.bgCanvas
        let width = ringWidth > 0 ? ringWidth : min(2, size * 0.045)
        Canvas { context, bounds in
            let span = min(bounds.width, bounds.height)
            let scale = max(1, span - 2 * width) / 2
            context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.stroke(outline, with: .color(ring), style: StrokeStyle(lineWidth: 2 * width / scale, lineJoin: .round))
            context.fill(outline, with: .color(ink))
            let face = BloubProfile.face(identity.expression)
            context.translateBy(x: face.offset.x, y: face.offset.y)
            context.rotate(by: .degrees(face.roll))
            for eye in [face.left, face.right] {
                let pupil = Path(roundedRect: eye, cornerRadius: min(eye.width, eye.height) / 2)
                context.fill(pupil, with: .color(.white))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
