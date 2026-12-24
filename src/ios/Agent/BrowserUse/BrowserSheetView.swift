import SwiftUI
import UIKit

private enum BrowserGlassMetrics {
    static let topCapsuleHeight: CGFloat = 40
    static let bottomCapsuleHeight: CGFloat = 52
    static let tabCapsuleHeight: CGFloat = 34
}

private struct SheetCornerRadii: Equatable {
    var top: CGFloat = 38
    var bottom: CGFloat = 55
}

/// Sheet view for observing the browser's live WKWebView(s) via a tab pool.
struct BrowserSheetView: View {
    @ObservedObject var pool: BrowserTabPool
    var isAgentBusy: Bool = false
    var onTakeover: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var addressText: String = ""
    @State private var showHistory = false
    @State private var isFullscreen = false
    @State private var sheetRadii = SheetCornerRadii(
        top: 38,
        bottom: PsycheDisplayGeometry.displayCornerRadius > 0 ? PsycheDisplayGeometry.displayCornerRadius : 38
    )
    @FocusState private var addressFocused: Bool

    private var manager: BrowserUseManager? { pool.activeManager }

    private var topConcentricInset: CGFloat {
        max(10, sheetRadii.top - BrowserGlassMetrics.topCapsuleHeight / 2)
    }

    private var bottomConcentricInset: CGFloat {
        max(12, sheetRadii.bottom - BrowserGlassMetrics.bottomCapsuleHeight / 2)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // Edge-to-edge webview so page content flows beneath the floating glass capsules
                if let manager {
                    BrowserWebView(manager: manager)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: [.top, .bottom])
                        .id(pool.selectedTabId)
                    // [T-ios-webview-error-ui] Safari-style error overlay for
                    // agent/manual navigation failures (blank page otherwise).
                    BrowserLoadErrorOverlay(manager: manager)
                } else {
                    PsycheColors.bgCanvas
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: [.top, .bottom])
                }

                if isAgentBusy {
                    AgentBrowsingOverlay(onTakeover: onTakeover)
                        .transition(reduceMotion ? .identity : .opacity)
                }

                // Floating Liquid Glass chrome aligned concentrically to the sheet card corners
                if !isFullscreen {
                    VStack(spacing: 0) {
                        PsycheEdgeFadeBar(
                            direction: .top,
                            height: topConcentricInset + 104,
                            color: PsycheColors.bgCanvas
                        )
                        .opacity(0.68)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea(.container, edges: [.top])
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    VStack(spacing: 0) {
                        topFloatingControls
                            .padding(.top, topConcentricInset)
                            .padding(.horizontal, topConcentricInset)
                            .allowsHitTesting(!isAgentBusy)

                        Spacer(minLength: 0)

                        VStack(spacing: PsycheSpacing.xsPlus) {
                            if let manager {
                                BrowserDownloadBanner(manager: manager)
                            }
                            bottomFloatingControls
                                .padding(.horizontal, bottomConcentricInset)
                                .allowsHitTesting(!isAgentBusy)
                        }
                        .padding(.bottom, bottomConcentricInset)
                    }
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                    .transition(reduceMotion ? .identity : .opacity)
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
                                    isFullscreen = false
                                }
                            } label: {
                                PsycheIconView(.collapse, size: 16)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .frame(width: BrowserGlassMetrics.topCapsuleHeight, height: BrowserGlassMetrics.topCapsuleHeight)
                                    .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                            .accessibilityLabel(Text("Exit Fullscreen"))
                            .padding(.top, topConcentricInset)
                            .padding(.trailing, topConcentricInset)
                        }

                        Spacer(minLength: 0)

                        // Keep in-flight download banner visible in fullscreen mode too.
                        if let manager {
                            BrowserDownloadBanner(manager: manager)
                                .padding(.bottom, bottomConcentricInset)
                        }
                    }
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                }
            }
            .background {
                SheetCornerRadiiProbe(radii: $sheetRadii)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: isAgentBusy)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button { addressFocused = false } label: {
                        PsycheIconView(.keyboardHide, size: 20)
                    }
                    .accessibilityLabel(Text("Dismiss keyboard"))
                }
            }
            .sheet(isPresented: $showHistory) {
                BrowserHistoryView(historyStore: BrowserHistoryStore.shared) { url in
                    // Ensure a tab exists, then navigate
                    if pool.tabs.isEmpty {
                        pool.ensureTabForUI()
                    }
                    manager?.loadURL(url)
                }
            }
            .onAppear {
                // Ensure at least one tab exists when opened manually
                if pool.tabs.isEmpty {
                    pool.ensureTabForUI()
                }
                addressText = manager?.currentURL ?? ""
            }
            .onDisappear {
                // The sheet stretched each tab's offscreen WKWebView to the
                // sheet width (~620pt), reflowing the page's CSS viewport away
                // from the configured size. Restore every tab's frame + force
                // a reflow so subsequent agent screenshots capture the page at
                // its intended viewport (e.g. 390) instead of a 620-wide
                // layout squeezed into a 390 rect.
                // (T-ios-browser-sheet-viewport-pollution)
                for tab in pool.tabs {
                    tab.manager.restoreViewportFrame()
                }
            }
            .onChange(of: manager?.currentURL) { newURL in
                if !addressFocused {
                    addressText = newURL ?? ""
                }
            }
            .onChange(of: pool.selectedTabId) { _ in
                addressText = manager?.currentURL ?? ""
            }
        }
    }

    // MARK: - Top Floating Controls (Search Row Above Floating Tab Capsules)

    private var topFloatingControls: some View {
        PsycheLiquidGlassContainer(spacing: 5) {
            VStack(spacing: 4) {
                topSearchRow
                if addressFocused {
                    addressChoices
                }
                tabBar
            }
        }
    }

    // A typed address stays on the device until the person chooses a
    // destination. This also makes single-label intranet hosts usable.
    private var addressChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = BrowserAddress.navigationURL(addressText) {
                addressChoice(title: AppLocalized("Open address"), destination: url) {
                    loadAddress(url)
                }
            }
            if let url = BrowserAddress.searchURL(addressText) {
                addressChoice(title: AppLocalized("Search with Bing"), destination: url) {
                    loadAddress(url)
                }
            }
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.vertical, PsycheSpacing.xs)
        .background(PsycheColors.bgCanvas, in: RoundedRectangle(cornerRadius: 16))
    }

    private func addressChoice(title: String, destination: URL, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(PsycheTypography.labelLarge)
                Text(verbatim: destination.absoluteString)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
    }

    private func loadAddress(_ destination: URL) {
        guard !isAgentBusy else { return }
        if pool.tabs.isEmpty { pool.ensureTabForUI() }
        addressFocused = false
        pool.touchActivity()
        manager?.loadURL(destination.absoluteString)
    }

    private var topSearchRow: some View {
        let size = BrowserGlassMetrics.topCapsuleHeight
        return PsycheLiquidGlassContainer(spacing: 5) {
            HStack(spacing: 9) {
                Button {
                    _ = pool.newTab()
                } label: {
                    PsycheIconView(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(width: size, height: size)
                        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(isAgentBusy || pool.tabs.count >= BrowserTabPool.maxTabs)
                .accessibilityLabel(Text("New Tab"))

                Button {
                    showHistory = true
                } label: {
                    PsycheIconView(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(width: size, height: size)
                        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(isAgentBusy)
                .accessibilityLabel(Text("History"))

                searchCapsule

                Button("Done") { dismiss() }
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: size)
                    .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                    .buttonStyle(PsychePressableButtonStyle())
            }
        }
    }

    private var searchCapsule: some View {
        HStack(spacing: PsycheSpacing.xsPlus) {
            BrowserAddressBarIcon(isLoading: manager?.isLoading ?? false)

            TextField("Search or enter URL", text: $addressText)
                .font(PsycheTypography.code)
                .foregroundStyle(PsycheColors.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($addressFocused)
                .disabled(isAgentBusy)
                // Return leaves the choices visible so the destination can
                // be reviewed before any request is sent.
                .onSubmit { addressFocused = true }

            if manager?.isLoading ?? false {
                Button { manager?.webView.stopLoading() } label: {
                    PsycheIconView(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PsycheColors.iconSecondary)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Stop"))
                .transition(.identity)
            }
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .frame(maxWidth: .infinity, minHeight: BrowserGlassMetrics.topCapsuleHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
    }

    // MARK: - Bottom Floating Capsules

    private var bottomFloatingControls: some View {
        HStack(spacing: 0) {
            bottomBackForwardCapsule
            Spacer(minLength: 16)
            bottomReloadFullscreenCapsule
        }
    }

    private var bottomBackForwardCapsule: some View {
        HStack(spacing: 2) {
            Button { pool.touchActivity(); manager?.goBack() } label: {
                PsycheIconView(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 48, height: 46)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(isAgentBusy || !(manager?.canGoBack ?? false))
            .accessibilityLabel(Text("Back"))

            Capsule()
                .fill(PsycheColors.separator.opacity(0.65))
                .frame(width: 1, height: 22)
                .accessibilityHidden(true)

            Button { pool.touchActivity(); manager?.goForward() } label: {
                PsycheIconView(systemName: "chevron.right")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 48, height: 46)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(isAgentBusy || !(manager?.canGoForward ?? false))
            .accessibilityLabel(Text("Forward"))
        }
        .foregroundStyle(PsycheColors.textPrimary)
        .padding(.horizontal, 8)
        .frame(height: BrowserGlassMetrics.bottomCapsuleHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
    }

    private var bottomReloadFullscreenCapsule: some View {
        HStack(spacing: 2) {
            if manager?.isLoading ?? false {
                Button { pool.touchActivity(); manager?.stopLoading() } label: {
                    PsycheIconView(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 46)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(isAgentBusy)
                .accessibilityLabel(Text("Stop"))
                .transition(.identity)
            } else {
                Button { pool.touchActivity(); manager?.reload() } label: {
                    PsycheIconView(systemName: "arrow.clockwise")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 46)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(isAgentBusy)
                .accessibilityLabel(Text("Reload"))
                .transition(.identity)
            }

            Capsule()
                .fill(PsycheColors.separator.opacity(0.65))
                .frame(width: 1, height: 22)
                .accessibilityHidden(true)

            Button {
                withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
                    isFullscreen = true
                }
            } label: {
                PsycheIconView(.expand, size: 19)
                    .frame(width: 48, height: 46)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(isAgentBusy)
            .accessibilityLabel(Text("Fullscreen"))
        }
        .foregroundStyle(PsycheColors.textPrimary)
        .padding(.horizontal, 8)
        .frame(height: BrowserGlassMetrics.bottomCapsuleHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
    }

    // MARK: - Floating Tab Bar

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            PsycheLiquidGlassContainer(spacing: 5) {
                HStack(spacing: 4) {
                    ForEach(pool.tabs) { tab in
                        tabButton(for: tab)
                    }

                    Text("\(pool.tabs.count)/\(BrowserTabPool.maxTabs)")
                        .font(PsycheTypography.labelSmall)
                        .monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.horizontal, PsycheSpacing.sm)
                        .frame(height: 30)
                        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
                        .padding(.leading, 10)
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 8)
            }
        }
        .scrollContentBackground(.hidden)
        .modifier(BrowserScrollClipDisabledModifier())
    }

    private func tabButton(for tab: BrowserTabPool.Tab) -> some View {
        let isSelected = tab.id == pool.selectedTabId
        return Button {
            pool.selectedTabId = tab.id
        } label: {
            HStack(spacing: PsycheSpacing.xs) {
                Text(tabLabel(for: tab))
                    .font(isSelected ? PsycheTypography.labelMedium : PsycheTypography.bodySmall)
                    .foregroundStyle(isSelected ? PsycheColors.textAccent : PsycheColors.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 120)

                if !isAgentBusy {
                    Button {
                        _ = pool.closeTab(id: tab.id)
                    } label: {
                        PsycheIconView(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(PsycheColors.iconSecondary)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .accessibilityLabel(Text("Close"))
                }
            }
            .padding(.horizontal, PsycheSpacing.smPlus)
            .frame(height: BrowserGlassMetrics.tabCapsuleHeight)
            .modifier(PsycheFloatingGlassSurface(
                shape: Capsule(),
                tint: isSelected ? PsycheColors.textAccent.opacity(0.28) : nil
            ))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tabLabel(for tab: BrowserTabPool.Tab) -> String {
        let title = tab.manager.pageTitle
        if !title.isEmpty { return String(title.prefix(20)) }
        let url = tab.manager.currentURL
        if !url.isEmpty { return String(url.prefix(20)) }
        return "Tab \(tab.id)"
    }
}

private struct BrowserScrollClipDisabledModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollClipDisabled()
        } else {
            content
        }
    }
}

/// Reads the hosting `.sheet` container's top & bottom corner radii so floating
/// controls stay concentrically aligned with the sheet's rounded outline.
private struct SheetCornerRadiiProbe: UIViewRepresentable {
    @Binding var radii: SheetCornerRadii

    func makeUIView(context: Context) -> ProbeView {
        ProbeView { updated in
            if updated != radii {
                radii = updated
            }
        }
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        private let onUpdate: (SheetCornerRadii) -> Void
        private var lastReported: SheetCornerRadii?

        init(onUpdate: @escaping (SheetCornerRadii) -> Void) {
            self.onUpdate = onUpdate
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("Use init(onUpdate:)")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            measure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        private func measure() {
            guard let window else { return }
            var current: UIView? = superview
            var sheetContainer: UIView?
            while let view = current {
                if view.layer.cornerRadius > 0 {
                    sheetContainer = view
                    break
                }
                if view === window { break }
                current = view.superview
            }
            let top = sheetContainer?.layer.cornerRadius ?? 38
            let displayCorner = PsycheDisplayGeometry.displayCornerRadius
            let bottom: CGFloat
            if let sheetContainer {
                let frame = sheetContainer.convert(sheetContainer.bounds, to: window)
                let reachesBottom = abs(frame.maxY - window.bounds.maxY) <= 4
                bottom = (reachesBottom && displayCorner > 0) ? displayCorner : top
            } else {
                bottom = displayCorner > 0 ? displayCorner : top
            }
            let measured = SheetCornerRadii(top: top, bottom: bottom)
            guard measured != lastReported else { return }
            lastReported = measured
            DispatchQueue.main.async { [onUpdate] in
                onUpdate(measured)
            }
        }
    }
}

// MARK: - Address Bar Loading Icon

/// Globe icon with a spinning arc border when loading.
private struct BrowserAddressBarIcon: View {
    let isLoading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            PsycheIconView(systemName: "globe")
                .font(.system(size: 14))
                .foregroundStyle(isLoading ? PsycheColors.iconAccent : PsycheColors.iconSecondary)
                .accessibilityHidden(true)

            if isLoading {
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(PsycheColors.iconAccent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: 22, height: 22)
                    .rotationEffect(.degrees(!reduceMotion && spinning ? 360 : 0))
                    .animation(
                        PsycheMotion.resolved(.linear(duration: 1).repeatForever(autoreverses: false), reduceMotion: reduceMotion),
                        value: spinning
                    )
                    .onAppear { spinning = true }
                    .onDisappear { spinning = false }
                    .transition(.identity)
            }
        }
        .frame(width: 24, height: 24)
    }
}

// MARK: - Agent Browsing Overlay

/// Breathing-light overlay shown when the agent is controlling the browser.
/// Blocks all user interaction on the webview while providing a visual cue.
private struct AgentBrowsingOverlay: View {
    var onTakeover: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var breathing = false

    var body: some View {
        ZStack {
            // Semi-transparent backdrop that blocks touches
            PsycheColors.bgScrim

            // Centered indicator with breathing glow
            HStack(spacing: PsycheSpacing.md) {
                Circle()
                    .fill(PsycheColors.streamingHighlight)
                    .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
                    .opacity(!reduceMotion && breathing ? 1.0 : 0.65)
                    .shadow(
                        color: PsycheColors.streamingHighlight.opacity(!reduceMotion && breathing ? 0.8 : 0),
                        radius: !reduceMotion && breathing ? 8 : 0
                    )
                    .accessibilityHidden(true)

                Text("Psyche is browsing")
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)

                if let onTakeover {
                    Divider()
                        .frame(height: 14)
                        .overlay(PsycheColors.interactivePrimaryLabel.opacity(0.3))

                    Button("Takeover") {
                        onTakeover()
                    }
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textAccent)
                    .buttonStyle(PsychePressableButtonStyle())
                }
            }
            .padding(.horizontal, PsycheSpacing.xl)
            .padding(.vertical, PsycheSpacing.md)
            .background(
                Capsule()
                    .fill(
                        reduceTransparency
                            ? PsycheColors.interactivePrimaryBg
                            : PsycheColors.interactivePrimaryBg.opacity(0.88)
                    )
            )
            .overlay {
                Capsule()
                    .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle()) // capture all touches
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
    }
}

// MARK: - Download Progress Banner

/// Slim banner listing this session's downloads inside the browser sheet.
/// [T-browser-download-ux] Now driven by the session-scoped
/// BrowserDownloadCenter (covers all tabs) and reuses the same card rows as
/// the chat's floating overlay, so the sheet shows live percent/bytes too.
struct BrowserDownloadBanner: View {
    @ObservedObject var manager: BrowserUseManager
    @ObservedObject private var center = BrowserDownloadCenter.shared

    var body: some View {
        let items = center.downloads(for: manager.sessionIdProvider?() ?? "")
        if !items.isEmpty {
            VStack(spacing: PsycheSpacing.xsPlus) {
                ForEach(items) { entry in
                    BrowserDownloadCardRow(entry: entry,
                                           onTap: nil,
                                           onDismiss: { center.dismiss(id: entry.id) })
                }
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .background(PsycheColors.bgGrouped)
        }
    }
}

// MARK: - Floating download button (chat overlay)

/// Round 36×36 floating button shown near the scroll-jump buttons while the
/// session has active/unviewed native browser downloads. Shares the scroll
/// buttons' surface (`FloatingCircleButtonSurface`: glass on iOS 26+,
/// system-background circle + stroke + shadow below). Badge = in-flight + unviewed terminal entries;
/// hidden entirely at badge 0. Tapping opens BrowserDownloadPanelSheet.
/// [T-browser-download-ux-v2]
struct BrowserDownloadFloatingButton: View {
    @ObservedObject private var center = BrowserDownloadCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sessionId: String
    let action: () -> Void

    @State private var legacyPulse = false

    var body: some View {
        let items = center.downloads(for: sessionId)
        // Visible while ANY entries exist (user hasn't cleared them yet) —
        // the button disappears the moment the last record is cleared. The
        // badge itself only renders when there is something "active" to
        // count (in-flight + unviewed terminal entries).
        if !items.isEmpty {
            let badge = center.badgeCount(for: sessionId)
            let downloading = items.contains { $0.state == .downloading }
            Button(action: action) {
                PsycheIconView(systemName: "arrow.down.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FloatingCircleButtonSurface.glyphStyle)
                    .modifier(DownloadPulseModifier(active: downloading, legacyPulse: $legacyPulse))
                    .frame(width: 36, height: 36)
                    .modifier(FloatingCircleButtonSurface(
                        legacyLightOpacity: 0.5,
                        legacyStrokeOpacity: 0.25,
                        legacyShadowOpacity: 0.12,
                        legacyShadowRadius: 4
                    ))
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text("\(badge)")
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, badge > 9 ? 4 : 0)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Color.red, in: Capsule())
                                .offset(x: 5, y: -5)
                        }
                    }
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Downloads", comment: "Downloads panel title"))
            .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.8)))
        }
    }
}

/// Pulse on iOS 17+ via symbolEffect; below that, a gentle repeating opacity
/// breath driven by an explicit animation.
private struct DownloadPulseModifier: ViewModifier {
    let active: Bool
    @Binding var legacyPulse: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.symbolEffect(.pulse, options: .repeating, isActive: active && !reduceMotion)
        } else {
            content
                .opacity(active && !reduceMotion && legacyPulse ? 0.35 : 1.0)
                .animation(
                    active
                        ? PsycheMotion.resolved(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), reduceMotion: reduceMotion)
                        : nil,
                    value: legacyPulse
                )
                .onAppear { if active && !reduceMotion { legacyPulse = true } }
                .onChange(of: active) { nowActive in
                    legacyPulse = nowActive && !reduceMotion
                }
        }
    }
}

