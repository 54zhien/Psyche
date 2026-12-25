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
            .padding(.top, -ConversationChromeGeometry.overlap)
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
            style.baseBackgroundColor = PsycheUIColors.glassButtonTint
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
