import UIKit
import os

/// A custom UICollectionViewLayout for the chat message list that maintains cached cell heights across
/// layout invalidation cycles.
final class MessageListLayout: UICollectionViewLayout {
    // MARK: - Cross-thread cache protection
    //
    // [T-msglist-layout-cache-race] THREADING MODEL. UIKit invokes `prepare()`,
    // `shouldInvalidateLayout(...)`, `invalidationContext(...)` and the
    // `layoutAttributesFor*` accessors from its async-render/layout thread as
    // well as from main (the crashing Thread 15 in crash-20260722-100621 was
    // SwiftUICore render → CoreFoundation runloop → layout). The main thread
    // writes the caches while a snapshot applies, a cell self-sizes, or the
    // width purge runs. Swift Dictionaries/Sets/Arrays are not safe for that
    // concurrent read+write: a whole-dictionary replacement releases the old
    // heap buffer while the layout thread is reading it → SIGSEGV, and the
    // retain/release churn shows up as the main-thread AttributeGraph /
    // objc_destroyWeak hangs in crash-...-100532.
    //
    // Every mutable cache that both threads touch is therefore read and written
    // only inside `withLayoutCacheLock`. Writers that are main-thread by
    // construction assert it in Debug. `prepare()` builds its attributes in a
    // local array and publishes {itemAttributes, totalHeight, …} in one locked
    // assignment, so a concurrent reader sees either the previous complete
    // layout or the new one, never a half-built array.
    //
    // Cost: one unfair-lock acquisition per cache lookup in `prepare()` (~a few
    // thousand per full re-flow, sub-millisecond) and O(1) for an array/dictionary
    // value read. Deliberately NOT copied per prepare: a dictionary value copy
    // would share storage and force every subsequent streaming height write to
    // copy-on-write the whole dictionary. Streaming scroll stays allocation-free
    // for the caches.
    // Kept extractable for PsycheTests/Standalone/MessageListLayoutCacheLockTests.swift.
    // BEGIN MessageListLayoutCacheLock
    private var _layoutCacheLock = os_unfair_lock_s()

