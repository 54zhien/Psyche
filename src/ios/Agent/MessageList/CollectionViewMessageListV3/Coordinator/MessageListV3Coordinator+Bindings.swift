//
//  MessageListV3Coordinator+Bindings.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Bindings

        /// Re-point the coordinator at a NEW view model instance when SwiftUI hands the (reused) representable
        /// a different AIChatViewModel for the same mounted chat view.
        func rebindViewModelIfNeeded(_ newVM: AIChatViewModel) {
            if let current = vm, current === newVM { return }
            let hadOld = vm != nil
            #if DEBUG
            ScrollMetricsRecorder.shared.record(
                kind: "rebind", a: hadOld ? 1 : 0,
                note: Self.nbDump(viewController?.collectionView))
            #endif
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][rebind] coordinator vm \(hadOld ? "changed" : "was nil") → rebinding subscriptions + resyncing flags")
            subscriptions.removeAll()
            lastMessageSub?.cancel(); lastMessageSub = nil
            lastMessageBlockCountSub?.cancel(); lastMessageBlockCountSub = nil
            lastMessageId = nil
            vm = newVM
            bindViewModel(newVM)
            if !newVM.isLoadingSession {
                applySnapshot(messages: newVM.messages, caller: "rebind")
            }
            syncScrollFlags()
        }

        func bindViewModel(_ vm: AIChatViewModel) {
            bindChatSearch(vm)

            vm.$messages
                .receive(on: DispatchQueue.main)
                .sink { [weak self] msgs in
                    guard let self else { return }
                    if self.vm?.isLoadingSession == true {
                        self.hasPendingSnapshot = true
                        return
                    }
                    self.flushPendingSnapshotIfNeeded(caller: "bind1-messages")
                    self.applySnapshot(messages: msgs, caller: "bind1-messages")
                }
                .store(in: &subscriptions)

            lastSuspendedValue = vm.streamingUIUpdatesSuspended
            suspendResumeSub = vm.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, let vm = self.vm else { return }
                    let now = vm.streamingUIUpdatesSuspended
                    let was = self.lastSuspendedValue
                    self.lastSuspendedValue = now
                    guard was, !now else { return }
                    guard self.hasPendingSnapshot else { return }
                    AppLogger(category: "PendingSnap").info("[PendingSnap] suspend-resume flush applied (hasPendingSnapshot=true, isProcessing=\(vm.isProcessing))")
                    self.flushPendingSnapshotIfNeeded(caller: "suspend-resume")
                }
            suspendResumeSub?.store(in: &subscriptions)

            vm.captureViewportSnapshot = { [weak self] in self?.captureViewportSnapshot() }

            vm.onStreamingUIUpdatesResumed = { [weak self] in
                guard let self else { return }
                let work = {
                    guard self.hasPendingSnapshot else { return }
                    AppLogger(category: "PendingSnap").info("[PendingSnap] suspend-resume flush (hasPendingSnapshot=true, isProcessing=\(self.vm?.isProcessing == true))")
                    self.flushPendingSnapshotIfNeeded(caller: "suspend-resume")
                }
                if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
            }

            vm.retrySnapshotReloadSignal
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self, let msgs = self.vm?.messages else { return }
                    let oldCount = self.dataSource?.snapshot().itemIdentifiers.count ?? 0
                    self.applySnapshot(messages: msgs, caller: "retrySnapshotReload")
                    let newCount = self.dataSource?.snapshot().itemIdentifiers.count ?? 0
                    if newCount != oldCount {
                        let totalBlocks = msgs.reduce(0) { $0 + $1.blocks.count }
                        AppLogger(category: "BlocksLost").info("[BlocksLost] SNAPSHOT REBUILT snapshotItems \(oldCount)→\(newCount) memoryBlocks=\(totalBlocks)")
                    }
                }
                .store(in: &subscriptions)

            vm.scrollToBottomSignal
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self, self.scrollMode == .autoScrolling else { return }
                    self.scrollToBottomNow()
                }
                .store(in: &subscriptions)

            vm.forceScrollToBottom
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self else { return }
                    let cv = self.viewController?.collectionView
                    let layout = self.viewController?.messageListLayout
                    let cachedCount = layout?.debugCachedHeightCount ?? 0
                    let precalcCount = layout?.debugPrecalcHeightCount ?? 0
                    AppLogger(category: "ScrollDiag").info("[ScrollDiag][forceScrollToBottom] window=\(cv?.window != nil) contentSize=\(String(format: "%.0f", cv?.contentSize.height ?? 0)) bounds=\(String(format: "%.0f", cv?.bounds.height ?? 0)) adjInsetBot=\(String(format: "%.0f", cv?.adjustedContentInset.bottom ?? 0)) heightCache=\(cachedCount) precalc=\(precalcCount) visibleCells=\(cv?.visibleCells.count ?? 0)")
                    self.vm?.setStreamingUIUpdatesSuspended(false)
                    self.scrollMode = .autoScrolling
                    self.composerShrinkAbsorbDeadline = CFAbsoluteTimeGetCurrent() + 2.0
                    self.lastJumpedUserId = nil
                    self.scrollToBottomNow(animated: true)
                }
                .store(in: &subscriptions)

            vm.forceScrollToTop
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    self?.scrollToPreviousUserTurn(animated: true)
                }
                .store(in: &subscriptions)

            vm.$isLoadingSession
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] isLoading in
                    guard let self, !isLoading else { return }
                    self.lastJumpedUserId = nil
                    let isFirstLoad = self.previousSnapshotIds.isEmpty
                    if let msgs = self.vm?.messages {
                        self.viewController?.messageListLayout?.clearHeightCache()
                        self.stableHeightKeyCache.removeAll()
                        self.userBubbleHeightCache.removeAll()
                        self.hasPendingSnapshot = false
                        self.applySnapshot(messages: msgs, caller: "bind3-sessionLoad")
                    }
                    if isFirstLoad {
                        self.scrollMode = .autoScrolling
                        self.clampAfterSessionLoad = true
                        self.clampDeadline = Date().addingTimeInterval(8.0)
                        self.scrollToLastItem()
                    }
                }
                .store(in: &subscriptions)

            vm.$messages
                .receive(on: DispatchQueue.main)
                .sink { [weak self] msgs in
                    let lastAssistant = msgs.last(where: { $0.role == .assistant })
                    self?.subscribeToLastMessage(lastAssistant)
                }
                .store(in: &subscriptions)

            vm.$isProcessing
                .removeDuplicates()
                .filter { $0 }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.lastMessageId = nil
                    let lastAssistant = self.vm?.messages.last(where: { $0.role == .assistant })
                    self.subscribeToLastMessage(lastAssistant)
                }
                .store(in: &subscriptions)

            vm.$isProcessing
                .removeDuplicates()
                .dropFirst()
                .filter { !$0 }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    if let cv = self?.viewController?.collectionView,
                       let layout = self?.viewController?.messageListLayout,
                       cv.isTracking || cv.isDecelerating || layout.deferSelfSizing {
                        AppLogger(category: "CellSize").info("[DeferGrowth] TURN-END mid-scroll — tracking=\(cv.isTracking) decel=\(cv.isDecelerating) deferSelfSizing=\(layout.deferSelfSizing) deferredHeights=\(layout.deferredHeightCount) offset=\(String(format: "%.0f", cv.contentOffset.y)) suspended=\(self?.vm?.streamingUIUpdatesSuspended == true)")
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.resnapshotIfToolFoldsChanged(caller: "toolFold-turnEnd")
                    }
                }
                .store(in: &subscriptions)

            vm.toolFoldSeparatorSignal
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.resnapshotIfToolFoldsChanged(caller: "toolFold-requestEnd")
                }
                .store(in: &subscriptions)

            Publishers.CombineLatest4(
                vm.$isProcessing, vm.$autoRetryAttempt,
                vm.$autoRetryCountdown, vm.$canResume
            )
            .removeDuplicates { a, b in a.0 == b.0 && a.1 == b.1 && a.2 == b.2 && a.3 == b.3 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLastCellBridge() }
            .store(in: &subscriptions)


            vm.$isCompacting
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] isCompacting in
                    guard let self, !isCompacting else { return }
                    if let msgs = self.vm?.messages { self.applySnapshot(messages: msgs, caller: "bind6-compact") }
                    self.reconfigureVisibleCells()
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: .fontSettingsMessageBaseChanged)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.vm?.invalidateAttributedStringCaches()
                    self.reconfigureAllCells()
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(
                for: UIApplication.didReceiveMemoryWarningNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    let dropped = self.attrStringHeightCache.count
                    self.attrStringHeightCache.removeAll()
                    self.userBubbleHeightCache.removeAll()
                    if dropped > 0 {
                        self.heightCacheLogger.info("memory warning — dropped \(dropped) cached height(s)")
                    }
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    let len = self.liveContentLength()
                    self.contentLengthAtBackground = len
                    AppLogger(category: "FGLayout").info("[FGLayout] → background, snapshotLen=\(len)")
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    let currentLen = self.liveContentLength()
                    let bgLen = self.contentLengthAtBackground ?? currentLen
                    self.contentLengthAtBackground = nil
                    let accumulated = currentLen - bgLen
                    AppLogger(category: "FGLayout").info("[FGLayout] → foreground, bgLen=\(bgLen) currentLen=\(currentLen) accumulated=\(accumulated)")
                    guard accumulated != 0 else {
                        AppLogger(category: "FGLayout").info("[FGLayout] skip layout (content unchanged)")
                        return
                    }
                    Task { @MainActor in
                        await Task.yield()
                        guard UIApplication.shared.applicationState != .background else {
                            AppLogger(category: "FGLayout").info("[FGLayout] skip layout (re-backgrounded before yield)")
                            return
                        }
                        self.remeasureVisibleCells(reason: "foreground(delta=\(accumulated))")
                    }
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                        self?.probeTouchTargetsAfterForeground()
                    }
                }
                .store(in: &subscriptions)

            vm.blockContentFilledSignal
                .receive(on: DispatchQueue.main)
                .sink { [weak self] (messageId, blockId) in
                    guard let self,
                          let ds = self.dataSource else { return }
                    let item = MessageListItem.assistantBlock(messageId, blockId)
                    var snapshot = ds.snapshot()
                    let items = snapshot.itemIdentifiers
                    guard let idx = items.firstIndex(of: item) else { return }

                    if let layout = self.viewController?.messageListLayout {
                        let held = layout.cachedHeight(at: idx)
                        layout.invalidateHeight(at: idx)
                        if let held, held >= 4 {
                            layout.setMeasuredHeight(held, at: idx)
                        } else if let vm = self.vm {
                            let width = self.viewController?.collectionView.bounds.width ?? 390
                            layout.setEstimatedHeight(
                                Self.estimateItemHeight(item, messages: vm.messages, width: width), at: idx)
                        }
                    }

                    if let cv = self.viewController?.collectionView {
                        let ip = IndexPath(item: idx, section: 0)
                        (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                    }

                    snapshot.reconfigureItems([item])
                    ds.apply(snapshot, animatingDifferences: false)

                    if let cv = self.viewController?.collectionView {
                        let ip = IndexPath(item: idx, section: 0)
                        (cv.cellForItem(at: ip) as? SelfSizingCell)?.clearCachedHeight()
                    }

                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: .messageListNeedsResnapshot)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, let vm = self.vm else { return }
                    self.invalidateFooterHeightCaches()
                    self.applySnapshot(messages: vm.messages)
                }
                .store(in: &subscriptions)

            NotificationCenter.default.publisher(for: .userAskNotSentRegrouped)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, let vm = self.vm, !vm.isLoadingSession else { return }
                    if vm.streamingUIUpdatesSuspended {
                        self.hasPendingSnapshot = true
                        return
                    }
                    self.applySnapshot(messages: vm.messages, caller: "userAskNotSent")
                }
                .store(in: &subscriptions)
        }
}

