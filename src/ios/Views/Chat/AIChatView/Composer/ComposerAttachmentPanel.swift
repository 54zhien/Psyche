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
    private var presenter: ComposerAttachmentMenuPresenting?
    private var focus: Binding<Bool>?
    private var onAction: ((ComposerAttachmentAction) -> Void)?
    private var actions: [ComposerAttachmentAction] = ComposerAttachmentAction.allCases
    private var keyboardFrame = CGRect.null
    // Height above the window's bottom safe area occupied by the compact menu.
    private var menuReservation: CGFloat = 0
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
        // Keep the composer in the same coordinate space while UIKit exchanges
        // the real keyboard for the compact panel, and back again on restore.
        let nextReservation: CGFloat?
        if phase == .menu, !visible, menuReservation > 0 {
            nextReservation = menuReservation
        } else if phase == .restoringKeyboard, visible {
            nextReservation = max(0, overlap.height - window.safeAreaInsets.bottom)
        } else {
            nextReservation = nil
        }
        if let nextReservation, nextReservation != keyboardReservation {
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : raisedAnimation) {
                keyboardReservation = nextReservation
            }
        }
    }

    @objc private func keyboardDidHide(_ notification: Notification) {
        guard belongsToWindow(notification) else { return }
        keyboardFrame = .null
        cancelKeyboardExpectation()
        if keyboardVisible { keyboardVisible = false }
        if phase == .menu, menuReservation > 0, keyboardReservation != menuReservation {
            setKeyboardReservation(menuReservation, animated: false)
        }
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
        let overlay: ComposerAttachmentMenuPresenting
        if let keyboardHeight {
            overlay = ComposerAttachmentKeyboardPresenter(
                keyboardHeight: keyboardHeight,
                surfaceView: surfaceView,
                actions: actions,
                onSelect: { [weak self] in self?.select($0) },
                onOutside: { [weak self] restore in self?.close(restoringKeyboard: restore) },
                onMeasured: { [weak self, weak window] height in
                    guard let window else { return }
                    self?.menuReservation = max(1, height + PsycheMetrics.Composer.raisedMarginH - window.safeAreaInsets.bottom)
                },
                onInvalidated: { [weak self] in self?.cancel() })
        } else {
            overlay = ComposerAttachmentFloatingPresenter(
                sourceView: sourceView,
                alignmentView: surfaceView,
                actions: actions,
                onSelect: { [weak self] in self?.select($0) },
                onOutside: { [weak self] in self?.close(restoringKeyboard: false) },
                onInvalidated: { [weak self] in self?.cancel() })
        }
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
        menuReservation = 0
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
        PsycheIconView(.plus, size: PsycheIconMetrics.prominent)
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

/// Shared glass surface for both plus-menu presentations. Native Liquid Glass
/// on iOS 26, a standard system material on earlier versions, and
/// an opaque fill when Reduce Transparency is on. `showMaterial` flips the
/// effect itself (not the hierarchy alpha) so UIKit materializes /
/// dematerializes the glass the way Zen's `ComposerMenuPanel` does.
@MainActor
private final class ComposerAttachmentGlassSurface {
    let glass: UIVisualEffectView
    private let material: UIVisualEffect?
    private let mode: Mode

    private enum Mode { case nativeGlass, material, opaque }

    init() {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !UIAccessibility.isReduceTransparencyEnabled {
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = false
            material = effect
            mode = .nativeGlass
        } else if UIAccessibility.isReduceTransparencyEnabled || MacOS27GlassWorkaround.isActive {
            material = nil
            mode = .opaque
        } else {
            material = UIBlurEffect(style: .systemMaterial)
            mode = .material
        }
        glass = UIVisualEffectView(effect: nil)
        glass.contentView.clipsToBounds = true
    }

    func apply(radius: CGFloat) {
        let clamped = max(0, radius)
        if #available(iOS 26.0, *) {
            glass.cornerConfiguration = .corners(radius: .fixed(Double(clamped)))
        } else {
            glass.layer.cornerRadius = clamped
            glass.layer.cornerCurve = .continuous
            glass.clipsToBounds = true
        }
    }

    func showMaterial(_ visible: Bool) {
        switch mode {
        case .nativeGlass:
            glass.effect = visible ? material : nil
        case .material:
            glass.effect = visible ? material : nil
            glass.backgroundColor = .clear
        case .opaque:
            glass.backgroundColor = visible ? PsycheUIColors.bgElevatedPrimary : .clear
        }
    }
}

