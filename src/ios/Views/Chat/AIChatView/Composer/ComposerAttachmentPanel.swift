import Combine
import SwiftUI
import UIKit

enum ComposerAttachmentAction: CaseIterable, Hashable {
    case camera, photos, files, commands

    var title: String {
        switch self {
        case .camera: AppLocalized("Take Photo")
        case .photos: AppLocalized("Choose Photos & Videos")
        case .files: AppLocalized("Add File")
        case .commands: AppLocalized("Command")
        }
    }

    var icon: PsycheIcon {
        switch self {
        case .camera: .camera
        case .photos: .photos
        case .files: .paperclip
        case .commands: .command
        }
    }
}

/// Adapts Zen's ComposerKeyboardMenuSession to Psyche's existing focus binding
/// and retains the occupied input region until UIKit finishes the handoff.
@MainActor
final class ComposerAttachmentPanel: NSObject, ObservableObject {
    @Published private(set) var keyboardReservation: CGFloat = 0
    @Published private(set) var keyboardExpected = false
    @Published private(set) var keyboardGlyphExpanded = false
    @Published private(set) var keyboardVisible = false

    weak var sourceView: UIView?
    weak var surfaceView: UIView?

    private enum Phase { case idle, preparingMenu, menu, closingMenu, restoringKeyboard }
    private var phase = Phase.idle
    private var presenter: ComposerAttachmentPresenter?
    private var focus: Binding<Bool>?
    private var onAction: ((ComposerAttachmentAction) -> Void)?
    private var actions: [ComposerAttachmentAction] = ComposerAttachmentAction.allCases
    private var keyboardFrame = CGRect.null
    private var keyboardTiming: (time: CFTimeInterval, duration: TimeInterval, curve: UIView.AnimationCurve)?
    private var expectationWatchdog: Task<Void, Never>?
    private var handoffTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillChange(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidHide(_:)),
                           name: UIResponder.keyboardDidHideNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidShow(_:)),
                           name: UIResponder.keyboardDidShowNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationWillResignActive(_:)),
                           name: UIApplication.willResignActiveNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    var raisedAnimation: Animation {
        guard let timing = keyboardTiming, CACurrentMediaTime() - timing.time < 0.12 else {
            return .easeInOut(duration: 0.25)
        }
        // Same UIKit-to-SwiftUI curve mapping as Zen's ComposerInputAnimation.
        switch timing.curve {
        case .easeIn: return .easeIn(duration: timing.duration)
        case .easeOut: return .easeOut(duration: timing.duration)
        case .linear: return .linear(duration: timing.duration)
        case .easeInOut: return .easeInOut(duration: timing.duration)
        @unknown default: return .easeInOut(duration: timing.duration)
        }
    }

    /// The composer asked for focus: raise with the tap instead of waiting for
    /// UIKit's `keyboardWillChangeFrame`, which lands a runloop (and a SwiftUI
    /// commit) later. The expectation expires on its own if no keyboard event
    /// follows, e.g. focus was refused because a modal is presented.
    func expectKeyboard() {
        guard !keyboardVisible, keyboardReservation == 0 else { return }
        keyboardExpected = true
        expectationWatchdog?.cancel()
        expectationWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.keyboardVisible else { return }
            self.keyboardExpected = false
        }
    }

    func cancelKeyboardExpectation() {
        expectationWatchdog?.cancel()
        expectationWatchdog = nil
        if keyboardExpected { keyboardExpected = false }
    }

    func toggle(
        focus: Binding<Bool>,
        actions: [ComposerAttachmentAction] = ComposerAttachmentAction.allCases,
        onAction: @escaping (ComposerAttachmentAction) -> Void
    ) {
        guard !actions.isEmpty else { return }
        if phase == .preparingMenu {
            handoffTask?.cancel()
            handoffTask = nil
            setKeyboardReservation(0, animated: false)
            setKeyboardMenuGlyph(false)
            phase = .idle
            self.focus = nil
            self.onAction = nil
            return
        }
        if phase == .menu {
            close(restoringKeyboard: keyboardReservation > 0)
            return
        }
        guard phase == .idle, let sourceView, let window = sourceView.window else { return }
        self.focus = focus
        self.actions = actions
        self.onAction = onAction
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        let physicalKeyboardHeight: CGFloat
        if keyboardFrame.isNull || KeyboardDockRules.isUndocked(keyboardFrame: keyboardFrame, screenBounds: window.screen.bounds) {
            physicalKeyboardHeight = 0
        } else {
            let overlap = window.bounds.intersection(window.convert(keyboardFrame, from: window.screen.coordinateSpace))
            physicalKeyboardHeight = overlap.isNull ? 0 : overlap.height
        }
        let safeBottom = window.safeAreaInsets.bottom
        // The short shortcut bar of a hardware keyboard can't hold the sheet.
        if focus.wrappedValue, physicalKeyboardHeight - safeBottom >= KeyboardDockRules.minFloatingHeight {
            let reservation = physicalKeyboardHeight - safeBottom
            phase = .preparingMenu
            setKeyboardReservation(reservation, animated: false)
            setKeyboardMenuGlyph(true)
            // Let SwiftUI commit the reservation + .ignoresSafeArea(.keyboard)
            // before UIKit begins dismissing the keyboard, otherwise the two
            // bottom-inset updates race and bounce the composer.
            handoffTask = Task { @MainActor [weak self, weak window] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.phase == .preparingMenu else { return }
                guard let window, self.sourceView?.window === window else {
                    self.finish()
                    return
                }
                self.handoffTask = nil
                window.layoutIfNeeded()
                self.reveal(keyboardHeight: reservation + safeBottom)
                self.focus?.wrappedValue = false
                _ = window.endEditing(true)
            }
        } else {
            // Same plus→X turn as the keyboard path; the panel now floats
            // above the composer so the button stays on screen and closes it.
            setKeyboardMenuGlyph(true)
            reveal(keyboardHeight: nil)
        }
    }

    func cancel() {
        guard phase != .idle else { return }
        presenter?.removeFromWindow()
        finish()
    }

    func detach(_ view: UIView, isSurface: Bool) {
        if isSurface {
            if surfaceView === view { surfaceView = nil }
            return
        }
        guard sourceView === view else { return }
        sourceView = nil
        cancel()
    }

    @objc private func applicationWillResignActive(_ notification: Notification) { cancel() }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard belongsToWindow(notification),
              let window = sourceView?.window,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        keyboardFrame = frame
        cancelKeyboardExpectation()
        if let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber,
           let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber {
            keyboardTiming = (CACurrentMediaTime(), duration.doubleValue,
                              UIView.AnimationCurve(rawValue: curve.intValue) ?? .easeInOut)
        }
        let overlap = window.bounds.intersection(window.convert(frame, from: window.screen.coordinateSpace))
        let visible = !overlap.isNull && overlap.height > window.safeAreaInsets.bottom
        if keyboardVisible != visible { keyboardVisible = visible }
    }

    @objc private func keyboardDidHide(_ notification: Notification) {
        guard belongsToWindow(notification) else { return }
        keyboardFrame = .null
        cancelKeyboardExpectation()
        if keyboardVisible { keyboardVisible = false }
    }

    @objc private func keyboardDidShow(_ notification: Notification) {
        if phase == .restoringKeyboard, belongsToWindow(notification) {
            sourceView?.window?.layoutIfNeeded()
            finish()
        }
    }

    private func belongsToWindow(_ notification: Notification) -> Bool {
        guard let window = sourceView?.window, window.isKeyWindow else { return false }
        if let screen = notification.object as? UIScreen, screen !== window.screen { return false }
        if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? NSNumber {
            return local.boolValue
        }
        return true
    }

    private func reveal(keyboardHeight: CGFloat?) {
        guard let sourceView, let window = sourceView.window else { cancel(); return }
        let overlay = ComposerAttachmentPresenter(source: sourceView, surface: surfaceView, keyboardHeight: keyboardHeight,
            actions: actions,
            onSelect: { [weak self] in self?.select($0) },
            onOutside: { [weak self] restore in self?.close(restoringKeyboard: restore) },
            onInvalidated: { [weak self] in self?.cancel() })
        phase = .menu
        presenter = overlay
        overlay.show(in: window)
    }

    private func select(_ action: ComposerAttachmentAction) {
        let callback = onAction
        let shouldRestore = action == .commands && keyboardReservation > 0
        close(restoringKeyboard: shouldRestore) { callback?(action) }
    }

    private func close(restoringKeyboard: Bool, completion: (() -> Void)? = nil) {
        guard phase == .menu, let presenter else { return }
        phase = .closingMenu
        setKeyboardMenuGlyph(false)
        if !restoringKeyboard, keyboardReservation > 0 {
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeIn(duration: 0.23)) {
                keyboardReservation = 0
            }
        }
        presenter.dismiss { [weak self] in
            guard let self, self.phase == .closingMenu else { return }
            self.presenter = nil
            if restoringKeyboard { self.restoreKeyboard() }
            else { self.finish() }
            completion?()
        }
    }

    private func restoreKeyboard() {
        phase = .restoringKeyboard
        guard let focus, sourceView?.window != nil else { finish(); return }
        focus.wrappedValue = true
        armWatchdog()
    }

    private func armWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            if self.phase == .restoringKeyboard { self.finish() }
        }
    }

    private func finish() {
        handoffTask?.cancel()
        handoffTask = nil
        watchdog?.cancel()
        watchdog = nil
        expectationWatchdog?.cancel()
        expectationWatchdog = nil
        presenter = nil
        phase = .idle
        focus = nil
        onAction = nil
        actions = ComposerAttachmentAction.allCases
        setKeyboardReservation(0, animated: false)
        keyboardExpected = false
        setKeyboardMenuGlyph(false)
    }

    private func setKeyboardReservation(_ value: CGFloat, animated: Bool) {
        guard keyboardReservation != value else { return }
        if animated {
            keyboardReservation = value
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                keyboardReservation = value
            }
        }
    }

    // Zen's ComposerHostView.setKeyboardMenuGlyph. This follows the tap, even
    // while the session is still holding space for the outgoing keyboard.
    //
    // The turn itself is rendered and interpolated by SwiftUI (see
    // ComposerAttachmentGlyph). Rotating the root view of a UIViewRepresentable
    // left SwiftUI's layout pass free to reset/shrink it, which is why the
    // button went blank instead of turning into an X.
    private func setKeyboardMenuGlyph(_ expanded: Bool) {
        guard keyboardGlyphExpanded != expanded else { return }
        keyboardGlyphExpanded = expanded
    }
}

