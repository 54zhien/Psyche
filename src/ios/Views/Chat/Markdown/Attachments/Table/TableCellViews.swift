//
//  TableCellViews.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

final class TableCellTextView: UITextView, UITextViewDelegate {
    var onOpenURL: ((URL) -> Void)?
    /// Called when the text view resigns first responder (selection dismissed).
    var onResignFirstResponder: (() -> Void)?
    /// Closure that copies the entire table.
    var copyTableAction: (() -> Void)?
    /// Closure that copies the full table as a PNG image.
    var copyTableImageAction: (() -> Void)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        self.delegate = self
    }

    /// TextKit1 stack backed by a PsycheLayoutManager so inline-code spans (marked with
    /// `.inlineCodeBackground`) draw the same rounded background as body inline code via
    /// fillBackgroundRectArray.
    convenience init() {
        let textStorage = NSTextStorage()
        let layoutManager = PsycheLayoutManager()
        let textContainer = NSTextContainer()
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
        self.init(frame: .zero, textContainer: textContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func addInteraction(_ interaction: any UIInteraction) {
        if #unavailable(iOS 17.0), interaction is UIContextMenuInteraction {
            return
        }
        super.addInteraction(interaction)
    }

    override func becomeFirstResponder() -> Bool {
        let cv = findCollectionView()
        cv?.offsetLocked = true
        let result = super.becomeFirstResponder()
        cv?.offsetLocked = false
        if result { cv?.trackedTextResponder = self }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let cv = findCollectionView()
        if cv?.isApplyingSnapshot == true {
            responderLogger.warning("[Responder] table-cell resignFirstResponder DURING applySnapshot — pre-apply endEditing missed this responder")
        }
        cv?.offsetLocked = true
        let result = super.resignFirstResponder()
        cv?.offsetLocked = false
        if cv?.trackedTextResponder === self { cv?.trackedTextResponder = nil }
        onResignFirstResponder?()
        return result
    }

    private func findCollectionView() -> NoAnimationCollectionView? {
        var view: UIView? = superview
        while let v = view {
            if let cv = v as? NoAnimationCollectionView { return cv }
            view = v.superview
        }
        return nil
    }

    // MARK: Edit menu — append "Copy Table" + "Add to Chat Input" alongside the standard items.

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copyTable) { return copyTableAction != nil }
        if action == #selector(copyTableImage) { return copyTableImageAction != nil }
        if action == #selector(addSelectionToChatInput(_:)) {
            return selectedRange.length > 0
        }
        if action == #selector(readSelectedAloud) { return selectedRange.length > 0 }
        if action == #selector(readAllAloud) { return !text.isEmpty }
        let blocked: Set<String> = ["paste:", "cut:", "delete:", "_addShortcut:",
                                     "_speak:", "_accessibilitySpeak:"]
        let actionName = NSStringFromSelector(action)
        if actionName.contains("speak") || actionName.contains("Speak") { return false }
        if blocked.contains(actionName) { return false }
        if actionName.localizedCaseInsensitiveContains("image") {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc func copyTable() {
        copyTableAction?()
    }

    @objc func copyTableImage() {
        copyTableImageAction?()
    }

    @objc func readSelectedAloud() {
        guard selectedRange.length > 0,
              let range = Range(selectedRange, in: text) else { return }
        VoiceOutputPlayer.shared.stopAll()
        Self.activateReadAloudState()
        VoiceOutputPlayer.shared.enqueueSegmented(String(text[range]), sessionId: VoiceOutputPlayer.manualOwnerId)
    }

    @objc func readAllAloud() {
        VoiceOutputPlayer.shared.stopAll()
        Self.activateReadAloudState()
        VoiceOutputPlayer.shared.enqueueSegmented(text, sessionId: VoiceOutputPlayer.manualOwnerId)
    }

    /// Menu-triggered read-aloud bypasses AIChatViewModel's reply-TTS flow, so mirror
    /// `readReplyFromStart`'s pre-flight here.
    static func activateReadAloudState() {
        VoiceOutputPlayer.shared.clearPauseForExplicitReadAloud()
        let state = VoiceOutputState.shared
        if !state.isEnabled { state.isEnabled = true }
        if state.isMuted { state.isMuted = false }
        if let vm = state.activeController as? AIChatViewModel {
            vm.isReadingAloud = true
            vm.speechPaused = false
            vm.syncSpeechStateToGlobal(registerActive: true)
        } else {
            state.syncState(reading: true, paused: false,
                            speed: VoiceOutputPreferences.speedMultiplier)
        }
    }

    /// Same as SelectableMarkdownTextView.addSelectionToChatInput - posts a `chatInputAppendRequested`
    /// notification with the selected cell text.
    @objc func addSelectionToChatInput(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        let snippet = SelectionTextExpander.expand(attributedText ?? NSAttributedString(),
                                                   in: selectedRange, includeCode: true)
        NotificationCenter.default.post(
            name: .chatInputAppendRequested,
            object: nil,
            userInfo: ["text": snippet]
        )
        resignFirstResponder()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        var children: [UICommand] = []
        if selectedRange.length > 0 {
            children.append(
                UICommand(
                    title: AppLocalized("Add to Chat Input"),
                    image: PsycheIcon.uiImage(for: "text.insert", pointSize: 18),
                    action: #selector(addSelectionToChatInput(_:))
                )
            )
        }
        if copyTableAction != nil {
            children.append(
                UICommand(
                    title: AppLocalized("Copy Table"),
                    image: PsycheIcon.uiImage(for: "tablecells", pointSize: 18),
                    action: #selector(copyTable)
                )
            )
            if copyTableImageAction != nil {
                children.append(
                    UICommand(
                        title: AppLocalized("Copy Table Image"),
                        image: PsycheIcon.uiImage(for: "tablecells.badge.ellipsis", pointSize: 18),
                        action: #selector(copyTableImage)
                    )
                )
            }
        }
        if selectedRange.length > 0 {
            children.append(
                UICommand(
                    title: AppLocalized("Read Selected Aloud"),
                    image: PsycheIcon.uiImage(for: "speaker.wave.2", pointSize: 17),
                    action: #selector(readSelectedAloud)
                )
            )
        }
        children.append(
            UICommand(
                title: AppLocalized("Read All Aloud"),
                image: PsycheIcon.uiImage(for: "play.circle", pointSize: 17),
                action: #selector(readAllAloud)
            )
        )
        builder.remove(menu: .speech)
        let menu = UIMenu(title: "", options: .displayInline, children: children)
        builder.insertSibling(menu, afterMenu: .standardEdit)
    }

    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if interaction == .invokeDefaultAction, let onOpenURL {
            onOpenURL(URL)
            return false
        }
        return true
    }
}

