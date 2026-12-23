//
//  ChatToolbarHost.swift
//  Psyche - chat page (AIChatView)
//
//  The chat page's toolbar, kept stable while a reply streams: the DEBUG
//  NavbarEvalStats counters, EquatableByValue, the NavTitleKey /
//  ChatToolbarKey display keys, ChatToolbarHost (hosts the whole toolbar behind
//  an equatable gate), ChatTrailingMenu (the native "..." menu) and
//  ChatTrailingMenuButton (the UIKit menu) and ChatNavMenuBarItemInstaller
//  (puts that menu on the navigation item as a real bar button).
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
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

/// [T-ios-trailing-menu-streaming-stability] The chat page's "…" menu,
/// extracted from AIChatView into an Equatable child so an OPEN menu stays
/// stable during streaming. AIChatView.body re-evaluates on every streaming
/// tick (the whole view observes the view model); with the Menu declared
/// inline, each tick pushed rebuilt menu content into the presented UIMenu,
/// which could reshuffle/reset it right as the user tapped — the reported
/// mis-taps on menu items mid-stream.
///
/// `.equatable()` at the call site makes SwiftUI diff with `==` below, which
/// compares ONLY the values that change what the menu displays — none of
/// which mutate during a stream — so streaming ticks stop invalidating this
/// subtree entirely. Action closures are recreated by every parent body pass
/// but never change behavior, so they're deliberately excluded from `==`.
/// [T-ios-navbar-principal-streaming-stability] Generic value-keyed equatable
/// wrapper. SwiftUI skips re-evaluating `content` while `key` compares equal —
/// the same guard ChatTrailingMenu gets from its custom `==`, made reusable
/// for views (like the navbar titleView) that are too entangled with local
/// @State/onChange plumbing to extract wholesale. The content closure is
/// recreated every parent pass but is excluded from equality, exactly like
/// ChatTrailingMenu's action closures. Internal @State / onReceive updates
/// inside `content` still fire on their own — only parent-driven invalidation
/// is gated. Anything the content READS from the parent/vm must therefore be
/// represented in `key`, or its changes will not render.
#if DEBUG
/// [T-ios-navbar-principal-streaming-stability] Eval counters proving (or
/// disproving) that the toolbar equatable gates actually hold during
/// streaming. toolbarPass ≈ one per streaming tick (counted in navTitleKey,
/// which the toolbar builder computes every pass); titleEval / menuEval
/// should stay ~1 while a stream runs IF the gates work. Grep: [NavbarEval].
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

/// [T-ios-navbar-principal-streaming-stability] Every display input the navbar
/// principal titleView renders, snapshotted as an Equatable key. While this is
/// unchanged (the entire streaming case), SwiftUI proves the principal toolbar
/// item unchanged and does NOT re-push the navigation bar's item set — which
/// was what kept rebuilding the OPEN "..." UIMenu each token even after
/// 59b31441 equatable-guarded the trailing menu itself: the guard covered the
/// trailing subtree, but the un-guarded principal item invalidated the whole
/// bar every tick, and UIKit refreshes the presented menu when bar items are
/// re-set (items shifting under the user's finger → mis-taps).
struct NavTitleKey: Equatable {
    let sessionTitle: String?
    let canEditTitle: Bool
    let soulName: String
    /// WP-5: identity shown instead of the plain session title when this chat
    /// belongs to a Bot. Nil for legacy standalone sessions.
    let botName: String?
    let botActivity: BloubActivity
    let botSegmentIndex: Int?
    let modelName: String
    let isGroupBound: Bool
    /// [T-codex-fast-mode] Bolt badge before the model name while a faster tier
    /// applies. [T-codex-speed-tier] Tier, so Fast and Ultrafast differ.
    let speedBadge: SpeedTier
    let resolvedText: String?
    let hasBinding: Bool
    let hasProviders: Bool
    let showThinkingBadge: Bool
    let thinkingLevelName: String
    let fallbackTrigger: Int
    /// The fallback-pulse @State lives on AIChatView but is RENDERED inside
    /// the gated titleView — each discrete set (6 over ~1.75s) must pierce
    /// the gate or the red pulse freezes at its first frame.
    let fallbackPulse: Double
    /// [T-ios-navtitle-blur-stuck-after-unlock] Face ID lock state — the
    /// title's `.blur(radius: titleIsVisuallyLocked ? 8 : 0)` renders inside
    /// the gated toolbar content, so the unlock transition must pierce the
    /// gate too. Without this field the chat body unblurred on unlock while
    /// the navbar title stayed frozen at blur 8 (user report 2026-07-24).
    let titleLocked: Bool
    let modelInstanceId: String?
    let modelId: String?
}

