//
//  ChatToolbarHost.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Chat Trailing "…" Menu

/// The chat page's "…" menu, extracted from AIChatView into an Equatable child so an OPEN menu stays
/// stable during streaming.
#if DEBUG
/// Eval counters proving (or disproving) that the toolbar equatable gates actually hold during
/// streaming.
enum NavbarEvalStats {
    static var toolbarPass = 0
    static var titleEval = 0
    static var menuEval = 0
    static let logger = AppLogger(category: "NavbarEval")
}
#endif

struct EquatableByValue<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    @ViewBuilder
    var body: some View {
        #if DEBUG
        let _ = {
            NavbarEvalStats.titleEval += 1
            NavbarEvalStats.logger.info("[NavbarEval] titleEval=\(NavbarEvalStats.titleEval) (toolbarPass=\(NavbarEvalStats.toolbarPass))")
        }()
        #endif
        content()
    }
}

/// Every display input the navbar principal titleView renders, snapshotted as an Equatable key.
struct NavTitleKey: Equatable {
    let sessionTitle: String?
    let canEditTitle: Bool
    let soulName: String
    /// WP-5: identity shown instead of the plain session title when this chat belongs to a Bot.
    let botName: String?
    let botSegmentIndex: Int?
    let modelName: String
    let isGroupBound: Bool
    /// Bolt badge before the model name while a faster tier applies.
    let speedBadge: SpeedTier
    let resolvedText: String?
    let hasBinding: Bool
    let hasProviders: Bool
    let showThinkingBadge: Bool
    let thinkingLevelName: String
    let fallbackTrigger: Int
    /// The fallback-pulse @State lives on AIChatView but is RENDERED inside the gated titleView - each
    /// discrete set (6 over ~1.75s) must pierce the gate or the red pulse freezes at its first frame.
    let fallbackPulse: Double
    /// Face ID lock state - the title's `.blur.
    let titleLocked: Bool
    let modelInstanceId: String?
    let modelId: String?
}

/// Combined display key for the WHOLE toolbar: the principal title's inputs plus the trailing menu's
/// eight displayed values.
struct ChatToolbarKey: Equatable {
    let navTitle: NavTitleKey
    let messagesEmpty: Bool
    let hasSession: Bool
    let isForcePulling: Bool
    let iCloudSyncEnabled: Bool
    let memoryEnabled: Bool
    let speakEnabled: Bool
    let showEnhancedCacheToggle: Bool
    let enhancedCacheEnabled: Bool
    /// Menu row shown only for Codex OAuth models.
    let showFastModeToggle: Bool
    /// Tier shown (checkmark / subtitle) and whether the Ultrafast submenu is offered for the active model.
    let speedTier: SpeedTier
    let showUltrafast: Bool
    let showsNovaNewChat: Bool
    let activeBotId: String?
    /// Without it here the toolbar host never rebuilds and the menu's checkmark goes stale.
    let keepAwakeEnabled: Bool
    /// Checkmark of the "Use Screen Saver" row.
    let screenSaverNowEnabled: Bool
}

/// Zero-footprint host that owns the navigation toolbar.
struct ChatToolbarHost<Title: View, Trailing: View>: View, Equatable {
    let key: ChatToolbarKey
    /// False while ChatNavMenuBarItemInstaller owns the "..." as a real UIBarButtonItem: the SwiftUI
    /// trailing item is then left out entirely, so the bridge has nothing of ours to push.
    var showsTrailing = true
    let onNewChat: () -> Void
    @ViewBuilder let title: () -> Title
    @ViewBuilder let trailing: () -> Trailing

