//
//  MessageListV3Coordinator+Scroll.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Scroll
        /// Is this scroll being driven by an indirect pointer (mouse wheel, trackpad, iPhone Mirroring) rather
        /// than a finger?
        static func isIndirectScroll(_ scrollView: UIScrollView) -> Bool {
            let pan = scrollView.panGestureRecognizer
            switch pan.state {
            case .began, .changed, .ended:
                return pan.numberOfTouches == 0
            default:
                return scrollView.isDecelerating && pan.numberOfTouches == 0
            }
        }

        /// Whether a list item is part of the given assistant message's span (block or footer - the header is
        /// the span's start, matched separately).
        static func item(_ item: MessageListItem, belongsTo messageId: UUID) -> Bool {
            switch item {
            case .assistantBlock(let mid, _): return mid == messageId
            case .toolGroup(let mid, _): return mid == messageId
            case .assistantFooter(let mid): return mid == messageId
            case .wholeMessage, .assistantHeader: return false
            }
        }

        func isNearBottom() -> Bool {
            return isWithinBottom(nearBottomThreshold)
        }

        /// True when the viewport is at (or within `threshold` of) the very top of the content - the first
        /// message's top is showing.
        func isAtContentTop(_ threshold: CGFloat = 8) -> Bool {
            guard let cv = viewController?.collectionView else { return false }
            return cv.contentOffset.y <= -cv.adjustedContentInset.top + threshold
        }

        /// True when the content offset is within `threshold` pt of the maximum (bottom) offset.
        func isWithinBottom(_ threshold: CGFloat) -> Bool {
            guard let cv = viewController?.collectionView else { return true }
            let maxOffset = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
            return maxOffset - cv.contentOffset.y < threshold
        }

        func scrollToLastItem(animated: Bool = false) {
            guard let cv = viewController?.collectionView else { return }
            let section = cv.numberOfSections - 1
            guard section >= 0 else { return }
            let item = cv.numberOfItems(inSection: section) - 1
            guard item >= 0 else { return }
            cv.scrollToItem(at: IndexPath(item: item, section: section), at: .bottom, animated: animated)
        }

        /// Diagnostics: which user turn the current viewport TOP is in.
        func currentViewportUserTurn() -> (index: Int, total: Int) {
            guard let cv = viewController?.collectionView,
                  let vm, let ds = dataSource else { return (-1, 0) }
            let msgs = vm.messages
            let userIds = msgs.compactMap { $0.isUserTurnAnchor ? $0.id : nil }
            guard !userIds.isEmpty else { return (-1, 0) }
            let topItemMsgId: UUID? = cv.indexPathsForVisibleItems.min()
                .flatMap { ds.itemIdentifier(for: $0) }
                .flatMap { Self.messageId(of: $0) }
            let topMsgIdx = topItemMsgId.flatMap { id in msgs.firstIndex(where: { $0.id == id }) } ?? 0
            let anchor = msgs[...topMsgIdx].reversed().first(where: { $0.role == .user })?.id ?? userIds.first!
            return (userIds.firstIndex(of: anchor) ?? -1, userIds.count)
        }

        /// What the user is looking at, for voice correction.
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
                        kind = .tool; text = callback.title
                    } else if let handoff = m.botHandoffEnvelope {
                        kind = .tool; text = handoff.senderName
                    } else if m.role == .user {
                        kind = .user; text = TypedVocabularyBuilder.stripAttachmentMarkup(m.content)
                    } else if m.role == .assistant {
                        kind = .assistant; text = m.content
                    } else {
                        continue
                    }
                case .assistantBlock(let mid, let bid):
                    guard let m = byId[mid], let b = m.blocks.first(where: { $0.id == bid }) else { continue }
                    blockId = bid.uuidString
                    switch b.kind {
                    case .text: kind = .assistant; text = b.content
                    case .thinking, .info: continue
                    default: kind = .tool; text = b.toolSummary ?? b.toolDescription
                    }
                case .assistantHeader, .assistantFooter, .toolGroup:
                    continue
                }
                items.append(ViewportSourceItem(kind: kind, messageId: item.messageId.uuidString,
                                                blockId: blockId, text: text,
                                                minY: Double(a.frame.minY), maxY: Double(a.frame.maxY)))
            }
            return ViewportSnapshot(items: items, visibleMinY: Double(visMin), visibleMaxY: Double(visMax))
        }

        /// Up-button action: walk backwards through the conversation one user turn at a time.
        func scrollToPreviousUserTurn(animated: Bool = true) {
            guard let cv = viewController?.collectionView,
                  let vm, let ds = dataSource else { return }
            let msgs = vm.messages
            guard !msgs.isEmpty else { return }

            let userIds = msgs.compactMap { $0.role == .user ? $0.id : nil }
            guard !userIds.isEmpty else {
                if cv.numberOfSections > 0, cv.numberOfItems(inSection: 0) > 0 {
                    cv.scrollToItem(at: IndexPath(item: 0, section: 0), at: .top, animated: animated)
                }
                return
            }

            let topItemMsgId: UUID? = cv.indexPathsForVisibleItems.min()
                .flatMap { ds.itemIdentifier(for: $0) }
                .flatMap { Self.messageId(of: $0) }
            let topMsgIdx = topItemMsgId.flatMap { id in msgs.firstIndex(where: { $0.id == id }) } ?? 0
            let currentAnchor = msgs[...topMsgIdx].reversed().first(where: { $0.isUserTurnAnchor })?.id ?? userIds.first!

            if let last = lastJumpedUserId, !userIds.contains(last) {
                lastJumpedUserId = nil
            }

            let target: UUID
            if lastJumpedUserId == currentAnchor,
               let pos = userIds.firstIndex(of: currentAnchor), pos > 0 {
                target = userIds[pos - 1]
            } else {
                target = currentAnchor
            }

            guard let targetItem = ds.snapshot().itemIdentifiers.first(where: {
                if case .wholeMessage(let id) = $0, id == target { return true }
                return false
            }), let ip = ds.indexPath(for: targetItem) else {
                AppLogger(category: "ScrollDiag").info("[ScrollDiag][prevUserTurn] ABORT target item not found target=\(target.uuidString.prefix(8))")
                return
            }

            lastJumpedUserId = target
            let curTurn = userIds.firstIndex(of: currentAnchor) ?? -1
            let tgtTurn = userIds.firstIndex(of: target) ?? -1
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][prevUserTurn][CALL] curTurn=\(curTurn) targetTurn=\(tgtTurn)/\(userIds.count) topMsgIdx=\(topMsgIdx) currentAnchor=\(currentAnchor.uuidString.prefix(8)) target=\(target.uuidString.prefix(8)) ip=\(ip.section).\(ip.item) \(Self.nbDump(cv))")
            #if DEBUG
            let nbNow = isNearBottom()
            ScrollMetricsRecorder.shared.record(kind: "prevUserTurn", idx: tgtTurn,
                a: Double(curTurn), b: Double(userIds.count),
                pos: "call buttonsVisible=\(!msgs.isEmpty && !nbNow)",
                offset: Double(cv.contentOffset.y), note: Self.nbDump(cv))
            #endif
            cv.scrollToItem(at: ip, at: .top, animated: animated)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let cv2 = self.viewController?.collectionView
                let nb = self.isNearBottom()
                #if DEBUG
                ScrollMetricsRecorder.shared.record(kind: "prevUserTurn",
                    a: nb ? 1 : 0, b: (self.vm?.isNearBottom == true) ? 1 : 0,
                    pos: "sync-immediate", offset: Double(cv2?.contentOffset.y ?? -9999),
                    note: Self.nbDump(cv2))
                #endif
                _ = nb
                self.syncScrollFlags()
            }
            if animated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self else { return }
                    let cv2 = self.viewController?.collectionView
                    let nb = self.isNearBottom()
                    #if DEBUG
                    ScrollMetricsRecorder.shared.record(kind: "prevUserTurn",
                        a: nb ? 1 : 0, b: (self.vm?.isNearBottom == true) ? 1 : 0,
                        pos: "sync-0.4s", offset: Double(cv2?.contentOffset.y ?? -9999),
                        note: Self.nbDump(cv2))
                    #endif
                    _ = nb
                    self.syncScrollFlags()
                }
            }
        }

        /// Compact dump of the isWithinBottom inputs for ScrollDiag logs.
        static func nbDump(_ cv: UICollectionView?) -> String {
            guard let cv else { return "cv=nil→isWithinBottom RETURNS TRUE" }
            let maxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
            let diff = maxOff - cv.contentOffset.y
            return "off=\(String(format: "%.0f", cv.contentOffset.y)) cs=\(String(format: "%.0f", cv.contentSize.height)) bh=\(String(format: "%.0f", cv.bounds.height)) adjBot=\(String(format: "%.0f", cv.adjustedContentInset.bottom)) maxOff=\(String(format: "%.0f", maxOff)) diff=\(String(format: "%.0f", diff))"
        }

        /// Base contentInset.top (without sub-viewport overflow compensation). iOS 26+ relies on system; older
        /// iOS uses an 8pt manual padding.
        var baseContentInsetTop: CGFloat {
            if #available(iOS 26, *) { return extraTopInset } else { return 8 + extraTopInset }
        }
        /// When content overflows the visible area but is still smaller than the UIKit-scrollable threshold,
        /// UIKit clamps maxOffset at 0 and the bottom of the content gets hidden behind the bottom overlay.
        @discardableResult
        func applySubViewportCompensation(caller: String = "?", forceRelax: Bool = false) -> Bool {
            guard let cv = viewController?.collectionView else { return false }
            let safeAreaTop = cv.safeAreaInsets.top
            let bottomInsetBase = searchHidesComposer ? Self.searchBottomInset : baseBottomInset
            let visibleH = cv.bounds.height - safeAreaTop - bottomInsetBase
            let overflow = cv.contentSize.height - visibleH
            let rawMaxOff = cv.contentSize.height - cv.bounds.height
                          + bottomInsetBase + safeAreaTop
            let needsCompensation = overflow > 0 && rawMaxOff <= 0
            let prevBottomInset = cv.contentInset.bottom

            let priorInflation = max(0, prevBottomInset - bottomInsetBase)
            let canSafelyRelax = rawMaxOff >= priorInflation - 0.5
            let desiredBottomInset: CGFloat
            if needsCompensation {
                desiredBottomInset = max(prevBottomInset, bottomInsetBase + overflow)
            } else if forceRelax || canSafelyRelax {
                desiredBottomInset = bottomInsetBase
            } else {
                desiredBottomInset = prevBottomInset
            }
            let bottomInsetWillChange = abs(prevBottomInset - desiredBottomInset) > 0.5
            if bottomInsetWillChange {
                let reason: String
                if desiredBottomInset < prevBottomInset {
                    reason = forceRelax ? "RELAX-FORCED" : "RELAX-SAFE (rawMaxOff≥priorInfl)"
                } else if needsCompensation && prevBottomInset <= bottomInsetBase + 0.5 {
                    reason = "ENGAGE (overflow=\(String(format: "%.0f", overflow)))"
                } else {
                    reason = "GROW (overflow=\(String(format: "%.0f", overflow)))"
                }
                AppLogger(category: "SubViewport").info("[CHANGE] from=\(caller) bottomInset \(String(format: "%.1f", prevBottomInset))→\(String(format: "%.1f", desiredBottomInset)) Δ\(String(format: "%+.1f", desiredBottomInset - prevBottomInset)) — \(reason)")
                cv.contentInset.bottom = desiredBottomInset
            } else if priorInflation > 0.5 {
                AppLogger(category: "BottomGapDiag").info(
                    "[BottomGapDiag][HOLD] from=\(caller) inflation=\(String(format: "%.1f", priorInflation)) "
                    + "inset=\(String(format: "%.1f", prevBottomInset)) base=\(String(format: "%.1f", bottomInsetBase)) "
                    + "rawMaxOff=\(String(format: "%.1f", rawMaxOff)) overflow=\(String(format: "%.1f", overflow)) "
                    + "needsComp=\(needsCompensation) canRelax=\(canSafelyRelax) — inflated inset retained")
            }
            if scrollMode == .autoScrolling {
                let pinBottomInset = bottomInsetBase + cv.safeAreaInsets.bottom
                let rawTarget = cv.contentSize.height - cv.bounds.height + pinBottomInset
                let inflatedMaxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
                let topLimit = -cv.adjustedContentInset.top
                let target = min(max(rawTarget, topLimit), inflatedMaxOff)
                if target > topLimit - 0.5 && abs(cv.contentOffset.y - target) > 0.5 {
                    cv.contentOffset.y = target
                }
            }
            return needsCompensation
        }

        // MARK: - Composer shrink absorption  [T-send-composer-shrink-absorb]

        /// Call right before a pin that follows content growth.
        func absorbPendingComposerShrink(caller: String) {
            guard CFAbsoluteTimeGetCurrent() < composerShrinkAbsorbDeadline,
                  scrollMode == .autoScrolling,
                  let cv = viewController?.collectionView,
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

        /// The composer reported a new height.
        func composerLiveHeightDidChange() {
            guard let viewController, let cv = viewController.collectionView,
                  let live = composerLiveHeight?.value else { return }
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

        /// A pinned list just followed a composer shrink: `contentOffset` is already at its new value.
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

        func scrollToBottomNow(animated: Bool = false) {
            guard let cv = viewController?.collectionView else { return }
            absorbPendingComposerShrink(caller: "scrollToBottom")
            if applySubViewportCompensation(caller: "scrollToBottom") {
                syncScrollFlags()
                return
            }
            let maxOff = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
            guard maxOff > 0 else { return }
            let target = CGPoint(x: 0, y: maxOff)
            if animated {
                isAnimatingScrollToBottom = true
                cv.setContentOffset(target, animated: true)
                DispatchQueue.main.async { [weak self] in self?.syncScrollFlags() }
            } else {
                cv.contentOffset = target
                syncScrollFlags()
            }
        }

        /// Push the current near-bottom / far-from-top readings to the view model (change-gated to avoid
        /// @Published churn).
        func syncScrollFlags() {
            guard let vm else { return }
            let nb = isNearBottom()
            if vm.isNearBottom != nb {
                AppLogger(category: "ScrollDiag").info("[ScrollDiag][syncScrollFlags] isNearBottom \(vm.isNearBottom)→\(nb) \(Self.nbDump(viewController?.collectionView))")
                vm.isNearBottom = nb
            }
            let atTop = isAtContentTop()
            if vm.isAtFirstTurn != atTop { vm.isAtFirstTurn = atTop }
        }
}
