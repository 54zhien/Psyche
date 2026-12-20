//
//  ComposerPullUpSheet.swift
//  Psyche - composer pull-up navigation bar + floating glass sheet host
//
//  A reusable host that renders a small, flat (non-Liquid-Glass, no-shadow) drag
//  bar directly above the composer capsule and a floating glass sheet behind the
//  composer. The sheet is layered BELOW the composer in the same ZStack, so the
//  composer always stays visible and usable above it.
//
//  Interaction contract:
//  - The bar only drags: a tap (or a sub-threshold wiggle) never toggles the
//    sheet. Drafted by a DragGesture with a 4pt minimum distance and an
//    `isDragging` guard on end.
//  - Dragging up grows the sheet from behind the composer: width, height and
//    corner radius all interpolate with the live progress; release snaps to
//    expanded/collapsed by projected progress (velocity-aware) with a
//    critically damped, interruptible spring.
//  - Dragging down from the bar or the sheet's top grabber collapses it. The
//    top grabber appears once the sheet is expanded/settled; it stays part of
//    the same continuous drag model.
//  - The area outside the sheet is not dimmed or hit-blocked: the sheet is
//    non-modal and only its own rounded shape receives touches.
//
//  Geometry:
//  - The composer attaches `.composerPullUpSheetAnchor()` to the capsule/chrome
//    it wants the bar and sheet anchored to. Its rect is measured in the host's
//    named coordinate space, so keyboard rises, multiline growth, voice mode,
//    edit mode and attachment grids all move the bar with the actual capsule
//    top instead of a hard-coded offset.
//  - Sheet height is computed from the window height (not the host's keyboard-
//    affected height) so dismissing the keyboard while a drag begins cannot
//    resize the sheet mid-drag.
//  - Callers reserve `ComposerPullUpSheetMetrics.reservedTopHeight` above the
//    anchored capsule so the bar's hit region never overlaps content sitting
//    directly above the composer (approval banners, tool previews, mentions).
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
    var horizontalMargin: CGFloat = 12
    /// Keeps the expanded sheet's top below the status/navigation chrome.
    var sheetTopClearance: CGFloat = 64
    /// How much narrower (and shorter) the sheet starts while hidden behind
    /// the composer; both dimensions still interpolate with progress.
    var collapsedWidthReduction: CGFloat = 96
    var collapsedHeight: CGFloat = 48
    var collapsedCornerRadius: CGFloat = 28
    var expandedCornerRadius: CGFloat = 38
    /// Top strip of the sheet that hosts the pull-down grabber (also its drag
    /// target once expanded). The picker content starts below it.
    var topGrabberStripHeight: CGFloat = 30
    /// Gap between expanded content and the top of the composer stack (the
    /// handle band and anything stacked above the capsule, such as approval
    /// banners, tool previews or the room's live-speaker/mention strips).
    var composerGap: CGFloat = 8
    /// Minimum usable content area inside the expanded sheet. Normally the
    /// sheet stays at `expandedHeightFraction` of the window; if a tall
    /// composer (attachment grid, expanded multiline field) would leave less
    /// than this, the sheet grows upward instead of squeezing its content away.
    var minimumContentHeight: CGFloat = 220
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
    static let handleBarSize = CGSize(width: 44, height: 18)
    static let handleBarDraggingWidth: CGFloat = 52
    static let handleBottomInset: CGFloat = 2
    static let handleBarBottomInset: CGFloat = 4
    /// Height callers must reserve above the anchored capsule: hit height
    /// (28) + bottom inset (2). The bar itself sits inside this band.
    static let reservedTopHeight: CGFloat = 30
    static let sheetGrabberSize = CGSize(width: 38, height: 4)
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

