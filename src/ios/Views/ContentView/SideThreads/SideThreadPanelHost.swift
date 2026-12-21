//
//  SideThreadPanelHost.swift
//  Psyche - side-thread floating panel
//
//  Full-window overlay that renders the side-thread glass carousel above the
//  active Bot conversation page, the dimming hit-blocking scrim, and the
//  horizontal pager gesture.
//
//  Hosted in its own window-level `UIHostingController` child of the app's
//  root view controller (`SideThreadPanelWindowAnchor`), the same proven
//  layering the floating photo/camera sheets use. The owning page context is
//  pushed in by ContentView (`syncPageContext`), so the host never depends on
//  SwiftUI overlay appearance/onChange timing to learn which Bot is on screen.
//
//  The right-edge capsule is deliberately NOT in this full-window host: it
//  lives in a separate compact window-level host sized to the capsule's
//  hit rect (`SideThreadCapsuleContainerView`). An always-attached full-window
//  hosting view that becomes interactive while only the capsule is showing
//  swallows every touch meant for the chat page underneath (round-5 bug:
//  buttons dead, back gesture dead).
//

import Combine
import SwiftUI
import UIKit

struct SideThreadPanelHost: View {
    @ObservedObject var coordinator: SideThreadPanelCoordinator
    @ObservedObject var keyboard: PsycheKeyboardObserver

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var pager = SideThreadPagerAnimator()

    @State private var pagerDragAxis: PagerDragAxis = .undecided
    @State private var pagerDragStartLocation: CGPoint?
    @State private var pagerDragStartPosition: CGFloat = 0
    @State private var pagerDragAnchorDx: CGFloat = 0

    @State private var renameThreadId: String?
    @State private var renameText = ""
    @State private var archiveConfirmThreadId: String?

    /// A horizontal drag starting in the composer band belongs to the chat
    /// (text selection, cursor, swipe-to-send), never to page switching.
    private static let composerGestureExclusionHeight: CGFloat = 144
    /// SwiftUI's predicted-end projection coefficient is ~0.5s; use the same
    /// constant to recover release velocity for the spring handoff.
    private static let pagerProjectionTime: CGFloat = 0.5

    private enum PagerDragAxis {
        case undecided
        case horizontal
        case ignored
    }

