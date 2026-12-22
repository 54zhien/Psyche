//
//  MessageListV3Coordinator+Snapshot.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// [split seam] `Section` below means CollectionViewMessageListV3.
private typealias Section = CollectionViewMessageListV3.Section

extension CollectionViewMessageListV3.Coordinator {

        /// The actual `.psycheAttachmentSizeChanged` work, run at most once per runloop tick with every URL
        /// that arrived in that tick.
        private func handleAttachmentSizeChanged(coalescedUrls: [String]) {
            let alog = AppLogger(category: "AttachmentSize")
            guard let cv = self.viewController?.collectionView,
                  let layout = cv.collectionViewLayout as? MessageListLayout else {
                alog.warning("[AttachmentSize] infra missing")
                return
            }
            let visibleIPs = cv.indexPathsForVisibleItems.sorted()
            var cleared = 0
            for ip in visibleIPs {
                if let cell = cv.cellForItem(at: ip) as? SelfSizingCell {
                    let before = cell.frame.size.height
                    cell.clearCachedHeight()
                    layout.invalidateHeight(at: ip.item)
                    cleared += 1
                    alog.info("[AttachmentSize] clear idx=\(ip.item) frameH=\(String(format: "%.1f", before))")
                }
            }
            let totalItems = self.dataSource?.snapshot().itemIdentifiers.count ?? 0
            for idx in 0..<totalItems {
                layout.invalidateHeight(at: idx)
            }
            if let snapshot = self.dataSource?.snapshot() {
                var snap = snapshot
                snap.reconfigureItems(snapshot.itemIdentifiers)
                self.dataSource?.apply(snap, animatingDifferences: false)
            }
            DispatchQueue.main.async {
                for ip in cv.indexPathsForVisibleItems {
                    (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                }
                layout.invalidateLayout()
                if self.clampAfterSessionLoad {
                    self.scrollToLastItem()
                }
            }
            alog.info("[AttachmentSize] coalesced=\(coalescedUrls.count) urls=\(coalescedUrls.map { $0.suffix(40) }.joined(separator: ",")) cleared=\(cleared)/\(visibleIPs.count) totalInvalidated=\(totalItems) clamp=\(self.clampAfterSessionLoad)")
        }

        // MARK: - Snapshot
        /// `items` with every repeat of an identifier removed (first occurrence wins).
        static func uniqueItems(_ items: [MessageListItem], caller: String) -> [MessageListItem] {
            var seen = Set<MessageListItem>()
            seen.reserveCapacity(items.count)
            var dropped: [MessageListItem] = []
            let unique = items.filter { item in
                if seen.insert(item).inserted { return true }
                dropped.append(item)
                return false
            }
            guard !dropped.isEmpty else { return items }
            AppLogger(category: "SnapshotDiag").error("[SnapshotDiag] dropped \(dropped.count) duplicate item id(s) before apply (caller=\(caller)) first=\(dropped[0])")
            return unique
        }

        func applySnapshot(messages rawMessages: [ChatMessage], caller: String = "?") {
            guard let vm, !vm.isLoadingSession else { return }

            let messages = rawMessages.contains(where: { $0.isInternalBridge })
                ? rawMessages.filter { !$0.isInternalBridge }
                : rawMessages

            lastJumpedUserId = nil

            if attachmentSizeChangedSub == nil {
                attachmentSizeChangedSub = NotificationCenter.default.publisher(for: .psycheAttachmentSizeChanged)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        guard let self else { return }
                        self.pendingAttachmentSizeUrls.append((notification.object as? String) ?? "<nil>")
                        guard !self.attachmentSizeRefreshScheduled else { return }
                        self.attachmentSizeRefreshScheduled = true
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.attachmentSizeRefreshScheduled = false
                            let urls = self.pendingAttachmentSizeUrls
                            self.pendingAttachmentSizeUrls.removeAll()
                            self.handleAttachmentSizeChanged(coalescedUrls: urls)
                        }
                    }
            }