    static func == (lhs: Self, rhs: Self) -> Bool {
        let eq = lhs.key == rhs.key && lhs.showsTrailing == rhs.showsTrailing
        #if DEBUG
        if !eq {
            var diffs: [String] = []
            if lhs.key.navTitle != rhs.key.navTitle {
                let l = lhs.key.navTitle, r = rhs.key.navTitle
                if l.sessionTitle != r.sessionTitle { diffs.append("sessionTitle") }
                if l.canEditTitle != r.canEditTitle { diffs.append("canEditTitle") }
                if l.soulName != r.soulName { diffs.append("soulName") }
                if l.botName != r.botName { diffs.append("botName") }
                if l.botSegmentIndex != r.botSegmentIndex { diffs.append("botSegmentIndex") }
                if l.modelName != r.modelName { diffs.append("modelName") }
                if l.isGroupBound != r.isGroupBound { diffs.append("isGroupBound") }
                if l.resolvedText != r.resolvedText { diffs.append("resolvedText") }
                if l.hasBinding != r.hasBinding { diffs.append("hasBinding") }
                if l.hasProviders != r.hasProviders { diffs.append("hasProviders") }
                if l.showThinkingBadge != r.showThinkingBadge { diffs.append("showThinkingBadge") }
                if l.thinkingLevelName != r.thinkingLevelName { diffs.append("thinkingLevelName") }
                if l.fallbackTrigger != r.fallbackTrigger { diffs.append("fallbackTrigger") }
                if l.fallbackPulse != r.fallbackPulse { diffs.append("fallbackPulse") }
                if l.titleLocked != r.titleLocked { diffs.append("titleLocked") }
                if l.modelInstanceId != r.modelInstanceId || l.modelId != r.modelId { diffs.append("quotaModel") }
            }
            if lhs.key.messagesEmpty != rhs.key.messagesEmpty { diffs.append("messagesEmpty") }
            if lhs.key.hasSession != rhs.key.hasSession { diffs.append("hasSession") }
            if lhs.key.isForcePulling != rhs.key.isForcePulling { diffs.append("isForcePulling") }
            if lhs.key.iCloudSyncEnabled != rhs.key.iCloudSyncEnabled { diffs.append("iCloudSyncEnabled") }
            if lhs.key.memoryEnabled != rhs.key.memoryEnabled { diffs.append("memoryEnabled") }
            if lhs.key.speakEnabled != rhs.key.speakEnabled { diffs.append("speakEnabled") }
            if lhs.key.showEnhancedCacheToggle != rhs.key.showEnhancedCacheToggle { diffs.append("showEnhancedCacheToggle") }
            if lhs.key.enhancedCacheEnabled != rhs.key.enhancedCacheEnabled { diffs.append("enhancedCacheEnabled") }
            if lhs.key.showFastModeToggle != rhs.key.showFastModeToggle { diffs.append("showFastModeToggle") }
            if lhs.key.speedTier != rhs.key.speedTier { diffs.append("speedTier") }
            if lhs.key.showUltrafast != rhs.key.showUltrafast { diffs.append("showUltrafast") }
            if lhs.key.keepAwakeEnabled != rhs.key.keepAwakeEnabled { diffs.append("keepAwakeEnabled") }
            if lhs.key.screenSaverNowEnabled != rhs.key.screenSaverNowEnabled { diffs.append("screenSaverNowEnabled") }
            if lhs.key.showsNovaNewChat != rhs.key.showsNovaNewChat { diffs.append("showsNovaNewChat") }
            if lhs.key.activeBotId != rhs.key.activeBotId { diffs.append("activeBotId") }
            NavbarEvalStats.logger.info("[NavbarEval] host == FALSE diffs=[\(diffs.joined(separator: ","))]")
        }
        #endif
        return eq
    }

    var body: some View {
        #if DEBUG
        let _ = {
            NavbarEvalStats.titleEval += 1
            NavbarEvalStats.logger.info("[NavbarEval] toolbarHostEval=\(NavbarEvalStats.titleEval) (toolbarPass=\(NavbarEvalStats.toolbarPass))")
        }()
        #endif
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .toolbar {
                ToolbarItem(placement: .principal) { title() }
                if key.showsNovaNewChat {
                    ToolbarItem(placement: .topBarTrailing) {
                        ChatNovaNewChatButton(fallback: onNewChat)
                    }
                }
                if showsTrailing {
                    ToolbarItem(placement: .topBarTrailing) { trailing() }
                }
            }
    }
}

struct ChatNovaNewChatButton: View {
    @Environment(\.novaNewChatAction) private var novaNewChatAction
    let fallback: () -> Void

