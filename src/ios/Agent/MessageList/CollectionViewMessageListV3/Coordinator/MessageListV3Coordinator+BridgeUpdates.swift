//
//  MessageListV3Coordinator+BridgeUpdates.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Refreshes a message's CellStateBridgeV2 (active / streaming flags,
//  callbacks, usage) and tracks the footer height shape so a changed footer
//  is re-measured.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +BridgeUpdates" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Bridge Updates

        func updateBridge(_ bridge: CellStateBridgeV2, message: ChatMessage, in messages: [ChatMessage],
                                  isInitialBridgeSetup: Bool = false) {
            guard let vm else { return }
            let isLast = message.id == messages.last?.id
            let isLiveTail = message.id == Self.liveTailMessage(in: messages)?.id
            let isActive = isLiveTail && vm.isProcessing
                && message.role == .assistant && !message.isInternalBridge
                && !(messages.last.map { $0.awaitingHistoryEntry && $0.isUserTurnAnchor } ?? false)

            // [T-ios-first-block-footer-gap] Compare against the shape recorded
            // on the PREVIOUS call, not one taken from `message` at the top of
            // this one.
            //
            // The original code snapshotted `bridge` here and re-read it below,
            // which works because the lines in between mutate `bridge`. The two
            // new fields come from `message`, which this function never mutates
            // — comparing it with itself could never see a change. The edge we
            // need (`hasVisibleContent` false -> true) happens BETWEEN calls, as
            // the first block lands, so the previous call's shape is the only
            // valid baseline.
            let beforeShape = lastFooterShapeByMessage[message.id]
                ?? FooterHeightShape(bridge: bridge, message: message)

            bridge.replyOnly = replyOnly
            bridge.peerControlsOnly = peerControlMessageIDs.contains(message.id)
            bridge.isActiveMessage = isActive
            bridge.commandStartTime = vm.commandStartTime
            bridge.onStop = isActive ? { [weak self] in self?.onStop?() } : nil
            bridge.browserPool = vm.browserTabPool
            if !replyOnly { bridge.toolSnapshots = vm.toolSnapshots }
            bridge.recoveryInComposer = isLast && replyOnly
            bridge.onWithdraw = message.isQueued ? { [weak self] in self?.onWithdraw?(message.id) } : nil
            // "Read from Start": replay this whole reply via TTS. Only for assistant
            // messages; disabled while it's the actively-streaming reply.
            bridge.isStreaming = isActive
            bridge.onReadAloud = (message.role == .assistant && !bridge.peerControlsOnly)
                ? { [weak vm] in vm?.readReplyFromStart(message) }
                : nil
            // [T-selection-menu-psyche-tts] "Read Selection" from the text
            // selection menu — speaks the selected snippet via the Psyche TTS
            // stack (sanitizer + provider voices + fail-over).
            bridge.onSpeakText = { [weak vm] text in vm?.speakText(text) }
            // [T-multi-select-share] Replaces "Copy Screenshot" (which stitched a
            // live-scrolled screenshot of one question + answer): open the share
            // picker with this message's unit already selected.
            bridge.onShareMessages = { [weak self] in
                self?.onShareMessages?(message.id)
            }

            let retryMsg = onRetryMessage
            let edit = onEdit
            let deleteFrom = onDeleteFrom
            let compact = onCompact
            let forceSync = onForceSync
            bridge.onForceSync = forceSync

            bridge.onShowCompactSummary = { [weak self] summary in
                guard let self else { return }
                // Update the presenter's revert callback every time the sheet
                // opens so it always points at the current vm. Captured weakly
                // so a closed-over coordinator that's been discarded can't
                // pin the view-model's lifetime.
                self.compactSummaryPresenter.onRevert = { [weak self] in
                    self?.onRevertCompact?()
                }
                self.compactSummaryPresenter.summary = summary
            }

            if bridge.peerControlsOnly || message.isCompactedHistory || message.role == .compactDivider || message.role == .systemInfo {
                bridge.onRetry = nil; bridge.onEdit = nil; bridge.onCompact = nil
                bridge.onDeleteFrom = nil
            } else if !vm.isProcessing && !vm.isCompacting {
                if message.role == .user {
                    bridge.onRetry = { retryMsg?(message.id) }
                } else {
                    bridge.onRetry = nil
                }
                bridge.onEdit = message.role == .user ? { edit?(message.id) } : nil
                // [T-ios-delete-from-message] Same gate as Edit/Retry: user
                // bubbles only, never while streaming or compacting, never on
                // already-compacted history (its agentHistory anchor is gone).
                // A QUEUED bubble isn't in agentHistory/DB yet — Withdraw is
                // its removal path, so this stays off for it.
                bridge.onDeleteFrom = (message.role == .user && !message.isQueued)
                    ? { deleteFrom?(message.id) } : nil
                bridge.onCompact = { compact?(message.id) }
            } else {
                bridge.onRetry = nil; bridge.onEdit = nil; bridge.onCompact = nil
                bridge.onDeleteFrom = nil
            }

            // [T-ios-plaf-cache-footer-staleness] If the footer's rendered SHAPE
            // changed, the cached height belongs to the old shape — drop it.
            // No-op on the overwhelmingly common path where nothing flipped.
            //
            // Skipped for a freshly-created bridge: that call comes from inside
            // the cell provider during `dataSource.apply`, and reaching back
            // into `cellForItem` mid-apply is a re-entrancy hazard for no gain —
            // a new bridge's cell is being configured from scratch anyway, so
            // `applyContentConfiguration` has already cleared its cache.
            let afterShape = FooterHeightShape(bridge: bridge, message: message)
            lastFooterShapeByMessage[message.id] = afterShape
            if !isInitialBridgeSetup, afterShape != beforeShape {
                invalidateFooterHeightCaches(messageId: message.id)
                // [T-interrupt-banner-gap] The spacing above the footer depends
                // on the same shape, so it must follow the flip too.
                refreshFooterHug(messageId: message.id, message: message, in: messages)
                AppLogger(category: "BottomGapDiag").info(
                    "[BottomGapDiag][footer-shape] msg=\(message.id.uuidString.prefix(8)) changed "
                    + "active=\(beforeShape.isActiveMessage)→\(afterShape.isActiveMessage) "
                    + "typing=\(beforeShape.showsTypingIndicator)→\(afterShape.showsTypingIndicator) "
                    + "— footer height caches dropped")
            }
        }

        /// [T-ios-plaf-cache-footer-staleness] The bridge fields that decide
        /// whether a footer row is rendered at all, reduced to the booleans the
        /// footer body actually branches on (see `hasFooterContent`).
        struct FooterHeightShape: Equatable {
            let isActiveMessage: Bool
            let showUsage: Bool
            let historicalError: Bool
            let showsTypingIndicator: Bool
            let showsWorkCaption: Bool

            init(bridge: CellStateBridgeV2, message: ChatMessage) {
                isActiveMessage = bridge.isActiveMessage
                showUsage = bridge.showUsage
                historicalError = !bridge.recoveryInComposer && message.error != nil
                showsTypingIndicator = bridge.isActiveMessage
                    && message.shouldShowTypingIndicator(replyOnly: bridge.replyOnly)
                showsWorkCaption = bridge.isActiveMessage && bridge.replyOnly && message.hasWorkAfterReply
            }
        }


        func updateLastCellBridge() {
            guard let vm else { return }
            let messages = vm.messages
            guard let lastMsg = messages.last else { return }
            if let bridge = cellBridges[lastMsg.id] {
                updateBridge(bridge, message: lastMsg, in: messages)
            }
            // [T-queued-candidate-spacing] With a queued candidate last, the
            // message in progress is further up: keep it active too. The loop
            // below used to switch it off, which removed its "is thinking…"
            // row and Stop while the turn was still running.
            let liveTail = Self.liveTailMessage(in: messages)
            if let liveTail, liveTail.id != lastMsg.id, let bridge = cellBridges[liveTail.id] {
                updateBridge(bridge, message: liveTail, in: messages)
            }
            // A queued prompt can take over before isProcessing flips.
            // Settle the prior reply's actions and drop its stale retry target.
            for msg in messages.dropLast() where msg.id != liveTail?.id {
                if msg.role == .assistant, let b = cellBridges[msg.id],
                   b.isActiveMessage || b.recoveryInComposer || b.onRetry != nil {
                    updateBridge(b, message: msg, in: messages)
                }
            }
            for msg in messages where msg.role == .user {
                if let b = cellBridges[msg.id] {
                    updateBridge(b, message: msg, in: messages)
                }
            }
        }
}
