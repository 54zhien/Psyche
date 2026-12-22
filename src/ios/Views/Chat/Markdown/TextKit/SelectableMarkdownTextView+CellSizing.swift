//
//  SelectableMarkdownTextView+CellSizing.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    // MARK: Cell Self-Sizing Invalidation

    /// Sum of `TableAttachment.contentGeneration` over every table attachment currently in `textStorage`,
    /// PLUS every `CodeBlockAttachment`'s `contentFingerprint`.
    private func currentTableGenerationSum() -> UInt64 {
        guard let storage = textStorage as? NSTextStorage, storage.length > 0 else { return 0 }
        var sum: UInt64 = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if let table = value as? TableAttachment {
                sum &+= table.contentGeneration
            } else if let code = value as? CodeBlockAttachment {
                sum &+= UInt64(bitPattern: Int64(code.contentFingerprint))
            }
        }
        return sum
    }

    /// How much vertical space this block's ASYNC attachments currently occupy, quantised to a stable
    /// integer.
    func asyncAttachmentRenderSignal() -> Int {
        guard let storage = textStorage as? NSTextStorage, storage.length > 0 else { return 0 }
        var total: CGFloat = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if let math = value as? MathAttachment {
                total += math.renderedSize.height
            } else if let img = value as? ImageAttachment {
                total += img.loadedImage?.size.height ?? 0
            } else if let video = value as? VideoAttachment {
                total += video.thumbnail?.size.height ?? 0
            } else if let table = value as? TableAttachment {
                total += table.persistedLayoutHeight
            }
        }
        return Int(total.rounded())
    }

    func invalidateCellSizeIfNeeded() {
        guard textContainer.size.width > 1 else {
            return
        }
        if isInvalidatingCellSize {
            reentryGuardHits &+= 1
            cellSizeLogger.warning("[AttachHang][CellSize] RE-ENTRY BLOCKED hits=\(self.reentryGuardHits) tcW=\(String(format: "%.0f", self.textContainer.size.width)) lastH=\(String(format: "%.1f", self.lastComputedHeight))")
            return
        }
        let measureWidth: CGFloat = bounds.width > 1 ? bounds.width : textContainer.size.width
        let tableGenSum = currentTableGenerationSum()
        if lastSizedStorageLen >= 0,
           !deferredCorrectionPending,
           textStorage.length == lastSizedStorageLen,
           abs(measureWidth - lastSizedWidth) < 0.5,
           tableGenSum == lastSizedTableGenSum,
           lastComputedHeight > 0 {
            cellSizeLogger.info("[invalidateCell][SKIP-DEDUPE] storageLen=\(textStorage.length) measureW=\(String(format: "%.0f", measureWidth)) tcW=\(String(format: "%.0f", textContainer.size.width)) lastH=\(String(format: "%.1f", lastComputedHeight)) tableGen=\(tableGenSum) — fingerprint match, skipping sizeThatFits")
            return
        }
        isInvalidatingCellSize = true
        defer { isInvalidatingCellSize = false }
        let newHeight = sizeThatFits(CGSize(width: measureWidth, height: .greatestFiniteMagnitude)).height
        if textContainer.size.height < CGFloat.greatestFiniteMagnitude {
            textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        let previousHeight = lastComputedHeight
        if abs(newHeight - previousHeight) <= 1 {
            lastSizedStorageLen = textStorage.length
            lastSizedWidth = measureWidth
            lastSizedTableGenSum = tableGenSum
            if deferredCorrectionPending {
                if applyCellCorrection() {
                    cellSizeLogger.info("[invalidateCell] deferred debt CONSUMED — view height stable at \(String(format: "%.1f", newHeight)), cell invalidated")
                    deferredCorrectionPending = false
                } else {
                    cellSizeLogger.info("[invalidateCell] deferred debt HELD — view height stable at \(String(format: "%.1f", newHeight)) but deferSelfSizing still open; leaving it to settle")
                    armDeferredRemeasureBackstop()
                }
            }
            return
        }
        let delta = newHeight - previousHeight

        let cvOpt = findCollectionView()
        let layout = cvOpt?.collectionViewLayout as? MessageListLayout
        let isDeferred = layout?.deferSelfSizing ?? false

        if isDeferred {
            let cellHasGrowableMediaAttachment: Bool = {
                var found = false
                textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length), options: []) { value, _, stop in
                    if value is ImageAttachment || value is VideoAttachment {
                        found = true
                        stop.pointee = true
                    }
                }
                return found
            }()
            let isLargeGrowth = delta > 30
            let placement = Self.viewportPlacement(of: findCell(), in: cvOpt)
            if cellHasGrowableMediaAttachment && isLargeGrowth {
                cellSizeLogger.info("[AttachHang][CellSize] ALLOW through defer — media attachment placeholder→loaded growth prev=\(String(format: "%.1f", previousHeight))→new=\(String(format: "%.1f", newHeight)) delta=\(String(format: "%+.1f", delta))")
            } else if delta > 0, placement.position == "inside" {
                cellSizeLogger.info("[DeferGrowth] ALLOW visible growth through defer — prev=\(String(format: "%.1f", previousHeight))→new=\(String(format: "%.1f", newHeight)) delta=\(String(format: "%+.1f", delta)) \(placement.summary) owedBefore=\(self.deferredCorrectionPending)")
            } else {
                cellSizeLogger.info("[DeferGrowth] HOLD — delta=\(String(format: "%+.1f", delta)) \(placement.summary) reason=\(delta > 0 ? "growth-not-visible" : "shrink")")
                cellSizeLogger.info("[invalidateCell] SKIPPED — deferSelfSizing active (correction NOT consumed, delta=\(String(format: "%+.1f", delta)); will retry)")
                let wasPending = deferredCorrectionPending
                cellSizeLogger.info("[DeferDebt] OWED delta=\(String(format: "%+.1f", delta)) attached=\(self.window != nil) reOwed=\(wasPending)")
                deferredCorrectionPending = true
                armDeferredRemeasureBackstop()
                return
            }
        }

        lastSizedStorageLen = textStorage.length
        lastSizedWidth = measureWidth
        lastSizedTableGenSum = tableGenSum
        lastComputedHeight = newHeight
        if deferredCorrectionPending {
            deferredCorrectionPending = false
            cellSizeLogger.info("[invalidateCell] DEFERRED CORRECTION CONSUMED newH=\(String(format: "%.1f", newHeight)) delta=\(String(format: "%+.1f", delta))")
        }
        if let coord = self.delegate as? SelectableMarkdownView.Coordinator {
            let widthKey = Int(measureWidth.rounded())
            coord.cachedSizes.removeAll(keepingCapacity: true)
            coord.cachedSizes[widthKey] = newHeight
            let bindingLenForKey = rawMarkdown.isEmpty
                ? textStorage.length
                : (rawMarkdown as NSString).length
            coord.cachedSizeMarkdownCount = bindingLenForKey
        }

        if previousHeight <= 0 {
            guard let cell = findCell() as? SelfSizingCell,
                  cell.bounds.height > 4,
                  abs(cell.bounds.height - newHeight) > 8 else { return }
            cellSizeLogger.info("[invalidateCell] FIRST-MEASURE CORRECTION cellH=\(String(format: "%.1f", cell.bounds.height)) newH=\(String(format: "%.1f", newHeight)) — cell committed a conflicting height, invalidating")
        }

        if let cell = findCell() as? SelfSizingCell {
            cell.clearCachedHeight()
        }

        cvOpt?.collectionViewLayout.invalidateLayout()
    }

    /// Backstop for the settle-driven consumer, and the reason the 0.6s timer is kept rather than deleted.
    private func armDeferredRemeasureBackstop(attempt: Int = 0) {
        guard !pendingDeferredRemeasure else { return }
        guard attempt < Self.maxDeferredRemeasureAttempts else {
            cellSizeLogger.info("[invalidateCell] backstop GAVE UP after \(attempt) attempts — leaving the debt to the settle hook")
            return
        }
        pendingDeferredRemeasure = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.pendingDeferredRemeasure = false
            guard self.deferredCorrectionPending else { return }
            let stillDeferred = (self.findCollectionView()?.collectionViewLayout
                as? MessageListLayout)?.deferSelfSizing ?? false
            if stillDeferred {
                self.armDeferredRemeasureBackstop(attempt: attempt + 1)
                return
            }
            self.invalidateCellSizeIfNeeded()
        }
    }

    /// Where `cell` sits relative to the collection view's viewport: "above" / "inside" / "below", or
    /// "unknown" when the view is not hosted in a cell (yet).
    static func viewportPlacement(of cell: UICollectionViewCell?, in cv: UICollectionView?)
        -> (position: String, summary: String) {
        guard let cell, let cv else { return ("unknown", "pos=unknown cell=\(cell != nil) cv=\(cv != nil)") }
        let frame = cell.frame
        let viewport = cv.bounds
        let position: String
        if frame.maxY <= viewport.minY {
            position = "above"
        } else if frame.minY >= viewport.maxY {
            position = "below"
        } else {
            position = "inside"
        }
        let phase = cv.isDecelerating ? "decel" : (cv.isTracking ? "drag" : "idle")
        let idx = cv.indexPath(for: cell)?.item ?? -1
        let summary = "pos=\(position) idx=\(idx) phase=\(phase) cellY=\(String(format: "%.0f", frame.minY)) cellH=\(String(format: "%.1f", frame.height)) viewport=\(String(format: "%.0f", viewport.minY))..\(String(format: "%.0f", viewport.maxY))"
        return (position, summary)
    }

    /// Bound on `armDeferredRemeasureBackstop` re-arming (~6s of drag).
    private static let maxDeferredRemeasureAttempts = 10

    /// Drop the host cell's frozen height and ask the layout to re-flow.
    @discardableResult
    private func applyCellCorrection() -> Bool {
        let deferred = (findCollectionView()?.collectionViewLayout
            as? MessageListLayout)?.deferSelfSizing ?? false
        guard !deferred else { return false }
        if let cell = findCell() as? SelfSizingCell {
            cell.clearCachedHeight()
        }
        findCollectionView()?.collectionViewLayout.invalidateLayout()
        return true
    }

    /// Consume a correction that was skipped during a deferSelfSizing window.
    func consumeDeferredCorrectionIfNeeded() {
        guard deferredCorrectionPending else { return }
        cellSizeLogger.info("[DeferDebt] CONSUME — paying deferred correction attached=\(self.window != nil)")
        invalidateCellSizeIfNeeded()
    }
}
