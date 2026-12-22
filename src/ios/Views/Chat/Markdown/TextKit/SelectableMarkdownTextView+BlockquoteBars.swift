//
//  SelectableMarkdownTextView+BlockquoteBars.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    // MARK: Blockquote Bars

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        drawBlockquoteBars(in: rect)
    }

    private func drawBlockquoteBars(in rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              let textStorage = self.textStorage as? NSTextStorage,
              let layoutManager = self.layoutManager as? PsycheLayoutManager else { return }

        let theme = SelectableMarkdownTheme()
        let fullRange = NSRange(location: 0, length: textStorage.length)

        struct BarSpan {
            let depth: Int
            var rect: CGRect
        }
        var spans: [BarSpan] = []

        func addBarSpan(depth: Int, range: NSRange) {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }

            var spanRect: CGRect = .null
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                spanRect = spanRect.isNull ? usedRect : spanRect.union(usedRect)
            }
            guard !spanRect.isNull, spanRect.height > 0 else { return }

            if let last = spans.last, last.depth == depth,
               spanRect.minY <= last.rect.maxY + 2 {
                spans[spans.count - 1].rect = last.rect.union(spanRect)
            } else {
                spans.append(BarSpan(depth: depth, rect: spanRect))
            }
        }

        textStorage.enumerateAttribute(.blockquoteDepth, in: fullRange, options: []) { value, range, _ in
            guard let depth = value as? Int, depth > 0 else { return }
            addBarSpan(depth: depth, range: range)
        }

        for span in spans {
            let height = span.rect.maxY - span.rect.minY
            guard height > 1 else { continue }
            context.saveGState()
            context.setFillColor(theme.blockquoteBarColor.cgColor)
            for d in 1...span.depth {
                let x = CGFloat(d - 1) * 13 + 1
                let barRect = CGRect(x: x, y: span.rect.minY, width: 3, height: height)
                context.addPath(UIBezierPath(roundedRect: barRect, cornerRadius: 2).cgPath)
            }
            context.fillPath()
            context.restoreGState()
        }
    }
}
