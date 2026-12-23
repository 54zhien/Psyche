import SwiftUI
import UIKit

struct BloubAvatar: View {
    let name: String
    let size: CGFloat
    var ringColor: Color? = nil
    var ringWidth: CGFloat = 0
    var activity: BloubActivity = .idle
    var live: Bool? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.chatSnapshotRendering) private var snapshot

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let ring = UIColor(ringColor ?? PsycheColors.bgCanvas).resolvedColor(with: traits)
        let width = ringWidth > 0 ? ringWidth : max(1, size * 0.043)
        let style = BloubStyle(id: BloubProfile.identity(name), size: size, scale: displayScale,
                               border: ring, width: width)
        Group {
            if !snapshot && !reduceMotion && (live ?? (size >= 40 || activity != .idle)) {
                AnimatedPortrait(style: style, activity: activity, enabled: scene == .active)
            } else {
                Image(uiImage: style.image(face: activity))
                    .resizable()
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BloubAvatarPreview: View {
    let name: String
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing = false
    @State private var activity = BloubActivity.idle

    var body: some View {
        Button {
            playing.toggle()
        } label: {
            Color.clear.frame(width: size, height: size)
                .overlay { BloubAvatar(name: name, size: size, activity: activity) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? Text("Stop avatar animation") : Text("Preview avatar animation"))
        .task(id: playing) {
            guard playing else { activity = .idle; return }
            for mode in [BloubActivity.wink] + BloubActivity.allCases.filter({ $0 != .wink }) {
                guard !Task.isCancelled else { return }
                activity = mode
                do { try await Task.sleep(for: .seconds(mode.duration)) } catch { return }
            }
            playing = false
        }
        .onChange(of: reduceMotion) { reduced in if reduced { playing = false } }
        .disabled(reduceMotion)
    }
}

private struct AnimatedPortrait: UIViewRepresentable {
    let style: BloubStyle
    let activity: BloubActivity
    let enabled: Bool

    func makeUIView(context: Context) -> BloubMotionView { BloubMotionView(frame: .zero) }

    func updateUIView(_ view: BloubMotionView, context: Context) {
        view.update(style: style, activity: activity, enabled: enabled)
    }
}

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

    static func eye(_ rect: CGRect) -> CGPath {
        let r = min(rect.width, rect.height) / 2
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func mouth(_ activity: BloubActivity) -> CGPath {
        switch activity {
        case .alert, .exclaim, .wide, .thinking, .sleep:
            let r: CGFloat = activity == .thinking || activity == .sleep ? 2 : 3.4
            return CGPath(ellipseIn: CGRect(x: 50 - r, y: 69 - r, width: 2*r, height: 2*r), transform: nil)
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
            context.setLineJoin(.round)
            context.setLineWidth(2 * width / unit)
            context.setStrokeColor(border.cgColor)
            for (path, _) in shapes { context.addPath(path) }
            context.strokePath()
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
                        context.fillEllipse(in: CGRect(x: eye.minX + 1.4, y: eye.minY + 1.6, width: 2.6, height: 2.6))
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
