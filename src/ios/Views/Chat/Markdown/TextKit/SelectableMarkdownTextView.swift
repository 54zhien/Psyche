//
//  SelectableMarkdownTextView.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - SelectableMarkdownTextView

/// Non-editable, selectable UITextView subclass for rendering Markdown as NSAttributedString.
final class SelectableMarkdownTextView: UITextView, UIGestureRecognizerDelegate {
    var attachmentViews: [UIView] = []
    /// Returns true if the text storage contains NSTextAttachment objects but no attachment views have been
    /// created yet.
    var hasUnrenderedAttachments: Bool {
        guard attachmentViews.isEmpty,
              let storage = textStorage as? NSTextStorage else { return false }
        var found = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }
    /// Whether a same-markdown attachment recovery has already been scheduled/performed for the current
    /// attributedText snapshot.
    var hasScheduledRecoveryForCurrentContent = false

    /// Invoked when the user picks "Share…" from the text selection menu.
    var onShareMessages: (() -> Void)?

    /// Coalesce guard for math-attachment `onLoad` refreshes.
    private var pendingMathRefresh = false

    /// Schedule at most one `refreshAttachmentViews()` per runloop tick from math-attachment `onLoad`
    /// callbacks.
    func scheduleCoalescedMathRefresh() {
        guard !pendingMathRefresh else { return }
        pendingMathRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingMathRefresh = false
            self.refreshAttachmentViews()
        }
    }

    /// Reset whenever attributedText content changes, so a future same-markdown reappear may recover once
    /// if attachments are missing/incomplete.
    func resetAttachmentRecoveryState() {
        hasScheduledRecoveryForCurrentContent = false
    }

    /// Re-render formula bitmaps when the light/dark style flips.
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
              let storage = textStorage as? NSTextStorage else { return }
        var invalidated = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if let math = value as? MathAttachment {
                math.invalidateRenderForInterfaceStyleChange()
                invalidated += 1
            }
        }
        guard invalidated > 0 else { return }
        AppLogger(category: "MathSync").info("[MathSync] interface style changed — re-rendering \(invalidated) formula(s)")
        scheduleCoalescedMathRefresh()
    }

    var needsAttachmentRecovery: Bool {
        guard let storage = textStorage as? NSTextStorage else { return false }

        var expected = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if value != nil { expected += 1 }
        }

        guard expected > 0 else { return false }

        if attachmentViews.count != expected {
            return true
        }

        if attachmentViews.contains(where: { $0.superview !== self }) {
            return true
        }

        return false
    }

    /// Maps attachment identity (ObjectIdentifier) to its current UIView, for reuse during streaming.
    var attachmentViewMap: [ObjectIdentifier: UIView] = [:]

    /// Fingerprint of the last successful updateAttachmentViews invocation.
    var lastUAVStorageLen: Int = -1
    var lastUAVWidth: CGFloat = -1
    var lastUAVViewCount: Int = -1
    /// [TableDedupBug] Tracks the sum of all TableAttachments' contentGeneration at the moment of the last
    /// successful `updateAttachmentViews` pass.
    var lastUAVTableGenSum: UInt64 = 0
    /// Maps code block sequential index to its current UIView, for reuse when content changes (new
    /// attachment object but same visual position).
    var codeBlockViewCache: [Int: UIView] = [:]
    /// Tracks the last textContainer width used for layout, to detect rotation/size changes.
    var lastLayoutWidth: CGFloat = 0
    /// Tracks the last computed intrinsic content height to detect when height changes and the parent
    /// collection view cell needs to re-self-size.
    var lastComputedHeight: CGFloat = 0

    /// Fingerprint inputs that produced `lastComputedHeight`.
    var lastRefreshStorageLen: Int = -1
    var lastRefreshWidth: CGFloat = -1

    var lastSizedStorageLen: Int = -1
    var lastSizedWidth: CGFloat = -1
    /// Sum of every TableAttachment's `contentGeneration` at the moment of the last successful
    /// sizeThatFits.
    var lastSizedTableGenSum: UInt64 = 0
    /// Raw markdown source for "Copy Markdown" action.
    var rawMarkdown: String = ""

    // MARK: Attachment-layout re-entry guards (defensive — image-attachment hang)
    /// Set while `refreshAttachmentViews` is executing.
    var isRefreshingAttachments = false
    /// Set while `invalidateCellSizeIfNeeded` is executing.
    var isInvalidatingCellSize = false
    /// Armed when a REAL height change was detected during a deferSelfSizing window and the correction had
    /// to be skipped.
    var pendingDeferredRemeasure = false
    /// Set alongside `pendingDeferredRemeasure` when a correction is skipped inside a deferSelfSizing
    /// window.
    var deferredCorrectionPending = false
    /// Records the last time the layout loop tripped the re-entry guard, for watchdog diagnostics.
    var reentryGuardHits: Int = 0

    /// Set when `refreshAttachmentViews` was dropped because the view was detached from window (`window ==
    /// nil`).
    var pendingRefreshAfterWindowAttach = false

    /// Method B burst-coalescing state - see `refreshAttachmentViews()`.
    var isCoalescingRefresh = false
    var coalescedRefreshPending = false

    init() {
        let textStorage = NSTextStorage()
        let layoutManager = PsycheLayoutManager()
        let textContainer = NSTextContainer()
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        super.init(frame: .zero, textContainer: textContainer)

        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        dataDetectorTypes = []
        textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        backgroundColor = .clear
        if #available(iOS 18.0, *) { writingToolsBehavior = .none }
        textContainer.lineBreakMode = .byWordWrapping
        contentInset = .zero
        clipsToBounds = true
        textDragInteraction?.isEnabled = false
        linkTextAttributes = [
            .foregroundColor: SelectableMarkdownTheme().linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]

        let codeTap = UITapGestureRecognizer(target: self, action: #selector(handleInlineCodeTap(_:)))
        codeTap.delegate = self
        addGestureRecognizer(codeTap)
        inlineCodeTapGesture = codeTap

        let tracker = UILongPressGestureRecognizer(target: self, action: #selector(handleSelectionDragTrack(_:)))
        tracker.minimumPressDuration = 0
        tracker.cancelsTouchesInView = false
        tracker.delaysTouchesBegan = false
        tracker.delaysTouchesEnded = false
        tracker.delegate = self
        addGestureRecognizer(tracker)
        selectionDragTracker = tracker
    }

    override func addInteraction(_ interaction: any UIInteraction) {
        if #unavailable(iOS 17.0), interaction is UIContextMenuInteraction {
            return
        }
        super.addInteraction(interaction)
    }

    private weak var selectionDragTracker: UILongPressGestureRecognizer?

    private weak var inlineCodeTapGesture: UITapGestureRecognizer?
    /// Called when the user taps a blank (non-link, non-code) area.
    var onTapBlank: ((CGPoint) -> Void)?
    /// [#414] When set, a blank tap reaches `onTapBlank` only if this returns true at tap time (this block
    /// is the text block the usage capsule sits under) AND the tap lies in the block's last
    /// `UsageTapBand.lineCount` visual.
    var blankTapEligible: (() -> Bool)?

    /// Track whether the implementation have an active (non-empty) text selection and notify the parent
    /// NoAnimationCollectionView.
    private var hadSelection = false
    /// Offsets (from beginningOfDocument) of the previous selection's start/end, so the implementation can
    /// tell which handle is the one being dragged this change.
    private var prevSelStartOffset: Int?
    private var prevSelEndOffset: Int?

    func updateSelectionState() {
        let hasSelection = selectedTextRange.map { !$0.isEmpty } ?? false
        let cv = findCollectionView()
        if hasSelection != hadSelection {
            hadSelection = hasSelection
            cv?.hasActiveTextSelection = hasSelection
        }
        guard let cv else { return }
        guard hasSelection, let range = selectedTextRange else {
            prevSelStartOffset = nil
            prevSelEndOffset = nil
            cv.stopSelectionAutoScroll()
            return
        }
        let startOff = offset(from: beginningOfDocument, to: range.start)
        let endOff = offset(from: beginningOfDocument, to: range.end)
        let draggingEnd: UITextPosition
        if let pe = prevSelEndOffset, endOff != pe {
            draggingEnd = range.end
        } else if let ps = prevSelStartOffset, startOff != ps {
            draggingEnd = range.start
        } else {
            draggingEnd = range.end
        }
        prevSelStartOffset = startOff
        prevSelEndOffset = endOff
        draggingHandleIsEnd = (draggingEnd === range.end)
    }

    /// Which selection handle the user is currently dragging (true = end/right, false = start/left).
    private var draggingHandleIsEnd = true

    /// Tracks the live selection-handle drag touch and drives the collection view's edge auto-scroll off
    /// it.
    @objc private func handleSelectionDragTrack(_ g: UILongPressGestureRecognizer) {
        guard let cv = findCollectionView() else { return }
        switch g.state {
        case .began, .changed:
            let hasSelection = selectedTextRange.map { !$0.isEmpty } ?? false
            guard hasSelection else { cv.stopSelectionAutoScroll(); return }
            let touchPoint = g.location(in: cv)
            cv.onAutoScrollStep = { [weak self, weak cv] pt in
                guard let self, let cv else { return }
                self.extendSelectionToTouch(pointInCollectionView: pt, cv: cv)
            }
            cv.updateSelectionAutoScroll(touchPoint: touchPoint)
        case .ended, .cancelled, .failed:
            cv.onAutoScrollStep = nil
            cv.stopSelectionAutoScroll()
        default:
            break
        }
    }

    /// After an auto-scroll step, extend the dragging end of the selection to the document position now
    /// under the held touch, so the range follows the scrolled-in content (the iMessage-style behavior).
    private func extendSelectionToTouch(pointInCollectionView pt: CGPoint, cv: NoAnimationCollectionView) {
        let pointInSelf = cv.convert(pt, to: self)
        guard let touchPos = closestPosition(to: pointInSelf),
              let current = selectedTextRange else { return }
        let newRange: UITextRange?
        if draggingHandleIsEnd {
            newRange = textRange(from: current.start, to: touchPos)
        } else {
            newRange = textRange(from: touchPos, to: current.end)
        }
        guard let r = newRange, !r.isEmpty else { return }
        if let cur = selectedTextRange,
           compare(cur.start, to: r.start) == .orderedSame,
           compare(cur.end, to: r.end) == .orderedSame {
            return
        }
        selectedTextRange = r
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let cv = findCollectionView()
        cv?.offsetLocked = true
        let result = super.becomeFirstResponder()
        cv?.offsetLocked = false
        if result { cv?.trackedTextResponder = self }
        return result
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let cv = findCollectionView()
        if cv?.isApplyingSnapshot == true {
            responderLogger.warning("[Responder] resignFirstResponder DURING applySnapshot — pre-apply endEditing missed this responder")
        }
        cv?.offsetLocked = true
        let result = super.resignFirstResponder()
        cv?.offsetLocked = false
        if cv?.trackedTextResponder === self { cv?.trackedTextResponder = nil }
        clearSelectionStateOnResign(cv)
        return result
    }

    /// Selection/auto-scroll teardown that must happen whenever this text view loses focus, independent of
    /// whether `super` ran synchronously or was deferred.
    private func clearSelectionStateOnResign(_ cv: NoAnimationCollectionView?) {
        if hadSelection {
            hadSelection = false
            cv?.hasActiveTextSelection = false
        }
        prevSelStartOffset = nil
        prevSelEndOffset = nil
        cv?.stopSelectionAutoScroll()
    }

    /// Walk the superview chain to find the parent NoAnimationCollectionView.
    func findCollectionView() -> NoAnimationCollectionView? {
        var view: UIView? = superview
        while let v = view {
            if let cv = v as? NoAnimationCollectionView { return cv }
            view = v.superview
        }
        return nil
    }

    /// Walk up the view hierarchy to find the enclosing UICollectionViewCell.
    func findCell() -> UICollectionViewCell? {
        var view: UIView? = superview
        while let v = view {
            if let cell = v as? UICollectionViewCell { return cell }
            view = v.superview
        }
        return nil
    }

    @objc private func handleInlineCodeTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let point = gesture.location(in: self)
        let windowPoint = self.convert(point, to: nil)

        for subview in attachmentViews {
            if subview.frame.contains(point) {
                tapLogger.debug("[tap] hit attachment view at \(String(format: "%.0f,%.0f", point.x, point.y)) — ignored")
                return
            }
        }

        var fraction: CGFloat = 0
        let charIndex = layoutManager.characterIndex(
            for: point,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )

        let isBeyondText = charIndex >= textStorage.length
        let isInGlyphRect: Bool
        if !isBeyondText {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
            let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            isInGlyphRect = lineRect.contains(point)
        } else {
            isInGlyphRect = false
        }
        let isBlankArea = isBeyondText || !isInGlyphRect

        tapLogger.debug("[tap] point=\(String(format: "%.0f,%.0f", point.x, point.y)) charIdx=\(charIndex) len=\(textStorage.length) fraction=\(String(format: "%.2f", fraction)) inGlyph=\(isInGlyphRect) isBlank=\(isBlankArea) hasOnTapBlank=\(onTapBlank != nil)")

        if isBlankArea {
            guard blankTapPassesUsageBand(point) else {
                tapLogger.debug("[tap] blank area outside the usage band — ignored")
                return
            }
            if let onTapBlank {
                tapLogger.debug("[tap] blank area → calling onTapBlank windowPt=\(String(format: "%.0f,%.0f", windowPoint.x, windowPoint.y))")
                onTapBlank(windowPoint)
            } else {
                tapLogger.debug("[tap] blank area but no onTapBlank handler")
            }
            return
        }

        // Inline code: copy it
        if let codeText = textStorage.attribute(.inlineCodeText, at: charIndex, effectiveRange: nil) as? String {
            tapLogger.debug("[tap] inline code → copy")
            UIPasteboard.general.string = codeText
            showCopiedFeedback(at: charIndex)
            return
        }

        let isLink = textStorage.attribute(.link, at: charIndex, effectiveRange: nil) != nil
        tapLogger.debug("[tap] on text content (link=\(isLink)) — not handled")
    }

    private let tapLogger = AppLogger(category: "MarkdownTap")

    private func showCopiedFeedback(at charIndex: Int) {
        var effectiveRange = NSRange()
        guard textStorage.attribute(.inlineCodeText, at: charIndex, effectiveRange: &effectiveRange) != nil else { return }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: effectiveRange, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)

        let flash = UIView(frame: rect.insetBy(dx: -2, dy: -1))
        flash.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.18)
        flash.layer.cornerRadius = 4
        flash.isUserInteractionEnabled = false
        addSubview(flash)

        let toast = UILabel()
        toast.text = "Copied"
        toast.font = .systemFont(ofSize: 11, weight: .medium)
        toast.textColor = .white
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toast.textAlignment = .center
        toast.layer.cornerRadius = 4
        toast.clipsToBounds = true
        toast.sizeToFit()
        toast.frame.size.width += 12
        toast.frame.size.height += 4
        toast.center = CGPoint(x: rect.midX, y: rect.minY - toast.frame.height / 2 - 4)
        if toast.frame.minX < 0 { toast.frame.origin.x = 0 }
        if toast.frame.maxX > bounds.width { toast.frame.origin.x = bounds.width - toast.frame.width }
        toast.alpha = 0
        addSubview(toast)

        UIView.animate(withDuration: 0.15) { toast.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: 0.8, options: []) {
            flash.alpha = 0
            toast.alpha = 0
        } completion: { _ in
            flash.removeFromSuperview()
            toast.removeFromSuperview()
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == self.panGestureRecognizer {
            let location = gestureRecognizer.location(in: self)
            for subview in attachmentViews {
                if subview.frame.contains(location) {
                    if let codeScroll = findCodeScrollView(in: subview) {
                        let vel = self.panGestureRecognizer.velocity(in: self)
                        let horizontal = abs(vel.x) > abs(vel.y)
                        let usableH = codeScroll.bounds.height - codeScroll.contentInset.bottom
                        let canScrollH = codeScroll.contentSize.width > codeScroll.bounds.width + 0.5
                        let canScrollV = codeScroll.contentSize.height > usableH + 0.5
                        if (horizontal && canScrollH) || (!horizontal && canScrollV) {
                            return false
                        }
                    }
                }
            }
        }
        if gestureRecognizer === inlineCodeTapGesture {
            if let sel = selectedTextRange, !sel.isEmpty { return false }
            let point = gestureRecognizer.location(in: self)
            for subview in attachmentViews {
                if subview.frame.contains(point) { return false }
            }
            let idx = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
            let isBeyondText = idx >= textStorage.length
            let isInGlyphRect: Bool
            if !isBeyondText {
                let gi = layoutManager.glyphIndexForCharacter(at: idx)
                let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: gi, effectiveRange: nil)
                isInGlyphRect = lineRect.contains(point)
            } else {
                isInGlyphRect = false
            }
            let isBlankArea = isBeyondText || !isInGlyphRect
            if isBlankArea { return onTapBlank != nil && blankTapPassesUsageBand(point) }
            if textStorage.attribute(.link, at: idx, effectiveRange: nil) != nil { return false }
            if textStorage.attribute(.inlineCodeText, at: idx, effectiveRange: nil) != nil { return true }
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// [#414] Whether a blank tap at `point` (this view's coordinates) may toggle the usage capsule.
    func blankTapPassesUsageBand(_ point: CGPoint) -> Bool {
        guard let eligible = blankTapEligible else { return true }
        return UsageTapBand.contains(point: point, lineRects: visualLineRects(),
                                     blockTop: bounds.minY, blockBottom: bounds.maxY,
                                     isLastTextBlock: eligible())
    }

    /// [#414] Every visual line (soft-wrapped line fragment) of the laid-out text, in this view's
    /// coordinates.
    func visualLineRects() -> [CGRect] {
        let glyphs = layoutManager.glyphRange(for: textContainer)
        guard glyphs.length > 0 else { return [] }
        var rects: [CGRect] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            rects.append(rect.offsetBy(dx: self.textContainerInset.left, dy: self.textContainerInset.top))
        }
        return rects
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === selectionDragTracker || otherGestureRecognizer === selectionDragTracker {
            return true
        }
        if gestureRecognizer === inlineCodeTapGesture {
            return otherGestureRecognizer is UITapGestureRecognizer
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === inlineCodeTapGesture,
           otherGestureRecognizer is UILongPressGestureRecognizer {
            if otherGestureRecognizer === selectionDragTracker { return false }
            return true
        }
        return false
    }

    /// The code block's own UIScrollView - the view that actually scrolls (the UITextView inside it is
    /// created with `isScrollEnabled = false`).
    private func findCodeScrollView(in view: UIView) -> UIScrollView? {
        for sub in view.subviews {
            if let sv = sub as? UIScrollView { return sv }
            if let found = findCodeScrollView(in: sub) { return found }
        }
        return nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Stored state used by the extension files

    /// Read the WHOLE reply from the start via the Psyche TTS stack (vm.readReplyFromStart).
    var onReadAloud: (() -> Void)?
    /// Speak an arbitrary text snippet via the Psyche TTS stack (vm.speakText).
    var onSpeakText: ((String) -> Void)?
    /// "Search in Chat" from the selection menu; receives the selected text (nil when nothing is selected)
    /// as the query.
    var onSearchInChat: ((String?) -> Void)?

    /// The search highlight of the block shown here, the occurrences found in the displayed text, and the
    /// outline layer drawn over code blocks / tables holding a match.
    var searchHighlightToken: ChatSearchHighlightToken?
    var searchHighlightSub: AnyCancellable?
    var searchHighlightDimmed = false
    var searchHighlightRefreshScheduled = false
    var searchHits: [ChatSearchHit] = []
    var searchHighlightCurrentOrdinal: Int?
    var searchHighlightLayer: CAShapeLayer?

    /// Anchor character index for Shift+Click range selection.
    var selectionAnchor: Int?

    #if DEBUG
    var lastTableCellShortSignature: String?
    #endif

    /// Called after content changes to detect height growth and invalidate the parent UICollectionView
    /// cell's self-sizing so the layout re-measures it.
    let cellSizeLogger = AppLogger(category: "CellSize")
}

// BEGIN UsageTapBand
/// [#414] Where a blank tap may toggle a reply's token-usage capsule.
enum UsageTapBand {
    static let lineCount = 5

    /// The responding vertical range, or nil when the block has no lines.
    static func band(lineRects: [CGRect], blockTop: CGFloat, blockBottom: CGFloat) -> ClosedRange<CGFloat>? {
        var tops: [CGFloat: CGRect] = [:]
        for r in lineRects where r.height > 0 { tops[r.minY] = tops[r.minY].map { $0.union(r) } ?? r }
        let lines = tops.values.sorted { $0.minY < $1.minY }
        guard let last = lines.last else { return nil }
        let top = lines.count < lineCount ? blockTop : lines[lines.count - lineCount].minY
        let bottom = max(blockBottom, last.maxY)
        return min(top, bottom)...bottom
    }

    static func contains(point: CGPoint, lineRects: [CGRect], blockTop: CGFloat, blockBottom: CGFloat,
                         isLastTextBlock: Bool) -> Bool {
        guard isLastTextBlock,
              let range = band(lineRects: lineRects, blockTop: blockTop, blockBottom: blockBottom) else { return false }
        return range.contains(point.y)
    }
}
// END UsageTapBand