/// The plus that turns into an X while the attachment menu is open.
///
/// Deliberately a plain SwiftUI view: `rotationEffect` interpolates inside the
/// same transaction that flips `keyboardGlyphExpanded`, and the glyph cannot be
/// disturbed by the layout pass of an enclosing representable.
struct ComposerAttachmentGlyph: View {
    @ObservedObject var panel: ComposerAttachmentPanel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PsycheIconView(.plus, size: 25)
            .rotationEffect(.degrees(panel.keyboardGlyphExpanded ? 45 : 0))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: panel.keyboardGlyphExpanded)
    }
}

struct ComposerAttachmentAnchor: UIViewRepresentable {
    let panel: ComposerAttachmentPanel
    var isSurface = false

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.panel = panel
        view.isSurface = isSurface
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.register()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.release(dismantled: true)
    }

    final class Anchor: UIView {
        weak var panel: ComposerAttachmentPanel?
        var isSurface = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { release() }
            else { register() }
        }

        func register() {
            if isSurface { panel?.surfaceView = self }
            else { panel?.sourceView = self }
        }

        func release(dismantled: Bool = false) {
            Task { @MainActor [self, weak panel = panel] in
                guard dismantled || window == nil else { return }
                panel?.detach(self, isSurface: isSurface)
            }
        }
    }
}

