import SwiftUI
import UIKit

/// The system text view owns composing text, the insertion point and undo.
struct RoomMentionField: UIViewRepresentable {
    @Binding var draft: RoomMentionDraft
    @Binding var focused: Bool
    let placeholder: String
    let members: [RoomMention]
    let portraits: [String: UIImage]
    var expanded: Bool = false
    var onExpand: (() -> Void)? = nil
    var sendSource: ComposerSendSource? = nil
    @Environment(\.colorScheme) private var scheme

    final class Field: UITextView {
        var wantsFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, wantsFocus, !isFirstResponder { becomeFirstResponder() }
        }

        // Move only a standalone tag. Paragraph alignment would also center
        // the next typed characters and change the IME's attributed text.
        private func tagInset(for width: CGFloat) -> CGFloat {
            // A typed mention keeps the space that committed the name.
            guard textStorage.length > 0,
                  let tag = textStorage.attribute(.attachment, at: 0, effectiveRange: nil) as? RoomMentionAttachment,
                  textStorage.length == 1 || textStorage.string.dropFirst().allSatisfy({ $0 == " " || $0 == "　" })
            else { return 0 }
            let spare = width - tag.bounds.width
            return max(0, min(spare, floor((spare + RoomMentionAttachment.caretGap) / 2)))
        }

        func alignTag() {
            let inset = tagInset(for: bounds.width)
            if textContainerInset.left != inset { textContainerInset.left = inset }
        }

        func naturalHeight(forWidth width: CGFloat) -> CGFloat {
            let line = ceil((font ?? .preferredFont(forTextStyle: .body)).lineHeight)
            guard width > 0, !text.isEmpty else { return line }
            let size = CGSize(width: width - tagInset(for: width), height: .greatestFiniteMagnitude)
            if abs(textContainer.size.width - size.width) > 0.5 || textContainer.size.height < size.height {
                textContainer.size = size
            }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let extra = layoutManager.extraLineFragmentRect
            return max(line, ceil(extra.height > 0 ? max(used.maxY, extra.maxY) : used.maxY))
        }

        // A mention can be taller than the system font and still occupy
        // exactly one line. Ask TextKit about actual wraps, not pixel height.
        var hasMultipleLines: Bool {
            if text.last?.isNewline == true { return true }
            guard bounds.width > 0, !text.isEmpty else { return false }
            layoutManager.ensureLayout(for: textContainer)
            let glyphCount = layoutManager.numberOfGlyphs
            guard glyphCount > 0 else { return false }
            var first = NSRange()
            _ = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first)
            return NSMaxRange(first) < glyphCount
        }

        override func layoutSubviews() {
            alignTag()
            super.layoutSubviews()
            guard bounds.width > 0 else { return }
            let line = ceil((font ?? .preferredFont(forTextStyle: .body)).lineHeight)
            let shouldScroll = naturalHeight(forWidth: bounds.width) > 5 * line
            if isScrollEnabled != shouldScroll { isScrollEnabled = shouldScroll }
        }

        override func copy(_ sender: Any?) {
            guard selectedRange.length > 0 else { return }
            let selection = attributedText.attributedSubstring(from: selectedRange)
            UIPasteboard.general.string = RoomMentionDraft.plain(selection)
        }

        override func cut(_ sender: Any?) {
            guard selectedRange.length > 0 else { return }
            copy(sender)
            deleteBackward()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.backgroundColor = .clear
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = PsycheUIColors.textPrimary
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        field.showsVerticalScrollIndicator = false
        field.scrollsToTop = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        sendSource?.attach(field)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        sendSource?.attach(field)
        field.accessibilityLabel = placeholder
        if coordinator.displayed !== draft.content, field.markedTextRange == nil {
            coordinator.applying = true
            field.attributedText = draft.content
            field.alignTag()
            field.selectedRange = draft.selection
            field.typingAttributes = RoomMentionDraft.attributes
            if field.isFirstResponder { field.scrollRangeToVisible(draft.selection) }
            coordinator.displayed = draft.content
            coordinator.applying = false
        }
        field.wantsFocus = focused
        if focused, !field.isFirstResponder, field.window != nil {
            field.becomeFirstResponder()
        } else if !focused, field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: Field, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let line = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight)
        let height = field.naturalHeight(forWidth: width)
        return CGSize(width: width, height: min(5 * line, height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RoomMentionField
        var displayed: NSAttributedString?
        var applying = false

        init(_ parent: RoomMentionField) { self.parent = parent }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.focused { parent.focused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.focused { parent.focused = false }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !applying else { return }
            var draft = parent.draft
            draft.read(textView.attributedText, selection: textView.selectedRange)
            displayed = draft.content
            if textView.markedTextRange == nil {
                draft.finishTypedMentions(members: parent.members, portraits: parent.portraits,
                                          dark: parent.scheme == .dark)
            }
            parent.draft = draft
            if let field = textView as? Field {
                field.alignTag()
                if !parent.expanded, field.markedTextRange == nil, field.hasMultipleLines {
                    parent.onExpand?()
                }
            }
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                      replacementText text: String) -> Bool {
            // A first Return opens the editor above the controls. Preserve
            // marked text so input methods can confirm their composition.
            if text == "\n", textView.markedTextRange == nil, !parent.expanded, let expand = parent.onExpand {
                expand()
                if textView.text.isEmpty, range.length == 0 { return false }
            }
            return true
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !applying, parent.draft.content.length == textView.textStorage.length,
                  parent.draft.selection != textView.selectedRange else { return }
            parent.draft.selection = textView.selectedRange
        }
    }
}
