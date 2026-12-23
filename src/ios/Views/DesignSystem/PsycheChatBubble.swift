import SwiftUI
import UIKit

struct BubbleNeighbors: Equatable {
    var above = false
    var below = false

    func shape(outgoing: Bool) -> UnevenRoundedRectangle {
        let upper: CGFloat = above ? 4 : 20
        let lower: CGFloat = below ? 4 : 20
        return UnevenRoundedRectangle(
            topLeadingRadius: outgoing ? 20 : upper, bottomLeadingRadius: outgoing ? 20 : lower,
            bottomTrailingRadius: outgoing ? lower : 20, topTrailingRadius: outgoing ? upper : 20,
            style: .continuous
        )
    }
}

struct UserBubbleSurface: ViewModifier {
    var isQueued = false
    var neighbors = BubbleNeighbors()
    @Environment(\.chatSnapshotRendering) private var snapshotRendering

    func body(content: Content) -> some View {
        let shape = neighbors.shape(outgoing: true)
        content
            .background {
                if snapshotRendering {
                    LinearGradient(colors: BubbleGradient.colors, startPoint: .top, endPoint: .bottom)
                        .clipShape(shape)
                } else {
                    BubbleGradient().clipShape(shape)
                }
            }
            .overlay {
                if isQueued {
                    shape.strokeBorder(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct BubbleGradient: UIViewRepresentable {
    static let colors = [
        Color(red: 0.54, green: 0.20, blue: 0.91),
        Color(red: 0.35, green: 0.27, blue: 0.94)
    ]
    func makeUIView(context: Context) -> BubbleGradientView { BubbleGradientView(frame: .zero) }
    func updateUIView(_ view: BubbleGradientView, context: Context) { view.setNeedsLayout() }
}

/// Every visible outgoing message samples one viewport gradient. Scroll updates
/// change only layer coordinates and never invalidate a SwiftUI row or its height.
private final class BubbleGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private weak var viewport: UIScrollView?
    private var observation: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        (layer as? CAGradientLayer)?.colors = BubbleGradient.colors.map { UIColor($0).cgColor }
    }
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        observation = nil
        viewport = nil
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                viewport = scroll
                observation = scroll.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.alignGradient() }
                }
                break
            }
            ancestor = view.superview
        }
        alignGradient()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        alignGradient()
    }

    private func alignGradient() {
        guard let viewport, viewport.bounds.height > 0, bounds.height > 0,
              let gradient = layer as? CAGradientLayer else { return }
        let y = convert(bounds.origin, to: viewport).y - viewport.bounds.minY
        let height = viewport.bounds.height
        guard y < height, y + bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.startPoint = CGPoint(x: 0.5, y: -y / bounds.height)
        gradient.endPoint = CGPoint(x: 0.5, y: (height - y) / bounds.height)
        CATransaction.commit()
    }
}