    var body: some View {
        GeometryReader { geo in
            let originY = geo.frame(in: .global).minY
            let safe = SideThreadPanelEnvironment.safeArea()
            let keyboardTop = resolvedKeyboardTop(windowHeight: geo.size.height, originY: originY)
            let layout = SideThreadPanelLayout(
                windowSize: geo.size,
                safeTop: safe.top,
                safeBottom: safe.bottom,
                safeTrailing: safe.trailing,
                keyboardTop: keyboardTop
            )
            ZStack(alignment: .topLeading) {
                scrimLayer(layout: layout)
                panelLayer(layout: layout, windowOriginY: originY)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(keyboardLayoutAnimation, value: layout)
        }
        .ignoresSafeArea(.all)
        .onChange(of: coordinator.context) { _ in
            resetModalState()
            resetPagerDrag()
            pager.snap(to: 0)
        }
        .onChange(of: coordinator.isPanelVisible) { _ in
            handlePanelVisibilityChange()
        }
        .onChange(of: coordinator.selectedThreadId) { _ in
            syncPagerToSelection(animated: true)
        }
        .onChange(of: coordinator.threadIDs) { ids in
            pruneModalState(threadIDs: ids)
            syncPagerToSelection(animated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .botsDidChange)) { _ in
            coordinator.handleBotsDidChange()
        }
        .onDisappear {
            pager.stop()
        }
    }

    // MARK: Geometry

    private func resolvedKeyboardTop(windowHeight: CGFloat, originY: CGFloat) -> CGFloat? {
        guard keyboard.isVisible else { return nil }
        if let top = keyboard.keyboardTopY {
            return top - originY
        }
        if keyboard.overlapHeight > 0 {
            return windowHeight - keyboard.overlapHeight
        }
        return nil
    }

    private var keyboardLayoutAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: max(0.15, keyboard.animationDuration))
    }

    private var panelVisibilityAnimation: Animation? {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.38, dampingFraction: 0.88)
    }

    private var isPhoneCompact: Bool {
        SideThreadPanelEnvironment.isPhoneCompact(horizontalSizeClass: horizontalSizeClass)
    }

    // MARK: Layers

    private func scrimLayer(layout: SideThreadPanelLayout) -> some View {
        let visible = coordinator.isPanelVisible
        let dim: Double = colorScheme == .dark ? 0.34 : 0.18
        return Color.black
            .opacity(visible ? dim : 0)
            .frame(width: layout.windowSize.width, height: layout.windowSize.height)
            .contentShape(Rectangle())
            // Outside taps are swallowed, never closing the panel.
            .onTapGesture { }
            .allowsHitTesting(visible)
            .accessibilityHidden(true)
            .animation(panelVisibilityAnimation, value: visible)
            .alert(AppLocalized("Archive Side Thread?"), isPresented: archiveAlertBinding) {
                Button(AppLocalized("Stop & Archive"), role: .destructive) {
                    confirmArchive()
                }
                Button(AppLocalized("Cancel"), role: .cancel) {
                    archiveConfirmThreadId = nil
                }
            } message: {
                Text(AppLocalized("This side thread is still running. Archiving it will stop the current task."))
            }
    }

    private func panelLayer(layout: SideThreadPanelLayout, windowOriginY: CGFloat) -> some View {
        let visible = coordinator.isPanelVisible
        let hiddenShift: CGFloat = reduceMotion ? 0 : layout.hiddenOffsetX
        return panelTrack(layout: layout, windowOriginY: windowOriginY)
            .offset(x: visible ? 0 : hiddenShift)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .animation(panelVisibilityAnimation, value: visible)
            .alert(AppLocalized("Rename Side Thread"), isPresented: renameAlertBinding) {
                TextField(AppLocalized("Side Thread Title"), text: $renameText)
                Button(AppLocalized("Cancel"), role: .cancel) {
                    renameThreadId = nil
                }
                Button(AppLocalized("Save")) {
                    commitRename()
                }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text(AppLocalized("Enter a new title for this side thread."))
            }
    }

    private func panelTrack(layout: SideThreadPanelLayout, windowOriginY: CGFloat) -> some View {
        SideThreadPagerTrack(
            pager: pager,
            panelX: layout.panelX,
            panelY: layout.panelY,
            stride: max(layout.stride, 1),
            windowSize: layout.windowSize,
            pageGap: layout.pageGap
        ) {
            ForEach(coordinator.threads) { thread in
                pageSlot(thread: thread, layout: layout)
            }
        }
        .simultaneousGesture(pagerDragGesture(layout: layout, windowOriginY: windowOriginY))
    }

    @ViewBuilder
    private func pageSlot(thread: ChatSession, layout: SideThreadPanelLayout) -> some View {
        if coordinator.loadedThreadIds.contains(thread.id) {
            SideThreadPanelPageView(
                thread: thread,
                panelWidth: layout.panelWidth,
                panelHeight: layout.panelHeight,
                keyboardVisible: keyboard.isVisible,
                phoneCompact: isPhoneCompact,
                isArchiving: coordinator.archivingThreadIds.contains(thread.id),
                onClose: {
                    coordinator.hidePanel()
                },
                onRename: { thread in
                    requestRename(thread)
                },
                onArchive: { thread in
                    requestArchive(thread)
                },
                onPageAppear: {
                    coordinator.scheduleForegroundReconcile()
                }
            )
            .equatable()
        } else {
            Color.clear
                .frame(width: layout.panelWidth, height: layout.panelHeight)
        }
    }

    // MARK: Pager gesture

    private func pagerDragGesture(layout: SideThreadPanelLayout, windowOriginY: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                handlePagerDragChanged(value, layout: layout, windowOriginY: windowOriginY)
            }
            .onEnded { value in
                handlePagerDragEnded(value, layout: layout)
            }
    }

    private func handlePagerDragChanged(
        _ value: DragGesture.Value,
        layout: SideThreadPanelLayout,
        windowOriginY: CGFloat
    ) {
        guard coordinator.isPanelVisible, !coordinator.threads.isEmpty else { return }

        if let start = pagerDragStartLocation,
           abs(start.x - value.startLocation.x) > 0.5 || abs(start.y - value.startLocation.y) > 0.5 {
            resetPagerDrag()
        }
        if pagerDragStartLocation == nil {
            pagerDragStartLocation = value.startLocation
        }

        let maxIndex = max(0, coordinator.threads.count - 1)
        let dx = value.translation.width
        let dy = value.translation.height

        if pagerDragAxis == .undecided {
            let pageLocalStartY = value.startLocation.y - windowOriginY - layout.panelY
            if pageLocalStartY > layout.panelHeight - Self.composerGestureExclusionHeight {
                pagerDragAxis = .ignored
                return
            }
            if maxIndex == 0 {
                pagerDragAxis = .ignored
                return
            }
            if abs(dy) >= 10 && abs(dx) < abs(dy) * 1.15 {
                pagerDragAxis = .ignored
                return
            }
            if abs(dx) >= 16 && abs(dx) > abs(dy) * 1.35 {
                pagerDragAxis = .horizontal
                pager.stop()
                pagerDragStartPosition = pager.position
                pagerDragAnchorDx = dx
                return
            }
            return
        }

        guard pagerDragAxis == .horizontal else { return }
        let effectiveDx = dx - pagerDragAnchorDx
        let rawPosition = pagerDragStartPosition - effectiveDx / max(layout.stride, 1)
        let resisted = SideThreadPagerRubberBand.apply(rawPosition, lower: 0, upper: CGFloat(maxIndex))
        pager.setInteractivePosition(resisted)
        let nearest = min(max(Int(resisted.rounded()), 0), maxIndex)
        coordinator.ensureLoadedPage(at: nearest)
    }

    private func handlePagerDragEnded(_ value: DragGesture.Value, layout: SideThreadPanelLayout) {
        let axis = pagerDragAxis
        resetPagerDrag()
        guard axis == .horizontal, coordinator.isPanelVisible, !coordinator.threads.isEmpty else { return }
        let maxIndex = coordinator.threads.count - 1
        guard maxIndex > 0 else { return }

        let stride = max(layout.stride, 1)
        let current = pager.position
        let momentumPages = -(value.predictedEndTranslation.width - value.translation.width) / stride
        let velocityPages = momentumPages / Self.pagerProjectionTime
        let projected = current + momentumPages
        let target = min(max(Int(projected.rounded()), 0), maxIndex)

        coordinator.selectThread(at: target)
        if reduceMotion {
            pager.snap(to: CGFloat(target))
        } else {
            let atBoundary = target == 0 || target == maxIndex
            // An outward flick at either edge must not push the track past
            // the rubber-banded overscroll it already reached under the finger.
            let overMax = current >= CGFloat(maxIndex)
            let outwardAtBoundary = atBoundary
                && ((target == 0 && current <= 0 && velocityPages < 0)
                    || (target == maxIndex && overMax && velocityPages > 0))
            pager.spring(
                to: CGFloat(target),
                initialVelocity: outwardAtBoundary ? 0 : velocityPages,
                bouncy: !atBoundary
            )
        }
    }

    private func resetPagerDrag() {
        pagerDragAxis = .undecided
        pagerDragStartLocation = nil
        pagerDragStartPosition = 0
        pagerDragAnchorDx = 0
    }

    private func syncPagerToSelection(animated: Bool) {
        if pagerDragAxis == .horizontal {
            resetPagerDrag()
        }
        guard let idx = coordinator.selectedIndex else {
            pager.snap(to: 0)
            return
        }
        let desired = CGFloat(idx)
        if pager.isMoving(toward: desired) { return }
        if abs(pager.position - desired) < 0.0005 { return }
        if !animated || reduceMotion || !coordinator.isPanelVisible {
            pager.snap(to: desired)
        } else {
            pager.spring(
                to: desired,
                initialVelocity: 0,
                bouncy: false
            )
        }
    }

    private func handlePanelVisibilityChange() {
        resetPagerDrag()
        SideThreadPanelEnvironment.dismissKeyboard()
        if let idx = coordinator.selectedIndex {
            pager.snap(to: CGFloat(idx))
        } else {
            pager.snap(to: 0)
        }
        coordinator.scheduleForegroundReconcile()
    }

    // MARK: Rename and archive dialogs

    private var renameAlertBinding: Binding<Bool> {
        Binding(
            get: { renameThreadId != nil },
            set: { isPresented in
                if !isPresented { renameThreadId = nil }
            }
        )
    }

    private var archiveAlertBinding: Binding<Bool> {
        Binding(
            get: { archiveConfirmThreadId != nil },
            set: { isPresented in
                if !isPresented { archiveConfirmThreadId = nil }
            }
        )
    }

    private func requestRename(_ thread: ChatSession) {
        renameText = SideThreadPanelDisplay.title(for: thread)
        renameThreadId = thread.id
    }

    private func commitRename() {
        guard let id = renameThreadId else { return }
        let title = renameText
        renameThreadId = nil
        Task { @MainActor in
            await coordinator.renameSideThread(threadId: id, title: title)
        }
    }

    private func requestArchive(_ thread: ChatSession) {
        guard !coordinator.archivingThreadIds.contains(thread.id) else { return }
        if SideThreadActivity.isBusy(sessionId: thread.id) {
            archiveConfirmThreadId = thread.id
        } else {
            Task { @MainActor in
                _ = await coordinator.archiveSideThread(threadId: thread.id)
            }
        }
    }

    private func confirmArchive() {
        guard let id = archiveConfirmThreadId else { return }
        archiveConfirmThreadId = nil
        Task { @MainActor in
            _ = await coordinator.stopAndArchiveSideThread(threadId: id)
        }
    }

    private func resetModalState() {
        renameThreadId = nil
        renameText = ""
        archiveConfirmThreadId = nil
    }

    private func pruneModalState(threadIDs: [String]) {
        if let id = renameThreadId, !threadIDs.contains(id) {
            renameThreadId = nil
        }
        if let id = archiveConfirmThreadId, !threadIDs.contains(id) {
            archiveConfirmThreadId = nil
        }
    }
}

