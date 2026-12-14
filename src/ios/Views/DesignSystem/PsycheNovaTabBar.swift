import SwiftUI
import UIKit

/// Compact customizable icon-only bottom bar (`Home` · pinned custom tools · `More`).
///
/// Design rules:
/// - Centered compact layout: slots use a capped max width so removing tools pulls the remaining
///   icons inward toward the center instead of stretching them across the screen edges.
/// - The icon row floats over the page. The selected icon has its own tinted pill.
/// - On iOS 26 the system segmented control supplies the resting and moving lens.
/// - Releasing a horizontal scrub commits the destination through the route host.
/// - Long-pressing a pinned custom tool lifts its slot for the unpin action.
/// - While dragging an Explore card over the bar, smoothly inserts a live preview icon slot so the
///   centered bar expands outward to welcome the dropped tool.
struct PsycheNovaTabBar: View {
    let selection: PsycheNovaDestination
    @ObservedObject var tabStore: PsycheNovaTabStore
    @ObservedObject var pinDragState: PsycheNovaPinDragState
    @ObservedObject private var jobs = AgentJobRegistry.shared
    var onSelectDestination: (PsycheNovaDestination) -> Void
    var onReselect: ((PsycheNovaDestination) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private struct PinLift {
        var tool: PsycheNovaPinnedTool
        var translation: CGSize
        var insertionIndex: Int?
    }

    @GestureState private var legacyPinLift: PinLift?
    @State private var nativePinLift: PinLift?
    private var pinLift: PinLift? { nativePinLift ?? legacyPinLift }
    @GestureState private var scrubTracking = false
    @State private var unpinMenuTool: PsycheNovaPinnedTool?
    @State private var isScrubbing = false
    @State private var suppressesTabTap = false
    @State private var scrubX: CGFloat = 0
    @State private var scrubHoveredDestination: PsycheNovaDestination?
    @State private var nativeHoveredDestination: PsycheNovaDestination?
    @State private var scrubFeedback = UISelectionFeedbackGenerator()

    static let barHeight: CGFloat = 58
    static let bottomPadding: CGFloat = 0
    /// Total height reserved above the system bottom safe area so the Composer never overlaps the bar.
    static let totalClearance: CGFloat = barHeight + bottomPadding

    private static let restingPillMinWidth: CGFloat = 54
    private static let restingPillWidth: CGFloat = 68
    private static let restingPillHeight: CGFloat = 46
    private var usesNativeLens: Bool {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency { return true }
        return false
    }

    private var showsNativeSelection: Bool {
        usesNativeLens && pinLift == nil && pinDragState.draggingTool == nil
    }

    private var subAgentActivity: SubAgentActivity? {
        jobs.subAgentActivities.values.max { $0.rawValue < $1.rawValue }
    }

    private var allDestinations: [PsycheNovaDestination] {
        var items: [PsycheNovaDestination] = [.home]
        items.append(contentsOf: tabStore.pinnedTools.map { .tool($0) })
        items.append(.more)
        return items
    }

    var body: some View {
        let destinations = allDestinations
        let dropSlot = pinDragState.insertionIndex.flatMap { _ in pinDragState.draggingTool.map { PsycheNovaDestination.tool($0) } }
        let items = displayedDestinations(dropSlot: dropSlot)
        let rightToLeft = layoutDirection == .rightToLeft

        GeometryReader { proxy in
            let geometry = PsycheNovaBarGeometry(bounds: CGRect(origin: .zero, size: proxy.size),
                                              rightToLeft: rightToLeft)
            let globalGeometry = PsycheNovaBarGeometry(bounds: proxy.frame(in: .global), rightToLeft: rightToLeft)
            let row = geometry.row(count: items.count)
            ZStack(alignment: .topLeading) {
                if #available(iOS 26.0, *), usesNativeLens {
                    let nativeRow = geometry.row(count: destinations.count)
                    PsycheNativeNovaSegments(
                        items: destinations,
                        selection: showsNativeSelection ? selection : nil,
                        slotWidth: geometry.slotWidth(count: destinations.count),
                        rightToLeft: rightToLeft,
                        acceptsInput: pinDragState.draggingTool == nil && unpinMenuTool == nil,
                        onActivate: { destination, isSwipe in
                            if !isSwipe || destination != selection { activate(destination) }
                        },
                        onHover: { nativeHoveredDestination = $0 },
                        onPin: { tool, phase, x, y, translation in
                            let globalRow = globalGeometry.row(count: destinations.count)
                            let point = CGPoint(x: globalRow.minX + x,
                                                y: globalRow.midY - (Self.restingPillHeight + 4) / 2 + y)
                            updateNativePin(tool, phase: phase, point: point,
                                            translation: translation, geometry: globalGeometry)
                        }
                    )
                    .frame(width: nativeRow.width, height: Self.restingPillHeight + 4)
                    .position(x: nativeRow.midX, y: nativeRow.midY)
                }

                HStack(spacing: PsycheNovaBarGeometry.spacing) {
                    ForEach(Array(items.enumerated()), id: \.element) { index, destination in
                        tabSlot(for: destination, width: geometry.slotWidth(count: items.count),
                                isDropSlot: destination == dropSlot, geometry: globalGeometry, index: index)
                    }
                }
                .frame(height: Self.barHeight)
                .background {
                    if isScrubbing {
                        restingMaterialPill
                            .frame(width: min(Self.restingPillWidth, geometry.slotWidth(count: items.count)))
                            .position(x: scrubX - row.minX, y: Self.barHeight / 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Capsule())
                .simultaneousGesture(scrubGesture(items: destinations, geometry: geometry),
                                     including: usesNativeLens ? .none : .all)
                .allowsHitTesting(!usesNativeLens)
                .accessibilityHidden(usesNativeLens)
                .position(x: row.midX, y: row.midY)
            }
        }
        .coordinateSpace(name: "novaTabBarSpace")
        .frame(height: Self.barHeight)
        .background {
            NovaToolBarMarker(state: pinDragState, rightToLeft: rightToLeft)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, Self.bottomPadding)
        .onChange(of: scrubTracking) { tracking in
            if !tracking, isScrubbing {
                // A cancelled recognizer resets GestureState without calling onEnded.
                Task { @MainActor in
                    await Task.yield()
                    if !scrubTracking { finishScrub(select: nil) }
                }
            }
        }
        .onChange(of: pinDragState.draggingTool) { tool in
            if tool != nil {
                unpinMenuTool = nil
                if isScrubbing { finishScrub(select: nil) }
            }
        }
        .onDisappear {
            isScrubbing = false
            suppressesTabTap = false
            scrubHoveredDestination = nil
            nativeHoveredDestination = nil
            unpinMenuTool = nil
            nativePinLift = nil
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: tabStore.pinnedTools)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isScrubbing)
    }

    private func displayedDestinations(dropSlot: PsycheNovaDestination?) -> [PsycheNovaDestination] {
        let moving = dropSlot ?? pinLift.map { .tool($0.tool) }
        let index = pinDragState.insertionIndex ?? pinLift?.insertionIndex
        guard let moving, let index else { return allDestinations }
        let replaced = pinDragState.replacingTool.map { PsycheNovaDestination.tool($0) }
        var items = allDestinations.filter { $0 != moving && $0 != replaced }
        items.insert(moving, at: min(index + 1, items.count - 1))
        return items
    }

    @ViewBuilder
    private func tabSlot(for dest: PsycheNovaDestination, width: CGFloat,
                         isDropSlot: Bool, geometry: PsycheNovaBarGeometry, index: Int) -> some View {
        let isSelected = (selection == dest)
        let hovered = usesNativeLens ? nativeHoveredDestination : scrubHoveredDestination
        let isVisuallyActive = hovered.map { $0 == dest } ?? isSelected
        let activity = dest == .tool(.subAgents) ? subAgentActivity : nil
        let showsActivity = activity != nil && !isScrubbing

        let capsuleLabel = ZStack {
            if isDropSlot {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    .opacity(pinDragState.revealsLandingIcon ? 0 : 1)
            }
            if case .tool(let tool) = dest, pinLift?.tool == tool, !isSelected {
                restingMaterialPill
            }
            if isSelected && !isScrubbing && !showsNativeSelection {
                restingMaterialPill
                    .scaleEffect(x: showsActivity ? 1.04 : 1, y: showsActivity ? 1.08 : 1)
            }

            tabIcon(for: dest, selected: isVisuallyActive)
                .foregroundStyle(isVisuallyActive ? PsycheColors.iconPrimary : PsycheColors.iconSecondary)
                .modifier(PsycheTabActivityMark(activity: isScrubbing ? nil : activity))
                .opacity(isDropSlot && !pinDragState.revealsLandingIcon ? 0 : 1)
        }
        .frame(width: min(width, Self.restingPillWidth))
        .frame(height: Self.restingPillHeight)
        .background {
            if dest == .tool(.subAgents) {
                Capsule()
                    .fill(PsycheColors.interactiveSecondaryBg)
                    .frame(width: showsActivity ? 60 : 42, height: showsActivity ? 38 : 30)
                    .opacity(showsActivity && !isSelected ? 1 : 0)
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: activity)
        .contentShape(Capsule())

        let button = Button {
            guard !isScrubbing, !suppressesTabTap, pinLift == nil, unpinMenuTool == nil,
                  pinDragState.draggingTool == nil else { return }
            activate(dest)
        } label: {
            capsuleLabel
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(accessibilityLabel(for: dest))
        .accessibilityValue(Text(activity?.title ?? ""))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])

        Group {
            if case .tool(let tool) = dest {
                button
                    .scaleEffect(pinLift?.tool == tool && !reduceMotion ? 1.12 : 1)
                    .offset(y: pinLift?.tool == tool && !reduceMotion
                            ? min(38, max(0, pinLift?.translation.height ?? 0)) : 0)
                    .modifier(PinnedTabEditingMotion(
                        isEditing: pinDragState.draggingTool != nil && !pinDragState.isFlying && !isDropSlot && !reduceMotion,
                        reversed: index.isMultiple(of: 2)
                    ))
                    .simultaneousGesture(pinnedToolGesture(for: tool, geometry: geometry))
                    .accessibilityAction(named: Text("Unpin from Tab Bar")) { unpin(tool) }
                    .popover(isPresented: Binding(
                        get: { unpinMenuTool == tool },
                        set: { if !$0, unpinMenuTool == tool { unpinMenuTool = nil } }
                    )) {
                        if #available(iOS 16.4, *) {
                            unpinMenuButton(for: tool).presentationCompactAdaptation(.popover)
                        } else {
                            unpinMenuButton(for: tool)
                        }
                    }
            } else {
                button
            }
        }
        .frame(width: width, height: Self.barHeight)
        .allowsHitTesting(!isDropSlot)
        .accessibilityHidden(isDropSlot)
    }

