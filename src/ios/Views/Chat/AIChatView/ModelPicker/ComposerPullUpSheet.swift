//
//  ComposerPullUpSheet.swift
//  Psyche - composer pull-up handle + floating sheet host
//
//  A reusable host that renders a small grey drag bar directly above the
//  composer capsule and a floating sheet behind the composer. The sheet
//  is layered BELOW the composer in the same ZStack, so the composer always
//  stays visible and usable above it.
//
//  Interaction contract:
//  - The handle bar only drags: a tap (or a sub-threshold wiggle) never toggles
//    the sheet. Drafted by a DragGesture with a 4pt minimum distance and an
//    `isDragging` guard on end.
//  - Dragging up grows the sheet from behind the composer: width, height and
//    corner radius all interpolate with the live progress; release snaps to
//    expanded/collapsed by projected progress (velocity-aware) with a
//    critically damped, interruptible spring.
//  - The handle follows the sheet's top edge during the drag (it rides up off
//    the composer and ends up sitting just above the expanded panel). There is
//    no separate grabber inside the panel any more.
//  - The area outside the sheet is not dimmed or hit-blocked: the sheet is
//    non-modal and only its own rounded shape receives touches.
//
//  Geometry ("套娃" concentric corners):
//  - The expanded panel is a floating card inset `panelMargin` (12pt) from the
//    physical screen's left/right/bottom edges; its bottom corner radius is
//    `screenRadius - panelMargin`, so the panel's bottom corner circles share
//    the display's bottom corner circle centres.
//  - The composer keeps its resting position and size. Its corner radius is
//    `capsuleRadius` (32pt) and its trailing/bottom inset in the panel is the
//    difference between its own concentric edge inset and the panel margin, so
//    `panelRadius - nestedInset == capsuleRadius` and the composer's corner
//    circles share the panel's corner circle centres as well.
//  - The composer attaches `.composerPullUpSheetAnchor()` to the capsule/chrome
//    it wants the handle and sheet anchored to. Its rect is measured in the
//    host's named coordinate space, so keyboard rises, multiline growth, voice
//    mode, edit mode and attachment grids all move the handle with the actual
//    capsule top instead of a hard-coded offset.
//  - Sheet height is computed from the window height (not the host's keyboard-
//    affected height) so dismissing the keyboard while a drag begins cannot
//    resize the sheet mid-drag.
//  - Callers reserve `ComposerPullUpSheetMetrics.reservedTopHeight` above the
//    anchored capsule so the handle's hit region never overlaps content sitting
//    directly above the composer (approval banners, tool previews, mentions).
//
//  Performance contract:
//  - The host only re-renders when the anchor/geometry state changes. During a
//    drag or spring the controller publishes `progress` every display-link
//    frame, but only the lightweight chrome layer and the handle observe it.
//    The picker content is wrapped in an Equatable box keyed on a revision
//    minted by the host, so its body is NOT re-evaluated on progress frames —
//    only the panel frame/position and the content opacity change.
//
//  The picker and the read-only room member list are separate views supplied
//  through `sheetContent`; this file knows nothing about models.
//

import Combine
import SwiftUI
import UIKit

struct ComposerPullUpSheetConfiguration {
    /// Final sheet height as a fraction of the window height (≈ half-screen).
    var expandedHeightFraction: CGFloat = 0.5
    var minimumExpandedHeight: CGFloat = 220
    var maximumWidth: CGFloat = 720
    /// Physical-screen-edge inset of the expanded panel (left, right, bottom).
    var panelMargin: CGFloat = 12
    /// Keeps the expanded panel's top (and the handle above it) below the
    /// status/navigation chrome.
    var sheetTopClearance: CGFloat = 64
    /// Top padding between the panel's top edge and the picker content. The
    /// panel has no grabber strip of its own; the shared grey handle sits above
    /// the panel edge and moves with it.
    var contentTopPadding: CGFloat = 28
    /// Gap between expanded content and the top of the composer stack (the
    /// handle band and anything stacked above the capsule, such as approval
    /// banners, tool previews or the room's live-speaker/mention strips).
    var composerGap: CGFloat = 8
    /// Minimum usable content area inside the expanded sheet. Normally the
    /// sheet stays at `expandedHeightFraction` of the window; if a tall
    /// composer (attachment grid, expanded multiline field) would leave less
    /// than this, the sheet grows upward instead of squeezing its content away.
    var minimumContentHeight: CGFloat = 220
    /// True in full-screen chat: the panel's bottom edge is measured from the
    /// physical display bottom (so its corners are concentric with the display
    /// corners). False when the chat is embedded in a floating panel (side
    /// thread), where the panel stops at the host's own bottom edge instead.
    var anchorsToScreenBottom: Bool = true
    /// Critically damped snap response, in seconds.
    var springResponse: CGFloat = 0.34
    var accessibilityLabel: LocalizedStringKey = "Model Picker"
    var accessibilityHint: LocalizedStringKey = "Drag up to expand, drag down to collapse."
    var collapseHint: LocalizedStringKey = "Drag down to collapse."
}