/// Reads the pager's `@Published position` in its own tiny view so per-frame
/// spring/drag ticks only re-apply an offset here instead of re-evaluating
/// `SideThreadPanelHost` and the embedded chat pages.
private struct SideThreadPagerTrack<Content: View>: View {
    @ObservedObject var pager: SideThreadPagerAnimator
    let panelX: CGFloat
    let panelY: CGFloat
    let stride: CGFloat
    let windowSize: CGSize
    let pageGap: CGFloat
    let content: Content

    init(
        pager: SideThreadPagerAnimator,
        panelX: CGFloat,
        panelY: CGFloat,
        stride: CGFloat,
        windowSize: CGSize,
        pageGap: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        _pager = ObservedObject(wrappedValue: pager)
        self.panelX = panelX
        self.panelY = panelY
        self.stride = stride
        self.windowSize = windowSize
        self.pageGap = pageGap
        self.content = content()
    }

    var body: some View {
        HStack(spacing: pageGap) { content }
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: panelX - pager.position * stride, y: panelY)
            .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
    }
}

// MARK: - Window-level hosting

/// Root installed in the side-thread host's own `UIHostingController`. Owns a
/// dedicated keyboard observer; supplies the one environment object the
/// embedded `AIChatView` reads (`ShareCoordinator`, normally injected at the
/// app root, which a separate hosting controller does not inherit).
struct SideThreadPanelWindowRoot: View {
    @ObservedObject var coordinator: SideThreadPanelCoordinator
    @StateObject private var keyboard = PsycheKeyboardObserver()

