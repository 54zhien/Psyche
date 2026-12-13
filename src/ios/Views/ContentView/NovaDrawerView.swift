import SwiftUI

private enum NovaDrawerMetrics {
    static let bottomPillHeight: CGFloat = 56
}

struct NovaDrawerView<PinnedHeader: View, Content: View, Actions: View>: View {
    let showsActions: Bool
    let showsPinnedHeader: Bool
    let pinnedHeader: PinnedHeader
    let content: Content
    let actions: Actions

    init(
        showsActions: Bool, showsPinnedHeader: Bool,
        @ViewBuilder pinnedHeader: () -> PinnedHeader,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.showsActions = showsActions
        self.showsPinnedHeader = showsPinnedHeader
        self.pinnedHeader = pinnedHeader()
        self.content = content()
        self.actions = actions()
    }

    private var concentricEdgeInset: CGFloat {
        PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: NovaDrawerMetrics.bottomPillHeight)
    }

    private var concentricBottomOffsetY: CGFloat {
        // Overlay bottom sits at `safeBottom` above the physical screen edge.
        // Shift by `(safeBottom - concentricEdgeInset)` so the capsule's physical bottom
        // distance equals its horizontal inset (`R_screen - H/2`), aligning the capsule
        // semicircle centers concentrically with the physical display corners.
        PsycheDisplayGeometry.bottomSafeAreaInset - concentricEdgeInset
    }

    var body: some View {
        contentHost
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if showsActions {
                    actions
                        .modifier(DrawerActionsVisibility())
                        .padding(.horizontal, concentricEdgeInset)
                        .offset(y: concentricBottomOffsetY)
                }
            }
    }

    @ViewBuilder
    private var contentHost: some View {
        let protrusionAboveSafeArea = max(0, NovaDrawerMetrics.bottomPillHeight - concentricBottomOffsetY)
        let clearance = max(56, protrusionAboveSafeArea + 14)
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            content
                .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheSpacing.lg))
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white.opacity(0.32), location: 0.42),
                                .init(color: .white, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: showsPinnedHeader ? 12 : 44)
                        Rectangle().fill(.white)
                    }
                }
                .safeAreaBar(edge: .top, spacing: 0) {
                    if showsPinnedHeader { pinnedHeader }
                }
                .scrollEdgeEffectHidden(true, for: .bottom)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showsActions { Color.clear.frame(height: clearance) }
                }
        } else {
            content
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white.opacity(0.32), location: 0.42),
                                .init(color: .white, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: showsPinnedHeader ? PsycheSpacing.sm : 44)
                        Rectangle().fill(.white)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if showsPinnedHeader { pinnedHeader }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showsActions { Color.clear.frame(height: clearance) }
                }
        }
    }
}

extension ContentView {
    var novaPrimaryDestinations: [PsycheNovaDestination] {
        [.home] + novaTabStore.pinnedTools.map { .tool($0) } + [.more]
    }

    var novaDrawerHorizontalInset: CGFloat {
        // Edge-to-edge surface: rows carry their own text inset so the drawer
        // never reads as a floating card with side gutters.
        0
    }

