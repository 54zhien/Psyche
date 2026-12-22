//
//  MessageListInfrastructure.swift
//  Psyche
//

import Combine
import SwiftUI
import UIKit

// MARK: - MessageListItem

/// Item identifier for the diffable data source.
enum MessageListItem: Hashable {
    /// A complete user message, compact divider, or system info message.
    case wholeMessage(UUID)
    /// The "sparkles Psyche" label row at the top of an assistant turn.
    case assistantHeader(UUID)
    /// A single AssistantBlock within an assistant turn.
    case assistantBlock(UUID, UUID)
    /// Footer area: typing indicator, error, resume, usage.
    case assistantFooter(UUID)
    /// The "Ran N tools" row standing in for a folded run of tool blocks (see ToolFoldPlanner).
    case toolGroup(UUID, UUID)

    /// The message ID this item belongs to.
    var messageId: UUID {
        switch self {
        case .wholeMessage(let id), .assistantHeader(let id),
             .assistantFooter(let id): return id
        case .assistantBlock(let msgId, _), .toolGroup(let msgId, _): return msgId
        }
    }
}


// MARK: - Self-Sizing Cell

/// A plain UICollectionViewCell that correctly reports its preferred size for UIHostingConfiguration
/// content with custom layouts.
class SelfSizingCell: UICollectionViewCell {
    /// Clip content to cell bounds so SwiftUI content does not visually overflow into adjacent cells during
    /// the brief window between content update and layout re-measurement (text drift onto tool capsule
    /// bug).
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        contentView.clipsToBounds = true
    }

    /// Incremented each time contentConfiguration is applied.
    private var configGeneration: UInt = 0

    /// Last successfully computed height - used as fallback when self-sizing is skipped (e.g. during
    /// bounds-change passes) to avoid re-entering SwiftUI's view graph and triggering a geometry observer
    /// race.
    private var lastComputedHeight: CGFloat?

    /// The width at which `lastComputedHeight` was measured.
    private var lastComputedWidth: CGFloat?

    /// CACurrentMediaTime() of the last successful self-measure.
    private var lastMeasureMediaTime: CFTimeInterval?

    /// Pre-seeded height from the layout's content-keyed real-height memo, set in `configureCell` AFTER
    /// `applyContentConfiguration` for a cell whose content was already measured on a previous appearance.
    private var seededHeight: CGFloat?
    private var seededWidth: CGFloat?

    /// Stable content key for the item this cell currently hosts, set by configureCell.
    var contentKey: String?

    /// Set by configureCell: this cell hosts a text block with visible content.
    var rendersNonEmptyText = false

    #if DEBUG
    /// Stable content-hash identity (set by configureCell while recording) - lets measure events be grouped
    /// into a per-cell height trajectory across message-object regenerations.
    var metricsTag: String?
    #endif

    /// Seed the cell with a previously-measured real height so its first self-size after reuse
    /// short-circuits without re-entering SwiftUI's layout.
    func seedMeasuredHeight(_ height: CGFloat, width: CGFloat) {
        guard height >= 4, width > 1 else { return }
        seededHeight = height
        seededWidth = width
    }

    /// Track configuration changes without overriding the property
    /// (UICollectionViewCell.contentConfiguration is declared in an extension on newer SDKs and cannot be
    /// overridden).
    func applyContentConfiguration(_ config: any UIContentConfiguration) {
        contentConfiguration = config
        configGeneration &+= 1
        lastComputedHeight = nil
        lastComputedWidth = nil
        lastMeasureMediaTime = nil
        seededHeight = nil
        seededWidth = nil
    }

    private static let sizingLogger = AppLogger(category: "CellSizing")

    private static var dedupHits: Int = 0
    private static var dedupLastFlush: CFTimeInterval = 0
    private static var broadHits: Int = 0
    private static var broadLastFlush: CFTimeInterval = 0

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        if let cached = lastComputedHeight,
           let cachedW = lastComputedWidth,
           abs(layoutAttributes.size.width - cachedW) < 1 {
            let copy = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
            copy.size.width = cachedW
            copy.size.height = cached
            Self.dedupHits &+= 1
            let now = CACurrentMediaTime()
            if now - Self.dedupLastFlush > 1.0 {
                AppLogger(category: "ScrollStall").debug("[CACHE-DEDUP] last1s hits=\(Self.dedupHits)")
                Self.dedupHits = 0
                Self.dedupLastFlush = now
            }
            return copy
        }

        guard superview is UICollectionView, window != nil, contentConfiguration != nil else {
            return layoutAttributes
        }

        if let cv = superview as? UICollectionView,
           let layout = cv.collectionViewLayout as? MessageListLayout {
            let item = layoutAttributes.indexPath.item
            let streamingActive = layout.hasActiveStreaming
            let isStreamingItem = streamingActive && layout.isStreamingCell(item)
            if layout.deferSelfSizing || streamingActive,
               !isStreamingItem,
               let cached = lastComputedHeight, let cachedW = lastComputedWidth,
               abs(layoutAttributes.size.width - cachedW) < 1 {
                let copy = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
                copy.size.width = cachedW
                copy.size.height = cached
                return copy
            }
        }

        if let sh = seededHeight, let sw = seededWidth,
           let cv = superview as? UICollectionView,
           abs(cv.bounds.width - sw) < 1 {
            seededHeight = nil
            seededWidth = nil
            lastComputedHeight = sh
            lastComputedWidth = layoutAttributes.size.width
            lastMeasureMediaTime = CACurrentMediaTime()
            #if DEBUG
            Self.sizingLogger.info("[MemoSeed] key=\(contentKey.map { Self.renderQualifiedKey($0, for: self) } ?? "-") h=\(String(format: "%.1f", sh)) w=\(String(format: "%.0f", sw)) — skipped systemLayoutSizeFitting")
            #endif
            let copy = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
            copy.size.height = sh
            return copy
        }

        var hostingSubtree: [UIView] = []
        Self.collectSubtree(self.contentView, into: &hostingSubtree)
        var superAttrs: UICollectionViewLayoutAttributes = layoutAttributes
        let superOk = noff_try_objc {
            withExtendedLifetime(hostingSubtree) {
                superAttrs = super.preferredLayoutAttributesFitting(layoutAttributes)
            }
        }
        if !superOk {
            Self.sizingLogger.info("[CellSizing] ⚠️ super.preferredLayoutAttributesFitting threw — using fallback height")
            if let cached = lastComputedHeight {
                let copy = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
                copy.size.height = cached
                return copy
            }
            return layoutAttributes
        }
        let attrs = superAttrs

        if let cached = lastComputedHeight,
           abs(layoutAttributes.size.width - attrs.size.width) < 1 {
            attrs.size.height = cached
            Self.broadHits &+= 1
            let now = CACurrentMediaTime()
            if now - Self.broadLastFlush > 1.0 {
                AppLogger(category: "ScrollStall").debug("[CACHE-BROAD] last1s hits=\(Self.broadHits)")
                Self.broadHits = 0
                Self.broadLastFlush = now
            }
            return attrs
        }

        let gen = configGeneration
        let targetSize = CGSize(width: layoutAttributes.size.width, height: UIView.layoutFittingCompressedSize.height)
        let start = CACurrentMediaTime()
        var fittingSize = CGSize(width: targetSize.width, height: attrs.size.height)
        let measureOk = noff_try_objc {
            withExtendedLifetime(hostingSubtree) {
                fittingSize = self.contentView.systemLayoutSizeFitting(
                    targetSize,
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel
                )
            }
        }
        if !measureOk {
            Self.sizingLogger.info("[CellSizing] ⚠️ systemLayoutSizeFitting threw — using fallback height \(String(format: "%.0f", attrs.size.height))")
            return attrs
        }
        let elapsed = (CACurrentMediaTime() - start) * 1000
        let sinceAppear = (CFAbsoluteTimeGetCurrent() - AIChatViewModel.onAppearTimestamp) * 1000
        let idx = (superview as? UICollectionView)?.indexPath(for: self)?.item ?? -1
        let est = layoutAttributes.size.height
        let fit = fittingSize.height
        #if DEBUG
        if let cv = superview as? UICollectionView {
            let phase = cv.isDecelerating ? "decel" : (cv.isTracking ? "drag" : "idle")
            ScrollMetricsRecorder.shared.record(
                kind: "measure", idx: idx, a: est, b: fit,
                key: contentKey ?? "",
                src: lastComputedHeight == nil ? "first" : "re",
                pos: phase, offset: cv.contentOffset.y,
                note: String(format: "%.1fms", elapsed) + " sv=\(superview != nil ? 1 : 0) win=\(window != nil ? 1 : 0)",
                tag: metricsTag ?? "")
        }
        #endif
        if elapsed >= 5 {
            Self.sizingLogger.info("[SessionLoad] sizing idx=\(idx) \(String(format: "%.1f", elapsed))ms T+\(String(format: "%.0f", sinceAppear))ms est=\(String(format: "%.0f", est))→\(String(format: "%.0f", fit))")
        }
        if elapsed > 50 {
            let cfg = self.contentConfiguration
            let cfgKind = cfg.map { String(describing: type(of: $0)) } ?? "nil"
            Self.sizingLogger.info("[CellSizing] ⚠️ SLOW MEASURE \(String(format: "%.0f", elapsed))ms idx=\(idx) width=\(String(format: "%.0f", layoutAttributes.size.width)) est=\(String(format: "%.0f", layoutAttributes.size.height))→\(String(format: "%.0f", fittingSize.height)) cfg=\(cfgKind)")
        }
        #if DEBUG
        if elapsed >= 3, let cv = superview as? UICollectionView, cv.isDecelerating || cv.isDragging {
            let cfgKind = self.contentConfiguration.map { String(describing: type(of: $0)) } ?? "nil"
            let phase = cv.isDecelerating ? "decel" : "drag"
            let firstTime = (lastComputedHeight == nil) ? "FIRST" : "recompute"
            Self.sizingLogger.info("[ScrollDecel][cell-measure] phase=\(phase) \(firstTime) idx=\(idx) cost=\(String(format: "%.1f", elapsed))ms est=\(String(format: "%.0f", est))→\(String(format: "%.0f", fit)) offset=\(String(format: "%.0f", cv.contentOffset.y)) cfg=\(cfgKind)")
        }
        #endif
        if layoutAttributes.size.height < 4 && fittingSize.height > 20 {
            Self.sizingLogger.info("[TextDrift] ⚠️ CELL GREW FROM ~0: idx=\(idx) \(String(format: "%.0f", layoutAttributes.size.height))→\(String(format: "%.0f", fittingSize.height))pt — potential text overlap during this transition")
        }
        guard configGeneration == gen else { return attrs }
        if rendersNonEmptyText, fittingSize.height < 4, layoutAttributes.size.height >= 4 {
            Self.sizingLogger.info("[TextDrift] kept idx=\(idx) held=\(String(format: "%.0f", layoutAttributes.size.height))pt — non-empty text measured \(String(format: "%.0f", fittingSize.height))pt (text view not laid out yet)")
            return layoutAttributes
        }
        #if DEBUG
        let proposed = layoutAttributes.size.height
        if proposed - fittingSize.height > 24, fittingSize.height > 4 {
            Self.sizingLogger.info(
                "[BottomGapDiag][stale-height] idx=\(idx) held=\(String(format: "%.1f", proposed)) "
                + "needs=\(String(format: "%.1f", fittingSize.height)) "
                + "excess=\(String(format: "%.1f", proposed - fittingSize.height))pt "
                + "key=\(contentKey ?? "-") — layout reserved more than the cell renders (blank strip)")
        }
        let delta = proposed - fittingSize.height
        if abs(delta) >= 4, fittingSize.height > 4, proposed > 4 {
            let approxLines = max(1, Int((fittingSize.height / 20).rounded()))
            Self.sizingLogger.info(
                "[BottomGapDiag][seed-drift] idx=\(idx) held=\(String(format: "%.1f", proposed)) "
                + "actual=\(String(format: "%.1f", fittingSize.height)) "
                + "delta=\(String(format: "%+.1f", delta))pt "
                + "approxLines=\(approxLines) perLine=\(String(format: "%+.2f", delta / CGFloat(approxLines)))pt "
                + "dir=\(delta > 0 ? "RESERVED-TOO-MUCH" : "LAID-OUT-SHORT") key=\(contentKey ?? "-")")
        }
        #endif
        attrs.size.height = fittingSize.height
        if fittingSize.height >= 4 {
            lastComputedHeight = fittingSize.height
            lastComputedWidth = layoutAttributes.size.width
            lastMeasureMediaTime = CACurrentMediaTime()
            if let key = contentKey,
               let cv = superview as? UICollectionView,
               let layout = cv.collectionViewLayout as? MessageListLayout {
                let renderKey = Self.renderQualifiedKey(key, for: self)
                layout.recordMeasuredHeight(forKey: renderKey, height: fittingSize.height, boundsWidth: cv.bounds.width)
                #if DEBUG
                AppLogger(category: "MemoWrite").info("[MemoWrite] key=\(renderKey) h=\(String(format: "%.1f", fittingSize.height)) w=\(String(format: "%.0f", cv.bounds.width))")
                #endif
            }
        }
        #if DEBUG
        let cellPtr = String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
        MessageListSnapshotCollector.captureIfEnabled(from: self, trigger: "cell.PLAF", triggerDetail: cellPtr)
        #endif
        return attrs
    }

    /// Recursively collect `view` and every descendant into `out`.
    private static func collectSubtree(_ view: UIView, into out: inout [UIView]) {
        out.append(view)
        for sub in view.subviews {
            collectSubtree(sub, into: &out)
        }
    }

    /// Append the block's current async-attachment render state to a content key.
    static func renderQualifiedKey(_ key: String, for cell: UIView) -> String {
        guard let signal = firstMarkdownRenderSignal(in: cell) else { return key }
        return "\(key):r\(signal)"
    }

    private static func firstMarkdownRenderSignal(in view: UIView) -> Int? {
        if let tv = view as? SelectableMarkdownTextView {
            return tv.asyncAttachmentRenderSignal()
        }
        for sub in view.subviews {
            if let s = firstMarkdownRenderSignal(in: sub) { return s }
        }
        return nil
    }

    /// Clear the cached computed height so the next preferredLayoutAttributesFitting call re-measures via
    /// systemLayoutSizeFitting instead of returning stale data.
    func clearCachedHeight() {
        lastComputedHeight = nil
        lastComputedWidth = nil
        lastMeasureMediaTime = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rendersNonEmptyText = false
        lastComputedHeight = nil
        lastComputedWidth = nil
        lastMeasureMediaTime = nil
        var subtree: [UIView] = []
        Self.collectSubtree(contentView, into: &subtree)
        for view in subtree {
            for interaction in view.interactions {
                (interaction as? UIContextMenuInteraction)?.dismissMenu()
            }
        }
    }
}

