import UIKit

/// The system text renderer owns inline decoration, selection and links.
/// Only search matches and room portraits need custom drawing.
final class PsycheLayoutManager: NSLayoutManager {
    /// [T-in-chat-search] Character ranges filled with the search highlight
    /// (see SelectableMarkdownTextView+SearchHighlight). Drawing only.
    var searchHighlightRanges: [NSRange] = []
    var searchHighlightCurrent: NSRange?
    var searchHighlightDimmed = false
    var hasRoomPortraits = false
    /// [T-in-chat-search] Told after every storage edit, so highlights are
    /// found again in the new text. Nil unless a search highlight is bound.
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
        guard hasRoomPortraits, let storage = textStorage, let container = textContainers.first else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(RoomMarkdownMentions.portraitKey, in: visible) { value, range, _ in
            guard let image = value as? UIImage else { return }
            let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = self.boundingRect(forGlyphRange: glyphs, in: container)
            let side = min(box.width, box.height)
            image.draw(in: CGRect(x: origin.x + box.minX, y: origin.y + box.midY - side / 2,
                                  width: side, height: side))
        }
    }
}