    var body: some View {
        Button {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if let novaNewChatAction {
                novaNewChatAction()
            } else {
                fallback()
            }
        } label: {
            PsycheIconView(.chatAdd, size: 23)
                .foregroundStyle(PsycheColors.iconPrimary)
        }
        .accessibilityLabel(Text("New Chat"))
    }
}

/// UIKit-owned replacement for ChatTrailingMenu.
private struct ChatTrailingMenu: View, Equatable {
    let messagesEmpty: Bool
    let hasSession: Bool
    let isForcePulling: Bool
    let iCloudSyncEnabled: Bool
    let memoryEnabled: Bool
    let speakEnabled: Bool
    let showEnhancedCacheToggle: Bool
    let enhancedCacheEnabled: Bool
    /// Mirrors ChatTrailingMenuButton.
    let showFastModeToggle: Bool
    /// Tier shown (checkmark / subtitle) and whether the Ultrafast submenu is offered for the active model.
    let speedTier: SpeedTier
    let showUltrafast: Bool
    /// Keep Screen Awake for this chat (the … menu override, else the global switch): screen on + the
    /// Screen Saver if set.
    let keepAwakeEnabled: Bool
    /// "Use Screen Saver" is on for this chat.
    let screenSaverNowEnabled: Bool
    let isBotSession: Bool