    var body: some View {
        SideThreadPanelHost(coordinator: coordinator, keyboard: keyboard)
            .environmentObject(ShareCoordinator.shared)
    }
}

/// Root of the compact window-level capsule host. Rendered in a tiny
/// `UIHostingController` whose view is sized to the capsule's hit rect by
/// `SideThreadCapsuleContainerView`, so the capsule's touch area is the only
/// part of the screen it can intercept.
struct SideThreadCapsuleWindowRoot: View {
    @ObservedObject var coordinator: SideThreadPanelCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let showCapsule = coordinator.context != nil
            && !coordinator.isPanelVisible
            && !coordinator.threads.isEmpty
        SideThreadEdgeCapsule(isVisible: showCapsule, reduceMotion: reduceMotion) {
            coordinator.showPanel()
        }
        .frame(
            width: SideThreadPanelLayout.capsuleHitWidth,
            height: SideThreadPanelLayout.capsuleHitHeight,
            alignment: .center
        )
    }
}

/// Full-window, transparent, pass-through container for the compact capsule
/// host. Touches outside the capsule's hit rect fall through to the app's own
/// views underneath; when the capsule is hidden (or the panel is open) every
/// touch falls through.
final class SideThreadCapsuleContainerView: UIView {
    weak var capsuleHostView: UIView?
    var acceptsTouches = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let host = capsuleHostView else { return }
        let insets = window?.safeAreaInsets ?? .zero
        let hitWidth = SideThreadPanelLayout.capsuleHitWidth
        let hitHeight = SideThreadPanelLayout.capsuleHitHeight
        let trailing = insets.right + SideThreadPanelLayout.capsuleTrailingGap
        let centerY = bounds.height / 2 + (insets.top - insets.bottom) / 2
        host.frame = CGRect(
            x: bounds.width - trailing - hitWidth,
            y: centerY - hitHeight / 2,
            width: hitWidth,
            height: hitHeight
        )
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard acceptsTouches, let host = capsuleHostView, host.frame.contains(point) else {
            return nil
        }
        let hostPoint = convert(point, to: host)
        return host.hitTest(hostPoint, with: event) ?? host
    }
}

/// SwiftUI anchor kept in the root view's background. When it lands in a
/// window, the manager attaches the `SideThreadPanelWindowRoot` hosting
/// controller as a child of that window's root view controller — above the
/// whole app (NavigationStack, toolbar, sheets' presenter) but inheriting its
/// traits (dark-mode override, size class) and presentation context.
struct SideThreadPanelWindowAnchor: UIViewRepresentable {
    let coordinator: SideThreadPanelCoordinator

