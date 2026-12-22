//
//  AIChatView+MessagesArea.swift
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

extension AIChatView {
    // MARK: - Messages

    /// On iOS 26 the content runs behind the navigation bar and the top banners, so the list adds their
    /// height to its top inset; earlier iOS lays the list out below both.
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
        .capsuleProtectedFrame("inputBar")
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
                    ComposerPullUpSheetHost(
                        configuration: composerPullUpSheetConfiguration,
                        isHandleVisible: isComposerPullUpHandleVisible,
                        onPullBegan: {
                            dismissChatKeyboard()
                            if vm.showSlashMenu { vm.dismissSlashMenu() }
                            if vm.showMentionMenu { vm.dismissMentionMenu() }
                        }
                    ) {
                        VStack(spacing: 0) {
                            BotApprovalBannerHost(sessionId: vm.sessionId)
                            composerStack
                        }
                    } sheetContent: { dismissSheet in
                        ComposerModelPickerSheet(
                            vm: vm,
                            sessionId: vm.sessionId,
                            ensureSessionId: { await vm.ensureSessionReturningId() },
                            onDismiss: { dismissSheet() }
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    inputPopupOverlay
                        .padding(.bottom, inputBarHeight)
                }
            }
            .padding(.bottom, composerAttachmentPanel.keyboardReservation)
    }

    /// The pull-up handle lives above the composer capsule.
    private var isComposerPullUpHandleVisible: Bool {
        if isChatSearchActive { return false }
        #if DEBUG
        if isReadOnly { return false }
        #endif
        if composerAttachmentPanel.keyboardReservation > 0 { return false }
        return true
    }

    var messagesArea: some View {
        ZStack {
            CollectionViewMessageListV3(
                vm: vm,
                inputFocused: inputFocused,
                onRetryMessage: { vm.retryFromMessage($0); vm.forceScrollToBottom.send() },
                onRetryLast: { vm.retry(); vm.forceScrollToBottom.send() },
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
                onResume: { vm.resume(); vm.forceScrollToBottom.send() },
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
                composerBlurHeight: showsComposerFade ? composerFadeFloorHeight : 0
            )
            .ignoresSafeArea(.container, edges: .bottom)
            if vm.messages.isEmpty || vm.isLoadingSession {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = false }
            }
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if !vm.messages.isEmpty && !vm.isNearBottom {
                    VStack(spacing: 10) {
                        if !vm.isAtFirstTurn {
                            Button {
                                dismissChatKeyboard()
                                vm.forceScrollToTop.send()
                            } label: {
                                scrollFloatingButtonLabel("arrow.up.to.line")
                            }
                            .accessibilityLabel(Text("Jump to previous turn"))
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                        }
                        Button {
                            dismissChatKeyboard()
                            vm.forceScrollToBottom.send()
                        } label: {
                            scrollFloatingButtonLabel("chevron.down")
                        }
                        .accessibilityLabel(Text("Jump to latest message"))
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                    .padding(.trailing, 4)
                    .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
                    .padding(.horizontal, 12)
                    .padding(.bottom, inputBarHeight + 12)
                    .capsuleProtectedFrame("scrollButtons")
                }
            }
            .modifier(ScrollJumpMotion(nearBottom: vm.isNearBottom, atFirstTurn: vm.isAtFirstTurn))
        }
        .overlay(alignment: .bottom) {
            BrowserDownloadFloatingButton(sessionId: vm.sessionId ?? "") {
                dismissChatKeyboard()
                showDownloadsPanel = true
            }
            .padding(.trailing, 4)
            .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
            .padding(.horizontal, 12)
            .padding(.bottom, inputBarHeight + 12 + 92)
            .capsuleProtectedFrame("downloadButton")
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
        return 12
    }

    /// Shared label style for the floating scroll buttons (up / down).
    private func scrollFloatingButtonLabel(_ systemName: String) -> some View {
        PsycheIconView(systemName: systemName, size: 15, fallbackWeight: .semibold)
            .foregroundStyle(FloatingCircleButtonSurface.glyphStyle)
            .frame(width: 36, height: 36)
            .modifier(FloatingCircleButtonSurface())
    }

    // MARK: - Floating Speech Button

    /// Floating read-replies player control (compact ↔ expanded capsule), shown only when read-replies is
    /// enabled.
    @ViewBuilder
    var floatingSpeechButton: some View { EmptyView() }

    /// Height the floating scroll-jump button stack occupies right now (0 when hidden), used to lift the
    /// speech control so the two never overlap.
    private var scrollJumpButtonsHeight: CGFloat {
        guard !vm.messages.isEmpty else { return 0 }
        guard !vm.isNearBottom else { return 0 }
        let maxStack: CGFloat = 2 * 36 + 10
        return max(0, maxStack + 10 - 48)
    }

    /// Max content width - unconstrained in compact (portrait iPhone), capped in regular (landscape / iPad)
    /// for readability.
    var maxContentWidth: CGFloat? {
        hSizeClass == .regular ? 900 : nil
    }
}

private struct ScrollJumpMotion: ViewModifier {
    let nearBottom: Bool
    let atFirstTurn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let animation = PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)
        content
            .animation(animation, value: nearBottom)
            .animation(animation, value: atFirstTurn)
    }
}