    var novaDrawer: some View {
        let inset = novaDrawerHorizontalInset
        return NovaDrawerView(
            showsActions: true,
            showsPinnedHeader: showSearchBar
        ) {
            if showSearchBar {
                novaSearchHeader
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.top, PsycheSpacing.lg)
                    .padding(.bottom, PsycheSpacing.sm)
            }
        } content: {
            // Whole drawer scrolls as one unified Pure Bot sheet (top nav + Bots + Active Side Threads).
            sessionList(useNavigationLinks: true)
                .padding(.horizontal, inset)
        } actions: {
            novaDrawerActions
        }
        .accessibilityAction(.escape) { closeNovaDrawer() }
    }

    /// Compact Liquid Glass navigation island rendered inside `stackListBody`,
    /// keeping Psyche's ASCII backdrop open below it before the session cards begin.
    @ViewBuilder
    var novaDrawerPrimaryNavRows: some View {
        if !isSelecting && !showSearchBar {
            Section {
                NovaDrawerToolIsland(
                    destinations: novaPrimaryDestinations,
                    selection: novaDestination,
                    onSelect: selectNovaDestination
                )
                .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .modifier(SelectionDisabledIfAvailable())
            } header: {
                Color.clear
                    .frame(height: 8)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Color.clear
                    .frame(height: 42)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private var novaSearchHeader: some View {
        HStack(spacing: PsycheSpacing.sm) {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheIconView(.search, size: 22)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityHidden(true)
                TextField("Search bots & threads", text: $searchText)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onChange(of: searchText) { _ in scheduleSearch() }
                    .onSubmit { searchFocused = false }
                if !searchText.isEmpty {
                    novaDrawerIcon("Clear search", icon: .close) {
                        searchText = ""
                        scheduleSearch()
                    }
                }
            }
            .padding(.leading, PsycheSpacing.md)
            .padding(.trailing, searchText.isEmpty ? PsycheSpacing.md : 0)
            .frame(minHeight: 48)
            .modifier(NovaDrawerGlassCapsule())

            Button("Cancel", action: dismissSearch)
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textPrimary)
                .frame(minHeight: 48)
                .buttonStyle(PsychePressableButtonStyle())
        }
    }

    private var novaSelectionHeader: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            Group {
                if selectedIds.isEmpty {
                    Text("Select Sessions")
                } else {
                    Text("\(selectedIds.count) Selected")
                }
            }
            .font(PsycheTypography.titleSmall)
            .accessibilityAddTraits(.isHeader)
            HStack {
                Button("Cancel") {
                    isSelecting = false
                    selectedIds.removeAll()
                }
                Spacer(minLength: PsycheSpacing.sm)
                let allSelected = !sessions.isEmpty && selectedIds.count == sessions.count
                Button {
                    selectedIds = allSelected ? [] : Set(sessions.map(\.id))
                } label: {
                    if allSelected {
                        Text("Deselect All")
                    } else {
                        Text("Select All")
                    }
                }
            }
            .font(PsycheTypography.labelLarge)
            .frame(minHeight: 44)
        }
        .foregroundStyle(PsycheColors.textPrimary)
    }

    var novaSplitDestinations: some View {
        HStack(spacing: PsycheSpacing.xxs) {
            ForEach(novaPrimaryDestinations) { destination in
                let isSelected = novaDestination == destination
                Button {
                    selectNovaDestination(destination)
                } label: {
                    PsycheIconView(destination.novaIcon, size: 24)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isSelected ? PsycheColors.interactiveSecondaryBg : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text(destination.novaTitle))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, PsycheSpacing.sm)
        .padding(.bottom, PsycheSpacing.xs)
        .background(PsycheColors.bgCanvas)
    }

    private var novaDrawerActions: some View {
        let pillHeight = NovaDrawerMetrics.bottomPillHeight
        let avatarSize: CGFloat = 38
        let avatarEdgeInset = (pillHeight - avatarSize) / 2 // 9pt concentric with capsule semicircle

        return HStack {
            Button {
                searchFocused = false
                dismissNovaKeyboard()
                editingBot = nil
                showBotEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("New Bot")
                        .font(.system(size: 19, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 26)
                .frame(height: pillHeight)
                .modifier(NovaDrawerNewChatGlassCapsule())
            }
            .buttonStyle(PsychePressableButtonStyle())

            Spacer(minLength: PsycheSpacing.sm)

            HStack(spacing: 6) {
                Button {
                    if showSearchBar { dismissSearch() }
                    else { focusSearch() }
                } label: {
                    PsycheIconView(.search, size: 27)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .frame(width: 52, height: pillHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Search bots & threads"))
                .accessibilityAddTraits(showSearchBar ? .isSelected : [])

                Button { openNovaToolSheet(.settings) } label: {
                    let mainBotIcon = botStore.mainBot?.displayIcon ?? SoulStore.cachedMetadata.icon
                    SoulIconView(icon: mainBotIcon, size: 24)
                        .frame(width: avatarSize, height: avatarSize)
                        .background(PsycheColors.statusSuccessBg, in: Circle())
                        .clipShape(Circle())
                        .frame(width: avatarSize + 8, height: pillHeight)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, max(0, avatarEdgeInset - 4))
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel("Settings")
                .accessibilityValue(Text(verbatim: (botStore.mainBot?.name.isEmpty == false ? botStore.mainBot?.name : nil) ?? soulName))
                .contextMenu { novaProfileMenu }
            }
            .frame(height: pillHeight)
            .modifier(NovaDrawerGlassCapsule())
        }
    }

    @ViewBuilder
    private var novaProfileMenu: some View {
        if #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled {
            Button { openNovaToolSheet(.syncMigrationDetail) } label: {
                Label("Sync Status", image: "psyche_cloud_sync")
            }
        }
        Button { openNovaToolSheet(.rootfsManagement) } label: {
            Label("Rootfs Management", image: "psyche_nav_storage")
        }
        Button { openNovaToolSheet(.browserManagement) } label: {
            Label("Browser Settings", image: "psyche_nav_browser")
        }
        #if DEBUG
        Button(action: toggleDebugScreenAwake) {
            Label("Keep Screen Awake", image: (keepScreenAwake ? PsycheIcon.checkCircleFilled : .sun).rawValue)
        }
        #endif
    }

    private func openNovaToolSheet(_ sheet: ToolSheet) {
        searchFocused = false
        dismissNovaKeyboard()
        closeNovaDrawer()
        activeToolSheet = sheet
    }

    private func novaDrawerIcon(_ label: LocalizedStringKey, icon: PsycheIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PsycheIconView(icon, size: 21)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

private extension PsycheNovaDestination {
    var novaTitle: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .tool(let tool): tool.title
        case .more: "More"
        }
    }

    var novaIcon: PsycheIcon {
        switch self {
        case .home: .home
        case .tool(let tool): tool.navigationIcon
        case .more: .more
        }
    }
}

private struct NovaDrawerGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectTransition(.materialize)
                .contentShape(Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(PsycheColors.borderDefault, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        }
    }
}

private struct NovaDrawerNewChatGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let tintBlue = Color(red: 0.22, green: 0.64, blue: 1.0)

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.tint(Self.tintBlue).interactive(), in: .capsule)
                .glassEffectTransition(.materialize)
                .contentShape(Capsule())
        } else {
            content
                .background(Self.tintBlue, in: Capsule())
                .shadow(color: Self.tintBlue.opacity(0.28), radius: 10, y: 4)
                .contentShape(Capsule())
        }
    }
}

