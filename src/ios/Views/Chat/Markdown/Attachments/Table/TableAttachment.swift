//
//  TableAttachment.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Table Attachment

final class TableAttachment: NSTextAttachment {
    private(set) var alignments: [RawTableColumnAlignment]
    private(set) var rows: [RawTableRow]
    let theme: SelectableMarkdownTheme
    /// Handler for opening URLs from links in table cells.
    var onOpenURL: ((URL) -> Void)?

    /// Shared NSDataDetector used to find bare URLs that the markdown parser left as `.text` (cmark-gfm
    /// autolink misses on CJK / full- width adjacency).
    static let linkDataDetector: NSDataDetector? = {
        try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    }()
    /// Set when `update(...)` mutates content in place.
    var needsViewRebuild: Bool = false
    /// Set when the content/layout changed in place; updateUIView reads this to invalidate just the
    /// attachment's character range in the parent UITextView's layoutManager (instead of the whole
    /// document).
    var needsLayoutInvalidation: Bool = false

    /// Horizontal scroll offset the user last reached on this table, re-applied inside every freshly-built
    /// view so the left/right scroll position survives streaming redraws.
    var preservedScrollOffset: CGPoint?

    /// Walk a `makeView`-produced wrapper to its inner TableScrollView so the rebuild path can read/restore
    /// `contentOffset`.
    static func tableScrollView(in wrapper: UIView) -> TableScrollView? {
        if let direct = wrapper as? TableScrollView { return direct }
        return wrapper.subviews.compactMap { $0 as? TableScrollView }.first
    }

    /// Monotonic counter bumped on every `update(...).
    private(set) var contentGeneration: UInt64 = 0