// MARK: - NoAnimationCollectionView

/// UICollectionView subclass that strips ALL UIKit implicit animations.
final class NoAnimationCollectionView: UICollectionView {
    /// Set to true while a diffable data source snapshot is being applied.
    var isApplyingSnapshot = false

    /// When true, non-snapshot programmatic layout passes (a streaming cell growing taller) animate only
    /// the contentOffset over a fixed 0.2s window so the viewport glides to the new bottom instead of
    /// snapping.
    var streamingGrowAnimationEnabled = true

    /// Reentrancy guard: the grow path calls `setContentOffset`, which can synchronously re-enter
    /// `layoutSubviews`.
    private var inStreamingGrowLayout = false

    /// Back-reference to the owning controller so a bounds-width change can front-load the visible-cell
    /// re-measure (prewarm) the same way rotation does.
    weak var owningViewController: MessageListViewController?

    /// Last bounds width the implementation prewarmed for.
    private var lastPrewarmedWidth: CGFloat = 0

    #if DEBUG
    /// [WatchdogProbe] previous bounds size - when this differs from the new bounds, UIKit goes down
    /// `_updateLayoutAttributesForExistingVisibleViewsFadingForBoundsChange`.
    private var lastBoundsSize: CGSize = .zero
    private static let watchdogProbe = AppLogger(category: "WatchdogProbe")
    #endif

