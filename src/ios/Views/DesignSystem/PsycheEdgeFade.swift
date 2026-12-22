import SwiftUI
import ObjectiveC
import UIKit

private enum PsycheEdgeFadeRamp {
    static let locations: [CGFloat] = [0, 0.12, 0.24, 0.36, 0.46, 0.55, 1]
    static let topAlphas: [CGFloat] = [1, 0.82, 0.50, 0.18, 0.04, 0, 0]
}

/// Legacy (pre-iOS 26) gradient fade used where Apple's native `.soft` scroll-edge effect is
/// unavailable: opaque at the given edge, fading to transparent toward the content.
struct PsycheEdgeFadeBar: View {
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

    let direction: Direction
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

extension UIScrollView {
    /// Engage the native iOS 26 scroll-edge effect once the scroll view has an on-screen layout.
    ///
    /// The system only renders a `.soft` edge effect after the scroll view's content has moved at
    /// least once. A 1pt non-animated nudge and immediate restore forces that first pass without
    /// moving the visible content. Callers can safely call this repeatedly; it returns `false`
    /// (and does nothing) while the scroll view is off-screen, not yet laid out, or driven by the
    /// user's finger / deceleration.
    @discardableResult
    func settlePsycheScrollEdgeEffect() -> Bool {
        guard #available(iOS 26.0, *), window != nil, bounds.height > 0,
              !isTracking, !isDecelerating else { return false }
        let target = contentOffset
        setContentOffset(CGPoint(x: target.x, y: target.y - PsycheSpacing.px), animated: false)
        setContentOffset(target, animated: false)
        return true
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
///
/// Self-sufficient: the embedded UIKit host finds the nearest vertical scroll view itself, keeps
/// the interaction host pinned directly above it in window coordinates (whether the page has a
/// visible navigation bar or a floating bar such as Home's), re-asserts the system edge-effect
/// flags SwiftUI may reset, and settles the effect as soon as the page has laid-out content.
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
///
/// Self-sufficient: the embedded UIKit host resolves the scroll view itself, pins the interaction
/// host to the scroll view's bottom edge (measured in window coordinates) offset by the dock and
/// the live keyboard overlap, and re-asserts/settles the system effect as content appears.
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

/// Shared plumbing for the iOS 26 scroll-edge hosts: locates the page's own vertical scroll
/// view, keeps an invisible `UIScrollEdgeElementContainerInteraction` host directly above it
/// (sized to the requested edge band), re-asserts the system edge-effect flags SwiftUI may
/// reset, and triggers the settle nudge whenever the effect first becomes usable.
@available(iOS 26.0, *)
private class PsycheScrollEdgeHostContainerView: UIView {
    let edgeHost = UIView(frame: .zero)
    let edgeSpacer = UIView(frame: .zero)
    let interaction = UIScrollEdgeElementContainerInteraction()
    private(set) weak var boundScrollView: UIScrollView?

    // Invalidated from `deinit`, which is nonisolated.
    nonisolated(unsafe) private var observers: [NSKeyValueObservation] = []
    private var retryAttempt = 0
    private var retryScheduled = false
    private var settleScheduled = false
    private var frameUpdateScheduled = false
    private var hasEngagedEffect = false
    private var lastSettledContentHeight: CGFloat = 0
    /// Identifies the latest scheduled settle so deferred completions and their
    /// fallback timers cannot settle a newer schedule or run twice.
    private var settleToken = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true

        edgeHost.backgroundColor = .clear
        edgeHost.isUserInteractionEnabled = false
        edgeHost.accessibilityElementsHidden = true

        edgeSpacer.backgroundColor = .clear
        edgeSpacer.isUserInteractionEnabled = false
        edgeSpacer.accessibilityElementsHidden = true
        edgeHost.addSubview(edgeSpacer)

        edgeHost.addInteraction(interaction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(frame:)")
    }

    deinit {
        observers.forEach { $0.invalidate() }
    }

    // MARK: Subclass hooks

    /// Inserts the interaction host directly above `scrollView` in the scroll view's own
    /// superview, which is where UIKit expects scroll-edge element containers to live.
    func installHost(above scrollView: UIScrollView, in superview: UIView) {
        superview.insertSubview(edgeHost, aboveSubview: scrollView)
    }

    /// Applies this host's edge effect style and makes sure SwiftUI has not hidden it.
    func claimEdgeEffect(on scrollView: UIScrollView) {}

    /// Frame of the interaction host in `superview` coordinates for the current page geometry.
    func hostFrame(in superview: UIView, scrollView: UIScrollView, window: UIWindow) -> CGRect {
        .zero
    }

    // MARK: View lifecycle

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            resetBinding()
            retryAttempt = 0
            retryScheduled = false
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        attachScrollViewIfNeeded()
        updateHostFrame()
        if boundScrollView == nil { scheduleAttachRetry() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil else { return }
        attachScrollViewIfNeeded()
        updateHostFrame()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateHostFrame()
    }

    // MARK: Binding

    private func resetBinding() {
        observers.forEach { $0.invalidate() }
        observers.removeAll()
        interaction.scrollView = nil
        edgeHost.removeFromSuperview()
        boundScrollView = nil
        settleScheduled = false
        settleToken &+= 1
        frameUpdateScheduled = false
        hasEngagedEffect = false
        lastSettledContentHeight = 0
    }

    private func attachScrollViewIfNeeded() {
        if let existing = boundScrollView,
           existing.window != nil,
           edgeHost.superview === existing.superview {
            return
        }
        resetBinding()
        guard let scrollView = findNearestVerticalScrollView(),
              let superview = scrollView.superview else { return }
        boundScrollView = scrollView
        retryAttempt = 0
        interaction.scrollView = scrollView
        claimEdgeEffect(on: scrollView)
        installHost(above: scrollView, in: superview)
        observers = [
            scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.scheduleFrameUpdate() }
            },
            scrollView.observe(\.contentInset, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.scheduleFrameUpdate() }
            },
            scrollView.observe(\.adjustedContentInset, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.scheduleFrameUpdate() }
            },
            scrollView.observe(\.bounds, options: [.new, .old]) { [weak self] _, change in
                // Ignore pure contentOffset changes; only size changes affect the host frame.
                guard change.oldValue?.size != change.newValue?.size else { return }
                Task { @MainActor [weak self] in self?.scheduleFrameUpdate() }
            },
            scrollView.observe(\.frame, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.scheduleFrameUpdate() }
            },
        ]
        updateHostFrame()
    }

    /// Bounded retries for the first frames after window attach, when SwiftUI may not have
    /// installed the ScrollView's platform view yet. Layout passes also retry indefinitely.
    private func scheduleAttachRetry() {
        guard !retryScheduled, retryAttempt < 4, window != nil else { return }
        retryScheduled = true
        retryAttempt += 1
        let delay = 0.05 * Double(retryAttempt)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryScheduled = false
                guard self.window != nil, self.boundScrollView == nil else { return }
                self.attachScrollViewIfNeeded()
                self.updateHostFrame()
                if self.boundScrollView == nil { self.scheduleAttachRetry() }
            }
        }
    }

    /// Coalesces KVO bursts (layout, rotation, insets) into one host-frame update per runloop.
    private func scheduleFrameUpdate() {
        guard !frameUpdateScheduled else { return }
        frameUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.frameUpdateScheduled = false
                self.updateHostFrame()
            }
        }
    }

    /// Re-applies geometry, keeps the system edge effect flagged on, and schedules a settle
    /// when the host first becomes usable (or when content first appears).
    func updateHostFrame() {
        guard let scrollView = boundScrollView,
              let superview = scrollView.superview,
              let window = scrollView.window else {
            edgeHost.isHidden = true
            return
        }
        if edgeHost.superview !== superview {
            installHost(above: scrollView, in: superview)
        }
        let frame = hostFrame(in: superview, scrollView: scrollView, window: window)
        if edgeHost.frame != frame {
            edgeHost.frame = frame
            edgeSpacer.frame = edgeHost.bounds
        }
        edgeHost.isHidden = frame.isEmpty
        claimEdgeEffect(on: scrollView)
        guard !frame.isEmpty else { return }
        let contentHeight = scrollView.contentSize.height
        if !hasEngagedEffect || (lastSettledContentHeight <= 0 && contentHeight > 0) {
            scheduleSettle()
        }
    }

    private func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        settleToken &+= 1
        let token = settleToken
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.settleScheduled, self.settleToken == token else { return }
                guard let scrollView = self.boundScrollView, scrollView.window != nil else {
                    self.settleScheduled = false
                    return
                }
                if let coordinator = self.activeTransitionCoordinator() {
                    // The system drops a `.soft` edge effect when the page leaves
                    // the window (Home returning from a pushed chat); the settle
                    // nudge re-engages it. Wait for the navigation transition to
                    // finish so the nudge does not visibly re-render the Liquid
                    // Glass controls mid-pop, and keep a token-guarded fallback in
                    // case UIKit never calls the completion.
                    _ = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.finishScheduledSettle(token: token)
                        }
                    }
                    self.scheduleSettleFallback(token: token, attempt: 0)
                    return
                }
                self.finishScheduledSettle(token: token)
            }
        }
    }

    /// Re-arms itself while an interactive transition is still on screen (a held
    /// swipe-back can outlive the coordinator's nominal duration).
    private func scheduleSettleFallback(token: Int, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.settleScheduled, self.settleToken == token else { return }
                if self.activeTransitionCoordinator() != nil, attempt < 40 {
                    self.scheduleSettleFallback(token: token, attempt: attempt + 1)
                } else {
                    self.finishScheduledSettle(token: token)
                }
            }
        }
    }

    private func finishScheduledSettle(token: Int) {
        guard settleScheduled, settleToken == token else { return }
        guard let scrollView = boundScrollView, scrollView.window != nil else {
            settleScheduled = false
            return
        }
        // `settleScheduled` stays true while this runs so the nested `updateHostFrame`
        // cannot queue a duplicate settle.
        updateHostFrame()
        settleScheduled = false
        guard !edgeHost.isHidden else { return }
        scrollView.settlePsycheScrollEdgeEffect()
        hasEngagedEffect = true
        lastSettledContentHeight = scrollView.contentSize.height
    }

    private func activeTransitionCoordinator() -> UIViewControllerTransitionCoordinator? {
        guard let controller = findHostingViewController() ?? superview?.findHostingViewController() else {
            return nil
        }
        guard let coordinator = controller.transitionCoordinator
            ?? controller.navigationController?.transitionCoordinator,
              coordinator.isAnimated, coordinator.transitionDuration > 0 else { return nil }
        return coordinator
    }
}