/// The floating panel: each level owns its material, and the content scales on
/// a fixed layout canvas so opening does not reflow labels or change their
/// final alignment. Port of Zen's `ComposerMenuPanel`.
@MainActor
private final class ComposerAttachmentMenuPanel {
    let surface = ComposerAttachmentGlassSurface()
    var glass: UIVisualEffectView { surface.glass }
    let content: UIHostingController<ComposerAttachmentRows>
    private let expandedRadius: CGFloat
    private(set) var contentSize = CGSize.zero

    init(rootView: ComposerAttachmentRows, expandedRadius: CGFloat) {
        self.expandedRadius = expandedRadius
        content = UIHostingController(rootView: rootView)
        content.view.backgroundColor = .clear
        if #available(iOS 16.4, *) { content.safeAreaRegions = [] }
        surface.apply(radius: expandedRadius)
    }

    func install(in parent: UIViewController) {
        parent.addChild(content)
        parent.view.addSubview(glass)
        glass.contentView.addSubview(content.view)
        content.didMove(toParent: parent)
    }

    func measure(in maximumSize: CGSize) -> CGSize {
        let fitted = content.sizeThatFits(in: maximumSize)
        contentSize = CGSize(width: maximumSize.width, height: min(maximumSize.height, ceil(fitted.height)))
        return contentSize
    }

    func showMaterial(_ visible: Bool) {
        surface.showMaterial(visible)
    }

    func place(_ frame: CGRect, radius: CGFloat? = nil, contentAlpha: CGFloat = 1,
               contentScale: CGFloat = 1) {
        glass.frame = frame
        surface.apply(radius: radius ?? expandedRadius)
        content.view.bounds = CGRect(origin: .zero, size: contentSize)
        content.view.center = CGPoint(x: frame.width / 2, y: frame.height / 2)
        content.view.transform = CGAffineTransform(scaleX: contentScale, y: contentScale)
        content.view.alpha = contentAlpha
    }

    func remove() {
        content.willMove(toParent: nil)
        content.view.removeFromSuperview()
        content.removeFromParent()
        glass.removeFromSuperview()
    }
}

@MainActor
private protocol ComposerAttachmentMenuPresenting: AnyObject {
    func show(in window: UIWindow)
    func dismiss(completion: @escaping () -> Void)
    func removeFromWindow()
}

// MARK: - Floating plus menu (port of Zen ComposerActionMenuPresenter)

/// Floating plus menu, ported 1:1 from Zen's `ComposerActionMenuPresenter`:
/// anchored to the display's lower-left arc (8pt inset, radius
/// `screenRadius - 8` so its bottom corner is concentric with the display
/// corner, width `min(window - 16, 300)`, height capped at 65% of the window),
/// expands from the plus button's circular frame with the 0.44s / 0.72 spring
/// while UIKit materializes the glass, and collapses into the composer's
/// lower-left corner arc — fading the material with a 0.12s linear animator as
/// the glass reaches the circle. No secondary detail pages.
@MainActor
private final class ComposerAttachmentFloatingPresenter: UIViewController, ComposerAttachmentMenuPresenting {
    private weak var sourceView: UIView?
    private weak var alignmentView: UIView?
    private let actions: [ComposerAttachmentAction]
    private let onSelect: (ComposerAttachmentAction) -> Void
    private let onOutside: () -> Void
    private let onInvalidated: () -> Void
    private let outside = UIControl()
    private var rootPanel: ComposerAttachmentMenuPanel?
    private var rootMenuCornerRadius: CGFloat = 0
    private var placementFrame = CGRect.zero
    private var rootFrame = CGRect.zero
    private var isClosing = false
    private var isTransitioning = false
    private var animator: UIViewPropertyAnimator?
    private var collapseDisplayLink: CADisplayLink?
    private var collapsingCircle: CGRect?
    private var collapseStartSize = CGSize.zero
    private var circleFadeAnimator: UIViewPropertyAnimator?
    private var isFadingCircle = false
    private var hasFinishedCollapse = false
    private var hasFinishedFade = false
    private var dismissCompletion: (() -> Void)?
    private let menuMotionDuration: TimeInterval = 0.44
    private let menuMotionDamping: CGFloat = 0.72

