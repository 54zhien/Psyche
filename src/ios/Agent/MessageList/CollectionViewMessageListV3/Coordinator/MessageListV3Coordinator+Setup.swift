//
//  MessageListV3Coordinator+Setup.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  attach(to:vm:): wires the collection view, diffable data source, cell
//  registrations, layout callbacks and the sheet presenters overlay.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +Setup" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// [split seam] `Section` below means CollectionViewMessageListV3.Section, which
/// was in scope inside the enclosing `extension CollectionViewMessageListV3`;
/// here it would resolve to SwiftUI.Section.
private typealias Section = CollectionViewMessageListV3.Section

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Setup

        func attach(to vc: MessageListViewController, vm: AIChatViewModel) {
            self.viewController = vc
            vc.onTranscriptVisibilityChange = { [weak self] visible in
                self?.transcriptVisibilityChanged(visible)
            }
            // Follow the actual viewport through keyboard and accessory changes.
            // scrollToBottomNow preserves the reading position while browsing.
            vc.onViewportChange = { [weak self] in
                guard let self, !self.transcriptHidden, self.scrollMode == .autoScrolling,
                      let cv = self.viewController?.collectionView, !self.isInteracting(cv),
                      !self.isAnimatingScrollToBottom else { return false }
                self.scrollToBottomNow()
                return true
            }
            self.vm = vm
            vc.loadViewIfNeeded()
            guard let collectionView = vc.collectionView else { return }
            if #available(iOS 26.0, *), !replyOnly, !MacOS27GlassWorkaround.isActive {
                collectionView.topEdgeEffect.style = .soft
                collectionView.bottomEdgeEffect.style = .soft
                collectionView.bottomEdgeEffect.isHidden = vc.composerBlurHeight != nil
                vc.setContentScrollView(collectionView, for: .top)
                vc.setContentScrollView(collectionView, for: .bottom)
                vc.updateTopScrollEdgeVisibilityIfNeeded()
            }
            collectionView.delegate = self
            collectionView.prefetchDataSource = self
            // Disable UIKit's main-thread cell prefetch. Profile (Time Profiler)
            // showed -[UICollectionView _prefetchItemsForPrefetchingContext:]
            // chains through _createPreparedCellForItemAtIndexPath → +UIView
            // performWithoutAnimation → _checkForPreferredAttributesInView →
            // SelfSizingCell.preferredLayoutAttributesFitting →
            // UIHostingContentView.systemLayoutSizeFitting, eating ~44ms (30%)
            // of one main-thread sample for a single off-screen BIG-CELL.
            // That's the 2-3 frame hitch users perceive as a sudden stutter
            // right before scrolling exposes a large text/table cell.
            // Disabling prefetch lets cells be sized only when they actually
            // come on-screen. Heights are still pre-estimated via setEstimatedHeight
            // in applySnapshot / configureCell, so layout positions don't shift.
            collectionView.isPrefetchingEnabled = false
            // [T-rotate-scroll-jank] With prefetch off, the snapshot pass is
            // the only writer of row estimates - so it must run again when a
            // width change wipes them.
            vc.messageListLayout.onWidthCachesPurged = { [weak self] in
                self?.reseedHeightsAfterWidthPurge()
                // [T-in-chat-search] Rotation / split resize re-flows every row.
                self?.keepSearchMatchAfterWidthChange()
            }

            let wholeReg = UICollectionView.CellRegistration<WholeMessageCellV3, MessageListItem> {
                [weak self] cell, indexPath, item in
                self?.configureCell(cell, item: item, indexPath: indexPath)
            }
            let blockReg = UICollectionView.CellRegistration<AssistantBlockCellV3, MessageListItem> {
                [weak self] cell, indexPath, item in
                self?.configureCell(cell, item: item, indexPath: indexPath)
            }
            let footerReg = UICollectionView.CellRegistration<AssistantFooterCellV3, MessageListItem> {
                [weak self] cell, indexPath, item in
                self?.configureCell(cell, item: item, indexPath: indexPath)
            }
            let toolGroupReg = UICollectionView.CellRegistration<ToolGroupCellV3, MessageListItem> {
                [weak self] cell, indexPath, item in
                self?.configureCell(cell, item: item, indexPath: indexPath)
            }

            dataSource = UICollectionViewDiffableDataSource<Section, MessageListItem>(
                collectionView: collectionView
            ) { cv, indexPath, item in
                switch item {
                case .wholeMessage:
                    return cv.dequeueConfiguredReusableCell(using: wholeReg, for: indexPath, item: item)
                case .assistantBlock:
                    return cv.dequeueConfiguredReusableCell(using: blockReg, for: indexPath, item: item)
                case .assistantFooter:
                    return cv.dequeueConfiguredReusableCell(using: footerReg, for: indexPath, item: item)
                case .toolGroup:
                    return cv.dequeueConfiguredReusableCell(using: toolGroupReg, for: indexPath, item: item)
                }
            }

            // Install sheet overlay (outside UIHostingConfiguration cell tree)
            if sheetOverlayHost == nil {
                let overlay = SheetOverlayView(toolPresenter: sheetPresenter, compactPresenter: compactSummaryPresenter)
                let host = MessageListSheetOverlayHost(rootView: overlay)
                host.view.backgroundColor = .clear
                host.view.isUserInteractionEnabled = true
                host.view.frame = .zero
                vc.addChild(host)
                vc.view.addSubview(host.view)
                host.didMove(toParent: vc)
                sheetOverlayHost = host

                sheetPresenter.onDismiss = { [weak self] in
                    self?.flushPendingSnapshotIfNeeded(caller: "sheetDismiss")
                }
            }

            // ContentSize KVO — pin to bottom during autoScrolling
            contentSizeObservation = collectionView.observe(\.contentSize, options: [.new, .old]) {
                [weak self] cv, change in
                guard let self, !self.isFlushing else { return }
                let newH = change.newValue?.height ?? 0
                let oldH = change.oldValue?.height ?? 0
                guard newH != oldH else { return }
                let delta = newH - oldH
                #if DEBUG
                // [T-scroll-jitter-fold-diag] Content size changes with the scroll
                // state they hit (a shrink while the finger is down / decelerating
                // is what reads as a shake).
                if ScrollMetricsRecorder.shared.isEnabled {
                    ScrollMetricsRecorder.shared.record(kind: "csz", a: Double(oldH), b: Double(newH),
                        pos: self.scrollStateTag(cv), offset: Double(cv.contentOffset.y))
                }
                #endif

                self.vm?.contentSizeDeltaSignal.send(delta)
                if self.clampAfterSessionLoad && Date() >= self.clampDeadline {
                    self.clampAfterSessionLoad = false
                }
                self.reconcileContentChange(in: cv, shrinking: delta < 0)
            }

            bindViewModel(vm)
        }
}