@available(iOS 26.0, *)
private final class PsycheTopScrollEdgeHostContainerView: PsycheScrollEdgeHostContainerView {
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

    private var topHost: UIView { edgeHost }

    init(extraHeight: CGFloat, minimumTopBarHeight: CGFloat) {
        self.extraHeight = extraHeight
        self.minimumTopBarHeight = minimumTopBarHeight
        super.init(frame: .zero)
        interaction.edge = .top
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(extraHeight:minimumTopBarHeight:)")
    }

    override func installHost(above scrollView: UIScrollView, in superview: UIView) {
        superview.insertSubview(topHost, aboveSubview: scrollView)
    }

    override func claimEdgeEffect(on scrollView: UIScrollView) {
        scrollView.topEdgeEffect.style = .soft
        if scrollView.topEdgeEffect.isHidden {
            scrollView.topEdgeEffect.isHidden = false
        }
    }

    override func hostFrame(in superview: UIView, scrollView: UIScrollView, window: UIWindow) -> CGRect {
        let scrollRect = scrollView.convert(scrollView.bounds, to: nil)
        let barBottom: CGFloat
        if let navigationBar = visibleNavigationBar {
            barBottom = navigationBar.convert(navigationBar.bounds, to: nil).maxY
        } else {
            // No visible navigation bar (e.g. Home): the top bar floats `minimumTopBarHeight`
            // below the status bar's safe area.
            barBottom = window.safeAreaInsets.top + minimumTopBarHeight
        }
        let top = max(scrollRect.minY, 0)
        let effectBottom = max(barBottom + extraHeight, top + scrollView.adjustedContentInset.top)
        let height = min(scrollRect.height, max(0, effectBottom - top))
        let frameInWindow = CGRect(x: scrollRect.minX, y: top, width: scrollRect.width, height: height)
        return superview.convert(frameInWindow, from: nil)
    }