extension ComposerPullUpSheetConfiguration {
    /// Preset for group rooms: read-only member model list, since a room has no
    /// shared model.
    static let roomMemberModels = ComposerPullUpSheetConfiguration(
        accessibilityLabel: "Member Models",
        accessibilityHint: "Drag up to view each member's model, drag down to collapse.",
        collapseHint: "Drag down to collapse."
    )
}

enum ComposerPullUpSheetMetrics {
    static let handleHitSize = CGSize(width: 96, height: 28)
    /// Only the grey bar is drawn now (no outer capsule): thicker and wider
    /// than the old inner grip so it stays easy to see on the panel.
    static let handleBarSize = CGSize(width: 40, height: 5)
    static let handleBarDraggingWidth: CGFloat = 48
    /// Gap between the handle bar's bottom edge and the anchor's top edge (the
    /// composer capsule at rest, the expanded panel's top edge when raised).
    static let handleGap: CGFloat = 5
    /// Height callers must reserve above the anchored capsule for the handle
    /// hit band (hit height 28 centred on the bar: 7.5 above the capsule top
    /// plus half the hit height ≈ 21.5 → round up).
    static let reservedTopHeight: CGFloat = 24
}

/// Dismissal handle passed to `sheetContent`. Calling it collapses the sheet
/// with the host's reduced-motion-aware spring.
struct ComposerPullUpSheetDismissAction {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    func callAsFunction() {
        handler()
    }
}

/// Immutable layout snapshot for one progress value, shared by the sheet layer
/// and the handle so the grey bar always rides exactly on the panel's top edge.
private struct ComposerPullUpSheetLayout {
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    let panelMidX: CGFloat
    let panelMidY: CGFloat
    let panelTopY: CGFloat
    let cornerRadius: CGFloat
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    let contentTopOffset: CGFloat
    let sheetOpacity: Double
    let contentOpacity: Double
    let contentInteractive: Bool
    let handleCenterY: CGFloat
    let travel: CGFloat
}

/// Shared geometry math for the handle and the sheet layer so both use the
/// exact same finger-to-progress travel.
@MainActor
private enum ComposerPullUpSheetGeometry {
    /// The physical corner radius does not change while this app process is
    /// running. Resolve UIKit's scene/screen lookup once instead of repeating
    /// the private selector probe from both sheet and handle on every drag
    /// sample.
    private static let displayCornerRadius = PsycheDisplayGeometry.displayCornerRadius