            if attachMountSub == nil {
                attachMountSub = NotificationCenter.default.publisher(for: .psycheUserAttachmentsMounted)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let alog = AppLogger(category: "AttachMount")
                        guard let self,
                              let msgId = notification.object as? UUID,
                              let cv = self.viewController?.collectionView,
                              let layout = self.viewController?.messageListLayout,
                              let ds = self.dataSource else { return }
                        let snapshot = ds.snapshot()
                        let item = MessageListItem.wholeMessage(msgId)
                        guard let idx = snapshot.itemIdentifiers.firstIndex(of: item) else {
                            alog.info("[AttachMount] msg=\(msgId.uuidString.prefix(8)) not in snapshot — nothing to invalidate")
                            return
                        }
                        let ip = IndexPath(item: idx, section: 0)
                        (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                        layout.invalidateHeight(at: idx)
                        var snap = snapshot
                        snap.reconfigureItems([item])
                        ds.apply(snap, animatingDifferences: false)
                        layout.invalidateLayout()
                        alog.info("[AttachMount] msg=\(msgId.uuidString.prefix(8)) idx=\(idx) invalidated + reconfigured")
                    }
            }

            if botHandoffToggleSub == nil {
                botHandoffToggleSub = NotificationCenter.default.publisher(for: .botHandoffDisclosureToggled)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let hlog = AppLogger(category: "BotHandoffCard")
                        guard let self,
                              let msgId = notification.object as? UUID,
                              let cv = self.viewController?.collectionView,
                              let layout = self.viewController?.messageListLayout,
                              let ds = self.dataSource else { return }
                        let snapshot = ds.snapshot()
                        let item = MessageListItem.wholeMessage(msgId)
                        guard let idx = snapshot.itemIdentifiers.firstIndex(of: item) else {
                            hlog.info("[BotHandoffCard] msg=\(msgId.uuidString.prefix(8)) not in snapshot — nothing to invalidate")
                            return
                        }
                        let ip = IndexPath(item: idx, section: 0)
                        (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                        layout.invalidateHeight(at: idx)
                        var snap = snapshot
                        snap.reconfigureItems([item])
                        ds.apply(snap, animatingDifferences: false)
                        layout.invalidateLayout()
                        hlog.info("[BotHandoffCard] msg=\(msgId.uuidString.prefix(8)) idx=\(idx) invalidated + reconfigured")
                    }
            }