    init(sourceView: UIView, alignmentView: UIView?, actions: [ComposerAttachmentAction],
         onSelect: @escaping (ComposerAttachmentAction) -> Void,
         onOutside: @escaping () -> Void,
         onInvalidated: @escaping () -> Void) {
        self.sourceView = sourceView
        self.alignmentView = alignmentView
        self.actions = actions
        self.onSelect = onSelect
        self.onOutside = onOutside
        self.onInvalidated = onInvalidated
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let overlay = ComposerAttachmentMenuOverlay()
        overlay.presenter = self
        overlay.backgroundColor = .clear
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.accessibilityViewIsModal = true
        view = overlay
        outside.accessibilityElementsHidden = true
        outside.addTarget(self, action: #selector(closeFromOutside), for: .touchUpInside)
        view.addSubview(outside)
    }

    private func makePanel() -> ComposerAttachmentMenuPanel {
        ComposerAttachmentMenuPanel(
            rootView: ComposerAttachmentRows(
                maximum: placementFrame.size,
                actions: actions,
                onSelect: onSelect),
            expandedRadius: rootMenuCornerRadius)
    }

    func show(in window: UIWindow) {
        loadViewIfNeeded()
        guard let placement = placement(in: window) else { return }
        placementFrame = placement
        rootMenuCornerRadius = cornerRadius(in: window)
        overrideUserInterfaceStyle = sourceView?.traitCollection.userInterfaceStyle ?? .unspecified
        view.frame = window.bounds
        let root = makePanel()
        root.showMaterial(false)
        rootPanel = root
        root.install(in: self)
        beginAppearanceTransition(true, animated: false)
        window.addSubview(view)
        rootFrame = fittedFrame(for: root)
        view.layoutIfNeeded()
        endAppearanceTransition()
        guard view.superview != nil else { return }
        root.content.view.isUserInteractionEnabled = false
        root.place(sourceFrame, radius: sourceRadius, contentAlpha: 0,
                   contentScale: contentScale(fitting: sourceFrame))
        root.glass.layoutIfNeeded()
        isTransitioning = true
        expand(root)
    }

    private func expand(_ root: ComposerAttachmentMenuPanel) {
        animate(duration: menuMotionDuration, dampingRatio: menuMotionDamping) {
            root.showMaterial(true)
            root.place(self.rootFrame)
        } completion: { [weak self] in
            guard let self, !self.isClosing else { return }
            self.isTransitioning = false
            root.content.view.isUserInteractionEnabled = true
            UIAccessibility.post(notification: .layoutChanged, argument: root.content.view)
        }
    }

    private func contentScale(fitting frame: CGRect) -> CGFloat {
        let size = rootPanel?.contentSize ?? rootFrame.size
        return min(1, min(frame.width / max(1, size.width),
                          frame.height / max(1, size.height)))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        outside.frame = view.bounds
        guard let window = view.window, let nextPlacement = placement(in: window),
              nextPlacement != placementFrame else { return }
        // A moving keyboard or rotation invalidates the source geometry. Close
        // without moving or reparenting the retained editor to chase that change.
        close(animated: false)
    }

    private func cornerRadius(in window: UIWindow) -> CGFloat {
        let inset = min(8, windowCornerRadius(in: window))
        let screenRadius = windowCornerRadius(in: window)
        if screenRadius > inset {
            return screenRadius - inset
        }
        return 34
    }

    private func windowCornerRadius(in window: UIWindow) -> CGFloat {
        let screenRadius = PsycheDisplayGeometry.displayCornerRadius
        return screenRadius > 0 ? screenRadius : min(34, min(window.bounds.width, window.bounds.height) / 2)
    }

    private func placement(in window: UIWindow) -> CGRect? {
        guard let sourceView else { return nil }
        // Equal left/bottom inset and R-inset preserve the display's lower-left
        // arc center. Composer-relative placement cannot satisfy that geometry.
        let screenRadius = PsycheDisplayGeometry.displayCornerRadius
        let inset = screenRadius > 0 ? min(8, screenRadius) : 8
        let left = window.bounds.minX + inset
        let bottom = window.bounds.maxY - inset
        let width = min(window.bounds.width - 2 * inset,
            UIFontMetrics(forTextStyle: .body).scaledValue(for: 300, compatibleWith: sourceView.traitCollection))
        let height = min(window.bounds.height * 0.65, bottom - window.safeAreaInsets.top - 8)
        return CGRect(x: left, y: bottom - height, width: width, height: height)
    }

    private func fittedFrame(for panel: ComposerAttachmentMenuPanel) -> CGRect {
        let target = placementFrame
        let size = panel.measure(in: target.size)
        return view.convert(CGRect(x: target.minX, y: target.maxY - size.height,
            width: size.width, height: size.height), from: view.window)
    }

    private var sourceFrame: CGRect {
        guard let sourceView else { return .zero }
        return view.convert(sourceView.bounds, from: sourceView)
    }

    private var sourceRadius: CGFloat { min(sourceFrame.width, sourceFrame.height) / 2 }

    /// Follow the composer's lower-left arc when dismissing the panel.
    private var dismissalCircle: CGRect {
        guard let alignmentView else { return sourceFrame }
        let bounds = alignmentView.bounds
        let radius = min(PsycheComposerGeometry.cornerRadius, min(bounds.width, bounds.height) / 2)
        guard radius.isFinite, radius > 0 else { return sourceFrame }
        let diameter = min(2 * radius, min(bounds.width, bounds.height))
        let circle = CGRect(x: bounds.minX, y: bounds.maxY - diameter,
                            width: diameter, height: diameter)
        return view.convert(circle, from: alignmentView)
    }

    fileprivate func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard view.bounds.contains(point) else { return nil }
        if isClosing { return view }
        if isTransitioning { return rootFrame.contains(point) ? view : outside }
        if let root = rootPanel, root.glass.frame.contains(point) {
            return root.glass.hitTest(root.glass.convert(point, from: view), with: event)
        }
        return outside
    }