struct ChatTrailingMenuButton: UIViewRepresentable {
    let messagesEmpty: Bool
    let hasSession: Bool
    let isForcePulling: Bool
    let iCloudSyncEnabled: Bool
    let memoryEnabled: Bool
    let speakEnabled: Bool
    let showEnhancedCacheToggle: Bool
    let enhancedCacheEnabled: Bool
    /// [T-codex-fast-mode] Shown only when the active model's provider is a
    /// Codex OAuth instance (OpenAI OAuth, no custom base).
    let showFastModeToggle: Bool
    /// [T-codex-speed-tier] Tier shown (checkmark / subtitle) and whether the
    /// Ultrafast submenu is offered for the active model.
    let speedTier: SpeedTier
    let showUltrafast: Bool
    /// [T-always-on] Keep Screen Awake for this chat (the … menu override,
    /// else the global switch): screen on + the Screen Saver if set.
    let keepAwakeEnabled: Bool
    /// [T-always-on-now] "Use Screen Saver" is on for this chat.
    let screenSaverNowEnabled: Bool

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
    /// [T-multi-select-share] "Share…": pick messages to share as a long image or PDF.
    let onShare: () -> Void
    /// [T-in-chat-search] "Search in Chat": opens the search bar. A static item
    /// - the menu holds no search state, so it never needs rebuilding for it.
    let onSearchInChat: () -> Void

