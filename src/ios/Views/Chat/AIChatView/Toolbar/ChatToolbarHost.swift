import SwiftUI
import UIKit

/// Keep the portrait and glass surface stable while tokens stream.
struct EquatableByValue<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    var body: some View { content() }
}

struct ChatTrailingMenuButton: UIViewRepresentable {
    @AppStorage(TerminalEntry.unlockedKey) var terminalUnlocked = false
    let messagesEmpty: Bool
    let hasSession: Bool
    let sessionProtected: Bool?
    let onToggleSessionLock: () -> Void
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
        let terminalUnlocked: Bool
        let messagesEmpty: Bool
        let hasSession: Bool
        let sessionProtected: Bool?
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
        Key(terminalUnlocked: terminalUnlocked,
            messagesEmpty: messagesEmpty, hasSession: hasSession, sessionProtected: sessionProtected,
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

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let ellipsisImage = PsycheIcon.ellipsis.uiImage(pointSize: PsycheIconMetrics.action) ?? UIImage()
        button.setImage(ellipsisImage, for: .normal)
        button.tintColor = UIColor(ChatColors.primaryText)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = AppLocalized("More options")
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
        context.coordinator.lastKey = key
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        // Closures capture view state -- refresh them every pass so actions
        // always see the latest values (excluded from the rebuild decision,
        // exactly like ChatTrailingMenu's ==).
        context.coordinator.parent = self
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        button.menu = Self.buildMenu(key: key, coordinator: context.coordinator)
    }

    private static let menuIconPointSize = PsycheIconMetrics.menu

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
                UIAction(title: AppLocalized("Merge iCloud Messages"),
                         image: PsycheIcon.cloudDownload.uiImage(pointSize: menuIconPointSize),
                         attributes: disabled) { _ in coordinator.parent.onForcePull() },
            ]))
        }

        var tools: [UIMenuElement] = [
            UIAction(title: AppLocalized("Open Browser"),
                     image: PsycheIcon.navBrowser.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onOpenBrowser() },
            UIAction(title: AppLocalized("Browse Chat Files"),
                     image: PsycheIcon.navFiles.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onBrowseFiles() },
        ]
        if key.terminalUnlocked {
            tools.insert(UIAction(title: AppLocalized("Open Terminal"),
                                  image: PsycheIcon.navTerminal.uiImage(pointSize: menuIconPointSize)) { _ in
                coordinator.parent.onOpenTerminal()
            }, at: 0)
        }
        groups.append(UIMenu(options: .displayInline, children: tools))

        var sessionGroup: [UIMenuElement] = [
            UIAction(title: AppLocalized("Skills in Session"),
                     image: PsycheIcon.navSkills.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onSkills() },
            UIAction(title: AppLocalized("MCPs in Session"),
                     image: PsycheIcon.navMcp.uiImage(pointSize: menuIconPointSize)) { _ in coordinator.parent.onMCPs() },
        ]
        if let protected = key.sessionProtected {
            let action = UIAction(title: protected ? AppLocalized("Remove session lock") : AppLocalized("Lock this session"),
                                  image: PsycheIcon.uiImage(for: protected ? "lock.open" : "lock", pointSize: menuIconPointSize)) { _ in
                coordinator.parent.onToggleSessionLock()
            }
            sessionGroup.append(action)
        }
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