// MARK: - Downloads panel sheet

/// Download manager panel opened from the floating button: all of the
/// session's downloads newest-first — cancel for in-flight rows, jump to the
/// file browser (located at the file) for completed rows, reason + clear for
/// failed rows. [T-browser-download-ux-v2]
struct BrowserDownloadPanelSheet: View {
    @ObservedObject private var center = BrowserDownloadCenter.shared
    @Environment(\.dismiss) private var dismiss
    let sessionId: String
    /// Called with the workspace filename when the user opens a completed row.
    let onLocate: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                let items = center.downloads(for: sessionId)
                    .sorted { $0.startedAt > $1.startedAt }
                if items.isEmpty {
                    VStack(spacing: PsycheSpacing.md) {
                        PsycheIconView(systemName: "arrow.down.circle")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(PsycheColors.iconTertiary)
                            .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)
                            .background(
                                PsycheColors.bgListIcon,
                                in: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                                    .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                                    .allowsHitTesting(false)
                            }
                            .accessibilityHidden(true)
                        Text("No downloads", comment: "Empty downloads panel")
                            .font(PsycheTypography.titleSmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PsycheColors.bgGrouped)
                } else {
                    List {
                        ForEach(items) { entry in
                            BrowserDownloadPanelRow(
                                entry: entry,
                                onCancel: { center.cancel(id: entry.id) },
                                onLocate: { onLocate(entry.filename) },
                                onClear: { center.dismiss(id: entry.id) }
                            )
                            .psycheGroupedRow()
                        }
                    }
                    .psycheGroupedListCanvas()
                }
            }
            .navigationTitle(Text("Downloads", comment: "Downloads panel title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    // [T-browser-download-ux-v3] "Clear" wipes every finished
                    // record (completed + failed); in-flight rows stay.
                    let hasFinished = center.downloads(for: sessionId).contains {
                        $0.state != .downloading
                    }
                    if hasFinished {
                        Button {
                            center.clearFinished(for: sessionId)
                        } label: {
                            Text("Clear", comment: "Downloads panel action")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(AppLocalized("Close")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // Viewing the panel clears the badge; records themselves persist
        // until the user clears them (rows / Clear Completed) — the floating
        // button hides only when the list is actually empty.
        .onAppear { center.markAllSeen(for: sessionId) }
    }
}

/// One panel row: state icon + filename + progress/summary, with a
/// state-appropriate trailing action (cancel / locate chevron / clear).
private struct BrowserDownloadPanelRow: View {
    let entry: BrowserDownloadCenter.Entry
    let onCancel: () -> Void
    let onLocate: () -> Void
    let onClear: () -> Void
    @StateObject private var progress: DownloadProgressObserver

    init(entry: BrowserDownloadCenter.Entry,
         onCancel: @escaping () -> Void,
         onLocate: @escaping () -> Void,
         onClear: @escaping () -> Void) {
        self.entry = entry
        self.onCancel = onCancel
        self.onLocate = onLocate
        self.onClear = onClear
        _progress = StateObject(wrappedValue: DownloadProgressObserver(progress: entry.progress))
    }

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            stateIcon
                .font(.system(size: 24))
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text(entry.filename)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                switch entry.state {
                case .downloading:
                    let done = ByteCountFormatter.string(fromByteCount: progress.completed, countStyle: .file)
                    let pctText = progress.total > 0 ? "\(Int(progress.fraction * 100))% · " : ""
                    let totalText = progress.total > 0
                        ? " / \(ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file))" : ""
                    Text("\(pctText)\(done)\(totalText)")
                        .font(PsycheTypography.bodySmall)
                        .monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                    PsycheProgressBar(progress: progress.fraction)
                case .completed(let sizeText):
                    Text("\(sizeText) · \(AppLocalized("Show in Files", comment: "Completed download row hint"))")
                        .font(PsycheTypography.bodySmall)
                        .monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                case .failed(let reason):
                    Text(reason)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch entry.state {
            case .downloading:
                Button(action: onCancel) {
                    PsycheIconView(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(PsycheColors.iconSecondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Cancel"))
            case .completed:
                PsycheIconView(systemName: "chevron.right")
                    .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            case .failed:
                Button(action: onClear) {
                    PsycheIconView(systemName: "trash")
                        .font(.system(size: 15))
                        .foregroundStyle(PsycheColors.iconSecondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Clear", comment: "Downloads panel action"))
            }
        }
        .padding(.vertical, PsycheSpacing.xsPlus)
        .contentShape(Rectangle())
        .onTapGesture {
            if case .completed = entry.state { onLocate() }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if entry.state != .downloading {
                Button(role: .destructive, action: onClear) {
                    PsycheLabel(AppLocalized("Clear"), icon: .trash)
                }
            }
        }
    }

    @ViewBuilder private var stateIcon: some View {
        switch entry.state {
        case .downloading:
            PsycheIconView(systemName: "arrow.down.circle")
                .foregroundStyle(PsycheColors.iconAccent)
                .symbolEffectPulseIfAvailable()
        case .completed:
            PsycheIconView(systemName: "checkmark.circle.fill")
                .foregroundStyle(PsycheColors.connectionReady)
        case .failed:
            PsycheIconView(systemName: "xmark.circle.fill")
                .foregroundStyle(PsycheColors.statusErrorText)
        }
    }
}

/// One download card: state icon + filename + live progress (percent and
/// downloaded/total bytes) or completion/failure summary. Completed cards
/// are tappable (open the file preview).
struct BrowserDownloadCardRow: View {
    let entry: BrowserDownloadCenter.Entry
    let onTap: (() -> Void)?
    let onDismiss: (() -> Void)?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @StateObject private var progress: DownloadProgressObserver

    init(entry: BrowserDownloadCenter.Entry,
         onTap: (() -> Void)?,
         onDismiss: (() -> Void)?) {
        self.entry = entry
        self.onTap = onTap
        self.onDismiss = onDismiss
        _progress = StateObject(wrappedValue: DownloadProgressObserver(progress: entry.progress))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        HStack(spacing: PsycheSpacing.smPlus) {
            stateIcon
                .font(.system(size: 22))
                .frame(width: 26)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(entry.filename)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                subtitle
                if case .downloading = entry.state {
                    PsycheProgressBar(progress: progress.fraction)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onDismiss {
                Button(action: onDismiss) {
                    PsycheIconView(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .padding(PsycheSpacing.xsPlus)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Dismiss"))
            }
        }
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.vertical, PsycheSpacing.smPlus)
        .background {
            if reduceTransparency {
                shape.fill(PsycheColors.bgElevatedPrimary)
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
    }

    @ViewBuilder private var stateIcon: some View {
        switch entry.state {
        case .downloading:
            PsycheIconView(systemName: "arrow.down.circle")
                .foregroundStyle(PsycheColors.iconAccent)
                .symbolEffectPulseIfAvailable()
        case .completed:
            PsycheIconView(systemName: "checkmark.circle.fill")
                .foregroundStyle(PsycheColors.connectionReady)
        case .failed:
            PsycheIconView(systemName: "xmark.circle.fill")
                .foregroundStyle(PsycheColors.statusErrorText)
        }
    }

    @ViewBuilder private var subtitle: some View {
        switch entry.state {
        case .downloading:
            let done = ByteCountFormatter.string(fromByteCount: progress.completed, countStyle: .file)
            let pctText = progress.total > 0 ? "\(Int(progress.fraction * 100))% · " : ""
            let totalText = progress.total > 0
                ? " / \(ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file))" : ""
            Text("\(pctText)\(done)\(totalText)")
                .font(PsycheTypography.bodySmall)
                .monospacedDigit()
                .foregroundStyle(PsycheColors.textSecondary)
        case .completed(let sizeText):
            Text("\(sizeText) · \(AppLocalized("Tap to view", comment: "Completed download card"))")
                .font(PsycheTypography.bodySmall)
                .monospacedDigit()
                .foregroundStyle(PsycheColors.textSecondary)
        case .failed(let reason):
            Text(reason)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.statusErrorText)
                .lineLimit(2)
        }
    }
}

private extension View {
    /// Gentle pulse on the in-progress icon where the OS supports it.
    @ViewBuilder func symbolEffectPulseIfAvailable() -> some View {
        if #available(iOS 17, *) {
            self.symbolEffect(.pulse)
        } else {
            self
        }
    }
}

/// KVO bridge: republishes a WKDownload's NSProgress (fractionCompleted /
/// byte counts) on the main thread so SwiftUI text refreshes live — a bare
/// `Progress` held in a struct is not observed by SwiftUI for Text purposes.
final class DownloadProgressObserver: ObservableObject {
    @Published var fraction: Double
    @Published var completed: Int64
    @Published var total: Int64
    private var observation: NSKeyValueObservation?

    init(progress: Progress) {
        fraction = progress.fractionCompleted
        completed = progress.completedUnitCount
        total = progress.totalUnitCount
        // fractionCompleted changes whenever completed/total unit counts do,
        // so one observation covers all three published values.
        observation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                self?.fraction = p.fractionCompleted
                self?.completed = p.completedUnitCount
                self?.total = p.totalUnitCount
            }
        }
    }
}

/// [T-ios-webview-error-ui] Observes the manager's `loadError` and renders the
/// shared Safari-style overlay (with Retry) over the agent browser's blank
/// page. Split into its own `@ObservedObject` view so a `loadError` change
/// actually re-renders — the parent reads `manager` via a computed property and
/// wouldn't otherwise observe it.
private struct BrowserLoadErrorOverlay: View {
    @ObservedObject var manager: BrowserUseManager

    var body: some View {
        if let err = manager.loadError {
            WebLoadErrorOverlay(error: err) { manager.retryFailedLoad() }
        }
    }
}