/// The same-window panel, fixed content canvas and animation endpoints come
/// from Zen's ComposerMenuPanel and its floating/keyboard presenters.
@MainActor
private final class ComposerAttachmentPresenter: UIViewController {
    private weak var source: UIView?
    private weak var surface: UIView?
    private let keyboardHeight: CGFloat?
    private let actions: [ComposerAttachmentAction]
    private let onSelect: (ComposerAttachmentAction) -> Void
    private let onOutside: (Bool) -> Void
    private let onInvalidated: () -> Void
    private let outside = UIControl()
    private let shadow = UIView()
    private let glass = UIVisualEffectView(effect: nil)
    private let border = UIView()
    private var material: UIVisualEffect?
    private var usesNativeGlass = false
    private var host: UIHostingController<ComposerAttachmentRows>?
    private var animator: UIViewPropertyAnimator?
    private var panelFrame = CGRect.zero
    private var contentSize = CGSize.zero
    private var openedRadius: CGFloat = 0
    private var bottomRadius: CGFloat = 0
    private var windowSize = CGSize.zero

    init(source: UIView, surface: UIView?, keyboardHeight: CGFloat?,
         actions: [ComposerAttachmentAction],
         onSelect: @escaping (ComposerAttachmentAction) -> Void, onOutside: @escaping (Bool) -> Void,
         onInvalidated: @escaping () -> Void) {
        self.source = source
        self.surface = surface
        self.keyboardHeight = keyboardHeight
        self.actions = actions
        self.onSelect = onSelect
        self.onOutside = onOutside
        self.onInvalidated = onInvalidated
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let overlay = ComposerAttachmentOverlay()
        // Both layouts leave the source button live so the plus→X turn stays
        // on screen and closes the menu; only the panel's position differs.
        overlay.source = source
        overlay.passthroughControl = outside
        overlay.onEscape = { [weak self] in self?.onOutside(false) }
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.accessibilityViewIsModal = true
        view = overlay
        outside.accessibilityElementsHidden = true
        outside.addTarget(self, action: #selector(outsideTapped(_:event:)), for: .touchUpInside)
        shadow.isUserInteractionEnabled = false
        shadow.accessibilityElementsHidden = true
        border.isUserInteractionEnabled = false
        border.accessibilityElementsHidden = true
        view.addSubview(outside)
        view.addSubview(shadow)
        view.addSubview(glass)
        view.addSubview(border)
        glass.clipsToBounds = true
        glass.contentView.clipsToBounds = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isViewLoaded,
              previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle,
              !usesNativeGlass else { return }
        applyFallbackChrome(traits: source?.traitCollection ?? traitCollection)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        outside.frame = view.bounds
        if view.window != nil, view.bounds.size != windowSize {
            Task { @MainActor [weak self] in self?.onInvalidated() }
        }
    }

    @objc private func outsideTapped(_ control: UIControl, event: UIEvent?) {
        let restore: Bool
        if keyboardHeight != nil, let surface, let touch = event?.allTouches?.first {
            restore = surface.bounds.contains(touch.location(in: surface))
        } else {
            restore = false
        }
        onOutside(restore)
    }

    func show(in window: UIWindow) {
        loadViewIfNeeded()
        view.frame = window.bounds
        windowSize = window.bounds.size
        overrideUserInterfaceStyle = source?.traitCollection.userInterfaceStyle ?? .unspecified
        let screenRadius = PsycheDisplayGeometry.displayCornerRadius
        let inset = keyboardHeight == nil ? min(8, screenRadius) : 6
        let keyboardSheet = keyboardHeight != nil
        // The floating panel hangs above the composer, aligned to its leading
        // edge, so the plus/X below it reads as the menu's anchor.
        let surfaceFrame = surface.flatMap { $0.window === window ? window.convert($0.bounds, from: $0) : nil }
        let availableWidth = max(1, window.bounds.width - 2 * inset)
        let floatingWidth = min(availableWidth, surfaceFrame?.width ?? availableWidth)
        let width = keyboardSheet ? availableWidth : min(floatingWidth,
            UIFontMetrics(forTextStyle: .body).scaledValue(for: 300, compatibleWith: source?.traitCollection))
        let leading = keyboardSheet ? inset : max(inset, surfaceFrame?.minX ?? inset)
        let availableHeight = max(1, window.bounds.height - window.safeAreaInsets.top - inset)
        let floatingBottom = (surfaceFrame?.minY ?? (window.bounds.height - window.safeAreaInsets.bottom)) - inset
        let maxHeight = keyboardHeight.map { min(availableHeight, max(1, $0 - inset)) }
            ?? max(1, min(availableHeight, floatingBottom - window.safeAreaInsets.top - inset))
        let maximum = CGSize(width: width, height: maxHeight)
        // The keyboard sheet owns the device's bottom corners; the floating
        // panel sits above the composer and borrows the composer's radius.
        bottomRadius = screenRadius
        openedRadius = keyboardSheet
            ? max(0, screenRadius - inset)
            : min(max(0, screenRadius - inset), PsycheComposerGeometry.cornerRadius)

        configureSurface()

        let content = UIHostingController(rootView: ComposerAttachmentRows(
            maximum: maximum, keyboardSheet: keyboardSheet, radius: openedRadius,
            actions: actions, onSelect: onSelect))
        host = content
        if #available(iOS 16.4, *) { content.safeAreaRegions = [] }
        content.view.backgroundColor = .clear
        addChild(content)
        glass.contentView.addSubview(content.view)
        content.didMove(toParent: self)
        contentSize = CGSize(width: width, height: keyboardSheet ? maxHeight :
            min(maxHeight, ceil(content.sizeThatFits(in: maximum).height)))
        let bottom = keyboardSheet ? window.bounds.height - inset : floatingBottom
        panelFrame = CGRect(x: leading, y: bottom - contentSize.height,
                            width: width, height: contentSize.height)
        beginAppearanceTransition(true, animated: false)
        window.addSubview(view)
        endAppearanceTransition()
        glass.isUserInteractionEnabled = false

        if keyboardSheet {
            glass.effect = material
            place(panelFrame.offsetBy(dx: 0, dy: keyboardHeight ?? 0), radius: openedRadius)
            animate(duration: 0.28, timing: UICubicTimingParameters(animationCurve: .easeOut)) {
                self.place(self.panelFrame, radius: self.openedRadius)
            } completion: { [weak self] in self?.didReveal() }
        } else {
            let origin = sourceFrame
            let radius = min(origin.width, origin.height) / 2
            place(origin, radius: radius, alpha: 0, scale: contentScale(fitting: origin))
            animate(duration: 0.44, timing: UISpringTimingParameters(dampingRatio: 0.72)) {
                self.glass.effect = self.material
                self.place(self.panelFrame, radius: self.openedRadius)
            } completion: { [weak self] in self?.didReveal() }
        }
    }

    func dismiss(completion: @escaping () -> Void) {
        stopAnimation()
        glass.isUserInteractionEnabled = false
        if let keyboardHeight {
            animate(duration: 0.23, timing: UICubicTimingParameters(animationCurve: .easeIn)) {
                self.place(self.panelFrame.offsetBy(dx: 0, dy: keyboardHeight), radius: self.openedRadius)
            } completion: { [weak self] in self?.removeFromWindow(); completion() }
        } else {
            let origin = sourceFrame
            animate(duration: 0.44, timing: UISpringTimingParameters(dampingRatio: 0.72)) {
                self.place(origin, radius: min(origin.width, origin.height) / 2,
                           alpha: 0, scale: self.contentScale(fitting: origin))
                self.glass.effect = nil
            } completion: { [weak self] in self?.removeFromWindow(); completion() }
        }
    }

    func removeFromWindow() {
        stopAnimation()
        guard viewIfLoaded?.superview != nil else { return }
        beginAppearanceTransition(false, animated: false)
        view.removeFromSuperview()
        endAppearanceTransition()
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
        if source?.window != nil { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
    }

    private var sourceFrame: CGRect {
        guard let source, source.window === view.window else { return panelFrame }
        return view.convert(source.bounds, from: source)
    }

    private func contentScale(fitting frame: CGRect) -> CGFloat {
        min(1, min(frame.width / max(1, contentSize.width), frame.height / max(1, contentSize.height)))
    }

    private func configureSurface() {
        let traits = source?.traitCollection ?? view.traitCollection
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            usesNativeGlass = true
            material = UIGlassEffect(style: .regular)
            glass.backgroundColor = .clear
        } else if reduceTransparency {
            usesNativeGlass = false
            material = nil
            glass.backgroundColor = PsycheUIColors.bgElevatedPrimary
        } else {
            usesNativeGlass = false
            material = UIBlurEffect(style: .systemUltraThinMaterial)
            glass.backgroundColor = .clear
        }
        applyFallbackChrome(traits: traits)
    }

    /// Mirrors `PsycheFloatingGlassSheetModifier`: native iOS 26 glass supplies its
    /// own shadow and rim; the opaque (Reduce Transparency) and material fallbacks
    /// draw a soft shadow and a single hairline border inside the rounded shape.
    private func applyFallbackChrome(traits: UITraitCollection) {
        shadow.isHidden = usesNativeGlass
        border.isHidden = usesNativeGlass
        border.layer.borderWidth = PsycheSpacing.px
        let borderColor: UIColor
        if UIAccessibility.isReduceTransparencyEnabled {
            borderColor = PsycheUIColors.borderDefault.resolvedColor(with: traits)
        } else {
            borderColor = traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.16)
                : UIColor.black.withAlphaComponent(0.10)
        }
        border.layer.borderColor = borderColor.cgColor
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = traits.userInterfaceStyle == .dark ? 0.32 : 0.14
        shadow.layer.shadowRadius = 18
        shadow.layer.shadowOffset = CGSize(width: 0, height: 8)
    }