// MARK: - [T-fg-touch-probe] Foreground touch probe

extension CollectionViewMessageListV3.Coordinator {
        /// Hit-tests the middle of every visible message text view and table and logs where the touch would
        /// land.
        func probeTouchTargetsAfterForeground() {
            guard UIApplication.shared.applicationState == .active,
                  let cv = viewController?.collectionView, let window = cv.window else { return }
            let listRect = cv.convert(cv.bounds, to: window)
            var samples: [ForegroundTouchProbe.Sample] = []
            for cell in cv.visibleCells {
                for (kind, target) in Self.touchProbeTargets(in: cell.contentView) {
                    guard samples.count < ForegroundTouchProbe.maxSamples else { break }
                    let visible = target.convert(target.bounds, to: window).intersection(listRect)
                    guard visible.width >= 8, visible.height >= 8 else { continue }
                    let point = CGPoint(x: visible.midX, y: visible.midY)
                    let hit = window.hitTest(point, with: nil)
                    let inCell = target.convert(target.bounds, to: cell)
                    samples.append(ForegroundTouchProbe.Sample(
                        kind: kind,
                        hitInsideTarget: hit.map { $0 === target || $0.isDescendant(of: target) } ?? false,
                        hitChain: Self.classChain(of: hit),
                        nonInteractiveAncestor: Self.firstNonInteractive(from: target, upTo: window),
                        activeRecognizers: Self.activeRecognizers(from: target, upTo: window, list: cv),
                        overflowBelowCell: max(0, inCell.maxY - cell.bounds.maxY)))
                }
            }
            let windowRecognizers = (window.gestureRecognizers ?? [])
                .filter { $0.state == .began || $0.state == .changed }
                .map { "\(type(of: $0)):state=\($0.state.rawValue)" }
            let responder = UIResponder.psycheCurrentFirstResponder().map { String(describing: type(of: $0)) }
            var top = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            let presented = top === window.rootViewController ? nil : top.map { String(describing: type(of: $0)) }
            for line in ForegroundTouchProbe.summarize(samples: samples, windowRecognizers: windowRecognizers,
                                                       firstResponder: responder, presented: presented) {
                AppLogger(category: "FGTouch").info(line)
            }
        }