    init(alignments: [RawTableColumnAlignment], rows: [RawTableRow], theme: SelectableMarkdownTheme) {
        self.alignments = alignments
        self.rows = rows
        self.theme = theme
        super.init(data: nil, ofType: nil)
        self.image = Self.transparentImage
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Replace the table's content while keeping the same NSTextAttachment object identity.
    func update(alignments: [RawTableColumnAlignment], rows: [RawTableRow]) {
        if alignments == self.alignments && rows == self.rows { return }
        let oldRowCount = self.rows.count
        let oldColCount = self.alignments.count
        self.hasStreamingUpdates = true
        self.alignments = alignments
        self.rows = rows
        let structureChanged = rows.count != oldRowCount || alignments.count != oldColCount

        let colCount = alignments.count
        var currentMax = [Int](repeating: 0, count: colCount)
        for row in rows {
            for (ci, cell) in row.cells.enumerated() where ci < colCount {
                currentMax[ci] = max(currentMax[ci], cell.content.plainText.count)
            }
        }
        let contentGrew: Bool
        if cachedLayout == nil {
            contentGrew = false
        } else if currentMax.count != cachedMaxCharPerCol.count {
            contentGrew = true
        } else {
            contentGrew = zip(currentMax, cachedMaxCharPerCol).contains { $0 > $1 }
        }
        if structureChanged || contentGrew {
            self.cachedLayout = nil
        }
        // [T-table-layout-true-width] The content changed, so a layout kept for
        // any other width is stale. `cachedLayout` (the last persisted width) is
        // refreshed row by row below and re-stored.
        layoutsByWidth.removeAll()
        var rowHeightsChanged = false
        if !structureChanged, !contentGrew, let cached = cachedLayout,
           cached.rowHeights.count == rows.count {
            let current = Self.cellCharCounts(rows, colCount: colCount)
            var heights = cached.rowHeights
            for (rowIdx, row) in rows.enumerated()
            where rowIdx >= cachedCellChars.count || cachedCellChars[rowIdx] != current[rowIdx] {
                let h = measuredRowHeight(rowIdx: rowIdx, row: row, columnWidths: cached.columnWidths)
                if abs(h - heights[rowIdx]) >= 0.5 { heights[rowIdx] = h; rowHeightsChanged = true }
            }
            cachedCellChars = current
            if rowHeightsChanged {
                cachedLayout = TableLayout(width: cached.width, columnWidths: cached.columnWidths,
                                           rowHeights: heights, tableWidth: cached.tableWidth)
            }
            if let current = cachedLayout {
                layoutsByWidth.store(width: current.width, tableWidth: current.tableWidth, value: current)
            }
        }
        self.needsViewRebuild = true
        self.needsLayoutInvalidation = structureChanged || contentGrew || rowHeightsChanged
        self.contentGeneration &+= 1
    }

    /// Tab-separated plain text representation of the table (rows joined by `\n`).
    func plainText() -> String {
        let colCount = alignments.count
        return rows.map { row in
            row.cells.prefix(colCount).map { $0.content.plainText }.joined(separator: "\t")
        }.joined(separator: "\n")
        .replacingOccurrences(of: "\u{200B}", with: "")
        .replacingOccurrences(of: "\u{200A}", with: "")
    }

    private static let transparentImage: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()

    /// Spacing controlled by RenderedBlock margins; no extra padding inside attachment.
    static let verticalMargin: CGFloat = 0
    static let minRowHeight: CGFloat = 36
    /// Left/right inset of each cell.
    static let cellPaddingH: CGFloat = 8
    static let cellPaddingV: CGFloat = 8

    /// Narrowest real (non-probe) attachment width observed process-wide, used as the height-measurement
    /// fallback for a first-appearance probe that races ahead of any real-width pass.
    nonisolated(unsafe) static var narrowestRealWidth: CGFloat = 380

    /// Cached layout computed for a given width, reused by both attachmentBounds and makeView.
    private var cachedLayout: TableLayout?
    /// Layouts at the other widths this table was asked about (SwiftUI's inner/outer probes, rotation), so
    /// each width gets its own plan without re-planning on every alternation.
    private var layoutsByWidth = TableWidthCache<TableLayout>(capacity: 6)

    /// Set while a SwiftUI measurement runs at a width that is not the one this text will render at: a nil
    /// proposal measured at the screen width, or the cell's outer-width probe on a laid-out view.
    nonisolated(unsafe) static var nonRenderWidthMeasureDepth = 0
    /// Per-column maximum cell character count at the time `cachedLayout` was computed.
    private var cachedMaxCharPerCol: [Int] = []
    /// Per-cell character counts when `cachedLayout` was computed or last row-refreshed.
    private var cachedCellChars: [[Int]] = []
    /// Set once `update(...)` has changed this table's content in place, i.e. it is (or was) streaming.
    private var hasStreamingUpdates = false
    private var streamingFloorWidths: [CGFloat]?
    private var streamingFloorWidth: CGFloat?

    // MARK: - [T-ios-attachbounds-cold-cache] Process-wide layout cache
    private struct LayoutCacheKey: Hashable {
        let contentSig: Int
        let widthBucket: Int
    }
    nonisolated(unsafe) private static var sharedLayoutCache: [LayoutCacheKey: TableLayout] = [:]
    nonisolated(unsafe) private static var sharedLayoutLRU: [LayoutCacheKey] = []
    private static let sharedLayoutCacheCap = 256
    nonisolated(unsafe) private static var sharedLayoutHits: Int = 0
    nonisolated(unsafe) private static var sharedLayoutMisses: Int = 0
    nonisolated(unsafe) private static var sharedLayoutLastFlush: CFAbsoluteTime = 0

    /// Stable content signature for the shared layout cache.
    private var layoutContentSignature: Int {
        var h = Hasher()
        h.combine(alignments)
        h.combine(theme.baseFontSize)
        for row in rows {
            for cell in row.cells { h.combine(cell.content.plainText) }
            h.combine(0x1E)
        }
        return h.finalize()
    }

    /// Discard the cached layout so the next `computeLayout` / `attachmentBounds` recomputes column widths
    /// and row heights for whatever width is current.
    func invalidateCachedLayoutForWidthChange() {
        cachedLayout = nil
        layoutsByWidth.removeAll()
        needsViewRebuild = true
        needsLayoutInvalidation = true
        contentGeneration &+= 1
    }

    struct TableLayout {
        let width: CGFloat
        let columnWidths: [CGFloat]
        let rowHeights: [CGFloat]
        let tableWidth: CGFloat
        var totalHeight: CGFloat { rowHeights.reduce(0, +) + 2 }
    }

    /// Height of one row at the given column widths: the tallest cell's wrapped text plus vertical padding,
    /// never below `minRowHeight`.
    private func measuredRowHeight(rowIdx: Int, row: RawTableRow, columnWidths: [CGFloat]) -> CGFloat {
        var height = Self.minRowHeight
        for (colIdx, cell) in row.cells.enumerated() where colIdx < columnWidths.count {
            let font: UIFont = rowIdx == 0
                ? .systemFont(ofSize: theme.baseFontSize, weight: .semibold)
                : .systemFont(ofSize: theme.baseFontSize)
            let cellWidth = columnWidths[colIdx] - Self.cellPaddingH * 2
            let attrStr = renderCellInlines(cell.content, baseFont: font)
            let boundingRect = attrStr.boundingRect(
                with: CGSize(width: cellWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            height = max(height, ceil(boundingRect.height) + Self.cellPaddingV * 2)
        }
        return height
    }

    /// Character count of every cell, row-major.
    static func cellCharCounts(_ rows: [RawTableRow], colCount: Int) -> [[Int]] {
        rows.map { row in row.cells.prefix(colCount).map { $0.content.plainText.count } }
    }

    /// Longest run a line break should not split: consecutive characters that are neither whitespace nor
    /// CJK (CJK text can break between any two characters, so it never needs the room).
    static func longestUnbreakableRun(in text: String) -> String? {
        var best: Substring?
        var start: String.Index?
        var idx = text.startIndex
        func close(_ end: String.Index) {
            guard let s = start else { return }
            let run = text[s..<end]
            if run.count > (best?.count ?? 0) { best = run }
            start = nil
        }
        while idx < text.endIndex {
            let ch = text[idx]
            let breaks = ch.isWhitespace || ch.unicodeScalars.contains { Self.isCJKScalar($0) }
            if breaks { close(idx) } else if start == nil { start = idx }
            idx = text.index(after: idx)
        }
        close(text.endIndex)
        guard let best, best.count > 1 else { return nil }
        return String(best)
    }

    private static func isCJKScalar(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x1100...0x11FF, 0x2E80...0x2FDF, 0x3000...0x303F, 0x3040...0x30FF,
             0x3100...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    /// Each column's single-line (natural) width and widest unbreakable word, padding included - the
    /// planner's input.
    private func measuredColumns() -> [TableColumnPlanner.Column] {
        let colCount = alignments.count
        let padH = Self.cellPaddingH * 2
        var measured = [TableColumnPlanner.Column](repeating: .init(natural: 0, minUnbreakable: 0), count: colCount)
        for (rowIdx, row) in rows.enumerated() {
            for (colIdx, cell) in row.cells.enumerated() where colIdx < colCount {
                let text = cell.content.plainText
                let font: UIFont = rowIdx == 0
                    ? .systemFont(ofSize: theme.baseFontSize, weight: .semibold)
                    : .systemFont(ofSize: theme.baseFontSize)
                let size = (text as NSString).size(withAttributes: [.font: font])
                let natural = ceil(size.width) + padH + 12
                measured[colIdx].natural = max(measured[colIdx].natural, natural)
                if let word = Self.longestUnbreakableRun(in: text) {
                    let wordWidth = ceil((word as NSString).size(withAttributes: [.font: font]).width) + padH + 4
                    measured[colIdx].minUnbreakable = max(measured[colIdx].minUnbreakable, wordWidth)
                }
            }
        }
        return measured
    }

    /// The width at which every column fits on one line - what the planner's `.natural` plan needs.
    func naturalTableWidth() -> CGFloat {
        measuredColumns().reduce(0) { $0 + max(TableColumnPlanner.floorWidth, $1.natural.rounded(.up)) }
    }

    func computeLayout(for width: CGFloat, persist: Bool = true) -> TableLayout {
        if let cached = cachedLayout, cached.width == width {
            return cached
        }

        let isNonRenderWidthMeasure = !persist && Self.nonRenderWidthMeasureDepth > 0
        if isNonRenderWidthMeasure, let cached = cachedLayout, !cached.columnWidths.isEmpty {
            return TableLayout(width: width, columnWidths: cached.columnWidths,
                               rowHeights: cached.rowHeights, tableWidth: cached.tableWidth)
        }

        if let cached = cachedLayout, !cached.columnWidths.isEmpty,
           TableLayoutReuse.canReuse(layoutWidth: cached.width, layoutTableWidth: cached.tableWidth, for: width) {
            return TableLayout(width: width, columnWidths: cached.columnWidths,
                               rowHeights: cached.rowHeights, tableWidth: cached.tableWidth)
        }
        if let kept = layoutsByWidth.lookup(width) {
            if persist { cachedLayout = kept }
            return TableLayout(width: width, columnWidths: kept.columnWidths,
                               rowHeights: kept.rowHeights, tableWidth: kept.tableWidth)
        }

        let sharedKey = Self.LayoutCacheKey(contentSig: layoutContentSignature, widthBucket: Int((width / 4).rounded()))
        if !hasStreamingUpdates, let shared = Self.sharedLayoutCache[sharedKey],
           TableLayoutReuse.canReuse(layoutWidth: shared.width, layoutTableWidth: shared.tableWidth, for: width) {
            Self.sharedLayoutHits &+= 1
            Self.flushSharedLayoutStatsIfNeeded()
            let reused = TableLayout(width: width, columnWidths: shared.columnWidths, rowHeights: shared.rowHeights, tableWidth: shared.tableWidth)
            if !isNonRenderWidthMeasure {
                layoutsByWidth.store(width: width, tableWidth: reused.tableWidth, value: reused)
            }
            if persist {
                cachedLayout = reused
                Self.touchSharedLayoutLRU(sharedKey)
            }
            logTableLayout(reused, source: "shared", persist: persist, mode: nil)
            return reused
        }
        Self.sharedLayoutMisses &+= 1

        let colCount = alignments.count

        let measured = measuredColumns()
        var plan = TableColumnPlanner.plan(columns: measured, availableWidth: width)
        if persist, hasStreamingUpdates {
            let previous = (streamingFloorWidth.map { abs($0 - width) < 1 } ?? false) ? streamingFloorWidths : nil
            plan = TableColumnPlanner.applyingStreamingFloor(plan, previous: previous, availableWidth: width)
            streamingFloorWidths = plan.widths
            streamingFloorWidth = width
        }
        let columnWidths = plan.widths
        let tableWidth = plan.tableWidth

        let rowHeights = rows.enumerated().map { rowIdx, row in
            measuredRowHeight(rowIdx: rowIdx, row: row, columnWidths: columnWidths)
        }

        let layout = TableLayout(width: width, columnWidths: columnWidths, rowHeights: rowHeights, tableWidth: tableWidth)
        if !isNonRenderWidthMeasure {
            layoutsByWidth.store(width: width, tableWidth: tableWidth, value: layout)
        }
        logTableLayout(layout, source: "fresh", persist: persist, mode: plan.mode.rawValue)
        if persist {
            cachedLayout = layout
            var maxChars = [Int](repeating: 0, count: colCount)
            for row in rows {
                for (ci, cell) in row.cells.enumerated() where ci < colCount {
                    maxChars[ci] = max(maxChars[ci], cell.content.plainText.count)
                }
            }
            cachedMaxCharPerCol = maxChars
            cachedCellChars = Self.cellCharCounts(rows, colCount: colCount)
            if !hasStreamingUpdates { Self.storeSharedLayout(layout, key: sharedKey) }
        }
        Self.flushSharedLayoutStatsIfNeeded()
        return layout
    }

    /// DEBUG trace of every layout this table plans or takes from the shared cache - which width asked,
    /// what it planned for, and the height the text view will reserve.
    private func logTableLayout(_ layout: TableLayout, source: String, persist: Bool, mode: String?) {
        #if DEBUG
        let inst = String(UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xFFFFFF, radix: 16)
        let cols = layout.columnWidths.map { String(format: "%.0f", $0) }.joined(separator: "/")
        AppLogger(category: "TableLayout").info(
            "[TableLayout] inst=\(inst) src=\(source) persist=\(persist) req=\(String(format: "%.1f", layout.width)) "
            + "tableW=\(String(format: "%.0f", layout.tableWidth)) cols=\(cols) mode=\(mode ?? "-") "
            + "rows=\(rows.count) h=\(String(format: "%.1f", layout.totalHeight)) streamed=\(hasStreamingUpdates) "
            + "nonRenderDepth=\(Self.nonRenderWidthMeasureDepth)")
        #endif
    }

    /// Height of the layout this table last persisted - the width it renders at, since probes and
    /// non-render-width measurements no longer persist - without computing one (0 before it has one).
    var persistedLayoutHeight: CGFloat { cachedLayout?.totalHeight ?? 0 }

    // MARK: - [T-ios-attachbounds-cold-cache] Shared layout cache helpers

    private static func touchSharedLayoutLRU(_ key: LayoutCacheKey) {
        if let pos = sharedLayoutLRU.firstIndex(of: key) { sharedLayoutLRU.remove(at: pos) }
        sharedLayoutLRU.append(key)
    }

    private static func storeSharedLayout(_ layout: TableLayout, key: LayoutCacheKey) {
        sharedLayoutCache[key] = layout
        touchSharedLayoutLRU(key)
        while sharedLayoutLRU.count > sharedLayoutCacheCap, let oldest = sharedLayoutLRU.first {
            sharedLayoutLRU.removeFirst()
            sharedLayoutCache.removeValue(forKey: oldest)
        }
    }

    /// 1Hz hit/miss summary so the implementation can confirm the cold-cache storm is gone (high hit ratio
    /// during decel) without per-call log spam.
    private static func flushSharedLayoutStatsIfNeeded() {
        #if DEBUG
        let now = CACurrentMediaTime()
        guard now - sharedLayoutLastFlush > 1.0, (sharedLayoutHits + sharedLayoutMisses) > 0 else { return }
        AppLogger(category: "AttachBoundsHot").info("[SharedLayoutCache] last1s hits=\(sharedLayoutHits) misses=\(sharedLayoutMisses) size=\(sharedLayoutCache.count)/\(sharedLayoutCacheCap)")
        sharedLayoutHits = 0
        sharedLayoutMisses = 0
        sharedLayoutLastFlush = now
        #endif
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let usableWidth = floor(lineFrag.width) - 1
        guard usableWidth > 0 else {
            return CGRect(x: 0, y: 0, width: lineFrag.width, height: Self.minRowHeight)
        }
        let isOversizedProbe = lineFrag.width >= 100_000
        let clampedWidth = isOversizedProbe ? min(usableWidth, 32_768) : usableWidth
        let containerRealWidth: CGFloat? = {
            guard let w = textContainer?.size.width, w > 0, w < 100_000 else { return nil }
            return floor(w) - 1
        }()
        let lastRealWidth = cachedLayout.map { $0.width }.flatMap { $0 < 100_000 ? $0 : nil }
        let isNonRenderWidth = Self.nonRenderWidthMeasureDepth > 0
        if !isOversizedProbe, !isNonRenderWidth, usableWidth > 0 {
            Self.narrowestRealWidth = min(Self.narrowestRealWidth, usableWidth)
        }
        let heightWidth = isOversizedProbe
            ? (containerRealWidth ?? lastRealWidth ?? Self.narrowestRealWidth)
            : clampedWidth
        let t0 = CACurrentMediaTime()
        let _diagCacheHit = (cachedLayout?.width == heightWidth)
        let layout = computeLayout(for: heightWidth, persist: !isOversizedProbe && !isNonRenderWidth)
        let elapsed = CACurrentMediaTime() - t0
        Self.attachBoundsHotPath_record(elapsed: elapsed, cacheHit: _diagCacheHit, rows: rows.count, cols: alignments.count)
        let height = layout.totalHeight + Self.verticalMargin * 2
        let returnWidth = isOversizedProbe ? clampedWidth : usableWidth
        return CGRect(x: 0, y: 0, width: returnWidth, height: height)
    }

    nonisolated(unsafe) private static var hotCallCount: Int = 0
    nonisolated(unsafe) private static var hotTotalMs: Double = 0
    nonisolated(unsafe) private static var hotLastFlush: CFAbsoluteTime = 0
    nonisolated(unsafe) private static var hotCacheHits: Int = 0
    nonisolated(unsafe) private static var hotCacheMisses: Int = 0
    nonisolated(unsafe) private static var hotMaxMs: Double = 0
    nonisolated(unsafe) private static var hotSlowEmittedThisSec: Int = 0
    static func attachBoundsHotPath_record(elapsed: CFTimeInterval, cacheHit: Bool = false, rows: Int = 0, cols: Int = 0) {
        hotCallCount &+= 1
        let ms = elapsed * 1000
        hotTotalMs += ms
        if ms > hotMaxMs { hotMaxMs = ms }
        if cacheHit { hotCacheHits &+= 1 } else { hotCacheMisses &+= 1 }
        if ms >= 5 && hotSlowEmittedThisSec < 8 {
            hotSlowEmittedThisSec &+= 1
            LoggingManager.shared.writeRawLine(
                category: "AttachBoundsHot",
                level: "WARN",
                message: "[TEMP-DIAG][AttachBoundsSlow] ms=\(String(format: "%.2f", ms)) cacheHit=\(cacheHit) rows=\(rows) cols=\(cols)"
            )
        }
        let now = CFAbsoluteTimeGetCurrent()
        if now - hotLastFlush >= 1.0, hotCallCount > 0 {
            if hotCallCount >= 20 || hotTotalMs >= 30 {
                LoggingManager.shared.writeRawLine(
                    category: "AttachBoundsHot",
                    level: "WARN",
                    message: "[HangFix][AttachBoundsHot] TableAttachment.attachmentBounds calls=\(hotCallCount) totalMs=\(String(format: "%.1f", hotTotalMs)) avg=\(String(format: "%.2f", hotTotalMs / Double(hotCallCount)))ms max=\(String(format: "%.2f", hotMaxMs))ms hit=\(hotCacheHits) miss=\(hotCacheMisses) in last \(String(format: "%.1f", now - hotLastFlush))s"
                )
                LoggingManager.shared.flush()
            }
            hotCallCount = 0
            hotTotalMs = 0
            hotMaxMs = 0
            hotCacheHits = 0
            hotCacheMisses = 0
            hotSlowEmittedThisSec = 0
            hotLastFlush = now
        }
    }

    // MARK: - Inline rendering for table cells

    /// Renders an array of InlineNode into an NSAttributedString with proper styling (bold, italic, links,
    /// code, etc.) matching the project's standard link style.
    private func renderCellInlines(_ inlines: [InlineNode], baseFont: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for node in inlines {
            result.append(renderCellInline(node, font: baseFont))
        }
        return result
    }

    private func renderCellInline(_ node: InlineNode, font: UIFont) -> NSAttributedString {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        switch node {
        case .text(let text):
            return NSAttributedString(string: text, attributes: attrs)
        case .softBreak:
            return NSAttributedString(string: " ", attributes: attrs)
        case .lineBreak:
            return NSAttributedString(string: "\n", attributes: attrs)
        case .code(let code):
            var codeAttrs = attrs
            codeAttrs[.font] = theme.inlineCodeFont(matching: font)
            codeAttrs[.foregroundColor] = theme.inlineCodeColor
            codeAttrs[.inlineCodeBackground] = true
            codeAttrs[.backgroundColor] = psycheInlineCodeBackgroundColor
            return NSAttributedString(string: code, attributes: codeAttrs)
        case .html(let h):
            return NSAttributedString(string: h, attributes: attrs)
        case .emphasis(let children):
            let italicFont = font.withTraits(.traitItalic)
            return renderCellInlines(children, baseFont: italicFont)
        case .strong(let children):
            let descriptor = font.fontDescriptor.addingAttributes([
                .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold]
            ])
            let boldFont = UIFont(descriptor: descriptor, size: font.pointSize)
            return renderCellInlines(children, baseFont: boldFont)
        case .strikethrough(let children):
            let result = NSMutableAttributedString(attributedString: renderCellInlines(children, baseFont: font))
            result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: result.length))
            return result
        case .link(let destination, let children):
            let result = NSMutableAttributedString(attributedString: renderCellInlines(children, baseFont: font))
            let range = NSRange(location: 0, length: result.length)
            if let url = URL(string: destination) {
                result.addAttribute(.link, value: url, range: range)
            }
            result.addAttribute(.foregroundColor, value: theme.linkColor, range: range)
            result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            return result
        case .image(_, let children):
            return renderCellInlines(children, baseFont: font)
        case .inlineMath(let latex):
            let attach = MathAttachment(latex: latex, isBlock: false, theme: theme)
            attach.inlineDrawable = true
            let result = NSMutableAttributedString(attachment: attach)
            result.addAttribute(.font, value: font, range: NSRange(location: 0, length: result.length))
            return result
        }
    }

    /// Walks an attributed string and collects every `MathAttachment` it contains.
    private static func collectMathAttachments(in attrStr: NSAttributedString) -> [MathAttachment] {
        var out: [MathAttachment] = []
        attrStr.enumerateAttribute(.attachment,
                                   in: NSRange(location: 0, length: attrStr.length),
                                   options: []) { value, _, _ in
            if let math = value as? MathAttachment { out.append(math) }
        }
        return out
    }

    /// Kick off async rendering for every math attachment and arrange for `refresh` to fire once on the
    /// main queue after renders complete.
    private static func wireMathAttachments(_ attachments: [MathAttachment],
                                            cellWidth: CGFloat,
                                            rowHeight: CGFloat,
                                            attrStr: NSAttributedString,
                                            refresh: @escaping () -> Void) {
        guard !attachments.isEmpty else { return }
        final class RefreshState { var pending: Bool = false }
        let state = RefreshState()
        for attachment in attachments {
            attachment.onLoad = {
                guard !state.pending else { return }
                state.pending = true
                DispatchQueue.main.async {
                    state.pending = false
                    refresh()
                }
            }
            attachment.beginRenderingIfNeeded()
        }
    }

    /// Whether an InlineNode tree contains any `.link` nodes.
    private static func containsLinks(_ inlines: [InlineNode]) -> Bool {
        for node in inlines {
            switch node {
            case .link: return true
            case .emphasis(let ch), .strong(let ch), .strikethrough(let ch), .image(_, let ch):
                if containsLinks(ch) { return true }
            default: break
            }
        }
        return false
    }

    func makeView(width: CGFloat) -> UIView {
        #if DEBUG
        let makeViewStart = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - makeViewStart) * 1000
            if ms >= 1, ScrollMetricsRecorder.shared.isEnabled {
                ScrollMetricsRecorder.shared.record(kind: "tblv", a: ms, b: Double(width),
                    note: "rows=\(rows.count) cols=\(alignments.count)")
            }
        }
        #endif
        let wrapper = UIView()
        wrapper.backgroundColor = .clear

