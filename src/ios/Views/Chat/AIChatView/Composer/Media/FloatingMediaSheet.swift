//
//  FloatingMediaSheet.swift
//  Psyche - floating media sheet presentation (AIChatView composer)
//
//  Shared presentation plumbing for the custom photo-library and camera
//  sheets. Both are floating glass cards layered above the entire app window
//  (not system `.sheet` half-sheets and not full-screen covers) so they can sit
//  over the composer and rooms alike, with a dimmed backdrop, safe-area-aware
//  margins, keyboard immunity and Reduce Motion aware enter/exit transitions.
//
//  The SwiftUI view that owns the `isPresented` binding keeps a tiny
//  `UIViewRepresentable` anchor in its background. When the binding flips to
//  true, the anchor's coordinator attaches a `UIHostingController` root view to
//  the key window; when it flips back (or the content calls the environment's
//  `floatingSheetDismiss` action), the host fades out and detaches.
//

import SwiftUI
import UIKit

// MARK: - Metrics

enum FloatingSheetMetrics {
    /// Continuous corner radius of both floating media sheets.
    static let cornerRadius: CGFloat = PsycheRadius.section
    /// Minimum gap between the floating card and the safe-area edges.
    static let horizontalMargin: CGFloat = 12
    static let verticalMargin: CGFloat = 12
    /// Widest the card grows on regular-width screens (iPad).
    static let maximumWidth: CGFloat = 520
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

extension EnvironmentValues {
    /// Closes the enclosing floating media sheet with its exit transition.
    var floatingSheetDismiss: () -> Void {
        get { self[FloatingSheetDismissKey.self] }
        set { self[FloatingSheetDismissKey.self] = newValue }
    }
}

// MARK: - Root / Scaffold

/// Hosting root for a floating sheet: dimmed backdrop, enter animation and the
/// environment dismiss action. Laid out inside the host window's safe area so
/// cards stay clear of the notch / home indicator.
private struct FloatingSheetRoot<Content: View>: View {
    let content: Content
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var appeared = false

    var body: some View {
        ZStack {
            Color.black
                .opacity((appeared ? 1 : 0) * (reduceTransparency ? 0.46 : 0.34))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)

            content
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared ? 1 : (reduceMotion ? 1 : 0.94), anchor: .center)
                .offset(y: appeared ? 0 : (reduceMotion ? 0 : 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .ignoresSafeArea(.keyboard)
        .environment(\.floatingSheetDismiss, dismiss)
        .onAppear {
            withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
                appeared = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: - Window Host

/// Keeps the hosting controller for one presented floating sheet alive and
/// attaches/detaches its view directly on the key window.
final class FloatingSheetHostController {
    private let rootView: AnyView
    private weak var window: UIWindow?
    private var hosting: UIHostingController<AnyView>?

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
        // A hosting controller added straight to a window never receives
        // UIKit appearance callbacks on its own; without these SwiftUI's
        // `onAppear`/`onDisappear` (enter animation, camera and photo
        // library start/stop) would not fire.
        controller.beginAppearanceTransition(true, animated: false)
        window.addSubview(controller.view)
        window.bringSubviewToFront(controller.view)
        controller.endAppearanceTransition()
    }

    func dismiss(animated: Bool, completion: @escaping () -> Void) {
        guard let view = hosting?.view else {
            completion()
            return
        }
        let finish: () -> Void = { [weak self] in
            self?.detachHosting()
            completion()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                options: [.beginFromCurrentState, .curveEaseIn],
                animations: { view.alpha = 0 },
                completion: { _ in finish() }
            )
        } else {
            finish()
        }
    }

    /// Immediate removal when the presenting SwiftUI view is torn down.
    func teardown() {
        detachHosting()
    }

    private func detachHosting() {
        if let controller = hosting, controller.view.superview != nil {
            controller.beginAppearanceTransition(false, animated: false)
            controller.view.removeFromSuperview()
            controller.endAppearanceTransition()
        }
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
    var makeRoot: (() -> Void) -> AnyView = { _ in AnyView(EmptyView()) }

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
        let controller = FloatingSheetHostController(rootView: makeRoot({ [weak self] in
            self?.requestDismiss()
        }))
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
        coordinator.makeRoot = { dismiss in
            AnyView(FloatingSheetRoot(content: makeContent(), dismiss: dismiss))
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
    /// Presents `sheetContent` as a floating glass card layered over the app
    /// window while `isPresented` is true.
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
