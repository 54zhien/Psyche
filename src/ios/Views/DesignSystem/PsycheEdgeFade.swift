import SwiftUI
import ObjectiveC
import UIKit

private enum PsycheEdgeFadeRamp {
    static let locations: [CGFloat] = [0, 0.12, 0.24, 0.36, 0.46, 0.55, 1]
    static let topAlphas: [CGFloat] = [1, 0.82, 0.50, 0.18, 0.04, 0, 0]
}

final class PsycheEdgeFadeOverlay: UIView {
    enum Direction {
        /// Starts opaque at the top and fades toward the bottom.
        case top
        /// Starts transparent at the top and becomes opaque toward the bottom.
        case bottom

        fileprivate var alphas: [CGFloat] {
            switch self {
            case .top: return PsycheEdgeFadeRamp.topAlphas
            case .bottom: return PsycheEdgeFadeRamp.topAlphas.map { 1 - $0 }
            }
        }
    }

    override class var layerClass: AnyClass { CAGradientLayer.self }

    private var gradient: CAGradientLayer { layer as! CAGradientLayer }
    private let direction: Direction

    var color: UIColor {
        didSet { restyle() }
    }

    init(direction: Direction, color: UIColor = PsycheUIColors.bgCanvas) {
        self.direction = direction
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.locations = PsycheEdgeFadeRamp.locations.map { NSNumber(value: Double($0)) }
        if #available(iOS 17.0, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
                (view: PsycheEdgeFadeOverlay, _: UITraitCollection) in
                view.restyle()
            }
        }
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(direction:color:)")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { restyle() }
    }

    @available(iOS, introduced: 8.0, deprecated: 17.0)
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0),
           traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            restyle()
        }
    }

    private func restyle() {
        let pageColor = color.resolvedColor(with: traitCollection).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = direction.alphas.map { alpha in
            pageColor.copy(alpha: pageColor.alpha * alpha) ?? pageColor
        }
        CATransaction.commit()
    }
}

@MainActor
final class PsycheTopFadeExtender {
    enum Mode {
        case keepSystemEffect
        case own
    }

    var height: CGFloat {
        didSet { layoutFade() }
    }

    var mode: Mode {
        didSet {
            applyMode()
            layoutFade()
        }
    }

    var color: UIColor {
        get { fade.color }
        set { fade.color = newValue }
    }

    private let fade: PsycheEdgeFadeOverlay
    private weak var scrollView: UIScrollView?
    private var restoreSystemEffect: (@MainActor () -> Void)?
    private var barBottom: CGFloat = 0
    private var width: CGFloat = 0

    init(
        height: CGFloat = PsycheMetrics.Conversation.topFadeExtraHeight,
        color: UIColor = PsycheUIColors.bgCanvas,
        mode: Mode = .keepSystemEffect
    ) {
        self.height = height
        self.mode = mode
        fade = PsycheEdgeFadeOverlay(direction: .top, color: color)
        fade.isHidden = true
    }

    /// Insert above the scroll content in the host's coordinate space.
    func install(in host: UIView, above content: UIView, scrollView: UIScrollView) {
        uninstall()
        self.scrollView = scrollView
        host.insertSubview(fade, aboveSubview: content)
        if #available(iOS 26.0, *) {
            let previousStyle = scrollView.topEdgeEffect.style
            let wasHidden = scrollView.topEdgeEffect.isHidden
            restoreSystemEffect = { [weak scrollView] in
                scrollView?.topEdgeEffect.style = previousStyle
                scrollView?.topEdgeEffect.isHidden = wasHidden
            }
        }
        applyMode()
        layoutFade()
    }

    /// Call from viewDidLayoutSubviews with the bar's bottom edge in host coordinates.
    func update(barBottom: CGFloat, width: CGFloat) {
        self.barBottom = barBottom
        self.width = width
        layoutFade()
    }

    func uninstall() {
        restoreSystemEffect?()
        restoreSystemEffect = nil
        scrollView = nil
        fade.removeFromSuperview()
        fade.isHidden = true
    }

    private var effectiveMode: Mode {
        if #available(iOS 26.0, *) { return mode }
        return .own
    }

    private func applyMode() {
        guard #available(iOS 26.0, *), let scrollView else { return }
        scrollView.topEdgeEffect.isHidden = mode == .own
        if mode == .keepSystemEffect {
            scrollView.topEdgeEffect.style = .soft
        }
    }

    private func layoutFade() {
        let y = effectiveMode == .keepSystemEffect ? barBottom : 0
        let end = barBottom + max(0, height)
        let frame = CGRect(x: 0, y: y, width: max(0, width), height: max(0, end - y))
        if fade.frame != frame { fade.frame = frame }
        fade.isHidden = frame.isEmpty
    }
}

