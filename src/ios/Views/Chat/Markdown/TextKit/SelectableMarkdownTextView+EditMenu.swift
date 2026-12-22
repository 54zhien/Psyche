//
//  SelectableMarkdownTextView+EditMenu.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let blocked: Set<String> = ["paste:", "cut:", "delete:", "_addShortcut:"]
        if blocked.contains(NSStringFromSelector(action)) {
            return false
        }
        let actionName = NSStringFromSelector(action)
        if actionName.localizedCaseInsensitiveContains("image") {
            return false
        }
        if actionName == "_share:" || actionName == "share:" {
            return false
        }
        if action == #selector(copyMarkdown(_:))
            || action == #selector(copyRichText(_:))
            || action == #selector(shareMessagesFromMenu(_:)) {
            return true
        }
        if action == #selector(searchInChatFromMenu(_:)) {
            return onSearchInChat != nil
        }
        if action == #selector(addSelectionToChatInput(_:)) {
            return selectedRange.length > 0
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Append the currently-selected text to the active chat's input field via the
    /// `chatInputAppendRequested` notification.
    @objc func addSelectionToChatInput(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        let snippet = plainTextWithTables(in: selectedRange)
        NotificationCenter.default.post(
            name: .chatInputAppendRequested,
            object: nil,
            userInfo: ["text": snippet]
        )
        resignFirstResponder()
    }

    /// Copies the raw Markdown source to the pasteboard.
    @objc func copyMarkdown(_ sender: Any?) {
        var md = rawMarkdown
        md = md.replacingOccurrences(of: "\\(", with: "$")
        md = md.replacingOccurrences(of: "\\)", with: "$")
        md = md.replacingOccurrences(of: "\\[", with: "$$")
        md = md.replacingOccurrences(of: "\\]", with: "$$")
        UIPasteboard.general.string = md
    }

    /// Override the standard Copy so selections spanning tables include table cell text instead of a single
    /// space (the default attachment fallback).
    override func copy(_ sender: Any?) {
        let range = selectedRange.length > 0 ? selectedRange : NSRange(location: 0, length: attributedText.length)
        UIPasteboard.general.string = plainTextWithTables(in: range)
    }

    /// Invokes the Share… closure plumbed through from SwiftUI.
    @objc func shareMessagesFromMenu(_ sender: Any?) {
        onShareMessages?()
    }

    /// Opens the chat's search bar.
    @objc func searchInChatFromMenu(_ sender: Any?) {
        var prefill: String?
        if selectedRange.length > 0 {
            let selected = plainTextWithTables(in: selectedRange, includeCode: true)
            let firstLine = selected.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
            prefill = trimmed.isEmpty ? nil : String(trimmed.prefix(100))
        }
        let callback = onSearchInChat
        resignFirstResponder()
        callback?(prefill)
    }

    // MARK: - [T-selection-menu-psyche-tts] Psyche TTS menu actions

    @objc func readReplyFromMenu(_ sender: Any?) {
        onReadAloud?()
    }

    @objc func readSelectionFromMenu(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        onSpeakText?(plainTextWithTables(in: selectedRange, includeCode: false))
    }

    /// Copies the rendered rich text (RTF) to the pasteboard.
    @objc func copyRichText(_ sender: Any?) {
        let range = selectedRange.length > 0 ? selectedRange : NSRange(location: 0, length: attributedText.length)
        let subAttr = attributedText.attributedSubstring(from: range)
        if let rtfData = try? subAttr.data(from: NSRange(location: 0, length: subAttr.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            UIPasteboard.general.setData(rtfData, forPasteboardType: "public.rtf")
        }
        UIPasteboard.general.string = plainTextWithTables(in: range)
    }

    /// Whole-reply rich text.
    @objc func copyFullRichText(_ sender: Any?) {
        let full = NSRange(location: 0, length: attributedText.length)
        let subAttr = attributedText.attributedSubstring(from: full)
        if let rtfData = try? subAttr.data(from: NSRange(location: 0, length: subAttr.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            UIPasteboard.general.setData(rtfData, forPasteboardType: "public.rtf")
        }
        UIPasteboard.general.string = plainTextWithTables(in: full)
    }

    /// Whole reply as plain text: paragraph structure only, no markdown syntax.
    @objc func copyFullPlainText(_ sender: Any?) {
        let full = NSRange(location: 0, length: attributedText.length)
        UIPasteboard.general.string = plainTextWithTables(in: full)
    }

    /// Returns the plain-text representation of `range`, expanding any `TableAttachment` runs into
    /// tab-separated cell text so multi-block selections that span a table preserve table content on copy.
    private func plainTextWithTables(in range: NSRange, includeCode: Bool = true) -> String {
        SelectionTextExpander.expand(attributedText ?? NSAttributedString(), in: range, includeCode: includeCode)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .speech)
        builder.remove(menu: .share)
        let copyFull = UIMenu(
            title: AppLocalized("Copy Full Reply"),
            image: PsycheIcon.uiImage(for: "doc.on.doc", pointSize: 17),
            children: [
                UICommand(
                    title: AppLocalized("Copy as Markdown"),
                    image: PsycheIcon.uiImage(for: "text.quote", pointSize: 17),
                    action: #selector(copyMarkdown(_:))
                ),
                UICommand(
                    title: AppLocalized("Copy as Rich Text"),
                    image: PsycheIcon.uiImage(for: "doc.richtext", pointSize: 18),
                    action: #selector(copyFullRichText(_:))
                ),
                UICommand(
                    title: AppLocalized("Copy as Plain Text"),
                    image: PsycheIcon.uiImage(for: "text.alignleft", pointSize: 17),
                    action: #selector(copyFullPlainText(_:))
                ),
            ]
        )
        var extras: [UIMenuElement] = [copyFull]
        if selectedRange.length > 0, onSpeakText != nil {
            extras.append(UICommand(
                title: AppLocalized("Read Selection"),
                image: PsycheIcon.uiImage(for: "speaker.wave.1", pointSize: 17),
                action: #selector(readSelectionFromMenu(_:))
            ))
        }
        if onReadAloud != nil {
            extras.append(UICommand(
                title: AppLocalized("Read from Start"),
                image: PsycheIcon.uiImage(for: "speaker.wave.2", pointSize: 17),
                action: #selector(readReplyFromMenu(_:))
            ))
        }
        let extrasMenu = UIMenu(title: "", options: .displayInline, children: extras)
        builder.insertSibling(extrasMenu, afterMenu: .standardEdit)
        if selectedRange.length > 0 {
            let addToInput = UIMenu(title: "", options: .displayInline, children: [
                UICommand(
                    title: AppLocalized("Add to Chat Input"),
                    image: PsycheIcon.uiImage(for: "text.insert", pointSize: 18),
                    action: #selector(addSelectionToChatInput(_:))
                )
            ])
            builder.insertSibling(addToInput, afterMenu: .standardEdit)
        }
        var chatWide: [UIMenuElement] = []
        if onSearchInChat != nil {
            chatWide.append(UICommand(
                title: AppLocalized("Search in Chat"),
                image: PsycheIcon.uiImage(for: "magnifyingglass", pointSize: 17),
                action: #selector(searchInChatFromMenu(_:))
            ))
        }
        if onShareMessages != nil {
            chatWide.append(UICommand(
                title: AppLocalized("Share Chat…"),
                image: PsycheIcon.uiImage(for: "square.and.arrow.up", pointSize: 17),
                action: #selector(shareMessagesFromMenu(_:))
            ))
        }
        if !chatWide.isEmpty {
            builder.insertChild(UIMenu(title: "", options: .displayInline, children: chatWide), atEndOfMenu: .root)
        }
    }
}