        private static func touchProbeTargets(in root: UIView) -> [(ForegroundTouchProbe.Kind, UIView)] {
            var found: [(ForegroundTouchProbe.Kind, UIView)] = []
            var stack: [UIView] = [root]
            while let v = stack.popLast(), found.count < ForegroundTouchProbe.maxSamples {
                if v.isHidden || v.alpha < 0.01 { continue }
                if v is SelectableMarkdownTextView { found.append((.text, v)) }
                if v is TableScrollView { found.append((.table, v)) }
                stack.append(contentsOf: v.subviews)
            }
            return found
        }

        private static func classChain(of view: UIView?) -> [String] {
            var chain: [String] = []
            var v = view
            while let cur = v, chain.count < 4 {
                chain.append(String(describing: type(of: cur)))
                v = cur.superview
            }
            return chain
        }

        private static func firstNonInteractive(from view: UIView, upTo window: UIWindow) -> String? {
            var v: UIView? = view
            while let cur = v, cur !== window {
                if !cur.isUserInteractionEnabled { return String(describing: type(of: cur)) }
                v = cur.superview
            }
            return nil
        }

        /// Recognizers that can keep a new long-press or pan from starting: any on the path still mid-gesture
        /// (.began / .changed with no finger down), a disabled one on the target itself, and a disabled list
        /// pan.
        private static func activeRecognizers(from view: UIView, upTo window: UIWindow,
                                              list: UICollectionView) -> [String] {
            var notes: [String] = []
            var v: UIView? = view
            while let cur = v, cur !== window {
                for gr in cur.gestureRecognizers ?? [] {
                    let stuck = gr.state == .began || gr.state == .changed
                    let byDesign = (cur as? UIScrollView).map { !$0.isScrollEnabled && ($0.panGestureRecognizer === gr || String(describing: type(of: gr)).contains("DelayedTouchesBegan")) } ?? false
                    let disabledHere = !gr.isEnabled && cur === view && !byDesign
                    let listPanOff = !gr.isEnabled && gr === list.panGestureRecognizer
                    guard stuck || disabledHere || listPanOff else { continue }
                    notes.append("\(type(of: cur)).\(type(of: gr)):\(gr.isEnabled ? "state=\(gr.state.rawValue)" : "disabled")")
                }
                v = cur.superview
            }
            return notes
        }
}