    private var visibleNavigationBar: UINavigationBar? {
        guard let navigation = findHostingViewController()?.navigationController,
              !navigation.isNavigationBarHidden,
              navigation.navigationBar.window != nil,
              navigation.navigationBar.bounds.height > 1 else { return nil }
        return navigation.navigationBar
    }
}

@available(iOS 26.0, *)
private final class PsycheBottomScrollEdgeHostContainerView: PsycheScrollEdgeHostContainerView {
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

    private var bottomHost: UIView { edgeHost }

    init(dockHeight: CGFloat, extraHeight: CGFloat, isKeyboardVisible: Bool, keyboardOverlapHeight: CGFloat) {
        self.dockHeight = dockHeight
        self.extraHeight = extraHeight
        self.isKeyboardVisible = isKeyboardVisible
        self.keyboardOverlapHeight = keyboardOverlapHeight
        super.init(frame: .zero)
        interaction.edge = .bottom
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(dockHeight:extraHeight:isKeyboardVisible:keyboardOverlapHeight:)")
    }

    override func installHost(above scrollView: UIScrollView, in superview: UIView) {
        superview.insertSubview(bottomHost, aboveSubview: scrollView)
    }

    override func claimEdgeEffect(on scrollView: UIScrollView) {
        scrollView.bottomEdgeEffect.style = .soft
        if scrollView.bottomEdgeEffect.isHidden {
            scrollView.bottomEdgeEffect.isHidden = false
        }
    }