    @inline(__always)
    private func withLayoutCacheLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&_layoutCacheLock)
        defer { os_unfair_lock_unlock(&_layoutCacheLock) }
        return body()
    }

    /// Main-thread-by-construction writers use this so Debug catches a caller that starts dispatching a
    /// snapshot/cell-config pass off-main.
    @inline(__always)
    private func assertMainThreadWriter() {
        #if DEBUG
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
    }
    // END MessageListLayoutCacheLock

    /// Default estimated height for cells that haven't been measured yet.
    var estimatedItemHeight: CGFloat = 200

    /// Per-item estimated heights based on content analysis (text length, role, etc.).
    private var estimatedHeights: [Int: CGFloat] = [:]

    /// Pre-calculated heights from NSAttributedString.boundingRect() for completed text blocks.
    private var precalcHeights: [Int: CGFloat] = [:]

    func setEstimatedHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            guard heightCache[index] == nil else { return }
            estimatedHeights[index] = height
        }
    }

    func setPrecalcHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            guard heightCache[index] == nil else { return }
            precalcHeights[index] = height
        }
    }

    /// Drop a precalc that no longer describes the row - used for rows of a message that is still growing,
    /// whose content outruns any height computed at snapshot time.
    func clearPrecalcHeight(at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            precalcHeights.removeValue(forKey: index)
        }
    }

    /// When true, ALL self-sizing invalidation is deferred (heights stored in `deferredHeights`).
    var deferSelfSizing: Bool = false

    /// When true, `invalidationContext` will not set `contentOffsetAdjustment`.
    var suppressContentOffsetAdjustment: Bool = false

    /// Index of the actively streaming cell (set by Coordinator).
    private var _topAnchoredIndex: Int?
    var topAnchoredIndex: Int? {
        get {
            os_unfair_lock_lock(&_streamingLock)
            defer { os_unfair_lock_unlock(&_streamingLock) }
            return _topAnchoredIndex
        }
        set {
            os_unfair_lock_lock(&_streamingLock)
            _topAnchoredIndex = newValue
            os_unfair_lock_unlock(&_streamingLock)
        }
    }

    private var _streamingCellRanges: [Range<Int>] = []
    private var _streamingLock = os_unfair_lock_s()

    var streamingCellRanges: [Range<Int>] {
        get {
            os_unfair_lock_lock(&_streamingLock)
            defer { os_unfair_lock_unlock(&_streamingLock) }
            return _streamingCellRanges
        }
        set {
            os_unfair_lock_lock(&_streamingLock)
            _streamingCellRanges = newValue
            os_unfair_lock_unlock(&_streamingLock)
        }
    }

    /// Compat signal for "is anything streaming right now" (grow-animation gate in
    /// MessageListInfrastructure).
    var streamingCellIndex: Int? {
        os_unfair_lock_lock(&_streamingLock)
        defer { os_unfair_lock_unlock(&_streamingLock) }
        return _streamingCellRanges.last?.lowerBound
    }

    /// True while the list is auto-scroll-pinned to the bottom (scrollMode == .autoScrolling), set by the
    /// Coordinator.
    var isAutoScrollPinning: Bool = false

    /// Vertical spacing between cells.
    var itemSpacing: CGFloat = 0

    /// Read by `prepare()` off-main, rewritten by every snapshot apply, so it shares `_layoutCacheLock`
    /// with the height caches.
    private var _turnSpacingAfterIndices: Set<Int> = []

    func resetTurnSpacingAfterIndices() {
        assertMainThreadWriter()
        withLayoutCacheLock {
            _turnSpacingAfterIndices.removeAll(keepingCapacity: true)
        }
    }

    func insertTurnSpacingAfter(_ index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            _turnSpacingAfterIndices.insert(index)
        }
    }

    /// Cached heights keyed by item index.
    private var heightCache: [Int: CGFloat] = [:]

    /// Indices where GeometryReader has reported a precise height.
    private var geometryReaderConfirmed: Set<Int> = []

    /// Real measured heights keyed by a stable content key (messageId+blockId), not by item index.
    private var measuredHeightByContentKey: [String: (height: CGFloat, width: CGFloat)] = [:]

    /// Index → content key for the current snapshot, set by the Coordinator during snapshot application.
    private var contentKeyByIndex: [Int: String] = [:]

    /// Computed layout attributes for all items.
    private var itemAttributes: [UICollectionViewLayoutAttributes] = []

    /// Total content height (sum of all item heights).
    private var totalHeight: CGFloat = 0

    /// Net height change self-sizing has reported since the last `prepare()`, so `totalHeight` plus this is
    /// the content height those corrections produce, before the next re-flow.
    private var heightDeltaSincePrepare: CGFloat = 0

    /// Number of items at last prepare() call - used to detect insertions.
    private var lastItemCount: Int = 0

    // MARK: - Core Layout

    override var collectionViewContentSize: CGSize {
        let width = collectionView?.bounds.width ?? 0
        return CGSize(width: width, height: withLayoutCacheLock { totalHeight })
    }

    override func prepare() {
        let t0 = CACurrentMediaTime()
        super.prepare()
        guard let cv = collectionView else { return }

        let sectionCount = cv.numberOfSections
        let itemCount = sectionCount > 0 ? cv.numberOfItems(inSection: 0) : 0
        let width = cv.bounds.width
        guard width > 0 else {
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][prepare] SKIP width=0 bounds=\(cv.bounds) itemCount=\(itemCount)")
            return
        }

        var y: CGFloat = 0
        var attributes: [UICollectionViewLayoutAttributes] = []
        attributes.reserveCapacity(itemCount)
        var gapWithheld = false
        for i in 0..<itemCount {
            let ip = IndexPath(item: i, section: 0)
            let attrs = UICollectionViewLayoutAttributes(forCellWith: ip)
            let h: CGFloat = withLayoutCacheLock {
                heightCache[i] ?? precalcHeights[i] ?? estimatedHeights[i]
            } ?? estimatedItemHeight
            attrs.frame = CGRect(x: 0, y: y, width: width, height: h)
            attributes.append(attrs)
            y += h
            let isLast = (i + 1 == itemCount)
            let nextIsFooter = !isLast
                && (withLayoutCacheLock { contentKeyByIndex[i + 1]?.hasPrefix("f:") ?? false })
                && (withLayoutCacheLock { footerHugByIndex[i + 1] ?? true })
                && !isStreamingCell(i + 1)
            y += MessageRowGap.after(height: h, isLast: isLast, nextIsHuggingFooter: nextIsFooter,
                                     gapWithheldBefore: gapWithheld, spacing: itemSpacing)
            if h > 0 && withLayoutCacheLock({ _turnSpacingAfterIndices.contains(i) }) {
                y += PsycheMetrics.Conversation.compactGroupSpacing - itemSpacing
            }
            gapWithheld = nextIsFooter && h > 0
        }
        withLayoutCacheLock {
            itemAttributes = attributes
            totalHeight = y
            heightDeltaSincePrepare = 0
            lastItemCount = itemCount
        }
        let elapsed = (CACurrentMediaTime() - t0) * 1000
        Self.prepareCallCount &+= 1
        #if DEBUG
        ScrollMetricsRecorder.shared.record(
            kind: "prepare", a: Double(itemCount), b: y,
            offset: Double(collectionView?.contentOffset.y ?? 0),
            note: String(format: "%.1fms", elapsed))
        #endif
        if elapsed >= 5 {
            let (cacheCount, precalcCount, estCount) = withLayoutCacheLock {
                (heightCache.count, precalcHeights.count, estimatedHeights.count)
            }
            AppLogger(category: "ScrollStall").debug("[prepare] #\(Self.prepareCallCount) \(String(format: "%.1f", elapsed))ms items=\(itemCount) totalH=\(String(format: "%.0f", y)) cacheHits=\(cacheCount) precalc=\(precalcCount) est=\(estCount)")
        }
    }
    /// Counter for prepare() calls - useful to see invalidate frequency during scroll.
    private static var prepareCallCount: Int = 0

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let t0 = CACurrentMediaTime()
        let attributes = withLayoutCacheLock { itemAttributes }
        guard !attributes.isEmpty else { return nil }

        let prefetchMargin = rect.height * 0.5
        let expandedRect = CGRect(
            x: rect.minX,
            y: rect.minY - prefetchMargin,
            width: rect.width,
            height: rect.height + prefetchMargin * 2
        )

        var result: [UICollectionViewLayoutAttributes] = []
        for attrs in attributes {
            if attrs.frame.maxY < expandedRect.minY { continue }
            if attrs.frame.minY > expandedRect.maxY { break }
            result.append(attrs)
        }

        Self.lafeCallCount &+= 1
        let elapsed = (CACurrentMediaTime() - t0) * 1000
        if elapsed > Self.lafeSlowest { Self.lafeSlowest = elapsed }
        let now = CACurrentMediaTime()
        if now - Self.lafeLastFlush > 1.0 {
            AppLogger(category: "ScrollStall").debug("[LAFE] last1s fires=\(Self.lafeCallCount - Self.lafeBaseCount) slowest=\(String(format: "%.2f", Self.lafeSlowest))ms items=\(attributes.count) returned=\(result.count)")
            Self.lafeBaseCount = Self.lafeCallCount
            Self.lafeSlowest = 0
            Self.lafeLastFlush = now
        }

        return result
    }
    private static var lafeCallCount = 0
    private static var lafeBaseCount = 0
    private static var lafeSlowest: Double = 0
    private static var lafeLastFlush: CFTimeInterval = 0

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        withLayoutCacheLock {
            guard indexPath.item < itemAttributes.count else { return nil }
            return itemAttributes[indexPath.item]
        }
    }

    // MARK: - Self-Sizing Support

    /// Heights measured by preferredLayoutAttributesFitting while the user was scrolling.
    private var deferredHeights: [Int: CGFloat] = [:]

    /// Number of pending deferred heights (for diagnostics).
    var deferredHeightCount: Int { withLayoutCacheLock { deferredHeights.count } }

    /// Move deferred heights into the real cache.
    func applyDeferredHeights() {
        assertMainThreadWriter()
        let pending = withLayoutCacheLock { () -> [Int: CGFloat] in
            guard !deferredHeights.isEmpty else { return [:] }
            let p = deferredHeights
            deferredHeights = [:]
            return p
        }
        guard !pending.isEmpty else { return }
        let viewportTop = collectionView?.contentOffset.y ?? 0
        let viewportBottom = viewportTop + (collectionView?.bounds.height ?? 0)
        var aboveSum: CGFloat = 0, insideSum: CGFloat = 0, dropped = 0
        var detail: [String] = []
        for (idx, h) in pending {
            var applied = false
            var old: CGFloat = 0
            var frame: CGRect = .zero
            #if DEBUG
            var debugKey = ""
            var debugTag = ""
            #endif
            withLayoutCacheLock {
                old = heightCache[idx] ?? precalcHeights[idx] ?? estimatedHeights[idx] ?? estimatedItemHeight
                guard heightCache[idx] == nil || abs((heightCache[idx] ?? 0) - h) > 0.5 else { return }
                heightCache[idx] = h
                applied = true
                frame = idx < itemAttributes.count ? itemAttributes[idx].frame : .zero
                #if DEBUG
                debugKey = String(contentKeyByIndex[idx]?.prefix(2) ?? "")
                debugTag = metricsTagByIndex[idx] ?? ""
                #endif
            }
            guard applied else {
                dropped += 1
                continue
            }
            let delta = h - old
            let pos: String
            if frame.maxY <= viewportTop { pos = "above"; aboveSum += delta }
            else if frame.minY < viewportBottom { pos = "inside"; insideSum += delta }
            else { pos = "below" }
            if abs(delta) > 0.5 {
                detail.append("idx\(idx) \(pos) \(String(format: "%+.1f", delta)) (\(String(format: "%.0f", old))→\(String(format: "%.0f", h)))")
            }
            #if DEBUG
            ScrollMetricsRecorder.shared.record(
                kind: "flush", idx: idx, a: old, b: h,
                key: debugKey,
                pos: pos, offset: viewportTop,
                tag: debugTag)
            #endif
        }
        if !detail.isEmpty || dropped > 0 {
            AppLogger(category: "SettleJitter").info("[SettleJitter][flush] n=\(pending.count) dropped=\(dropped) aboveΣ=\(String(format: "%+.1f", aboveSum)) insideΣ=\(String(format: "%+.1f", insideSum)) :: \(detail.prefix(12).joined(separator: " | "))")
        }
    }

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> Bool {
        let index = preferredAttributes.indexPath.item
        let preferred = preferredAttributes.size.height
        let original = originalAttributes.size.height

        if deferSelfSizing {
            let hasCached = withLayoutCacheLock { heightCache[index] != nil }
            if hasCached {
                if preferred <= original + 0.5 {
                    if abs(preferred - original) > 0.5 {
                        withLayoutCacheLock { deferredHeights[index] = preferred }
                    }
                    if abs(preferred - original) > 30 {
                        AppLogger(category: "CellSizing").info("[CellSizing][DEFER-PARKED] idx=\(index) pref=\(String(format: "%.0f", preferred)) orig=\(String(format: "%.0f", original)) — deferSelfSizing, not growing, correction parked")
                    }
                    return false
                }
            } else {
            }
        }

        if withLayoutCacheLock({ geometryReaderConfirmed.contains(index) }) {
            if abs(preferred - original) > 30 {
                AppLogger(category: "CellSizing").info("[CellSizing][GR-IGNORED] idx=\(index) pref=\(String(format: "%.0f", preferred)) orig=\(String(format: "%.0f", original)) — geometryReaderConfirmed, self-sizing discarded")
            }
            return false
        }

        let delta = abs(preferred - original)

        let hasCachedHeight = withLayoutCacheLock { heightCache[index] != nil }
        let shouldInvalidate: Bool
        if hasCachedHeight {
            shouldInvalidate = delta > 2
        } else {
            shouldInvalidate = delta > 0.5
        }
        if shouldInvalidate && delta > 100 {
            AppLogger(category: "CellSizing").info("[CellSizing] INVALIDATE idx=\(index) delta=\(String(format: "%.0f", delta)) est=\(String(format: "%.0f", original)) → pref=\(String(format: "%.0f", preferred)) cached=\(hasCachedHeight)")
        }
        if shouldInvalidate {
            var total = 0
            var topStr = ""
            Self.invIdxCountsLock.lock()
            Self.invIdxCounts[index, default: 0] += 1
            let now = CACurrentMediaTime()
            if now - Self.invLastFlush > 1.0 {
                total = Self.invIdxCounts.values.reduce(0, +)
                let top = Self.invIdxCounts.sorted { $0.value > $1.value }.prefix(5)
                topStr = top.map { "idx\($0.key)×\($0.value)" }.joined(separator: " ")
                Self.invIdxCounts.removeAll(keepingCapacity: true)
                Self.invLastFlush = now
            }
            Self.invIdxCountsLock.unlock()
            if total > 0 {
                AppLogger(category: "ScrollStall").debug("[INV] last1s=\(total) cells top: \(topStr)")
            }
        }
        return shouldInvalidate
    }
    private static let invIdxCountsLock = NSLock()
    private static var invIdxCounts: [Int: Int] = [:]
    private static var invLastFlush: CFTimeInterval = 0

    override func invalidationContext(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutInvalidationContext {
        let ctx = super.invalidationContext(
            forPreferredLayoutAttributes: preferredAttributes,
            withOriginalAttributes: originalAttributes
        )

        let index = preferredAttributes.indexPath.item
        let oldHeight = originalAttributes.size.height
        let newHeight = preferredAttributes.size.height
        let delta = newHeight - oldHeight

        var estimateSrc = "def"
        withLayoutCacheLock {
            estimateSrc = heightCache[index] != nil ? "cache"
                : (precalcHeights[index] != nil ? "pre"
                : (estimatedHeights[index] != nil ? "est" : "def"))
        }
        withLayoutCacheLock {
            heightCache[index] = newHeight
            heightDeltaSincePrepare += delta
        }
        let contentKey = withLayoutCacheLock { contentKeyByIndex[index] }

        if let cv = collectionView {
            let cellTop = originalAttributes.frame.minY
            let viewportTop = cv.contentOffset.y
            let pos = originalAttributes.frame.maxY <= viewportTop ? "above"
                : (cellTop < viewportTop + cv.bounds.height ? "inside" : "below")
            #if DEBUG
            let phase = cv.isDecelerating ? "decel" : (cv.isTracking ? "drag" : "idle")
            ScrollMetricsRecorder.shared.record(
                kind: "inv", idx: index, a: oldHeight, b: newHeight,
                key: contentKey ?? "",
                src: estimateSrc, pos: pos, offset: viewportTop, note: phase,
                tag: withLayoutCacheLock { metricsTagByIndex[index] ?? "" })
            #endif
            if cv.isDecelerating, abs(delta) > 2 {
                AppLogger(category: "SettleJitter").info("[SettleJitter][decel-inv] idx=\(index) \(pos) Δ\(String(format: "%+.1f", delta)) (\(String(format: "%.0f", oldHeight))→\(String(format: "%.0f", newHeight))) key=\(contentKey?.prefix(2) ?? "??") src=\(estimateSrc) offset=\(String(format: "%.0f", viewportTop))")
            }
        }


        if let cv = collectionView, !cv.isTracking, !cv.isDecelerating, !suppressContentOffsetAdjustment {
            let cellTop = originalAttributes.frame.minY
            let cellBottom = originalAttributes.frame.maxY
            let viewportTop = cv.contentOffset.y
            let viewportBottom = viewportTop + cv.bounds.height
            if cellTop < viewportTop && cellBottom <= viewportTop {
                ctx.contentOffsetAdjustment = CGPoint(x: 0, y: delta)
            } else if cellTop >= viewportTop && cellTop < viewportBottom && !isStreamingCell(index)
                        && !ToggleAnchorMath.skipsVisibleCompensation(index: index, anchored: topAnchoredIndex) {
                ctx.contentOffsetAdjustment = CGPoint(x: 0, y: delta)
            } else if isStreamingCell(index) && isAutoScrollPinning && delta > 0 {
                let pinLine = viewportTop + cv.bounds.height - cv.adjustedContentInset.bottom
                let (contentHeight, pendingDelta) = withLayoutCacheLock {
                    (totalHeight, heightDeltaSincePrepare)
                }
                let glue = StreamGrowthPin.offsetAdjustment(
                    delta: delta, contentBottomAfter: contentHeight + pendingDelta, pinLine: pinLine)
                if glue > 0 {
                    ctx.contentOffsetAdjustment = CGPoint(x: 0, y: glue)
                }
            }
        }

        if abs(delta) > 0.5, !isStreamingCell(index),
           withLayoutCacheLock({ () -> Bool in
               guard !pendingFooterReflow else { return false }
               pendingFooterReflow = true
               return true
           }) {
            Self.reflowCount &+= 1
            let nowR = CACurrentMediaTime()
            if nowR - Self.reflowLastFlush > 1.0 {
                if Self.reflowCount > 0 {
                    AppLogger(category: "ScrollStall").info("[ReflowGap] last1s coalesced re-flows=\(Self.reflowCount) firstSettle=\(self.suppressContentOffsetAdjustment)")
                }
                Self.reflowCount = 0
                Self.reflowLastFlush = nowR
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.withLayoutCacheLock { self.pendingFooterReflow = false }
                self.invalidateLayout()
            }
        }

        return ctx
    }

    /// Coalescing flag so a burst of first- layout height corrections triggers a single prepare(), never
    /// one per cell.
    private var pendingFooterReflow = false

    /// Per-second counter proving the coalescing holds once the re-flow is no longer restricted to the
    /// first settle.
    private static var reflowCount = 0
    private static var reflowLastFlush: CFTimeInterval = 0

    /// True while any streaming cell range is active.
    var hasActiveStreaming: Bool { !streamingCellRanges.isEmpty }

    func isStreamingCell(_ index: Int) -> Bool {
        let ranges = streamingCellRanges
        if let last = ranges.last, index >= last.lowerBound { return true }
        return ranges.contains { $0.contains(index) }
    }

    // MARK: - Bounds Change

    // MARK: - Width-change cache purge (debounced)

    /// The width at which the height caches are currently valid.
    private var lastSettledWidth: CGFloat = 0

    /// Monotonic token so a newer width change cancels an older pending purge without needing a cancellable
    /// handle (the implementation just ignore stale fires).
    private var widthPurgeToken: UInt = 0

    /// ~1 display frame at 30fps.
    private static let widthSettleDelay: TimeInterval = 0.033

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let cv = collectionView else { return false }
        if UIApplication.shared.applicationState != .active { return false }

        if newBounds.width != cv.bounds.width && newBounds.width > 0 {
            scheduleWidthPurge(for: newBounds.width)
            return true
        }
        return false
    }

    /// Debounced width-change cache purge.
    private func scheduleWidthPurge(for targetWidth: CGFloat) {
        var token: UInt = 0
        var alreadyValid = false
        withLayoutCacheLock {
            if abs(targetWidth - lastSettledWidth) < 0.5 {
                alreadyValid = true
                return
            }
            widthPurgeToken &+= 1
            token = widthPurgeToken
        }
        guard !alreadyValid else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.widthSettleDelay) { [weak self] in
            guard let self else { return }
            guard withLayoutCacheLock({ token == self.widthPurgeToken }) else { return }
            guard let cv = self.collectionView, cv.bounds.width > 0 else { return }
            guard abs(cv.bounds.width - targetWidth) < 0.5 else { return }

            var cleared = false
            var oldWidth: CGFloat = 0
            var dropped = (cache: 0, precalc: 0, est: 0)
            self.withLayoutCacheLock {
                guard abs(cv.bounds.width - self.lastSettledWidth) >= 0.5 else { return }
                dropped = (cache: self.heightCache.count, precalc: self.precalcHeights.count,
                           est: self.estimatedHeights.count)
                oldWidth = self.lastSettledWidth
                self.heightCache.removeAll()
                self.precalcHeights.removeAll()
                self.estimatedHeights.removeAll()
                self.geometryReaderConfirmed.removeAll()
                self.lastSettledWidth = cv.bounds.width
                cleared = true
            }
            guard cleared else { return }

            AppLogger(category: "CellSizing").info("[WidthPurge] width \(String(format: "%.1f", oldWidth))→\(String(format: "%.1f", cv.bounds.width)) cleared cache=\(dropped.cache) precalc=\(dropped.precalc) est=\(dropped.est) items=\(cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0) reseed=\(self.onWidthCachesPurged != nil)")
            self.onWidthCachesPurged?()
            self.invalidateLayout()
        }
    }

    /// Called after a settled width change has cleared every width-dependent height, BEFORE the layout is
    /// invalidated, so the owner can re-seed precalc / estimates at the new width.
    var onWidthCachesPurged: (() -> Void)?

    // MARK: - Height Cache Management

    /// Update the height cache when items are inserted, deleted, or moved.
    func updateCacheForSnapshot(oldIds: [MessageListItem], newIds: [MessageListItem]) {
        assertMainThreadWriter()
        var oldIndexByItem: [MessageListItem: Int] = [:]
        for (i, item) in oldIds.enumerated() {
            oldIndexByItem[item] = i
        }

        var newCache: [Int: CGFloat] = [:]
        var newEstimated: [Int: CGFloat] = [:]
        var newPrecalc: [Int: CGFloat] = [:]
        var newConfirmed: Set<Int> = []
        for (newIndex, item) in newIds.enumerated() {
            guard let oldIndex = oldIndexByItem[item] else { continue }
            let old = withLayoutCacheLock { () -> (CGFloat?, CGFloat?, CGFloat?, Bool) in
                (heightCache[oldIndex], precalcHeights[oldIndex],
                 estimatedHeights[oldIndex], geometryReaderConfirmed.contains(oldIndex))
            }
            if let h = old.0 { newCache[newIndex] = h }
            if let h = old.1 { newPrecalc[newIndex] = h }
            if let h = old.2 { newEstimated[newIndex] = h }
            if old.3 { newConfirmed.insert(newIndex) }
        }
        withLayoutCacheLock {
            heightCache = newCache
            precalcHeights = newPrecalc
            estimatedHeights = newEstimated
            geometryReaderConfirmed = newConfirmed
        }
    }

    /// Invalidate the cached height for a specific item index, forcing re-measurement.
    func invalidateHeight(at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            heightCache.removeValue(forKey: index)
            geometryReaderConfirmed.remove(index)
            if let key = contentKeyByIndex[index] {
                measuredHeightByContentKey.removeValue(forKey: key)
            }
        }
    }

    /// Store a height the caller just measured from the visible cell, WITHOUT marking it
    /// GeometryReader-confirmed (later self-sizing still applies).
    func setMeasuredHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            heightCache[index] = height
        }
    }

    /// Directly set the cached height for a specific item index.
    func setCachedHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            heightCache[index] = height
            geometryReaderConfirmed.insert(index)
        }
    }

    /// Read the cached height for a specific item index, if any.
    func cachedHeight(at index: Int) -> CGFloat? {
        withLayoutCacheLock { heightCache[index] }
    }

    /// Check if a precalculated height exists for this index.
    func precalcHeight(at index: Int) -> CGFloat? {
        withLayoutCacheLock { precalcHeights[index] }
    }

    func hasPrecalcHeight(at index: Int) -> Bool {
        withLayoutCacheLock { precalcHeights[index] != nil }
    }

    // MARK: - [T-ios-scroll-decel-height-drift] Content-keyed real-height memo

    /// Register the stable content key for an item index in the current snapshot.
    func setContentKey(_ key: String, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            contentKeyByIndex[index] = key
        }
    }

    /// Per-footer spacing policy, decided by the Coordinator from the footer's CONTENT.
    private var footerHugByIndex: [Int: Bool] = [:]

    /// Returns true when the stored policy changed (the caller then owes the layout an `invalidateLayout()`
    /// if it is outside a snapshot apply).
    @discardableResult
    func setFooterHug(_ hug: Bool, at index: Int) -> Bool {
        assertMainThreadWriter()
        return withLayoutCacheLock {
            let changed = (footerHugByIndex[index] ?? true) != hug
            footerHugByIndex[index] = hug
            return changed
        }
    }

    #if DEBUG
    /// index → stable content-hash tag, so layout- side events (inv/flush) can carry the same cell identity
    /// the cells and seed loop record.
    private var metricsTagByIndex: [Int: String] = [:]
    func setMetricsTag(_ tag: String, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            metricsTagByIndex[index] = tag
        }
    }
    #endif

    /// Return the last real measured height for this content key IF it was measured at (approximately) the
    /// given width.
    func measuredHeight(forKey key: String, width: CGFloat) -> CGFloat? {
        withLayoutCacheLock {
            guard let entry = measuredHeightByContentKey[key],
                  abs(entry.width - width) < 1 else { return nil }
            return entry.height
        }
    }

    /// Record a real height a cell just measured, keyed by the cell's content key.
    func recordMeasuredHeight(forKey key: String, height: CGFloat, boundsWidth: CGFloat) {
        guard height >= 4, boundsWidth > 1 else { return }
        guard !key.hasPrefix("f:") else { return }
        let learnedFont = key.hasPrefix("h:") ? AssistantHeaderMetrics.fontKey() : 0
        var stableKey: String?
        withLayoutCacheLock {
            measuredHeightByContentKey[key] = (height: height, width: boundsWidth)
            if key.hasPrefix("h:") {
                learnedHeaderHeight = (height, boundsWidth, learnedFont)
            }
            stableKey = stableHeightKeyByContentKey[Self.stripRenderQualifier(key)]
        }
        if let stable = stableKey {
            CrossLoadHeightMemo.shared.record(stable, width: boundsWidth, height: height)
        }
    }

    // MARK: - [T-scroll-estimate-fidelity] Header estimate

    /// The last measured assistant-header height, with the width and font size it was measured at.
    private var learnedHeaderHeight: (height: CGFloat, width: CGFloat, font: CGFloat)?

    /// Estimate for an assistant header row: the learned height when it was measured at this width and font
    /// size, otherwise the layout formula.
    func headerEstimate(width: CGFloat) -> CGFloat {
        let learned = withLayoutCacheLock { learnedHeaderHeight }
        if let learned, abs(learned.width - width) < 1,
           learned.font == AssistantHeaderMetrics.fontKey() {
            return learned.height
        }
        return AssistantHeaderMetrics.formulaHeight()
    }

    // MARK: - [T-scroll-estimate-fidelity] Cross-load memo link

    /// contentKey → content-hash key of the same row, registered by the Coordinator. contentKeys embed
    /// runtime ids regenerated on every load, so the cross-load memo is keyed by content instead.
    private var stableHeightKeyByContentKey: [String: String] = [:]

    func setStableHeightKey(_ stableKey: String, forContentKey contentKey: String) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            stableHeightKeyByContentKey[contentKey] = stableKey
        }
    }

    /// `key` without the `:r<signal>` render-state suffix that SelfSizingCell.renderQualifiedKey appends.
    static func stripRenderQualifier(_ key: String) -> String {
        guard let range = key.range(of: ":r", options: .backwards) else { return key }
        let suffix = key[range.upperBound...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber || $0 == "-" }) else { return key }
        return String(key[..<range.lowerBound])
    }

    /// Drop a single memo entry - used to evict an actively-streaming cell's key so a stale mid-stream
    /// height cannot be seeded onto it.
    func invalidateMemo(forKey key: String) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            measuredHeightByContentKey.removeValue(forKey: key)
        }
    }

    /// Clear all cached heights (e.g., on session change).
    func clearHeightCache() {
        assertMainThreadWriter()
        withLayoutCacheLock {
            heightCache.removeAll()
            precalcHeights.removeAll()
            estimatedHeights.removeAll()
            geometryReaderConfirmed.removeAll()
            measuredHeightByContentKey.removeAll()
            contentKeyByIndex.removeAll()
            footerHugByIndex.removeAll()
            _turnSpacingAfterIndices.removeAll()
            stableHeightKeyByContentKey.removeAll()
        }
    }

    // MARK: - Diagnostics

    var debugCachedHeightCount: Int { withLayoutCacheLock { heightCache.count } }
    var debugPrecalcHeightCount: Int { withLayoutCacheLock { precalcHeights.count } }
}