private extension UIResponder {
    private static weak var psycheProbeFound: UIResponder?
    @objc private func psycheProbeCapture(_ sender: Any?) { UIResponder.psycheProbeFound = self }
    static func psycheCurrentFirstResponder() -> UIResponder? {
        psycheProbeFound = nil
        UIApplication.shared.sendAction(#selector(psycheProbeCapture(_:)), to: nil, from: nil, for: nil)
        return psycheProbeFound
    }
}

// BEGIN ForegroundTouchProbe
/// Turns the foreground hit-test samples into log lines: one "ok" line when every target takes its own
/// touch, otherwise one WARN line per blocked target naming what took the touch instead.
enum ForegroundTouchProbe {
    static let maxSamples = 12

    enum Kind: String { case text, table }

    struct Sample {
        let kind: Kind
        /// The hit test at the target's visible middle landed on it or inside it.
        let hitInsideTarget: Bool
        /// The view the hit test returned, then up to three ancestors.
        let hitChain: [String]
        /// First view from the target up whose user interaction is off.
        let nonInteractiveAncestor: String?
        /// Disabled or mid-gesture recognizers between the target and the window.
        let activeRecognizers: [String]
        /// How far the target hangs below its cell (touches there miss it).
        let overflowBelowCell: CGFloat
    }

