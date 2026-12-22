//
//  AIChatView+NavigationTitle.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension AIChatView {
    // MARK: - Navigation Title + Model Selector

    /// Principal toolbar content, extracted from the old inline ToolbarItem so ChatToolbarHost can render
    /// it.
    @ViewBuilder
    var chatNavPrincipalContent: some View {
        let cap = max(120, UIScreen.main.bounds.width - 140)
        if #available(iOS 19, *) {
            titleView
                .frame(maxWidth: cap)
        } else {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                titleView
                    .frame(maxWidth: cap)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Everything the toolbar DISPLAYS (principal title + trailing menu), snapshotted as one Equatable key
    /// gating the whole ToolbarContent rebuild.
    var chatToolbarKey: ChatToolbarKey {
        ChatToolbarKey(
            navTitle: navTitleKey,
            messagesEmpty: vm.messages.isEmpty,
            hasSession: vm.sessionId != nil,
            isForcePulling: isForcePulling,
            iCloudSyncEnabled: iCloudSyncEnabled,
            memoryEnabled: vm.memoryEnabled,
            speakEnabled: cached.vm.speakEnabled,
            showEnhancedCacheToggle: cached.vm.showEnhancedCacheToggle,
            enhancedCacheEnabled: cached.vm.enhancedCacheEnabled,
            showFastModeToggle: activeModelSupportsFastMode,
            speedTier: displayedSpeedTier,
            showUltrafast: activeModelSupportsUltrafast,
            showsNovaNewChat: vm.activeBotId != nil || !vm.messages.isEmpty,
            activeBotId: vm.activeBotId,
            keepAwakeEnabled: keepAwakeThisChat,
            screenSaverNowEnabled: screenSaverNowThisChat
        )
    }

    /// True when the session's active model can use Fast Mode.
    private var storedSpeedTier: SpeedTier {
        SpeedTier(rawValue: speedTierRaw) ?? (codexFastModeEnabled ? .fast : .standard)
    }

    /// Ultrafast is offered on top of Fast only for a whitelisted model on the Responses / Codex OAuth
    /// route - never xAI, whose Priority Processing has no Ultrafast.
    var activeModelSupportsUltrafast: Bool {
        guard activeModelSupportsFastMode else { return false }
        let display = SessionModelDisplay(store: configStore, draftGroupId: vm.initialGroupId)
        guard let (instance, modelId) = display.resolvedInstanceAndModel(for: vm.sessionId),
              instance.providerType != .xAI else { return false }
        return SpeedTierSettings.supportsUltrafast(modelId: modelId)
    }

    /// The tier the menu and the badge show - the one the request will use: Ultrafast chosen but not
    /// offered for this model reads (and is sent) as Fast.
    var displayedSpeedTier: SpeedTier {
        guard activeModelSupportsFastMode else { return .standard }
        let stored = storedSpeedTier
        if stored == .ultrafast, !activeModelSupportsUltrafast { return .fast }
        return stored
    }

    var activeModelSupportsFastMode: Bool {
        let display = SessionModelDisplay(store: configStore, draftGroupId: vm.initialGroupId)
        guard let (instance, modelId) = display.resolvedInstanceAndModel(for: vm.sessionId) else { return false }
        if instance.providerType == .xAI { return true }
        guard modelId.lowercased().contains("gpt") else { return false }
        if instance.providerType == .openAIResponses { return true }
        return instance.providerType == .openAI
            && instance.credentialType == .oauth
            && (instance.customBaseURL?.isEmpty ?? true)
    }

    /// Snapshot of everything titleView displays - must stay in lockstep with titleView's reads (see
    /// NavTitleKey doc).
    private var navTitleKey: NavTitleKey {
        #if DEBUG
        NavbarEvalStats.toolbarPass += 1
        #endif
        let display = SessionModelDisplay(store: configStore, draftGroupId: vm.initialGroupId)
        let resolved = display.resolvedDetail(for: vm.sessionId)
        let selectionName = display.displayName(for: vm.sessionId)
        let modelName = resolved?.modelName ?? selectionName
        let hasBinding = vm.sessionId.flatMap { configStore.binding(for: $0) } != nil
        let hasProviders = !configStore.instances.isEmpty
        let currentEntry = vm.resolveCurrentEntry()
        let sessionTitle: String? = (titlePillSession?.title?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        return NavTitleKey(
            sessionTitle: sessionTitle,
            canEditTitle: titlePillSession != nil,
            soulName: soulName,
            botName: vm.activeBotProfile?.name,
            botSegmentIndex: vm.activeBotSegmentIndex,
            modelName: modelName == AppLocalized("No model selected") ? AppLocalized("Select Model") : modelName,
            isGroupBound: display.isGroupBound(for: vm.sessionId),
            speedBadge: displayedSpeedTier,
            resolvedText: resolved.map { "\($0.providerLabel) · \($0.modelName)" },
            hasBinding: hasBinding,
            hasProviders: hasProviders,
            showThinkingBadge: !vm.availableThinkingLevels.isEmpty
                && (vm.currentThinkingLevel.isEnabled || vm.currentModelSupportsReasoning),
            thinkingLevelName: vm.currentThinkingLevel.displayName,
            fallbackTrigger: vm.fallbackTrigger,
            fallbackPulse: fallbackPulseOpacity,
            titleLocked: titleIsVisuallyLocked,
            modelInstanceId: currentEntry?.providerInstanceId,
            modelId: currentEntry?.baseModel.id
        )
    }

    private var titleView: some View {
        let key = navTitleKey
        let reduceMotion = self.reduceMotion
        let displayTitle = key.sessionTitle ?? key.soulName
        return Button {
            dismissChatKeyboard()
            if key.canEditTitle {
                titlePillEditSession = titlePillSession
            }
        } label: {
            titleLabel(key: key, displayTitle: displayTitle)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .modifier(NovaModelPillSurface(fallbackPulseOpacity: fallbackPulseOpacity))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: key.botName ?? displayTitle))
        .accessibilityHint(key.canEditTitle ? Text("Edit session title") : Text(""))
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
        .modifier(NavTitleFrameModifier())
        .dynamicTypeSize(...DynamicTypeSize.large)
        .blur(radius: titleIsVisuallyLocked ? 8 : 0)
        .allowsHitTesting(!titleIsVisuallyLocked)
        .accessibilityHidden(titleIsVisuallyLocked)
        .animation(PsycheMotion.resolved(.easeInOut(duration: 0.15), reduceMotion: reduceMotion),
                   value: titleIsVisuallyLocked)
    }

    /// WP-5: a Bot session shows its own identity (avatar + Bot name) in the navbar principal slot, with a
    /// compact Part badge once it has rolled past the first continuous segment.
    @ViewBuilder
    private func titleLabel(key: NavTitleKey, displayTitle: String) -> some View {
        if let botName = key.botName, !botName.isEmpty {
            HStack(spacing: PsycheSpacing.xsPlus) {
                BotAvatarView(name: key.botName ?? "", size: 20)
                    .accessibilityHidden(true)

                Text(verbatim: botName)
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
            Text(displayTitle)
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var thinkingLevelBadge: some View {
        let level = vm.currentThinkingLevel
        return Button {
            dismissChatKeyboard()
            showThinkingLevelSheet = true
        } label: {
            HStack(spacing: PsycheSpacing.xxs) {
                PsycheIconView(.thinking, size: 8)
                    .opacity(level.isEnabled ? 1.0 : 0.4)
                    .accessibilityHidden(true)
                Text(level.displayName)
                    .font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.xs)
            .padding(.vertical, PsycheSpacing.xxs)
            .background(Capsule().fill(PsycheColors.bgTertiary))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Thinking level"))
        .accessibilityValue(Text(level.displayName))
        .sheet(isPresented: $showThinkingLevelSheet) {
            ThinkingLevelSheetView(
                currentLevel: level,
                availableLevels: vm.availableThinkingLevels,
                onSelect: { newLevel in
                    vm.setThinkingLevel(newLevel)
                    showThinkingLevelSheet = false
                }
            )
            .presentationDetents([.medium])
        }
    }

    /// True when the current session's navbar title must render blurred - observed via `@ObservedObject
    /// lockStore` so toggles to the lock state push a re-render of the toolbar synchronously with the gate.
    var titleIsVisuallyLocked: Bool {
        guard let sid = vm.sessionId, !sid.isEmpty else { return false }
        return lockStore.isVisuallyLocked(sid)
    }

    // MARK: - Session Title Snapshot

    func refreshTitlePillSession() {
        guard let sid = vm.sessionId else {
            titlePillSession = nil
            return
        }
        Task {
            let next = await ChatStore.shared.getSession(sid)
            await MainActor.run {
                guard sid == vm.sessionId else { return }
                if next?.id != titlePillSession?.id
                    || next?.title != titlePillSession?.title
                    || next?.category != titlePillSession?.category {
                    titlePillSession = next
                }
            }
        }
    }
}

/// Standard iOS 26 interactive Liquid Glass capsule surface for the chat header title capsule, with
/// clean translucent fallback on iOS 16 - 25 and Reduce Transparency.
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