    static func windowHeight(fallback: CGFloat) -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        if let height = window?.bounds.height, height > 1 {
            return height
        }
        return max(fallback, 1)
    }

    private static func smoothstep(_ value: CGFloat, _ edge0: CGFloat, _ edge1: CGFloat) -> CGFloat {
        let denominator = max(0.0001, edge1 - edge0)
        let t = min(1, max(0, (value - edge0) / denominator))
        return t * t * (3 - 2 * t)
    }

    /// Corner radius of the expanded panel: concentric with the display's
    /// bottom corners (`screenRadius - panelMargin`) when anchored to the
    /// screen, otherwise a plain floating-card radius for embedded hosts.
    private static func expandedCornerRadius(
        configuration: ComposerPullUpSheetConfiguration,
        panelHeight: CGFloat
    ) -> CGFloat {
        let base: CGFloat
        if configuration.anchorsToScreenBottom {
            let screenRadius = displayCornerRadius
            base = screenRadius > 0 ? max(16, screenRadius - configuration.panelMargin) : 34
        } else {
            base = 34
        }
        return min(base, panelHeight / 2)
    }

    static func makeLayout(
        configuration: ComposerPullUpSheetConfiguration,
        containerSize: CGSize,
        windowHeight: CGFloat,
        hostBottomGap: CGFloat,
        capsuleFrame: CGRect,
        composerTopY: CGFloat?,
        progress: CGFloat,
        isDragging: Bool,
        isExpanded: Bool
    ) -> ComposerPullUpSheetLayout {
        let screenBottom: CGFloat
        let availableHeight: CGFloat
        if configuration.anchorsToScreenBottom {
            screenBottom = containerSize.height + max(0, hostBottomGap)
            availableHeight = windowHeight
        } else {
            screenBottom = containerSize.height
            availableHeight = containerSize.height
        }
        let panelBottomFinal = screenBottom - configuration.panelMargin
        let expandedWidth = max(
            120,
            min(containerSize.width - 2 * configuration.panelMargin, configuration.maximumWidth)
        )
        let expandedMidX = containerSize.width / 2

        // The composer stack top (approval banner / tool preview / input bar)
        // is always at or above the anchored capsule's top.
        let composerTop: CGFloat
        if let composerTopY, composerTopY.isFinite, composerTopY <= capsuleFrame.minY + 1 {
            composerTop = composerTopY
        } else {
            composerTop = capsuleFrame.minY
        }

        // Space below the content: from the panel's bottom edge up to just
        // above the composer stack.
        let chrome = max(0, panelBottomFinal - composerTop) + configuration.composerGap
        let desired = max(
            configuration.minimumExpandedHeight,
            availableHeight * configuration.expandedHeightFraction,
            chrome + configuration.contentTopPadding + configuration.minimumContentHeight
        )
        let maxHeight = max(
            configuration.minimumExpandedHeight,
            availableHeight - configuration.panelMargin - configuration.sheetTopClearance
                - ComposerPullUpSheetMetrics.reservedTopHeight
        )
        let expandedHeight = min(desired, maxHeight)
        let expandedTop = panelBottomFinal - expandedHeight
        let finalCornerRadius = expandedCornerRadius(configuration: configuration, panelHeight: expandedHeight)

        let p = min(1, max(0, progress))
        let panelTop = capsuleFrame.minY + (expandedTop - capsuleFrame.minY) * p
        let panelBottom = capsuleFrame.maxY + (panelBottomFinal - capsuleFrame.maxY) * p
        let panelWidth = capsuleFrame.width + (expandedWidth - capsuleFrame.width) * p
        let panelMidX = capsuleFrame.midX + (expandedMidX - capsuleFrame.midX) * p
        let panelHeight = max(1, panelBottom - panelTop)
        let restCornerRadius = min(capsuleFrame.height / 2, panelHeight / 2)
        let cornerRadius = restCornerRadius + (finalCornerRadius - restCornerRadius) * p

        let contentHeight = max(0, expandedHeight - configuration.contentTopPadding - chrome)
        let contentOpacity = p <= 0 ? 0 : Double(smoothstep(p, 0.35, 0.85))
        let sheetOpacity = Double(min(1, p / 0.12))
        let contentInteractive = !isDragging && isExpanded && p >= 0.995
        let travel = max(1, capsuleFrame.minY - expandedTop)
        let handleCenterY = panelTop
            - ComposerPullUpSheetMetrics.handleGap
            - ComposerPullUpSheetMetrics.handleBarSize.height / 2

        return ComposerPullUpSheetLayout(
            panelWidth: panelWidth,
            panelHeight: panelHeight,
            panelMidX: panelMidX,
            panelMidY: panelTop + panelHeight / 2,
            panelTopY: panelTop,
            cornerRadius: max(0, cornerRadius),
            contentWidth: expandedWidth,
            contentHeight: contentHeight,
            contentTopOffset: configuration.contentTopPadding,
            sheetOpacity: sheetOpacity,
            contentOpacity: contentOpacity,
            contentInteractive: contentInteractive,
            handleCenterY: handleCenterY,
            travel: travel
        )
    }
}

// MARK: - Host

