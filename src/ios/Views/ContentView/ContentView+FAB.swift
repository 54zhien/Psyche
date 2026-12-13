//
//  ContentView+FAB.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView, floating buttons: the draggable new-chat and search FABs and
//  the search bar they expand into (Liquid Glass on iOS 26+). Their drag /
//  focus state and glass namespace are stored in ContentView.swift.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - FAB Row (New Chat + Search)

    /// A full-size target keeps the clear glyph easy to tap inside the capsule.
    private var searchClearButton: some View {
        Button { dismissSearch() } label: {
            Group {
                if #available(iOS 26.0, *) {
                    PsycheIconView(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                } else {
                    PsycheIconView(systemName: "xmark.circle.fill")
                }
            }
            .foregroundStyle(PsycheColors.textSecondary)
            // [T-ios-search-bar-glass-hit-hole] Include the area around the glyph.
            .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Cancel"))
    }

    /// [T-ios-crash-objectdestroy-fab-uaf] `static`, deliberately.
    ///
    /// This is a pure function of its parameters — it reads no instance state.
    /// But as an INSTANCE method, calling it from inside `DraggableFAB`'s
    /// stored `label` closure captured `self`, which drags an entire
    /// ContentView struct copy into that closure's heap context. When SwiftUI
    /// tears the graph down it releases the closure, destroying the stale copy
    /// field by field — and its `@State` boxes are already gone. That is the
    /// `objectdestroy.90Tm` crash (owner: ContentView), still arriving on
    /// 1.14(21) after `e3579b381` fixed only the `onTap` half.
    ///
    /// Making it static removes the last `self` capture from `label`: every
    /// other reference in there is `Self.`-qualified, a singleton, or the
    /// `fabActions` channel, and `Namespace.ID` is a value type that copies.
    ///
    /// Keep it static. Adding an instance reference here silently reintroduces
    /// the capture and the crash.
    private static func fabCircleSurface<Icon: View>(
        isPrimary: Bool,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        icon().modifier(FABCircleSurface(isPrimary: isPrimary))
    }

    @ViewBuilder
    var fabRow: some View {
        // Wrap draggable FABs in `PsycheLiquidGlassContainer` with a `36pt` merge
        // radius (or `6pt` when search bar is expanded) so the two circular
        // glass FABs stay distinct on opposite edges at rest and exhibit native
        // Liquid Glass adhesion only when dragged close together. Long-press
        // group creation routes through `fabActions.send(.newChatGroupMenu)` +
        // `.confirmationDialog` outside the container so `UIContextMenuInteraction`
        // inside `GlassEffectContainer` is never relied upon.
        PsycheLiquidGlassContainer(spacing: showSearchBar ? 6 : 36) {
            fabRowContent
        }
    }

    var sidebarFABInset: some View {
        fabRow.background(alignment: .bottom) {
            VStack(spacing: 0) {
                PsycheEdgeFadeBar(
                    direction: .bottom,
                    height: PsycheMetrics.Conversation.bottomFadeHeight,
                    color: PsycheColors.bgCanvas
                )
                PsycheColors.bgCanvas.frame(height: PsycheSpacing.s40)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var fabRowContent: some View {
        let searchGlassNamespace = fabGlassNamespace
        let searchAnchor: UnitPoint = fabOnLeft ? .leading : .trailing
        ZStack {
            // New Bot FAB (draggable)
            DraggableFAB(
                fabOnLeft: $fabOnLeft,
                dragOffset: $fabDragOffset,
                didDrag: $fabDidDrag
            ) { [fabActions] in
                // [T-ios-crash-objectdestroy-fab-uaf] Capture ONLY the channel,
                // never self. The drag guard moved to the receiver, which reads
                // the live @State rather than a captured copy.
                fabActions.send(.newChat)
            } label: {
                Self.fabCircleSurface(isPrimary: true) {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                }
                    .accessibilityLabel(Text("New Bot"))
            }

            // Search FAB or inline search bar
            if !botStore.bots.isEmpty || !sessions.isEmpty {
                if showSearchBar {
                    // Inline search bar — fills space between edges, leaving room for New Bot
                    GeometryReader { geo in
                        let fabSize = PsycheSpacing.s56
                        let edgePad = PsycheSpacing.lg
                        let gap = PsycheSpacing.smPlus
                        let barX: CGFloat = fabOnLeft
                            ? edgePad + fabSize + gap
                            : edgePad
                        let barWidth: CGFloat = geo.size.width - edgePad * 2 - fabSize - gap

                        HStack(spacing: PsycheSpacing.sm) {
                            PsycheIconView(systemName: "magnifyingglass")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(PsycheColors.textSecondary)
                                .accessibilityHidden(true)
                            TextField("Search bots & threads...", text: $searchText)
                                .textFieldStyle(.plain)
                                .foregroundStyle(PsycheColors.textPrimary)
                                .autocorrectionDisabled()
                                .focused($searchFocused)
                                .onChange(of: searchText) { _ in scheduleSearch() }
                            searchClearButton
                        }
                        .padding(.leading, PsycheMetrics.Sidebar.rowPaddingH)
                        .padding(.trailing, PsycheMetrics.Sidebar.badgeTrailingPadding)
                        .frame(width: barWidth, height: fabSize)
                        .modifier(SearchBarSurface())
                        // [T-ios-search-bar-glass-hit-hole] `glassEffect(in:)`
                        // RENDERS a capsule but contributes no hit region of
                        // its own, and this row sits in a `safeAreaInset` over
                        // the session List — an inset does not swallow touches
                        // where it has nothing hit-testable. So every point of
                        // the bar not covered by a real control (icon,
                        // TextField, X button) passed the touch straight
                        // through to the cell scrolling underneath and opened
                        // whatever session or folder was there.
                        //
                        // Declaring the capsule's shape restores the hit region
                        // to match what is drawn. NOTE this is necessary but
                        // not sufficient on its own: verified on device that
                        // the capsule still cannot fully consume taps (the
                        // a11y tree exposes no element for it, only its
                        // children), so the durable part of this fix is the
                        // enlarged, explicitly-shaped X target in
                        // `searchClearButton` — that is what the user actually
                        // aims at, and it now hits at all four corners.
                        .contentShape(.capsule)
                        .modifier(FABGlassMorphID(namespace: searchGlassNamespace))
                        .position(x: barX + barWidth / 2, y: fabSize / 2)
                    }
                    .modifier(FABSearchTransition(anchor: searchAnchor))
                    .onAppear { searchFocused = true }
                } else {
                    // Search FAB (draggable, inverted side)
                    DraggableFAB(
                        fabOnLeft: $fabOnLeft,
                        dragOffset: $searchDragOffset,
                        didDrag: $searchDidDrag,
                        inverted: true
                    ) { [fabActions] in
                        fabActions.send(.openSearch)
                    } label: {
                        Self.fabCircleSurface(isPrimary: false) {
                            PsycheIconView(systemName: "magnifyingglass")
                                .font(.system(size: 22, weight: .semibold))
                        }
                            .accessibilityLabel(Text("Search bots & threads..."))
                            .modifier(FABGlassMorphID(namespace: searchGlassNamespace))
                    }
                    .modifier(FABSearchTransition(anchor: searchAnchor))
                }
            }
        }
        .modifier(FABSearchAnimation(showSearchBar: showSearchBar))
        .frame(height: PsycheSpacing.s56)
        .padding(.bottom, PsycheSpacing.xl)
    }
}

private struct FABCircleSurface: ViewModifier {
    let isPrimary: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let icon = content
            .foregroundStyle(isPrimary ? PsycheColors.interactivePrimaryLabel : PsycheColors.textPrimary)
            .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)

        Group {
            if isPrimary {
                if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
                    icon.glassEffect(.regular.tint(PsycheColors.interactivePrimaryBg).interactive(), in: .circle)
                } else {
                    icon
                        .background(PsycheColors.interactivePrimaryBg, in: Circle())
                        .shadow(color: .black.opacity(0.2), radius: PsycheSpacing.sm, y: PsycheSpacing.xs)
                }
            } else if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
                icon.glassEffect(.regular.interactive(), in: .circle)
            } else {
                icon
                    .background(PsycheColors.bgSecondary, in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.15), radius: PsycheSpacing.sm, y: PsycheSpacing.xs)
            }
        }
        // The interaction and menu preview both use the full circular surface.
        .contentShape(Circle())
        .contentShape(.contextMenuPreview, Circle())
    }
}

private struct FABSearchTransition: ViewModifier {
    let anchor: UnitPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .identity : .scale(scale: 0.85, anchor: anchor).combined(with: .opacity))
    }
}

private struct FABSearchAnimation: ViewModifier {
    let showSearchBar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: showSearchBar)
    }
}
