import SwiftUI
import UIKit
import ObjectiveC

/// The ramp extends into the transcript without adding height to the controls.
struct ConversationEdgeFade: View {
    enum Edge { case top, bottom }
    let edge: Edge
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if !reduceTransparency { EdgeBlur(edge: edge) }
            LinearGradient(stops: [
                .init(color: PsycheColors.bgCanvas, location: 0),
                .init(color: PsycheColors.bgCanvas.opacity(0.97), location: 0.42),
                .init(color: PsycheColors.bgCanvas.opacity(0.78), location: 0.61),
                .init(color: PsycheColors.bgCanvas.opacity(0.32), location: 0.80),
                .init(color: PsycheColors.bgCanvas.opacity(0), location: 1)
            ], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct EdgeBlur: UIViewRepresentable {
        let edge: Edge
        func makeUIView(context: Context) -> PsycheVariableBlurView {
            PsycheVariableBlurView(radius: 6, ramp: edge == .top ? .header : .composer)
        }
        func updateUIView(_ view: PsycheVariableBlurView, context: Context) {}
    }
}

struct ConversationBottomFade: View {
    var body: some View {
        ConversationEdgeFade(edge: .bottom)
            .padding(.top, -38)
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// A continuous blur profile applied by UIKit to the content behind this view.
final class PsycheVariableBlurView: UIVisualEffectView {
    enum Ramp {
        case header
        case composer
        case sidebar
    }

    private static let headerMask = makeMask(
        size: CGSize(width: 1, height: 512), end: CGPoint(x: 0, y: 512),
        locations: [0, 0.48, 0.72, 1], alpha: [1, 1, 0.52, 0]
    )
    private static let composerMask = makeMask(
        size: CGSize(width: 1, height: 512), end: CGPoint(x: 0, y: 512),
        locations: [0, 0.65, 1], alpha: [0, 1, 1]
    )
    private static let sidebarMask = makeMask(
        size: CGSize(width: 512, height: 1), end: CGPoint(x: 512, y: 0),
        locations: [0, 0.80, 1], alpha: [1, 1, 0]
    )

    private static func makeMask(
        size: CGSize, end: CGPoint, locations: [CGFloat], alpha: [CGFloat]
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = alpha.map { UIColor(white: 0, alpha: $0).cgColor }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors as CFArray,
                                            locations: locations) else { return }
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: end, options: [])
        }
    }

    private var fallbackMask: UIImageView?

    init(radius: CGFloat, ramp: Ramp) {
        let mask: UIImage
        switch ramp {
        case .header: mask = Self.headerMask
        case .composer: mask = Self.composerMask
        case .sidebar: mask = Self.sidebarMask
        }
        let selector = NSSelectorFromString("effectWithVariableBlurRadius:imageMask:")
        let variableEffect: UIVisualEffect?
        if let method = class_getClassMethod(UIBlurEffect.self, selector) {
            typealias Factory = @convention(c) (AnyClass, Selector, CGFloat, UIImage) -> UIVisualEffect?
            let makeEffect = unsafeBitCast(method_getImplementation(method), to: Factory.self)
            variableEffect = makeEffect(UIBlurEffect.self, selector, radius, mask)
        } else {
            variableEffect = nil
        }

        super.init(effect: variableEffect ?? UIBlurEffect(style: .systemMaterial))
        if variableEffect == nil {
            fallbackMask = UIImageView(image: mask)
        }
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(radius:ramp:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let fallbackMask, fallbackMask.frame != bounds {
            fallbackMask.frame = bounds
            mask = fallbackMask
        }
    }
}