extension UIScrollView {
    /// Engage the system effect after the scroll view's first on-screen layout.
    func settlePsycheScrollEdgeEffect() {
        guard #available(iOS 26.0, *), window != nil, !isTracking, !isDecelerating else { return }
        let target = contentOffset
        setContentOffset(CGPoint(x: target.x, y: target.y - PsycheSpacing.px), animated: false)
        setContentOffset(target, animated: false)
    }
}

struct PsycheEdgeFadeBar: View {
    let direction: PsycheEdgeFadeOverlay.Direction
    let height: CGFloat
    var color: Color = PsycheColors.bgCanvas

    var body: some View {
        let stops = zip(PsycheEdgeFadeRamp.locations, direction.alphas).map { location, alpha in
            Gradient.Stop(color: color.opacity(Double(alpha)), location: location)
        }
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The native bottom edge used by Nova tool lists.
struct PsycheBottomScrollEdgeHost: ViewModifier {
    let clearance: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            content
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    if clearance > 0 {
                        Color.clear.frame(height: clearance)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: clearance)
                    .background(alignment: .top) {
                        if clearance > 0 {
                            legacyRamp.offset(y: -PsycheMetrics.Conversation.bottomFadeHeight)
                        }
                    }
            }
        }
    }

    private var legacyRamp: some View {
        PsycheEdgeFadeBar(direction: .bottom, height: PsycheMetrics.Conversation.bottomFadeHeight)
    }
}

/// Extends Apple's native iOS 26 `.soft` top scroll-edge effect on any SwiftUI ScrollView / List
/// to cover the top bar plus `extraHeight` without adding resting whitespace above the first
/// scrolled item or intercepting touches.
struct PsycheTopScrollEdgeHostModifier: ViewModifier {
    var extraHeight: CGFloat = PsycheMetrics.Conversation.topFadeExtraHeight
    var minimumTopBarHeight: CGFloat = 52

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            content
                .scrollEdgeEffectStyle(.soft, for: .top)
                .overlay {
                    PsycheTopScrollEdgeHostOverlay(
                        extraHeight: extraHeight,
                        minimumTopBarHeight: minimumTopBarHeight
                    )
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        } else {
            content
        }
    }
}

/// Extends Apple's native iOS 26 `.soft` bottom scroll-edge effect on Home above the floating
/// bottom dock (respecting the live keyboard frame when visible).
struct PsycheHomeBottomScrollEdgeHostModifier: ViewModifier {
    var dockHeight: CGFloat = 56
    var extraHeight: CGFloat = PsycheMetrics.Conversation.homeBottomFadeExtraHeight
    var isKeyboardVisible: Bool = false
    var keyboardOverlapHeight: CGFloat = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            content
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .overlay {
                    PsycheBottomScrollEdgeHostOverlay(
                        dockHeight: dockHeight,
                        extraHeight: extraHeight,
                        isKeyboardVisible: isKeyboardVisible,
                        keyboardOverlapHeight: keyboardOverlapHeight
                    )
                    .ignoresSafeArea(.container, edges: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        } else {
            content
                .overlay(alignment: .bottom) {
                    PsycheEdgeFadeBar(direction: .bottom, height: PsycheMetrics.Conversation.bottomFadeHeight)
                        .ignoresSafeArea(.container, edges: .bottom)
                }
        }
    }
}

@available(iOS 26.0, *)
private struct PsycheTopScrollEdgeHostOverlay: UIViewRepresentable {
    let extraHeight: CGFloat
    let minimumTopBarHeight: CGFloat