    let onNewChat: () -> Void
    let onCompact: () -> Void
    let onClearChat: () -> Void
    let onForceSync: () -> Void
    let onForcePull: () -> Void
    let onOpenTerminal: () -> Void
    let onOpenBrowser: () -> Void
    let onBrowseFiles: () -> Void
    let onSkills: () -> Void
    let onMCPs: () -> Void
    let onMemories: () -> Void
    let setSpeakEnabled: (Bool) -> Void
    let setEnhancedCache: (Bool) -> Void
    let setSpeedTier: (SpeedTier) -> Void
    let setKeepAwake: (Bool) -> Void
    let setScreenSaverNow: (Bool) -> Void
    let onTokenUsage: () -> Void
    let onCopyRequests: () -> Void
    let onCopySessionData: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.messagesEmpty == rhs.messagesEmpty
            && lhs.hasSession == rhs.hasSession
            && lhs.isForcePulling == rhs.isForcePulling
            && lhs.iCloudSyncEnabled == rhs.iCloudSyncEnabled
            && lhs.memoryEnabled == rhs.memoryEnabled
            && lhs.speakEnabled == rhs.speakEnabled
            && lhs.showEnhancedCacheToggle == rhs.showEnhancedCacheToggle
            && lhs.enhancedCacheEnabled == rhs.enhancedCacheEnabled
            && lhs.showFastModeToggle == rhs.showFastModeToggle
            && lhs.speedTier == rhs.speedTier
            && lhs.showUltrafast == rhs.showUltrafast
            && lhs.keepAwakeEnabled == rhs.keepAwakeEnabled
            && lhs.screenSaverNowEnabled == rhs.screenSaverNowEnabled
            && lhs.isBotSession == rhs.isBotSession
    }

    var body: some View {
        #if DEBUG
        let _ = {
            NavbarEvalStats.menuEval += 1
            NavbarEvalStats.logger.info("[NavbarEval] menuEval=\(NavbarEvalStats.menuEval) (toolbarPass=\(NavbarEvalStats.toolbarPass))")
        }()
        #endif
        return Menu {
            Button { onNewChat() } label: {
                PsycheLabel(AppLocalized("New Chat"), icon: .chatAdd)
            }

            Divider()

            Button { onCompact() } label: {
                PsycheLabel(AppLocalized("Compact Messages"), icon: .collapse)
            }
            .disabled(messagesEmpty)

            Button(role: .destructive) { onClearChat() } label: {
                PsycheLabel(AppLocalized("Clear Chat"), icon: .trash)
            }
            .disabled(messagesEmpty)

            Divider()

            if #available(iOS 17.0, *), iCloudSyncEnabled {
                Button { onForceSync() } label: {
                    PsycheLabel(AppLocalized("Force iCloud Sync"), icon: .cloudUpload)
                }
                .disabled(!hasSession || isForcePulling)

                Button { onForcePull() } label: {
                    PsycheLabel(AppLocalized("Force Pull Messages"), icon: .cloudDownload)
                }
                .disabled(!hasSession || isForcePulling)

                Divider()
            }

            Button { onOpenTerminal() } label: {
                PsycheLabel(AppLocalized("Open Terminal"), icon: .navTerminal)
            }

            Button { onOpenBrowser() } label: {
                PsycheLabel(AppLocalized("Open Browser"), icon: .navBrowser)
            }

            Button { onBrowseFiles() } label: {
                PsycheLabel(AppLocalized("Browse Chat Files"), icon: .navFiles)
            }

            Divider()

            Button { onSkills() } label: {
                PsycheLabel(AppLocalized("Skills in Session"), icon: .navSkills)
            }

            Button { onMCPs() } label: {
                PsycheLabel(AppLocalized("MCPs in Session"), icon: .navMcp)
            }

            if memoryEnabled {
                Button { onMemories() } label: {
                    PsycheLabel(AppLocalized("Memories in Session"), icon: .navMemory)
                }
            }

            Toggle(isOn: Binding(
                get: { speakEnabled },
                set: { setSpeakEnabled($0) }
            )) {
                PsycheLabel(AppLocalized("Speak Responses"), icon: .speakerQuiet)
            }

            if !ProcessInfo.processInfo.isiOSAppOnMac {
                Menu {
                    Toggle(isOn: Binding(
                        get: { keepAwakeEnabled },
                        set: { setKeepAwake($0) }
                    )) {
                        PsycheLabel(AppLocalized("Keep Screen On"), icon: .sun)
                    }
                    Toggle(isOn: Binding(
                        get: { screenSaverNowEnabled },
                        set: { setScreenSaverNow($0) }
                    )) {
                        PsycheLabel(AppLocalized("Use Screen Saver"), icon: .moon)
                    }
                } label: {
                    PsycheLabel(AppLocalized("Keep Screen On"),
                                systemName: keepAwakeEnabled || screenSaverNowEnabled ? "sun.max.fill" : "sun.max")
                }
            }

            if showEnhancedCacheToggle || showFastModeToggle {
                Divider()

                if showEnhancedCacheToggle {
                    Toggle(isOn: Binding(
                        get: { enhancedCacheEnabled },
                        set: { setEnhancedCache($0) }
                    )) {
                        PsycheLabel(AppLocalized("Enhanced Cache"), icon: .cycle)
                    }
                }

                if showFastModeToggle && !showUltrafast {
                    Toggle(isOn: Binding(
                        get: { speedTier != .standard },
                        set: { setSpeedTier($0 ? .fast : .standard) }
                    )) {
                        PsycheLabel(AppLocalized("Enable Fast Mode"), systemName: SpeedTier.fast.symbol)
                    }
                } else if showFastModeToggle {
                    Menu {
                        Picker(selection: Binding(
                            get: { speedTier },
                            set: { setSpeedTier($0) }
                        )) {
                            ForEach(SpeedTier.allCases, id: \.self) { tier in
                                PsycheLabel(tier.title, systemName: tier.symbol).tag(tier)
                            }
                        } label: { EmptyView() }
                    } label: {
                        SwiftUI.Label {
                            Text(AppLocalized("Fast Mode"))
                            Text(verbatim: speedTier.title)
                        } icon: {
                            PsycheIconView(systemName: SpeedTier.entrySymbol, size: 18)
                        }
                    }
                }
            }

            Divider()

            Button { onTokenUsage() } label: {
                PsycheLabel(AppLocalized("Token Usage"), icon: .navUsage)
            }

            #if DEBUG
            Divider()

            Button { onCopyRequests() } label: {
                let n = LastAPIRequestBody.shared.getAll().count
                PsycheLabel("Copy Requests (\(n))", icon: .docUpload)
            }

            Button { onCopySessionData() } label: {
                PsycheLabel("Copy Session Data", icon: .upload)
            }
            #endif
        } label: {
            PsycheIconView(.ellipsis, size: 22)
                .foregroundStyle(PsycheColors.iconPrimary)
        }
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
        .accessibilityLabel(Text("More options", comment: "VoiceOver label for the overflow menu button"))
    }
}

