//
//  MessageListV3Coordinator+ContentLength.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Content Length Helper

        /// Total character count across all blocks of the last assistant message.
        private func lastAssistantContentLength() -> Int {
            guard let msg = vm?.messages.last(where: { $0.role == .assistant }) else { return 0 }
            return msg.blocks.reduce(0) { $0 + $1.content.count }
        }

        /// Total content length across every message that can still be growing, not just `messages.last`.
        func liveContentLength() -> Int {
            guard let vm else { return 0 }
            let msgs = vm.messages
            let liveIds = Self.liveAssistantMessageIds(messages: msgs,
                                                       isProcessing: vm.isProcessing)
            let considered = liveIds.isEmpty
                ? msgs.last(where: { $0.role == .assistant }).map { [$0] } ?? []
                : msgs.filter { liveIds.contains($0.id) }
            return considered.reduce(0) { acc, m in
                acc + m.blocks.reduce(0) { $0 + $1.content.count }
            }
        }

        /// Re-measure every visible cell from scratch: drop BOTH height layers, then reconfigure.
        func remeasureVisibleCells(reason: String) {
            guard let cv = viewController?.collectionView,
                  let layout = viewController?.messageListLayout else { return }
            let visible = cv.indexPathsForVisibleItems
            for ip in visible {
                layout.invalidateHeight(at: ip.item)
                (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
            }
            layout.invalidateLayout()
            reconfigureVisibleCells()
            for ip in cv.indexPathsForVisibleItems {
                (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
            }
            AppLogger(category: "FGLayout").info(
                "[FGLayout] remeasure reason=\(reason) visibleCells=\(visible.count)")
        }
}
