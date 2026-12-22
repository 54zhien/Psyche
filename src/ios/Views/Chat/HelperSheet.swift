import SwiftUI


extension Notification.Name {
    /// Ask the on-screen chat to present the agent transcript page for a child session. userInfo:
    /// `childSessionId`, `title`, optional `parentSessionId`.
    static let openHelperSheet = Notification.Name("openHelperSheet")
}

struct HelperSheetTarget: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Presentation for the agent transcript: a resizable sheet stacked ON TOP of whatever opened it,
/// instead of a full-screen cover that required closing the opener first.
struct HelperTranscriptSheetStyle: ViewModifier {
    @State private var detent: PresentationDetent = .medium

    static let detents: Set<PresentationDetent> = [.fraction(0.35), .medium, .large]

    func body(content: Content) -> some View {
        let base = content
            .presentationDetents(Self.detents, selection: $detent)
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled()
        if #available(iOS 16.4, *) {
            base.presentationContentInteraction(.scrolls)
        } else {
            base
        }
    }
}

extension View {
    func helperTranscriptSheetStyle() -> some View {
        modifier(HelperTranscriptSheetStyle())
    }
}


/// Agent transcript page.
struct HelperTranscriptPage: View {
    let target: HelperSheetTarget
    @Environment(\.dismiss) private var dismiss
    @State private var childVM: AIChatViewModel?
    @ObservedObject private var jobs = AgentJobRegistry.shared
    @State private var startedAt = Date()
    /// Mirrors `childVM.isProcessing`.
    @State private var isRunning = false
    @State private var topSafeAreaInset: CGFloat = 59
    /// tier + effective model for the second title row.
    @State private var identity: HelperModelIdentity?

    /// Pending render-state release, so a reopen can cancel it.
    @State private var releaseTask: Task<Void, Never>?
    /// This sheet holds an on-screen claim on the child.
    @State private var onScreenClaimed = false

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ZStack {
                if let vm = childVM {
                    HelperTranscript(vm: vm)
                        .environmentObject(vm)
                        .environment(\.chatSessionId, target.id)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(ChatColors.background)
            .modifier(NavBarStyleModifier(topSafeAreaInset: $topSafeAreaInset, measuresSafeArea: false))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HelperTranscriptTitle(key: titleKey) {
                        titleView.modifier(NavTitleFrameModifier())
                    }
                    .equatable()
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        PsycheIconView(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel(AppLocalized("Close"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isRunning {
                        Button {
                            childVM?.cancel()
                        } label: {
                            PsycheIconView(.stopCircle, size: 17)
                                .foregroundStyle(.red)
                        }
                        .accessibilityLabel(AppLocalized("Stop"))
                    }
                }
            }
        }
        .task {
            let log = AppLogger(category: "HelperSheet")
            log.info("[agent] transcript task start child=\(target.id.prefix(8))")
            let (vm, fresh) = ViewModelCache.shared.getOrCreate(for: target.id, kind: .child)
            if !onScreenClaimed { ViewModelCache.shared.setOnScreen(target.id, true); onScreenClaimed = true }
            if fresh || vm.messages.isEmpty { await vm.loadSession() }
            guard !Task.isCancelled else { return }
            childVM = vm
            jobs.markSubAgentResultViewed(sessionId: target.id)
            log.info("[agent] transcript loaded child=\(target.id.prefix(8)) fresh=\(fresh) msgs=\(vm.messages.count) running=\(vm.isProcessing)")
            isRunning = vm.isProcessing
            if let job = AgentJobRegistry.shared.list().first(where: { $0.runSessionId == target.id }),
               let s = job.startedAt {
                startedAt = s
            }
            identity = await HelperModelIdentity.recover(childSessionId: target.id)
        }
        .onChange(of: jobs.subAgentActivities[target.id]) { _ in
            if childVM != nil, onScreenClaimed {
                jobs.markSubAgentResultViewed(sessionId: target.id)
            }
        }
        .onDisappear {
            AppLogger(category: "HelperSheet").info("[agent] transcript disappear child=\(target.id.prefix(8))")
            if onScreenClaimed { ViewModelCache.shared.setOnScreen(target.id, false); onScreenClaimed = false }
            scheduleRenderStateRelease()
        }
        .onAppear {
            releaseTask?.cancel()
            releaseTask = nil
        }
        .onReceive(clock) { _ in
            let running = childVM?.isProcessing ?? false
            if running != isRunning { isRunning = running }
            if isRunning, let job = AgentJobRegistry.shared.list().first(where: { $0.runSessionId == target.id }),
               let vm = childVM {
                job.modelIdentity?.merge(vm.lastEffectiveModel)
                if let live = job.modelIdentity, live != identity { identity = live }
            }
        }
    }

    /// Drop this child's render state once the sheet has really gone, and only if the agent is not
    /// mid-generation.
    @MainActor
    private func scheduleRenderStateRelease() {
        releaseTask?.cancel()
        guard let vm = childVM else { return }
        releaseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            guard !vm.isProcessing else { return }
            vm.releaseRenderState()
            releaseTask = nil
        }
    }

