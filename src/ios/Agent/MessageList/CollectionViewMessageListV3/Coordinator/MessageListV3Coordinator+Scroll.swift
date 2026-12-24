//
//  MessageListV3Coordinator+Scroll.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Bottom-follow and gesture arbitration, viewport snapshots and composer insets.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +Scroll" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Scroll
        /// [T-ios-wheel-scroll-pin-fight] Is this scroll being driven by an
        /// indirect pointer (mouse wheel, trackpad, iPhone Mirroring) rather
        /// than a finger?
        ///
        /// The scroll view's own pan recognizer answers this precisely: a touch
        /// drag always has at least one touch down while it is active, whereas
        /// indirect scrolling drives the same recognizer with NO touches. So
        /// "recognizer is active AND reports zero touches" is exactly the
        /// indirect case, with no private API and nothing platform-specific.
        ///
        /// This gate is what keeps the fix off touch-only devices entirely: on
        /// a plain iPhone or iPad the condition is never true, so the
        /// auto-follow exit below can never run and behaviour there is
        /// unchanged. It is deliberately the FIRST condition checked.
        ///
        /// Momentum after a trackpad flick still reports zero touches while
        /// decelerating, which is correct -- that is still the user's scroll.
        static func isIndirectScroll(_ scrollView: UIScrollView) -> Bool {
            let pan = scrollView.panGestureRecognizer
            switch pan.state {
            case .began, .changed, .ended:
                return pan.numberOfTouches == 0
            default:
                // .possible/.failed/.cancelled: not an active user scroll.
                // Momentum frames after an indirect flick arrive with the
                // recognizer ended and no touches, covered by .ended above.
                return scrollView.isDecelerating && pan.numberOfTouches == 0
            }
        }

        /// Whether a list item is part of the given assistant message's span
        /// (blocks, tool groups and footer).
        static func item(_ item: MessageListItem, belongsTo messageId: UUID) -> Bool {
            switch item {
            case .assistantBlock(let mid, _): return mid == messageId
            case .toolGroup(let mid, _): return mid == messageId
            case .assistantFooter(let mid): return mid == messageId
            case .wholeMessage: return false
            }
        }

        func geometry(_ cv: UICollectionView) -> ChatScrollGeometry {
            let insets = cv.adjustedContentInset
            return ChatScrollGeometry(content: cv.contentSize.height, viewport: cv.bounds.height,
                                      insetTop: insets.top, insetBottom: insets.bottom)
        }

        func isNearBottom() -> Bool {
            guard let cv = viewController?.collectionView else { return true }
            return geometry(cv).nearBottom(offset: cv.contentOffset.y, wasNear: vm?.isNearBottom ?? true)
        }

        func isWithinBottom(_ threshold: CGFloat) -> Bool {
            guard let cv = viewController?.collectionView else { return true }
            return geometry(cv).distance(from: cv.contentOffset.y) <= threshold
        }

        /// UIKit owns the offset until both the gesture and bounce settle.
        func isInteracting(_ cv: UIScrollView) -> Bool {
            cv.isTracking || cv.isDragging || cv.isDecelerating
        }

        /// [T-voice-viewport-context] What the user is looking at, for voice correction:
        /// the visible part of the list (the area not covered by the navigation bar or
        /// the composer) and every row laid out within half a screen above and below
        /// it, projected to text — user messages, assistant text blocks, and the
        /// one-line title of tool calls and agent callbacks. Footers,
        /// thinking and info rows carry no conversational text and are left out.
        ///
        /// Reads layout attributes rather than visible cells, so rows in the extra
        /// half screens count even though no cell is dequeued for them. Main thread;
        /// nil when the list is not in a window.
        func captureViewportSnapshot() -> ViewportSnapshot? {
            guard let cv = viewController?.collectionView, cv.window != nil,
                  let ds = dataSource, let vm else { return nil }
            let inset = cv.adjustedContentInset
            let visMin = cv.contentOffset.y + inset.top
            let visMax = cv.contentOffset.y + cv.bounds.height - inset.bottom
            guard visMax > visMin else { return nil }
            let height = visMax - visMin
            let center = (visMin + visMax) / 2
            let window = CGRect(x: 0, y: center - height, width: max(cv.bounds.width, 1), height: height * 2)
            let attrs = cv.collectionViewLayout.layoutAttributesForElements(in: window) ?? []
            let byId = Dictionary(vm.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            var items: [ViewportSourceItem] = []
            for a in attrs where a.representedElementCategory == .cell {
                guard let item = ds.itemIdentifier(for: a.indexPath) else { continue }
                let kind: ViewportSourceItem.Kind
                let text: String
                var blockId: String?
                switch item {
                case .wholeMessage(let id):
                    guard let m = byId[id] else { continue }
                    if let callback = m.agentCallback {
                        // Written by the system, not typed: its title only.
                        kind = .tool; text = callback.title
                    } else if let handoff = m.botHandoffEnvelope {
                        // Peer-bot handoff prompt, not typed by the user: do not
                        // feed the raw envelope into the user's typed vocabulary.
                        kind = .tool; text = handoff.senderName
                    } else if m.role == .user {
                        kind = .user; text = TypedVocabularyBuilder.stripAttachmentMarkup(m.content)
                    } else if m.role == .assistant {
                        kind = .assistant; text = m.content
                    } else {
                        continue   // compact divider / system info
                    }
                case .assistantBlock(let mid, let bid):
                    guard let m = byId[mid], let b = m.blocks.first(where: { $0.id == bid }) else { continue }
                    blockId = bid.uuidString
                    switch b.kind {
                    case .text: kind = .assistant; text = b.content
                    case .thinking, .info: continue
                    default: kind = .tool; text = b.toolSummary ?? b.toolDescription
                    }
                case .assistantFooter, .toolGroup:
                    continue
                }
                items.append(ViewportSourceItem(kind: kind, messageId: item.messageId.uuidString,
                                                blockId: blockId, text: text,
                                                minY: Double(a.frame.minY), maxY: Double(a.frame.maxY)))
            }
            return ViewportSnapshot(items: items, visibleMinY: Double(visMin), visibleMaxY: Double(visMax))
        }

        static func nbDump(_ cv: UICollectionView?) -> String {
            guard let cv else { return "cv=nil→isWithinBottom RETURNS TRUE" }
            let maxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
            let diff = maxOff - cv.contentOffset.y
            return "off=\(String(format: "%.0f", cv.contentOffset.y)) cs=\(String(format: "%.0f", cv.contentSize.height)) bh=\(String(format: "%.0f", cv.bounds.height)) adjBot=\(String(format: "%.0f", cv.adjustedContentInset.bottom)) maxOff=\(String(format: "%.0f", maxOff)) diff=\(String(format: "%.0f", diff))"
        }

        /// Base contentInset.top before system safe-area adjustments.
        /// iOS 26+ relies on system; older iOS uses an 8pt manual padding.
        var baseContentInsetTop: CGFloat {
            if #available(iOS 26, *) { return extraTopInset } else { return 8 + extraTopInset }
        }
        /// The geometry above already accounts for both safe areas. Adding
        /// them to the composer again changes the scroll limit during bounce.
        func updateBottomInset() {
            guard let cv = viewController?.collectionView else { return }
            let target = searchHidesComposer ? Self.searchBottomInset : baseBottomInset
            if abs(cv.contentInset.bottom - target) > 0.5 {
                cv.contentInset.bottom = target
            }
        }

        // MARK: - Composer shrink absorption  [T-send-composer-shrink-absorb]

        /// Call right before a pin that follows content growth. If the composer
        /// has reported a shrink the debounced inset does not have yet, the
        /// part of it the pin would otherwise spend scrolling the content up is
        /// taken out of the bottom inset instead - the appended rows fill the
        /// space the composer released and the rows above them do not move.
        func absorbPendingComposerShrink(caller: String) {
            guard CFAbsoluteTimeGetCurrent() < composerShrinkAbsorbDeadline,
                  scrollMode == .autoScrolling,
                  let cv = viewController?.collectionView, !isInteracting(cv), !searchHidesComposer,
                  let live = composerLiveHeight?.value,
                  composerShrink.pending(live: live) > 0.5 else { return }
            guard abs(cv.contentInset.bottom - baseBottomInset) <= 0.5 else { return }
            let reach = cv.contentSize.height - cv.bounds.height
                + cv.adjustedContentInset.bottom - cv.contentOffset.y
            let take = composerShrink.absorb(live: live, reach: reach)
            guard take > 0 else { return }
            baseBottomInset -= take
            cv.contentInset.bottom = baseBottomInset
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][composerShrinkAbsorb] from=\(caller) took=\(String(format: "%.1f", take)) of reach=\(String(format: "%.1f", reach)) live=\(String(format: "%.1f", live)) committed=\(String(format: "%.1f", composerShrink.committed)) absorbed=\(String(format: "%.1f", composerShrink.absorbed)) base=\(String(format: "%.1f", baseBottomInset))")
        }

        /// The composer reported a new height. If it grew back above what was
        /// absorbed against, the inset gets those points back at once - the
        /// content must not stay under a composer that is tall again.
        func composerLiveHeightDidChange() {
            guard let viewController, let cv = viewController.collectionView,
                  let live = composerLiveHeight?.value else { return }
            // Update the blur's frame directly while the composer moves. A
            // SwiftUI state write here would refresh the entire transcript.
            if let offset = composerBlurHeightOffset {
                viewController.composerBlurHeight = max(0, live + offset)
            }
            let give = composerShrink.release(live: live)
            guard give > 0 else { return }
            let wasPlain = abs(cv.contentInset.bottom - baseBottomInset) <= 0.5
            baseBottomInset += give
            if wasPlain { cv.contentInset.bottom = baseBottomInset }
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][composerShrinkRelease] gave=\(String(format: "%.1f", give)) live=\(String(format: "%.1f", live)) committed=\(String(format: "%.1f", composerShrink.committed)) base=\(String(format: "%.1f", baseBottomInset))")
            if scrollMode == .autoScrolling { scrollToBottomNow(animated: false) }
        }

        /// A pinned list just followed a composer shrink: `contentOffset` is
        /// already at its new value. Show the move as a short glide from
        /// `oldY` instead of a one-frame drop. Additive, so a pin that lands
        /// while it runs is not fought, and presentation-only: nothing is laid
        /// out here (this is called from updateUIViewController).
        func glideContentDown(fromOffsetY oldY: CGFloat) {
            guard let cv = viewController?.collectionView, cv.window != nil,
                  !UIAccessibility.isReduceMotionEnabled,
                  !cv.isTracking, !cv.isDecelerating else { return }
            let dy = oldY - cv.contentOffset.y
            guard dy > 2, dy < 600 else { return }
            let glide = CABasicAnimation(keyPath: "bounds.origin")
            glide.isAdditive = true
            glide.fromValue = NSValue(cgPoint: CGPoint(x: 0, y: dy))
            glide.toValue = NSValue(cgPoint: .zero)
            glide.duration = 0.25
            glide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cv.layer.add(glide, forKey: "composerShrinkGlide")
        }

        // KVO and snapshots both end up here. A growing or shrinking row
        // must never fight a gesture, a bounce or an in-flight jump.
        func reconcileContentChange(in cv: UICollectionView, shrinking: Bool) {
            guard !isInteracting(cv), !isAnimatingScrollToBottom else { return }
            if scrollMode == .autoScrolling {
                scrollToBottomNow()
            } else {
                let limit = geometry(cv).bottom
                if shrinking && cv.contentOffset.y > limit + 0.5 {
                    cv.contentOffset.y = limit
                }
                syncScrollFlags()
            }
        }

        func cancelBottomJump() {
            jumpGeneration &+= 1
            isAnimatingScrollToBottom = false
            pendingJumpToBottom = false
            idleSettleTimer?.invalidate()
            idleSettleTimer = nil
            pendingScrollWork?.cancel()
            viewController?.collectionView?.layer.removeAnimation(forKey: "composerShrinkGlide")
        }

        func scrollToBottomNow(animated: Bool = false) {
            guard !transcriptHidden, let cv = viewController?.collectionView, cv.bounds.height > 0,
                  scrollMode == .autoScrolling, !isInteracting(cv),
                  !isAnimatingScrollToBottom else { return }
            absorbPendingComposerShrink(caller: "scrollToBottom")
            updateBottomInset()
            let targetY = geometry(cv).bottom
            let remaining = abs(targetY - cv.contentOffset.y)
            if remaining > 0.5 {
                let target = CGPoint(x: cv.contentOffset.x, y: targetY)
                // Do not construct hundreds of SwiftUI cells on a long jump.
                if animated && remaining <= cv.bounds.height * 1.5 && !UIAccessibility.isReduceMotionEnabled {
                    isAnimatingScrollToBottom = true
                    let generation = jumpGeneration
                    cv.setContentOffset(target, animated: true)
                    // UIKit can omit the completion callback on interruption.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        guard let self, self.jumpGeneration == generation else { return }
                        self.finishBottomAnimation()
                    }
                    return
                }
                cv.setContentOffset(target, animated: false)
            }
            syncScrollFlags()
        }

        func finishBottomAnimation() {
            guard isAnimatingScrollToBottom else { return }
            isAnimatingScrollToBottom = false
            // Final cell sizes, keyboard and safe-area insets may have changed.
            scrollToBottomNow()
            syncScrollFlags()
        }

        func transcriptVisibilityChanged(_ visible: Bool) {
            transcriptHidden = !visible
            if !visible {
                let stopAnimation = isAnimatingScrollToBottom
                cancelBottomJump()
                if stopAnimation, let cv = viewController?.collectionView, !isInteracting(cv) {
                    cv.setContentOffset(cv.contentOffset, animated: false)
                }
            } else if viewController?.messageListLayout?.deferSelfSizing == true {
                // A cancelled pop may have interrupted the drag-end callback.
                scheduleIdleSettle()
            }
        }

        // A touch may end without a drag. Cancelling momentum can also omit
        // didEndDecelerating. One default-mode timer waits out touch tracking,
        // then hands off to the normal settle path. It never polls or moves a
        // list that is still dragging/decelerating; UIKit finishes those.
        func scheduleIdleSettle() {
            guard !transcriptHidden else { return }
            idleSettleTimer?.invalidate()
            let generation = jumpGeneration
            let timer = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.jumpGeneration == generation, !self.transcriptHidden,
                          let cv = self.viewController?.collectionView else { return }
                    self.idleSettleTimer = nil
                    self.settleAfterInteraction(cv)
                }
            }
            idleSettleTimer = timer
            RunLoop.main.add(timer, forMode: .default)
        }

        func jumpToLatest() {
            guard !transcriptHidden, let cv = viewController?.collectionView else { return }
            let interrupted = isAnimatingScrollToBottom || cv.isDecelerating
            cancelBottomJump()
            if interrupted && !cv.isTracking && !cv.isDragging {
                cv.setContentOffset(cv.contentOffset, animated: false)
            }
            pendingJumpToBottom = true
            if isInteracting(cv) {
                scheduleIdleSettle()
            } else if viewController?.messageListLayout?.deferSelfSizing == true {
                settleAfterInteraction(cv)
            } else {
                commitBottomJump(in: cv)
            }
        }

        func commitBottomJump(in cv: UICollectionView) {
            guard pendingJumpToBottom, !transcriptHidden, !isInteracting(cv) else { return }
            pendingJumpToBottom = false
            vm?.setStreamingUIUpdatesSuspended(false)
            cv.layoutIfNeeded()
            scrollMode = .autoScrolling
            scrollToBottomNow(animated: true)
            scheduleCoalescedScroll()
        }

        func syncScrollFlags() {
            guard let vm else { return }
            let near = isNearBottom()
            if vm.isNearBottom != near { vm.isNearBottom = near }
        }
}