/// PROVEN FALLBACK, currently unused: swaps in for ChatTrailingMenu at the trailingMenu call site if
/// the ChatToolbarHost approach ever regresses.
struct ChatTrailingMenuButton: UIViewRepresentable {
    let messagesEmpty: Bool
    let hasSession: Bool
    let isForcePulling: Bool
    let iCloudSyncEnabled: Bool
    let memoryEnabled: Bool
    let speakEnabled: Bool
    let showEnhancedCacheToggle: Bool
    let enhancedCacheEnabled: Bool
    /// Shown only when the active model's provider is a Codex OAuth instance (OpenAI OAuth, no custom
    /// base).
    let showFastModeToggle: Bool
    /// Tier shown (checkmark / subtitle) and whether the Ultrafast submenu is offered for the active model.
    let speedTier: SpeedTier
    let showUltrafast: Bool
    /// Keep Screen Awake for this chat (the … menu override, else the global switch): screen on + the
    /// Screen Saver if set.
    let keepAwakeEnabled: Bool
    /// "Use Screen Saver" is on for this chat.
    let screenSaverNowEnabled: Bool
    let isBotSession: Bool

    let onNewChat: () -> Void
    let onCompact: () -> Void
    let onClearChat: () -> Void
    let onForceSync: () -> Void
    let onForcePull: () -> Void
    let onOpenTerminal: () -> Void
    let onOpenBrowser: () -> Void
    let onBrowseFiles: () -> Void
    let onSkills: () -> Void
    let onMCPs: () -> Void
    let onMemories: () -> Void
    let setSpeakEnabled: (Bool) -> Void
    let setEnhancedCache: (Bool) -> Void
    let setSpeedTier: (SpeedTier) -> Void
    let setKeepAwake: (Bool) -> Void
    let setScreenSaverNow: (Bool) -> Void
    let onTokenUsage: () -> Void
    let onCopyRequests: () -> Void
    let onCopySessionData: () -> Void
    /// "Share…": pick messages to share as a long image or PDF.
    let onShare: () -> Void
    /// "Search in Chat": opens the search bar.
    let onSearchInChat: () -> Void

    /// The displayed-state snapshot - the only trigger for a menu rebuild.
    struct Key: Equatable {
        let messagesEmpty: Bool
        let hasSession: Bool
        let isForcePulling: Bool
        let iCloudSyncEnabled: Bool
        let memoryEnabled: Bool
        let speakEnabled: Bool
        let showEnhancedCacheToggle: Bool
        let enhancedCacheEnabled: Bool
        let showFastModeToggle: Bool
        let speedTier: SpeedTier
        let showUltrafast: Bool
        let keepAwakeEnabled: Bool
        let screenSaverNowEnabled: Bool
        let isBotSession: Bool
    }

    fileprivate var key: Key {
        Key(messagesEmpty: messagesEmpty, hasSession: hasSession,
            isForcePulling: isForcePulling, iCloudSyncEnabled: iCloudSyncEnabled,
            memoryEnabled: memoryEnabled, speakEnabled: speakEnabled,
            showEnhancedCacheToggle: showEnhancedCacheToggle,
            enhancedCacheEnabled: enhancedCacheEnabled,
            showFastModeToggle: showFastModeToggle,
            speedTier: speedTier,
            showUltrafast: showUltrafast,
            keepAwakeEnabled: keepAwakeEnabled,
            screenSaverNowEnabled: screenSaverNowEnabled,
            isBotSession: isBotSession)
    }

    final class Coordinator {
        var lastKey: Key?
        var parent: ChatTrailingMenuButton
        init(parent: ChatTrailingMenuButton) { self.parent = parent }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// A UIButton whose TOUCH area is padded out to the 44x44pt HIG minimum while its LAYOUT size stays the
    /// bare icon.
    final class HitPaddedButton: UIButton {
        static let minimumTouchSize: CGFloat = 44

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            let dx = min(0, (bounds.width - Self.minimumTouchSize) / 2)
            let dy = min(0, (bounds.height - Self.minimumTouchSize) / 2)
            return bounds.insetBy(dx: dx, dy: dy).contains(point)
        }
    }