    override func hostFrame(in superview: UIView, scrollView: UIScrollView, window: UIWindow) -> CGRect {
        let scrollRect = scrollView.convert(scrollView.bounds, to: nil)
        let baseBottom: CGFloat
        if isKeyboardVisible || keyboardOverlapHeight > 0 {
            // `keyboardOverlapHeight` is measured from the window's bottom edge; discount the
            // portion already below the scroll view (when keyboard avoidance shrank it) so the
            // fade sits the same distance above the keyboard-floating dock either way.
            let belowScrollView = max(0, window.bounds.maxY - scrollRect.maxY)
            let overlap = max(0, keyboardOverlapHeight - belowScrollView)
            baseBottom = overlap + dockHeight + 12
        } else {
            baseBottom = max(
                window.safeAreaInsets.bottom + dockHeight,
                scrollView.adjustedContentInset.bottom
            )
        }
        let height = min(scrollRect.height, max(0, baseBottom + extraHeight))
        let frameInWindow = CGRect(
            x: scrollRect.minX,
            y: scrollRect.maxY - height,
            width: scrollRect.width,
            height: height
        )
        return superview.convert(frameInWindow, from: nil)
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

    /// Searches outward from this overlay container for the page's vertical scroll view. The
    /// nearest ancestor subtree that owns one wins, so navigation-bar / app-chrome scroll views
    /// sharing the root hosting view (Home's case) are never picked ahead of the page's own
    /// ScrollView.
    func findNearestVerticalScrollView() -> UIScrollView? {
        var ancestor = superview
        var depth = 0
        while let current = ancestor, depth < 32 {
            if let candidate = current as? UIScrollView, UIView.isVerticalScrollView(candidate) {
                return candidate
            }
            if let scrollView = current.findVerticalScrollView(skipping: self) {
                return scrollView
            }
            ancestor = current.superview
            depth += 1
        }
        return nil
    }

    /// Breadth-first search for a vertical scroll view in this view's subtree. Prefers a laid-out
    /// candidate; falls back to the first not-yet-laid-out one so early window-attach passes can
    /// bind before the first layout.
    func findVerticalScrollView(skipping excluded: UIView?) -> UIScrollView? {
        var queue: [UIView] = subviews
        var idx = 0
        var unlaidOut: UIScrollView?
        while idx < queue.count {
            let candidate = queue[idx]
            idx += 1
            if candidate === excluded { continue }
            if let scrollView = candidate as? UIScrollView,
               !(scrollView is UITextView),
               UIView.isVerticalScrollView(scrollView) {
                let size = scrollView.bounds.size
                if size.width >= 80 && size.height >= 80 { return scrollView }
                if unlaidOut == nil { unlaidOut = scrollView }
            }
            queue.append(contentsOf: candidate.subviews)
        }
        return unlaidOut
    }

    static func isVerticalScrollView(_ scrollView: UIScrollView) -> Bool {
        let size = scrollView.bounds.size
        if size.width > 0 && size.width < 80 { return false }
        if size.height > 0 && size.height < 80 { return false }
        let isHorizontalOnly = !scrollView.alwaysBounceVertical
            && scrollView.contentSize.width > size.width + 1
            && scrollView.contentSize.height <= size.height + 1
        return !isHorizontalOnly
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