    @objc private func closeFromOutside() { onOutside() }

    fileprivate func escape() { onOutside() }

    func dismiss(completion: @escaping () -> Void) {
        dismissCompletion = completion
        close(animated: true)
    }

    private func close(animated: Bool) {
        guard !isClosing || !animated else { return }
        if viewIfLoaded?.superview == nil {
            isClosing = true
            finishDismissal()
            return
        }
        if !animated {
            isClosing = true
            stopAnimator()
            finishDismissal()
            return
        }
        isClosing = true
        rootPanel?.content.view.isUserInteractionEnabled = false
        stopAnimator()
        collapse()
    }

    private func collapse() {
        let circle = dismissalCircle
        let radius = min(circle.width, circle.height) / 2
        collapsingCircle = circle
        collapseStartSize = rootPanel?.glass.bounds.size ?? circle.size
        if !UIAccessibility.isReduceMotionEnabled {
            let link = CADisplayLink(target: self, selector: #selector(collapseDidAdvance(_:)))
            collapseDisplayLink = link
            link.add(to: .main, forMode: .common)
        }
        animate(duration: menuMotionDuration, dampingRatio: menuMotionDamping) {
            // Keep the first part visible; the late material fade has its own animator.
            self.rootPanel?.showMaterial(true)
            self.rootPanel?.place(circle, radius: radius,
                contentAlpha: 0, contentScale: self.contentScale(fitting: circle))
        } completion: { [weak self] in
            guard let self else { return }
            self.hasFinishedCollapse = true
            self.fadeMaterial()
            self.finishIfCollapsedAndFaded()
        }
    }

    @objc private func collapseDidAdvance(_ link: CADisplayLink) {
        guard viewIfLoaded?.window != nil else {
            stopAnimator()
            finishDismissal()
            return
        }
        guard !isFadingCircle, let circle = collapsingCircle,
              let size = rootPanel?.glass.layer.presentation()?.bounds.size,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return }
        // Read displayed size only; never replay a glass backing layer's frame.
        let remainingWidth = abs(size.width - circle.width)
        let remainingHeight = abs(size.height - circle.height)
        let tolerance = 1 / max(1, view.window?.screen.scale ?? 1)
        let widthThreshold = max(tolerance, abs(collapseStartSize.width - circle.width) * 0.10)
        let heightThreshold = max(tolerance, abs(collapseStartSize.height - circle.height) * 0.10)
        if remainingWidth <= widthThreshold, remainingHeight <= heightThreshold {
            fadeMaterial()
        }
    }