    func makeUIView(context: Context) -> PsycheTopScrollEdgeHostContainerView {
        PsycheTopScrollEdgeHostContainerView(
            extraHeight: extraHeight,
            minimumTopBarHeight: minimumTopBarHeight
        )
    }

    func updateUIView(_ uiView: PsycheTopScrollEdgeHostContainerView, context: Context) {
        uiView.extraHeight = extraHeight
        uiView.minimumTopBarHeight = minimumTopBarHeight
    }
}

@available(iOS 26.0, *)
private struct PsycheBottomScrollEdgeHostOverlay: UIViewRepresentable {
    let dockHeight: CGFloat
    let extraHeight: CGFloat
    let isKeyboardVisible: Bool
    let keyboardOverlapHeight: CGFloat

    func makeUIView(context: Context) -> PsycheBottomScrollEdgeHostContainerView {
        PsycheBottomScrollEdgeHostContainerView(
            dockHeight: dockHeight,
            extraHeight: extraHeight,
            isKeyboardVisible: isKeyboardVisible,
            keyboardOverlapHeight: keyboardOverlapHeight
        )
    }

    func updateUIView(_ uiView: PsycheBottomScrollEdgeHostContainerView, context: Context) {
        uiView.dockHeight = dockHeight
        uiView.extraHeight = extraHeight
        uiView.isKeyboardVisible = isKeyboardVisible
        uiView.keyboardOverlapHeight = keyboardOverlapHeight
    }
}

@available(iOS 26.0, *)
private final class PsycheTopScrollEdgeHostContainerView: UIView {
    var extraHeight: CGFloat {
        didSet {
            guard abs(oldValue - extraHeight) > 0.5 else { return }
            updateHostFrame()
        }
    }

    var minimumTopBarHeight: CGFloat {
        didSet {
            guard abs(oldValue - minimumTopBarHeight) > 0.5 else { return }
            updateHostFrame()
        }
    }

    private let topHost = UIView(frame: .zero)
    private let topSpacer = UIView(frame: .zero)
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private weak var boundScrollView: UIScrollView?
    nonisolated(unsafe) private var contentInsetObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var boundsObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var frameObserver: NSKeyValueObservation?

    init(extraHeight: CGFloat, minimumTopBarHeight: CGFloat) {
        self.extraHeight = extraHeight
        self.minimumTopBarHeight = minimumTopBarHeight
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true

        topHost.backgroundColor = .clear
        topHost.isUserInteractionEnabled = false
        topHost.accessibilityElementsHidden = true

        topSpacer.backgroundColor = .clear
        topSpacer.isUserInteractionEnabled = false
        topSpacer.accessibilityElementsHidden = true
        topHost.addSubview(topSpacer)

        interaction.edge = .top
        topHost.addInteraction(interaction)
    }

    deinit {
        contentInsetObserver?.invalidate()
        boundsObserver?.invalidate()
        frameObserver?.invalidate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(extraHeight:minimumTopBarHeight:)")
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            invalidateObservers()
            topHost.removeFromSuperview()
            boundScrollView = nil
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachScrollViewIfNeeded()
            updateHostFrame()
            if boundScrollView == nil {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.attachScrollViewIfNeeded()
                        self?.updateHostFrame()
                    }
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachScrollViewIfNeeded()
        updateHostFrame()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateHostFrame()
    }

    private func invalidateObservers() {
        contentInsetObserver?.invalidate()
        contentInsetObserver = nil
        boundsObserver?.invalidate()
        boundsObserver = nil
        frameObserver?.invalidate()
        frameObserver = nil
    }