private struct NovaDrawerToolIsland: View {
    let destinations: [PsycheNovaDestination]
    let selection: PsycheNovaDestination
    let onSelect: (PsycheNovaDestination) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var rows: [[PsycheNovaDestination]] {
        let count = destinations.count
        guard count > 0 else { return [] }
        let limit: Int
        if dynamicTypeSize.isAccessibilitySize {
            limit = 2
        } else if count == 4 {
            limit = 2
        } else {
            limit = 3
        }
        return stride(from: 0, to: count, by: limit).map { start in
            Array(destinations[start..<min(start + limit, count)])
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, rowItems in
                HStack(spacing: 6) {
                    ForEach(rowItems) { destination in
                        tile(for: destination)
                    }
                }
            }
        }
        .padding(7)
        .modifier(PsycheFloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
            interactive: false
        ))
    }

    private func tile(for destination: PsycheNovaDestination) -> some View {
        let isSelected = selection == destination
        let selectedFill = Color(red: 0.50, green: 0.54, blue: 0.96)
            .opacity(colorScheme == .dark ? 0.28 : 0.16)
        let selectedBorder = Color(red: 0.62, green: 0.66, blue: 0.98)
            .opacity(colorScheme == .dark ? 0.48 : 0.36)
        let selectedInk = colorScheme == .dark
            ? Color.white
            : Color(red: 0.23, green: 0.25, blue: 0.62)

        return Button {
            onSelect(destination)
        } label: {
            VStack(spacing: 4) {
                PsycheIconView(destination.novaIcon, size: 20)
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Text(destination.novaTitle)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? selectedInk : PsycheColors.textPrimary.opacity(0.90))
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(selectedFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(selectedBorder, lineWidth: PsycheSpacing.px)
                        }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