    /// Set by the caller for exactly one `layoutIfNeeded()` made inside its own `UIView.animate`: that pass
    /// skips the `performWithoutAnimation` below so cell frames animate.
    var animatesNextLayoutPass = false

    override func layoutSubviews() {
        guard !isApplyingSnapshot else { return }
        guard UIApplication.shared.applicationState != .background else {
            return
        }
        guard window != nil else { return }

        #if DEBUG
        let newSize = bounds.size
        let widthChanged = abs(newSize.width - lastBoundsSize.width) > 0.5
        let heightChanged = abs(newSize.height - lastBoundsSize.height) > 0.5
        if widthChanged || heightChanged {
            let visibleCount = visibleCells.count
            Self.watchdogProbe.info("[WatchdogProbe][cv-bounds] \(widthChanged ? "W" : " ")\(heightChanged ? "H" : " ") old=\(Int(lastBoundsSize.width))x\(Int(lastBoundsSize.height)) new=\(Int(newSize.width))x\(Int(newSize.height)) visibleCells=\(visibleCount) tracking=\(isTracking ? 1 : 0) decel=\(isDecelerating ? 1 : 0)")
            lastBoundsSize = newSize
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        #endif

        let isStreamingNow = (collectionViewLayout as? MessageListLayout)?.streamingCellIndex != nil

        let scrollableRange = contentSize.height - bounds.height + adjustedContentInset.bottom
        let contentOverflowsViewport = scrollableRange > 1

        if animatesNextLayoutPass {
            super.layoutSubviews()
        } else if isTracking || isDecelerating {
            super.layoutSubviews()
        } else if streamingGrowAnimationEnabled, isStreamingNow, contentOverflowsViewport,
                  !isApplyingSnapshot, !inStreamingGrowLayout {
            inStreamingGrowLayout = true
            defer { inStreamingGrowLayout = false }

            let preOffset = contentOffset
            var finalOffset = preOffset
            UIView.performWithoutAnimation {
                super.layoutSubviews()
                finalOffset = self.contentOffset
            }
            let delta = finalOffset.y - preOffset.y
            if delta.isFinite && finalOffset.y.isFinite && abs(delta) > 0.5 {
                setContentOffset(preOffset, animated: false)
                UIView.animate(withDuration: 0.20,
                               delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.setContentOffset(finalOffset, animated: false)
                }
            } else if finalOffset != contentOffset {
                setContentOffset(finalOffset, animated: false)
            }
        } else {
            UIView.performWithoutAnimation {
                super.layoutSubviews()
            }
        }

        let w = bounds.width
        if w > 0, abs(w - lastPrewarmedWidth) > 0.5, !isTracking, !isDecelerating, !isApplyingSnapshot {
            lastPrewarmedWidth = w
            DispatchQueue.main.async { [weak self] in
                self?.owningViewController?.prewarmVisibleCellsAfterWidthChange()
            }
        }

        #if DEBUG
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        if elapsed >= 4, ScrollMetricsRecorder.shared.isEnabled {
            ScrollMetricsRecorder.shared.record(kind: "cvl", a: elapsed, b: Double(visibleCells.count),
                pos: isDecelerating ? "decel" : (isTracking ? "drag" : "idle"), offset: contentOffset.y)
        }
        if elapsed >= 200 {
            Self.watchdogProbe.warning("[WatchdogProbe][cv-layout] slow layoutSubviews elapsed=\(String(format: "%.1f", elapsed))ms visibleCells=\(visibleCells.count) bounds=\(Int(newSize.width))x\(Int(newSize.height)) widthChanged=\(widthChanged ? 1 : 0)")
        }
        #endif
    }

    /// Suppress UIKit's automatic scroll-to-first-responder when a UITextView inside a cell becomes first
    /// responder (e.g. long-press text selection).
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
    }

