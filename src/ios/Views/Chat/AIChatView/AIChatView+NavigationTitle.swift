import Combine
import SwiftUI
import UIKit

extension AIChatView {
    func chatNavigationBar(onBack: @escaping () -> Void) -> some View {
        let speed = speedControl
        let key = navTitleKey(speed: speed.tier)
        return HStack(spacing: 10) {
            Button(action: onBack) {
                PsycheIconView(.chevronLeft, size: PsycheIconMetrics.prominent)
                    .flipsForRightToLeftLayoutDirection(true)
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
            .accessibilityLabel(Text("Back"))
            .accessibilityIdentifier("chat.back")

            EquatableByValue(key: key) {
                titleView(key)
            }
            .equatable()
            .frame(maxWidth: .infinity)

            if key.titleLocked {
                Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
            } else {
                trailingMenuButton(speed: speed)
                    .frame(width: 44, height: 44)
                    .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                    .accessibilityIdentifier("chat.menu")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    struct SpeedControl {
        let offered: Bool
        let ultra: Bool
        let tier: SpeedTier
    }

    /// Resolve credentials and the model once per header update, including
    /// when the title, speed badge and trailing menu change together.
    private var speedControl: SpeedControl {
        let disabled = SpeedControl(offered: false, ultra: false, tier: .standard)
        let display = SessionModelDisplay(store: configStore, botModelId: vm.activeBotProfile?.modelIdOverride)
        guard let (instance, modelId) = display.resolvedInstanceAndModel(for: vm.sessionId) else { return disabled }
        let stored = SpeedTier(rawValue: speedTierRaw) ?? (codexFastModeEnabled ? .fast : .standard)
        // xAI supports priority, with no ultrafast tier.
        if instance.providerType == .xAI {
            return SpeedControl(offered: true, ultra: false, tier: stored == .standard ? .standard : .fast)
        }
        let responses = instance.providerType == .openAIResponses ||
            (instance.providerType == .openAI && instance.credentialType == .oauth &&
             (instance.customBaseURL?.isEmpty ?? true))
        guard responses, modelId.lowercased().contains("gpt") else { return disabled }
        let ultra = SpeedTierSettings.supportsUltrafast(modelId: modelId)
        return SpeedControl(offered: true, ultra: ultra, tier: stored == .ultrafast && !ultra ? .fast : stored)
    }

    private struct NavTitleKey: Equatable {
        let sessionTitle: String
        let speed: SpeedTier
        let bot: BotProfile?
        let botActivity: BloubActivity
        let botSegmentIndex: Int?
        let fallbackTrigger: Int
        let fallbackPulse: Double
        let titleLocked: Bool
    }

    private func navTitleKey(speed: SpeedTier) -> NavTitleKey {
        let title = titlePillSession?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return NavTitleKey(
            sessionTitle: title.isEmpty ? soulName : title,
            speed: speed,
            bot: vm.activeBotProfile,
            botActivity: botPortraitActivity,
            botSegmentIndex: vm.activeBotSegmentIndex,
            fallbackTrigger: vm.fallbackTrigger,
            fallbackPulse: fallbackPulseOpacity,
            titleLocked: titleIsVisuallyLocked
        )
    }

    private var botPortraitActivity: BloubActivity {
        guard vm.activeBotProfile != nil else { return .idle }
        if voiceInputActive { return .wide }
        return .idle
    }

    private func titleView(_ key: NavTitleKey) -> some View {
        let canEdit = key.bot != nil && !isReadOnly && !key.titleLocked
        return Button {
            guard canEdit, let bot = key.bot else { return }
            dismissChatKeyboard()
            editingChatBot = BotStore.shared.bot(id: bot.id) ?? bot
        } label: {
            HStack(spacing: 4) {
                titleLabel(key: key)
                if let symbol = key.speed.badgeSymbol {
                    PsycheIconView(systemName: symbol, size: PsycheIconMetrics.compact)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .accessibilityLabel(Text(verbatim: key.speed.title))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .modifier(NovaModelPillSurface(fallbackPulseOpacity: key.fallbackPulse))
        }
        .buttonStyle(.plain)
        .disabled(!canEdit)
        .accessibilityLabel(Text(verbatim: key.bot?.name ?? key.sessionTitle))
        .accessibilityHint(canEdit ? Text("Edit Bot") : Text(""))
        .accessibilityIdentifier("chat.botEditor")
        .onChange(of: vm.fallbackTrigger) { _ in
            fallbackPulseOpacity = 0
            for step in 0..<6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.35) {
                    withAnimation(PsycheMotion.resolved(.easeInOut(duration: 0.35), reduceMotion: reduceMotion)) {
                        fallbackPulseOpacity = step.isMultiple(of: 2) ? 1 : 0
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
            let name = SoulStore.cachedMetadata.name
            soulName = name.isEmpty ? "Psyche" : name
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .blur(radius: titleIsVisuallyLocked ? 8 : 0)
        .allowsHitTesting(!titleIsVisuallyLocked)
        .accessibilityHidden(titleIsVisuallyLocked)
        .animation(PsycheMotion.resolved(.easeInOut(duration: 0.15), reduceMotion: reduceMotion),
                   value: titleIsVisuallyLocked)
    }

    /// WP-5: a Bot session shows its own identity (avatar + Bot name) in the
    /// navbar principal slot, with a compact Part badge once it has rolled
    /// past the first continuous segment. Legacy sessions keep the title text.
    @ViewBuilder
    private func titleLabel(key: NavTitleKey) -> some View {
        if let bot = key.bot {
            HStack(spacing: PsycheSpacing.xsPlus) {
                ChatTitlePortrait(bot: bot, activity: key.botActivity, sessionID: vm.sessionId, work: vm.portraitMotion, playback: vm.replyPlayback)
                    .accessibilityHidden(true)

                Text(verbatim: bot.name)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let index = key.botSegmentIndex, index > 1 {
                    Text(verbatim: "Part \(index)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(PsycheColors.bgTertiary))
                        .fixedSize()
                }
            }
            .font(PsycheTypography.titleSmall)
            .foregroundStyle(PsycheColors.textPrimary)
            .lineLimit(1)
        } else {
            Text(verbatim: key.sessionTitle)
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// True when the current session's navbar title must render blurred —
    /// observed via `@ObservedObject lockStore` so toggles to the lock
    /// state push a re-render of the toolbar synchronously with the gate.
    var titleIsVisuallyLocked: Bool {
        guard let sid = vm.sessionId ?? sessionId, !sid.isEmpty else { return false }
        return lockStore.isVisuallyLocked(sid)
    }

    // MARK: - Session Title Snapshot

    func refreshTitlePillSession() {
        guard let sid = vm.sessionId else {
            titlePillSession = nil
            return
        }
        // ChatStore is an actor — must await off the main actor. Bouncing
        // back to the main actor before mutating @State avoids the strlen /
        // SQLite data race that crashed when called synchronously from the
        // view body (concurrent with sync engine writes).
        Task {
            let next = await ChatStore.shared.getSession(sid)
            await MainActor.run {
                guard sid == vm.sessionId else { return }
                if next?.id != titlePillSession?.id
                    || next?.title != titlePillSession?.title
                    || next?.category != titlePillSession?.category {
                    // Direct replace — animating the toolbar title makes the
                    // old "Psyche" string slide before the real title swaps
                    // in, which looks broken. SwiftUI's default crossfade
                    // for non-animated text changes is what we want.
                    titlePillSession = next
                }
            }
        }
    }
}

/// Standard iOS 26 interactive Liquid Glass capsule surface for the chat header title capsule,
/// with clean translucent fallback on iOS 16–25 and Reduce Transparency.
private struct NovaModelPillSurface: ViewModifier {
    let fallbackPulseOpacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay {
                    Capsule()
                        .fill(Color.red.opacity(0.35 * fallbackPulseOpacity))
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        } else {
            content
                .background {
                    Capsule()
                        .fill(PsycheColors.interactiveSecondaryBg.opacity(0.82))
                        .overlay { Capsule().fill(Color.red.opacity(0.35 * fallbackPulseOpacity)) }
                }
                .overlay {
                    Capsule().strokeBorder(PsycheColors.borderLight, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        }
    }
}


/// A room turn or delegated job may outlive this chat's foreground request.
/// Observe activity here so other sessions never invalidate the transcript.
private struct ChatTitlePortrait: View {
    let bot: BotProfile
    let activity: BloubActivity
    let sessionID: String?
    @ObservedObject var work: BotWorkMotion
    @ObservedObject var playback: ReplyPlayback
    @ObservedObject private var tracker = SessionActivityTracker.shared
    @ObservedObject private var approvals = BotApprovalCenter.shared
    @ObservedObject private var asks = UserAskCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var poseIndex = 0
    private let bodyPoses: [BloubActivity] = [.wide, .wink, .egg, .hexagon]

    private var mode: BloubActivity {
        if activity == .wide { return .wide }
        if playback.messageID != nil && playback.phase == .playing { return .play }
        if let sessionID {
            if approvals.pending.contains(where: { $0.sessionId == sessionID })
                || !asks.pendingAsks(inSession: sessionID).isEmpty { return .notify }
            if tracker.delegatingSessions.contains(sessionID) { return .comet }
        }
        return work.phase
    }

    private var cyclesBody: Bool {
        guard !reduceMotion else { return false }
        switch mode {
        case .thinking, .play, .orbit, .hexagon, .swirl, .comet: return true
        default: return false
        }
    }

    /// Balance the visible outlines in the 44 pt pill. Bloub's canvas also
    /// includes transparent space for motion, which varies by silhouette.
    private var portraitMetrics: (size: CGFloat, offsetY: CGFloat) {
        switch bot.flatShape {
        case .square, .squircle: return (29, 0)
        case .circle, .diamond, .hexagon: return (31, 0)
        case .pentagon: return (31, 0.5)
        case .pebble: return (32, 0)
        case .capsule, .droplet: return (33, 0)
        case .triangle: return (33, 1)
        case .cloud: return (33, -1)
        case .ghost: return (33, -0.5)
        case .jellyfish, .octopus: return (33, 0.5)
        }
    }

    var body: some View {
        let metrics = portraitMetrics
        BloubAvatar(name: bot.name, size: metrics.size, botID: bot.id,
                    activity: cyclesBody ? bodyPoses[poseIndex] : (mode == .thinking ? .idle : mode), live: true,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
            .offset(y: metrics.offsetY)
            .frame(width: 32, height: 32)
            .task(id: cyclesBody) {
                guard cyclesBody else { poseIndex = 0; return }
                while !Task.isCancelled {
                    let duration = bodyPoses[poseIndex].duration
                    do { try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    poseIndex = (poseIndex + 1) % bodyPoses.count
                }
            }
    }
}

struct ChatHeaderFade: View {
    var overlap: CGFloat = ConversationChromeGeometry.overlap

    var body: some View {
        ConversationEdgeFade(edge: .top)
            .padding(.bottom, -overlap)
            .ignoresSafeArea(.container, edges: .top)
    }
}
