import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - PastableTextView (paste image/file support)


class PastableUITextView: UITextView, UIDropInteractionDelegate {
    /// Clip only while scrolling.
    override var isScrollEnabled: Bool {
        didSet { clipsToBounds = isScrollEnabled }
    }

    /// Replace the whole text from code (the SwiftUI binding changed: cleared after send, draft restored,
    /// session switched).
    func applyProgrammaticText(_ newText: String) {
        text = newText
        undoManager?.removeAllActions()
    }

    var onPasteImage: ((UIImage) -> Void)?
    var onPasteFile: ((URL) -> Void)?
    /// Long pasted text → the vm stashes it and returns the `[pasted#N]` literal to insert. nil (not wired)
    /// falls through to a plain text paste - never to the removed file conversion.
    var onPasteLongText: ((String) -> String?)?
    var onCaretChange: ((Int) -> Void)?
    var onReturnKey: (() -> Void)?
    /// Returns true if the arrow key was consumed (slash menu active).
    var onArrowUp: (() -> Bool)?
    /// Returns true if the arrow key was consumed (slash menu active).
    var onArrowDown: (() -> Bool)?
    /// Returns true if Tab was consumed (slash menu autocomplete).
    var onTab: (() -> Bool)?
    /// The composer's natural growth cap.
    static let defaultMaxHeight: CGFloat = 120
    /// Extra height below the first line when the composer is at its smallest.
    static let minHeightExtra: CGFloat = 1

    /// The composer's smallest height: one line of the input font plus `minHeightExtra`.
    static func minHeight(for font: UIFont?) -> CGFloat {
        (font?.lineHeight ?? 20) + minHeightExtra
    }
    /// The height at which typing stops growing the composer and starts scrolling inside it.
    var maxHeight: CGFloat = PastableUITextView.defaultMaxHeight

    /// A FIXED height the user dragged the composer to.
    var pinnedHeight: CGFloat?

    var allowsFirstResponder = false

    override var canBecomeFirstResponder: Bool {
        allowsFirstResponder && super.canBecomeFirstResponder
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        allowsFirstResponder = true
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard allowsFirstResponder, !isFirstResponder, !isDragging, !isDecelerating,
              window != nil, isEditable else { return }
        if let touch = touches.first, let pos = closestPosition(to: touch.location(in: self)) {
            selectedTextRange = textRange(from: pos, to: pos)
        }
        becomeFirstResponder()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self || (hit.map { $0.isDescendant(of: self) } ?? false) {
            allowsFirstResponder = true
        }
        return hit
    }

    private var dropInteractionInstalled = false
    private lazy var customDropInteraction = UIDropInteraction(delegate: self)

    /// Install a custom drop interaction that intercepts file/image drops before the default UITextView
    /// text-drop behavior converts them to text.
    func installDropInteraction() {
        guard !dropInteractionInstalled else { return }
        dropInteractionInstalled = true
        addInteraction(customDropInteraction)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        for interaction in interactions {
            if interaction is UIDropInteraction && interaction !== customDropInteraction {
                removeInteraction(interaction)
            }
        }
    }