    /// Momentary lock: set to true only during becomeFirstResponder/resignFirstResponder to block UIKit's
    /// _adjustContentOffsetIfNecessary.
    var offsetLocked: Bool = false

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        if offsetLocked {
            let delta = abs(contentOffset.y - self.contentOffset.y)
            if delta > 1 {
                return
            }
        }
        super.setContentOffset(contentOffset, animated: animated)
    }

    /// Tracks whether a SelectableMarkdownTextView currently has an active text selection.
    var hasActiveTextSelection: Bool = false

    /// The message-list text view (if any) that is currently first responder.
    weak var trackedTextResponder: UIView?

    // MARK: - Text-selection edge auto-scroll

    /// Distance from the collection view's top/bottom edge within which a selection-handle drag triggers
    /// auto-scroll.
    private static let selectionAutoScrollEdgeInset: CGFloat = 80
    /// Per-tick scroll step at 60Hz (points). ~12pt/tick ≈ 720pt/s.
    private static let selectionAutoScrollStep: CGFloat = 12

    private var selectionAutoScrollLink: CADisplayLink?
    /// The live drag touch point, in this collection view's coordinate space, updated on every gesture
    /// `.changed`.
    private var selectionDragTouchPoint: CGPoint?

    /// Called by the active SelectableMarkdownTextView while its selection-handle drag is live (gesture
    /// `.began`/`.changed`). `touchPoint` is the current touch location in this collection view's
    /// coordinates.
    func updateSelectionAutoScroll(touchPoint: CGPoint) {
        selectionDragTouchPoint = touchPoint
        guard hasActiveTextSelection, selectionAutoScrollDirection(forTouchY: touchPoint.y) != 0 else {
            stopSelectionAutoScroll()
            return
        }
        if selectionAutoScrollLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(stepSelectionAutoScroll))
            link.add(to: .main, forMode: .common)
            selectionAutoScrollLink = link
        }
    }

    /// Stop the auto-scroll ticker - the drag gesture ended/cancelled, the selection cleared, or the touch
    /// moved out of the edge zone.
    func stopSelectionAutoScroll() {
        selectionAutoScrollLink?.invalidate()
        selectionAutoScrollLink = nil
        selectionDragTouchPoint = nil
        onAutoScrollStep = nil
    }

    /// Direction the list should scroll for a touch at `touchY`: -1 toward the top, +1 toward the bottom, 0
    /// if the touch is comfortably inside the page or the implementation're already at the content extreme
    /// in that direction.
    private func selectionAutoScrollDirection(forTouchY touchY: CGFloat) -> CGFloat {
        guard bounds.height > 0 else { return 0 }
        let topThreshold = bounds.minY + Self.selectionAutoScrollEdgeInset
        let bottomThreshold = bounds.maxY - Self.selectionAutoScrollEdgeInset
        if touchY < topThreshold {
            if contentOffset.y <= -adjustedContentInset.top + 0.5 { return 0 }
            return -1
        }
        if touchY > bottomThreshold {
            let maxOffset = max(-adjustedContentInset.top,
                                contentSize.height - bounds.height + adjustedContentInset.bottom)
            if contentOffset.y >= maxOffset - 0.5 { return 0 }
            return 1
        }
        return 0
    }

    @objc private func stepSelectionAutoScroll() {
        guard hasActiveTextSelection, let touchPoint = selectionDragTouchPoint else {
            stopSelectionAutoScroll(); return
        }
        let dir = selectionAutoScrollDirection(forTouchY: touchPoint.y)
        guard dir != 0 else { stopSelectionAutoScroll(); return }
        let maxOffset = max(-adjustedContentInset.top,
                            contentSize.height - bounds.height + adjustedContentInset.bottom)
        let proposed = contentOffset.y + dir * Self.selectionAutoScrollStep
        let clamped = min(max(proposed, -adjustedContentInset.top), maxOffset)
        guard abs(clamped - contentOffset.y) > 0.5 else { stopSelectionAutoScroll(); return }
        setContentOffset(CGPoint(x: contentOffset.x, y: clamped), animated: false)
        onAutoScrollStep?(touchPoint)
    }

    /// Set by the dragging text view: given the live touch point (in this collection view's space), extend
    /// the selection to the document position now under the touch after an auto-scroll step.
    var onAutoScrollStep: ((CGPoint) -> Void)?
}

