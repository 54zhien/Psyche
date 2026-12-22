//
//  MessageListV3Coordinator+Setup.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// [split seam] `Section` below means CollectionViewMessageListV3.
private typealias Section = CollectionViewMessageListV3.Section

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Setup

        func attach(to vc: MessageListViewController, vm: AIChatViewModel) {
            self.viewController = vc
            self.vm = vm
            vc.loadViewIfNeeded()
            guard let collectionView = vc.collectionView else { return }
            if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
                collectionView.topEdgeEffect.style = .soft
                collectionView.bottomEdgeEffect.style = .soft
                collectionView.bottomEdgeEffect.isHidden = vc.composerBlurHeight != nil
                vc.setContentScrollView(collectionView, for: .top)
                vc.setContentScrollView(collectionView, for: .bottom)
                vc.updateTopScrollEdgeVisibilityIfNeeded()
            }
            collectionView.delegate = self
            collectionView.prefetchDataSource = self
            collectionView.isPrefetchingEnabled = false
            vc.messageListLayout.onWidthCachesPurged = { [weak self] in
                self?.reseedHeightsAfterWidthPurge()
                self?.keepSearchMatchAfterWidthChange()
            }

            let wholeReg = UICollectionView.CellRegistration<WholeMessageCellV3, MessageListItem> {
                [weak self] cell, indexPath, item in
                self?.configureCell(cell, item: item, indexPath: indexPath)
            }
            let headerReg = UICollectionView.CellRegistration<AssistantHeaderCellV3, MessageListItem> {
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
                case .assistantHeader:
                    return cv.dequeueConfiguredReusableCell(using: headerReg, for: indexPath, item: item)
                case .assistantBlock:
                    return cv.dequeueConfiguredReusableCell(using: blockReg, for: indexPath, item: item)
                case .assistantFooter:
                    return cv.dequeueConfiguredReusableCell(using: footerReg, for: indexPath, item: item)
                case .toolGroup:
                    return cv.dequeueConfiguredReusableCell(using: toolGroupReg, for: indexPath, item: item)
                }
            }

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

            contentSizeObservation = collectionView.observe(\.contentSize, options: [.new, .old]) {
                [weak self] cv, change in
                guard let self, !self.isFlushing else { return }
                let newH = change.newValue?.height ?? 0
                let oldH = change.oldValue?.height ?? 0
                guard newH != oldH else { return }
                let delta = newH - oldH
                #if DEBUG
                if ScrollMetricsRecorder.shared.isEnabled {
                    ScrollMetricsRecorder.shared.record(kind: "csz", a: Double(oldH), b: Double(newH),
                        pos: self.scrollStateTag(cv), offset: Double(cv.contentOffset.y))
                }
                #endif

                if self.clampAfterSessionLoad {
                    let maxOff = max(0, newH - cv.bounds.height + cv.adjustedContentInset.bottom)
                    if maxOff > 0 { cv.contentOffset.y = maxOff }
                    if Date() >= self.clampDeadline {
                        self.clampAfterSessionLoad = false
                    }
                    self.vm?.contentSizeDeltaSignal.send(delta)
                    return
                }

                if delta > 0 && self.scrollMode == .autoScrolling {
                    self.absorbPendingComposerShrink(caller: "contentSizeKVO")
                    if self.isAnimatingScrollToBottom {
                        self.scheduleCoalescedScroll()
                    } else {
                        let maxOff = newH - cv.bounds.height + cv.adjustedContentInset.bottom
                        if maxOff > 0 {
                            if cv.isTracking || cv.isDecelerating {
                                AppLogger(category: "StreamDiag").info("[KVO] ⚠️ PIN-WHILE-SCROLLING contentSize grew +\(String(format: "%.0f", delta)) offset \(String(format: "%.0f", cv.contentOffset.y))→\(String(format: "%.0f", maxOff)) tracking=\(cv.isTracking) decel=\(cv.isDecelerating) — MODE SHOULD BE userBrowsing")
                            }
                            cv.contentOffset.y = max(cv.contentOffset.y, maxOff)
                        }
                    }
                } else if delta > 0 && self.scrollMode == .userBrowsing {
                    AppLogger(category: "StreamDiag").info("[KVO] contentSize grew +\(String(format: "%.0f", delta)) IN BROWSE MODE — no pin. offset=\(String(format: "%.0f", cv.contentOffset.y)) tracking=\(cv.isTracking) decel=\(cv.isDecelerating)")
                } else if delta < 0 && self.scrollMode == .autoScrolling {
                    let maxOff = max(0, newH - cv.bounds.height + cv.adjustedContentInset.bottom)
                    if cv.contentOffset.y > maxOff && !cv.isDecelerating {
                        cv.contentOffset.y = maxOff
                    }
                } else if delta < 0 && self.scrollMode != .autoScrolling {
                    let maxOff = max(0, newH - cv.bounds.height + cv.adjustedContentInset.bottom)
                    if cv.contentOffset.y > maxOff && !cv.isTracking && !cv.isDecelerating {
                        cv.contentOffset.y = maxOff
                    }
                }
                if self.settleJustFinished && delta < -1 && !cv.isTracking && !cv.isDecelerating {
                    let maxOff = max(0, newH - cv.bounds.height + cv.adjustedContentInset.bottom)
                    if cv.contentOffset.y > maxOff {
                        AppLogger(category: "Settle").debug("[Settle] POST-SETTLE SHRINK clamp offset \(String(format: "%.1f→%.1f", cv.contentOffset.y, maxOff)) contentSize \(String(format: "%.1f→%.1f", oldH, newH))")
                        UIView.performWithoutAnimation {
                            cv.contentOffset.y = maxOff
                        }
                    }
                }
                self.vm?.contentSizeDeltaSignal.send(delta)

                self.applySubViewportCompensation(caller: "contentSizeKVO")

                if let vm = self.vm {
                    let nb = self.isNearBottom()
                    if vm.isNearBottom != nb {
                        vm.isNearBottom = nb
                    }
                }
                self.syncScrollFlags()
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
        guard let owner = navigationController?.topViewController,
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