    // MARK: - UIDropInteractionDelegate

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        true
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        for item in session.items {
            let provider = item.itemProvider
            let types = provider.registeredTypeIdentifiers

            let hasFileType = types.contains(where: { id in
                guard let ut = UTType(id) else { return false }
                return ut.conforms(to: .fileURL)
                    || ut.conforms(to: .image)
                    || ut.conforms(to: .movie)
                    || ut.conforms(to: .pdf)
                    || ut.conforms(to: .data) && !ut.conforms(to: .plainText)
            })
            let hasFileName = provider.suggestedName.map {
                !($0 as NSString).pathExtension.isEmpty
            } ?? false

            let isFile = hasFileType || hasFileName

            if isFile {
                let fileTypeID = types.first(where: { id in
                    guard let ut = UTType(id) else { return false }
                    return ut.conforms(to: .fileURL)
                }) ?? types.first(where: { id in
                    guard let ut = UTType(id) else { return false }
                    return ut.conforms(to: .image) || ut.conforms(to: .movie)
                        || ut.conforms(to: .pdf) || ut.conforms(to: .data)
                })

                if let fileTypeID {
                    if UTType(fileTypeID)?.conforms(to: .fileURL) == true {
                        provider.loadItem(forTypeIdentifier: fileTypeID) { [weak self] data, _ in
                            guard let data = data as? Data,
                                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                            DispatchQueue.main.async { self?.onPasteFile?(url) }
                        }
                    } else {
                        provider.loadFileRepresentation(forTypeIdentifier: fileTypeID) { [weak self] url, _ in
                            guard let url else { return }
                            let tmp = FileManager.default.temporaryDirectory
                                .appendingPathComponent(UUID().uuidString.prefix(8) + "_" + url.lastPathComponent)
                            try? FileManager.default.copyItem(at: url, to: tmp)
                            DispatchQueue.main.async { self?.onPasteFile?(tmp) }
                        }
                    }
                    continue
                }
            }

            if provider.canLoadObject(ofClass: String.self) {
                provider.loadObject(ofClass: String.self) { [weak self] object, _ in
                    guard let text = object as? String else { return }
                    DispatchQueue.main.async { self?.insertText(text) }
                }
                continue
            }
        }
    }

    private var _inputAccessoryView: UIView? = {
        let v = UIView(frame: .zero)
        v.translatesAutoresizingMaskIntoConstraints = true
        return v
    }()
    override var inputAccessoryView: UIView? {
        get {
            if #available(iOS 27, *) { return nil }
            if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad { return nil }
            return _inputAccessoryView
        }
        set { _inputAccessoryView = newValue }
    }

    override var keyCommands: [UIKeyCommand]? {
        let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleReturnKey))
        let newline = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturnKey))
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleArrowUp))
        up.wantsPriorityOverSystemBehavior = true
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleArrowDown))
        down.wantsPriorityOverSystemBehavior = true
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
        tab.wantsPriorityOverSystemBehavior = true
        return [send, newline, up, down, tab]
    }

    @objc private func handleReturnKey() {
        onReturnKey?()
    }

    @objc private func handleShiftReturnKey() {
        insertText("\n")
    }

    @objc private func handleArrowUp() {
        if onArrowUp?() != true {
            let start = beginningOfDocument
            if let newPos = position(from: selectedTextRange?.start ?? start, in: .up, offset: 1) {
                selectedTextRange = textRange(from: newPos, to: newPos)
            }
        }
    }

    @objc private func handleArrowDown() {
        if onArrowDown?() != true {
            let end = endOfDocument
            if let newPos = position(from: selectedTextRange?.end ?? end, in: .down, offset: 1) {
                selectedTextRange = textRange(from: newPos, to: newPos)
            }
        }
    }

    @objc private func handleTab() {
        if onTab?() != true {
            insertText("\t")
        }
    }

    /// Pure content height for `width`, measured straight from TextKit.
    func naturalHeight(forWidth width: CGFloat) -> CGFloat {
        let minimum = Self.minHeight(for: font)
        guard width > 0, !text.isEmpty else { return minimum }
        if abs(textContainer.size.width - width) > 0.5
            || textContainer.size.height < CGFloat.greatestFiniteMagnitude {
            textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        var used = layoutManager.usedRect(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if extra.height > 0 {
            used = used.union(extra)
        }
        return max(ceil(used.height), minimum)
    }

    /// Sync the scroll flag with a freshly measured content height.
    private func updateScrollState(contentHeight: CGFloat) {
        let shouldScroll = contentHeight > maxHeight
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
        }
    }

    override var intrinsicContentSize: CGSize {
        guard bounds.width > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: Self.minHeight(for: font))
        }
        let contentHeight = naturalHeight(forWidth: bounds.width)
        updateScrollState(contentHeight: contentHeight)
        if let pinnedHeight {
            return CGSize(width: UIView.noIntrinsicMetric, height: pinnedHeight)
        }
        return CGSize(width: UIView.noIntrinsicMetric,
                      height: min(contentHeight, maxHeight))
    }

    /// Whether the CURRENT text overflows `maxHeight`, measured on demand instead of read back off
    /// `isScrollEnabled`.
    var overflowsMaxHeight: Bool {
        let width = bounds.width > 0 ? bounds.width : textContainer.size.width
        guard width > 0 else { return false }
        return naturalHeight(forWidth: width) > maxHeight
    }

    /// Whether the text is scrolled to (or past) the end of its content - the point where there is nothing
    /// left to reveal by dragging up.
    var isScrolledToBottom: Bool {
        guard isScrollEnabled else { return true }
        let maxOffsetY = contentSize.height - bounds.height
        guard maxOffsetY > 0.5 else { return true }
        let bottomSlack: CGFloat = 2
        return contentOffset.y >= maxOffsetY - bottomSlack
    }

    /// Settle scrollability + content layout whenever the view's real geometry is known.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let contentHeight = naturalHeight(forWidth: bounds.width)
        let shouldScroll = contentHeight > maxHeight
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
            invalidateIntrinsicContentSize()
        }
        let surplus = max(0, bounds.height - contentHeight)
        let desiredBottomInset = shouldScroll ? 0 : surplus
        if abs(textContainerInset.bottom - desiredBottomInset) > 0.5 {
            textContainerInset = UIEdgeInsets(
                top: 0, left: 0, bottom: desiredBottomInset, right: 0)
        }
        guard shouldScroll else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        var usedHeight = used.height
        let extra = layoutManager.extraLineFragmentRect
        if extra.height > 0 { usedHeight = max(usedHeight, extra.maxY) }
        let needed = ceil(usedHeight) + textContainerInset.top + textContainerInset.bottom
        if abs(contentSize.height - needed) > 0.5 || abs(contentSize.width - bounds.width) > 0.5 {
            contentSize = CGSize(width: bounds.width, height: needed)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            let pb = UIPasteboard.general
            if pb.hasImages || pb.hasURLs || pb.hasStrings {
                return true
            }
            for provider in pb.itemProviders {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    return true
                }
            }
        }
        if action == #selector(insertLineBreakFromMenu(_:)) {
            return UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        if UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1 {
            let insert = UICommand(
                title: AppLocalized("Insert Line Break"),
                image: PsycheIcon.uiImage(for: "return", pointSize: 18),
                action: #selector(insertLineBreakFromMenu(_:))
            )
            let menu = UIMenu(title: "", options: .displayInline, children: [insert])
            builder.insertSibling(menu, afterMenu: .standardEdit)
        }
    }

    @objc func insertLineBreakFromMenu(_ sender: Any?) {
        insertText("\n")
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general

        if pb.hasURLs, let urls = pb.urls {
            let fileURLs = urls.filter { $0.isFileURL }
            if !fileURLs.isEmpty {
                for url in fileURLs {
                    pasteLog.debug("[Paste] pasting file URL \(url.lastPathComponent)")
                    onPasteFile?(url)
                }
                return
            }
        }

        let fileProviders = pb.itemProviders.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        if !fileProviders.isEmpty {
            for provider in fileProviders {
                pasteLog.debug("[Paste] loading file from itemProvider")
                provider.loadFileRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { [weak self] url, error in
                    guard let url else { return }
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString.prefix(8) + "_" + url.lastPathComponent)
                    try? FileManager.default.copyItem(at: url, to: tmp)
                    DispatchQueue.main.async { self?.onPasteFile?(tmp) }
                }
            }
            return
        }

        if pb.hasImages, let images = pb.images, !images.isEmpty {
            for image in images {
                pasteLog.debug("[Paste] pasting image \(image.size.width)x\(image.size.height)")
                onPasteImage?(image)
            }
            return
        }

        let imageProviders = pb.itemProviders.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                && !$0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }
        if !imageProviders.isEmpty {
            for provider in imageProviders {
                pasteLog.debug("[Paste] loading image from itemProvider")
                provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    guard let image = object as? UIImage else { return }
                    DispatchQueue.main.async { self?.onPasteImage?(image) }
                }
            }
            return
        }

        if let text = pb.string, PastePlaceholder.isLong(text), let handler = onPasteLongText {
            if let placeholder = handler(text) {
                pasteLog.debug("[Paste] long text (\(text.count) chars) → placeholder \(placeholder)")
                insertText(placeholder)
            } else {
                pasteLog.debug("[Paste] huge text (\(text.count) chars) → .txt attachment card, composer untouched")
            }
            return
        }

        pasteLog.debug("[Paste] pasting text fallback")
        super.paste(sender)
    }
}
