//
//  CollectionViewMessageListV3.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted by toggleUsage to tell the Coordinator to re-snapshot so the footer cell is inserted or
    /// removed on demand.
    static let messageListNeedsResnapshot = Notification.Name("messageListNeedsResnapshot")

    /// queue's drain when it mounts processed attachments onto an already-inserted user message
    /// (`chatMsg.attachments = attMetas`). `object` is the message's UUID.
    static let psycheUserAttachmentsMounted = Notification.Name("psycheUserAttachmentsMounted")
}

// MARK: - CollectionViewMessageListV3

/// V3 message list: builds on V2's cell-per-block model but simplifies the scroll stability
/// architecture:.
struct CollectionViewMessageListV3: UIViewControllerRepresentable {
    @ObservedObject var vm: AIChatViewModel
    var inputFocused: Bool
    var onRetryMessage: ((UUID) -> Void)?
    var onRetryLast: (() -> Void)?
    /// Tap on the assistant identity row.
    var onOpenSoulSettings: (() -> Void)?
    var onEdit: ((UUID) -> Void)?
    var onDeleteFrom: ((UUID) -> Void)?
    var onWithdraw: ((UUID) -> Void)?
    var onResume: (() -> Void)?
    var onStop: (() -> Void)?
    /// Human takeover of a browser tab from a tool sheet opened in this list (parent or helper mirror).
    var onBrowserTakeover: (() -> Void)?
    var onTakeoverDone: (() -> Void)?
    var onCompact: ((UUID) -> Void)?
    var onRevertCompact: (() -> Void)?
    var onForceSync: (() -> Void)?
    /// "Share…" on a message: opens the share picker with the unit containing this message selected.
    var onShareMessages: ((UUID) -> Void)?
    var maxContentWidth: CGFloat
    var inputBarHeight: CGFloat
    /// Height of a banner pinned under the navigation bar that the list must start below.
    var extraTopInset: CGFloat = 0
    /// The composer's undebounced height, so rows appended right after a send can take the space a
    /// shrinking composer releases (see `ComposerShrinkAbsorption`). nil = no composer.
    var composerLiveHeight: ComposerLiveHeight? = nil
    var bottomFadeClearance: CGFloat = 0
    var composerBlurHeight: CGFloat? = nil

    func makeUIViewController(context: Context) -> MessageListViewController {
        let vc = MessageListViewController()
        vc.composerBlurHeight = composerBlurHeight
        context.coordinator.onRetryLast = onRetryLast
        context.coordinator.attach(to: vc, vm: vm)
        return vc
    }

    func updateUIViewController(_ vc: MessageListViewController, context: Context) {
        let coord = context.coordinator
        coord.rebindViewModelIfNeeded(vm)
        vc.composerBlurHeight = composerBlurHeight
        coord.composerBlurHeightOffset = (composerBlurHeight ?? 0) > 0 ? 0 : nil
        coord.onRetryMessage = onRetryMessage
        coord.onOpenSoulSettings = onOpenSoulSettings
        coord.onRetryLast = onRetryLast
        coord.onEdit = onEdit
        coord.onDeleteFrom = onDeleteFrom
        coord.onWithdraw = onWithdraw
        coord.onResume = onResume
        coord.onStop = onStop
        coord.sheetPresenter.onBrowserTakeover = onBrowserTakeover
        coord.sheetPresenter.onTakeoverDone = onTakeoverDone
        coord.onCompact = onCompact
        coord.onRevertCompact = onRevertCompact
        coord.onForceSync = onForceSync
        coord.onShareMessages = onShareMessages
        coord.maxContentWidth = maxContentWidth

        if coord.composerLiveHeight !== composerLiveHeight {
            coord.composerLiveHeight?.onChange = nil
            coord.composerLiveHeight = composerLiveHeight
            composerLiveHeight?.onChange = { [weak coord] in coord?.composerLiveHeightDidChange() }
        }
        coord.composerShrink.noteCommitted(inputBarHeight)
        let bottomPad: CGFloat = inputBarHeight + 8 - coord.composerShrink.absorbed
        let insetWithFade = bottomPad + bottomFadeClearance
        let baseChanged = abs(coord.baseBottomInset - insetWithFade) > 0.5
        if baseChanged {
            let cv = vc.collectionView!
            let previousBase = coord.baseBottomInset
            let wasSmaller = previousBase < insetWithFade
            let offsetBeforeBaseChange = cv.contentOffset.y
            let wasNearBottomBefore = coord.isNearBottom()
            coord.baseBottomInset = insetWithFade
            cv.contentInset.bottom = insetWithFade
            if coord.scrollMode == .autoScrolling || wasNearBottomBefore {
                if !wasSmaller {
                    AppLogger(category: "ScrollDiag").info("[ScrollDiag][baseInsetShrink] \(String(format: "%.2f", previousBase))→\(String(format: "%.2f", insetWithFade)) inputBar=\(String(format: "%.2f", inputBarHeight)) offset=\(String(format: "%.1f", cv.contentOffset.y)) — re-pinning to hide the UIKit clamp")
                }
                coord.scrollMode = .autoScrolling
                coord.scrollToBottomNow(animated: false)
                if !wasSmaller {
                    coord.glideContentDown(fromOffsetY: offsetBeforeBaseChange)
                }
            }
        }

        let cvTop = vc.collectionView!
        coord.extraTopInset = extraTopInset
        vc.topScrollEdgeExtensionHeight = extraTopInset
        if abs(cvTop.contentInset.top - coord.baseContentInsetTop) > 0.5 {
            cvTop.contentInset.top = coord.baseContentInsetTop
        }

        coord.applySubViewportCompensation(caller: "updateUIVC")

        if !vm.isLoadingSession && !vm.streamingUIUpdatesSuspended {
            coord.flushPendingSnapshotIfNeeded(caller: "updateUIVC-backstop")
        }

        if inputFocused != coord.lastInputFocused {
            let wasNearBottom = coord.scrollMode == .autoScrolling && coord.isNearBottom()
            coord.lastInputFocused = inputFocused
            if wasNearBottom {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak coord] in
                    coord?.scrollToBottomNow(animated: true)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    enum Section { case main }
}