    func makeCoordinator() -> SideThreadPanelWindowManager {
        SideThreadPanelWindowManager(coordinator: coordinator)
    }

    func makeUIView(context: Context) -> SideThreadPanelAnchorView {
        let view = SideThreadPanelAnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.manager = context.coordinator
        context.coordinator.bind(anchorView: view)
        return view
    }

    func updateUIView(_ view: SideThreadPanelAnchorView, context: Context) {
        context.coordinator.attachIfNeeded()
    }

    static func dismantleUIView(_ view: SideThreadPanelAnchorView, coordinator: SideThreadPanelWindowManager) {
        coordinator.detach()
        view.manager = nil
    }
}

final class SideThreadPanelAnchorView: UIView {
    weak var manager: SideThreadPanelWindowManager?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            manager?.attachIfNeeded()
        } else {
            manager?.detach()
        }
    }
}

/// Keeps the side-thread panel host and the compact capsule host attached to
/// the app's root view controller for as long as the anchor is in a window.
/// Touch pass-through is explicit: the panel host accepts touches only while
/// the panel is on screen; the capsule host accepts touches only inside its
/// own compact hit rect while the capsule is showing. Neither can ever
/// swallow touches meant for the chat page underneath.
@MainActor
final class SideThreadPanelWindowManager {
    private let coordinator: SideThreadPanelCoordinator
    private weak var anchorView: UIView?
    private weak var hostWindow: UIWindow?
    private var hosting: UIHostingController<SideThreadPanelWindowRoot>?
    private var capsuleContainer: SideThreadCapsuleContainerView?
    private var capsuleHosting: UIHostingController<SideThreadCapsuleWindowRoot>?
    private var cancellables: Set<AnyCancellable> = []

    init(coordinator: SideThreadPanelCoordinator) {
        self.coordinator = coordinator
    }

    func bind(anchorView: UIView) {
        self.anchorView = anchorView
        anchorView.window.map { attach(in: $0) }
        coordinator.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncInteraction() }
            .store(in: &cancellables)
    }

    func attachIfNeeded() {
        guard let window = anchorView?.window else { return }
        if hosting != nil, hostWindow === window { return }
        attach(in: window)
    }

    private func attach(in window: UIWindow) {
        if hosting != nil, hostWindow === window { return }
        detach()
        guard let root = window.rootViewController else { return }

        // Full-window panel + scrim host. Interactive only while the panel
        // itself is on screen.
        let controller = UIHostingController(rootView: SideThreadPanelWindowRoot(coordinator: coordinator))
        controller.view.backgroundColor = .clear
        controller.view.isOpaque = false
        controller.view.frame = root.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.isUserInteractionEnabled = false
        root.addChild(controller)
        root.view.addSubview(controller.view)
        controller.didMove(toParent: root)
        hosting = controller

        // Compact capsule host inside a pass-through full-window container.
        let container = SideThreadCapsuleContainerView()
        container.backgroundColor = .clear
        container.isOpaque = false
        container.frame = root.view.bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.view.addSubview(container)

        let capsuleController = UIHostingController(rootView: SideThreadCapsuleWindowRoot(coordinator: coordinator))
        capsuleController.view.backgroundColor = .clear
        capsuleController.view.isOpaque = false
        capsuleController.view.autoresizingMask = []
        capsuleController.view.isUserInteractionEnabled = false
        root.addChild(capsuleController)
        container.addSubview(capsuleController.view)
        capsuleController.didMove(toParent: root)
        container.capsuleHostView = capsuleController.view
        container.setNeedsLayout()
        container.layoutIfNeeded()

        capsuleContainer = container
        capsuleHosting = capsuleController
        hostWindow = window
        syncInteraction()
    }

    func detach() {
        if let capsuleController = capsuleHosting {
            capsuleController.willMove(toParent: nil)
            capsuleController.view.removeFromSuperview()
            capsuleController.removeFromParent()
        }
        capsuleHosting = nil
        capsuleContainer?.removeFromSuperview()
        capsuleContainer = nil
        if let controller = hosting {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
        }
        hosting = nil
        hostWindow = nil
    }

    private func syncInteraction() {
        let showPanel = coordinator.isPanelVisible
        let showCapsule = coordinator.context != nil
            && !coordinator.threads.isEmpty
            && !showPanel
        hosting?.view.isUserInteractionEnabled = showPanel
        capsuleHosting?.view.isUserInteractionEnabled = showCapsule
        capsuleContainer?.acceptsTouches = showCapsule
    }
}
