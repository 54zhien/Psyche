//
//  SelectableMarkdownTextView+SelectionDismissal.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    // MARK: Selection Dismissal

    /// Clear text selection on the first tap outside the selected range.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else {
            super.touchesBegan(touches, with: event)
            return
        }

        let point = touch.location(in: self)
        let glyphIndex = layoutManager.glyphIndex(for: point, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let isShift = event?.modifierFlags.contains(.shift) == true

        if !isShift,
           charIndex < textStorage.length,
           textStorage.attribute(.link, at: charIndex, effectiveRange: nil) != nil {
            super.touchesBegan(touches, with: event)
            return
        }

        if isShift {
            let anchor = selectionAnchor ?? selectedRange.location
            let newStart = min(anchor, charIndex)
            let newEnd = max(anchor, charIndex)
            selectedRange = NSRange(location: newStart, length: newEnd - newStart)
            if selectionAnchor == nil { selectionAnchor = anchor }
            return
        }

        selectionAnchor = nil

        let sel = selectedRange
        guard sel.length > 0 else {
            super.touchesBegan(touches, with: event)
            return
        }

        let selEnd = sel.location + sel.length
        let isInOrAtEdge = NSLocationInRange(charIndex, sel) || charIndex == selEnd

        if isInOrAtEdge {
            super.touchesBegan(touches, with: event)
            return
        }

        let selGlyphRange = layoutManager.glyphRange(forCharacterRange: sel, actualCharacterRange: nil)
        let selRect = layoutManager.boundingRect(forGlyphRange: selGlyphRange, in: textContainer)
        let handleMargin: CGFloat = 44
        if selRect.insetBy(dx: -handleMargin, dy: -handleMargin).contains(point) {
            super.touchesBegan(touches, with: event)
            return
        }

        selectedRange = NSRange(location: charIndex, length: 0)
        resignFirstResponder()
    }
}
