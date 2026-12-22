//
//  MessageListV3Coordinator+FooterHeight.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Footer spacing policy

        func isReplyActionCandidate(_ message: ChatMessage, vm: AIChatViewModel) -> Bool {
            onRetryLast != nil && vm.remoteDeviceId == nil
                && message.role == .assistant && message.error == nil && !message.isCompactedHistory
                && message.blocks.contains {
                    if case .text = $0.kind { return !$0.content.isEmpty }
                    return false
                }
        }

        /// Whether a footer shows prominent content (error banner, resume banner, typing indicator) and so
        /// keeps the full itemSpacing above it, instead of hugging the block above like the quiet meta/usage
        /// row.
        func isFooterProminent(_ footerMsgId: UUID, footerMessage footerMsg: ChatMessage?,
                               messages: [ChatMessage], vm: AIChatViewModel) -> Bool {
            let isLastMsg = messages.last?.id == footerMsgId
            let hasError = footerMsg?.error != nil
            let showsResume = isLastMsg && !hasError
                && vm.canResume && !vm.isProcessing
            let isLiveTail = Self.liveTailMessage(in: messages)?.id == footerMsgId
            let isActive = isLiveTail && vm.isProcessing
                && (footerMsg?.shouldShowTypingIndicator ?? false)
            return hasError || showsResume || isActive
        }

        /// Re-apply the hug policy for one footer outside a snapshot apply.
        func refreshFooterHug(messageId: UUID, message: ChatMessage, in messages: [ChatMessage]) {
            guard let vm,
                  let layout = viewController?.messageListLayout,
                  let ds = dataSource,
                  let idx = ds.snapshot().itemIdentifiers.firstIndex(of: .assistantFooter(messageId))
            else { return }
            let prominent = isFooterProminent(messageId, footerMessage: message, messages: messages, vm: vm)
            guard layout.setFooterHug(!prominent, at: idx) else { return }
            layout.invalidateLayout()
            AppLogger(category: "BottomGapDiag").info(
                "[BottomGapDiag][footer-hug] msg=\(messageId.uuidString.prefix(8)) idx=\(idx) "
                + "prominent=\(prominent) — spacing policy refreshed outside a snapshot apply")
        }

        // MARK: - Footer height invalidation

        /// Drop the cached height of every VISIBLE assistant-footer cell, both cell-side and layout-side.
        func invalidateFooterHeightCaches(messageId: UUID? = nil) {
            guard let cv = viewController?.collectionView,
                  let layout = viewController?.messageListLayout,
                  let ds = dataSource else { return }
            let items = ds.snapshot().itemIdentifiers
            for (i, item) in items.enumerated() {
                guard case .assistantFooter(let mid) = item else { continue }
                if let messageId, mid != messageId { continue }
                let ip = IndexPath(item: i, section: 0)
                let cellForFooter = cv.cellForItem(at: ip) as? SelfSizingCell

                cellForFooter?.clearCachedHeight()
                layout.invalidateHeight(at: i)
            }
        }
}