/// Shared geometry math for the handle and the sheet layer so both use the
/// exact same finger-to-progress travel.
@MainActor
private enum ComposerPullUpSheetGeometry {
    static func windowHeight(fallback: CGFloat) -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        if let height = window?.bounds.height, height > 1 {
            return height
        }
        return max(fallback, 1)
    }

    /// Distance reserved above the capsule's top edge for the handle band AND
    /// any chrome stacked above the composer (approval banners, tool previews,
    /// live-speaker/mention strips). Measured from the composer closure's actual
    /// top edge so expanded sheet content is never hidden underneath it.
    static func topClearance(
        configuration: ComposerPullUpSheetConfiguration,
        capsuleFrame: CGRect,
        composerTopY: CGFloat?
    ) -> CGFloat {
        let minimum = ComposerPullUpSheetMetrics.reservedTopHeight + configuration.composerGap
        guard let composerTopY, composerTopY.isFinite else { return minimum }
        let overlap = capsuleFrame.minY - composerTopY
        return max(minimum, overlap + configuration.composerGap)
    }

    static func expandedHeight(
        configuration: ComposerPullUpSheetConfiguration,
        windowHeight: CGFloat,
        capsuleHeight: CGFloat,
        topClearance: CGFloat
    ) -> CGFloat {
        let halfScreen = windowHeight * configuration.expandedHeightFraction
        let chrome = capsuleHeight + topClearance
        let withMinimumContent = chrome
            + configuration.topGrabberStripHeight
            + configuration.minimumContentHeight
        let desired = max(configuration.minimumExpandedHeight, halfScreen, withMinimumContent)
        let cap = max(configuration.minimumExpandedHeight, windowHeight - configuration.sheetTopClearance)
        return min(desired, cap)
    }

    static func travel(
        configuration: ComposerPullUpSheetConfiguration,
        windowHeight: CGFloat,
        capsuleHeight: CGFloat,
        topClearance: CGFloat
    ) -> CGFloat {
        let expanded = expandedHeight(
            configuration: configuration,
            windowHeight: windowHeight,
            capsuleHeight: capsuleHeight,
            topClearance: topClearance
        )
        return max(1, expanded - configuration.collapsedHeight)
    }
}

// MARK: - Host