        let scrollView = TableScrollView()
        scrollView.borderColorProvider = { [theme] traits in
            theme.tableBorderColor.resolvedColor(with: traits).cgColor
        }
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.isScrollEnabled = true

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0

        let layout = computeLayout(for: width)
        let colCount = alignments.count
        let columnWidths = layout.columnWidths
        let rowHeights = layout.rowHeights
        let tableWidth = layout.tableWidth

        let copyTable: () -> Void = { [weak self] in
            guard let self else { return }
            UIPasteboard.general.string = self.plainText()
            PsycheToast.show(AppLocalized("Table copied"))
        }

        let tableBg = UIColor.systemBackground
        let tableBorder = theme.tableBorderColor
        let copyTableImage: () -> Void = { [weak stack] in
            guard let stack, stack.bounds.width > 0, stack.bounds.height > 0 else { return }

            func clearSelections(_ view: UIView) {
                if let tv = view as? UITextView {
                    tv.selectedTextRange = nil
                    tv.resignFirstResponder()
                }
                view.subviews.forEach(clearSelections)
            }
            clearSelections(stack)
            stack.layoutIfNeeded()

            let bounds = stack.bounds
            let bg = tableBg.resolvedColor(with: stack.traitCollection)
            let border = tableBorder.resolvedColor(with: stack.traitCollection)
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.opaque = true
            let renderer = UIGraphicsImageRenderer(bounds: bounds, format: fmt)
            let image = renderer.image { ctx in
                bg.setFill()
                ctx.fill(bounds)
                stack.layer.render(in: ctx.cgContext)
                let path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 8)
                border.setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
            UIPasteboard.general.image = image
            PsycheToast.show(AppLocalized("Table image copied"))
        }

