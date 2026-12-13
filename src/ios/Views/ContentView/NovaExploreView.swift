import SwiftUI

struct NovaExploreView: View {
    @ObservedObject var tabStore: PsycheNovaTabStore
    let bottomClearance: CGFloat
    let isWide: Bool
    let transitionNamespace: Namespace.ID
    let onOpenDrawer: () -> Void
    let onSelectTool: (PsycheNovaPinnedTool) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : (isWide ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    private var isSearching: Bool { searchFocused || !searchText.isEmpty }

    private var matchingTools: [PsycheNovaPinnedTool] {
        let order = tabStore.exploreOrder
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return order }
        return order.filter { tool in
            return tool.localizedTitle.localizedStandardContains(query)
                || tool.titleKey.localizedStandardContains(query)
                || tool.rawValue.localizedStandardContains(query)
        }
    }

    var body: some View {
        Group {
            if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
                exploreScrollContent
                    .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .safeAreaBar(edge: .top, spacing: 0) {
                        header
                    }
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        footer
                            .padding(.bottom, bottomClearance)
                    }
            } else {
                exploreScrollContent
                    .safeAreaInset(edge: .top, spacing: 0) {
                        header
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        footer
                            .padding(.bottom, bottomClearance)
                            .background(alignment: .top) {
                                VStack(spacing: 0) {
                                    PsycheEdgeFadeBar(direction: .bottom, height: PsycheMetrics.Conversation.bottomFadeHeight)
                                    PsycheColors.bgCanvas
                                }
                                .offset(y: -PsycheMetrics.Conversation.bottomFadeHeight)
                                .ignoresSafeArea(edges: .bottom)
                                .allowsHitTesting(false)
                            }
                    }
            }
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
    }

    private var exploreScrollContent: some View {
        ScrollView {
            let tools = matchingTools
            if isSearching {
                HStack {
                    Text("Search Results")
                        .font(PsycheTypography.titleSmall)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") {
                        searchText = ""
                        searchFocused = false
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, PsycheSpacing.sm)
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -8)))
            }
            if tools.isEmpty {
                Text("No matching tools")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, PsycheSpacing.xl)
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(tools) { tool in
                        toolCard(tool)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, PsycheSpacing.sm)
                .padding(.bottom, PsycheSpacing.lg)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isSearching)
    }

    private var header: some View {
        HStack {
            headerButton("Open sidebar", action: onOpenDrawer) {
                PsycheDrawerGlyph(size: 24)
            }
            .modifier(PsycheDrawerAccessibility())
            Spacer()
            headerButton("Settings", action: onOpenSettings) {
                PsycheIconView(.settings, size: 25)
                    .foregroundStyle(PsycheColors.iconPrimary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, PsycheSpacing.xsPlus)
    }

    /// Apple HIG standard 44×44pt circular Liquid Glass control button (iOS 26+),
    /// with elevated hairline-bordered circle fallback on earlier systems.
    private func headerButton<Glyph: View>(
        _ title: LocalizedStringKey,
        action: @escaping () -> Void,
        @ViewBuilder glyph: () -> Glyph
    ) -> some View {
        Button {
            searchFocused = false
            action()
        } label: {
            glyph()
                .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                .modifier(NovaExploreGlassCircle(reduceTransparency: reduceTransparency))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(title))
    }

    private func toolCard(_ tool: PsycheNovaPinnedTool) -> some View {
        let isPinned = tabStore.isPinned(tool)
        return Button {
            searchFocused = false
            onSelectTool(tool)
        } label: {
            NovaExploreCardBody(tool: tool, isPinned: isPinned)
        }
        .buttonStyle(.plain)
        .modifier(ComposerZoomSourceModifier(id: tool.rawValue, namespace: transitionNamespace))
        .accessibilityLabel(Text(tool.title))
        .accessibilityValue(isPinned ? Text("Pinned") : Text(""))
    }

    private var footer: some View {
        VStack(spacing: PsycheSpacing.xsPlus) {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheIconView(.search, size: 23)
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .frame(width: 36)
                    .accessibilityHidden(true)

                TextField("Search", text: $searchText)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }

                if searchText.isEmpty {
                    Color.clear.frame(width: 36)
                        .accessibilityHidden(true)
                } else {
                    Button { searchText = "" } label: {
                        PsycheIconView(.close, size: 16)
                            .foregroundStyle(PsycheColors.iconSecondary)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, PsycheSpacing.sm)
            .frame(height: 48)
            .modifier(NovaExploreGlassCapsule(reduceTransparency: reduceTransparency))
        }
        .padding(.horizontal, 16)
        .padding(.top, PsycheSpacing.xs)
        .padding(.bottom, PsycheSpacing.xsPlus)
    }
}

/// Card shown in the Explore grid.
struct NovaExploreCardBody: View {
    let tool: PsycheNovaPinnedTool
    let isPinned: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.xs) {
                Text(tool.title)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if isPinned {
                    Circle()
                        .fill(tool.exploreGlyphColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }

            Spacer(minLength: 0)

            PsycheIconView(tool.navigationIcon, size: 34)
                .foregroundStyle(tool.exploreGlyphColor)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 108, alignment: .topLeading)
        .background {
            shape.fill(PsycheSettingsHairline.cardFill)
                .shadow(color: .black.opacity(0.04), radius: 10, y: 4)
        }
        .overlay {
            shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
    }
}

private struct NovaExploreGlassCircle: ViewModifier {
    let reduceTransparency: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            content
                .background(PsycheSettingsHairline.cardFill, in: Circle())
                .overlay {
                    Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Circle())
        }
    }
}

private struct NovaExploreGlassCapsule: ViewModifier {
    let reduceTransparency: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(PsycheSettingsHairline.cardFill, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        }
    }
}