    static func summarize(samples: [Sample], windowRecognizers: [String], firstResponder: String?,
                          presented: String? = nil) -> [String] {
        let blocked = samples.filter { !$0.hitInsideTarget || $0.nonInteractiveAncestor != nil }
        let texts = samples.filter { $0.kind == .text }.count
        let tables = samples.count - texts
        var lines: [String] = []
        let head = "[FGTouch] foreground probe: \(samples.count) target(s) (text=\(texts) table=\(tables)), blocked=\(blocked.count)"
            + ", firstResponder=\(firstResponder ?? "none")"
            + (presented.map { ", presented=\($0)" } ?? "")
            + (windowRecognizers.isEmpty ? "" : ", windowRecognizers=[\(windowRecognizers.joined(separator: ","))]")
        lines.append(blocked.isEmpty && windowRecognizers.isEmpty ? head + " - ok" : head)
        for s in samples {
            let notes = blockNotes(s)
            guard !notes.isEmpty else { continue }
            lines.append("[FGTouch] WARN \(s.kind.rawValue) " + notes.joined(separator: " "))
        }
        return lines
    }

    private static func blockNotes(_ s: Sample) -> [String] {
        var notes: [String] = []
        if !s.hitInsideTarget { notes.append("hit=\(s.hitChain.isEmpty ? "nil" : s.hitChain.joined(separator: "<"))") }
        if let off = s.nonInteractiveAncestor { notes.append("interactionOff=\(off)") }
        if !s.activeRecognizers.isEmpty { notes.append("recognizers=[\(s.activeRecognizers.joined(separator: ","))]") }
        if s.overflowBelowCell >= 1 { notes.append("overflowBelowCell=\(Int(s.overflowBelowCell))pt") }
        return notes
    }
}
// END ForegroundTouchProbe
