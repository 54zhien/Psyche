//
//  MessageListV3Coordinator+CellConfiguration.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        /// Ids of assistant messages whose content can still grow.
        private func liveAssistantIds(in messages: [ChatMessage], isProcessing: Bool) -> Set<UUID> {
            guard isProcessing else { return [] }
            let key = "\(messages.last?.id.uuidString ?? "-")|\(messages.count)|\(streamGeneration)"
            if let memo = liveIdsMemo, memo.key == key { return memo.ids }
            let ids = Self.liveAssistantMessageIds(messages: messages, isProcessing: isProcessing)
            liveIdsMemo = (key, ids)
            return ids
        }

        // MARK: - Cell Configuration

        private func currentIndex(for item: MessageListItem) -> Int? {
            return itemToIndex[item]
        }

        private static let cellLogger = AppLogger(category: "CellPerf")
        func configureCell(_ cell: SelfSizingCell, item: MessageListItem, indexPath: IndexPath) {
            guard let vm else { return }
            let configStart = CACurrentMediaTime()
            #if DEBUG
            defer {
                let ms = (CACurrentMediaTime() - configStart) * 1000
                if ms >= 2, ScrollMetricsRecorder.shared.isEnabled {
                    ScrollMetricsRecorder.shared.record(kind: "cfg", idx: indexPath.item, a: ms,
                        b: Double(cell.bounds.height), src: scrollMode == .autoScrolling ? "auto" : "browse",
                        note: String(String(describing: item).prefix(80)))
                }
            }
            #endif
            cellConfigCount += 1
            if cellConfigCount == 1 {
                firstCellConfigTime = CFAbsoluteTimeGetCurrent()
            }
            let messages = snapshotMessages.isEmpty ? vm.messages : snapshotMessages
            let width = maxContentWidth

            switch item {
            case .wholeMessage(let msgId):
                guard let msgIdx = messageIndex[msgId], msgIdx < messages.count else { return }
                let message = messages[msgIdx]
                let bridge = getOrCreateBridge(for: message, in: messages)
                cell.backgroundColor = .clear
                let config = UIHostingConfiguration {
                    BridgedWholeMessageV3(
                        message: message,
                        bridge: bridge,
                        maxWidth: width
                    )
                    .transaction { $0.disablesAnimations = true }
                    .environmentObject(vm)
                    .environment(\.chatSearchHighlights, vm.chatSearch.highlights)
                }.minSize(width: 0, height: 0).margins(.all, 0)
                cell.applyContentConfiguration(config)

            case .assistantHeader(let msgId):
                guard let msgIdx = messageIndex[msgId], msgIdx < messages.count else { return }
                let message = messages[msgIdx]
                cell.backgroundColor = .clear
                let config = UIHostingConfiguration {
                    BridgedAssistantHeaderV3(message: message, maxWidth: width,
                                            onOpenSoulSettings: onOpenSoulSettings)
                        .transaction { $0.disablesAnimations = true }
                        .environmentObject(vm)
                }.minSize(width: 0, height: 0).margins(.all, 0)
                cell.applyContentConfiguration(config)

            case .assistantBlock(let msgId, let blockId):
                guard let msgIdx = messageIndex[msgId], msgIdx < messages.count else {
                    AppLogger(category: "SnapshotDiag").warning("[SnapshotDiag] configureCell MISS msgId=\(msgId.uuidString.prefix(8)) — messageIndex miss or OOB")
                    return
                }
                let message = messages[msgIdx]
                guard let block = message.blocks.first(where: { $0.id == blockId }) else {
                    AppLogger(category: "SnapshotDiag").warning("[SnapshotDiag] configureCell MISS blockId=\(blockId.uuidString.prefix(8)) in msg blocks=\(message.blocks.count) — block ID mismatch (vm.messages mutated since snapshot?)")
                    return
                }
                let bridge = getOrCreateBridge(for: message, in: messages)
                cell.backgroundColor = .clear
                let config = UIHostingConfiguration {
                    BridgedAssistantBlockV3(
                        block: block,
                        message: message,
                        bridge: bridge,
                        maxWidth: width
                    )
                    .transaction { $0.disablesAnimations = true }
                    .environmentObject(vm)
                    .environment(\.chatSearchHighlights, vm.chatSearch.highlights)
                }.minSize(width: 0, height: 0).margins(.all, 0)
                cell.applyContentConfiguration(config)

            case .toolGroup(let msgId, let firstBlockId):
                guard let msgIdx = messageIndex[msgId], msgIdx < messages.count,
                      let run = toolFoldRunByFirstBlock[firstBlockId] else {
                    AppLogger(category: "ToolFold").warning("[ToolFold] configureCell MISS group=\(firstBlockId.uuidString.prefix(8))")
                    return
                }
                let message = messages[msgIdx]
                let expanded = expandedToolGroups.contains(run.key)
                cell.backgroundColor = .clear
                let config = UIHostingConfiguration {
                    BridgedToolGroupV3(
                        message: message,
                        firstBlockId: firstBlockId,
                        group: run.group,
                        duration: run.duration,
                        isExpanded: expanded,
                        maxWidth: width
                    )
                    .transaction { $0.disablesAnimations = true }
                }.minSize(width: 0, height: 0).margins(.all, 0)
                cell.applyContentConfiguration(config)

            case .assistantFooter(let msgId):
                guard let msgIdx = messageIndex[msgId], msgIdx < messages.count else { return }
                let message = messages[msgIdx]
                let bridge = getOrCreateBridge(for: message, in: messages)
                cell.backgroundColor = .clear
                let config = UIHostingConfiguration {
                    BridgedAssistantFooterV3(
                        message: message,
                        bridge: bridge,
                        maxWidth: width,
                        retryLogKey: vm.retryLogKey,
                        onBranch: { [weak vm] in
                            guard let vm, let sid = vm.sessionId, vm.remoteDeviceId == nil,
                                  vm.messages.last?.id == msgId,
                                  !vm.isProcessing, !vm.isCompacting, !vm.canResume,
                                  let branch = await SessionForkManager.shared.duplicateSession(sessionId: sid)
                            else { return }
                            NotificationCenter.default.post(name: .openSessionFromIntent, object: nil,
                                                            userInfo: ["sessionId": branch.id])
                        }
                    )
                    .transaction { $0.disablesAnimations = true }
                    .environmentObject(vm)
                    .environment(\.chatSearchHighlights, vm.chatSearch.highlights)
                }.minSize(width: 0, height: 0).margins(.all, 0)
                cell.applyContentConfiguration(config)
            }

            if let layout = viewController?.messageListLayout {
                let cvW = viewController?.collectionView.bounds.width ?? 390
                let key = itemContentKey(for: item, messages: messages)

                layout.setContentKey(key, at: indexPath.item)

                #if DEBUG
                if ScrollMetricsRecorder.shared.isEnabled {
                    let tag = Self.stableCellTag(for: item, messages: messages, messageIndex: messageIndex)
                    cell.metricsTag = tag
                    layout.setMetricsTag(tag, at: indexPath.item)
                }
                #endif

                let itemMsgId = Self.messageId(of: item)
                let isLiveCompactRow: Bool = itemMsgId.flatMap { id in
                    messageIndex[id].map { messages[$0] }
                }.map { $0.role == .systemInfo && $0.isCompactLoading } ?? false
                let isStreamingCell = isLiveCompactRow
                    || (itemMsgId.map { liveAssistantIds(in: messages, isProcessing: vm.isProcessing).contains($0) } ?? false)
                if isStreamingCell {
                    cell.contentKey = nil
                    layout.invalidateMemo(forKey: key)
                }
                cell.rendersNonEmptyText = {
                    guard case .assistantBlock(let mid, let bid) = item,
                          let i = messageIndex[mid], i < messages.count,
                          let block = messages[i].blocks.first(where: { $0.id == bid }),
                          block.kind == .text else { return false }
                    return !block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }()

                let memoKey = SelfSizingCell.renderQualifiedKey(key, for: cell)
                let memo = isStreamingCell ? nil : layout.measuredHeight(forKey: memoKey, width: cvW)
                if !isStreamingCell {
                    cell.contentKey = key
                }
                if let memo {
                    cell.seedMeasuredHeight(memo, width: cvW)
                } else if !isStreamingCell,
                          let seed = firstDisplaySeed(for: item, messages: messages, collectionWidth: cvW, maxWidth: width) {
                    cell.seedMeasuredHeight(seed, width: cvW)
                    layout.recordMeasuredHeight(forKey: memoKey, height: seed, boundsWidth: cvW)
                }
            }

            if let layout = viewController?.messageListLayout,
               layout.cachedHeight(at: indexPath.item) == nil,
               !layout.hasPrecalcHeight(at: indexPath.item) {
                let est = Self.estimateItemHeight(item, messages: messages,
                                                  width: viewController?.collectionView.bounds.width ?? 390)
                layout.setEstimatedHeight(est, at: indexPath.item)
            }
        }

        /// Exact cell height for a finished assistant text block that has not been measured yet, or nil.
        private func firstDisplaySeed(for item: MessageListItem, messages: [ChatMessage],
                                      collectionWidth: CGFloat, maxWidth: CGFloat) -> CGFloat? {
            guard case .assistantBlock(let msgId, let blockId) = item,
                  let msgIdx = messageIndex[msgId], msgIdx < messages.count,
                  let block = messages[msgIdx].blocks.first(where: { $0.id == blockId }),
                  case .text = block.kind,
                  block.content.count >= Self.firstSeedMinChars else { return nil }
            var textWidth = collectionWidth - 32
            if maxWidth > 0 { textWidth = min(textWidth, maxWidth) }
            #if DEBUG
            let seedStart = CACurrentMediaTime()
            #endif
            guard let height = SelectableMarkdownView.firstDisplayHeight(
                markdown: block.content,
                cachedContent: block.cachedMarkdown,
                cachedAttributedString: block.cachedAttributedString,
                messageId: msgId,
                blockId: blockId,
                width: textWidth) else { return nil }
            #if DEBUG
            if ScrollMetricsRecorder.shared.isEnabled {
                ScrollMetricsRecorder.shared.record(kind: "xseed", a: (CACurrentMediaTime() - seedStart) * 1000,
                    b: Double(height), note: "blk=\(blockId.uuidString.prefix(8)) len=\(block.content.count) w=\(Int(textWidth))")
            }
            #endif
            return height + 4
        }

        private static let firstSeedMinChars = 200

        private func getOrCreateBridge(for message: ChatMessage, in messages: [ChatMessage]) -> CellStateBridgeV2 {
            if let existing = cellBridges[message.id] { return existing }
            let bridge = CellStateBridgeV2()
            cellBridges[message.id] = bridge
            updateBridge(bridge, message: message, in: messages, isInitialBridgeSetup: true)
            bridgeSheetSubs[message.id] = bridge.$detailBlock
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] block in
                    guard let self else { return }
                    if let block {
                        let toolBlocks = message.blocks.filter { $0.toolStatus != nil }
                        self.sheetPresenter.sheetData = ToolSheetPresenter.SheetData(
                            id: block.id,
                            block: block,
                            toolBlocks: toolBlocks,
                            toolSnapshots: bridge.toolSnapshots,
                            browserPool: bridge.browserPool
                        )
                    }
                }
            return bridge
        }
}
