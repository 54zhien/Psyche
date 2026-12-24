import SwiftUI
import UIKit

/// The system text view owns composing text, the insertion point and undo.
struct RoomMentionField: UIViewRepresentable {
    @Binding var draft: RoomMentionDraft
    @Binding var focused: Bool
    let placeholder: String
    let members: [RoomMention]
    let portraits: [String: UIImage]
    @Environment(\.colorScheme) private var scheme

    final class Field: UITextView {
        var wantsFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, wantsFocus, !isFirstResponder { becomeFirstResponder() }
        }

        override func caretRect(for position: UITextPosition) -> CGRect {
            var rect = super.caretRect(for: position)
            let line = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight)
            if rect.height > line {
                rect.origin.y += (rect.height - line) / 2
                rect.size.height = line
            }
            return rect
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
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.accessibilityLabel = placeholder
        if coordinator.displayed !== draft.content, field.markedTextRange == nil {
            coordinator.applying = true
            field.attributedText = draft.content
            field.selectedRange = draft.selection
            field.typingAttributes = RoomMentionDraft.attributes
            field.scrollRangeToVisible(draft.selection)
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
        let height = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(5 * line, max(line, ceil(height))))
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
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !applying, parent.draft.content.length == textView.textStorage.length,
                  parent.draft.selection != textView.selectedRange else { return }
            parent.draft.selection = textView.selectedRange
        }
    }
}
