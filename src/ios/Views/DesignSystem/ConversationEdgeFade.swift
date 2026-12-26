import SwiftUI
import UIKit
import ObjectiveC

/// The home and conversation bars supply their own variable blur. Keep
/// automatic scroll-edge treatments out of these lists, including during
/// interactive navigation, without changing system bars on other pages.
struct ConversationScrollEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: [.top, .bottom])
        } else {
            content
        }
    }
}

/// A transparent backdrop for pinned controls. The mask changes the blur
/// radius only, so scrolling text and photos keep their original colours.
struct ConversationEdgeFade: View {
    enum Edge { case top, bottom }
    let edge: Edge
    var overlap: CGFloat = ConversationChromeGeometry.overlap
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                // Keep the solid accessibility background inside the bar.
                PsycheColors.bgCanvas
            } else {
                EdgeBlur(edge: edge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(edge == .top ? .bottom : .top, -overlap)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct EdgeBlur: UIViewRepresentable {
        let edge: Edge

        func makeUIView(context: Context) -> PsycheVariableBlurView {
            PsycheVariableBlurView(edge: edge)
        }

        func updateUIView(_ view: PsycheVariableBlurView, context: Context) {}
    }
}

struct ConversationBottomFade: View {
    var body: some View {
        ConversationEdgeFade(edge: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// Give UIKit a real, fixed-size hit target above the scrolling view. The
/// fade only changes the button, never the alignment frame or its padding.
struct ConversationJumpButton: UIViewRepresentable {
    let visible: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Control: UIButton {
        var action: (() -> Void)?
        var showing = false

        func setShowing(_ visible: Bool, animated: Bool) {
            guard showing != visible else { return }
            showing = visible
            if visible {
                isHidden = false
                isAccessibilityElement = true
                isUserInteractionEnabled = true
            }
            // Stay above UIKit's hit-test alpha cutoff until the fade ends.
            UIView.animate(withDuration: animated ? 0.20 : 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
                self.alpha = visible ? 1 : 0.02
            } completion: { [weak self] finished in
                guard let self, finished, !self.showing else { return }
                self.isHidden = true
                self.isAccessibilityElement = false
                self.isUserInteractionEnabled = false
            }
        }
    }

    func makeUIView(context: Context) -> Control {
        let button = Control(frame: .zero)
        var style: UIButton.Configuration
        if #available(iOS 26.0, *) {
            style = .glass()
        } else {
            style = .filled()
            style.baseBackgroundColor = .secondarySystemBackground
        }
        style.contentInsets = .zero
        style.cornerStyle = .capsule
        style.baseForegroundColor = .label
        style.image = PsycheIcon.arrowDown.uiImage(pointSize: 22) ?? UIImage(systemName: "arrow.down")
        button.configuration = style
        button.accessibilityLabel = AppLocalized("Jump to latest message")
        button.accessibilityIdentifier = "chat.jumpToLatest"
        button.alpha = 0.02
        button.isHidden = true
        button.isAccessibilityElement = false
        button.isUserInteractionEnabled = false
        button.addAction(UIAction { [weak button] _ in button?.action?() }, for: .primaryActionTriggered)
        return button
    }

    func updateUIView(_ button: Control, context: Context) {
        button.action = action
        button.setShowing(visible, animated: !reduceMotion)
    }

    static func dismantleUIView(_ button: Control, coordinator: ()) {
        button.action = nil
    }
}

/// Drives both conversation lists from their current offset. A new drag can
/// cancel the jump immediately, and the destination can change on every frame.
@MainActor
final class ConversationScrollAnimator: NSObject {
    private weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    private var motion: ConversationJumpMotion?
    private var destination: (() -> CGFloat)?
    private var completion: (() -> Void)?
    private var lastTimestamp: CFTimeInterval = 0
    private var elapsed: CFTimeInterval = 0

    var isRunning: Bool { link != nil }

    static func stopUserScrolling(in view: UIScrollView) {
        if view.isTracking || view.isDragging {
            let pan = view.panGestureRecognizer
            pan.isEnabled = false
            pan.isEnabled = true
        }
        if view.isDecelerating {
            view.setContentOffset(view.contentOffset, animated: false)
        }
    }

    func start(in view: UIScrollView, destination: @escaping () -> CGFloat, completion: @escaping () -> Void) {
        cancel()
        Self.stopUserScrolling(in: view)
        let motion = ConversationJumpMotion(distance: destination() - view.contentOffset.y,
                                            viewport: view.bounds.height,
                                            reduceMotion: UIAccessibility.isReduceMotionEnabled)
        guard motion.duration > 0 else {
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: destination()), animated: false)
            completion()
            return
        }
        self.scrollView = view
        self.motion = motion
        self.destination = destination
        self.completion = completion
        lastTimestamp = CACurrentMediaTime()
        elapsed = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    func cancel() {
        link?.invalidate()
        link = nil
        scrollView = nil
        motion = nil
        destination = nil
        completion = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let view = scrollView, view.window != nil, var motion, let destination else {
            let finish = completion
            cancel()
            finish?()
            return
        }
        // A delayed frame should not turn the rest of the jump into a snap.
        elapsed += min(0.05, max(0, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp
        let y = motion.advance(from: view.contentOffset.y, to: destination(), elapsed: elapsed)
        self.motion = motion
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
        if motion.isFinished {
            let finish = completion
            cancel()
            finish?()
        }
    }
}

/// A continuous blur profile applied by UIKit to the content behind this view.
final class PsycheVariableBlurView: UIVisualEffectView {
    // Draw the same clear-to-blurred profile from the content toward
    // either screen edge. These two tiny images never depend on the scroll
    // position, keyboard frame or the number of lines in the composer.
    private static let headerMask = makeMask(edge: .top)
    private static let composerMask = makeMask(edge: .bottom)

    private static func makeMask(edge: ConversationEdgeFade.Edge) -> UIImage {
        let size = CGSize(width: 1, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            // Smoothstep over the first 65% of the band. A flat tangent at
            // the clear end avoids a visible seam against high-contrast text.
            let samples: [CGFloat] = (0...16).map { CGFloat($0) / 16 }
            let colors = samples.map { t in
                UIColor(white: 0, alpha: t * t * (3 - 2 * t)).cgColor
            }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors as CFArray, locations: samples) else { return }
            let startY = edge == .top ? size.height : 0
            let distance = size.height * 0.65
            let endY = startY + (edge == .top ? -distance : distance)
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0, y: startY),
                                                 end: CGPoint(x: 0, y: endY), options: .drawsAfterEndLocation)
        }
    }

    private var fallbackMask: UIImageView?

    init(edge: ConversationEdgeFade.Edge) {
        let mask = edge == .top ? Self.headerMask : Self.composerMask
        let radius: CGFloat = 6
        let selector = NSSelectorFromString("effectWithVariableBlurRadius:imageMask:")
        let variableEffect: UIVisualEffect?
        if let method = class_getClassMethod(UIBlurEffect.self, selector) {
            typealias Factory = @convention(c) (AnyClass, Selector, CGFloat, UIImage) -> UIVisualEffect?
            let makeEffect = unsafeBitCast(method_getImplementation(method), to: Factory.self)
            variableEffect = makeEffect(UIBlurEffect.self, selector, radius, mask)
        } else {
            variableEffect = nil
        }

        super.init(effect: variableEffect ?? UIBlurEffect(style: .systemUltraThinMaterial))
        if variableEffect == nil {
            fallbackMask = UIImageView(image: mask)
        }
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(edge:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let fallbackMask, fallbackMask.frame != bounds {
            fallbackMask.frame = bounds
            mask = fallbackMask
        }
    }
}