/// The existing child host forwards appearance events for the UIKit list.
private final class MessageListSheetOverlayHost: UIHostingController<SheetOverlayView> {
    private weak var scrollEdgeOwner: UIViewController?
    private weak var previousTopScrollView: UIScrollView?
    private weak var previousBottomScrollView: UIScrollView?
    private weak var transcriptScrollView: UIScrollView?
    private var collectionView: UICollectionView? {
        (parent as? MessageListViewController)?.collectionView
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, let collectionView {
            bindScrollEdges(to: collectionView)
            // Bind before the push transition starts and let the list engage the native edge
            // effect on its first laid-out frame, instead of only after `viewDidAppear`.
            (parent as? MessageListViewController)?.updateTopScrollEdgeVisibilityIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, let collectionView {
            bindScrollEdges(to: collectionView)
            if let list = parent as? MessageListViewController {
                list.updateTopScrollEdgeVisibilityIfNeeded()
            } else {
                collectionView.settlePsycheScrollEdgeEffect()
            }
        }
    }

    @available(iOS 26.0, *)
    private func bindScrollEdges(to collectionView: UICollectionView) {
        guard (parent as? MessageListViewController)?.usesConversationHeader != true,
              let owner = navigationController?.topViewController,
              let ownerView = owner.viewIfLoaded,
              collectionView.isDescendant(of: ownerView) else { return }
        let needsTop = owner.contentScrollView(for: .top) !== collectionView
        let needsBottom = owner.contentScrollView(for: .bottom) !== collectionView
        guard needsTop || needsBottom else { return }
        if scrollEdgeOwner !== owner {
            scrollEdgeOwner = owner
            previousTopScrollView = owner.contentScrollView(for: .top)
            previousBottomScrollView = owner.contentScrollView(for: .bottom)
        }
        transcriptScrollView = collectionView
        if needsTop {
            owner.setContentScrollView(collectionView, for: .top)
        }
        if needsBottom {
            owner.setContentScrollView(collectionView, for: .bottom)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if #available(iOS 26.0, *),
           let owner = scrollEdgeOwner, let list = transcriptScrollView {
            if owner.contentScrollView(for: .top) === list {
                owner.setContentScrollView(previousTopScrollView, for: .top)
            }
            if owner.contentScrollView(for: .bottom) === list {
                owner.setContentScrollView(previousBottomScrollView, for: .bottom)
            }
        }
        scrollEdgeOwner = nil
        previousTopScrollView = nil
        previousBottomScrollView = nil
        transcriptScrollView = nil
    }
}