/// Lightweight UILabel used for table cells without links.
final class TableCellLabel: UILabel, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    /// The attributed string to hand off to the UITextView when activated.
    var selectableAttributedText: NSAttributedString?
    /// Closure that copies the entire parent table.
    var copyTableAction: (() -> Void)?
    /// Closure that copies the full table as a PNG image.
    var copyTableImageAction: (() -> Void)?
    /// Currently promoted UITextView (if any).
    private weak var activeTextView: TableCellTextView?
    /// Window-level tap gesture used to dismiss the promoted text view.
    private var dismissTap: UITapGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        lp.minimumPressDuration = 0.4
        addGestureRecognizer(lp)

        let dt = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        dt.numberOfTapsRequired = 2
        addGestureRecognizer(dt)

        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        removeDismissTap()
        activeTextView?.removeFromSuperview()
    }

    // MARK: Rounded inline-code background


    override var attributedText: NSAttributedString? {
        get { super.attributedText }
        set { super.attributedText = newValue.map(Self.strippingSquareCodeBackground) }
    }

    /// Returns a copy with `.backgroundColor` removed from any inline-code range (ranges carrying
    /// `.inlineCodeBackground`), leaving other background colors - if any - intact.
    private static func strippingSquareCodeBackground(_ attr: NSAttributedString) -> NSAttributedString {
        let full = NSRange(location: 0, length: attr.length)
        var hasCode = false
        attr.enumerateAttribute(.inlineCodeBackground, in: full, options: []) { value, _, stop in
            if value != nil { hasCode = true; stop.pointee = true }
        }
        guard hasCode else { return attr }
        let mutable = NSMutableAttributedString(attributedString: attr)
        attr.enumerateAttribute(.inlineCodeBackground, in: full, options: []) { value, range, _ in
            if value != nil { mutable.removeAttribute(.backgroundColor, range: range) }
        }
        return mutable
    }

    override func drawText(in rect: CGRect) {
        paintInlineCodeBackgrounds()
        super.drawText(in: rect)
    }

    /// Lay the attributed text out in a transient TextKit1 stack matching the label's bounds, then fill a
    /// rounded rect behind each inline-code range.
    private func paintInlineCodeBackgrounds() {
        guard let attr = super.attributedText, attr.length > 0,
              let ctx = UIGraphicsGetCurrentContext() else { return }
        let full = NSRange(location: 0, length: attr.length)
        var codeRanges: [NSRange] = []
        attr.enumerateAttribute(.inlineCodeBackground, in: full, options: []) { value, range, _ in
            if value != nil { codeRanges.append(range) }
        }
        guard !codeRanges.isEmpty else { return }

        let storage = NSTextStorage(attributedString: attr)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = numberOfLines
        container.lineBreakMode = lineBreakMode
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)

        let usedHeight = manager.usedRect(for: container).height
        let yOffset = max(0, (bounds.height - usedHeight) / 2)

        let bgColor = psycheInlineCodeBackgroundColor.resolvedColor(with: traitCollection)
        ctx.saveGState()
        ctx.setFillColor(bgColor.cgColor)
        for range in codeRanges {
            let glyphRange = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            manager.enumerateEnclosingRects(forGlyphRange: glyphRange,
                                            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                            in: container) { rectPtr, _ in
                let r = rectPtr.offsetBy(dx: 0, dy: yOffset).insetBy(dx: -1, dy: -0.5)
                guard r.width > 2 else { return }
                let path = UIBezierPath(roundedRect: r, cornerRadius: 5)
                ctx.addPath(path.cgPath)
            }
        }
        ctx.fillPath()
        ctx.restoreGState()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        promoteToTextView()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        promoteToTextView()
    }

    // MARK: UIContextMenuInteractionDelegate

    /// Right-click (external mouse / trackpad) promotes the cell to a selectable UITextView with its text
    /// already selected - matching the long-press flow.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        promoteToTextView()
        return nil
    }

    /// Replace this label with a selectable UITextView and immediately activate selection.
    private func promoteToTextView() {
        guard let parent = superview, activeTextView == nil else { return }

        let tv = TableCellTextView()
        tv.isEditable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.attributedText = selectableAttributedText ?? attributedText

        let extraPad: CGFloat = 12
        tv.frame = CGRect(
            x: frame.origin.x,
            y: frame.origin.y - extraPad,
            width: frame.width,
            height: frame.height + extraPad * 2
        )
        tv.textContainerInset = UIEdgeInsets(top: extraPad, left: 0, bottom: extraPad, right: 0)

        tv.onResignFirstResponder = { [weak self] in
            self?.demoteTextView()
        }

        tv.copyTableAction = copyTableAction
        tv.copyTableImageAction = copyTableImageAction

        activeTextView = tv
        isHidden = true
        parent.addSubview(tv)

        UIMenuController.shared.menuItems = [
            UIMenuItem(title: AppLocalized("Add to Chat Input"), action: #selector(TableCellTextView.addSelectionToChatInput(_:))),
            UIMenuItem(title: AppLocalized("Copy Table"), action: #selector(TableCellTextView.copyTable)),
            UIMenuItem(title: AppLocalized("Copy Table Image"), action: #selector(TableCellTextView.copyTableImage)),
        ]

        DispatchQueue.main.async { [weak self, weak tv] in
            guard let tv else { return }
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: 0, length: tv.attributedText?.length ?? 0)

            UIMenuController.shared.showMenu(from: tv, rect: tv.bounds)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.installDismissTap()
            }
        }
    }

    /// Adds a tap recognizer to the window so that tapping *anywhere* outside the edit menu dismisses the
    /// promoted text view.
    private func installDismissTap() {
        guard let window = activeTextView?.window, dismissTap == nil else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDismissTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        dismissTap = tap
    }

    private func removeDismissTap() {
        if let tap = dismissTap {
            tap.view?.removeGestureRecognizer(tap)
            dismissTap = nil
        }
    }

    @objc private func handleDismissTap(_ gesture: UITapGestureRecognizer) {
        activeTextView?.resignFirstResponder()
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === dismissTap, UIMenuController.shared.isMenuVisible {
            return false
        }
        return true
    }

    /// Remove the promoted UITextView and show the label again.
    private func demoteTextView() {
        removeDismissTap()
        activeTextView?.onResignFirstResponder = nil
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        isHidden = false
        UIMenuController.shared.menuItems = nil
    }
}