    private func fadeMaterial() {
        guard !isFadingCircle else { return }
        isFadingCircle = true
        collapseDisplayLink?.invalidate()
        collapseDisplayLink = nil
        let changes: () -> Void = {
            // Apple's dematerialization path: leave the effect view at alpha 1.
            self.rootPanel?.showMaterial(false)
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(changes)
            hasFinishedFade = true
            finishIfCollapsedAndFaded()
            return
        }
        let fade = UIViewPropertyAnimator(duration: 0.12, curve: .linear, animations: changes)
        circleFadeAnimator = fade
        fade.addCompletion { [weak self] position in
            guard let self, position == .end else { return }
            self.circleFadeAnimator = nil
            self.hasFinishedFade = true
            self.finishIfCollapsedAndFaded()
        }
        fade.startAnimation()
    }

    private func finishIfCollapsedAndFaded() {
        guard hasFinishedCollapse, hasFinishedFade else { return }
        finishDismissal()
    }

    private func stopAnimator() {
        guard let current = animator else { return }
        animator = nil
        guard current.state == .active else { return }
        // UIKit freezes every animated view property in its own coordinate
        // space. Replaying a glass backing layer's frame can move the panel.
        current.stopAnimation(false)
        current.finishAnimation(at: .current)
    }

    private func animate(duration: TimeInterval, dampingRatio: CGFloat, _ changes: @escaping () -> Void,
                         completion: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(changes)
            completion()
        } else {
            let animation = UIViewPropertyAnimator(duration: duration,
                dampingRatio: dampingRatio, animations: changes)
            animator = animation
            animation.addCompletion { [weak self] position in
                guard position == .end else { return }
                self?.animator = nil
                completion()
            }
            animation.startAnimation()
        }
    }

    private func finishDismissal() {
        circleFadeAnimator?.stopAnimation(true)
        circleFadeAnimator = nil
        collapseDisplayLink?.invalidate()
        collapseDisplayLink = nil
        collapsingCircle = nil
        if viewIfLoaded?.superview != nil {
            beginAppearanceTransition(false, animated: false)
            view.removeFromSuperview()
            endAppearanceTransition()
        }
        rootPanel?.remove()
        rootPanel = nil
        isTransitioning = false
        let completion = dismissCompletion
        dismissCompletion = nil
        if let completion {
            completion()
        } else {
            // Self-initiated close (layout/placement invalidation): the panel
            // still believes the menu is open, so hand control back to it.
            onInvalidated()
        }
        if sourceView?.window != nil {
            UIAccessibility.post(notification: .layoutChanged, argument: sourceView)
        }
    }

    func removeFromWindow() {
        stopAnimator()
        circleFadeAnimator?.stopAnimation(true)
        circleFadeAnimator = nil
        collapseDisplayLink?.invalidate()
        collapseDisplayLink = nil
        collapsingCircle = nil
        isClosing = true
        if viewIfLoaded?.superview != nil {
            beginAppearanceTransition(false, animated: false)
            view.removeFromSuperview()
            endAppearanceTransition()
        }
        rootPanel?.remove()
        rootPanel = nil
        isTransitioning = false
    }
}

@MainActor
private final class ComposerAttachmentMenuOverlay: UIView {
    weak var presenter: ComposerAttachmentFloatingPresenter?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        presenter?.hitTest(point, with: event)
    }

    override func accessibilityPerformEscape() -> Bool {
        presenter?.escape()
        return true
    }
}

// MARK: - Keyboard-attached plus sheet