// MARK: - MessageListViewController

final class MessageListViewController: UIViewController {
    var collectionView: UICollectionView!
    var messageListLayout: MessageListLayout!
    var composerBlurHeight: CGFloat? {
        didSet {
            if composerBlurHeight != oldValue { layoutComposerBlur() }
        }
    }
    private var composerBlurView: PsycheVariableBlurView?

    /// Extra vertical distance below the navigation bar that Apple's native iOS 26 `.hard` top scroll-edge
    /// host covers when top banners are visible.
    var topScrollEdgeExtensionHeight: CGFloat = 0 {
        didSet {
            guard abs(oldValue - topScrollEdgeExtensionHeight) > 0.5 else { return }
            updateTopScrollEdgeHostFrame()
        }
    }

    /// Vertical height above the bottom safe area covered by Apple's native iOS 26 `.soft` bottom
    /// scroll-edge host (matches composer + bottom bar).
    var bottomScrollEdgeExtensionHeight: CGFloat = 0 {
        didSet {
            guard abs(oldValue - bottomScrollEdgeExtensionHeight) > 0.5 else { return }
            updateBottomScrollEdgeHostFrame()
        }
    }

    private var topScrollEdgeHostView: UIView?
    private var topScrollEdgeHostSpacer: UIView?
    private var bottomScrollEdgeHostView: UIView?
    private var bottomScrollEdgeHostSpacer: UIView?

