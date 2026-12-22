//
//  AIChatView+InputBar.swift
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
    // MARK: - Input keyboard handlers (extracted to avoid inflating the

    /// Point the composer's action relay at this view's handlers.
    func wireComposerActions() {
        composerActions.handler = { [self] action in
            switch action {
            case .returnKey: handleReturnKey(); return true
            case .arrowUp: return handleArrowUp()
            case .arrowDown: return handleArrowDown()
            case .tab: return handleTabKey()
            case .caret(let caret): handleCaretChange(caret); return true
            case .submitAfterVoice: submitAfterVoice(); return true
            case .releaseFocus: inputFocused = false; return true
            }
        }
    }

    private func handleReturnKey() {
        if vm.showMentionMenu && vm.executeSelectedMention() { return }
        if vm.showSlashMenu && vm.executeSelectedSlashCommand() { return }
        if canEnqueue { performEnqueue() }
        else if canSend { performSend() }
    }

    private func handleArrowUp() -> Bool {
        if vm.showMentionMenu { vm.mentionMenuUp(); return true }
        guard vm.showSlashMenu else { return false }
        vm.slashMenuUp()
        return true
    }

    private func handleArrowDown() -> Bool {
        if vm.showMentionMenu { vm.mentionMenuDown(); return true }
        guard vm.showSlashMenu else { return false }
        vm.slashMenuDown()
        return true
    }

    private func handleTabKey() -> Bool {
        if vm.showMentionMenu { return vm.executeSelectedMention() }
        guard vm.showSlashMenu else { return false }
        vm.slashMenuAutocomplete()
        return true
    }

    private func handleCaretChange(_ caret: Int) {
        vm.inputCaret = caret
    }

    /// Fixed "Move to…" pill row shown inside the capsule while a share has movable content.
    @ViewBuilder
    private var moveToSharePill: some View {
        if hasInjectedShareContent && hasMovableShareContent {
            HStack {
                Spacer(minLength: 0)
                Button { showMoveToSheet = true } label: {
                    PsycheLabel("Move to…", systemName: "arrow.right.circle", iconSize: 13)
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.horizontal, PsycheSpacing.sm)
                        .padding(.vertical, PsycheSpacing.xs)
                        .background {
                            RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                                .fill(PsycheColors.interactiveSecondaryBg)
                        }
                }
                .buttonStyle(PsychePressableButtonStyle())
            }
            .padding(.horizontal, PsycheComposerGeometry.horizontalPadding)
            .padding(.top, PsycheSpacing.xs)
        }
    }

    var inputBar: some View {
        let raised = !voiceInputActive && speechManager.state != .recording
            && (composerAttachmentPanel.keyboardExpected
                || (inputFocused && (composerAttachmentPanel.keyboardVisible || GCKeyboard.coalesced != nil))
                || composerAttachmentPanel.keyboardReservation > 0)
        let edgeToEdge = UIDevice.current.userInterfaceIdiom == .phone && maxContentWidth == nil
        let insets = PsycheComposerGeometry.outerInsets(edgeToEdge: edgeToEdge, raised: raised)
        let showsSend = showsComposerSendControl
        let isTextRow = !voiceInputActive && speechManager.state != .recording
        return VStack(spacing: 0) {
            if vm.isSuspended {
                HStack(spacing: PsycheSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(PsycheColors.statusWarningText)
                    Text("Waiting for other tasks to complete...")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                }
                .padding(.horizontal, PsycheMetrics.Composer.paddingH)
                .padding(.vertical, PsycheSpacing.sm)
                .frame(maxWidth: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                        .fill(PsycheColors.statusWarningBg)
                }
                .frame(maxWidth: maxContentWidth)
                .padding(.horizontal, PsycheMetrics.Composer.outerMarginH)
            }

            PsycheLiquidGlassContainer(spacing: 12) {
                AnyView(
                    VStack(spacing: PsycheSpacing.xs) {
                        moveToSharePill
                        if !vm.pastedTexts.isEmpty {
                            PastedTextChipRow(pastedTexts: vm.pastedTexts) { id in
                                vm.removePastedText(id: id)
                            }
                        }
                        if !vm.attachments.isEmpty || vm.loadingVideoCount > 0 {
                            ScrollView(.vertical, showsIndicators: true) {
                                inputAttachmentGrid
                                    .background(GeometryReader { geo in
                                        Color.clear.preference(key: AttachmentGridHeightKey.self, value: geo.size.height)
                                    })
                            }
                            .frame(height: min(attachmentGridHeight, 160))
                            .onPreferenceChange(AttachmentGridHeightKey.self) { attachmentGridHeight = $0 }
                            .padding(.top, 8)
                        }

                        if isTextRow {
                            composerRow(showsSend: showsSend)
                        } else {
                            stackedComposerRow(showsSend: showsSend)
                        }
                    }
                    .frame(maxWidth: .infinity)
                )
                .contentShape(PsycheComposerGeometry.shape)
                .onTapGesture {
                    composerAttachmentPanel.expectKeyboard()
                    inputFocused = true
                }
                .modifier(ComposerSurface())
                .overlay {
                    ComposerContextGlow(tier: vm.contextUsage?.tier ?? .normal)
                }
                .composerPullUpSheetAnchor()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width - 2 * PsycheComposerGeometry.horizontalPadding
                } action: { w in
                    guard w > 0, abs(w - inputBottomRowWidth) > 0.5 else { return }
                    inputBottomRowWidth = w
                }
            }
            .onReceive(speechManager.$recognizedText) { text in
                guard speechManager.state == .recording || !text.isEmpty else { return }
                let newLength = text.count
                if newLength > lastRecognizedLength {
                    let delta = String(text.dropFirst(lastRecognizedLength))
                    vm.inputText += delta
                }
                lastRecognizedLength = newLength
            }
            .background { ComposerAttachmentAnchor(panel: composerAttachmentPanel, isSurface: true) }
            .frame(maxWidth: maxContentWidth)
            .padding(.horizontal, insets.leading)
            .padding(.top, PsycheSpacing.xs + ComposerPullUpSheetMetrics.reservedTopHeight)
            .padding(.bottom, insets.bottom)
            .animation(reduceMotion ? nil : composerAttachmentPanel.raisedAnimation, value: raised)
            .onGeometryChange(for: CGRect.self) { proxy in
                let frame = proxy.frame(in: .global)
                return CGRect(x: frame.minX, y: 0, width: frame.width, height: proxy.size.height)
            } action: { frame in
                let newH = frame.size.height
                guard newH > 0 else { return }

                let hostWindow = inputBarWindowBounds()
                let paneW = frame.width > 1 ? frame.width : hostWindow.width
                let tolerance = paneW * 0.25
                let onscreen = frame.minX >= hostWindow.minX - tolerance
                    && frame.maxX <= hostWindow.maxX + tolerance

                if onscreen {
                    composerLiveHeight.report(newH)
                }
                inputBarGeometryTick &+= 1
                inputBarLastGeometryAt = CFAbsoluteTimeGetCurrent()

                if !didSeedInputBarHeight, onscreen {
                    didSeedInputBarHeight = true
                    inputBarHeightDebounce?.cancel()
                    inputBarHeight = newH
                    AppLogger(category: "InputBarLayout").info("inputBarHeight seeded=\(newH) x=\(Int(frame.minX))")
                    let voiceAtSeed = voiceInputActive
                    inputBarHeightDebounce = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(380))
                        guard !Task.isCancelled, voiceAtSeed == voiceInputActive else { return }
                        let settled = latestInputBarFrameH
                        if settled > 0, abs(settled - newH) > 0.5 {
                            inputBarHeight = settled
                            AppLogger(category: "InputBarLayout").info("inputBarHeight SEED-CORRECTED \(newH)→\(settled) — seed had caught an animation frame")
                        }
                    }
                    return
                }
                guard onscreen else {
                    AppLogger(category: "InputBarLayout").info("inputBarHeight discarded=\(newH) offscreen x=\(Int(frame.minX))…\(Int(frame.maxX)) win=\(Int(hostWindow.minX))…\(Int(hostWindow.maxX))")
                    return
                }
                inputBarHeightDebounce?.cancel()
                let voiceAtCapture = voiceInputActive
                inputBarHeightDebounce = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(380))
                    guard !Task.isCancelled else { return }
                    if voiceAtCapture != voiceInputActive {
                        AppLogger(category: "InputBarLayout").info("inputBarHeight discarded=\(newH) branchSwap voice=\(voiceAtCapture)→\(voiceInputActive)")
                        return
                    }
                    let committed = latestInputBarFrameH > 0 ? latestInputBarFrameH : newH
                    inputBarHeight = committed
                    let armed = newH
                    AppLogger(category: "InputBarLayout").info("inputBarHeight settled=\(committed) x=\(Int(frame.minX))\(abs(committed - armed) > 0.5 ? " (armedWith=\(armed), used latest)" : "")")

                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled else { return }
                    guard voiceAtCapture == voiceInputActive else { return }
                    let settled = latestInputBarFrameH
                    if settled > 0, abs(settled - committed) > 0.5 {
                        inputBarHeight = settled
                        AppLogger(category: "InputBarLayout").info("inputBarHeight CORRECTED \(committed)→\(settled) — commit had caught an animation-tail frame")
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                SwipeToSendHint(progress: sendSwipeProgress,
                                armFraction: Self.kSendSwipeArmFraction,
                                location: sendSwipeLocation,
                                isEnqueue: vm.isProcessing && !canSend)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 20, coordinateSpace: .local)
                    .onChanged { value in
                        guard !inputHasSelection, swipeToSendAllowed else {
                            sendSwipeAnchor = nil
                            return
                        }
                        if voiceInputActive && value.location.y >= 0 {
                            if sendSwipeProgress != 0 { sendSwipeProgress = 0 }
                            return
                        }
                        let isVertical = abs(value.translation.height) > abs(value.translation.width)
                        guard isVertical, value.translation.height < 0 else {
                            if sendSwipeProgress != 0 { sendSwipeProgress = 0 }
                            return
                        }
                        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        guard hasText else {
                            if sendSwipeProgress != 0 { sendSwipeProgress = 0 }
                            return
                        }
                        if sendSwipeAnchor == nil { sendSwipeAnchor = value.translation.height }
                        let dragUp = -(value.translation.height - (sendSwipeAnchor ?? 0))
                        guard dragUp > 0 else {
                            if sendSwipeProgress != 0 { sendSwipeProgress = 0 }
                            return
                        }
                        let newProgress = max(0, min(1, dragUp / Self.kSendSwipeThreshold))
                        let arm = Self.kSendSwipeArmFraction
                        if newProgress >= arm && sendSwipeProgress < arm {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                        sendSwipeProgress = newProgress
                        sendSwipeLocation = value.location
                    }
                    .onEnded { value in
                        let anchor = sendSwipeAnchor ?? 0
                        sendSwipeAnchor = nil
                        guard !inputHasSelection, swipeToSendAllowed else {
                            sendSwipeProgress = 0
                            return
                        }
                        if voiceInputActive && value.location.y >= 0 {
                            if sendSwipeProgress != 0 { sendSwipeProgress = 0 }
                            return
                        }
                        let isVertical = abs(value.translation.height) > abs(value.translation.width)
                        let endY = value.location.y
                        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let anchoredHeight = value.translation.height - anchor
                        let swipedUp = isVertical && anchoredHeight < 0
                        if swipedUp && hasText {
                            if sendSwipeProgress >= Self.kSendSwipeArmFraction {
                                if canEnqueue {
                                    performEnqueue()
                                } else if canSend {
                                    performSend()
                                }
                            }
                            withAnimation(.easeOut(duration: 0.18)) {
                                sendSwipeProgress = 0
                            }
                        } else if swipedUp && !hasText && !inputFocused {
                            inputFocused = true
                            sendSwipeProgress = 0
                        } else if isVertical && inputFocused && (endY > inputBarHeight || endY < 0) {
                            inputFocused = false
                            sendSwipeProgress = 0
                        } else {
                            sendSwipeProgress = 0
                        }
                    }
            )
        }
    }
}
