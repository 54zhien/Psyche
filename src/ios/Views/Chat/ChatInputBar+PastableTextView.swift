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
    /// [T-ios-composer-swipe-send-at-bottom] True when the composer's text is
    /// scrolled to the end (or is too short to scroll at all). Lets the
    /// swipe-to-send gesture engage only after the user has read to the bottom
    /// of a long value, instead of being disabled outright whenever the text
    /// happens to overflow.
    @Binding var isAtScrollBottom: Bool
    var placeholder: String
    /// [T-ios-composer-placeholder-rotation] Feature hints cycled while the
    /// composer is empty. Empty (the default) keeps the static placeholder,
    /// so the other `PastableTextView` call sites are unaffected.
    var placeholderRotation: [String] = []
    /// Set false to pin the placeholder: focus gains never swap it for
    /// `placeholderRotation` or the usage-page entries of the rotation pool.
    /// The unified single-capsule composers use this so "Chat with <bot>"
    /// stays fixed; the transient post-turn context-usage line still appears
    /// and still retires on typing as before.
    var placeholderRotationEnabled: Bool = true
    /// When true, the FIRST focus rotates as well. Set for sessions that
    /// already have messages, where the default placeholder has served its
    /// purpose and the hints are more useful than repeating it.
    var placeholderRotatesOnFirstFocus: Bool = false
    /// [T-ios-context-usage-hint] A request to show the context-usage line
    /// in the placeholder for a few seconds. The Coordinator acts on each
    /// `generation` once; nil (the default) leaves every other call site of
    /// this view untouched.
    var contextUsageHint: ContextUsageHint? = nil
    var onPasteImage: (UIImage) -> Void
    var onPasteFile: (URL) -> Void
    /// [T-paste-placeholder] See PastableUITextView.onPasteLongText.
    var onPasteLongText: ((String) -> String?)?
    var onReturnKey: (() -> Void)?
    var onArrowUp: (() -> Bool)?
    var onArrowDown: (() -> Bool)?
    var onTab: (() -> Bool)?
    /// Receives the caret location (UTF-16 offset) whenever the user moves
    /// the caret or edits the text. Used for `@`-mention detection.
    var onCaretChange: ((Int) -> Void)?
    /// Fires on the real UIKit focus edge — `textViewShouldBeginEditing`, i.e.
    /// synchronously inside the tap, before the keyboard notification exists.
    /// The chat composer uses it to begin its raise with the touch instead of
    /// waiting for the focus binding to round-trip through SwiftUI.
    var onFocusIntent: (@MainActor () -> Void)?
    /// [T-text-input-correction-source] Fires when the user replaces a
    /// SELECTED span of already-typed text with new text (before = the
    /// replaced substring, after = the replacement). The composer's
    /// analogue of a voice-transcript edit — fed to the same correction
    /// learner. Not fired for plain insertions (empty selection) or IME
    /// composition.
    var onSelectionReplace: ((_ before: String, _ after: String) -> Void)?
    /// Signal from the view model that the caret should programmatically move
    /// to this offset (used after inserting a mention). Nil = no pending move.
    var desiredCaret: Int?

    /// [T-ipad-composer-resize] Overrides `PastableUITextView.maxHeight` — the
    /// point at which typing stops growing the composer and starts scrolling
    /// inside it. nil keeps the built-in default (120pt).
    ///
    /// Load-bearing for the drag-to-resize feature: enlarging only the SwiftUI
    /// frame would leave the text view still capped at 120, so text would
    /// scroll internally while the extra space rendered as dead padding. The
    /// growth cap has to move with the frame.
    var maxHeightOverride: CGFloat?
    /// [T-composer-zen-growth] Growth cap used when `maxHeightOverride` is nil:
    /// the point where the composer stops growing and scrolls internally. The
    /// chat composer passes Zen's 46%-of-available-height cap here; nil keeps
    /// `PastableUITextView.defaultMaxHeight` (120pt) for every other call site.
    var maxHeightCap: CGFloat? = nil
    var composerExpanded = false
    var onExpand: (() -> Void)? = nil
    var sendSource: ComposerSendSource? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PastableUITextView {
        let tv = PastableUITextView()
        sendSource?.attach(tv)
        tv.delegate = context.coordinator
        tv.font = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        tv.backgroundColor = .clear
        if let maxHeightOverride { tv.maxHeight = maxHeightOverride }
        else if let maxHeightCap { tv.maxHeight = maxHeightCap }
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        // [T-gh59-input-word-wrap] .byWordWrapping, NOT .byCharWrapping.
        // History: T-share-url-input-height (2026-05-23) set char wrapping
        // to make pasted long URLs (one unspaced token) produce multi-line
        // layout, on the claim that "Latin prose still breaks at spaces
        // when there's room". That claim was wrong — .byCharWrapping is
        // pure character-level breaking, and GH#59 (device screenshots
        // 2026-07-17: "and" split into "a|nd", "wrapping" into
        // "wra|pping") is its direct fallout on ordinary English text.
        // .byWordWrapping is the correct tool for BOTH cases: it breaks
        // at word boundaries for prose, and TextKit's emergency breaking
        // still splits a single token longer than the whole line width
        // (the URL case) at character level rather than overflowing —
        // verified on-device with a 60-char unspaced token. The paragraph
        // style must ride typingAttributes (textContainer.lineBreakMode
        // alone doesn't reach the typesetter), same plumbing as before.
        let urlBreakStyle = NSMutableParagraphStyle()
        urlBreakStyle.lineBreakMode = .byWordWrapping
        tv.textContainer.lineBreakMode = .byWordWrapping
        var typing = tv.typingAttributes
        typing[.paragraphStyle] = urlBreakStyle
        tv.typingAttributes = typing
        // Reflect the user's Return-key preference on the soft keyboard.
        tv.returnKeyType = UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1 ? .send : .default
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultHigh, for: .vertical)
        tv.onPasteImage = onPasteImage
        tv.onPasteFile = onPasteFile
        tv.onPasteLongText = onPasteLongText
        tv.onReturnKey = onReturnKey
        tv.onExpandEmptyReturn = composerExpanded ? nil : onExpand
        tv.onArrowUp = onArrowUp
        tv.onArrowDown = onArrowDown
        tv.onTab = onTab
        tv.onCaretChange = onCaretChange
        // Hide the input-assistant bar that iPadOS shows above a physical
        // keyboard — it leaves a visible grey strip at the bottom of the screen.
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        pasteLog.debug("[makeUIView] created")

        // Install custom drop interaction to intercept file/image drops on iPad
        tv.installDropInteraction()

        // Placeholder overlay — same font and colour as the primary text, so
        // the hint reads as ghosted input rather than as chrome. The default
        // string ("Message %@ (@ to mention files)") is one parameterized
        // xcstrings entry so translators can adapt word-order per locale
        // (e.g. zh moves the verb and uses fullwidth brackets).
        //
        // [T-ios-composer-placeholder-wrap] It WRAPS. It used to be pinned by
        // leading+top only, with UILabel's default `numberOfLines = 1`: with no
        // trailing constraint the label laid out at its intrinsic width and ran
        // straight off the edge of the text view, so any hint longer than the
        // composer was clipped mid-sentence. That was survivable for the short
        // default, but the rotating feature hints
        // ([T-ios-composer-placeholder-rotation]) are full sentences — e.g.
        // "Long-press anywhere in a reply to select and copy it all" — and are
        // longer still in several locales, so most of them were unreadable.
        //
        // Fixing it needs BOTH halves: `numberOfLines = 0` alone still measures
        // against an unbounded width (one line, clipped), and a trailing
        // constraint alone still truncates at one line.
        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.tag = 999
        placeholderLabel.numberOfLines = 0
        placeholderLabel.lineBreakMode = .byWordWrapping
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        tv.addSubview(placeholderLabel)
        // Width is bound to the text view's own width rather than to a trailing
        // anchor: `tv` is a UIScrollView, so its trailing anchor tracks the
        // (unbounded) CONTENT area, not the visible viewport — anchoring there
        // reintroduces the same runaway width this fixes. `widthAnchor` is the
        // frame width, which is what the user actually sees.
        //
        // The text itself is typeset with `textContainerInset = .zero` and
        // `lineFragmentPadding = 0` (set above), so leading/top at zero and a
        // full-width label line up exactly with where the first typed character
        // lands — no separate padding constant to keep in sync.
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: tv.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: tv.topAnchor),
            placeholderLabel.widthAnchor.constraint(equalTo: tv.widthAnchor),
        ])
        placeholderLabel.isHidden = !text.isEmpty

        return tv
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: PastableUITextView, context: Context) -> CGSize? {
        // [T-composer-multiline-growth] Resolve one width for measurement.
        // Prefer the proposal; when SwiftUI has none yet (a zero/unspecified
        // proposal during keyboard or rotation transitions) fall back to the
        // current frame width, then the last text-container width, and only
        // finally to the screen width. Previously a non-finite `proposal.width`
        // (`.infinity` from a flexible parent, or nil) was used verbatim or
        // replaced by the screen width even while the view lived in a narrower
        // pane, so the reported height belonged to a different wrap width.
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
        // [T-share-url-input-height] Measure with TextKit directly at `width`
        // (and pin the text container to it). `UITextView.sizeThatFits` returns
        // the height typeset against the CURRENT textContainer width and adds
        // `textContainerInset.bottom` (which `layoutSubviews` rewrites to
        // top-align short text in a taller frame). See
        // `PastableUITextView.naturalHeight(forWidth:)` for how that old
        // feedback froze the composer at a stale tall height and flipped
        // scrolling/clipping early.
        let contentHeight = tv.naturalHeight(forWidth: width)
        // [T-composer-placeholder-room] Never below one line + minHeightExtra;
        // naturalHeight already applies that floor, including for empty text.
        // [T-composer-zen-growth] Use the cap from THIS view value (override,
        // else cap, else the text view's own current cap) so the first layout
        // pass already measures against the Zen cap before updateUIView runs.
        let effectiveMaxHeight = maxHeightOverride ?? maxHeightCap ?? tv.maxHeight
        let shouldScroll = contentHeight > effectiveMaxHeight
        if tv.isScrollEnabled != shouldScroll {
            tv.isScrollEnabled = shouldScroll
        }
        // [T-ipad-composer-resize] When the user has dragged the composer to an
        // explicit height, that height IS the answer — report it verbatim.
        //
        // A UIViewRepresentable's `sizeThatFits` outranks an outer
        // `.frame(height:)`: SwiftUI asks the representable how big it wants to
        // be and lays it out at that size. So returning the CONTENT height here
        // (one line ≈ 20pt) pulled the composer back down mid-drag — the frame
        // said 400pt, this said 20pt, and this won. Returning the override makes
        // the two agree, which is what stops the snap-back.
        if let maxHeightOverride {
            return CGSize(width: width, height: maxHeightOverride)
        }
        return CGSize(width: width, height: min(contentHeight, effectiveMaxHeight))
    }

    func updateUIView(_ tv: PastableUITextView, context: Context) {
        sendSource?.attach(tv)
        // [T-ios-context-usage-hint] Hand the Coordinator the CURRENT view
        // value. It was only ever assigned in init, so every `parent.*` read
        // on the Coordinator — placeholder, rotation pool, contextUsageHint —
        // saw the values from creation time: the usage line never showed
        // (its request stayed nil forever) and a soul rename never reached
        // the placeholder. The @Binding writes kept working, which is why
        // the freeze went unnoticed. Standard UIViewRepresentable practice.
        context.coordinator.parent = self
        // [T-ipad-composer-resize] Track the growth cap as the user drags. The
        // invalidate is required: `maxHeight` feeds `intrinsicContentSize` and
        // `isScrollEnabled`, neither of which UIKit re-derives on its own, so
        // without this the composer would keep scrolling at the OLD cap inside
        // its newly enlarged frame.
        let resolvedMaxHeight = maxHeightOverride ?? maxHeightCap ?? PastableUITextView.defaultMaxHeight
        if abs(tv.maxHeight - resolvedMaxHeight) > 0.5 || tv.pinnedHeight != maxHeightOverride {
            tv.maxHeight = resolvedMaxHeight
            tv.pinnedHeight = maxHeightOverride
            tv.invalidateIntrinsicContentSize()
            // The bottom inset that top-aligns short text is derived from the
            // frame, so it must be recomputed for the new height.
            tv.setNeedsLayout()
        }
        if tv.text != text, tv.markedTextRange == nil || text.isEmpty {
            // [T-ios-composer-residual-text-33549] Clearing the composer
            // post-send is the race-prone path: an in-flight IME
            // composition or a deferred UIKit input callback can write
            // the prior text back into `parent.text` after we set
            // `tv.text = ""`. Three mitigations:
            //   1. Unmark any active IME composition so it can't fire a
            //      delayed completion handler with stale text.
            //   2. Reset `selectedRange` to (0, 0) so the caret-publish
            //      callback that follows doesn't carry the old offset.
            //   3. Arm `skipNextProgrammaticChange` so the
            //      `textViewDidChange` callback that UIKit schedules
            //      from `tv.text = text` doesn't push the (potentially
            //      stale) UITextView buffer back into the SwiftUI
            //      binding.
            let isClearing = text.isEmpty
            if tv.markedTextRange != nil {
                // Force-unmark so the IME composition doesn't write back
                // stale text. After unmarkText() the textView's `text`
                // property reflects the committed-but-cleared state.
                tv.unmarkText()
            }
            tv.applyProgrammaticText(text)
            // [T-share-url-input-height] Plain `tv.text =` reset clears
            // attributes — the word-wrap paragraph style we stamped
            // onto typingAttributes only applies to text typed AFTER this
            // point, so a pasted/shared long URL ends up with the default
            // .byWordWrapping style and refuses to break in the middle of
            // the token. Re-apply the char-wrap paragraph style across
            // the whole storage so the typesetter actually wraps.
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
            // [T-ios-composer-paste-scroll-stale] Settle scrollability NOW.
            // invalidateIntrinsicContentSize only SCHEDULES the re-measure that
            // would flip `isScrollEnabled`, so on this one-shot write path the
            // text view stays non-scrollable for the rest of the turn — long
            // pasted text renders clipped with no way to reach the remainder
            // until some later pass happens to re-measure. Assigning it here
            // makes the paste immediately scrollable, and matches what the
            // next intrinsicContentSize would compute anyway.
            let shouldScroll = tv.overflowsMaxHeight
            if tv.isScrollEnabled != shouldScroll {
                tv.isScrollEnabled = shouldScroll
            }
            if shouldScroll {
                // Enabling scrolling does NOT by itself recompute contentSize:
                // the text view needs a layout pass to pick up the new used
                // rect. Pasting a long block into a composer that had not yet
                // scrolled left contentSize pinned at the visible height (120),
                // so the content past the first ~6 lines was unreachable — the
                // "text is statically truncated, not just un-scrollable"
                // symptom. Force the typesetter + layout to catch up in this
                // same turn so the full range is scrollable immediately.
                tv.layoutManager.ensureLayout(for: tv.textContainer)
                tv.layoutIfNeeded()
            }
        }
        tv.onPasteImage = onPasteImage
        tv.onPasteFile = onPasteFile
        tv.onPasteLongText = onPasteLongText
        tv.onReturnKey = onReturnKey
        tv.onExpandEmptyReturn = composerExpanded ? nil : onExpand
        tv.onArrowUp = onArrowUp
        tv.onArrowDown = onArrowDown
        tv.onTab = onTab

        // Apply a pending caret move (e.g. after mention insert). Clamp to the
        // text length and only move when different to avoid fighting the user.
        if let want = desiredCaret {
            let length = (tv.text as NSString).length
            let clamped = max(0, min(want, length))
            if tv.selectedRange.location != clamped || tv.selectedRange.length != 0 {
                tv.selectedRange = NSRange(location: clamped, length: 0)
            }
        }

        // Keep font in sync with FontSettings
        let inputFont = UIFont.systemFont(ofSize: FontSettings.shared.scaledChatInput(16.5))
        if tv.font != inputFont {
            tv.font = inputFont
            tv.invalidateIntrinsicContentSize()
        }

        // Keep Return-key type in sync with the Appearance Settings toggle.
        // Refreshing requires reloading the keyboard input views when the
        // text view is first responder; otherwise iOS keeps the old key type
        // until focus cycles.
        let desiredReturnKey: UIReturnKeyType = UserDefaults.standard.integer(forKey: "returnKeyBehavior") == 1 ? .send : .default
        if tv.returnKeyType != desiredReturnKey {
            tv.returnKeyType = desiredReturnKey
            if tv.isFirstResponder { tv.reloadInputViews() }
        }

        // Sync placeholder
        if let label = tv.viewWithTag(999) as? UILabel {
            label.isHidden = !text.isEmpty
            // [T-composer-hint-fit] Not while the usage line is on the label:
            // it carries its own (possibly shrunk) font, and assigning `font`
            // would flatten it — size and highlight. The coordinator re-fits it
            // against the new input font instead, and restores the input font
            // when the line is retired.
            if label.font != inputFont, !context.coordinator.isTransientHintOnLabel { label.font = inputFont }
            // [T-ios-composer-placeholder-rotation] Only the focus handler
            // picks a new entry. This runs on EVERY parent re-render (the
            // composer has no Equatable gate), so assigning `placeholder`
            // unconditionally would yank a rotated hint back to the default.
            //
            // Sync placeholder text — soulName changes (SOUL.md edit)
            // flow through as a new `placeholder` value from the parent,
            // and locale switches re-resolve String(localized:). Routing
            // through the coordinator re-resolves against the pool, so those
            // updates still land while a rotated hint is showing.
            // [T-ios-context-usage-hint] Hint requests first: a new generation
            // schedules the usage line; refresh then yields to it while it is
            // on screen.
            context.coordinator.syncContextUsageHint(in: tv)
            context.coordinator.consumeTransientHintIfNeeded(in: tv)
            context.coordinator.refreshPlaceholderText(in: tv)
        }

        // Sync focus from SwiftUI → UIKit (guard to prevent feedback loops)
        //
        // [T-pop-keyboard-flash-home] EDGE-triggered: act only when SwiftUI's
        // request actually changed. It used to be level-triggered (any
        // wantsFocus != hasFocus), so whenever something else resigned the
        // text view while the binding still said true, this forced focus
        // straight back. lldb on iOS 16.1: at the start of a back swipe
        // SwiftUI's hosting controller resigns the text view from
        // viewWillDisappear, then `closure #1 in updateUIView` called
        // becomeFirstResponder twice — the keyboard dropped and bounced back.
        // External resigns now write the binding back in textViewDidEndEditing
        // instead of being fought here.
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
                    // Only become first responder when no sheet /
                    // fullScreenCover is presented above this view.
                    // SwiftUI sheets share the same window on iOS, so
                    // isKeyWindow is always true — instead walk the VC
                    // hierarchy and check presentedViewController.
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
                        // Level-triggered retry for this case only: the next
                        // update after the modal closes tries again.
                        coordinator.lastRequestedFocus = nil
                        return
                    }
                    // [T-pop-keyboard-flash-home] Never pull the keyboard back
                    // up while this page is being popped or dismissed: the
                    // chat released it for the transition, and a re-focus here
                    // left a keyboard that was then dismissed over the home
                    // screen (iOS 16 flash).
                    //
                    // An interactive back swipe needs the transition check:
                    // UIKit itself resigns the text view when the swipe starts
                    // (and restores it if the swipe is cancelled), while
                    // `isMovingFromParent` is still false during the drag. The
                    // focus sync then saw wantsFocus=true / hasFocus=false and
                    // re-focused, so the keyboard dropped and popped back up on
                    // every swipe. Only the page the transition is leaving is
                    // blocked — pushing INTO a chat still auto-focuses.
                    let (leavingNow, leavingTransition) = PastableTextView.leavingTransition(of: tv)
                    let leaving = leavingNow || coordinator.holdFocusForTransition
                    pasteLog.debug("[updateUIView] refocus check leaving=\(leavingNow) hold=\(coordinator.holdFocusForTransition) interactive=\(leavingTransition?.isInteractive ?? false)")
                    guard !leaving else {
                        pasteLog.debug("[updateUIView] skipping becomeFirstResponder — page is leaving")
                        // [T-focus-refused-writes-back] Report the refusal the
                        // way textViewDidEndEditing reports an external resign.
                        // The request was already recorded (lastRequestedFocus =
                        // true) with the binding true; left like that, every
                        // later `inputFocused = true` changed nothing, so the
                        // edge-triggered sync never fired again — tap-to-focus,
                        // the slash button, edit-message and swipe-up-to-focus
                        // stayed dead until the user tapped the text view itself.
                        if coordinator.parent.isFocused { coordinator.parent.isFocused = false }
                        coordinator.lastRequestedFocus = false
                        // A cancelled swipe keeps the page: give focus back
                        // if UIKit did not restore it on its own.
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
                    // [T-voice-text-switch-autofocus-race] SwiftUI is
                    // deliberately requesting focus — open the gate so
                    // canBecomeFirstResponder permits it (it defaults closed to
                    // block unsolicited chain hand-offs on mount).
                    tv.allowsFirstResponder = true
                    tv.becomeFirstResponder()
                }
            }
        }

        // Sync scroll state back to SwiftUI.
        // [T-ios-composer-paste-scroll-stale] Measure it, don't read the flag.
        // `isScrollEnabled` is refreshed only as a side effect of
        // intrinsicContentSize/sizeThatFits, which UIKit runs on a LATER layout
        // pass — so on the one-shot paste/share/programmatic path this read
        // returned the PRE-paste value (false) and left `inputIsScrollable`
        // stuck false. AIChatView's swipe-to-send DragGesture gates on
        // `!inputIsScrollable`, so it kept claiming vertical drags and the user
        // could never scroll to the rest of the pasted text. The incremental
        // typing/ASR path hid the bug: textViewDidChange re-measures first.
        let scrollable = tv.overflowsMaxHeight
        if isScrollable != scrollable {
            let binding = _isScrollable
            DispatchQueue.main.async {
                binding.wrappedValue = scrollable
            }
        }
        // [T-ios-composer-swipe-send-at-bottom] Publish the at-bottom state on
        // the same pass. A text change re-lays-out the content, which moves
        // where "bottom" is: growing the text usually leaves the view no longer
        // at the end, and shrinking/clearing it makes the value trivially true
        // again. Without this the flag would only refresh on user scrolling and
        // could authorise a send right after a paste pushed new content in.
        let atBottom = tv.isScrolledToBottom
        if isAtScrollBottom != atBottom {
            let binding = _isAtScrollBottom
            DispatchQueue.main.async {
                binding.wrappedValue = atBottom
            }
        }
    }

    /// [T-pop-keyboard-flash-home] Whether the page holding `view` is being
    /// popped / dismissed, and the transition doing it when there is one.
    ///
    /// View-based on purpose. The first version walked
    /// `nearestViewController` → `parent` looking for the transition's `.from`
    /// controller; lldb on iOS 16.1 showed it returning false in the middle of
    /// a back swipe (the SwiftUI NavigationStack page controller was not on
    /// that chain), so the refocus went through. Asking every ancestor's
    /// navigation controller for its transition and testing whether this view
    /// sits inside the `.from` view does not depend on how SwiftUI nests its
    /// hosting controllers.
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
        /// Guard flag to prevent focus feedback loop between UIKit delegate → SwiftUI → updateUIView
        var isSyncingFocus = false
        /// [T-pop-keyboard-flash-home] Last `isFocused` value the focus sync
        /// acted on; nil forces the next update to act (initial focus, retry).
        var lastRequestedFocus: Bool?
        var focusRevision = 0
        /// True only while the focus sync itself resigns the text view, so
        /// textViewDidEndEditing can tell that apart from an external resign.
        var isResigningForSync = false
        /// [T-pop-keyboard-flash-home] Set when the text view is resigned by
        /// someone else because its page is being popped; the focus sync does
        /// not re-focus until that transition completes (cancel restores
        /// focus) or the user focuses the field again.
        var holdFocusForTransition = false
        /// [T-ios-composer-residual-text-33549] When `updateUIView` clears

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

        /// Index into `placeholderPool` of the text currently on screen. Starts
        /// at 0 — the default — because that is what `makeUIView` renders, and
        /// stays there until the first focus swaps it.
        var placeholderPoolIndex: Int = 0
        /// False until focus has been gained once for this composer. The FIRST
        /// focus after entering a session leaves the text alone: the user just
        /// tapped the field they were already reading, and swapping the words
        /// out from under that tap reads as a glitch. Every later focus rotates.
        var hasFocusedOnce = false

        /// The full rotation pool: the default placeholder is element 0 and is
        /// a rotation candidate like any other, so it can come back around.
        /// [T-composer-fixed-placeholder] When rotation is disabled the pool
        /// collapses to the fixed default entry, so focus gains never swap the
        /// label and the pool count is 1; `refreshPlaceholderText` still
        /// re-asserts the current placeholder (bot rename / locale change).
        var placeholderPool: [String] {
            rotationEnabled ? [parent.placeholder] + parent.placeholderRotation : [parent.placeholder]
        }

        private var rotationEnabled: Bool { parent.placeholderRotationEnabled }

        /// [T-composer-hint-in-rotation] The context-usage and quota lines are
        /// focus-rotation entries too, after the text entries: one per page of
        /// the latest usage figures (the parent keeps `contextUsageHint` after
        /// the transient line is consumed). None before the first finished turn.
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

        /// Put pool entry `index` on the label: a text entry in the input font,
        /// a usage page fitted and tinted like the transient usage line.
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
                    // After an attributed assignment `label.font` is the
                    // (possibly shrunk) usage font; back to the input font.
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

        /// True while something other than the default is on screen, so
        /// `updateUIView` doesn't overwrite a rotated hint on the next
        /// re-render (the composer has no Equatable gate — this runs a lot).
        var isShowingRotatedHint: Bool { placeholderPoolIndex != 0 }

        // MARK: - [T-ios-context-usage-hint] Transient context-usage line
        //
        // After a turn finishes the parent hands down a `ContextUsageHint`;
        // the label shows "Context 62% · 124k/200k" and KEEPS showing it
        // until the user actually types — the first character entering the
        // composer is what consumes it. It used to expire on a 3.5 s Timer;
        // the user asked for it to stay so the figure can be read at leisure.
        // Everything about it lives here on the Coordinator for the same
        // reason the rotation state does: it is reference-typed and survives
        // re-renders, and a work item stored in SwiftUI @State would capture
        // a stale copy of the view struct (the objectdestroy UAF family).
        //
        // Ownership rule while the line is unconsumed
        // (`hasUnconsumedTransientHint`): `rotatePlaceholderOnFocus` skips its
        // swap — focusing without typing must not dismiss the line — and
        // `refreshPlaceholderText` re-asserts the line instead of the pool
        // entry. Consumption happens once, on the empty → non-empty edge of
        // the text; clearing the composer again afterwards brings back the
        // ordinary default/rotation placeholder, never the old figure. Only a
        // new generation (the next finished turn) shows a line again.

        /// Last `ContextUsageHint.generation` acted on, so a re-render that
        /// carries the same request is a no-op.
        var contextHintGeneration = 0
        /// The 0.4 s debounce: a burst of quick turns shows one line, for the
        /// last of them. Cancelled and replaced by each newer generation.
        var contextHintDebounce: DispatchWorkItem?
        /// Last `[sync]` diagnostic state, to log only on change.
        var lastSyncLogState: String?
        var transientHint: ContextUsageHint?
        /// True from the moment a usage line is REQUESTED (new generation seen)
        /// until the user starts typing. Both placeholder paths yield to the
        /// line while this holds — even during the debounce, before it is
        /// visible.
        var hasUnconsumedTransientHint = false
        /// [T-ios-context-usage-hint-first-focus-only] True once this line has
        /// spent its single "survive a focus" allowance. The line must ride
        /// out exactly ONE focus gain — the auto-focus after a reply, or the
        /// user's own tap right as it appears — but not a second one:
        /// focusing again without ever typing retires the line and restores
        /// the ordinary focus rotation. Without this, "keep until typing"
        /// silently disabled rotation for as long as the composer stayed
        /// empty (user report: after the auto-focus the tips never cycled).
        var hasProtectedFirstFocus = false
        /// True once the debounce fired and the label actually carries the
        /// line; gates `refreshPlaceholderText`'s re-assertion so a re-render
        /// inside the debounce window does not pre-empt the crossfade.
        var transientHintApplied = false
        /// [T-composer-hint-fit] Text-view width the applied line was fitted
        /// to; a different width (rotation, iPad split view) re-fits it.
        var transientHintFitWidth: CGFloat = 0
        /// Input font size the applied line was fitted from; a font-size
        /// setting change re-fits it.
        var transientHintFitBase: CGFloat = 0
        /// The usage line (with its own font) is on the placeholder label. Set
        /// when it is applied, cleared only when it is retired — NOT when a
        /// newer generation starts its debounce, since the previous line stays
        /// on screen until the crossfade.
        var isTransientHintOnLabel = false
        /// [T-composer-hint-carousel] Which of the line's pages (context,
        /// quota) the label shows, and the timer that turns them every
        /// `hintPageInterval`. The timer runs only while the line is up and
        /// the composer is on screen.
        var transientPageIndex = 0
        var hintPageTimer: Timer?
        static let hintPageInterval: TimeInterval = 5
        /// [T-composer-hint-carousel-rounds] Full rounds (every page once) the
        /// line turns before it settles on the context page (page 0) and stays
        /// there until something replaces it: typing, the focus rotation, or
        /// the next turn's figures (which start a fresh set of rounds).
        static let hintCarouselRounds = 3
        /// Pages turned for the current figures; counts across the carousel
        /// pausing off screen, so coming back does not start the rounds over.
        var hintPageTurns = 0
        var hintCarouselFinished = false

        deinit {
            contextHintDebounce?.cancel()
            hintPageTimer?.invalidate()
        }
    }
}