/// While the software keyboard is up, the compact sheet occupies its vacated
/// region. It slides from the bottom while the composer follows its height.
@MainActor
private final class ComposerAttachmentKeyboardPresenter: UIViewController, ComposerAttachmentMenuPresenting {
    private let keyboardHeight: CGFloat
    private weak var surfaceView: UIView?
    private let actions: [ComposerAttachmentAction]
    private let onSelect: (ComposerAttachmentAction) -> Void
    private let onOutside: (Bool) -> Void
    private let onMeasured: (CGFloat) -> Void
    private let onInvalidated: () -> Void
    private let outside = UIControl()
    private let surface = ComposerAttachmentGlassSurface()
    private var content: UIHostingController<ComposerAttachmentRows>?
    private var cornerRadius: CGFloat = 0
    private var panelFrame = CGRect.zero
    private var windowSize = CGSize.zero
    private var isClosing = false
    private var didDismiss = false
    private var animator: UIViewPropertyAnimator?
    private var dismissCompletion: (() -> Void)?

    init(keyboardHeight: CGFloat, surfaceView: UIView?, actions: [ComposerAttachmentAction],
         onSelect: @escaping (ComposerAttachmentAction) -> Void,
         onOutside: @escaping (Bool) -> Void,
         onMeasured: @escaping (CGFloat) -> Void,
         onInvalidated: @escaping () -> Void) {
        self.keyboardHeight = keyboardHeight
        self.surfaceView = surfaceView
        self.actions = actions
        self.onSelect = onSelect
        self.onOutside = onOutside
        self.onMeasured = onMeasured
        self.onInvalidated = onInvalidated
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let overlay = ComposerAttachmentKeyboardOverlay()
        overlay.onEscape = { [weak self] in self?.onOutside(false) }
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.accessibilityViewIsModal = true
        view = overlay
        outside.accessibilityElementsHidden = true
        outside.addTarget(self, action: #selector(outsideTapped(_:event:)), for: .touchUpInside)
        view.addSubview(outside)
        view.addSubview(surface.glass)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        outside.frame = view.bounds
        if view.window != nil, view.bounds.size != windowSize {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onInvalidated()
            }
        }
    }

    @objc private func outsideTapped(_ control: UIControl, event: UIEvent?) {
        let restore: Bool
        if let surfaceView, let touch = event?.allTouches?.first {
            restore = surfaceView.bounds.contains(touch.location(in: surfaceView))
        } else {
            restore = false
        }
        onOutside(restore)
    }

    func show(in window: UIWindow) {
        loadViewIfNeeded()
        overrideUserInterfaceStyle = surfaceView?.traitCollection.userInterfaceStyle ?? .unspecified
        view.frame = window.bounds
        windowSize = window.bounds.size
        let inset = PsycheMetrics.Composer.raisedMarginH
        let screenRadius = PsycheDisplayGeometry.displayCornerRadius
        cornerRadius = screenRadius > inset ? screenRadius - inset : 34
        let width = max(1, window.bounds.width - 2 * inset)
        let maximum = CGSize(width: width, height: max(1, keyboardHeight - 2 * inset))

        let hosting = UIHostingController(rootView: ComposerAttachmentRows(
            maximum: maximum,
            actions: actions, onSelect: onSelect))
        hosting.view.backgroundColor = .clear
        if #available(iOS 16.4, *) { hosting.safeAreaRegions = [] }
        let fitted = hosting.sizeThatFits(in: maximum)
        let height = min(maximum.height, max(1, ceil(fitted.height)))
        panelFrame = CGRect(x: window.bounds.minX + inset, y: window.bounds.maxY - inset - height,
                            width: width, height: height)
        onMeasured(height)
        content = hosting
        addChild(hosting)
        surface.glass.contentView.addSubview(hosting.view)
        hosting.didMove(toParent: self)

        surface.apply(radius: cornerRadius)
        surface.showMaterial(true)
        surface.glass.isUserInteractionEnabled = false
        surface.glass.frame = panelFrame
        hosting.view.bounds = CGRect(origin: .zero, size: panelFrame.size)
        hosting.view.center = CGPoint(x: panelFrame.width / 2, y: panelFrame.height / 2)

        beginAppearanceTransition(true, animated: false)
        window.addSubview(view)
        endAppearanceTransition()
        view.layoutIfNeeded()

        if UIAccessibility.isReduceMotionEnabled {
            finishReveal()
            return
        }
        surface.glass.transform = CGAffineTransform(translationX: 0, y: panelFrame.height + inset)
        let animation = UIViewPropertyAnimator(duration: 0.28, curve: .easeOut) { [weak self] in
            self?.surface.glass.transform = .identity
        }
        animator = animation
        animation.addCompletion { [weak self] position in
            guard let self, position == .end, !self.isClosing else { return }
            self.animator = nil
            self.finishReveal()
        }
        animation.startAnimation()
    }