        var yOffset: CGFloat = 0
        for (rowIdx, row) in rows.enumerated() {
            let rowHeight = rowHeights[rowIdx]
            let rowView = UIView()
            rowView.translatesAutoresizingMaskIntoConstraints = false

            var x: CGFloat = 0
            for (colIdx, cell) in row.cells.enumerated() where colIdx < colCount {
                let cellContentWidth = columnWidths[colIdx] - Self.cellPaddingH * 2
                let cellFrame = CGRect(x: x + Self.cellPaddingH, y: 0, width: cellContentWidth, height: rowHeight)

                let alignment: NSTextAlignment
                switch alignments[colIdx] {
                case .center: alignment = .center
                case .right: alignment = .right
                default: alignment = .left
                }

                let baseFont: UIFont = rowIdx == 0
                    ? .systemFont(ofSize: theme.baseFontSize, weight: .semibold)
                    : .systemFont(ofSize: theme.baseFontSize)

                let attrStr = NSMutableAttributedString(attributedString: renderCellInlines(cell.content, baseFont: baseFont))
                let paraStyle = NSMutableParagraphStyle()
                paraStyle.alignment = alignment
                attrStr.addAttribute(.paragraphStyle, value: paraStyle, range: NSRange(location: 0, length: attrStr.length))

                var hasLinks = Self.containsLinks(cell.content)
                if !hasLinks {
                    attrStr.enumerateAttribute(.link,
                                                in: NSRange(location: 0, length: attrStr.length),
                                                options: []) { value, _, stop in
                        if value != nil { hasLinks = true; stop.pointee = true }
                    }
                }
                if !hasLinks, let detector = Self.linkDataDetector {
                    let plain = attrStr.string
                    let fullRange = NSRange(location: 0, length: (plain as NSString).length)
                    let matches = detector.matches(in: plain, options: [], range: fullRange)
                    for m in matches {
                        guard let url = m.url else { continue }
                        if attrStr.attribute(.link, at: m.range.location, effectiveRange: nil) != nil {
                            continue
                        }
                        attrStr.addAttribute(.link, value: url, range: m.range)
                        attrStr.addAttribute(.foregroundColor, value: theme.linkColor, range: m.range)
                        attrStr.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: m.range)
                        hasLinks = true
                    }
                }

                let mathAttachments = Self.collectMathAttachments(in: attrStr)

                if hasLinks {
                    let tv = TableCellTextView()
                    tv.isEditable = false
                    tv.isScrollEnabled = false
                    tv.backgroundColor = .clear
                    tv.textContainerInset = .zero
                    tv.textContainer.lineFragmentPadding = 0
                    tv.linkTextAttributes = [
                        .foregroundColor: theme.linkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ]
                    tv.attributedText = attrStr

                    if let onOpenURL {
                        tv.onOpenURL = onOpenURL
                    }

                    tv.frame = cellFrame
                    let textSize = tv.sizeThatFits(CGSize(width: cellFrame.width, height: .greatestFiniteMagnitude))
                    tv.frame.origin.y = Self.cellPaddingV
                    tv.frame.size.height = min(textSize.height, max(0, rowHeight - Self.cellPaddingV))
                    rowView.addSubview(tv)

                    Self.wireMathAttachments(mathAttachments, cellWidth: cellFrame.width, rowHeight: rowHeight, attrStr: attrStr) { [weak tv] in
                        guard let tv else { return }
                        tv.attributedText = attrStr
                        let ts = tv.sizeThatFits(CGSize(width: cellFrame.width, height: .greatestFiniteMagnitude))
                        tv.frame.origin.y = Self.cellPaddingV
                        tv.frame.size.height = min(ts.height, max(0, rowHeight - Self.cellPaddingV))
                    }
                } else {
                    let label = TableCellLabel()
                    label.backgroundColor = .clear
                    label.numberOfLines = 0
                    label.attributedText = attrStr
                    label.selectableAttributedText = attrStr
                    label.copyTableAction = copyTable
                    label.copyTableImageAction = copyTableImage
                    label.frame = cellFrame
                    let textSize = label.sizeThatFits(CGSize(width: cellFrame.width, height: .greatestFiniteMagnitude))
                    label.frame.size.height = textSize.height
                    label.frame.origin.y = Self.cellPaddingV
                    rowView.addSubview(label)

                    Self.wireMathAttachments(mathAttachments, cellWidth: cellFrame.width, rowHeight: rowHeight, attrStr: attrStr) { [weak label] in
                        guard let label else { return }
                        label.attributedText = attrStr
                        label.selectableAttributedText = attrStr
                        let ts = label.sizeThatFits(CGSize(width: cellFrame.width, height: .greatestFiniteMagnitude))
                        label.frame.size.height = ts.height
                        label.frame.origin.y = Self.cellPaddingV
                        label.setNeedsDisplay()
                    }
                }

                if colIdx < colCount - 1 {
                    let sep = UIView()
                    sep.backgroundColor = theme.tableBorderColor
                    sep.frame = CGRect(x: x + columnWidths[colIdx] - 0.25, y: 0, width: 0.5, height: rowHeight)
                    rowView.addSubview(sep)
                }
                x += columnWidths[colIdx]
            }

