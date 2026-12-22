//
//  MessageListV3Coordinator+ToolFolding.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        /// One folded run of tool calls in the current snapshot.
        struct ToolFoldRun: Equatable {
            let messageId: UUID
            /// Expanded-state key: the first member's provider `toolUseId`, which survives a session reload (block
            /// ids are regenerated on every load); the block id when there is none.
            let key: String
            let firstBlockId: UUID
            let memberIds: [UUID]
            let group: ToolFoldPlanner.Group
            /// Summed execution time of the folded tool calls; nil when none of them recorded one.
            let duration: TimeInterval?
        }
        // MARK: - Tool call folding [T-fold-consecutive-tools]

        /// The runs of tool calls to fold in `messages` right now (see `ToolFoldPlanner` for the rule).
        func planToolFolds(messages: [ChatMessage])
            -> (runs: [UUID: [ToolFoldRun]], deferred: Bool) {
            guard ToolFoldPlanner.isEnabled, let vm else { return ([:], false) }
            let browsing = scrollMode == .userBrowsing
            let runningId = vm.toolFoldRunningMessageId
            var runsByMessage: [UUID: [ToolFoldRun]] = [:]
            var deferred = false
            var shownRows: Set<MessageListItem>?
            func isShownUnfolded(_ messageId: UUID, _ blockId: UUID) -> Bool {
                if shownRows == nil { shownRows = Set(previousSnapshotIds) }
                return shownRows?.contains(.assistantBlock(messageId, blockId)) ?? false
            }
            for message in messages where message.role == .assistant {
                let isRunning = message.id == runningId
                let horizon = ToolFoldPlanner.foldHorizon(for: message, runningMessageId: runningId,
                                                          separators: vm.toolFoldSeparators)
                guard horizon > 0 else { continue }
                let folded = ToolFoldPlanner.foldedRuns(in: Array(message.blocks.prefix(horizon)))
                guard !folded.isEmpty else { continue }
                var runs: [ToolFoldRun] = []
                for run in folded {
                    if ToolFoldPlanner.holdsBack(browsing: browsing,
                                                 alreadyFolded: presentedToolGroupKeys.contains(run.key),
                                                 inRunningMessage: isRunning,
                                                 shownAsRows: { isShownUnfolded(message.id, run.firstBlockId) }) {
                        deferred = true
                        continue
                    }
                    runs.append(ToolFoldRun(messageId: message.id, key: run.key, firstBlockId: run.firstBlockId,
                                            memberIds: run.memberIds, group: run.group,
                                            duration: run.duration))
                }
                if !runs.isEmpty { runsByMessage[message.id] = runs }
            }
            return (runsByMessage, deferred)
        }

        #if DEBUG
        /// Scroll state for diagnostics events: mode, finger down (trk), decelerating (dec).
        func scrollStateTag(_ cv: UICollectionView) -> String {
            (scrollMode == .autoScrolling ? "auto" : "browse")
                + (cv.isTracking ? "+trk" : "") + (cv.isDecelerating ? "+dec" : "")
        }
        #endif

        /// Re-apply the snapshot if the fold plan no longer matches the list.
        func resnapshotIfToolFoldsChanged(caller: String) {
            guard let vm, !vm.isLoadingSession else { return }
            let messages = vm.messages.filter { !$0.isInternalBridge }
            let planned = planToolFolds(messages: messages)
            #if DEBUG
            if ScrollMetricsRecorder.shared.isEnabled, let cv = viewController?.collectionView {
                let outcome = planned.runs == toolFoldRunsByMessage ? "unchanged"
                    : (vm.streamingUIUpdatesSuspended ? "pending" : "apply")
                ScrollMetricsRecorder.shared.record(kind: "fold",
                    a: Double(toolFoldRunsByMessage.values.reduce(0) { $0 + $1.count }),
                    b: Double(planned.runs.values.reduce(0) { $0 + $1.count }),
                    pos: scrollStateTag(cv), offset: Double(cv.contentOffset.y),
                    note: "caller=\(caller) outcome=\(outcome) deferred=\(planned.deferred)")
            }
            #endif
            guard planned.runs != toolFoldRunsByMessage else {
                toolFoldDeferred = planned.deferred
                return
            }
            if vm.streamingUIUpdatesSuspended {
                hasPendingSnapshot = true
                return
            }
            AppLogger(category: "ToolFold").info("[ToolFold] re-plan caller=\(caller) runs=\(toolFoldRunByFirstBlock.count)→\(planned.runs.values.reduce(0) { $0 + $1.count })")
            applySnapshot(messages: vm.messages, caller: caller)
        }

        /// Open or close one folded run, keeping its row where it is on screen.
        func toggleToolGroup(firstBlockId: UUID) {
            let log = AppLogger(category: "ToolFold")
            guard let vm, let run = toolFoldRunByFirstBlock[firstBlockId],
                  let cv = viewController?.collectionView,
                  let layout = viewController?.messageListLayout,
                  let ds = dataSource else {
                log.warning("[ToolFold] toggle MISS group=\(firstBlockId.uuidString.prefix(8))")
                return
            }
            let item = MessageListItem.toolGroup(run.messageId, firstBlockId)
            guard let oldIdx = ds.snapshot().indexOfItem(item) else {
                log.warning("[ToolFold] toggle MISS group=\(firstBlockId.uuidString.prefix(8)) not in snapshot")
                return
            }
            let oldIp = IndexPath(item: oldIdx, section: 0)
            let anchorY = (cv.layoutAttributesForItem(at: oldIp)?.frame.minY ?? cv.contentOffset.y) - cv.contentOffset.y

            let expanding = !expandedToolGroups.contains(run.key)
            if expanding {
                expandedToolGroups.insert(run.key)
            } else {
                expandedToolGroups.remove(run.key)
            }
            scrollMode = .userBrowsing

            applySnapshot(messages: vm.messages, caller: "toolGroupToggle")

            guard let idx = ds.snapshot().indexOfItem(item) else { return }
            let ip = IndexPath(item: idx, section: 0)
            (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
            layout.invalidateHeight(at: idx)
            var snap = ds.snapshot()
            snap.reconfigureItems([item])
            ds.apply(snap, animatingDifferences: false)
            layout.invalidateLayout()
            cv.layoutIfNeeded()

            if let newMinY = cv.layoutAttributesForItem(at: ip)?.frame.minY {
                let minOff = -cv.adjustedContentInset.top
                let maxOff = max(minOff, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
                let target = min(max(newMinY - anchorY, minOff), maxOff)
                if abs(target - cv.contentOffset.y) > 0.5 {
                    cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: target), animated: false)
                }
            }
            if isNearBottom() { scrollMode = .autoScrolling }
            log.info("[ToolFold] toggle group=\(firstBlockId.uuidString.prefix(8)) expanded=\(expanding) members=\(run.memberIds.count) idx=\(oldIdx)→\(idx) anchorY=\(String(format: "%.1f", anchorY))")
        }

        /// A cell the user tapped open or shut (an answered user_ask card) changes height in place: its top
        /// stays where it was on screen and only its bottom moves.
        func remeasureKeepingTop(item: MessageListItem, index i: Int, blockId: UUID,
                                         request: ToggleRequest? = nil) {
            guard let cv = viewController?.collectionView,
                  let layout = cv.collectionViewLayout as? MessageListLayout,
                  let ds = dataSource else {
                request?.run()
                return
            }
            let log = AppLogger(category: "ThinkingCollapse")
            let ip = IndexPath(item: i, section: 0)
            let oldFrame = cv.layoutAttributesForItem(at: ip)?.frame
            let anchorY = (oldFrame?.minY ?? cv.contentOffset.y) - cv.contentOffset.y
            let oldHeight = oldFrame?.height ?? 0
            let duration = ToggleAnchorMath.animationDuration(reduceMotion: UIAccessibility.isReduceMotionEnabled)

            scrollMode = .userBrowsing
            layout.topAnchoredIndex = i
            var newFrame: CGRect?
            var reveal: CGFloat = 0

            let changes = {
                if let cell = cv.cellForItem(at: ip) as? SelfSizingCell,
                   let attrs = layout.layoutAttributesForItem(at: ip)?.copy() as? UICollectionViewLayoutAttributes {
                    withAnimation(duration.map { .easeOut(duration: $0) }) {
                        _ = request?.run()
                        layout.invalidateHeight(at: i)
                        self.configureCell(cell, item: item, indexPath: ip)
                    }
                    cell.contentView.setNeedsLayout()
                    cell.contentView.layoutIfNeeded()
                    cell.clearCachedHeight()
                    let fitted = cell.preferredLayoutAttributesFitting(attrs)
                    layout.setMeasuredHeight(fitted.size.height, at: i)
                } else {
                    _ = request?.run()
                    (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                    layout.invalidateHeight(at: i)
                    var snap = ds.snapshot()
                    snap.reconfigureItems([item])
                    ds.apply(snap, animatingDifferences: false)
                }
                layout.invalidateLayout()
                (cv as? NoAnimationCollectionView)?.animatesNextLayoutPass = duration != nil
                cv.layoutIfNeeded()
                (cv as? NoAnimationCollectionView)?.animatesNextLayoutPass = false

                guard let frame = cv.layoutAttributesForItem(at: ip)?.frame else { return }
                newFrame = frame
                let minOff = -cv.adjustedContentInset.top
                let maxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
                var target = ToggleAnchorMath.anchoredOffset(newMinY: frame.minY, anchorY: anchorY,
                                                             minOffset: minOff, maxOffset: maxOff)
                if frame.height > oldHeight + 0.5 {
                    let visibleTop = target + cv.adjustedContentInset.top
                    let visibleBottom = target + cv.bounds.height - cv.adjustedContentInset.bottom
                    reveal = ToggleAnchorMath.revealShift(cellMinY: frame.minY, cellMaxY: frame.maxY,
                                                          visibleTop: visibleTop, visibleBottom: visibleBottom)
                    reveal = min(reveal, max(0, max(minOff, maxOff) - target))
                    target += reveal
                }
                if abs(target - cv.contentOffset.y) > 0.5 {
                    cv.contentOffset = CGPoint(x: cv.contentOffset.x, y: target)
                }
            }
            let finish = { [weak self, weak layout] in
                guard let self else { return }
                if self.isNearBottom() { self.scrollMode = .autoScrolling }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if layout?.topAnchoredIndex == i { layout?.topAnchoredIndex = nil }
                }
            }
            if let duration {
                UIView.animate(withDuration: duration, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                               animations: changes, completion: { _ in finish() })
            } else {
                changes()
                finish()
            }
            log.info("[ThinkingCollapse] ANCHORED block=\(blockId.uuidString.prefix(8)) idx=\(i) h=\(String(format: "%.1f→%.1f", oldHeight, newFrame?.height ?? -1)) anchorY=\(String(format: "%.1f", anchorY)) offset→\(String(format: "%.1f", cv.contentOffset.y)) reveal=\(String(format: "%.1f", reveal)) animated=\(duration != nil) request=\(request != nil)")
            CrashBreadcrumbs.record("think.toggle",
                                    detail: "idx=\(i) h=\(Int(oldHeight))->\(Int(newFrame?.height ?? -1)) offset=\(Int(cv.contentOffset.y)) animated=\(duration != nil ? 1 : 0)")
        }

        func reconfigureAllCells() {
            viewController?.messageListLayout?.clearHeightCache()
            userBubbleHeightCache.removeAll()
            reconfigureVisibleCells()
        }

        /// Reconfigure all cells without clearing the height cache.
        func reconfigureVisibleCells() {
            var snapshot = dataSource.snapshot()
            let items = snapshot.itemIdentifiers
            guard !items.isEmpty else { return }
            snapshot.reconfigureItems(items)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = true
            dataSource.apply(snapshot, animatingDifferences: false)
            (viewController?.collectionView as? NoAnimationCollectionView)?.isApplyingSnapshot = false
        }
}