    private func finishReveal() {
        surface.glass.isUserInteractionEnabled = true
        UIAccessibility.post(notification: .layoutChanged, argument: content?.view)
    }

    func dismiss(completion: @escaping () -> Void) {
        guard !didDismiss else { completion(); return }
        dismissCompletion = completion
        if let animator, animator.state == .active {
            animator.stopAnimation(false)
            animator.finishAnimation(at: .current)
            self.animator = nil
        }
        guard !UIAccessibility.isReduceMotionEnabled, viewIfLoaded?.superview != nil else {
            removeFromWindow()
            return
        }
        guard !isClosing else { return }
        isClosing = true
        surface.glass.isUserInteractionEnabled = false
        let animation = UIViewPropertyAnimator(duration: 0.23, curve: .easeIn) { [weak self] in
            guard let self else { return }
            self.surface.glass.transform = CGAffineTransform(translationX: 0, y: self.panelFrame.height + PsycheMetrics.Composer.raisedMarginH)
        }
        animator = animation
        animation.addCompletion { [weak self] position in
            guard let self, position == .end else { return }
            self.animator = nil
            self.removeFromWindow()
        }
        animation.startAnimation()
    }

    func removeFromWindow() {
        guard !didDismiss else { return }
        didDismiss = true
        animator?.stopAnimation(true)
        animator = nil
        if viewIfLoaded?.superview != nil {
            beginAppearanceTransition(false, animated: false)
            view.removeFromSuperview()
            endAppearanceTransition()
        }
        if let hosting = content {
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
        }
        content = nil
        let completion = dismissCompletion
        dismissCompletion = nil
        completion?()
        if surfaceView?.window != nil {
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }
}

@MainActor
private final class ComposerAttachmentKeyboardOverlay: UIView {
    var onEscape: (() -> Void)?

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }
}

private struct ComposerAttachmentRows: View {
    let maximum: CGSize
    let actions: [ComposerAttachmentAction]
    let onSelect: (ComposerAttachmentAction) -> Void

    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var arrowSize: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 54
    private let sideInset: CGFloat = 20
    private let labelGap: CGFloat = 14

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows.fixedSize(horizontal: false, vertical: true)
            ScrollView { rows }
        }
        .font(PsycheTypography.bodyLarge)
        .foregroundStyle(PsycheColors.textPrimary)
        .buttonStyle(.plain)
        .frame(width: maximum.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer-action-menu")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(PsycheColors.textTertiary)
                .frame(width: 44, height: 5)
                .padding(.top, 10)
                .frame(height: 30, alignment: .top)
                .accessibilityHidden(true)

            ForEach(actions, id: \.self) { action in
                Button { onSelect(action) } label: {
                    HStack(spacing: labelGap) {
                        PsycheIconView(action.icon, size: iconSize)
                            .frame(width: iconColumn)
                            .accessibilityHidden(true)
                        Text(action.title)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        PsycheIconView(.chevronRight, size: arrowSize)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, sideInset)
                    .padding(.vertical, 8)
                    .frame(minHeight: rowHeight)
                    .contentShape(Rectangle())
                }
                .overlay(alignment: .bottom) {
                    if action != actions.last {
                        Rectangle()
                            .fill(PsycheColors.separator)
                            .frame(height: 1 / displayScale)
                            .padding(.leading, sideInset + iconColumn + labelGap)
                            .padding(.trailing, sideInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.bottom, 10)
    }
}