    private func updateHostFrame() {
        guard let scrollView = boundScrollView,
              let superview = scrollView.superview else {
            topHost.isHidden = true
            return
        }
        if topHost.superview !== superview {
            superview.insertSubview(topHost, aboveSubview: scrollView)
        }

        let originY = scrollView.frame.minY
        let barBottom: CGFloat
        if let vc = findHostingViewController(),
           let nav = vc.navigationController,
           !nav.isNavigationBarHidden,
           nav.navigationBar.window != nil,
           nav.navigationBar.bounds.height > 1 {
            let navBarRect = superview.convert(nav.navigationBar.bounds, from: nav.navigationBar)
            barBottom = navBarRect.maxY
        } else {
            let targetWindowY = (window?.safeAreaInsets.top ?? superview.safeAreaInsets.top) + minimumTopBarHeight
            let convertedBottom = window.map { superview.convert(CGPoint(x: 0, y: targetWindowY), from: $0).y } ?? targetWindowY
            barBottom = max(convertedBottom, originY + scrollView.adjustedContentInset.top)
        }

        let height = min(scrollView.frame.height, max(0, (barBottom - originY) + extraHeight))
        let frame = CGRect(x: scrollView.frame.minX, y: originY, width: scrollView.frame.width, height: height)
        if topHost.frame != frame {
            topHost.frame = frame
            topSpacer.frame = topHost.bounds
        }
        topHost.isHidden = frame.isEmpty
    }

    private func attachScrollViewIfNeeded() {
        if let existing = boundScrollView, existing.window != nil, topHost.superview === existing.superview {
            return
        }
        invalidateObservers()
        boundScrollView = nil
        topHost.removeFromSuperview()

        guard let root = findHostingRootView() else { return }
        guard let scrollView = findVerticalScrollView(in: root),
              let superview = scrollView.superview else { return }
        boundScrollView = scrollView
        scrollView.topEdgeEffect.style = .soft
        scrollView.topEdgeEffect.isHidden = false
        superview.insertSubview(topHost, aboveSubview: scrollView)
        interaction.scrollView = scrollView
        contentInsetObserver = scrollView.observe(\.contentInset, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        boundsObserver = scrollView.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        frameObserver = scrollView.observe(\.frame, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        updateHostFrame()
        scrollView.settlePsycheScrollEdgeEffect()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.updateHostFrame()
                self?.boundScrollView?.settlePsycheScrollEdgeEffect()
            }
        }
    }
}

@available(iOS 26.0, *)
private final class PsycheBottomScrollEdgeHostContainerView: UIView {
    var dockHeight: CGFloat {
        didSet {
            guard abs(oldValue - dockHeight) > 0.5 else { return }
            updateHostFrame()
        }
    }

    var extraHeight: CGFloat {
        didSet {
            guard abs(oldValue - extraHeight) > 0.5 else { return }
            updateHostFrame()
        }
    }

    var isKeyboardVisible: Bool {
        didSet {
            guard oldValue != isKeyboardVisible else { return }
            updateHostFrame()
        }
    }

    var keyboardOverlapHeight: CGFloat {
        didSet {
            guard abs(oldValue - keyboardOverlapHeight) > 0.5 else { return }
            updateHostFrame()
        }
    }

    private let bottomHost = UIView(frame: .zero)
    private let bottomSpacer = UIView(frame: .zero)
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private weak var boundScrollView: UIScrollView?
    nonisolated(unsafe) private var contentInsetObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var boundsObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var frameObserver: NSKeyValueObservation?

    init(dockHeight: CGFloat, extraHeight: CGFloat, isKeyboardVisible: Bool, keyboardOverlapHeight: CGFloat) {
        self.dockHeight = dockHeight
        self.extraHeight = extraHeight
        self.isKeyboardVisible = isKeyboardVisible
        self.keyboardOverlapHeight = keyboardOverlapHeight
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true

        bottomHost.backgroundColor = .clear
        bottomHost.isUserInteractionEnabled = false
        bottomHost.accessibilityElementsHidden = true

        bottomSpacer.backgroundColor = .clear
        bottomSpacer.isUserInteractionEnabled = false
        bottomSpacer.accessibilityElementsHidden = true
        bottomHost.addSubview(bottomSpacer)

        interaction.edge = .bottom
        bottomHost.addInteraction(interaction)
    }

