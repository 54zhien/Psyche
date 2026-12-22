//
//  AIChatView+TrailingMenu.swift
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
    // MARK: - Toolbar Trailing Menu

    @ViewBuilder
    var trailingMenu: some View {
        trailingMenuButton
    }

    /// Toolbar content for the chat page.
    @ToolbarContentBuilder
    var chatInlineToolbar: some ToolbarContent {
        let key = chatToolbarKey
        ToolbarItem(placement: .principal) {
            EquatableByValue(key: key.navTitle) {
                chatNavPrincipalContent
            }
            .equatable()
        }
        if key.showsNovaNewChat {
            ToolbarItem(placement: .topBarTrailing) {
                ChatNovaNewChatButton(fallback: { requestNewChatFromMenu() })
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            trailingMenu
        }
    }

    /// The menu with this page's actions, shown inside this page's inline `.toolbar` (`trailingMenu`) as
    /// the UIKit button+menu ChatTrailingMenuButton.
    var trailingMenuButton: ChatTrailingMenuButton {
        return ChatTrailingMenuButton(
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
            keepAwakeEnabled: keepAwakeThisChat,
            screenSaverNowEnabled: screenSaverNowThisChat,
            isBotSession: true,
            onNewChat: { requestNewChatFromMenu() },
            onCompact: { vm.compactAll() },
            onClearChat: { showClearChatConfirm = true },
            onForceSync: { runForceSync() },
            onForcePull: { showForcePullConfirm = true },
            onOpenTerminal: { showTerminal = true },
            onOpenBrowser: { showBrowserSheet = true },
            onBrowseFiles: { showFileBrowser = true },
            onSkills: { showSessionSkills = true },
            onMCPs: { showSessionMCPs = true },
            onMemories: { showSessionMemory = true },
            setSpeakEnabled: { enabled in
                cached.vm.speakEnabled = enabled
                VoiceOutputPreferences.isEnabled = enabled
                if enabled {
                    cached.vm.speechPlayerExpanded = true
                } else {
                    cached.vm.stopSpeech()
                }
            },
            setEnhancedCache: { newValue in
                if newValue && !UserDefaults.standard.bool(forKey: "enhancedCacheConfirmed") {
                    showEnhancedCacheAlert = true
                } else {
                    cached.vm.enhancedCacheEnabled = newValue
                }
            },
            setSpeedTier: { tier in SpeedTierSettings.setTier(tier) },
            setKeepAwake: { on in
                if let key = vm.sessionId ?? vm.draftId {
                    AlwaysOnController.shared.setSessionOverride(on, for: key)
                }
            },
            setScreenSaverNow: { on in
                if let key = vm.sessionId ?? vm.draftId {
                    AlwaysOnController.shared.setScreenSaverNow(on, for: key)
                }
            },
            onTokenUsage: { showTokenUsage = true },
            onCopyRequests: {
                #if DEBUG
                let requests = LastAPIRequestBody.shared.getAll()
                if requests.isEmpty {
                    UIPasteboard.general.string = "(no requests captured)"
                } else {
                    let all = requests.enumerated().map { idx, req in
                        req.formatted(index: idx + 1)
                    }.joined(separator: "\n\n")
                    UIPasteboard.general.string = all
                }
                #endif
            },
            onCopySessionData: {
                #if DEBUG
                copySessionDataToClipboard()
                #endif
            },
            onShare: { openSharePicker(selecting: nil) },
            onSearchInChat: { vm.chatSearch.activate(prefill: nil) }
        )
    }

    /// Opens the share picker over this chat's messages as they are now, with the question or reply
    /// containing `messageId` selected (its text, not its tool calls or thinking; nil: nothing selected).
    func openSharePicker(selecting messageId: UUID?) {
        let messages = vm.messages
        let cells = ChatExportContent.cells(for: messages)
        guard !cells.isEmpty else { return }
        let folded = ChatExportContent.cells(for: messages, foldTools: true,
                                             runningMessageId: vm.toolFoldRunningMessageId,
                                             separators: vm.toolFoldSeparators)
        let startsFolded = ToolFoldPlanner.isEnabled
        let units = ChatShareUnits.group(messages.map(ChatShareUnitSource.init(message:)))
        let unit = messageId.flatMap { ChatShareUnits.unit(containing: $0, in: units)?.id }
        let title = titlePillSession?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        shareRequest = ChatShareRequest(
            cells: cells, foldedCells: folded, startsFolded: startsFolded, messages: messages,
            initialSelection: ChatShareCells.roundSelection(unit: unit, in: startsFolded ? folded : cells),
            title: (title?.isEmpty == false ? title : nil) ?? AppLocalized("New Chat"),
            vm: vm)
    }

    // MARK: - New Chat (menu entry)

    /// "New Chat" from the "…" menu.
    func requestNewChatFromMenu() {
        openNewChat()
    }

    func openNewChat() {
        if let novaNewChatAction {
            novaNewChatAction()
        } else {
            NotificationCenter.default.post(name: .newChatRequested, object: nil)
        }
    }

    // MARK: - Force Sync / Pull

    private func runForceSync() {
        guard let sid = vm.sessionId, !isForcePulling else { return }
        isForcePulling = true
        forcePullToast = AppLocalized("Marking for upload…")
        Task {
            let n = await ChatStore.shared.forceSyncSession(sid)
            if #available(iOS 17.0, *) {
                await MainActor.run { SyncCore.shared.scheduleSend(delay: 0.5) }
            }
            await MainActor.run {
                isForcePulling = false
                forcePullToast = AppLocalized("Marked \(n) records for sync. iCloud is uploading now.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    forcePullToast = nil
                }
            }
        }
    }

    func runForcePull() {
        guard let sid = vm.sessionId, !isForcePulling else { return }
        isForcePulling = true
        forcePullToast = AppLocalized("Pulling from iCloud…")
        Task {
            let outcome = await ChatStore.shared.forcePullSession(sessionId: sid)
            try? await Task.sleep(nanoseconds: 800_000_000)
            await vm.reloadMessagesFromDB(reason: "forcePull-tick1")
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await vm.reloadMessagesFromDB(reason: "forcePull-tick2")
            await MainActor.run {
                isForcePulling = false
                switch outcome {
                case .applied(let pulled, let deleted):
                    forcePullToast = AppLocalized("Pulled \(pulled) records · removed \(deleted) local")
                case .cloudEmpty:
                    forcePullToast = AppLocalized("iCloud has no records for this chat — local messages preserved")
                case .failed(let msg):
                    forcePullToast = AppLocalized("Force Pull failed: \(msg) — local messages preserved")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    forcePullToast = nil
                }
            }
        }
    }
}