            if thinkingToggleSub == nil {
                thinkingToggleSub = NotificationCenter.default.publisher(for: .thinkingBlockToggled)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let tlog = AppLogger(category: "ThinkingCollapse")
                        guard let self else {
                            tlog.warning("[ThinkingCollapse] sink fired but self gone")
                            return
                        }
                        guard let blockId = notification.object as? UUID else {
                            tlog.warning("[ThinkingCollapse] notif object not UUID: \(String(describing: notification.object))")
                            return
                        }
                        guard let cv = self.viewController?.collectionView,
                              let layout = cv.collectionViewLayout as? MessageListLayout,
                              let snapshot = self.dataSource?.snapshot() else {
                            tlog.warning("[ThinkingCollapse] block=\(blockId.uuidString.prefix(8)) infra missing: cv=\(self.viewController?.collectionView != nil) ds=\(self.dataSource != nil)")
                            return
                        }
                        var matched = false
                        let anchorTop = notification.userInfo?[ToggleAnchorMath.anchorTopKey] as? Bool == true
                        for (i, item) in snapshot.itemIdentifiers.enumerated() {
                            if case .assistantBlock(_, let bid) = item, bid == blockId {
                                matched = true
                                if anchorTop {
                                    let request = notification.userInfo?[ToggleAnchorMath.toggleRequestKey] as? ToggleRequest
                                    self.remeasureKeepingTop(item: item, index: i, blockId: blockId, request: request)
                                    break
                                }
                                let beforeLayout = layout.cachedHeight(at: i)
                                let beforePrecalc = layout.precalcHeight(at: i)
                                let ip = IndexPath(item: i, section: 0)
                                let cellOpt = cv.cellForItem(at: ip) as? SelfSizingCell
                                let frameH = cellOpt?.frame.size.height ?? -1
                                if let cell = cellOpt {
                                    cell.clearCachedHeight()
                                }
                                layout.invalidateHeight(at: i)
                                var snap = snapshot
                                snap.reconfigureItems([item])
                                self.dataSource?.apply(snap, animatingDifferences: false)
                                layout.invalidateLayout()
                                tlog.info("[ThinkingCollapse] HIT block=\(blockId.uuidString.prefix(8)) idx=\(i) cellFound=\(cellOpt != nil) frameH=\(String(format: "%.1f", frameH)) beforeLayout=\(beforeLayout.map { String(format: "%.1f", $0) } ?? "nil") beforePrecalc=\(beforePrecalc.map { String(format: "%.1f", $0) } ?? "nil")")
                                DispatchQueue.main.async { [weak cv, weak layout] in
                                    let cv = cv
                                    let layout = layout
                                    let after = cv?.cellForItem(at: ip)?.frame.size.height ?? -1
                                    let afterLayout = layout?.cachedHeight(at: i)
                                    tlog.info("[ThinkingCollapse] POST block=\(blockId.uuidString.prefix(8)) idx=\(i) frameH=\(String(format: "%.1f", after)) layoutCache=\(afterLayout.map { String(format: "%.1f", $0) } ?? "nil") delta=\(String(format: "%.1f", after - frameH))")
                                }
                                break
                            }
                        }
                        if !matched {
                            tlog.warning("[ThinkingCollapse] MISS block=\(blockId.uuidString.prefix(8)) not in snapshot (items=\(snapshot.itemIdentifiers.count))")
                        }
                    }
            }

            if toolGroupToggleSub == nil {
                toolGroupToggleSub = NotificationCenter.default.publisher(for: .toolGroupToggled)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        guard let self, let firstBlockId = notification.object as? UUID else { return }
                        self.toggleToolGroup(firstBlockId: firstBlockId)
                    }
            }

            if toolFoldSessionId != vm.sessionId {
                toolFoldSessionId = vm.sessionId
                expandedToolGroups.removeAll()
                presentedToolGroupKeys.removeAll()
            }
            let toolFolds = planToolFolds(messages: messages)
            let previousFoldRuns = toolFoldRunByFirstBlock
            toolFoldRunsByMessage = toolFolds.runs
            toolFoldRunByFirstBlock = Dictionary(
                toolFolds.runs.values.flatMap { $0 }.map { ($0.firstBlockId, $0) },
                uniquingKeysWith: { first, _ in first })
            changedToolGroupItems = toolFoldRunByFirstBlock.compactMap { first, run in
                guard let old = previousFoldRuns[first], old != run else { return nil }
                return MessageListItem.toolGroup(run.messageId, first)
            }
            presentedToolGroupKeys.formUnion(toolFoldRunByFirstBlock.values.map(\.key))
            toolFoldDeferred = toolFolds.deferred
            #if DEBUG
            let foldsAdded = Set(toolFoldRunByFirstBlock.keys).subtracting(previousFoldRuns.keys).count
            let foldsRemoved = Set(previousFoldRuns.keys).subtracting(toolFoldRunByFirstBlock.keys).count
            #endif

            messageIndex.removeAll(keepingCapacity: true)
            for (i, msg) in messages.enumerated() {
                messageIndex[msg.id] = i
            }

            let currentIds = Set(messages.map(\.id))
            let removedIds = Set(cellBridges.keys).subtracting(currentIds)
            for id in removedIds { bridgeSheetSubs.removeValue(forKey: id) }
            cellBridges = cellBridges.filter { currentIds.contains($0.key) }
            lastFooterShapeByMessage = lastFooterShapeByMessage.filter { currentIds.contains($0.key) }

            var newItems: [MessageListItem] = []
            let orphanTailUserId: UUID? = {
                guard vm.canResume, !vm.isProcessing,
                      let last = messages.last, last.role == .user else { return nil }
                return last.id
            }()
            var lastSpeakerWasUser = true
            let lastAssistantId = messages.last(where: { $0.role == .assistant })?.id
            for message in messages {
                switch message.role {
                case .user, .compactDivider, .systemInfo:
                    newItems.append(.wholeMessage(message.id))
                    if message.id == orphanTailUserId {
                        newItems.append(.assistantFooter(message.id))
                    }
                    if message.role == .user, message.agentCallback == nil {
                        lastSpeakerWasUser = true
                    }
                case .assistant:
                    if lastSpeakerWasUser {
                        newItems.append(.assistantHeader(message.id))
                    }
                    lastSpeakerWasUser = false
                    let runs = toolFolds.runs[message.id] ?? []
                    var nextRun = 0
                    var bi = 0
                    let blocks = message.blocks
                    while bi < blocks.count {
                        if nextRun < runs.count, runs[nextRun].firstBlockId == blocks[bi].id {
                            let run = runs[nextRun]
                            nextRun += 1
                            newItems.append(.toolGroup(message.id, run.firstBlockId))
                            if expandedToolGroups.contains(run.key) {
                                newItems.append(contentsOf: run.memberIds.map { .assistantBlock(message.id, $0) })
                            }
                            bi += run.memberIds.count
                            continue
                        }
                        if case .member = UserAskNotSentStore.shared.role(blocks[bi].id) {
                            bi += 1
                            continue
                        }
                        newItems.append(.assistantBlock(message.id, blocks[bi].id))
                        bi += 1
                    }
                    let isLastAssistant = (message.id == lastAssistantId)
                    let needsFooter = isLastAssistant
                        || message.error != nil
                        || (cellBridges[message.id]?.showUsage == true)
                        || isReplyActionCandidate(message, vm: vm)
                    if needsFooter {
                        newItems.append(.assistantFooter(message.id))
                    }
                }
            }

            newItems = Self.uniqueItems(newItems, caller: caller)

            if let layout = viewController?.messageListLayout {
                #if DEBUG
                if ScrollMetricsRecorder.shared.isEnabled, let cv = viewController?.collectionView {
                    let oldSet = Set(previousSnapshotIds), newSet = Set(newItems)
                    ScrollMetricsRecorder.shared.record(kind: "snap",
                        a: Double(previousSnapshotIds.count), b: Double(newItems.count),
                        pos: scrollStateTag(cv), offset: Double(cv.contentOffset.y),
                        note: "caller=\(caller) rm=\(oldSet.subtracting(newSet).count) ins=\(newSet.subtracting(oldSet).count) foldNew=\(foldsAdded) foldGone=\(foldsRemoved) foldDeferred=\(toolFolds.deferred) csH=\(Int(cv.contentSize.height))")
                }
                #endif
                layout.updateCacheForSnapshot(oldIds: previousSnapshotIds, newIds: newItems)

                for message in messages where message.role == .assistant {
                    let count = message.blocks.count
                    let previous = lastBlockCountByMessage[message.id]
                    lastBlockCountByMessage[message.id] = count
                    guard previous == 0, count >= 1,
                          let footerIdx = newItems.firstIndex(of: .assistantFooter(message.id))
                    else { continue }
                    layout.invalidateHeight(at: footerIdx)
                    if let cv = viewController?.collectionView {
                        let fip = IndexPath(item: footerIdx, section: 0)
                        (cv.cellForItem(at: fip) as? SelfSizingCell)?.clearCachedHeight()
                    }
                    AppLogger(category: "BottomGapDiag").info(
                        "[BottomGapDiag][footer-collapse] msg=\(message.id.uuidString.prefix(8)) "
                        + "blocks 0→\(count) footerIdx=\(footerIdx) — invalidated (typing indicator just unmounted)")

                    if let bridge = cellBridges[message.id] {
                        updateBridge(bridge, message: message, in: messages)
                    }

                    let mid = message.id
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let ds = self.dataSource else { return }
                        self.invalidateFooterHeightCaches(messageId: mid)
                        var snap = ds.snapshot()
                        let footerItem = MessageListItem.assistantFooter(mid)
                        guard snap.itemIdentifiers.contains(footerItem) else { return }
                        snap.reconfigureItems([footerItem])
                        ds.apply(snap, animatingDifferences: false)
                        AppLogger(category: "BottomGapDiag").info(
                            "[BottomGapDiag][footer-reconfig] msg=\(mid.uuidString.prefix(8)) "
                            + "— caches cleared + cell reconfigured, footer must re-measure now")
                    }
                }
                let liveIds = Set(messages.map(\.id))
                lastBlockCountByMessage = lastBlockCountByMessage.filter { liveIds.contains($0.key) }

                streamGeneration &+= 1

                let cvWidth = viewController?.collectionView.bounds.width ?? 390
                heightCacheHits = 0
                heightCacheMisses = 0
                heightMeasureSeconds = 0
                let growingIds = Self.liveAssistantMessageIds(messages: messages, isProcessing: vm.isProcessing)
                layout.resetTurnSpacingAfterIndices()
                for (i, item) in newItems.enumerated() {
                    let contentKey = itemContentKey(for: item, messages: messages)
                    layout.setContentKey(contentKey, at: i)
                    let stableKey = stableHeightKey(for: item, messages: messages)
                    if let stableKey { layout.setStableHeightKey(stableKey, forContentKey: contentKey) }

                    var footerProminent = false
                    var footerShowsReplyActions = false
                    if case .assistantFooter(let footerMsgId) = item {
                        let footerMsg = messageIndex[footerMsgId].flatMap {
                            $0 < messages.count ? messages[$0] : nil
                        }
                        footerProminent = isFooterProminent(footerMsgId, footerMessage: footerMsg,
                                                            messages: messages, vm: vm)
                        layout.setFooterHug(!footerProminent, at: i)
                        if let footerMsg {
                            footerShowsReplyActions = !growingIds.contains(footerMsgId)
                                && isReplyActionCandidate(footerMsg, vm: vm)
                            if footerShowsReplyActions, i + 1 < newItems.count,
                               case .wholeMessage(let nextId) = newItems[i + 1],
                               let nextIndex = messageIndex[nextId],
                               messages[nextIndex].role == .user,
                               messages[nextIndex].agentCallback == nil,
                               !messages[nextIndex].isQueued {
                                layout.insertTurnSpacingAfter(i)
                            }
                        }
                    }

                    guard layout.cachedHeight(at: i) == nil else { continue }

                    let isGrowing = Self.messageId(of: item).map { growingIds.contains($0) } ?? false
                    if isGrowing { layout.clearPrecalcHeight(at: i) }

                    if !isGrowing, let memo = layout.measuredHeight(forKey: contentKey, width: cvWidth) {
                        layout.setPrecalcHeight(memo, at: i)
                        continue
                    }
                    if !isGrowing, let stableKey, let remembered = CrossLoadHeightMemo.shared.height(for: stableKey, width: cvWidth) {
                        layout.setPrecalcHeight(remembered, at: i)
                        continue
                    }

                    switch item {
                    case .assistantHeader:
                        layout.setEstimatedHeight(layout.headerEstimate(width: cvWidth), at: i)

                    case .assistantFooter:
                        let baselineHeight: CGFloat = footerProminent ? 48 : 4
                        let footerEstimate = footerShowsReplyActions
                            ? BridgedAssistantFooterV3.replyActionsHeight + (footerProminent ? baselineHeight : 0)
                            : baselineHeight
                        layout.setEstimatedHeight(footerEstimate, at: i)
                        #if DEBUG
                        AppLogger(category: "BottomGapDiag").info(
                            "[BottomGapDiag][footer] idx=\(i) seeded=\(footerEstimate) "
                            + "prominent=\(footerProminent) isProcessing=\(vm.isProcessing) "
                            + "cached=\(layout.cachedHeight(at: i).map { String(format: "%.1f", $0) } ?? "-") "
                            + "precalc=\(layout.precalcHeight(at: i).map { String(format: "%.1f", $0) } ?? "-")")
                        #endif

                    case .assistantBlock(let msgId, let blockId):
                        guard let msgIdx = messageIndex[msgId], msgIdx < messages.count else { continue }
                        let msg = messages[msgIdx]
                        guard let block = msg.blocks.first(where: { $0.id == blockId }) else { continue }

                        switch block.kind {
                        case .text:
                            if !isGrowing, let attrStr = block.cachedAttributedString {
                                let textWidth = max(cvWidth - 32, 100)
                                let key = HeightCacheKey(
                                    content: block.content,
                                    width: textWidth,
                                    fontSize: FontSettings.shared.scaledMessage(16.5)
                                )
                                let cacheable = !attrStr.containsAttachments(
                                    in: NSRange(location: 0, length: attrStr.length))
                                let height: CGFloat
                                if cacheable, let cached = attrStringHeightCache[key] {
                                    height = cached
                                    heightCacheHits += 1
                                } else {
                                    let t0 = CFAbsoluteTimeGetCurrent()
                                    height = Self.measureAttributedStringHeight(attrStr, width: textWidth)
                                    heightMeasureSeconds += CFAbsoluteTimeGetCurrent() - t0
                                    if cacheable { attrStringHeightCache[key] = height }
                                    heightCacheMisses += 1
                                }
                                layout.setPrecalcHeight(height + 4, at: i)
                                #if DEBUG
                                if ScrollMetricsRecorder.shared.isEnabled {
                                    let c = block.content
                                    let feats = "code=\(c.contains("```") ? 1 : 0)|tbl=\(c.contains("|") ? 1 : 0)|list=\(c.range(of: #"(?m)^\s*[-*+] "#, options: .regularExpression) != nil ? 1 : 0)|head=\(c.range(of: #"(?m)^#{1,6} "#, options: .regularExpression) != nil ? 1 : 0)|icode=\(c.contains("`") ? 1 : 0)|bold=\(c.contains("**") ? 1 : 0)|nl=\(c.filter { $0 == "\n" }.count)|n=\(c.count)"
                                    ScrollMetricsRecorder.shared.record(
                                        kind: "seed", idx: i, a: height + 4,
                                        key: contentKey, src: "tv", note: feats,
                                        tag: Self.stableCellTag(for: item, messages: messages, messageIndex: messageIndex))
                                }
                                #endif
                            } else if block.content.isEmpty {
                                layout.setEstimatedHeight(0, at: i)
                            } else {
                                let est = Self.estimateItemHeight(item, messages: messages, width: cvWidth)
                                layout.setEstimatedHeight(est, at: i)
                            }
                        case .thinking:
                            let est = Self.estimateItemHeight(item, messages: messages, width: cvWidth)
                            layout.setEstimatedHeight(est, at: i)
                        case .readImageTool:
                            layout.setEstimatedHeight(36, at: i)
                        case .info:
                            let infoLines = max(1, block.content.components(separatedBy: "\n").count)
                            layout.setEstimatedHeight(CGFloat(20 + infoLines * 16), at: i)
                        case .userAskTool, .delegateTool:
                            layout.setEstimatedHeight(
                                Self.estimateItemHeight(item, messages: messages, width: cvWidth), at: i)
                        default:
                            layout.setEstimatedHeight(36, at: i)
                        }

                    case .toolGroup:
                        layout.setEstimatedHeight(ToolGroupRowView.rowHeight, at: i)

                    case .wholeMessage(let msgId):
                        if let msg = messages.first(where: { $0.id == msgId }),
                           msg.role == .user {
                            let effWidth = maxContentWidth > 0 ? min(cvWidth, maxContentWidth) : cvWidth
                            let h = Self.measureUserBubbleHeight(for: msg, cvWidth: effWidth,
                                                                 cache: &userBubbleHeightCache)
                            if let h {
                                layout.setPrecalcHeight(h, at: i)
                                #if DEBUG
                                if ScrollMetricsRecorder.shared.isEnabled {
                                    let c = msg.content
                                    let cjk = c.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
                                    let feats = "cjk=\(cjk ? 1 : 0)|nl=\(c.filter { $0 == "\n" }.count)|n=\(c.count)|att=\(msg.attachments.count)|inAtt=\(msg.inputAttachments.count)|tag=\(c.contains("<user-attached-files>") ? 1 : 0)"
                                    ScrollMetricsRecorder.shared.record(
                                        kind: "seed", idx: i, a: h,
                                        key: Self.contentKey(for: item, messages: messages, messageIndex: messageIndex),
                                        src: "bubble", note: feats,
                                        tag: Self.stableCellTag(for: item, messages: messages, messageIndex: messageIndex))
                                }
                                #endif
                            } else {
                                layout.setEstimatedHeight(
                                    Self.estimateItemHeight(item, messages: messages, width: cvWidth), at: i)
                            }
                        } else {
                            let est = Self.estimateItemHeight(item, messages: messages, width: cvWidth)
                            layout.setEstimatedHeight(est, at: i)
                        }
                    }
                }

                #if DEBUG
                let measured = heightCacheHits + heightCacheMisses
                if measured > 0 {
                    let ms = heightMeasureSeconds * 1000
                    let rate = Int((Double(heightCacheHits) / Double(measured)) * 100)
                    heightCacheLogger.debug(
                        "caller=\(caller) items=\(measured) hits=\(heightCacheHits) "
                        + "misses=\(heightCacheMisses) hitRate=\(rate)% "
                        + "measured=\(String(format: "%.1f", ms))ms "
                        + "cacheSize=\(attrStringHeightCache.count)")
                }
                #endif
            }

            itemToIndex.removeAll(keepingCapacity: true)
            for (i, item) in newItems.enumerated() {
                itemToIndex[item] = i
            }

            if vm.isProcessing {
                let streamingIds = Array(Self.liveAssistantMessageIds(messages: messages,
                                                                     isProcessing: true))
                var ranges: [Range<Int>] = []
                for id in streamingIds {
                    guard let start = newItems.firstIndex(where: {
                        $0 == .assistantHeader(id) || Self.item($0, belongsTo: id)
                    }) else { continue }
                    var end = start + 1
                    while end < newItems.count, Self.item(newItems[end], belongsTo: id) {
                        end += 1
                    }
                    ranges.append(start..<end)
                }

                for msg in messages where msg.role == .systemInfo && msg.isCompactLoading {
                    if let idx = newItems.firstIndex(of: .wholeMessage(msg.id)) {
                        ranges.append(idx..<(idx + 1))
                    }
                }
                ranges.sort { $0.lowerBound < $1.lowerBound }
                viewController?.messageListLayout?.streamingCellRanges = ranges
            } else {
                viewController?.messageListLayout?.streamingCellRanges = []
            }
            viewController?.messageListLayout?.isAutoScrollPinning = (scrollMode == .autoScrolling)
            let oldCount = previousSnapshotIds.count
            snapshotMessages = messages
            if newItems == previousSnapshotIds {
                if !changedToolGroupItems.isEmpty, let ds = dataSource {
                    var snap = ds.snapshot()
                    snap.reconfigureItems(changedToolGroupItems.filter { snap.indexOfItem($0) != nil })
                    changedToolGroupItems = []
                    ds.apply(snap, animatingDifferences: false)
                }
                AppLogger(category: "SnapshotDiag").info("[SnapshotDiag] SKIP caller=\(caller) items unchanged (count=\(newItems.count)) — no re-apply")
                if caller.hasPrefix("flushPending") || caller.hasPrefix("suspend-resume")
                    || caller == "bind3-sessionLoad" {
                    remeasureVisibleCells(reason: "skip-after-defer(\(caller))")
                }
                return
            }
            let oldSet = Set(previousSnapshotIds)
            let inserted = newItems.filter { !oldSet.contains($0) }
            previousSnapshotIds = newItems

            // Per-block dump of the last assistant message. `debug` rather than
            // `info` for two reasons: it fired on every apply (1,503 times on
            // 2026-08-11, most of them several lines each), and `tail` puts RAW
            // message content — shell commands, tool output, anything the user
            // or a tool produced — into a log file that gets exported.
            //
            // `AppLogger.debug` is `#if DEBUG` internally AND takes an
            // @autoclosure, so in Release neither the log nor the string
            // interpolation that builds it exists.
            let snapLog = AppLogger(category: "SnapshotDiag")
            let blockItems = newItems.filter { if case .assistantBlock = $0 { return true }; return false }
            if let lastAssistant = messages.last(where: { $0.role == .assistant }) {
                snapLog.debug("[SnapshotDiag] caller=\(caller) totalItems=\(newItems.count) blockItems=\(blockItems.count) lastAssistantBlocks=\(lastAssistant.blocks.count) msgCount=\(messages.count)")
                for (i, block) in lastAssistant.blocks.enumerated() {
                    let contentLen = block.content.count
                    let tail = String(block.content.suffix(20))
                    snapLog.debug("[SnapshotDiag]   block[\(i)] kind=\(block.kind) id=\(block.id.uuidString.prefix(8)) contentLen=\(contentLen) tail=\"\(tail)\"")
                }
            }

            var snapshot = NSDiffableDataSourceSnapshot<Section, MessageListItem>()
            snapshot.appendSections([.main])
            snapshot.appendItems(newItems, toSection: .main)
            let regroupedRows = changedToolGroupItems.filter { oldSet.contains($0) && snapshot.indexOfItem($0) != nil }
            if !regroupedRows.isEmpty { snapshot.reconfigureItems(regroupedRows) }
            changedToolGroupItems = []
            let snapshotLayout = viewController?.messageListLayout
            snapshotLayout?.suppressContentOffsetAdjustment = true
            isFlushing = true
            cellConfigCount = 0
            if let cv = viewController?.collectionView as? NoAnimationCollectionView,
               let responder = cv.trackedTextResponder, responder.isFirstResponder {
                AppLogger(category: "Responder").info("[Responder] pre-apply endEditing (caller=\(caller))")
                cv.endEditing(true)
            }
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = true
            dataSource.apply(snapshot, animatingDifferences: false)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = false
            if !inserted.isEmpty {
                let sid = vm.sessionId?.prefix(8) ?? "nil"
                let appState = UIApplication.shared.applicationState == .active ? "fg" : "bg"
                let suspended = vm.streamingUIUpdatesSuspended
                let processing = vm.isProcessing
                for item in inserted {
                    if case .assistantBlock(let msgId, let blockId) = item,
                       let msgIdx = messageIndex[msgId],
                       msgIdx < messages.count,
                       let block = messages[msgIdx].blocks.first(where: { $0.id == blockId }),
                       block.toolUseId != nil {
                        let toolName: String = switch block.kind {
                        case .shellTool: "shell_execute"
                        case .fileReadTool: "file_read"
                        case .fileWriteTool: "file_write"
                        case .fileEditTool: "file_edit"
                        case .browserTool: "browser_use"
                        case .readImageTool: "read_image"
                        case .memoryTool: "memory"
                        case .delegateTool: SubAgentDefinition.toolName
                        case .userAskTool: UserAskTool.name
                        default: "unknown"
                        }
                        AppLogger(category: "ToolLC").verbose("[ToolLifecycle] RENDERED_CHATUI toolId=\(block.toolUseId?.prefix(20) ?? "nil") tool=\(toolName) sid=\(sid) appState=\(appState) suspended=\(suspended) isProcessing=\(processing) caller=\(caller)")
                    }
                }
            }
            viewController?.collectionView.setNeedsLayout()

            if let cv = viewController?.collectionView {
                if !inserted.isEmpty, let layout = snapshotLayout {
                    for item in inserted {
                        if let idx = newItems.firstIndex(of: item) {
                            layout.invalidateHeight(at: idx)
                        }
                    }
                }

                var footerDirtyMessageIds = Set<UUID>()
                for item in inserted {
                    if case .assistantBlock(let msgId, _) = item {
                        footerDirtyMessageIds.insert(msgId)
                    }
                }
                for msgId in footerDirtyMessageIds {
                    invalidateFooterHeightCaches(messageId: msgId)
                }

                cv.layoutIfNeeded()
                snapshotLayout?.suppressContentOffsetAdjustment = false
                isFlushing = false
                if scrollMode == .autoScrolling && newItems.count >= oldCount {
                    absorbPendingComposerShrink(caller: "snapshot")
                }
                let rawMaxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
                let maxOff = max(0, rawMaxOff)
                if newItems.count < oldCount && cv.contentOffset.y > maxOff {
                    cv.setContentOffset(CGPoint(x: 0, y: maxOff), animated: false)
                    applySubViewportCompensation(caller: "snapshot-shrink", forceRelax: true)
                } else if scrollMode == .autoScrolling && maxOff > 0 {
                    cv.contentOffset.y = maxOff
                    scheduleCoalescedScroll()
                } else {
                    applySubViewportCompensation(caller: "snapshot-subVP")
                }
                if let vm = self.vm {
                    let nb = isNearBottom()
                    if vm.isNearBottom != nb {
                        vm.isNearBottom = nb
                    }
                }
                syncScrollFlags()
            } else {
                snapshotLayout?.suppressContentOffsetAdjustment = false
                isFlushing = false
            }
        }
}