/// Reusable pull-up sheet host. Wraps the caller's composer view and exposes a
/// floating glass sheet behind it.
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
        onPullBegan: @escaping () -> Void = {},
        onExpansionChanged: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder composer: @escaping () -> Composer,
        @ViewBuilder sheetContent: @escaping (ComposerPullUpSheetDismissAction) -> SheetContent
    ) {
        self.configuration = configuration
        self.isHandleVisible = isHandleVisible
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
            let windowHeight = ComposerPullUpSheetGeometry.windowHeight(fallback: proxy.size.height)
            ZStack(alignment: .bottom) {
                ComposerPullUpSheetLayer(
                    controller: controller,
                    configuration: configuration,
                    containerSize: proxy.size,
                    windowHeight: windowHeight,
                    capsuleFrame: capsuleFrame,
                    composerTopY: composerTopY,
                    reduceMotion: reduceMotion,
                    onPullBegan: onPullBegan,
                    content: sheetContent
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
                        capsuleFrame: capsuleFrame,
                        windowHeight: windowHeight,
                        composerTopY: composerTopY,
                        reduceMotion: reduceMotion,
                        onPullBegan: onPullBegan
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
            .coordinateSpace(name: coordinateSpaceName)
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

private struct ComposerPullUpSheetLayout {
    let sheetWidth: CGFloat
    let sheetHeight: CGFloat
    let sheetMidX: CGFloat
    let sheetMidY: CGFloat
    let cornerRadius: CGFloat
    let expandedWidth: CGFloat
    let expandedHeight: CGFloat
    let contentHeight: CGFloat
    let sheetOpacity: Double
    let contentOpacity: Double
    let contentInteractive: Bool
    let travel: CGFloat
}

private struct ComposerPullUpSheetLayer<Content: View>: View {
    @ObservedObject var controller: ComposerPullUpSheetController
    let configuration: ComposerPullUpSheetConfiguration
    let containerSize: CGSize
    let windowHeight: CGFloat
    let capsuleFrame: CGRect
    let composerTopY: CGFloat?
    let reduceMotion: Bool
    let onPullBegan: () -> Void
    let content: (ComposerPullUpSheetDismissAction) -> Content

    var body: some View {
        if controller.isSheetMounted,
           capsuleFrame.width > 0.5,
           capsuleFrame.height > 0.5,
           containerSize.width > 0.5 {
            sheetView(layout: makeLayout())
        }
    }

    private func makeLayout() -> ComposerPullUpSheetLayout {
        let progress = min(1, max(0, controller.progress))

        let availableWidth = max(0, containerSize.width - 2 * configuration.horizontalMargin)
        let expandedWidth = max(120, min(availableWidth, configuration.maximumWidth))
        let collapsedWidthLimit = min(
            expandedWidth - configuration.collapsedWidthReduction,
            capsuleFrame.width - configuration.collapsedWidthReduction
        )
        let collapsedWidth = max(80, collapsedWidthLimit)

        let topClearance = ComposerPullUpSheetGeometry.topClearance(
            configuration: configuration,
            capsuleFrame: capsuleFrame,
            composerTopY: composerTopY
        )
        let expandedHeight = ComposerPullUpSheetGeometry.expandedHeight(
            configuration: configuration,
            windowHeight: windowHeight,
            capsuleHeight: capsuleFrame.height,
            topClearance: topClearance
        )

        let sheetWidth = collapsedWidth + (expandedWidth - collapsedWidth) * progress
        let sheetHeight = configuration.collapsedHeight
            + (expandedHeight - configuration.collapsedHeight) * progress
        let cornerRadius = configuration.collapsedCornerRadius
            + (configuration.expandedCornerRadius - configuration.collapsedCornerRadius) * progress

        // The sheet's bottom edge stays glued to the composer's bottom edge, so
        // at progress 0 it sits entirely behind the capsule and grows upward
        // from behind it. The expanded sheet remains half-screen sized while
        // its lower part tucks under the composer.
        let sheetBottom = capsuleFrame.maxY
        let sheetTop = sheetBottom - sheetHeight
        let sheetMidX = capsuleFrame.midX
        let sheetMidY = sheetTop + sheetHeight * 0.5

        // Reserve the capsule height AND everything stacked above it (handle
        // band, approval banners, tool previews, room strips) so expanded
        // content is never covered by the composer chrome.
        let clearance = capsuleFrame.height + topClearance
        let contentHeight = max(0, expandedHeight - configuration.topGrabberStripHeight - clearance)
        let travel = ComposerPullUpSheetGeometry.travel(
            configuration: configuration,
            windowHeight: windowHeight,
            capsuleHeight: capsuleFrame.height,
            topClearance: topClearance
        )

        let sheetOpacity = Double(min(1, progress / 0.14))
        let contentOpacity = Double(smoothstep(progress, 0.35, 0.85))
        let contentInteractive = !controller.isDragging
            && controller.isExpanded
            && progress >= 0.995

        return ComposerPullUpSheetLayout(
            sheetWidth: sheetWidth,
            sheetHeight: sheetHeight,
            sheetMidX: sheetMidX,
            sheetMidY: sheetMidY,
            cornerRadius: cornerRadius,
            expandedWidth: expandedWidth,
            expandedHeight: expandedHeight,
            contentHeight: contentHeight,
            sheetOpacity: sheetOpacity,
            contentOpacity: contentOpacity,
            contentInteractive: contentInteractive,
            travel: travel
        )
    }

    private func sheetView(layout: ComposerPullUpSheetLayout) -> some View {
        let dismissAction = ComposerPullUpSheetDismissAction { [controller] in
            controller.collapse(reduceMotion: reduceMotion)
        }
        let shape = RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
        return ZStack(alignment: .top) {
            content(dismissAction)
                .frame(width: layout.expandedWidth, height: layout.contentHeight, alignment: .top)
                .padding(.top, configuration.topGrabberStripHeight)
                .opacity(layout.contentOpacity)
                .allowsHitTesting(layout.contentInteractive)
                .accessibilityHidden(!layout.contentInteractive)

            sheetGrabber(layout: layout)
                .accessibilityHidden(!layout.contentInteractive)
        }
        .frame(width: layout.sheetWidth, height: layout.sheetHeight, alignment: .top)
        .psycheFloatingGlassSheet(in: shape, tint: nil, interactive: false, showsShadow: true)
        .opacity(layout.sheetOpacity)
        .position(x: layout.sheetMidX, y: layout.sheetMidY)
    }

    private func sheetGrabber(layout: ComposerPullUpSheetLayout) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(PsycheColors.iconSecondary.opacity(controller.isDragging ? 0.9 : 0.6))
                .frame(
                    width: ComposerPullUpSheetMetrics.sheetGrabberSize.width,
                    height: ComposerPullUpSheetMetrics.sheetGrabberSize.height
                )
        }
        .frame(width: layout.sheetWidth, height: configuration.topGrabberStripHeight)
        .contentShape(Rectangle())
        .gesture(dragGesture(travel: layout.travel))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(configuration.accessibilityLabel))
        .accessibilityValue(accessibilityStateText)
        .accessibilityHint(Text(configuration.collapseHint))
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

    private func smoothstep(_ value: CGFloat, _ edge0: CGFloat, _ edge1: CGFloat) -> CGFloat {
        let denominator = max(0.0001, edge1 - edge0)
        let t = min(1, max(0, (value - edge0) / denominator))
        return t * t * (3 - 2 * t)
    }
}

// MARK: - Handle

private struct ComposerPullUpHandleView: View {
    @ObservedObject var controller: ComposerPullUpSheetController
    let configuration: ComposerPullUpSheetConfiguration
    let capsuleFrame: CGRect
    let windowHeight: CGFloat
    let composerTopY: CGFloat?
    let reduceMotion: Bool
    let onPullBegan: () -> Void

    var body: some View {
        if capsuleFrame.width > 0.5, capsuleFrame.height > 0.5 {
            let hitSize = ComposerPullUpSheetMetrics.handleHitSize
            let centerY = capsuleFrame.minY
                - ComposerPullUpSheetMetrics.handleBottomInset
                - hitSize.height * 0.5

            ZStack(alignment: .bottom) {
                Color.clear
                ComposerPullUpHandle(isDragging: controller.isDragging, reduceMotion: reduceMotion)
                    .padding(.bottom, ComposerPullUpSheetMetrics.handleBarBottomInset)
            }
            .frame(width: hitSize.width, height: hitSize.height, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(dragGesture)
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
            .position(x: capsuleFrame.midX, y: centerY)
        }
    }

    private var accessibilityStateText: Text {
        controller.isExpanded ? Text("Expanded") : Text("Collapsed")
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if !controller.isDragging {
                    onPullBegan()
                    controller.beginDrag(travel: currentTravel)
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

    /// Same finger-to-progress travel as the sheet layout, so dragging from
    /// the handle and from the top grabber feel identical.
    private var currentTravel: CGFloat {
        let topClearance = ComposerPullUpSheetGeometry.topClearance(
            configuration: configuration,
            capsuleFrame: capsuleFrame,
            composerTopY: composerTopY
        )
        return ComposerPullUpSheetGeometry.travel(
            configuration: configuration,
            windowHeight: windowHeight,
            capsuleHeight: capsuleFrame.height,
            topClearance: topClearance
        )
    }
}

/// The non-Liquid, shadowless navigation bar above the composer. Flat capsule
/// fill + hairline border + a small grip line; grows slightly while dragging as
/// direct feedback that the gesture is active.
private struct ComposerPullUpHandle: View {
    let isDragging: Bool
    let reduceMotion: Bool

    var body: some View {
        let width = isDragging
            ? ComposerPullUpSheetMetrics.handleBarDraggingWidth
            : ComposerPullUpSheetMetrics.handleBarSize.width
        ZStack {
            Capsule(style: .continuous)
                .fill(PsycheColors.bgElevatedPrimary)
            Capsule(style: .continuous)
                .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
            Capsule(style: .continuous)
                .fill(PsycheColors.iconSecondary.opacity(isDragging ? 0.95 : 0.62))
                .frame(width: isDragging ? 26 : 20, height: 3)
        }
        .frame(width: width, height: ComposerPullUpSheetMetrics.handleBarSize.height)
        .animation(PsycheMotion.resolved(.easeOut(duration: 0.14), reduceMotion: reduceMotion), value: isDragging)
    }
}