    private func place(_ frame: CGRect, radius: CGFloat, alpha: CGFloat = 1, scale: CGFloat = 1) {
        glass.frame = frame
        shadow.frame = frame
        border.frame = frame
        if #available(iOS 26.0, *) {
            let lower = alpha == 0 ? radius : bottomRadius
            glass.cornerConfiguration = .uniformEdges(topRadius: .fixed(Double(radius)),
                                                       bottomRadius: .fixed(Double(lower)))
        } else {
            glass.layer.cornerRadius = radius
            glass.layer.cornerCurve = .continuous
        }
        border.layer.cornerRadius = radius
        border.layer.cornerCurve = .continuous
        let shadowRadius = max(radius, bottomRadius)
        shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds, cornerRadius: shadowRadius).cgPath
        border.alpha = alpha
        shadow.alpha = alpha
        host?.view.bounds = CGRect(origin: .zero, size: contentSize)
        host?.view.center = CGPoint(x: frame.width / 2, y: frame.height / 2)
        host?.view.transform = CGAffineTransform(scaleX: scale, y: scale)
        host?.view.alpha = alpha
    }

    private func didReveal() {
        glass.isUserInteractionEnabled = true
        UIAccessibility.post(notification: .layoutChanged, argument: host?.view)
    }

    private func stopAnimation() {
        guard let current = animator else { return }
        animator = nil
        if current.state == .active {
            current.stopAnimation(false)
            current.finishAnimation(at: .current)
        }
    }

    private func animate(duration: TimeInterval, timing: UITimingCurveProvider,
                         changes: @escaping () -> Void, completion: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(changes)
            completion()
            return
        }
        let animation = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animation.addAnimations(changes)
        animation.addCompletion { [weak self] position in
            guard position == .end else { return }
            self?.animator = nil
            completion()
        }
        animator = animation
        animation.startAnimation()
    }
}