    private func pinnedToolGesture(for tool: PsycheNovaPinnedTool, geometry: PsycheNovaBarGeometry) -> some Gesture {
        LongPressGesture(minimumDuration: PsycheMotion.longPressDuration,
                         maximumDistance: PsycheMotion.longPressAllowableMovement)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($legacyPinLift) { value, lift, transaction in
                guard case .second(true, let drag) = value, !isScrubbing, pinDragState.draggingTool == nil else { return }
                let translation = drag?.translation ?? .zero
                let index = drag.flatMap {
                    pinnedToolInsertion(at: $0.location, translation: translation, tool: tool, geometry: geometry)
                }
                if lift?.tool != tool || lift?.insertionIndex != index {
                    transaction.animation = PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)
                }
                lift = PinLift(tool: tool, translation: translation, insertionIndex: index)
            }
            .onEnded { value in
                guard !isScrubbing, pinDragState.draggingTool == nil else { return }
                guard case .second(true, let drag) = value else { return }
                suppressesTabTap = true
                releaseTabTapSuppression()
                finishPin(tool, at: drag?.location, translation: drag?.translation ?? .zero, geometry: geometry)
            }
    }

    private func updateNativePin(_ tool: PsycheNovaPinnedTool, phase: UIGestureRecognizer.State,
                                 point: CGPoint, translation: CGSize, geometry: PsycheNovaBarGeometry) {
        switch phase {
        case .began, .changed:
            let index = pinnedToolInsertion(at: point, translation: translation, tool: tool, geometry: geometry)
            let oldIndex = nativePinLift?.insertionIndex
            withAnimation(oldIndex == index ? nil : PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                nativePinLift = PinLift(tool: tool, translation: translation, insertionIndex: index)
            }
        case .ended:
            nativePinLift = nil
            finishPin(tool, at: point, translation: translation, geometry: geometry)
        case .cancelled, .failed:
            nativePinLift = nil
        default:
            break
        }
    }

    private func finishPin(_ tool: PsycheNovaPinnedTool, at point: CGPoint?,
                           translation: CGSize, geometry: PsycheNovaBarGeometry) {
        let row = geometry.row(count: allDestinations.count)
        if let point, point.y > row.maxY, translation.height > 28, translation.height > abs(translation.width) {
            unpin(tool)
        } else if let point, let index = pinnedToolInsertion(at: point, translation: translation, tool: tool, geometry: geometry) {
            tabStore.pin(tool, at: index)
        } else if hypot(translation.width, translation.height) < PsycheMotion.longPressAllowableMovement {
            unpinMenuTool = tool
        }
    }

    private func pinnedToolInsertion(at point: CGPoint, translation: CGSize, tool: PsycheNovaPinnedTool,
                                     geometry: PsycheNovaBarGeometry) -> Int? {
        let pinned = tabStore.pinnedTools
        guard canStartScrub(translation), let source = pinned.firstIndex(of: tool),
              case .insertion(let index, _) = geometry.drop(at: point, pinnedCount: pinned.count, sourceIndex: source,
                                                           capacity: PsycheNovaTabStore.maxPinnedCount) else { return nil }
        return index
    }

    private func unpinMenuButton(for tool: PsycheNovaPinnedTool) -> some View {
        Button(role: .destructive) {
            unpinMenuTool = nil
            unpin(tool)
        } label: {
            PsycheLabel("Unpin from Tab Bar", icon: .pinOff)
                .padding(PsycheSpacing.md)
        }
    }

    private func unpin(_ tool: PsycheNovaPinnedTool) {
        withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
            if selection == .tool(tool) { select(.home) }
            tabStore.unpin(tool)
        }
    }

    private var restingMaterialPill: some View {
        Capsule()
            .fill(colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.075))
            .frame(minWidth: Self.restingPillMinWidth, maxWidth: Self.restingPillWidth)
            .frame(height: Self.restingPillHeight)
    }

    private func scrubGesture(items: [PsycheNovaDestination], geometry: PsycheNovaBarGeometry) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .named("novaTabBarSpace"))
            .updating($scrubTracking) { value, tracking, _ in
                guard pinLift == nil, pinDragState.draggingTool == nil else { return }
                if tracking || canStartScrub(value.translation) { tracking = true }
            }
            .onChanged { value in
                guard pinLift == nil, pinDragState.draggingTool == nil else { return }
                if !isScrubbing {
                    guard canStartScrub(value.translation) else { return }
                    isScrubbing = true
                    suppressesTabTap = true
                    scrubFeedback.prepare()
                }
                guard let index = geometry.nearestSlot(to: value.location.x, count: items.count) else { return }
                let first = geometry.slot(at: 0, count: items.count).midX
                let last = geometry.slot(at: items.count - 1, count: items.count).midX
                scrubX = min(max(value.location.x, min(first, last)), max(first, last))
                let target = items[index]
                if target != scrubHoveredDestination {
                    scrubHoveredDestination = target
                    scrubFeedback.selectionChanged()
                }
            }
            .onEnded { value in
                guard isScrubbing else { return }
                let index = geometry.nearestSlot(to: value.location.x, count: items.count)
                let target = index.map { items[$0] }
                finishScrub(select: pinLift == nil && pinDragState.draggingTool == nil ? target : nil)
            }
    }

    private func canStartScrub(_ translation: CGSize) -> Bool {
        abs(translation.width) >= 10 && abs(translation.width) >= abs(translation.height)
    }

    private func finishScrub(select target: PsycheNovaDestination?) {
        withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
            isScrubbing = false
            scrubHoveredDestination = nil
        }
        if let target, target != selection { select(target) }
        releaseTabTapSuppression()
    }

    private func releaseTabTapSuppression() {
        Task { @MainActor in
            await Task.yield()
            if !isScrubbing { suppressesTabTap = false }
        }
    }

    private func activate(_ destination: PsycheNovaDestination) {
        if destination == selection { onReselect?(destination) }
        else {
            UISelectionFeedbackGenerator().selectionChanged()
            select(destination)
        }
    }

    private func select(_ destination: PsycheNovaDestination) {
        onSelectDestination(destination)
    }

    @ViewBuilder
    private func tabIcon(for dest: PsycheNovaDestination, selected: Bool) -> some View {
        switch dest {
        case .home:
            PsycheIconView(selected ? .homeFilled : .home, size: 29)
        case .tool(let tool):
            PsycheIconView(tool.navigationIcon, size: 29)
        case .more:
            PsycheIconView(selected ? .moreFilled : .more, size: 28)
        }
    }

    private func accessibilityLabel(for dest: PsycheNovaDestination) -> Text {
        switch dest {
        case .home: Text("Home")
        case .tool(let tool): Text(tool.title)
        case .more: Text("More")
        }
    }
}

