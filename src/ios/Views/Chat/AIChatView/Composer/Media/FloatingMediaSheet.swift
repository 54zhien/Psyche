//
//  FloatingMediaSheet.swift
//  Psyche - floating media sheet presentation (AIChatView composer)
//
//  Shared presentation plumbing for the custom photo-library and camera
//  sheets. Both are floating glass cards layered above the entire app window
//  (not system `.sheet` half-sheets and not full-screen covers) so they can sit
//  over the composer and rooms alike: inset from every display edge with
//  concentric corner radii, a dimming backdrop, keyboard immunity, and
//  UIKit-driven spring present / ease-in dismiss transitions (a SwiftUI
//  `onAppear` animation never runs because the hosting controller is attached
//  straight to the window without a presentation transaction).
//
//  The SwiftUI view that owns the `isPresented` binding keeps a tiny
//  `UIViewRepresentable` anchor in its background. When the binding flips to
//  true, the anchor's coordinator attaches a `UIHostingController` root view to
//  the key window; when it flips back (or the content calls the environment's
//  `floatingSheetDismiss` action), the card slides down and detaches.
//

import SwiftUI
import UIKit

// MARK: - Metrics

/// Shared geometry for the floating photo-library and camera cards.
enum FloatingSheetMetrics {
    /// Gap between the card and every display edge. Matching it on the sides
    /// and bottom keeps the card's bottom corners concentric with the display's.
    static let panelMargin: CGFloat = 8

    /// Fallback corner radius when the display corner radius is unavailable.
    static let fallbackCornerRadius: CGFloat = 34

    /// Fraction of the available card height used by the photo sheet at rest / expanded.
    static let photoCollapsedFraction: CGFloat = 0.50
    static let photoExpandedFraction: CGFloat = 0.90
    static let photoCollapsedMinimum: CGFloat = 280
    /// Fraction of the available window height used by the camera sheet.
    static let cameraHeightFraction: CGFloat = 0.58
    static let cameraMinimumHeight: CGFloat = 300

    /// Floating glass controls (buttons, capsules, tags).
    static let controlVisualSize: CGFloat = 50
    static let controlHitSize: CGFloat = 44
    static let controlEdgeInset: CGFloat = 16
    static let cameraControlEdgeInset: CGFloat = 24
    static let cameraControlSpacing: CGFloat = 12
    static let cameraShutterOuterSize: CGFloat = 74
    static let cameraShutterInnerSize: CGFloat = 60
    static let cameraShutterRingWidth: CGFloat = 4
    static let minimumControlBottomPadding: CGFloat = 16
    static let cameraMinimumControlBottomPadding: CGFloat = 24
    /// Inset of controls from the inside bottom edge of a floating card.
    static let panelControlBottomPadding: CGFloat = 20
    /// Clearance below the photo grid so its last row scrolls above the floating controls.
    static let photoGridBottomClearance: CGFloat = 24

    /// Photo thumbnail grid.
    static let photoGridSpacing: CGFloat = 2
    static let photoGridCornerRadius: CGFloat = 2

    /// Corner radius concentric with the display corner: display radius minus
    /// the card's inset from the display edge.
    @MainActor
    static func panelCornerRadius(margin: CGFloat = panelMargin) -> CGFloat {
        let screenRadius = PsycheDisplayGeometry.displayCornerRadius
        return screenRadius > margin ? screenRadius - margin : fallbackCornerRadius
    }

    /// Continuous rounded-rectangle shape for a floating media card.
    static func panelShape(cornerRadius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: max(0, cornerRadius), style: .continuous)
    }

    /// Available height for the sheet height fractions: the window minus the
    /// status bar area and the card margins.
    static func availableHeight(windowSize: CGSize, topSafeArea: CGFloat, margin: CGFloat = panelMargin) -> CGFloat {
        max(1, windowSize.height - max(0, topSafeArea) - margin * 2)
    }

    static func photoLibraryHeights(for availableHeight: CGFloat) -> (collapsed: CGFloat, expanded: CGFloat) {
        let height = max(1, availableHeight)
        let collapsed = min(height, max(photoCollapsedMinimum, height * photoCollapsedFraction))
        let expanded = min(height, max(collapsed, height * photoExpandedFraction))
        return (collapsed, expanded)
    }

    static func cameraSheetHeight(for availableHeight: CGFloat) -> CGFloat {
        let height = max(1, availableHeight)
        return min(height, max(cameraMinimumHeight, height * cameraHeightFraction))
    }

    static func controlBottomPadding(
        safeBottom: CGFloat,
        minimum: CGFloat = minimumControlBottomPadding
    ) -> CGFloat {
        max(safeBottom, minimum)
    }
}

