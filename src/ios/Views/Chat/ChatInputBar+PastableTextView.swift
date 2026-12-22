import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PastableTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var hasSelection: Bool
    @Binding var isScrollable: Bool
    /// True when the composer's text is scrolled to the end (or is too short to scroll at all).
    @Binding var isAtScrollBottom: Bool
    var placeholder: String
    /// Feature hints cycled while the composer is empty.
    var placeholderRotation: [String] = []
    /// Set false to pin the placeholder: focus gains never swap it for `placeholderRotation` or the
    /// usage-page entries of the rotation pool.
    var placeholderRotationEnabled: Bool = true
    /// When true, the FIRST focus rotates as well.
    var placeholderRotatesOnFirstFocus: Bool = false
    /// A request to show the context-usage line in the placeholder for a few seconds.
    var contextUsageHint: ContextUsageHint? = nil
    var onPasteImage: (UIImage) -> Void
    var onPasteFile: (URL) -> Void
    /// See PastableUITextView.onPasteLongText.
    var onPasteLongText: ((String) -> String?)?
    var onReturnKey: (() -> Void)?
    var onArrowUp: (() -> Bool)?
    var onArrowDown: (() -> Bool)?
    var onTab: (() -> Bool)?
    /// Receives the caret location (UTF-16 offset) whenever the user moves the caret or edits the text.
    var onCaretChange: ((Int) -> Void)?
    /// Fires on the real UIKit focus edge - `textViewShouldBeginEditing`, i.e. synchronously inside the
    /// tap, before the keyboard notification exists.
    var onFocusIntent: (@MainActor () -> Void)?
    /// Fires when the user replaces a SELECTED span of already-typed text with new text (before = the
    /// replaced substring, after = the replacement).
    var onSelectionReplace: ((_ before: String, _ after: String) -> Void)?
    /// Signal from the view model that the caret should programmatically move to this offset (used after
    /// inserting a mention).
    var desiredCaret: Int?

    /// Overrides `PastableUITextView.maxHeight` - the point at which typing stops growing the composer and
    /// starts scrolling inside it. nil keeps the built-in default (120pt).
    var maxHeightOverride: CGFloat?
    /// Growth cap used when `maxHeightOverride` is nil: the point where the composer stops growing and
    /// scrolls internally.
    var maxHeightCap: CGFloat? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PastableUITextView {
        let tv = PastableUITextView()
        tv.delegate = context.coordinator
        tv.font = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        tv.backgroundColor = .clear
        if let maxHeightOverride { tv.maxHeight = maxHeightOverride }
        else if let maxHeightCap { tv.maxHeight = maxHeightCap }
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        let urlBreakStyle = NSMutableParagraphStyle()
        urlBreakStyle.lineBreakMode = .byWordWrapping
        tv.textContainer.lineBreakMode = .byWordWrapping
        var typing = tv.typingAttributes
        typing[.paragraphStyle] = urlBreakStyle
        tv.typingAttributes = typing
        tv.returnKeyType = UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1 ? .send : .default
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultHigh, for: .vertical)
        tv.onPasteImage = onPasteImage
        tv.onPasteFile = onPasteFile
        tv.onPasteLongText = onPasteLongText
        tv.onReturnKey = onReturnKey
        tv.onArrowUp = onArrowUp
        tv.onArrowDown = onArrowDown
        tv.onTab = onTab
        tv.onCaretChange = onCaretChange
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        pasteLog.debug("[makeUIView] created")

        tv.installDropInteraction()

        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.tag = 999
        placeholderLabel.numberOfLines = 0
        placeholderLabel.lineBreakMode = .byWordWrapping
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        tv.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: tv.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: tv.topAnchor),
            placeholderLabel.widthAnchor.constraint(equalTo: tv.widthAnchor),
        ])
        placeholderLabel.isHidden = !text.isEmpty

        return tv
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: PastableUITextView, context: Context) -> CGSize? {
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            width = proposed
        } else if tv.bounds.width > 0 {
            width = tv.bounds.width
        } else if tv.textContainer.size.width > 0, tv.textContainer.size.width.isFinite {
            width = tv.textContainer.size.width
        } else {
            width = UIScreen.main.bounds.width
        }
        let contentHeight = tv.naturalHeight(forWidth: width)
        let effectiveMaxHeight = maxHeightOverride ?? maxHeightCap ?? tv.maxHeight
        let shouldScroll = contentHeight > effectiveMaxHeight
        if tv.isScrollEnabled != shouldScroll {
            tv.isScrollEnabled = shouldScroll
        }
        if let maxHeightOverride {
            return CGSize(width: width, height: maxHeightOverride)
        }
        return CGSize(width: width, height: min(contentHeight, effectiveMaxHeight))
    }

    func updateUIView(_ tv: PastableUITextView, context: Context) {
        context.coordinator.parent = self
        let resolvedMaxHeight = maxHeightOverride ?? maxHeightCap ?? PastableUITextView.defaultMaxHeight
        if abs(tv.maxHeight - resolvedMaxHeight) > 0.5 || tv.pinnedHeight != maxHeightOverride {
            tv.maxHeight = resolvedMaxHeight
            tv.pinnedHeight = maxHeightOverride
            tv.invalidateIntrinsicContentSize()
            tv.setNeedsLayout()
        }
        if tv.text != text, tv.markedTextRange == nil || text.isEmpty {
            let isClearing = text.isEmpty
            if tv.markedTextRange != nil {
                tv.unmarkText()
            }
            tv.applyProgrammaticText(text)
            if !text.isEmpty,
               let para = (tv.typingAttributes[.paragraphStyle] as? NSParagraphStyle) {
                let full = NSRange(location: 0, length: (tv.text as NSString).length)
                tv.textStorage.addAttribute(.paragraphStyle, value: para, range: full)
            }
            if isClearing {
                tv.selectedRange = NSRange(location: 0, length: 0)
                if let label = tv.viewWithTag(999) as? UILabel {
                    label.isHidden = false
                }
            }
            tv.invalidateIntrinsicContentSize()
            let shouldScroll = tv.overflowsMaxHeight
            if tv.isScrollEnabled != shouldScroll {
                tv.isScrollEnabled = shouldScroll
            }
            if shouldScroll {
                tv.layoutManager.ensureLayout(for: tv.textContainer)
                tv.layoutIfNeeded()
            }
        }
        tv.onPasteImage = onPasteImage
        tv.onPasteFile = onPasteFile
        tv.onPasteLongText = onPasteLongText
        tv.onReturnKey = onReturnKey
        tv.onArrowUp = onArrowUp
        tv.onArrowDown = onArrowDown
        tv.onTab = onTab

        if let want = desiredCaret {
            let length = (tv.text as NSString).length
            let clamped = max(0, min(want, length))
            if tv.selectedRange.location != clamped || tv.selectedRange.length != 0 {
                tv.selectedRange = NSRange(location: clamped, length: 0)
            }
        }

        let inputFont = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        if tv.font != inputFont {
            tv.font = inputFont
            tv.invalidateIntrinsicContentSize()
        }

        let desiredReturnKey: UIReturnKeyType = UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1 ? .send : .default
        if tv.returnKeyType != desiredReturnKey {
            tv.returnKeyType = desiredReturnKey
            if tv.isFirstResponder { tv.reloadInputViews() }
        }

        if let label = tv.viewWithTag(999) as? UILabel {
            label.isHidden = !text.isEmpty
            if label.font != inputFont, !context.coordinator.isTransientHintOnLabel { label.font = inputFont }
            context.coordinator.syncContextUsageHint(in: tv)
            context.coordinator.consumeTransientHintIfNeeded(in: tv)
            context.coordinator.refreshPlaceholderText(in: tv)
        }

        let wantsFocus = isFocused
        let hasFocus = tv.isFirstResponder
        let coordinator = context.coordinator
        if coordinator.lastRequestedFocus != wantsFocus {
            coordinator.lastRequestedFocus = wantsFocus
            coordinator.focusRevision &+= 1
            let revision = coordinator.focusRevision
            if wantsFocus != hasFocus {
                pasteLog.debug("[updateUIView] focus sync: wantsFocus=\(wantsFocus) hasFocus=\(hasFocus)")
                DispatchQueue.main.async { [weak tv, weak coordinator] in
                    guard let tv, let coordinator,
                          coordinator.focusRevision == revision,
                          coordinator.parent.isFocused == wantsFocus,
                          tv.isFirstResponder != wantsFocus else { return }
                    coordinator.isSyncingFocus = true
                    defer { coordinator.isSyncingFocus = false }
                    guard wantsFocus else {
                        pasteLog.debug("[updateUIView] calling resignFirstResponder")
                        tv.allowsFirstResponder = false
                        coordinator.isResigningForSync = true
                        tv.resignFirstResponder()
                        coordinator.isResigningForSync = false
                        tv.invalidateIntrinsicContentSize()
                        return
                    }
                    let blocked: Bool = {
                        guard let vc = tv.chatInputBarNearestViewController else { return true }
                        var walk: UIViewController? = vc
                        while let w = walk {
                            if w.presentedViewController != nil { return true }
                            walk = w.parent
                        }
                        return false
                    }()
                    guard !blocked else {
                        pasteLog.debug("[updateUIView] skipping becomeFirstResponder — a modal is presented")
                        coordinator.lastRequestedFocus = nil
                        return
                    }
                    let (leavingNow, leavingTransition) = PastableTextView.leavingTransition(of: tv)
                    let leaving = leavingNow || coordinator.holdFocusForTransition
                    pasteLog.debug("[updateUIView] refocus check leaving=\(leavingNow) hold=\(coordinator.holdFocusForTransition) interactive=\(leavingTransition?.isInteractive ?? false)")
                    guard !leaving else {
                        pasteLog.debug("[updateUIView] skipping becomeFirstResponder — page is leaving")
                        if coordinator.parent.isFocused { coordinator.parent.isFocused = false }
                        coordinator.lastRequestedFocus = false
                        leavingTransition?.animate(alongsideTransition: nil) { [weak tv, weak coordinator] context in
                            guard context.isCancelled, let tv, let coordinator,
                                  coordinator.focusRevision == revision,
                                  tv.window != nil, !tv.isFirstResponder else { return }
                            pasteLog.debug("[updateUIView] swipe cancelled — restoring focus")
                            coordinator.lastRequestedFocus = true
                            coordinator.parent.isFocused = true
                            tv.allowsFirstResponder = true
                            tv.becomeFirstResponder()
                        }
                        return
                    }
                    pasteLog.debug("[updateUIView] calling becomeFirstResponder")
                    tv.allowsFirstResponder = true
                    tv.becomeFirstResponder()
                }
            }
        }

        let scrollable = tv.overflowsMaxHeight
        if isScrollable != scrollable {
            let binding = _isScrollable
            DispatchQueue.main.async {
                binding.wrappedValue = scrollable
            }
        }
        let atBottom = tv.isScrolledToBottom
        if isAtScrollBottom != atBottom {
            let binding = _isAtScrollBottom
            DispatchQueue.main.async {
                binding.wrappedValue = atBottom
            }
        }
    }

    /// Whether the page holding `view` is being popped / dismissed, and the transition doing it when there
    /// is one.
    static func leavingTransition(of view: UIView) -> (Bool, UIViewControllerTransitionCoordinator?) {
        var walk: UIViewController? = view.chatInputBarNearestViewController
        while let w = walk {
            if w.isMovingFromParent || w.isBeingDismissed { return (true, w.transitionCoordinator) }
            for tc in [w.transitionCoordinator, w.navigationController?.transitionCoordinator].compactMap({ $0 }) {
                if let from = tc.view(forKey: .from) ?? tc.viewController(forKey: .from)?.view,
                   view.isDescendant(of: from) {
                    return (true, tc)
                }
            }
            walk = w.parent
        }
        return (false, nil)
    }

    class Coordinator: NSObject, UITextViewDelegate {
        var parent: PastableTextView
        /// Guard flag to prevent focus feedback loop between UIKit delegate → SwiftUI → updateUIView.
        var isSyncingFocus = false
        /// Last `isFocused` value the focus sync acted on; nil forces the next update to act (initial focus,
        /// retry).
        var lastRequestedFocus: Bool?
        var focusRevision = 0
        /// True only while the focus sync itself resigns the text view, so textViewDidEndEditing can tell that
        /// apart from an external resign.
        var isResigningForSync = false
        /// Set when the text view is resigned by someone else because its page is being popped; the focus sync
        /// does not re-focus until that transition completes (cancel restores focus) or the user focuses the
        /// field again.
        var holdFocusForTransition = false
        /// When `updateUIView` clears.

        init(_ parent: PastableTextView) {
            self.parent = parent
        }

        // MARK: - [T-ios-composer-placeholder-rotation] Placeholder hint cycle
        //
        // Rotation is driven by the FOCUS EDGE, not a timer: the placeholder
        // changes once each time the user focuses the empty composer. Nothing
        // runs while the view merely sits on screen, so there is no periodic
        // main-thread wakeup to pay for.
        //
        // State lives on the Coordinator, not in SwiftUI @State: the Coordinator
        // is reference-typed and survives the composer's re-renders, whereas
        // @State would be read back through a stale `self` copy — the failure
        // the voice panel's DeleteButtonState comment records.
        //
        // `textViewDidBeginEditing` is the ONLY place that picks a new entry.
        // `updateUIView` must re-resolve through `refreshPlaceholderText`, never
        // assign `parent.placeholder` directly, or a re-render would snap a
        // rotated hint back to the default.

        /// Index into `placeholderPool` of the text currently on screen.
        var placeholderPoolIndex: Int = 0
        /// False until focus has been gained once for this composer.
        var hasFocusedOnce = false

        /// The full rotation pool: the default placeholder is element 0 and is a rotation candidate like any
        /// other, so it can come back around.
        var placeholderPool: [String] {
            rotationEnabled ? [parent.placeholder] + parent.placeholderRotation : [parent.placeholder]
        }

        private var rotationEnabled: Bool { parent.placeholderRotationEnabled }

        /// The context-usage and quota lines are focus-rotation entries too, after the text entries: one per
        /// page of the latest usage figures (the parent keeps `contextUsageHint` after the transient line is
        /// consumed).
        var usagePoolPages: [ContextUsageHint.Page] {
            guard rotationEnabled else { return [] }
            guard let hint = parent.contextUsageHint else { return [] }
            return hint.pages.isEmpty ? [Self.page(of: hint, at: 0)] : hint.pages
        }

        /// Size of the whole rotation pool: text entries, then usage pages.
        var rotationPoolCount: Int { placeholderPool.count + usagePoolPages.count }

        /// The usage page at combined pool index `index`, or nil for a text entry.
        func usagePage(atPoolIndex index: Int) -> ContextUsageHint.Page? {
            let i = index - placeholderPool.count
            let pages = usagePoolPages
            return pages.indices.contains(i) ? pages[i] : nil
        }

        /// Width / base size the usage pool entry on the label was fitted for.
        var poolUsageFitWidth: CGFloat = 0
        var poolUsageFitBase: CGFloat = 0

        /// Put pool entry `index` on the label: a text entry in the input font, a usage page fitted and tinted
        /// like the transient usage line.
        func applyPoolEntry(_ index: Int, to label: UILabel, in textView: UITextView, animated: Bool) {
            let apply: () -> Void
            if let page = usagePage(atPoolIndex: index) {
                let attributed = fittedPage(page, in: textView, fallbackFont: label.font)
                poolUsageFitWidth = textView.bounds.width
                poolUsageFitBase = textView.font?.pointSize ?? label.font.pointSize
                apply = {
                    label.attributedText = attributed
                    label.accessibilityLabel = page.text
                }
            } else {
                let text = placeholderPool[min(index, placeholderPool.count - 1)]
                apply = {
                    if let font = textView.font { label.font = font }
                    label.accessibilityLabel = nil
                    label.text = text
                }
            }
            if animated, !UIAccessibility.isReduceMotionEnabled {
                UIView.transition(with: label, duration: 0.25, options: .transitionCrossDissolve, animations: apply)
            } else {
                apply()
            }
        }

        /// True while something other than the default is on screen, so `updateUIView` does not overwrite a
        /// rotated hint on the next re-render (the composer has no Equatable gate - this runs a lot).
        var isShowingRotatedHint: Bool { placeholderPoolIndex != 0 }

        // MARK: - [T-ios-context-usage-hint] Transient context-usage line

        /// Last `ContextUsageHint.generation` acted on, so a re-render that carries the same request is a
        /// no-op.
        var contextHintGeneration = 0
        /// The 0.4 s debounce: a burst of quick turns shows one line, for the last of them.
        var contextHintDebounce: DispatchWorkItem?
        /// Last `[sync]` diagnostic state, to log only on change.
        var lastSyncLogState: String?
        var transientHint: ContextUsageHint?
        /// True from the moment a usage line is REQUESTED (new generation seen) until the user starts typing.
        var hasUnconsumedTransientHint = false
        /// True once this line has spent its single "survive a focus" allowance.
        var hasProtectedFirstFocus = false
        /// True once the debounce fired and the label actually carries the line; gates
        /// `refreshPlaceholderText`'s re-assertion so a re-render inside the debounce window does not pre-empt
        /// the crossfade.
        var transientHintApplied = false
        /// Text-view width the applied line was fitted to; a different width (rotation, iPad split view)
        /// re-fits it.
        var transientHintFitWidth: CGFloat = 0
        /// Input font size the applied line was fitted from; a font-size setting change re-fits it.
        var transientHintFitBase: CGFloat = 0
        /// The usage line (with its own font) is on the placeholder label.
        var isTransientHintOnLabel = false
        /// Which of the line's pages (context, quota) the label shows, and the timer that turns them every
        /// `hintPageInterval`.
        var transientPageIndex = 0
        var hintPageTimer: Timer?
        static let hintPageInterval: TimeInterval = 5
        /// Full rounds (every page once) the line turns before it settles on the context page (page 0) and
        /// stays there until something replaces it.
        static let hintCarouselRounds = 3
        /// Pages turned for the current figures; counts across the carousel pausing off screen, so coming back
        /// does not start the rounds over.
        var hintPageTurns = 0
        var hintCarouselFinished = false

        deinit {
            contextHintDebounce?.cancel()
            hintPageTimer?.invalidate()
        }
    }
}