    private var titleKey: HelperTranscriptTitleKey {
        HelperTranscriptTitleKey(
            title: AgentJobRegistry.childSessionTitle(target.title),
            isRunning: isRunning,
            tier: tierBadge,
            modelLine: identity?.thumbnailLine(max: 28),
            hasEffective: identity?.hasEffective ?? false
        )
    }

    private var tierBadge: String? {
        if let t = HelperBlockInfo.tierLabel(identity, fallback: nil) { return t }
        guard let job = AgentJobRegistry.shared.list().first(where: { $0.runSessionId == target.id }) else { return nil }
        return job.modelOrigin
    }

    /// Navigation title: status glyph, "Agent · <task>", tier badge, timer.
    private var titleView: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                if isRunning {
                    ReattachingSpinner(size: 12, lineWidth: 1.8, color: HelperAccent.color)
                } else {
                    PsycheIconView(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 13))
                }
                Text(AgentJobRegistry.childSessionTitle(target.title))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 6) {
                if let tier = tierBadge {
                    Text(tier)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(ChatColors.secondaryBg)
                        .clipShape(Capsule())
                        .fixedSize()
                }
                if let model = identity, let line = model.thumbnailLine(max: 28) {
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(model.hasEffective ? ChatColors.secondaryText : ChatColors.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                }
                if isRunning {
                    HelperElapsedLabel(startedAt: startedAt)
                }
            }
        }
    }

}


/// The elapsed counter, timing ITSELF.
private struct HelperElapsedLabel: View {
    let startedAt: Date

    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(ChatColors.secondaryText)
            .fixedSize()
            .onReceive(clock) { now = $0 }
    }

    private var text: String {
        let s = max(0, Int(now.timeIntervalSince(startedAt)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The inputs the transcript page's nav TITLE renders.
private struct HelperTranscriptTitleKey: Equatable {
    let title: String
    let isRunning: Bool
    let tier: String?
    let modelLine: String?
    let hasEffective: Bool
}

/// Value-keyed wrapper for the principal title, mirroring EquatableByValue on the main chat.
private struct HelperTranscriptTitle<Content: View>: View, Equatable {
    let key: HelperTranscriptTitleKey
    @ViewBuilder let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content() }
}

/// The read-only transcript: `CollectionViewMessageListV3` with every callback left nil.
private struct HelperTranscript: View {
    @ObservedObject var vm: AIChatViewModel

    var body: some View {
        GeometryReader { geo in
            CollectionViewMessageListV3(
                vm: vm,
                inputFocused: false,
                onBrowserTakeover: { vm.browserTakeoverActive = true },
                onTakeoverDone: { vm.resumeFromBrowserTakeover() },
                maxContentWidth: geo.size.width,
                inputBarHeight: 0
            )
        }
    }
}