/// Formats a duration as `mm:ss` (or `h:mm:ss` past an hour) for video badges.
enum MediaDurationFormatter {
    static func string(from seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

// MARK: - Dismiss Action

private struct FloatingSheetDismissKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private struct FloatingSheetSafeAreaInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

extension EnvironmentValues {
    /// Closes the enclosing floating media sheet with its exit transition.
    var floatingSheetDismiss: () -> Void {
        get { self[FloatingSheetDismissKey.self] }
        set { self[FloatingSheetDismissKey.self] = newValue }
    }

    /// Safe-area insets of the host window. The sheet root ignores safe areas
    /// so sheets bleed to the screen edge; sheets read this to keep floating
    /// controls clear of the home indicator and (in landscape) the notch.
    var floatingSheetSafeAreaInsets: EdgeInsets {
        get { self[FloatingSheetSafeAreaInsetsKey.self] }
        set { self[FloatingSheetSafeAreaInsetsKey.self] = newValue }
    }
}

// MARK: - Root / Scaffold

/// Hosting root for a floating media card. The dimming scrim and the spring
/// slide transition are owned by `FloatingSheetHostController` (UIKit), so
/// this root only supplies the full-window geometry, tap-backdrop dismissal,
/// the environment dismiss action, and the real safe-area insets.
private struct FloatingSheetRoot<Content: View>: View {
    let content: Content
    let dismiss: () -> Void

    var body: some View {
        GeometryReader { safeProxy in
            let safeAreaInsets = safeProxy.safeAreaInsets
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                        .accessibilityHidden(true)

                    content
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                .environment(\.floatingSheetSafeAreaInsets, safeAreaInsets)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .background(Color.clear)
        .environment(\.floatingSheetDismiss, dismiss)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: - Window Host

/// Keeps the hosting controller for one presented floating sheet alive and
/// attaches/detaches its view directly on the key window. The scrim fades and
/// the card slides up from the bottom edge under a UIKit spring; dismissal
/// slides it back down and fades the scrim with the same animator, so present
/// and dismiss can interrupt each other cleanly.
final class FloatingSheetHostController {
    private let rootView: AnyView
    private weak var window: UIWindow?
    private var hosting: UIHostingController<AnyView>?
    private let scrim = UIView()
    private var transitionAnimator: UIViewPropertyAnimator?

    init(rootView: AnyView) {
        self.rootView = rootView
    }

    func show(in window: UIWindow) {
        self.window = window
        let controller = UIHostingController(rootView: rootView)
        controller.view.backgroundColor = .clear
        controller.view.isOpaque = false
        controller.view.frame = window.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.accessibilityViewIsModal = true
        hosting = controller

        scrim.backgroundColor = UIColor.black.withAlphaComponent(
            UIAccessibility.isReduceTransparencyEnabled ? 0.46 : 0.34)
        scrim.frame = window.bounds
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.isUserInteractionEnabled = false
        scrim.alpha = 0

        // A hosting controller added straight to a window never receives
        // UIKit appearance callbacks on its own; without these SwiftUI's
        // `onAppear`/`onDisappear` (camera and photo library start/stop)
        // would not fire.
        controller.beginAppearanceTransition(true, animated: false)
        window.addSubview(scrim)
        window.addSubview(controller.view)
        window.bringSubviewToFront(controller.view)
        controller.endAppearanceTransition()

        guard !UIAccessibility.isReduceMotionEnabled else {
            scrim.alpha = 1
            return
        }
        let travel = window.bounds.height
        controller.view.transform = CGAffineTransform(translationX: 0, y: travel)
        let animator = UIViewPropertyAnimator(duration: 0.44, dampingRatio: 0.86) { [weak self, weak controller] in
            controller?.view.transform = .identity
            self?.scrim.alpha = 1
        }
        transitionAnimator = animator
        animator.startAnimation()
    }

    func dismiss(animated: Bool, completion: @escaping () -> Void) {
        guard let view = hosting?.view else {
            completion()
            return
        }
        if let current = transitionAnimator, current.state == .active {
            current.stopAnimation(false)
            current.finishAnimation(at: .current)
        }
        transitionAnimator = nil
        let finish: () -> Void = { [weak self] in
            self?.detachHosting()
            completion()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            let travel = window?.bounds.height ?? view.bounds.height
            let animator = UIViewPropertyAnimator(duration: 0.28, curve: .easeIn) { [weak self, weak view] in
                view?.transform = CGAffineTransform(translationX: 0, y: travel)
                self?.scrim.alpha = 0
            }
            transitionAnimator = animator
            animator.addCompletion { _ in finish() }
            animator.startAnimation()
        } else {
            finish()
        }
    }

    /// Immediate removal when the presenting SwiftUI view is torn down.
    func teardown() {
        detachHosting()
    }

    private func detachHosting() {
        transitionAnimator?.stopAnimation(true)
        transitionAnimator = nil
        if let controller = hosting, controller.view.superview != nil {
            controller.beginAppearanceTransition(false, animated: false)
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
        }
        scrim.removeFromSuperview()
        hosting = nil
        window = nil
    }
}

/// Coordinates the window-level hosting controller with the SwiftUI
/// `isPresented` binding. All methods run on the main thread.
final class FloatingSheetWindowCoordinator {
    weak var anchorView: UIView?
    var onRequestDismiss: () -> Void = {}
    var onDismissed: () -> Void = {}
    var makeRoot: () -> AnyView = { AnyView(EmptyView()) }

    private var host: FloatingSheetHostController?
    private var isDismissing = false
    private var desiredPresented = false

    func sync(isPresented: Bool) {
        desiredPresented = isPresented
        if isPresented {
            guard host == nil, !isDismissing else { return }
            guard let window = anchorView?.window ?? Self.activeWindow() else { return }
            present(in: window)
        } else {
            guard host != nil, !isDismissing else { return }
            dismissAnimated()
        }
    }

    func anchorWindowChanged(_ window: UIWindow?) {
        guard desiredPresented, host == nil, !isDismissing else { return }
        guard let target = window ?? Self.activeWindow() else { return }
        present(in: target)
    }

    /// Called from inside the sheet (`floatingSheetDismiss`).
    func requestDismiss() {
        guard host != nil, !isDismissing else { return }
        isDismissing = true
        desiredPresented = false
        onRequestDismiss()
        host?.dismiss(animated: true) { [weak self] in
            self?.finishDismiss()
        }
    }

    func teardown() {
        host?.teardown()
        host = nil
        isDismissing = false
        desiredPresented = false
    }

    private func present(in window: UIWindow) {
        let controller = FloatingSheetHostController(rootView: makeRoot())
        host = controller
        controller.show(in: window)
    }

    private func dismissAnimated() {
        guard let host, !isDismissing else { return }
        isDismissing = true
        host.dismiss(animated: true) { [weak self] in
            self?.finishDismiss()
        }
    }

    private func finishDismiss() {
        host = nil
        isDismissing = false
        onDismissed()
        if desiredPresented, let window = anchorView?.window ?? Self.activeWindow() {
            present(in: window)
        }
    }

    private static func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
    }
}

// MARK: - Anchor View

private struct FloatingSheetWindowAnchor<Content: View>: UIViewRepresentable {
    let isPresented: Bool
    let onRequestDismiss: () -> Void
    let onDismissed: () -> Void
    let makeContent: () -> Content

    func makeCoordinator() -> FloatingSheetWindowCoordinator {
        let coordinator = FloatingSheetWindowCoordinator()
        configure(coordinator)
        return coordinator
    }

    func makeUIView(context: Context) -> FloatingSheetAnchorView {
        let view = FloatingSheetAnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        context.coordinator.anchorView = view
        return view
    }

    func updateUIView(_ view: FloatingSheetAnchorView, context: Context) {
        configure(context.coordinator)
        context.coordinator.anchorView = view
        context.coordinator.sync(isPresented: isPresented)
    }

    static func dismantleUIView(_ view: FloatingSheetAnchorView, coordinator: FloatingSheetWindowCoordinator) {
        coordinator.teardown()
        coordinator.anchorView = nil
        view.coordinator = nil
    }

    private func configure(_ coordinator: FloatingSheetWindowCoordinator) {
        coordinator.onRequestDismiss = onRequestDismiss
        coordinator.onDismissed = onDismissed
        coordinator.makeRoot = { [weak coordinator] in
            AnyView(FloatingSheetRoot(content: makeContent(), dismiss: { [weak coordinator] in
                coordinator?.requestDismiss()
            }))
        }
    }
}

final class FloatingSheetAnchorView: UIView {
    weak var coordinator: FloatingSheetWindowCoordinator?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator?.anchorWindowChanged(window)
    }
}

// MARK: - Presenter Modifier

private struct FloatingSheetPresenterModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: (() -> Void)?
    let sheetContent: () -> SheetContent

    func body(content: Content) -> some View {
        content.background(
            FloatingSheetWindowAnchor(
                isPresented: isPresented,
                onRequestDismiss: { isPresented = false },
                onDismissed: { onDismiss?() },
                makeContent: sheetContent
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }
}

extension View {
    /// Presents `sheetContent` as a bottom-attached, full-width sheet layered
    /// over the app window while `isPresented` is true.
    func floatingSheet<SheetContent: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> SheetContent
    ) -> some View {
        modifier(
            FloatingSheetPresenterModifier(
                isPresented: isPresented,
                onDismiss: onDismiss,
                sheetContent: content
            )
        )
    }
}