/// Reusable pull-up sheet host. Wraps the caller's composer view and exposes a
/// floating sheet behind it.
///
/// ```swift
/// ComposerPullUpSheetHost(
///     isHandleVisible: handleVisible,
///     onPullBegan: { dismissKeyboard() }
/// ) {
///     composerBar
/// } sheetContent: { dismiss in
///     SomePickerContentView(onDismiss: { dismiss() })
/// }
/// ```
///
/// The host should fill the screen-sized container that already overlays the
/// message list; it is transparent outside its composer/handle/sheet children
/// and does not block touches on the list.
struct ComposerPullUpSheetHost<Composer: View, SheetContent: View>: View {
    let configuration: ComposerPullUpSheetConfiguration
    let isHandleVisible: Bool
    /// Changes only when the semantic identity of the supplied sheet content
    /// changes (for example, a different session or room). Geometry and
    /// keyboard-driven host updates must not invalidate the content subtree.
    let sheetContentRevision: String
    let onPullBegan: () -> Void
    let onExpansionChanged: (Bool) -> Void
    private let composer: () -> Composer
    private let sheetContent: (ComposerPullUpSheetDismissAction) -> SheetContent

    @StateObject private var state: ComposerPullUpSheetHostState
    @State private var capsuleFrame: CGRect = .zero
    @State private var composerTopY: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        configuration: ComposerPullUpSheetConfiguration = .init(),
        isHandleVisible: Bool = true,
        sheetContentRevision: String,
        onPullBegan: @escaping () -> Void = {},
        onExpansionChanged: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder composer: @escaping () -> Composer,
        @ViewBuilder sheetContent: @escaping (ComposerPullUpSheetDismissAction) -> SheetContent
    ) {
        self.configuration = configuration
        self.isHandleVisible = isHandleVisible
        self.sheetContentRevision = sheetContentRevision
        self.onPullBegan = onPullBegan
        self.onExpansionChanged = onExpansionChanged
        self.composer = composer
        self.sheetContent = sheetContent
        _state = StateObject(
            wrappedValue: ComposerPullUpSheetHostState(springResponse: configuration.springResponse)
        )
    }

    private var controller: ComposerPullUpSheetController { state.controller }
    private let coordinateSpaceName = "PsycheComposerPullUpSheetHost"

    var body: some View {
        GeometryReader { proxy in
            let hostFrame = proxy.frame(in: .global)
            let windowHeight = ComposerPullUpSheetGeometry.windowHeight(fallback: proxy.size.height)
            let hostBottomGap = configuration.anchorsToScreenBottom
                ? max(0, windowHeight - hostFrame.maxY)
                : 0
            // Stable across host renders caused by anchor movement (notably
            // keyboard dismissal). Callers supply a semantic revision when
            // their content input changes; progress and geometry never do.
            let dismissAction = ComposerPullUpSheetDismissAction { [controller] in
                controller.collapse(reduceMotion: reduceMotion)
            }
            let sheet = sheetContent(dismissAction)

            ZStack(alignment: .bottom) {
                ComposerPullUpSheetLayer(
                    controller: controller,
                    configuration: configuration,
                    containerSize: proxy.size,
                    windowHeight: windowHeight,
                    hostBottomGap: hostBottomGap,
                    capsuleFrame: capsuleFrame,
                    composerTopY: composerTopY,
                    contentRevision: sheetContentRevision,
                    content: sheet
                )

                composer()
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(coordinateSpaceName))
                    } action: { rect in
                        updateComposerFrame(rect)
                    }

                if isHandleVisible {
                    ComposerPullUpHandleView(
                        controller: controller,
                        configuration: configuration,
                        containerSize: proxy.size,
                        windowHeight: windowHeight,
                        hostBottomGap: hostBottomGap,
                        capsuleFrame: capsuleFrame,
                        composerTopY: composerTopY,
                        reduceMotion: reduceMotion,
                        onPullBegan: onPullBegan
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
            .coordinateSpace(name: coordinateSpaceName)
            .environment(\.openComposerModels, {
                onPullBegan()
                controller.expand(reduceMotion: reduceMotion)
            })
            .environment(\.composerPullUpSheetCoordinateSpace, coordinateSpaceName)
            .environment(\.composerPullUpSheetAnchorHandler, { rect in
                updateAnchor(rect)
            })
        }
        .onReceive(controller.expansionPublisher) { expanded in
            onExpansionChanged(expanded)
        }
        .onChange(of: isHandleVisible) { visible in
            if !visible {
                controller.collapseImmediately()
            }
        }
        .onDisappear {
            controller.cancel()
        }
    }

    private func updateAnchor(_ rect: CGRect) {
        let isValid = rect.width > 0.5 && rect.height > 0.5 && rect.origin.x.isFinite && rect.origin.y.isFinite
        if isValid {
            if capsuleFrame != rect {
                capsuleFrame = rect
            }
        } else if capsuleFrame != .zero {
            capsuleFrame = .zero
            controller.collapseImmediately()
        }
    }

    private func updateComposerFrame(_ rect: CGRect) {
        guard rect.height > 0.5, rect.origin.y.isFinite else { return }
        if composerTopY != rect.minY {
            composerTopY = rect.minY
        }
    }
}

