//
//  SelectableMarkdownTextView+Layout.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    // MARK: Layout

    #if DEBUG

    /// DEBUG check for the 2026-09-29 overlap: a text view holding a table whose laid-out text ends below
    /// the bottom of its collection-view cell, i.e.
    private func reportTableCellShortIfNeeded() {
        let length = textStorage.length
        guard length > 0, window != nil else { return }
        var hasTable = false
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: length), options: []) { value, _, stop in
            if value is TableAttachment { hasTable = true; stop.pointee = true }
        }
        guard hasTable else { return }
        var ancestor = superview
        while let view = ancestor, !(view is UICollectionViewCell) { ancestor = view.superview }
        guard let cell = ancestor as? UICollectionViewCell else { return }
        let used = layoutManager.usedRect(for: textContainer)
        let contentBottom = textContainerInset.top + used.maxY + textContainerInset.bottom
        let bottomInCell = convert(CGPoint(x: 0, y: contentBottom), to: cell).y
        let overflow = bottomInCell - cell.bounds.height
        guard overflow >= 1 else {
            lastTableCellShortSignature = nil
            return
        }
        let signature = "\(length):\(Int(cell.bounds.height)):\(Int(overflow))"
        guard signature != lastTableCellShortSignature else { return }
        lastTableCellShortSignature = signature
        let key = (cell as? SelfSizingCell)?.contentKey ?? "-"
        AppLogger(category: "CellSizing").warning(
            "[TableCellShort] key=\(key) cellH=\(String(format: "%.1f", cell.bounds.height)) "
            + "contentBottom=\(String(format: "%.1f", bottomInCell)) overflow=\(String(format: "%.1f", overflow)) "
            + "tvH=\(String(format: "%.1f", bounds.height)) tcW=\(String(format: "%.0f", textContainer.size.width)) storageLen=\(length)")
    }
    #endif

    override func layoutSubviews() {
        let layoutStart = CACurrentMediaTime()
        defer {
            let elapsed = (CACurrentMediaTime() - layoutStart) * 1000
            #if DEBUG
            if elapsed >= 2, ScrollMetricsRecorder.shared.isEnabled {
                ScrollMetricsRecorder.shared.record(kind: "tvl", a: elapsed, b: Double(bounds.height),
                    key: SelectableMarkdownView.diagId(self),
                    note: "len=\(textStorage.length) win=\(window == nil ? 0 : 1) w=\(Int(bounds.width))")
            }
            #endif
            if elapsed >= 50 {
                let attrLen = self.textStorage.length
                let head = attrLen > 0
                    ? (self.textStorage.string as NSString)
                        .substring(to: min(40, attrLen))
                        .replacingOccurrences(of: "\n", with: "⏎")
                    : ""
                let ptr = String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
                LoggingManager.shared.writeRawLine(
                    category: "MarkdownLayout",
                    level: "WARN",
                    message: "[HangFix][LayoutSubviews] 💀 \(String(format: "%.0f", elapsed))ms tv=\(ptr) attrLen=\(attrLen) bounds=\(String(format: "%.0fx%.0f", self.bounds.width, self.bounds.height)) head=\"\(head)\""
                )
                LoggingManager.shared.flush()
            }
        }
        super.layoutSubviews()

        if textContainer.size.height < CGFloat.greatestFiniteMagnitude {
            textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        if searchHighlightLayer != nil { updateSearchAttachmentOutlines() }

        #if DEBUG
        reportTableCellShortIfNeeded()
        #endif

        let currentWidth = textContainer.size.width

        let widthDelta = abs(currentWidth - lastLayoutWidth)
        if currentWidth > 0 && widthDelta > 0.5 {
            lastLayoutWidth = currentWidth
            if let coord = (self.delegate as? SelectableMarkdownView.Coordinator) {
                coord.cachedSizes.removeAll(keepingCapacity: true)
            }
            lastSizedStorageLen = -1
            lastSizedWidth = -1
            if let storage = self.textStorage as? NSTextStorage, storage.length > 0 {
                var ranges: [NSRange] = []
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
                    if let table = value as? TableAttachment {
                        table.invalidateCachedLayoutForWidthChange()
                        ranges.append(range)
                    }
                }
                if !ranges.isEmpty, let lm = self.layoutManager as? PsycheLayoutManager {
                    for r in ranges {
                        lm.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
                    }
                }
            }
            if !attachmentViews.isEmpty {
                refreshAttachmentViews()
            } else if hasUnrenderedAttachments {
                updateAttachmentViews()
                invalidateIntrinsicContentSize()
                invalidateCellSizeIfNeeded()
            } else {
                invalidateIntrinsicContentSize()
                invalidateCellSizeIfNeeded()
            }
            return
        }

        guard !attachmentViews.isEmpty,
              let layoutManager = self.layoutManager as? PsycheLayoutManager,
              let textStorage = self.textStorage as? NSTextStorage else { return }
        let fullRange = NSRange(location: 0, length: textStorage.length)

        textStorage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let attachId = ObjectIdentifier(attachment)
            guard let view = attachmentViewMap[attachId] else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: self.textContainer)
            var inlineOrigin = self.inlineAttachmentOrigin(
                for: attachment, characterRange: range,
                glyphRange: glyphRange, layoutManager: layoutManager)
            if boundingRect.origin == .zero {
                layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: textStorage.length))
                let retryGlyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let retry = layoutManager.boundingRect(forGlyphRange: retryGlyphRange, in: self.textContainer)
                if retry.origin != .zero {
                    boundingRect = retry
                    inlineOrigin = self.inlineAttachmentOrigin(
                        for: attachment, characterRange: range,
                        glyphRange: retryGlyphRange, layoutManager: layoutManager)
                }
            }
            if boundingRect.origin != .zero || view.frame.origin == .zero {
                let target = inlineOrigin ?? boundingRect.origin
                if view.frame.origin != target {
                    view.frame.origin = target
                }
            }
        }
        #if DEBUG
        let msgId = (self.delegate as? SelectableMarkdownView.Coordinator)?.renderer.messageId?.uuidString.prefix(8)
        MarkdownSnapshotCollector.captureIfEnabled(
            textView: self,
            phase: "afterLayoutSubviews",
            messageId: msgId.map(String.init),
            isMeasureView: false
        )
        MessageListSnapshotCollector.captureIfEnabled(
            from: self,
            trigger: "mtv.layoutSubviews",
            triggerDetail: String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
        )
        #endif
    }
}
