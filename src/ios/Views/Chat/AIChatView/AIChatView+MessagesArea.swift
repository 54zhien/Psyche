//
//  AIChatView+MessagesArea.swift
//  Psyche - chat page (AIChatView)
//
//  AIChatView, message area: the message list container with its top inset,
//  scroll-to-top / bottom buttons, the floating tool preview, and the content
//  width cap for regular size classes.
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

extension AIChatView {
    // MARK: - Messages

    /// [T-scheduled-banner] On iOS 26 the content runs behind the navigation
    /// bar and the top banners, so the list adds their height to its top
    /// inset; earlier iOS lays the list out below both.
    static func listTopInset(forTopBanners height: CGFloat) -> CGFloat {
        if #available(iOS 26, *) { return height }
        return 0
    }

    @ViewBuilder
    var chatMessagesWithBottomBar: some View {
        let composerStack = VStack(spacing: 0) {
            #if DEBUG
            if isReadOnly {
                forkBanner
            } else {
                inputBar
                    .modifier(ChatSearchComposerHider(hidden: isChatSearchActive))
            }
            #else
            inputBar
                .modifier(ChatSearchComposerHider(hidden: isChatSearchActive))
            #endif
        }
        .sheet(item: $helperSheetTarget) { target in
            HelperTranscriptPage(target: target)
                .helperTranscriptSheetStyle()
        }
        .sheet(item: $agentCallbackDetail) { target in
            if target.opensScheduledTaskPage {
                ScheduledTaskDetailView(callback: target.callback,
                                        hostSessionId: target.hostSessionId)
            } else {
                ToolLiveSheet(toolBlocks: [target.block], initialIdx: 0, browserPool: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAgentCallback)) { note in
            if let block = note.userInfo?["block"] as? AssistantBlock {
                agentCallbackDetail = AgentCallbackDetailTarget(block: block)
                return
            }
            guard let cb = note.userInfo?["callback"] as? AgentCallback else { return }
            if let sid = note.userInfo?["sessionId"] as? String, !sid.isEmpty,
               let mine = vm.sessionId, sid != mine { return }
            agentCallbackDetail = AgentCallbackDetailTarget(callback: cb, hostSessionId: vm.sessionId)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openHelperSheet)) { note in
            guard let childId = note.userInfo?["childSessionId"] as? String else { return }
            if let parent = note.userInfo?["parentSessionId"] as? String, !parent.isEmpty,
               let mine = vm.sessionId, parent != mine { return }
            let title = (note.userInfo?["title"] as? String) ?? ""
            helperSheetTarget = HelperSheetTarget(id: childId, title: title)
        }

        messagesArea
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if vm.showSlashMenu || vm.showMentionMenu {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if vm.showSlashMenu { vm.dismissSlashMenu() }
                                else if vm.showMentionMenu { vm.dismissMentionMenu() }
                            }
                    }
                    // Pending per-Bot tool approvals (BotApprovalPolicy .ask)
                    // ride directly above the composer, so the prompt is
                    // always visible in the active session, follows the
                    // keyboard, and never competes with the pinned top
                    // banner stack. Empty when nothing is pending.
                    VStack(spacing: 0) {
                        BotApprovalBannerHost(sessionId: vm.sessionId)
                        composerStack
                    }
                    inputPopupOverlay
                        .padding(.bottom, inputBarHeight)
                }
            }
            .padding(.bottom, composerAttachmentPanel.keyboardReservation)
    }

    var messagesArea: some View {
        ZStack {
            CollectionViewMessageListV3(
                vm: vm,
                replyOnly: true,
                onRetryMessage: { vm.retryFromMessage($0); vm.forceScrollToBottom.send() },
                // [T-ios-assistant-header-open-soul] Routed through the same
                // handler every `psyche://` link in the transcript uses, so the
                // identity row and an agent-authored
                // `[Soul](psyche://settings/soul)` link land identically —
                // no second navigation path to keep in sync.
                onOpenSoulSettings: {
                    guard let url = URL(string: "psyche://settings/soul") else { return }
                    _ = handlePsycheURLTap(url)
                },
                onEdit: { [self] msgId in
                    vm.editMessage(msgId)
                    inputFocused = true
                },
                onDeleteFrom: { vm.deleteFromMessage($0) },
                onWithdraw: { vm.withdrawQueuedMessage($0) },
                onStop: { vm.stopCurrentCommand() },
                onBrowserTakeover: { vm.browserTakeoverActive = true },
                onTakeoverDone: { vm.resumeFromBrowserTakeover() },
                onCompact: { msgId in compactConfirmMessageId = msgId },
                onRevertCompact: { Task { await vm.revertCompact() } },
                onForceSync: { [self] in
                    guard let sid = vm.sessionId else { return }
                    Task {
                        let count = await ChatStore.shared.forceSyncSession(sid)
                        if #available(iOS 17.0, *), count > 0 {
                            SyncCore.shared.scheduleSend(delay: 1)
                        }
                    }
                },
                onShareMessages: { messageId in openSharePicker(selecting: messageId) },
                maxContentWidth: maxContentWidth ?? 0,
                inputBarHeight: inputBarHeight,
                extraTopInset: Self.listTopInset(forTopBanners: topBannersHeight),
                composerLiveHeight: composerLiveHeight,
                bottomFadeClearance: composerFadeClearance,
                composerBlurHeight: showsComposerFade ? composerFadeFloorHeight : 0,
                indicatorSource: transcriptIndicator
            )
            .ignoresSafeArea(.container, edges: .bottom)
            // Empty/loading overlay for tap-to-dismiss-keyboard.
            if vm.isLoadingSession || (vm.messages.isEmpty && vm.activeBotProfile == nil) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = false }
            }
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if showsJumpToLatest {
                    Button {
                        dismissChatKeyboard()
                        vm.forceScrollToBottom.send()
                    } label: {
                        PsycheIconView(.arrowDown, size: 22)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .frame(width: 44, height: 44)
                            .modifier(FloatingCircleButtonSurface())
                    }
                    .accessibilityLabel(Text("Jump to latest message"))
                    .accessibilityIdentifier("chat.jumpToLatest")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
            .padding(.horizontal, composerSideInset)
            .padding(.bottom, jumpButtonInset)
            .modifier(ScrollJumpMotion(visible: showsJumpToLatest))
        }
        .overlay(alignment: .bottom) {
            BrowserDownloadFloatingButton(sessionId: vm.sessionId ?? "") {
                dismissChatKeyboard()
                showDownloadsPanel = true
            }
            .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
            .padding(.horizontal, composerSideInset)
            .padding(.bottom, jumpButtonInset + (showsJumpToLatest ? 52 : 0))
        }
    }

    private var showsComposerFade: Bool {
        inputBarHeight > 0 && !isChatSearchActive && !vm.messages.isEmpty && !reduceTransparencyForComposerBlur
    }

    private var composerFadeFloorHeight: CGFloat {
        let height = latestInputBarFrameH > 0 ? latestInputBarFrameH : inputBarHeight
        return max(0, height - PsycheSpacing.sm)
    }

    /// Reserve the part of the ramp above the list's existing 8pt breathing room.
    private var composerFadeClearance: CGFloat {
        guard showsComposerFade else { return 0 }
        return 22
    }

    private var showsJumpToLatest: Bool {
        !isChatSearchActive && !vm.isLoadingSession && !vm.isNearBottom
    }

    private var jumpButtonInset: CGFloat {
        max(0, latestInputBarFrameH > 0 ? latestInputBarFrameH : inputBarHeight) + 8
    }

    private var composerSideInset: CGFloat {
        let edgeToEdge = UIDevice.current.userInterfaceIdiom == .phone && maxContentWidth == nil
        return PsycheComposerGeometry.outerInsets(edgeToEdge: edgeToEdge, raised: false).trailing
    }

    /// Max content width — unconstrained in compact (portrait iPhone),
    /// capped in regular (landscape / iPad) for readability.
    var maxContentWidth: CGFloat? {
        hSizeClass == .regular ? 900 : nil
    }
}

private struct ScrollJumpMotion: ViewModifier {
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let animation = PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)
        content.animation(animation, value: visible)
    }
}
