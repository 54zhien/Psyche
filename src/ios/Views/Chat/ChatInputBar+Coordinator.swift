import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension PastableTextView.Coordinator {
        /// Called from `updateUIView` on every re-render; acts only when the
        /// parent's hint carries a generation not yet seen.
        func syncContextUsageHint(in textView: UITextView) {
            // Diagnostic: what this Coordinator SEES on each re-render. Logged
            // only when it changes, since updateUIView runs constantly.
            let seen = "parentHint=\(parent.contextUsageHint.map { "gen\($0.generation)" } ?? "nil") handled=gen\(contextHintGeneration) unconsumed=\(hasUnconsumedTransientHint)"
            if seen != lastSyncLogState {
                lastSyncLogState = seen
                hintLog.info("[sync] \(seen)")
            }
            guard let hint = parent.contextUsageHint,
                  hint.generation != contextHintGeneration else { return }
            contextHintGeneration = hint.generation
            hintLog.info("[sync] new gen\(hint.generation) → debounce 0.4s (textEmpty=\(textView.text.isEmpty))")
            // Claim the label NOW, before the debounce: from this instant a
            // focus gain must yield rather than rotate, or a hardware-keyboard
            // auto-focus landing inside the 0.4 s window would flash a random
            // hint first. The visual apply still waits for the debounce
            // (`transientHintApplied` gates re-assertion until then).
            transientHint = hint
            transientHintApplied = false
            hasUnconsumedTransientHint = true
            hasProtectedFirstFocus = false
            stopHintCarousel()
            transientPageIndex = 0
            hintPageTurns = 0
            hintCarouselFinished = false
            contextHintDebounce?.cancel()
            let work = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.contextHintDebounce = nil
                self.showTransientHint(hint, in: textView)
            }
            contextHintDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        private func showTransientHint(_ hint: ContextUsageHint, in textView: UITextView) {
            // Re-checked at fire time: the user may have started typing during
            // the debounce, and the label is hidden behind text anyway.
            guard textView.text.isEmpty,
                  let label = textView.viewWithTag(999) as? UILabel else {
                hintLog.info("[show] gen\(hint.generation) SKIPPED textEmpty=\(textView.text.isEmpty) label=\(textView.viewWithTag(999) != nil)")
                return
            }
            hintLog.info("[show] gen\(hint.generation) applying '\(hint.text)' tier=\(hint.tier) focused=\(textView.isFirstResponder) reduceMotion=\(UIAccessibility.isReduceMotionEnabled)")
            // State was claimed in syncContextUsageHint; this is the visual.
            transientHintApplied = true
            isTransientHintOnLabel = true
            transientPageIndex = 0
            let attributed = fittedHint(hint, in: textView, fallbackFont: label.font)
            // VoiceOver hears the whole line; the label itself does not rotate.
            label.accessibilityLabel = hint.text
            let apply = { label.attributedText = attributed }
            // Reduce Motion: swap instantly, same as the rotation.
            if UIAccessibility.isReduceMotionEnabled {
                apply()
            } else {
                UIView.transition(with: label, duration: 0.25,
                                  options: .transitionCrossDissolve, animations: apply)
            }
            startHintCarouselIfNeeded(in: textView)
        }

        /// [T-composer-hint-carousel] The context and quota lines take turns
        /// every `hintPageInterval`. Not under VoiceOver (a changing label
        /// re-announces and talks over the user; it reads the whole line from
        /// the accessibility label instead), and only with two pages.
        private func startHintCarouselIfNeeded(in textView: UITextView) {
            guard hintPageTimer == nil, hasUnconsumedTransientHint, transientHintApplied,
                  !hintCarouselFinished,
                  let hint = transientHint, hint.pages.count > 1,
                  !UIAccessibility.isVoiceOverRunning, textView.window != nil else { return }
            let timer = Timer(timeInterval: Self.hintPageInterval, repeats: true) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.turnHintPage(in: textView)
            }
            RunLoop.main.add(timer, forMode: .common)
            hintPageTimer = timer
            hintLog.info("[carousel] gen\(hint.generation) start \(hint.pages.count) pages every \(Self.hintPageInterval)s")
        }

        private func stopHintCarousel() {
            hintPageTimer?.invalidate()
            hintPageTimer = nil
        }

        private func turnHintPage(in textView: UITextView) {
            // Off screen (chat closed, another pushed on top): stop; the next
            // re-render on screen starts it again (refreshPlaceholderText).
            guard textView.window != nil, hasUnconsumedTransientHint, transientHintApplied,
                  !UIAccessibility.isVoiceOverRunning,
                  let hint = transientHint, hint.pages.count > 1, textView.text.isEmpty,
                  let label = textView.viewWithTag(999) as? UILabel else {
                stopHintCarousel()
                return
            }
            transientPageIndex = (transientPageIndex + 1) % hint.pages.count
            hintPageTurns += 1
            // [T-composer-hint-carousel-rounds] After the last round the turn
            // lands back on page 0 (context): stay there.
            if hintPageTurns >= Self.hintCarouselRounds * hint.pages.count {
                hintCarouselFinished = true
                transientPageIndex = 0
                stopHintCarousel()
                hintLog.info("[carousel] gen\(hint.generation) \(Self.hintCarouselRounds) rounds done → stays on the context page")
            }
            let attributed = fittedHint(hint, in: textView, fallbackFont: label.font)
            let apply = { label.attributedText = attributed }
            if UIAccessibility.isReduceMotionEnabled {
                apply()
            } else {
                UIView.transition(with: label, duration: 0.25,
                                  options: .transitionCrossDissolve, animations: apply)
            }
        }

        /// The user started typing: retire the usage line. Called on the
        /// empty → non-empty edge from `textViewDidChange` (keystrokes,
        /// paste, `insertText`) and from `updateUIView` (programmatic writes
        /// such as dictation appending to the binding), so every way text
        /// can enter the composer counts as "input began". Idempotent.
        ///
        /// No visual transition: the label is already hidden behind the text
        /// the moment this runs. The pool index is reset to the default so
        /// that, should the composer be cleared again, the ordinary
        /// placeholder returns — never the old figure.
        func consumeTransientHintIfNeeded(in textView: UITextView) {
            guard hasUnconsumedTransientHint, !textView.text.isEmpty else { return }
            hintLog.info("[consume] gen\(transientHint?.generation ?? -1) input began (\(textView.text.count) chars) → back to default")
            stopHintCarousel()
            transientPageIndex = 0
            hasUnconsumedTransientHint = false
            transientHint = nil
            placeholderPoolIndex = 0
            transientHintApplied = false
            hasProtectedFirstFocus = false
            isTransientHintOnLabel = false
            if let label = textView.viewWithTag(999) as? UILabel {
                // [T-composer-hint-fit] Back to the input font first: after an
                // attributed assignment `label.font` is the (shrunk) hint font.
                if let font = textView.font { label.font = font }
                label.accessibilityLabel = nil
                label.text = placeholderPool[0]
            }
        }

        /// [T-composer-hint-fit] The usage line in a font shrunk just enough to
        /// fit ONE line of the text view — the context + quota figures run a
        /// little wider than the composer at the input font (e.g. 344pt of text
        /// in 344pt on a 402pt-wide phone), and a wrapped second line reads as
        /// clutter. Only this line shrinks; the ordinary placeholder and the
        /// rotating tips keep the input font. Floor: `hintMinimumScale` of the
        /// input font — a line still too wide there wraps at the floor size
        /// rather than shrinking into illegibility or being truncated.
        private func fittedHint(_ hint: ContextUsageHint, in textView: UITextView,
                                fallbackFont: UIFont) -> NSAttributedString {
            // The text view's font IS the input font (updateUIView keeps it in
            // sync); the label's own `font` may already be a shrunk one.
            let font = textView.font ?? fallbackFont
            let width = textView.bounds.width
            transientHintFitWidth = width
            transientHintFitBase = font.pointSize
            // [T-composer-hint-carousel] The page on screen, each fitted on its
            // own; one line each, so this rarely shrinks at all now.
            let page = Self.page(of: hint, at: transientPageIndex)
            return fittedPage(page, in: textView, fallbackFont: fallbackFont)
        }

        /// One usage page in the input font, shrunk just enough to fit one line.
        func fittedPage(_ page: ContextUsageHint.Page, in textView: UITextView,
                                fallbackFont: UIFont) -> NSAttributedString {
            let font = textView.font ?? fallbackFont
            let width = textView.bounds.width
            let size = Self.fittedHintPointSize(base: font.pointSize, width: width) { pt in
                Self.attributedHint(page, font: font.withSize(pt))
                    .boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                  options: [.usesLineFragmentOrigin], context: nil).width
            }
            if size < font.pointSize {
                hintLog.info("[fit] page '\(page.text.prefix(12))…' \(font.pointSize)pt → \(size)pt for width \(width)")
            }
            return Self.attributedHint(page, font: font.withSize(size))
        }

        /// The page at `index`, or the whole line as one page for a hint built
        /// without pages.
        static func page(of hint: ContextUsageHint, at index: Int) -> ContextUsageHint.Page {
            guard !hint.pages.isEmpty else { return .init(text: hint.text, highlights: hint.highlights, tier: hint.tier) }
            return hint.pages[index % hint.pages.count]
        }

        static let hintMinimumScale: CGFloat = 0.75

        // BEGIN fittedHintPointSize
        /// Largest point size, in 0.25pt steps from `base` down to
        /// `base * hintMinimumScale`, at which `measure` (single-line width at
        /// that size) fits `width`. `base` when it already fits or the width is
        /// not known yet (no layout pass); the floor when nothing fits.
        static func fittedHintPointSize(base: CGFloat, width: CGFloat,
                                        measure: (CGFloat) -> CGFloat) -> CGFloat {
            guard width > 0, measure(base) > width else { return base }
            let floor = base * hintMinimumScale
            // Start from the proportional guess (width scales ~linearly with
            // size), then step down: bold segments and kerning make the guess
            // slightly optimistic.
            var size = max(floor, (base * width / measure(base) * 4).rounded(.down) / 4)
            while size > floor, measure(size) > width { size = max(floor, size - 0.25) }
            return size
        }
        // END fittedHintPointSize

        /// Grey line with the two number segments in the tier's colour and a
        /// medium weight. Segments are located by `range(of:)` on the exact
        /// strings the numbers were formatted as, so locale word order is
        /// irrelevant. Below the warning tier there is no highlight at all.
        ///
        /// Weight is `.medium`, not `.semibold`: on device the full-strength
        /// red at semibold jumped out of the grey placeholder line; a
        /// placeholder is meant to sit back, so the numbers get just enough
        /// weight to read as the part that matters.
        /// [T-composer-hint-carousel] One page: the context page tints by the
        /// context tier, the quota page by the quota's own tier.
        private static func attributedHint(_ page: ContextUsageHint.Page, font: UIFont) -> NSAttributedString {
            let attributed = NSMutableAttributedString(
                string: page.text,
                attributes: [.font: font, .foregroundColor: UIColor.placeholderText])
            let emphasis = UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
            let ns = page.text as NSString
            if let tone = page.tier.highlightColor {
                for segment in page.highlights {
                    let range = ns.range(of: segment)
                    guard range.location != NSNotFound else { continue }
                    attributed.addAttributes([.foregroundColor: tone, .font: emphasis], range: range)
                }
            }
            return attributed
        }

        /// Rotate to a random pool entry on focus gain. Called from
        /// `textViewDidBeginEditing`, which is the only place that knows focus
        /// was actually acquired.
        func rotatePlaceholderOnFocus(_ textView: UITextView) {
            // Only meaningful while the placeholder is visible at all.
            guard textView.text.isEmpty else { return }
            // [T-ios-context-usage-hint] The usage line keeps the label until
            // the user types; merely focusing must not swap it away.
            hintLog.info("[rotate] focus gained unconsumed=\(hasUnconsumedTransientHint) protected=\(hasProtectedFirstFocus) voiceOver=\(UIAccessibility.isVoiceOverRunning) firstFocus=\(!hasFocusedOnce) idx=\(placeholderPoolIndex)")
            if hasUnconsumedTransientHint {
                // [T-ios-context-usage-hint-first-focus-only] The line survives
                // its first focus gain (auto-focus after the reply, or the
                // user's own tap) exactly once; the next focus without typing
                // retires it and the ordinary rotation below takes over.
                guard hasProtectedFirstFocus else {
                    hasProtectedFirstFocus = true
                    hintLog.info("[rotate] yield — usage line keeps the label (first focus protected)")
                    return
                }
                hintLog.info("[rotate] second focus — retiring usage line gen\(transientHint?.generation ?? -1)")
                contextHintDebounce?.cancel()
                contextHintDebounce = nil
                stopHintCarousel()
                transientPageIndex = 0
                hasUnconsumedTransientHint = false
                transientHint = nil
                transientHintApplied = false
                hasProtectedFirstFocus = false
                // Put the pool entry back first, so every early return below
                // (VoiceOver, first-focus opt-out, single-entry pool) still
                // leaves the label without the stale figure.
                isTransientHintOnLabel = false                           // [T-composer-hint-fit]
                if let label = textView.viewWithTag(999) as? UILabel {
                    if placeholderPoolIndex >= rotationPoolCount { placeholderPoolIndex = 0 }
                    applyPoolEntry(placeholderPoolIndex, to: label, in: textView, animated: false)
                }
            }
            // VoiceOver: swapping the label retriggers announcements and talks
            // over the user, so pin whatever is showing and never rotate.
            guard !UIAccessibility.isVoiceOverRunning else { return }
            // First focus normally shows the default untouched — the user just
            // tapped the field they were already reading. In a session that
            // already has messages the caller opts in to rotating immediately,
            // since the default has nothing left to teach there.
            if !hasFocusedOnce {
                hasFocusedOnce = true
                guard parent.placeholderRotatesOnFirstFocus else { return }
            }
            // [T-composer-hint-in-rotation] Text entries plus the usage pages.
            let count = rotationPoolCount
            guard count > 1 else { return }
            guard let label = textView.viewWithTag(999) as? UILabel else { return }

            // Random, but never the entry already on screen — a repeat reads as
            // "the rotation is broken" rather than as chance.
            var next = Int.random(in: 0..<count)
            while next == placeholderPoolIndex { next = Int.random(in: 0..<count) }
            placeholderPoolIndex = next
            hintLog.info("[rotate] swapped to pool[\(next)] of \(count) (usage=\(usagePage(atPoolIndex: next) != nil))")
            // Cross-dissolve on the UIKit side (SwiftUI's .transition/.animation
            // do not cross the UIViewRepresentable boundary); instant under
            // Reduce Motion.
            applyPoolEntry(next, to: label, in: textView, animated: true)
        }

        /// Re-resolve the on-screen text against the CURRENT pool, without
        /// animating and without picking a new entry. Used by `updateUIView`
        /// so a soul rename or locale switch still reaches a rotated hint.
        func refreshPlaceholderText(in textView: UITextView) {
            guard let label = textView.viewWithTag(999) as? UILabel else { return }
            // [T-ios-context-usage-hint] While the usage line is unconsumed a
            // parent re-render must not overwrite it with the pool entry;
            // re-assert it instead (a font-size change re-applies the label
            // font and would otherwise flatten the highlight).
            if hasUnconsumedTransientHint, let hint = transientHint {
                // Only once the debounce has applied it; before that the label
                // keeps whatever it showed, and the crossfade lands on time.
                if transientHintApplied,
                   label.text != Self.page(of: hint, at: transientPageIndex).text
                    || abs(textView.bounds.width - transientHintFitWidth) > 0.5
                    || textView.font.map({ $0.pointSize != transientHintFitBase }) == true {
                    label.attributedText = fittedHint(hint, in: textView, fallbackFont: label.font)
                }
                // [T-composer-hint-carousel] Back on screen (or VoiceOver
                // turned off): turn the pages again.
                if transientHintApplied { startHintCarouselIfNeeded(in: textView) }
                return
            }
            // [T-composer-hint-in-rotation] A usage page from the pool stays
            // on screen; re-fit it when the figures, width or font change.
            if let page = usagePage(atPoolIndex: placeholderPoolIndex) {
                if label.text != page.text
                    || abs(textView.bounds.width - poolUsageFitWidth) > 0.5
                    || textView.font.map({ $0.pointSize != poolUsageFitBase }) == true {
                    applyPoolEntry(placeholderPoolIndex, to: label, in: textView, animated: false)
                }
                return
            }
            let pool = placeholderPool
            guard placeholderPoolIndex < pool.count else {
                // A usage entry whose figures are gone: back to the default.
                placeholderPoolIndex = 0
                applyPoolEntry(0, to: label, in: textView, animated: false)
                return
            }
            let text = pool[placeholderPoolIndex]
            if label.text != text { label.text = text }
        }

        /// [T-ios-composer-swipe-send-at-bottom] Track the at-bottom state while
        /// the user scrolls the composer, so swipe-to-send becomes available the
        /// moment they reach the end of a long value.
        ///
        /// `UITextViewDelegate` refines `UIScrollViewDelegate`, so the text
        /// view's existing delegate already receives this — no separate delegate
        /// or KVO observer is needed.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        /// Also refresh once deceleration/rubber-band settles. `scrollViewDidScroll`
        /// fires throughout the animation, but the final resting offset after an
        /// overscroll bounce-back arrives with these callbacks — without them a
        /// fling that bounces off the end could leave the flag reading `true`
        /// while the content has actually settled short of the bottom.
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
            guard !willDecelerate, let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        /// Push the measured at-bottom state into SwiftUI, skipping no-op writes.
        /// Called from the scroll callbacks, which fire many times per gesture —
        /// the equality check keeps that from spamming view updates.
        private func publishAtBottom(_ tv: PastableUITextView) {
            let atBottom = tv.isScrolledToBottom
            guard parent.isAtScrollBottom != atBottom else { return }
            parent.isAtScrollBottom = atBottom
        }

        func textViewDidChange(_ textView: UITextView) {
            // [T-ios-composer-input-frozen 2026-05-19] Earlier swallow-flag
            // mechanism (T-ios-composer-residual-text-33549) was removed —
            // it stayed `true` indefinitely on non-IME input paths and
            // silently dropped the user's NEXT real keystroke, freezing
            // the composer until the view was rebuilt. The residual-text
            // race it was guarding against is already neutralized at the
            // updateUIView write site: `unmarkText()` followed by
            // `tv.text = ""` leaves the UITextView with a known-empty
            // buffer, so any late IME callback that fires later just
            // writes "" back into the binding, not stale text.
            parent.text = textView.text
            if let field = textView as? PastableUITextView, !parent.composerExpanded,
               field.markedTextRange == nil, field.bounds.width > 0,
               field.naturalHeight(forWidth: field.bounds.width) > ceil(field.font?.lineHeight ?? 20) + 1 {
                parent.onExpand?()
            }
            // [T-ios-context-usage-hint] The first character typed retires the
            // usage line (see consumeTransientHintIfNeeded).
            consumeTransientHintIfNeeded(in: textView)
            textView.invalidateIntrinsicContentSize()
            // [T-ios-composer-paste-truncation] Republish the scroll-state
            // bindings here too. An in-app paste mutates the text through UIKit
            // (`super.paste`) and lands in this callback WITHOUT going through
            // `updateUIView`, so this is the only point where the SwiftUI side
            // learns that a long paste just made the composer scrollable. Left
            // stale, `inputIsScrollable` stayed false and the swipe-to-send
            // gesture kept claiming the vertical drags the user needed for
            // scrolling.
            if let tv = textView as? PastableUITextView {
                tv.layoutIfNeeded()   // settle via layoutSubviews before reading
                let scrollable = tv.overflowsMaxHeight
                if parent.isScrollable != scrollable { parent.isScrollable = scrollable }
                let atBottom = tv.isScrolledToBottom
                if parent.isAtScrollBottom != atBottom { parent.isAtScrollBottom = atBottom }
            }
            if let label = textView.viewWithTag(999) as? UILabel {
                label.isHidden = !textView.text.isEmpty
            }
            // Publish caret position for `@`-mention detection. The selectedRange
            // here is in UTF-16 units, which matches NSString offsets used by the
            // view model's mention detector.
            parent.onCaretChange?(textView.selectedRange.location)
        }

        /// Touch-keyboard Return interception. The hardware Return key is
        /// handled via UIKeyCommand in `PastableUITextView.keyCommands`; this
        /// path catches the on-screen keyboard where a newline otherwise
        /// inserts directly into the text view. When the user has opted into
        /// "Return → Send" in Appearance Settings, swallow the newline and
        /// fire `onReturnKey` instead. IME composition is left alone so
        /// Chinese/Japanese input confirmation via Return still works.
        func textView(_ textView: UITextView,
                      shouldChangeTextIn range: NSRange,
                      replacementText text: String) -> Bool {
            // [T-text-input-correction-source] Passive capture of
            // select-and-replace edits (the composer analogue of a voice
            // transcript fix). A non-empty replaced range with non-empty new
            // text, outside IME composition, is a "the user rewrote this span"
            // signal. Purely observational — never changes the edit; the
            // downstream recorder applies the same phonetic-admission + consent
            // gate as the voice path, so most rewrites are dropped and nothing
            // is stored without opt-in.
            if range.length > 0, !text.isEmpty, textView.markedTextRange == nil {
                let ns = textView.text as NSString
                if range.location + range.length <= ns.length {
                    let before = ns.substring(with: range)
                    parent.onSelectionReplace?(before, text)
                }
            }

            guard text == "\n" else { return true }
            // Don't hijack Return while an IME composition is active —
            // the Return key is confirming the composition, not submitting.
            if textView.markedTextRange != nil { return true }
            let behavior = UserDefaults.standard.integer(forKey: "returnKeyBehavior")
            guard behavior == 1 else {
                if !parent.composerExpanded, let expand = parent.onExpand {
                    expand()
                    if textView.text.isEmpty, range.length == 0 { return false }
                }
                return true
            }
            parent.onReturnKey?()
            return false
        }

        func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
            parent.onFocusIntent?()
            return true
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            pasteLog.debug("[Coordinator] textViewDidBeginEditing isSyncing=\(self.isSyncingFocus)")
            // Focus is back (user tap or restore): no transition hold applies.
            holdFocusForTransition = false
            if !isSyncingFocus {
                parent.isFocused = true
            }
            // [T-ios-composer-placeholder-rotation] Focus gain is the sole
            // trigger. Fired here rather than off the `isFocused` binding
            // because this callback runs on the real UIKit edge — it cannot
            // double-fire from a re-render, and it covers programmatic focus
            // (`isSyncingFocus`) the same as a tap.
            rotatePlaceholderOnFocus(textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            pasteLog.debug("[Coordinator] textViewDidEndEditing isSyncing=\(self.isSyncingFocus) forSync=\(self.isResigningForSync)")
            // [T-pop-keyboard-flash-home] Any resign the focus sync did not
            // make (SwiftUI on viewWillDisappear, endEditing, another
            // responder) is reported to SwiftUI, even mid-sync: a binding left
            // at true while unfocused made later `inputFocused = true`
            // requests no-ops under the edge-triggered sync.
            if !isResigningForSync {
                // Native dismissal invalidates a queued focus request and
                // prevents UIKit from handing the responder straight back.
                focusRevision &+= 1
                lastRequestedFocus = false
                (textView as? PastableUITextView)?.allowsFirstResponder = false
                if parent.isFocused { parent.isFocused = false }
                // Resigned because the page is being swiped away: if the swipe
                // is cancelled the page stays, so give the focus back.
                let (isLeaving, leaving) = PastableTextView.leavingTransition(of: textView)
                pasteLog.debug("[Coordinator] external resign leaving=\(isLeaving) bindingAfterWrite=\(self.parent.isFocused)")
                // Latch the decision NOW. Device log (iOS 16.1, 22:49:20):
                // leaving=true here, yet ~100 ms later the binding read true
                // again and a fresh leavingTransition() in the async refocus
                // answered false, so the keyboard came straight back. The
                // hold is released only by this transition's completion.
                if isLeaving { holdFocusForTransition = true }
                let revision = focusRevision
                leaving?.animate(alongsideTransition: nil) { [weak self, weak textView] context in
                    self?.holdFocusForTransition = false
                    guard context.isCancelled, let self, let textView,
                          self.focusRevision == revision,
                          textView.window != nil, !textView.isFirstResponder else { return }
                    pasteLog.debug("[Coordinator] swipe cancelled — restoring focus")
                    self.lastRequestedFocus = true
                    self.parent.isFocused = true
                    (textView as? PastableUITextView)?.allowsFirstResponder = true
                    textView.becomeFirstResponder()
                }
            }
            // Force re-layout after keyboard dismiss — on iOS 16 the
            // UIViewRepresentable sizeThatFits may not be re-queried,
            // leaving the text view at its keyboard-present height.
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.hasSelection = textView.selectedRange.length > 0
            parent.onCaretChange?(textView.selectedRange.location)
        }
}
