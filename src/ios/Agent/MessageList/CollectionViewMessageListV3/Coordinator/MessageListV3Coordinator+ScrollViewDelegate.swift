//
//  MessageListV3Coordinator+ScrollViewDelegate.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  UICollectionViewDataSourcePrefetching and UIScrollViewDelegate callbacks,
//  scroll-decel instrumentation, and the post-interaction settle pass.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +ScrollViewDelegate" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - UICollectionViewDataSourcePrefetching

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard let vm, let layout = viewController?.messageListLayout else { return }
            // Items below come from previousSnapshotIds (snapshot-locked) — the
            // messages they're resolved against must be the SAME locked array,
            // or a concurrent loadSession() swap makes every lookup miss and
            // estimates collapse to the 44pt fallback. [T-ios-blocks-lost-render]
            let messages = snapshotMessages.isEmpty ? vm.messages : snapshotMessages
            let width = effectiveRowWidth(collectionView.bounds.width)
            for indexPath in indexPaths {
                let index = indexPath.item
                // Skip if we already have a measured or precalculated height.
                // estimateItemHeight calls NSAttributedString.boundingRect which invokes
                // CoreText font shaping (GSUB lookups) — for complex markdown blocks this
                // can take hundreds of ms per cell and accumulate into a watchdog crash
                // when the user scrolls back through long history. See 3a9fb98 for the
                // matching configureCell guard.
                guard layout.cachedHeight(at: index) == nil,
                      !layout.hasPrecalcHeight(at: index) else { continue }
                guard index < previousSnapshotIds.count else { continue }
                let item = previousSnapshotIds[index]
                let est = Self.estimateItemHeight(item, messages: messages, width: width)
                layout.setEstimatedHeight(est, at: index)
            }
        }

        // MARK: - UIScrollViewDelegate

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            #if DEBUG
            // [DecelDisplayLink] Safety: if the user grabs again mid-decel, stop
            // the previous link so it doesn't keep ticking under the new gesture.
            stopDecelDisplayLink()
            #endif
            scrollMode = .userBrowsing
            // Cancel session-load clamp immediately — user has started interacting.
            clampAfterSessionLoad = false
            cancelBottomJump()
            viewController?.messageListLayout?.deferSelfSizing = true
            vm?.setStreamingUIUpdatesSuspended(true)
        }

        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            // [ScrollDecel] Fires the instant the finger lifts and UIKit has
            // projected where the deceleration will land. Logs the launch
            // velocity + projected target so the upcoming decel can be
            // correlated to the content region it's about to render.
            decelTargetOffset = targetContentOffset.pointee.y
            #if DEBUG
            AppLogger(category: "ScrollDecel").info("[ScrollDecel][willEndDragging] vy=\(String(format: "%.0f", velocity.y))pt/s offset=\(String(format: "%.0f", scrollView.contentOffset.y)) → target=\(String(format: "%.0f", decelTargetOffset)) projDist=\(String(format: "%.0f", decelTargetOffset - scrollView.contentOffset.y)) cs=\(String(format: "%.0f", scrollView.contentSize.height))")
            #endif
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                settleAfterInteraction(scrollView)
            }
        }

        func scrollViewWillBeginDecelerating(_ scrollView: UIScrollView) {
            // [ScrollDecel] DECELERATION START — the marker the analysis hangs
            // off. Every subsequent slow frame is logged as "+Xms into decel".
            let now = CACurrentMediaTime()
            decelStartTime = now
            decelLastFrameTime = now
            decelStartOffset = scrollView.contentOffset.y
            decelFrameCount = 0
            decelSlowFrameCount = 0
            #if DEBUG
            let visibleN = viewController?.collectionView?.visibleCells.count ?? -1
            AppLogger(category: "ScrollDecel").info("[ScrollDecel][BEGIN] offset=\(String(format: "%.0f", decelStartOffset)) target=\(String(format: "%.0f", decelTargetOffset)) decelDist=\(String(format: "%.0f", decelTargetOffset - decelStartOffset)) visibleCells=\(visibleN) deferSelfSizing=\((viewController?.messageListLayout?.deferSelfSizing ?? false) ? 1 : 0)")
            // [DecelDisplayLink] Start the real-frame-rate meter only for this
            // decel phase. Drops/summary go to the log; CADisplayLink is removed
            // in scrollViewDidEndDecelerating below.
            startDecelDisplayLink()
            #endif
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            // [ScrollDecel] DECELERATION END — summarize the phase: total
            // duration, frames, how many were slow (dropped), final offset.
            if decelStartTime > 0 {
                #if DEBUG
                let dur = (CACurrentMediaTime() - decelStartTime) * 1000
                AppLogger(category: "ScrollDecel").info("[ScrollDecel][END] dur=\(String(format: "%.0f", dur))ms frames=\(self.decelFrameCount) slowFrames=\(self.decelSlowFrameCount) offset \(String(format: "%.0f→%.0f", self.decelStartOffset, scrollView.contentOffset.y)) (target was \(String(format: "%.0f", self.decelTargetOffset)))")
                // [DecelDisplayLink] Print the REAL frame-rate summary for this
                // decel and stop the link. If actualFps≈vsync and drops=0 the
                // visual "jitter" wasn't a dropped frame at all.
                logDecelDisplayLinkSummary()
                stopDecelDisplayLink()
                #endif
                decelStartTime = 0
            }
            DispatchQueue.main.async { [weak self] in
                self?.settleAfterInteraction(scrollView)
            }
        }

        /// [ScrollDecel] Called from scrollViewDidScroll. While decelerating,
        /// measures the gap since the previous frame; a gap above the threshold
        /// is a dropped/janky frame and gets logged with how far into the decel
        /// it happened, the current offset/scroll direction, and how many cells
        /// are on screen (heavy cells = expensive sizeThatFits). This is the
        /// "which stage of the decel started the costly render" signal.
        private func logDecelFrameIfSlow(_ scrollView: UIScrollView) {
            #if DEBUG
            guard decelStartTime > 0, scrollView.isDecelerating else { return }
            let now = CACurrentMediaTime()
            let gap = now - decelLastFrameTime
            decelLastFrameTime = now
            decelFrameCount += 1
            guard gap > decelSlowFrameThreshold else { return }
            decelSlowFrameCount += 1
            let sinceStart = (now - decelStartTime) * 1000
            let off = scrollView.contentOffset.y
            let dir = off >= decelStartOffset ? "↓" : "↑"
            let visibleN = viewController?.collectionView?.visibleCells.count ?? -1
            AppLogger(category: "ScrollDecel").warning("[ScrollDecel][SLOW-FRAME] +\(String(format: "%.0f", sinceStart))ms into decel gap=\(String(format: "%.0f", gap * 1000))ms offset=\(String(format: "%.0f", off))\(dir) remainToTarget=\(String(format: "%.0f", self.decelTargetOffset - off)) visibleCells=\(visibleN) frame#\(self.decelFrameCount)")
            #endif
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if #available(iOS 26.0, *), !replyOnly {
                viewController?.updateTopScrollEdgeVisibilityIfNeeded()
            }
            // [T-scroll-sync-defer] Hold back sync refreshes while the user flings.
            if scrollView.isTracking || scrollView.isDecelerating {
                ChatScrollActivity.noteMoving()
            }
            // A wheel/trackpad may omit willBeginDragging. Only leave
            // follow mode for a real upward move beyond the bounce region.
            let offsetY = scrollView.contentOffset.y
            if scrollMode == .autoScrolling,
               !isAnimatingScrollToBottom, !isFlushing,
               offsetY < lastDidScrollOffsetY - indirectScrollExitThreshold,
               Self.isIndirectScroll(scrollView),
               !isWithinBottom(reacquireAutoScrollThreshold) {
                scrollMode = .userBrowsing
                clampAfterSessionLoad = false
                cancelBottomJump()
            }
            lastDidScrollOffsetY = offsetY

            // [ScrollDecel] Detect dropped frames during the deceleration phase
            // (cheap: early-returns unless decelerating + frame gap exceeded).
            logDecelFrameIfSlow(scrollView)
            #if DEBUG
            // [T-ios-scroll-metrics-ring] Per-frame offset/contentSize sample —
            // lets the pulled trace reconstruct exactly when visible content
            // shifted vs when the offset moved (jitter = the two disagreeing).
            ScrollMetricsRecorder.shared.record(
                kind: "scroll", a: scrollView.contentOffset.y,
                b: scrollView.contentSize.height,
                pos: scrollView.isDecelerating ? "decel" : (scrollView.isTracking ? "drag" : "idle"),
                offset: scrollView.contentOffset.y)
            #endif
            #if DEBUG
            vm?.contentOffsetYSignal.send(offsetY)
            #endif
            if !isFlushing && !isAnimatingScrollToBottom { syncScrollFlags() }
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            finishBottomAnimation()
            syncScrollFlags()
        }

        func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            // The standard iOS status-bar gesture is user navigation.
            cancelBottomJump()
            scrollMode = .userBrowsing
            syncScrollFlags()
        }

        /// [T-ios-defer-retry-never-consumed] Recursively walks a cell's subview
        /// tree and applies `body` to every hosted `SelectableMarkdownTextView`.
        /// Mirrors `invalidateTableAttachmentsInSubviews` in
        /// MessageListInfrastructure — the markdown view is nested several
        /// levels inside the UIHostingConfiguration's view tree, so there is no
        /// direct handle on it from the cell.
        private static func forEachMarkdownTextView(in view: UIView,
                                                    _ body: (SelectableMarkdownTextView) -> Void) {
            if let tv = view as? SelectableMarkdownTextView { body(tv) }
            for sub in view.subviews { forEachMarkdownTextView(in: sub, body) }
        }

        func settleAfterInteraction(_ scrollView: UIScrollView) {
            guard let layout = viewController?.messageListLayout,
                  let cv = viewController?.collectionView, cv === scrollView else { return }
            // A stale deceleration callback can arrive after another drag or
            // jump started. Never invalidate a layout under the new gesture.
            guard !cv.isDecelerating, !cv.isDragging, !isAnimatingScrollToBottom else { return }
            if cv.isTracking {
                let generation = jumpGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak cv] in
                    guard let self, self.jumpGeneration == generation, let cv else { return }
                    self.settleAfterInteraction(cv)
                }
                return
            }
            if isWithinBottom(reacquireAutoScrollThreshold) {
                scrollMode = .autoScrolling
            }
            let wasDeferred = layout.deferSelfSizing
            layout.deferSelfSizing = false

            // [T-ios-defer-retry-never-consumed] Now that the defer window is
            // genuinely closed, let every visible markdown view apply a
            // correction it had to skip while the window was open.
            //
            // `SelectableMarkdownTextView.invalidateCellSizeIfNeeded` bails out
            // when `deferSelfSizing` is true, logging "will retry" and arming a
            // 0.6s timer. That timer is not a reliable consumer: it can fire
            // while the user is still dragging (landing back in the same bail),
            // and once the stream stops mutating the text storage the
            // fingerprint early-exit swallows the re-measure entirely — the
            // correction is then lost until the session is re-entered. Field
            // repro 2026-08-09: three skips in one session, none consumed; the
            // 11:01:27 one left a ~197pt error on screen for the remaining 38s
            // of the log, which is why the user could screenshot the overlap.
            //
            // Only views that actually owe a correction do any work — the call
            // is an early `guard` on a Bool for everyone else, so this adds no
            // measurement to the normal settle path.
            if wasDeferred {
                for cell in cv.visibleCells {
                    Self.forEachMarkdownTextView(in: cell) { $0.consumeDeferredCorrectionIfNeeded() }
                }
            }

            // Only a parked correction warrants a full relayout. Anchor the
            // top visible item on screen if rows above it changed height.
            if layout.deferredHeightCount > 0 {
                let savedOffset = cv.contentOffset.y
                let anchor = cv.indexPathsForVisibleItems.min()
                let before = anchor.flatMap { layout.layoutAttributesForItem(at: $0)?.frame.minY }
                isFlushing = true
                layout.suppressContentOffsetAdjustment = true
                UIView.performWithoutAnimation {
                    layout.applyDeferredHeights()
                    layout.invalidateLayout()
                    cv.layoutIfNeeded()
                    if scrollMode == .userBrowsing, !pendingJumpToBottom {
                        let after = anchor.flatMap { layout.layoutAttributesForItem(at: $0)?.frame.minY }
                        let target = geometry(cv).restoring(offset: savedOffset, before: before, after: after)
                        if abs(cv.contentOffset.y - target) > 0.5 { cv.contentOffset.y = target }
                    }
                }
                layout.suppressContentOffsetAdjustment = false
                isFlushing = false
            }

            vm?.setStreamingUIUpdatesSuspended(false)

            if hasPendingSnapshot {
                DispatchQueue.main.async { [weak self] in
                    self?.flushPendingSnapshotIfNeeded(caller: "settle")
                }
            }

            if pendingJumpToBottom {
                jumpToLatest()
            } else if scrollMode == .autoScrolling {
                scrollToBottomNow()
            } else {
                syncScrollFlags()
            }
        }
}