            if rowIdx < rows.count - 1 {
                let hSep = UIView()
                hSep.backgroundColor = theme.tableBorderColor
                hSep.frame = CGRect(x: 0, y: rowHeight - 0.25, width: tableWidth, height: 0.5)
                rowView.addSubview(hSep)
            }

            rowView.frame = CGRect(x: 0, y: yOffset, width: tableWidth, height: rowHeight)
            stack.addArrangedSubview(rowView)
            NSLayoutConstraint.activate([
                rowView.heightAnchor.constraint(equalToConstant: rowHeight),
                rowView.widthAnchor.constraint(equalToConstant: tableWidth),
            ])
            yOffset += rowHeight
        }

        let stackHeight = rowHeights.reduce(0, +)
        stack.frame = CGRect(x: 0, y: 0, width: tableWidth, height: stackHeight)
        scrollView.addSubview(stack)
        scrollView.contentSize = CGSize(width: tableWidth, height: stackHeight)
        scrollView.frame = CGRect(x: 0, y: Self.verticalMargin, width: width, height: stackHeight)

        scrollView.layer.cornerRadius = 8
        scrollView.layer.borderWidth = 0.5
        scrollView.applyBorderColorForCurrentTraits()
        scrollView.clipsToBounds = true

        wrapper.addSubview(scrollView)
        wrapper.frame = CGRect(x: 0, y: 0, width: width, height: stackHeight + Self.verticalMargin * 2)

        scrollView.onUserScroll = { [weak self] offset in
            self?.preservedScrollOffset = offset
        }
        if let saved = preservedScrollOffset, saved.x > 0 {
            let applyClamped = { [weak scrollView] in
                guard let scrollView else { return }
                let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
                let x = min(max(0, saved.x), maxX)
                scrollView.contentOffset = CGPoint(x: x, y: 0)
            }
            applyClamped()
            DispatchQueue.main.async(execute: applyClamped)
        }

        return wrapper
    }

}