    deinit {
        contentInsetObserver?.invalidate()
        boundsObserver?.invalidate()
        frameObserver?.invalidate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(dockHeight:extraHeight:isKeyboardVisible:keyboardOverlapHeight:)")
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            invalidateObservers()
            bottomHost.removeFromSuperview()
            boundScrollView = nil
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachScrollViewIfNeeded()
            updateHostFrame()
            if boundScrollView == nil {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.attachScrollViewIfNeeded()
                        self?.updateHostFrame()
                    }
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachScrollViewIfNeeded()
        updateHostFrame()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateHostFrame()
    }

    private func invalidateObservers() {
        contentInsetObserver?.invalidate()
        contentInsetObserver = nil
        boundsObserver?.invalidate()
        boundsObserver = nil
        frameObserver?.invalidate()
        frameObserver = nil
    }

    private func updateHostFrame() {
        guard let scrollView = boundScrollView,
              let superview = scrollView.superview else {
            bottomHost.isHidden = true
            return
        }
        if bottomHost.superview !== superview {
            superview.insertSubview(bottomHost, aboveSubview: scrollView)
        }

        let baseBottom: CGFloat
        if isKeyboardVisible || keyboardOverlapHeight > 0 {
            baseBottom = keyboardOverlapHeight + dockHeight + 12
        } else {
            let windowSafeBottom = window?.safeAreaInsets.bottom ?? superview.safeAreaInsets.bottom
            baseBottom = max(windowSafeBottom + dockHeight, scrollView.adjustedContentInset.bottom)
        }

        let height = min(scrollView.frame.height, max(0, baseBottom + extraHeight))
        let frame = CGRect(
            x: scrollView.frame.minX,
            y: scrollView.frame.maxY - height,
            width: scrollView.frame.width,
            height: height
        )
        if bottomHost.frame != frame {
            bottomHost.frame = frame
            bottomSpacer.frame = bottomHost.bounds
        }
        bottomHost.isHidden = frame.isEmpty
    }

    private func attachScrollViewIfNeeded() {
        if let existing = boundScrollView, existing.window != nil, bottomHost.superview === existing.superview {
            return
        }
        invalidateObservers()
        boundScrollView = nil
        bottomHost.removeFromSuperview()

        guard let root = findHostingRootView() else { return }
        guard let scrollView = findVerticalScrollView(in: root),
              let superview = scrollView.superview else { return }
        boundScrollView = scrollView
        scrollView.bottomEdgeEffect.style = .soft
        scrollView.bottomEdgeEffect.isHidden = false
        superview.insertSubview(bottomHost, aboveSubview: scrollView)
        interaction.scrollView = scrollView
        contentInsetObserver = scrollView.observe(\.contentInset, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        boundsObserver = scrollView.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        frameObserver = scrollView.observe(\.frame, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateHostFrame()
            }
        }
        updateHostFrame()
        scrollView.settlePsycheScrollEdgeEffect()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.updateHostFrame()
                self?.boundScrollView?.settlePsycheScrollEdgeEffect()
            }
        }
    }
}

private extension UIView {
    func findHostingViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController {
                return vc
            }
            responder = next
        }
        return nil
    }

    func findHostingRootView() -> UIView? {
        findHostingViewController()?.view ?? superview
    }

    func findVerticalScrollView(in root: UIView) -> UIScrollView? {
        var queue: [UIView] = [root]
        var idx = 0
        var fallback: UIScrollView?
        while idx < queue.count {
            let candidate = queue[idx]
            idx += 1
            if let sv = candidate as? UIScrollView, sv.bounds.height > 120, sv.bounds.width > 120 {
                let isHorizontalOnly = !sv.alwaysBounceVertical
                    && sv.contentSize.width > sv.bounds.width + 1
                    && sv.contentSize.height <= sv.bounds.height + 1
                if !isHorizontalOnly {
                    return sv
                }
                if fallback == nil { fallback = sv }
            }
            queue.append(contentsOf: candidate.subviews)
        }
        return fallback
    }
}

/// A continuous blur profile applied by UIKit to the content behind this view.
final class PsycheVariableBlurView: UIVisualEffectView {
    enum Ramp {
        case composer
        case sidebar
    }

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
        let mask = ramp == .composer ? Self.composerMask : Self.sidebarMask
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