/// Holds the controller without publishing progress changes. The host view
/// itself never needs to re-render per frame; only the sheet layer and the
/// handle observe the controller.
@MainActor
private final class ComposerPullUpSheetHostState: ObservableObject {
    let controller: ComposerPullUpSheetController

    init(springResponse: CGFloat) {
        controller = ComposerPullUpSheetController(springResponse: springResponse)
    }
}

// MARK: - Anchor plumbing

private struct OpenComposerModelsKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var openComposerModels: @MainActor () -> Void {
        get { self[OpenComposerModelsKey.self] }
        set { self[OpenComposerModelsKey.self] = newValue }
    }
}

private struct ComposerPullUpSheetCoordinateSpaceKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private extension EnvironmentValues {
    var composerPullUpSheetCoordinateSpace: String? {
        get { self[ComposerPullUpSheetCoordinateSpaceKey.self] }
        set { self[ComposerPullUpSheetCoordinateSpaceKey.self] = newValue }
    }
}

private struct ComposerPullUpSheetAnchorHandlerKey: EnvironmentKey {
    static let defaultValue: ((CGRect) -> Void)? = nil
}

private extension EnvironmentValues {
    var composerPullUpSheetAnchorHandler: ((CGRect) -> Void)? {
        get { self[ComposerPullUpSheetAnchorHandlerKey.self] }
        set { self[ComposerPullUpSheetAnchorHandlerKey.self] = newValue }
    }
}

private struct ComposerPullUpSheetAnchorModifier: ViewModifier {
    @Environment(\.composerPullUpSheetCoordinateSpace) private var coordinateSpaceName
    @Environment(\.composerPullUpSheetAnchorHandler) private var anchorHandler

    func body(content: Content) -> some View {
        // [T-ios-geometry-observer-crash] Measure via onGeometryChange rather
        // than a background GeometryReader + preference: writing state from the
        // GeometryReader observer path can trip the iOS 18 async renderer. The
        // action fires with the initial value too, covering the old onAppear seed.
        content.onGeometryChange(for: CGRect.self) { proxy in
            guard let coordinateSpaceName, anchorHandler != nil else { return .zero }
            return proxy.frame(in: .named(coordinateSpaceName))
        } action: { rect in
            anchorHandler?(rect)
        }
    }
}

extension View {
    /// Reports this view's frame in the enclosing `ComposerPullUpSheetHost`'s
    /// coordinate space. Attach it to the composer's actual capsule surface
    /// (before outer padding), not to the full input bar container.
    func composerPullUpSheetAnchor() -> some View {
        modifier(ComposerPullUpSheetAnchorModifier())
    }
}

// MARK: - Sheet layer

/// Stable-identity wrapper around the sheet content. The layer re-renders on
/// every progress frame but passes the same revision until the host itself
/// re-renders; SwiftUI then skips re-evaluating the picker's (heavy) body.
private struct PullUpSheetContentBox<Content: View>: View, Equatable {
    let content: Content
    let revision: String

    static func == (lhs: PullUpSheetContentBox<Content>, rhs: PullUpSheetContentBox<Content>) -> Bool {
        lhs.revision == rhs.revision
    }

    var body: some View {
        content
    }
}

private struct ComposerPullUpSheetLayer<Content: View>: View {
    @ObservedObject var controller: ComposerPullUpSheetController
    let configuration: ComposerPullUpSheetConfiguration
    let containerSize: CGSize
    let windowHeight: CGFloat
    let hostBottomGap: CGFloat
    let capsuleFrame: CGRect
    let composerTopY: CGFloat?
    let contentRevision: String
    let content: Content

    var body: some View {
        if controller.isSheetMounted,
           capsuleFrame.width > 0.5,
           capsuleFrame.height > 0.5,
           containerSize.width > 0.5 {
            sheetView(layout: makeLayout())
        }
    }

    private func makeLayout() -> ComposerPullUpSheetLayout {
        ComposerPullUpSheetGeometry.makeLayout(
            configuration: configuration,
            containerSize: containerSize,
            windowHeight: windowHeight,
            hostBottomGap: hostBottomGap,
            capsuleFrame: capsuleFrame,
            composerTopY: composerTopY,
            progress: controller.progress,
            isDragging: controller.isDragging,
            isExpanded: controller.isExpanded
        )
    }