    /// One-shot iOS 26 settle state for the current appearance.
    private var scrollEdgeEffectEngaged = false
    private var scrollEdgeSettleScheduled = false
    /// Bounded retry counter for the first nudge (see `scheduleScrollEdgeEffectSettleIfNeeded`).
    private var scrollEdgeSettleAttempts = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        messageListLayout = MessageListLayout()
        messageListLayout.itemSpacing = 8
        let cv = NoAnimationCollectionView(frame: view.bounds, collectionViewLayout: messageListLayout)
        cv.owningViewController = self
        collectionView = cv
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .onDrag
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .automatic
        view.addSubview(collectionView)

        installTopScrollEdgeHostIfAvailable()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            prepareScrollEdgeEffectForAppearance()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            prepareScrollEdgeEffectForAppearance()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTopScrollEdgeHostFrame()
        updateBottomScrollEdgeHostFrame()
        layoutComposerBlur()
        if #available(iOS 26.0, *) {
            updateTopScrollEdgeVisibilityIfNeeded()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateTopScrollEdgeHostFrame()
        updateBottomScrollEdgeHostFrame()
        layoutComposerBlur()
        if #available(iOS 26.0, *) {
            updateTopScrollEdgeVisibilityIfNeeded()
        }
    }

    private func layoutComposerBlur() {
        guard isViewLoaded, let collectionView, let composerBlurHeight, composerBlurHeight > 0 else {
            composerBlurView?.isHidden = true
            return
        }

        let blur: PsycheVariableBlurView
        if let composerBlurView {
            blur = composerBlurView
        } else {
            blur = PsycheVariableBlurView(radius: 4, ramp: .composer)
            view.insertSubview(blur, aboveSubview: collectionView)
            composerBlurView = blur
        }

        let height = min(view.bounds.height, composerBlurHeight
                         + 12 + view.safeAreaInsets.bottom)
        blur.frame = CGRect(x: 0, y: view.bounds.maxY - height, width: view.bounds.width, height: height)
        blur.isHidden = height <= 0
    }

    /// Configures Apple's native iOS 26 `.soft` top and `.soft` bottom scroll-edge effects.
    private func installTopScrollEdgeHostIfAvailable() {
        guard #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive else { return }
        collectionView.topEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.isHidden = composerBlurHeight != nil
        setContentScrollView(collectionView, for: .top)
        setContentScrollView(collectionView, for: .bottom)

        let topHost = UIView(frame: .zero)
        topHost.backgroundColor = .clear
        topHost.isUserInteractionEnabled = false
        topHost.accessibilityElementsHidden = true

        let topSpacer = UIView(frame: .zero)
        topSpacer.backgroundColor = .clear
        topSpacer.isUserInteractionEnabled = false
        topSpacer.accessibilityElementsHidden = true
        topHost.addSubview(topSpacer)

        let topInteraction = UIScrollEdgeElementContainerInteraction()
        topInteraction.scrollView = collectionView
        topInteraction.edge = .top
        topHost.addInteraction(topInteraction)

        view.insertSubview(topHost, aboveSubview: collectionView)
        topScrollEdgeHostView = topHost
        topScrollEdgeHostSpacer = topSpacer
        updateTopScrollEdgeHostFrame()

        guard composerBlurHeight == nil else { return }
        let bottomHost = UIView(frame: .zero)
        bottomHost.backgroundColor = .clear
        bottomHost.isUserInteractionEnabled = false
        bottomHost.accessibilityElementsHidden = true

        let bottomSpacer = UIView(frame: .zero)
        bottomSpacer.backgroundColor = .clear
        bottomSpacer.isUserInteractionEnabled = false
        bottomSpacer.accessibilityElementsHidden = true
        bottomHost.addSubview(bottomSpacer)

        let bottomInteraction = UIScrollEdgeElementContainerInteraction()
        bottomInteraction.scrollView = collectionView
        bottomInteraction.edge = .bottom
        bottomHost.addInteraction(bottomInteraction)

        view.insertSubview(bottomHost, aboveSubview: collectionView)
        bottomScrollEdgeHostView = bottomHost
        bottomScrollEdgeHostSpacer = bottomSpacer
        updateBottomScrollEdgeHostFrame()
        updateTopScrollEdgeVisibilityIfNeeded()
    }

    /// Re-arms the iOS 26 scroll-edge settle for a new appearance.
    @available(iOS 26.0, *)
    private func prepareScrollEdgeEffectForAppearance() {
        guard !MacOS27GlassWorkaround.isActive else { return }
        scrollEdgeEffectEngaged = false
        scrollEdgeSettleAttempts = 0
        collectionView.topEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.style = .soft
        updateTopScrollEdgeVisibilityIfNeeded()
    }

    @available(iOS 26.0, *)
    func updateTopScrollEdgeVisibilityIfNeeded() {
        guard !MacOS27GlassWorkaround.isActive, let collectionView else { return }
        let topThreshold = -collectionView.adjustedContentInset.top + 2
        let shouldShow = collectionView.contentOffset.y > topThreshold
        if collectionView.topEdgeEffect.isHidden != !shouldShow {
            collectionView.topEdgeEffect.isHidden = !shouldShow
        }
        if let host = topScrollEdgeHostView {
            let extra = max(PsycheMetrics.Conversation.topFadeExtraHeight, topScrollEdgeExtensionHeight)
            host.isHidden = !shouldShow || extra <= 0.5 || host.frame.isEmpty
        }
        if shouldShow, !scrollEdgeEffectEngaged, !scrollEdgeSettleScheduled {
            scheduleScrollEdgeEffectSettleIfNeeded()
        }
    }

    /// Schedules the 1pt settle nudge for the first laid-out frame that has scrolled content.
    @available(iOS 26.0, *)
    private func scheduleScrollEdgeEffectSettleIfNeeded() {
        guard !MacOS27GlassWorkaround.isActive,
              !scrollEdgeEffectEngaged,
              !scrollEdgeSettleScheduled,
              let collectionView,
              collectionView.window != nil,
              collectionView.bounds.height > 0 else { return }
        let topThreshold = -collectionView.adjustedContentInset.top + 2
        guard collectionView.contentOffset.y > topThreshold else { return }
        scrollEdgeSettleScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let cv = self.collectionView, cv.window != nil else {
                    self.scrollEdgeSettleScheduled = false
                    return
                }
                self.updateTopScrollEdgeVisibilityIfNeeded()
                self.scrollEdgeSettleScheduled = false
                guard !self.scrollEdgeEffectEngaged, !cv.topEdgeEffect.isHidden else { return }
                if cv.settlePsycheScrollEdgeEffect() {
                    self.scrollEdgeEffectEngaged = true
                    self.scrollEdgeSettleAttempts = 0
                } else if self.scrollEdgeSettleAttempts < 60 {
                    self.scrollEdgeSettleAttempts += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, self.collectionView?.window != nil else { return }
                            self.updateTopScrollEdgeVisibilityIfNeeded()
                        }
                    }
                }
            }
        }
    }

    private func updateTopScrollEdgeHostFrame() {
        guard let host = topScrollEdgeHostView else { return }
        let extra = max(PsycheMetrics.Conversation.topFadeExtraHeight, topScrollEdgeExtensionHeight)
        guard extra > 0.5 else {
            host.isHidden = true
            return
        }
        let height = view.safeAreaInsets.top + extra
        let frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, height))
        if host.frame != frame {
            host.frame = frame
            topScrollEdgeHostSpacer?.frame = host.bounds
        }
        if #available(iOS 26.0, *) {
            updateTopScrollEdgeVisibilityIfNeeded()
        } else {
            host.isHidden = frame.isEmpty
        }
    }

    private func updateBottomScrollEdgeHostFrame() {
        guard let host = bottomScrollEdgeHostView else { return }
        let height = view.safeAreaInsets.bottom + max(0, bottomScrollEdgeExtensionHeight)
        let clampedHeight = min(view.bounds.height, max(0, height))
        let frame = CGRect(
            x: 0,
            y: view.bounds.height - clampedHeight,
            width: view.bounds.width,
            height: clampedHeight
        )
        if host.frame != frame {
            host.frame = frame
            bottomScrollEdgeHostSpacer?.frame = host.bounds
        }
        host.isHidden = clampedHeight <= 0.5
    }

    /// [RotationFix] Rotation handler - without this, on rotation the collection view resizes to the new
    /// width but its dequeued cells stay at the previous-orientation width.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self else { return }
            self.messageListLayout?.invalidateLayout()
            self.collectionView?.layoutIfNeeded()
        }, completion: { [weak self] _ in
            self?.prewarmVisibleCellsAfterWidthChange()
        })
    }

    /// Re-measure every currently-visible cell at the collection view's current width and warm the layout's
    /// height cache, so a subsequent scroll does not trigger a synchronous TextKit self-size per cell as it
    /// appears.
    func prewarmVisibleCellsAfterWidthChange() {
        guard let cv = collectionView else { return }
        for cell in cv.visibleCells {
            (cell as? SelfSizingCell)?.clearCachedHeight()
            _ = Self.invalidateTableAttachmentsInSubviews(of: cell)
        }
        messageListLayout?.invalidateLayout()
    }

    /// Recursively walks `view`'s subview tree to find every SelectableMarkdownTextView, then invalidates
    /// each TableAttachment in its text storage so the column-width cache (keyed by portrait width) is
    /// dropped.
    private static func invalidateTableAttachmentsInSubviews(of view: UIView) -> Int {
        var count = 0
        if let tv = view as? SelectableMarkdownTextView, let storage = tv.textStorage as? NSTextStorage, storage.length > 0 {
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
                if let table = value as? TableAttachment {
                    table.invalidateCachedLayoutForWidthChange()
                    count += 1
                    if let lm = tv.layoutManager as? PsycheLayoutManager {
                        lm.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                    }
                }
            }
            tv.setNeedsLayout()
            tv.invalidateIntrinsicContentSize()
        }
        for sub in view.subviews {
            count += invalidateTableAttachmentsInSubviews(of: sub)
        }
        return count
    }
}

