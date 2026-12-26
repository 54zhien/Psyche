//
//  MessageListV3Coordinator+FooterHeight.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Targeted invalidation of footer height caches for visible footers.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +FooterHeight" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Footer spacing policy

        /// [T-ios-footer-hug] Whether a footer shows prominent content (error
        /// banner or typing indicator) and so keeps the full
        /// itemSpacing above it, instead of hugging the block above like the
        /// quiet meta/usage row. Mirrors BridgedAssistantFooterV3's sections.
        ///
        /// [T-interrupt-banner-gap] One function for both callers: the snapshot
        /// seed loop and `updateBridge` (via `refreshFooterHug`).
        func isFooterProminent(_ footerMsgId: UUID, footerMessage footerMsg: ChatMessage?,
                               messages: [ChatMessage], vm: AIChatViewModel) -> Bool {
            let isLastMsg = messages.last?.id == footerMsgId
            let hasError = footerMsg?.error != nil && !(replyOnly && isLastMsg)
            let isLiveTail = Self.liveTailMessage(in: messages)?.id == footerMsgId
            let isActive = isLiveTail && vm.isProcessing
                && (footerMsg?.shouldShowTypingIndicator(replyOnly: replyOnly) ?? false)
            return hasError || isActive
        }

        /// [T-interrupt-banner-gap] Re-apply the hug policy for one footer
        /// outside a snapshot apply.
        ///
        func refreshFooterHug(messageId: UUID, message: ChatMessage, in messages: [ChatMessage]) {
            guard let vm,
                  let layout = viewController?.messageListLayout,
                  let ds = dataSource,
                  let idx = ds.indexPath(for: .assistantFooter(messageId))?.item
            else { return }
            let prominent = isFooterProminent(messageId, footerMessage: message, messages: messages, vm: vm)
            let bridge = cellBridges[messageId]
            let footer = ReplyFooterLayout(prominent: prominent, showsUsage: bridge?.showUsage == true,
                                           showsWorkCaption: replyOnly && bridge?.isActiveMessage == true && message.hasWorkAfterReply)
            layout.setEstimatedHeight(footer.estimate, at: idx)
            layout.setFooterHug(!prominent, at: idx)
            layout.invalidateLayout()
            AppLogger(category: "BottomGapDiag").info(
                "[BottomGapDiag][footer-hug] msg=\(messageId.uuidString.prefix(8)) idx=\(idx) "
                + "prominent=\(prominent) — spacing policy refreshed outside a snapshot apply")
        }

        // MARK: - Footer height invalidation

        /// [T-ios-plaf-cache-footer-staleness] Drop the cached height of every
        /// VISIBLE assistant-footer cell, both cell-side and layout-side.
        ///
        /// Needed because the footer's height is driven by `@Published` state on
        /// `CellStateBridgeV2` (`showUsage`, `isActiveMessage`, `recoveryInComposer`)
        /// rather than by the message content that forms
        /// the diffable item identity. Those flips re-render the SwiftUI body
        /// in place without changing the snapshot, so nothing on the normal
        /// invalidation path (applyContentConfiguration / prepareForReuse) ever
        /// runs and `SelfSizingCell`'s now-unbounded height cache goes stale.
        ///
        /// Deliberately scoped to `visibleCells`: an off-screen footer will be
        /// configured from scratch when it scrolls back in (cell provider →
        /// applyContentConfiguration), so it needs nothing here.
        ///
        /// `messageId == nil` invalidates every visible footer; passing an id
        /// narrows it to that message's footer.
        func invalidateFooterHeightCaches(messageId: UUID? = nil) {
            guard let cv = viewController?.collectionView,
                  let layout = viewController?.messageListLayout,
                  let ds = dataSource else { return }
            // An inserted transcript can have hundreds of footers. The ID
            // lookup avoids walking the entire snapshot once per inserted row.
            func clear(_ indexPath: IndexPath) {
                (cv.cellForItem(at: indexPath) as? SelfSizingCell)?.clearCachedHeight()
                layout.invalidateHeight(at: indexPath.item)
                layout.clearPrecalcHeight(at: indexPath.item)
            }
            if let messageId {
                if let ip = ds.indexPath(for: .assistantFooter(messageId)) { clear(ip) }
            } else {
                for (index, item) in ds.snapshot().itemIdentifiers.enumerated() {
                    if case .assistantFooter = item { clear(IndexPath(item: index, section: 0)) }
                }
            }
        }
}