    private func sheetView(layout: ComposerPullUpSheetLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
        return ZStack(alignment: .top) {
            PullUpSheetContentBox(content: content, revision: contentRevision)
                .equatable()
                .frame(width: layout.contentWidth, height: layout.contentHeight, alignment: .top)
                .padding(.top, layout.contentTopOffset)
                .opacity(layout.contentOpacity)
                .allowsHitTesting(layout.contentInteractive)
                .accessibilityHidden(!layout.contentInteractive)
        }
        .frame(width: layout.panelWidth, height: layout.panelHeight, alignment: .top)
        .clipShape(shape)
        .background {
            shape.fill(PsycheColors.bgElevatedPrimary)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
        .overlay {
            shape.strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .opacity(layout.sheetOpacity)
        .position(x: layout.panelMidX, y: layout.panelMidY)
    }
}

// MARK: - Handle

private struct ComposerPullUpHandleView: View {
    @ObservedObject var controller: ComposerPullUpSheetController
    let configuration: ComposerPullUpSheetConfiguration
    let containerSize: CGSize
    let windowHeight: CGFloat
    let hostBottomGap: CGFloat
    let capsuleFrame: CGRect
    let composerTopY: CGFloat?
    let reduceMotion: Bool
    let onPullBegan: () -> Void

    var body: some View {
        if capsuleFrame.width > 0.5, capsuleFrame.height > 0.5, containerSize.width > 0.5 {
            let layout = ComposerPullUpSheetGeometry.makeLayout(
                configuration: configuration,
                containerSize: containerSize,
                windowHeight: windowHeight,
                hostBottomGap: hostBottomGap,
                capsuleFrame: capsuleFrame,
                composerTopY: composerTopY,
                progress: controller.progress,
                isDragging: controller.isDragging,
                isExpanded: controller.isExpanded
            )
            let hitSize = ComposerPullUpSheetMetrics.handleHitSize
            ZStack {
                Color.clear
                ComposerPullUpHandle(isDragging: controller.isDragging, reduceMotion: reduceMotion)
            }
            .frame(width: hitSize.width, height: hitSize.height)
            .contentShape(Rectangle())
            .gesture(dragGesture(travel: layout.travel))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(configuration.accessibilityLabel))
            .accessibilityValue(accessibilityStateText)
            .accessibilityHint(Text(configuration.accessibilityHint))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    controller.expand(reduceMotion: reduceMotion)
                case .decrement:
                    controller.collapse(reduceMotion: reduceMotion)
                @unknown default:
                    break
                }
            }
            .position(x: layout.panelMidX, y: layout.handleCenterY)
        }
    }

    private var accessibilityStateText: Text {
        controller.isExpanded ? Text("Expanded") : Text("Collapsed")
    }

    private func dragGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if !controller.isDragging {
                    onPullBegan()
                    controller.beginDrag(travel: travel)
                }
                controller.updateDrag(translation: value.translation.height)
            }
            .onEnded { value in
                guard controller.isDragging else { return }
                controller.endDrag(
                    predictedTranslation: value.predictedEndTranslation.height,
                    reduceMotion: reduceMotion
                )
            }
    }
}

/// The handle: a single grey rounded bar, no outer capsule. Grows slightly
/// wider while dragging as direct feedback that the gesture is active. Its
/// position is driven by the shared layout so it rides the panel's top edge.
private struct ComposerPullUpHandle: View {
    let isDragging: Bool
    let reduceMotion: Bool

    var body: some View {
        let width = isDragging
            ? ComposerPullUpSheetMetrics.handleBarDraggingWidth
            : ComposerPullUpSheetMetrics.handleBarSize.width
        Capsule(style: .continuous)
            // Solid light grey (no alpha): a flat colour lets the bar keep the
            // same weight over the message list and over the model sheet.
            .fill(Color(uiColor: UIColor { style in
                style.userInterfaceStyle == .dark
                    ? UIColor(white: 0.72, alpha: 1)
                    : UIColor(white: 0.80, alpha: 1)
            }))
            .frame(width: width, height: ComposerPullUpSheetMetrics.handleBarSize.height)
            .animation(PsycheMotion.resolved(.easeOut(duration: 0.12), reduceMotion: reduceMotion), value: isDragging)
    }
}