private final class ComposerAttachmentOverlay: UIView {
    weak var source: UIView?
    weak var passthroughControl: UIControl?
    var onEscape: (() -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        if let passthroughControl, target === passthroughControl, let source, source.window === window,
           convert(source.bounds, from: source).contains(point) {
            return nil
        }
        return target
    }

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }
}

private struct ComposerAttachmentRows: View {
    let maximum: CGSize
    let keyboardSheet: Bool
    let radius: CGFloat
    let actions: [ComposerAttachmentAction]
    let onSelect: (ComposerAttachmentAction) -> Void

    @ScaledMetric(relativeTo: .body) private var iconDiameter: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var floatingRowHeight: CGFloat = 64

    private var iconCenter: CGFloat { max(radius, iconDiameter / 2 + 12) }
    private var rowHeight: CGFloat {
        keyboardSheet
            ? max(iconDiameter + 8, (maximum.height - 2 * iconCenter) / CGFloat(max(1, actions.count - 1)))
            : floatingRowHeight
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .font(PsycheTypography.bodyLarge)
        .foregroundStyle(PsycheColors.textPrimary)
        .buttonStyle(.plain)
        .frame(width: maximum.width)
        .frame(height: keyboardSheet ? maximum.height : nil)
        .frame(maxHeight: maximum.height)
        .fixedSize(horizontal: false, vertical: !keyboardSheet)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer-action-menu")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(actions, id: \.self) { action in
                Button { onSelect(action) } label: {
                    HStack(spacing: 12) {
                        PsycheIconView(action.icon, size: 25)
                            .frame(width: iconDiameter, height: iconDiameter)
                            .background(Color(uiColor: .secondarySystemFill), in: Circle())
                            .accessibilityHidden(true)
                        Text(action.title)
                        Spacer(minLength: 0)
                        PsycheIconView(.chevronRight, size: 14)
                            .accessibilityHidden(true)
                    }
                    .padding(.leading, iconCenter - iconDiameter / 2)
                    .padding(.trailing, 24)
                    .padding(.vertical, 4)
                    .frame(minHeight: rowHeight)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(.vertical, max(0, iconCenter - rowHeight / 2))
    }
}
