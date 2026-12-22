//
//  SelectableMarkdownView+FirstSeed.swift
//  Psyche
//

import UIKit

extension SelectableMarkdownView {
    /// Height the representable will report at `width`, or nil when it cannot be known exactly before
    /// display.
    @MainActor
    static func firstDisplayHeight(markdown: String,
                                   cachedContent: MarkdownContent?,
                                   cachedAttributedString: NSAttributedString?,
                                   messageId: UUID,
                                   blockId: UUID,
                                   width: CGFloat) -> CGFloat? {
        guard width > 1, !markdown.isEmpty else { return nil }
        guard cachedAttributedString != nil || cachedContent != nil else { return nil }

        let attributed: NSAttributedString
        if let prebuilt = cachedAttributedString, !containsTable(prebuilt) {
            attributed = prebuilt
        } else {
            let renderer = sharedRenderer(for: messageId)
            renderer.messageId = messageId
            renderer.blockId = blockId
            let content = cachedContent ?? MarkdownContent(prepareMarkdownForRender(markdown))
            attributed = autoreleasepool { renderer.render(blocks: content.blocks) }
        }
        guard attributed.length > 0 else { return nil }

        var hasAttachment = false
        var hasOtherAttachment = false
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, stop in
            guard let value else { return }
            if value is TableAttachment || value is ThematicBreakAttachment {
                hasAttachment = true
            } else {
                hasOtherAttachment = true
                stop.pointee = true
            }
        }
        guard !hasOtherAttachment else { return nil }

        let textView = firstSeedTextView
        textView.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        textView.attributedText = attributed
        defer { textView.attributedText = NSAttributedString() }
        let height = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return hasAttachment ? height : ceil(height)
    }

    private static func containsTable(_ string: NSAttributedString) -> Bool {
        var found = false
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length), options: []) { value, _, stop in
            if value is TableAttachment {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Configured like `Coordinator.measureTextView`.
    @MainActor private static let firstSeedTextView: SelectableMarkdownTextView = {
        let textView = SelectableMarkdownTextView()
        textView.isScrollEnabled = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.backgroundColor = .clear
        return textView
    }()
}