// MARK: - Cell State Bridge

/// Per-message bridge.
final class CellStateBridgeV2: ObservableObject {
    @Published var isActiveMessage: Bool = false
    @Published var commandStartTime: Date?
    @Published var onStop: (() -> Void)?
    @Published var onRetry: (() -> Void)?
    @Published var onEdit: (() -> Void)?
    @Published var onDeleteFrom: (() -> Void)?
    @Published var onWithdraw: (() -> Void)?
    @Published var autoRetryAttempt: Int = 0
    @Published var autoRetryCountdown: Int = 0
    @Published var canResume: Bool = false
    @Published var onResume: (() -> Void)?
    @Published var onCompact: (() -> Void)?
    @Published var onForceSync: (() -> Void)?
    @Published var onShareMessages: (() -> Void)?
    /// Read this whole reply aloud from the start (clears in-progress TTS).
    @Published var onReadAloud: (() -> Void)?
    /// Speak an arbitrary text snippet (the selection-menu "Read Selection" action) via the Psyche TTS
    /// stack.
    @Published var onSpeakText: ((String) -> Void)?
    /// True while this reply is still streaming - disables "Read from Start".
    @Published var isStreaming: Bool = false
    @Published var showsReplyActions = false
    @Published var browserPool: BrowserTabPool?
    @Published var toolSnapshots: [ToolSnapshotItem] = []
    /// Tool detail sheet - owned by footer, triggered by block cells.
    @Published var detailBlock: AssistantBlock?
    /// Token usage visibility - toggled by double-tap on block cells, read by footer.
    @Published var showUsage: Bool = false
    @Published var usageContentVisible: Bool = false
    /// Compact summary - presented from overlay outside cell tree for animation.
    var onShowCompactSummary: ((String) -> Void)?
}