/// UIKit keeps ownership of the lens and its touch tracking. The SwiftUI
/// layer above it draws Psyche's icons and the temporary pin-drop slots.
@available(iOS 26.0, *)
private struct PsycheNativeNovaSegments: UIViewRepresentable {
    let items: [PsycheNovaDestination]
    let selection: PsycheNovaDestination?
    let slotWidth: CGFloat
    let rightToLeft: Bool
    let acceptsInput: Bool
    let onActivate: (PsycheNovaDestination, Bool) -> Void
    let onHover: (PsycheNovaDestination?) -> Void
    let onPin: (PsycheNovaPinnedTool, UIGestureRecognizer.State, CGFloat, CGFloat, CGSize) -> Void

    func makeUIView(context: Context) -> Control { Control(configuration: self) }

    func updateUIView(_ view: Control, context: Context) {
        view.apply(self)
    }

    final class Control: UISegmentedControl, UIGestureRecognizerDelegate {
        private var configuration: PsycheNativeNovaSegments
        private var touchOrigin: CGPoint?
        private var hoveredDestination: PsycheNovaDestination?
        private var pinOrigin: CGPoint?
        private var pinTool: PsycheNovaPinnedTool?
        private lazy var pinGesture = UILongPressGestureRecognizer(target: self, action: #selector(trackPin(_:)))

        init(configuration: PsycheNativeNovaSegments) {
            self.configuration = configuration
            super.init(items: nil)
            backgroundColor = .clear
            selectedSegmentTintColor = UIColor.label.withAlphaComponent(0.09)
            setTitleTextAttributes([.foregroundColor: UIColor.clear], for: .normal)
            setTitleTextAttributes([.foregroundColor: UIColor.clear], for: .selected)
            setTitleTextAttributes([.foregroundColor: UIColor.clear], for: .highlighted)

            let gap = CGSize(width: PsycheNovaBarGeometry.spacing, height: 1)
            let clearDivider = UIGraphicsImageRenderer(size: gap).image { _ in }
            setDividerImage(clearDivider, forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
            addTarget(self, action: #selector(selectionChanged), for: .valueChanged)

            pinGesture.minimumPressDuration = PsycheMotion.longPressDuration
            pinGesture.allowableMovement = PsycheMotion.longPressAllowableMovement
            pinGesture.delegate = self
            addGestureRecognizer(pinGesture)

            rebuildSegments()
            apply(configuration)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(configuration:)") }

        func apply(_ configuration: PsycheNativeNovaSegments) {
            let itemsChanged = self.configuration.items != configuration.items
            let geometryChanged = self.configuration.slotWidth != configuration.slotWidth
                || self.configuration.rightToLeft != configuration.rightToLeft
            self.configuration = configuration
            isUserInteractionEnabled = configuration.acceptsInput
            if itemsChanged { rebuildSegments() }
            if itemsChanged || geometryChanged {
                for index in configuration.items.indices {
                    setWidth(configuration.slotWidth, forSegmentAt: index)
                }
            }
            semanticContentAttribute = configuration.rightToLeft ? .forceRightToLeft : .forceLeftToRight
            syncSelection()
        }

        private func rebuildSegments() {
            removeAllSegments()
            for (index, destination) in configuration.items.enumerated() {
                let title: String
                switch destination {
                case .home: title = AppLocalized("Home")
                case .tool(let tool): title = tool.localizedTitle
                case .more: title = AppLocalized("More")
                }
                insertSegment(withTitle: title, at: index, animated: false)
                setWidth(configuration.slotWidth, forSegmentAt: index)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The outer track is separate from the system's selection lens.
            // Hide only that track and leave UIKit's lens/animation in place.
            if let lens = descendant(named: "_UILiquidLensView", of: self) {
                descendant(named: "BackdropView", of: lens)?.isHidden = true
            }
        }

        private func descendant(named name: String, of view: UIView) -> UIView? {
            for child in view.subviews {
                if String(describing: type(of: child)).contains(name) { return child }
                if let match = descendant(named: name, of: child) { return match }
            }
            return nil
        }

        private func destination(at point: CGPoint) -> PsycheNovaDestination? {
            let geometry = PsycheNovaBarGeometry(bounds: bounds, rightToLeft: configuration.rightToLeft)
            return geometry.nearestSlot(to: point.x, count: configuration.items.count)
                .map { configuration.items[$0] }
        }

        private func syncSelection() {
            guard touchOrigin == nil, pinTool == nil else { return }
            let index = configuration.selection.flatMap { configuration.items.firstIndex(of: $0) } ?? Self.noSegment
            if selectedSegmentIndex != index { selectedSegmentIndex = index }
        }

        @objc private func selectionChanged() {
            // VoiceOver and keyboard changes do not come through touchesEnded.
            guard touchOrigin == nil, pinTool == nil,
                  configuration.items.indices.contains(selectedSegmentIndex) else { return }
            configuration.onActivate(configuration.items[selectedSegmentIndex], false)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchOrigin = touches.first?.location(in: self)
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesMoved(touches, with: event)
            guard pinTool == nil, let origin = touchOrigin, let point = touches.first?.location(in: self) else { return }
            let dx = abs(point.x - origin.x)
            guard dx >= 10, dx >= abs(point.y - origin.y) else { return }
            updateHover(destination(at: point))
        }

        private func updateHover(_ destination: PsycheNovaDestination?) {
            guard hoveredDestination != destination else { return }
            hoveredDestination = destination
            configuration.onHover(destination)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let point = touches.first?.location(in: self)
            let origin = touchOrigin
            super.touchesEnded(touches, with: event)
            touchOrigin = nil
            updateHover(nil)
            guard pinTool == nil, let point, let origin else { return }

            let dx = abs(point.x - origin.x)
            let dy = abs(point.y - origin.y)
            if (bounds.contains(point) || dx >= 10), dx >= dy || dy < 10,
               let destination = destination(at: point) {
                configuration.onActivate(destination, dx >= 10)
            } else {
                syncSelection()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            touchOrigin = nil
            updateHover(nil)
            if pinGesture.state != .began && pinGesture.state != .changed { syncSelection() }
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pinGesture else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
            if case .tool? = destination(at: pinGesture.location(in: self)) { return true }
            return false
        }

        @objc private func trackPin(_ recognizer: UILongPressGestureRecognizer) {
            let point = recognizer.location(in: self)
            if recognizer.state == .began, case .tool(let tool)? = destination(at: point) {
                pinTool = tool
                pinOrigin = point
            }
            guard let pinTool, let pinOrigin else { return }
            let translation = CGSize(width: point.x - pinOrigin.x, height: point.y - pinOrigin.y)
            configuration.onPin(pinTool, recognizer.state, point.x, point.y, translation)
            if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
                self.pinTool = nil
                self.pinOrigin = nil
                syncSelection()
            }
        }
    }
}

/// One system material for the whole dock, with Psyche's own glyphs and tint.
struct PsycheNovaGlassCapsule: ViewModifier {
    let reduceTransparency: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content.glassEffect(.regular, in: .capsule)
        } else if reduceTransparency {
            content.background(PsycheColors.bgSecondary, in: Capsule())
        } else {
            content.background {
                Capsule().fill(.thinMaterial)
                    .overlay { Capsule().strokeBorder(PsycheColors.borderDefault, lineWidth: 1) }
            }
        }
    }
}

private struct PinnedTabEditingMotion: ViewModifier {
    let isEditing: Bool
    let reversed: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *), isEditing {
            content.phaseAnimator(reversed ? [3.0, -3.0] : [-3.0, 3.0]) { view, angle in
                view.rotationEffect(.degrees(angle))
            } animation: { _ in .easeInOut(duration: 0.18) }
        } else {
            content
        }
    }
}

/// The cutout and its mark share a single corner frame. The cutout lets the
/// tab surface show through around the mark in both color schemes.
private struct PsycheTabActivityMark: ViewModifier {
    let activity: SubAgentActivity?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let markSize: CGFloat = 8
    private let cutoutSize: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .mask(alignment: .topTrailing) {
                Rectangle()
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .frame(width: cutoutSize, height: cutoutSize)
                            .opacity(activity == nil ? 0 : 1)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .topTrailing) {
                if let activity {
                    mark(for: activity)
                        .frame(width: cutoutSize, height: cutoutSize)
                        .transition(.scale(scale: 0.65).combined(with: .opacity))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder
    private func mark(for activity: SubAgentActivity) -> some View {
        switch activity {
        case .unread:
            Circle()
                .fill(PsycheColors.iconAccent)
                .frame(width: markSize, height: markSize)
        case .failed:
            PsycheIconView(.alertMark, size: markSize)
                .foregroundStyle(PsycheColors.statusErrorText)
        case .running:
            if reduceMotion {
                PsycheIconView(.hourglass, size: markSize)
                    .foregroundStyle(PsycheColors.iconAccent)
            } else {
                ProgressView()
                    .tint(PsycheColors.iconAccent)
                    .scaleEffect(0.5)
            }
        }
    }
}
