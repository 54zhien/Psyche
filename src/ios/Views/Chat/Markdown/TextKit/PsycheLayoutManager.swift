//
//  PsycheLayoutManager.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - PsycheLayoutManager

/// Custom NSLayoutManager subclass.
final class PsycheLayoutManager: NSLayoutManager {

    /// Breathing room painted past the last visible glyph on a wrapped line.
    private static let inlineCodeTrailingInset: CGFloat = 2

    /// Corner radius of the inline-code pill.
    private static let inlineCodeCornerRadius: CGFloat = 5

    /// Character ranges filled with the search highlight (see SelectableMarkdownTextView+SearchHighlight).
    var searchHighlightRanges: [NSRange] = []
    var searchHighlightCurrent: NSRange?
    var searchHighlightDimmed = false
    /// Told after every storage edit, so highlights are found again in the new text.
    var onTextStorageEdited: (() -> Void)?

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorage.EditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int,
                                 invalidatedRange invalidatedCharRange: NSRange) {
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange,
                             changeInLength: delta, invalidatedRange: invalidatedCharRange)
        onTextStorageEdited?()
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        drawSearchHighlights(forGlyphRange: glyphsToShow, at: origin)
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: UIColor) {
        guard let textStorage = self.textStorage else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }

        var hasInlineCode = false
        if charRange.location + charRange.length <= textStorage.length {
            textStorage.enumerateAttribute(.inlineCodeBackground, in: charRange, options: []) { value, _, _ in
                if value != nil { hasInlineCode = true }
            }
        }

        guard hasInlineCode, let context = UIGraphicsGetCurrentContext() else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }

        let bgColor = psycheInlineCodeBackgroundColor.resolvedColor(with: UITraitCollection.current)
        context.saveGState()
        context.setFillColor(bgColor.cgColor)

        let glyphRange = self.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)

        var lineFragCount = 0
        enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, _, _ in
            lineFragCount += 1
        }

        var pillRects: [CGRect] = []

        var lineFragRects: [CGRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange) { lineFragRect, _, _, _, _ in
            lineFragRects.append(lineFragRect)
        }
        let perLineRects = Self.splitRectsPerLine(
            (0..<rectCount).map { rectArray[$0] }, lineFragments: lineFragRects)

        for var rawRect in perLineRects {
            guard rawRect.width > 2 else { continue }

            var hasVisibleText = false
            var correctedOriginY: CGFloat = rawRect.minY
            var correctedHeight: CGFloat = rawRect.height
            var visibleMaxX: CGFloat = .nan
            var visibleMinX: CGFloat = .nan
            enumerateLineFragments(forGlyphRange: glyphRange) { lineFragRect, usedRect, _, lineGlyphRange, _ in
                guard lineFragRect.midY >= rawRect.minY && lineFragRect.midY <= rawRect.maxY else { return }
                let overlapStart = max(glyphRange.location, lineGlyphRange.location)
                let overlapEnd = min(NSMaxRange(glyphRange), NSMaxRange(lineGlyphRange))
                guard overlapEnd > overlapStart else { return }
                let overlapCharRange = self.characterRange(forGlyphRange: NSRange(location: overlapStart, length: overlapEnd - overlapStart), actualGlyphRange: nil)
                guard overlapCharRange.length > 0 else { return }
                let overlapText = (textStorage.string as NSString).substring(with: overlapCharRange)
                if !overlapText.trimmingCharacters(in: .whitespaces).isEmpty {
                    hasVisibleText = true

                    // [T-ios-inline-code-quote-band] Measure out to the last
                    // non-whitespace character of this line's slice. A wrapped
                    // line keeps the space it broke on inside its used rect, so
                    // the rect TextKit hands us reaches past the final glyph —
                    // and in a blockquote (headIndent set, no tailIndent) that
                    // is the container's full width, which is the right-hand
                    // band in the report. The last line has no break space and
                    // is already tight, which is why only the earlier lines
                    // looked wrong.
                    // [T-ios-inline-code-pad-gap] The span's U+200A padding
                    // is not a break space and stays inside the pill.
                    let trailingWS = Self.trailingBreakWhitespaceCount(overlapText)
                    let visibleCharRange = NSRange(location: overlapCharRange.location,
                                                   length: max(0, overlapCharRange.length - trailingWS))
                    if visibleCharRange.length > 0 {
                        let visibleGlyphRange = self.glyphRange(forCharacterRange: visibleCharRange,
                                                                actualCharacterRange: nil)
                        if let tc = self.textContainer(forGlyphAt: visibleGlyphRange.location,
                                                       effectiveRange: nil) {
                            let box = self.boundingRect(forGlyphRange: visibleGlyphRange, in: tc)
                            visibleMaxX = visibleMaxX.isNaN ? box.maxX : max(visibleMaxX, box.maxX)
                            visibleMinX = visibleMinX.isNaN ? box.minX : min(visibleMinX, box.minX)
                        }
                    }

                    if rawRect.height > usedRect.height + 2 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                    if lineFragCount == 1 && rawRect.height < usedRect.height * 0.8 {
                        correctedOriginY = usedRect.minY
                        correctedHeight = usedRect.height
                    }
                }
            }
            guard hasVisibleText else { continue }

            rawRect = CGRect(x: rawRect.minX, y: correctedOriginY, width: rawRect.width, height: correctedHeight)

            if !visibleMinX.isNaN, visibleMinX > rawRect.minX, visibleMinX < rawRect.maxX {
                rawRect.size.width -= visibleMinX - rawRect.minX
                rawRect.origin.x = visibleMinX
            }

            if !visibleMaxX.isNaN, visibleMaxX > rawRect.minX {
                let padded = visibleMaxX + Self.inlineCodeTrailingInset
                if padded < rawRect.maxX {
                    rawRect.size.width = padded - rawRect.minX
                }
            }

            let codeFont = textStorage.attribute(.font, at: charRange.location, effectiveRange: nil) as? UIFont
            let fontLineHeight = codeFont?.lineHeight ?? rawRect.height
            let bgPaddingV: CGFloat = 2
            let bgHeight = min(fontLineHeight + bgPaddingV * 2, rawRect.height)
            let bgY = rawRect.midY - bgHeight / 2 - 0.5
            let rect = CGRect(x: rawRect.minX - 0.5, y: bgY, width: rawRect.width + 1, height: bgHeight)
            pillRects.append(rect)
        }

        Self.paintInlineCodeRects(pillRects, in: context)
        context.fillPath()
        context.restoreGState()
    }

    // BEGIN trailingBreakWhitespaceCount
    /// How many characters at the end of a code span's line slice the visible-glyph clamp may cut off: the
    /// whitespace a wrapped line broke on, but not the U+200A the renderer appends as the span's padding.
    static func trailingBreakWhitespaceCount(_ text: String) -> Int {
        var count = 0
        for ch in text.reversed() {
            guard ch.isWhitespace, ch != "\u{200A}" else { break }
            count += 1
        }
        return count
    }
    // END trailingBreakWhitespaceCount

    // BEGIN splitRectsPerLine
    /// Split each background rect TextKit passed into one rect per line fragment it covers (by the
    /// fragment's vertical midpoint), keeping the rect's horizontal extent and taking the fragment's
    /// vertical one.
    static func splitRectsPerLine(_ rects: [CGRect], lineFragments: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for raw in rects {
            let covered = lineFragments.filter { $0.midY >= raw.minY && $0.midY <= raw.maxY }
            guard covered.count > 1 else {
                out.append(raw)
                continue
            }
            for line in covered {
                out.append(CGRect(x: raw.minX, y: line.minY, width: raw.width, height: line.height))
            }
        }
        return out
    }
    // END splitRectsPerLine

    /// Draw the pills for ONE inline-code span, joining them vertically when the span wrapped across lines.
    static func paintInlineCodeRects(_ rects: [CGRect], in context: CGContext) {
        guard !rects.isEmpty else { return }
        let radius = inlineCodeCornerRadius

        guard rects.count > 1 else {
            context.addPath(UIBezierPath(roundedRect: rects[0], cornerRadius: radius).cgPath)
            return
        }

        var ordered = rects.sorted { $0.minY < $1.minY }

        for i in 0..<(ordered.count - 1) {
            let gap = ordered[i + 1].minY - ordered[i].maxY
            guard gap > 0 else { continue }
            let meet = ordered[i].maxY + gap / 2
            ordered[i].size.height = meet - ordered[i].minY
            let nextBottom = ordered[i + 1].maxY
            ordered[i + 1].origin.y = meet
            ordered[i + 1].size.height = nextBottom - meet
        }

        for (i, rect) in ordered.enumerated() {
            let corners: UIRectCorner
            switch i {
            case 0: corners = [.topLeft, .topRight]
            case ordered.count - 1: corners = [.bottomLeft, .bottomRight]
            default: corners = []
            }
            let path = corners.isEmpty
                ? UIBezierPath(rect: rect)
                : UIBezierPath(roundedRect: rect,
                               byRoundingCorners: corners,
                               cornerRadii: CGSize(width: radius, height: radius))
            context.addPath(path.cgPath)
        }
    }
}