    func makeUIView(context: Context) -> UIButton {
        let button = HitPaddedButton(type: .system)
        let ellipsisImage = PsycheIcon.ellipsis.uiImage(pointSize: 22) ?? UIImage()
        button.setImage(ellipsisImage, for: .normal)
        button.tintColor = UIColor(ChatColors.primaryText)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = AppLocalized("More options")
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
        context.coordinator.lastKey = key
        return button
    }

    /// Report the button's intrinsic size so the toolbar proposes an icon-sized footprint and the system
    /// wraps it in the same round glass as a plain toolbar icon.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
        #if DEBUG
        NavbarEvalStats.menuEval += 1
        NavbarEvalStats.logger.info("[NavbarEval] uikitMenuRebuild=\(NavbarEvalStats.menuEval) (toolbarPass=\(NavbarEvalStats.toolbarPass))")
        #endif
    }

    private static let menuIconPointSize: CGFloat = 24

    fileprivate static func buildMenu(key: Key, coordinator: Coordinator) -> UIMenu {
        var groups: [UIMenuElement] = []

        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: AppLocalized("New Chat"),
                     image: PsycheIcon.chatAdd.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onNewChat() },
            UIAction(title: AppLocalized("Share Chat…"),
                     image: PsycheIcon.uiImage(for: "square.and.arrow.up", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onShare() },
            UIAction(title: AppLocalized("Search in Chat"),
                     image: PsycheIcon.uiImage(for: "magnifyingglass", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onSearchInChat() },
        ]))

        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: AppLocalized("Compact Messages"),
                     image: PsycheIcon.collapse.uiImage(pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onCompact() },
            UIAction(title: AppLocalized("Clear Chat"),
                     image: PsycheIcon.uiImage(for: "trash", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.destructive, .disabled] : [.destructive]) { _ in coordinator.parent.onClearChat() },
        ]))

        if #available(iOS 17.0, *), key.iCloudSyncEnabled {
            let disabled: UIMenuElement.Attributes = (!key.hasSession || key.isForcePulling) ? [.disabled] : []
            groups.append(UIMenu(options: .displayInline, children: [
                UIAction(title: AppLocalized("Force iCloud Sync"),
                         image: PsycheIcon.cloudUpload.uiImage(pointSize: menuIconPointSize),
                         attributes: disabled) { _ in coordinator.parent.onForceSync() },
                UIAction(title: AppLocalized("Force Pull Messages"),
                         image: PsycheIcon.cloudDownload.uiImage(pointSize: menuIconPointSize),
                         attributes: disabled) { _ in coordinator.parent.onForcePull() },
            ]))
        }

        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: AppLocalized("Open Terminal"),
                     image: PsycheIcon.navTerminal.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onOpenTerminal() },
            UIAction(title: AppLocalized("Open Browser"),
                     image: PsycheIcon.navBrowser.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onOpenBrowser() },
            UIAction(title: AppLocalized("Browse Chat Files"),
                     image: PsycheIcon.navFiles.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onBrowseFiles() },
        ]))

        var sessionGroup: [UIMenuElement] = [
            UIAction(title: AppLocalized("Skills in Session"),
                     image: PsycheIcon.navSkills.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onSkills() },
            UIAction(title: AppLocalized("MCPs in Session"),
                     image: PsycheIcon.navMcp.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onMCPs() },
        ]
        if key.memoryEnabled {
            sessionGroup.append(UIAction(title: AppLocalized("Memories in Session"),
                                         image: PsycheIcon.navMemory.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onMemories() })
        }
        sessionGroup.append(UIAction(title: AppLocalized("Speak Responses"),
                                     image: PsycheIcon.uiImage(for: "speaker.wave.2", pointSize: menuIconPointSize),
                                     state: key.speakEnabled ? .on : .off) { _ in
            coordinator.parent.setSpeakEnabled(!key.speakEnabled)
        })
        if !ProcessInfo.processInfo.isiOSAppOnMac {
            let keepAwakeOn = key.keepAwakeEnabled || key.screenSaverNowEnabled
            let keepAwakeMenu = UIMenu(
                title: AppLocalized("Keep Screen On"),
                image: PsycheIcon.uiImage(for: keepAwakeOn ? "sun.max.fill" : "sun.max", pointSize: menuIconPointSize),
                children: [
                    UIAction(title: AppLocalized("Keep Screen On"),
                             image: PsycheIcon.uiImage(for: "sun.max", pointSize: menuIconPointSize),
                             state: key.keepAwakeEnabled ? .on : .off) { _ in
                        coordinator.parent.setKeepAwake(!key.keepAwakeEnabled)
                    },
                    UIAction(title: AppLocalized("Use Screen Saver"),
                             image: PsycheIcon.uiImage(for: "moon.stars", pointSize: menuIconPointSize),
                             state: key.screenSaverNowEnabled ? .on : .off) { _ in
                        coordinator.parent.setScreenSaverNow(!key.screenSaverNowEnabled)
                    },
                ])
            if keepAwakeOn { keepAwakeMenu.subtitle = AppLocalized("On") }
            sessionGroup.append(keepAwakeMenu)
        }
        groups.append(UIMenu(options: .displayInline, children: sessionGroup))

        var modelControlGroup: [UIMenuElement] = []
        if key.showEnhancedCacheToggle {
            modelControlGroup.append(UIAction(title: AppLocalized("Enhanced Cache"),
                                              image: PsycheIcon.uiImage(for: "clock.arrow.circlepath", pointSize: menuIconPointSize),
                                              state: key.enhancedCacheEnabled ? .on : .off) { _ in
                coordinator.parent.setEnhancedCache(!key.enhancedCacheEnabled)
            })
        }
        if key.showFastModeToggle && !key.showUltrafast {
            let fastOn = key.speedTier != .standard
            modelControlGroup.append(UIAction(title: AppLocalized("Enable Fast Mode"),
                                              image: PsycheIcon.uiImage(for: SpeedTier.fast.symbol, pointSize: menuIconPointSize),
                                              state: fastOn ? .on : .off) { _ in
                coordinator.parent.setSpeedTier(fastOn ? .standard : .fast)
            })
        } else if key.showFastModeToggle {
            let tiers = SpeedTier.allCases.map { tier in
                UIAction(title: tier.title,
                         image: PsycheIcon.uiImage(for: tier.symbol, pointSize: menuIconPointSize),
                         state: key.speedTier == tier ? .on : .off) { _ in
                    coordinator.parent.setSpeedTier(tier)
                }
            }
            let speedMenu = UIMenu(title: AppLocalized("Fast Mode"),
                                   image: PsycheIcon.uiImage(for: SpeedTier.entrySymbol, pointSize: menuIconPointSize),
                                   options: .singleSelection,
                                   children: tiers)
            speedMenu.subtitle = key.speedTier.title
            modelControlGroup.append(speedMenu)
        }
        if !modelControlGroup.isEmpty {
            groups.append(UIMenu(options: .displayInline, children: modelControlGroup))
        }

        var tailGroup: [UIMenuElement] = [
            UIAction(title: AppLocalized("Token Usage"),
                     image: PsycheIcon.navUsage.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onTokenUsage() },
        ]
        #if DEBUG
        tailGroup.append(UIDeferredMenuElement.uncached { completion in
            AppLogger(category: "NavMenu").info("[NavMenu] menu content fetched")
            let n = LastAPIRequestBody.shared.getAll().count
            completion([
                UIAction(title: "Copy Requests (\(n))",
                         image: PsycheIcon.docUpload.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onCopyRequests() },
                UIAction(title: "Copy Session Data",
                         image: PsycheIcon.upload.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onCopySessionData() },
            ])
        })
        #endif
        groups.append(UIMenu(options: .displayInline, children: tailGroup))

        return UIMenu(children: groups)
    }
}