    /// The displayed-state snapshot — the ONLY trigger for a menu rebuild.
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
            screenSaverNowEnabled: screenSaverNowEnabled)
    }

    final class Coordinator {
        var lastKey: Key?
        var parent: ChatTrailingMenuButton
        init(parent: ChatTrailingMenuButton) { self.parent = parent }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// [T-chat-statusbar-scrolltotop-mistap] A UIButton whose TOUCH area is
    /// padded out to the 44x44pt HIG minimum while its LAYOUT size stays the
    /// bare icon.
    ///
    /// The two have to differ here. `sizeThatFits` deliberately reports
    /// `intrinsicContentSize` so the toolbar proposes an icon-sized footprint
    /// and wraps the button in the same round glass as any other toolbar icon
    /// — returning anything larger brings back the stretched-capsule
    /// regression of 2026-07-17. But that leaves a genuinely tiny target: the
    /// `ellipsis` glyph at 14pt is a very short symbol, and a `.system` button
    /// built with `setImage` carries no UIButtonConfiguration padding, so the
    /// hittable box is roughly the glyph itself.
    ///
    /// Overriding `point(inside:)` grows only the hit test. Nothing about
    /// layout, the glass chrome, or the menu anchor changes.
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
        let ellipsisImage = PsycheIcon.ellipsis.uiImage(pointSize: PsycheIconMetrics.action) ?? UIImage()
        button.setImage(ellipsisImage, for: .normal)
        button.tintColor = UIColor(ChatColors.primaryText)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = AppLocalized("More options")
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
        context.coordinator.lastKey = key
        return button
    }

    /// Report the button's intrinsic size so the toolbar proposes an
    /// icon-sized footprint and the system wraps it in the same round glass
    /// as a plain toolbar icon (a representable otherwise accepts the full
    /// proposed width -> stretched capsule, the 2026-07-17 regression).
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }

    func updateUIView(_ button: UIButton, context: Context) {
        // Closures capture view state -- refresh them every pass so actions
        // always see the latest values (excluded from the rebuild decision,
        // exactly like ChatTrailingMenu's ==).
        context.coordinator.parent = self
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
        #if DEBUG
        NavbarEvalStats.menuEval += 1
        NavbarEvalStats.logger.info("[NavbarEval] uikitMenuRebuild=\(NavbarEvalStats.menuEval) (toolbarPass=\(NavbarEvalStats.toolbarPass))")
        #endif
    }

    private static let menuIconPointSize = PsycheIconMetrics.action

    fileprivate static func buildMenu(key: Key, coordinator: Coordinator) -> UIMenu {
        var groups: [UIMenuElement] = []

        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: AppLocalized("Share Chat…"),
                     image: PsycheIcon.uiImage(for: "square.and.arrow.up", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onShare() },
            UIAction(title: AppLocalized("Search in Chat"),
                     image: PsycheIcon.uiImage(for: "magnifyingglass", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onSearchInChat() },
        ]))

        // [T-chat-menu-compact-entry] Compact sits ABOVE Clear Chat in its own
        // group with the destructive clear; the iCloud actions moved to a
        // separate inline group so a divider lands between Clear Chat and the
        // sync rows (user-requested layout).
        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: AppLocalized("Compact Messages"),
                     image: PsycheIcon.collapse.uiImage(pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.disabled] : []) { _ in coordinator.parent.onCompact() },
            UIAction(title: AppLocalized("Clear Chat"),
                     image: PsycheIcon.uiImage(for: "trash", pointSize: menuIconPointSize),
                     attributes: key.messagesEmpty ? [.destructive, .disabled] : [.destructive]) { _ in coordinator.parent.onClearChat() },
        ]))

        // Same gate as before: iOS 17+ (v2 sync engine) AND the user's
        // iCloud Sync toggle on.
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
        // [T-keepawake-submenu] One "Keep Screen On" row opening a submenu with
        // both switches for this chat (was two top-level rows):
        //   - Keep Screen On  [T-always-on]: the per-chat override (checked = on)
        //   - Use Screen Saver [T-always-on-now]: keep awake + Screen Saver even
        //     if Off in Settings; usable any time, no longer only mid-run.
        // A UIMenu has no checkmark state, so while either is on the row shows
        // a filled icon and an "On" subtitle. Not on a Mac: no auto-lock, no
        // OLED to protect.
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

        // [T-codex-fast-mode-menu-group] Model-control toggles (they shape how
        // the MODEL is invoked, unlike the session-scoped rows above) live in
        // their own inline group so dividers separate them on both sides.
        var modelControlGroup: [UIMenuElement] = []
        if key.showEnhancedCacheToggle {
            modelControlGroup.append(UIAction(title: AppLocalized("Enhanced Cache"),
                                              image: PsycheIcon.uiImage(for: "clock.arrow.circlepath", pointSize: menuIconPointSize),
                                              state: key.enhancedCacheEnabled ? .on : .off) { _ in
                coordinator.parent.setEnhancedCache(!key.enhancedCacheEnabled)
            })
        }
        // [T-codex-fast-mode] Only for Codex OAuth models. Injects
        // service_tier=priority (the wire value codex_cli_rs sends for its
        // Fast mode) into Codex requests while enabled; 2x credit burn.
        // [T-codex-speed-tier] A model with only Standard / Fast keeps the
        // unchanged single switch (existing users see no difference). With
        // Ultrafast offered, the switch becomes a "Speed" submenu of the three
        // mutually exclusive tiers; the row's subtitle names the current one.
        if key.showFastModeToggle && !key.showUltrafast {
            let fastOn = key.speedTier != .standard
            // [T-codex-speed-icons] Outline bolt, as Fast in the Speed submenu.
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
            // [T-fast-mode-menu-name] Same entry name as the SwiftUI menu.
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
            // [T-ios-navbar-menu-baritem] UIKit runs this provider each time it
            // (re)fetches the open menu's content: one line per open is normal,
            // repeats during one open are the mid-stream refresh.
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
