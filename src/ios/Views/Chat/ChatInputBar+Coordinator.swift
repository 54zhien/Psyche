import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension PastableTextView.Coordinator {
        /// Called from `updateUIView` on every re-render; acts only when the parent's hint carries a generation
        /// not yet seen.
        func syncContextUsageHint(in textView: UITextView) {
            let seen = "parentHint=\(parent.contextUsageHint.map { "gen\($0.generation)" } ?? "nil") handled=gen\(contextHintGeneration) unconsumed=\(hasUnconsumedTransientHint)"
            if seen != lastSyncLogState {
                lastSyncLogState = seen
                hintLog.info("[sync] \(seen)")
            }
            guard let hint = parent.contextUsageHint,
                  hint.generation != contextHintGeneration else { return }
            contextHintGeneration = hint.generation
            hintLog.info("[sync] new gen\(hint.generation) → debounce 0.4s (textEmpty=\(textView.text.isEmpty))")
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
            guard textView.text.isEmpty,
                  let label = textView.viewWithTag(999) as? UILabel else {
                hintLog.info("[show] gen\(hint.generation) SKIPPED textEmpty=\(textView.text.isEmpty) label=\(textView.viewWithTag(999) != nil)")
                return
            }
            hintLog.info("[show] gen\(hint.generation) applying '\(hint.text)' tier=\(hint.tier) focused=\(textView.isFirstResponder) reduceMotion=\(UIAccessibility.isReduceMotionEnabled)")
            transientHintApplied = true
            isTransientHintOnLabel = true
            transientPageIndex = 0
            let attributed = fittedHint(hint, in: textView, fallbackFont: label.font)
            label.accessibilityLabel = hint.text
            let apply = { label.attributedText = attributed }
            if UIAccessibility.isReduceMotionEnabled {
                apply()
            } else {
                UIView.transition(with: label, duration: 0.25,
                                  options: .transitionCrossDissolve, animations: apply)
            }
            startHintCarouselIfNeeded(in: textView)
        }

        /// The context and quota lines take turns every `hintPageInterval`.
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
            guard textView.window != nil, hasUnconsumedTransientHint, transientHintApplied,
                  !UIAccessibility.isVoiceOverRunning,
                  let hint = transientHint, hint.pages.count > 1, textView.text.isEmpty,
                  let label = textView.viewWithTag(999) as? UILabel else {
                stopHintCarousel()
                return
            }
            transientPageIndex = (transientPageIndex + 1) % hint.pages.count
            hintPageTurns += 1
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

        /// The user started typing: retire the usage line.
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
                if let font = textView.font { label.font = font }
                label.accessibilityLabel = nil
                label.text = placeholderPool[0]
            }
        }

        /// The usage line in a font shrunk just enough to fit ONE line of the text view - the context + quota
        /// figures run a little wider than the composer at the input font.
        private func fittedHint(_ hint: ContextUsageHint, in textView: UITextView,
                                fallbackFont: UIFont) -> NSAttributedString {
            let font = textView.font ?? fallbackFont
            let width = textView.bounds.width
            transientHintFitWidth = width
            transientHintFitBase = font.pointSize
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

        /// The page at `index`, or the whole line as one page for a hint built without pages.
        static func page(of hint: ContextUsageHint, at index: Int) -> ContextUsageHint.Page {
            guard !hint.pages.isEmpty else { return .init(text: hint.text, highlights: hint.highlights, tier: hint.tier) }
            return hint.pages[index % hint.pages.count]
        }

        static let hintMinimumScale: CGFloat = 0.75

        // BEGIN fittedHintPointSize
        /// Largest point size, in 0.25pt steps from `base` down to `base * hintMinimumScale`, at which
        /// `measure` (single-line width at that size) fits `width`.
        static func fittedHintPointSize(base: CGFloat, width: CGFloat,
                                        measure: (CGFloat) -> CGFloat) -> CGFloat {
            guard width > 0, measure(base) > width else { return base }
            let floor = base * hintMinimumScale
            var size = max(floor, (base * width / measure(base) * 4).rounded(.down) / 4)
            while size > floor, measure(size) > width { size = max(floor, size - 0.25) }
            return size
        }
        // END fittedHintPointSize

        /// Grey line with the two number segments in the tier's colour and a medium weight.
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

        /// Rotate to a random pool entry on focus gain.
        func rotatePlaceholderOnFocus(_ textView: UITextView) {
            guard textView.text.isEmpty else { return }
            hintLog.info("[rotate] focus gained unconsumed=\(hasUnconsumedTransientHint) protected=\(hasProtectedFirstFocus) voiceOver=\(UIAccessibility.isVoiceOverRunning) firstFocus=\(!hasFocusedOnce) idx=\(placeholderPoolIndex)")
            if hasUnconsumedTransientHint {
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
                isTransientHintOnLabel = false
                if let label = textView.viewWithTag(999) as? UILabel {
                    if placeholderPoolIndex >= rotationPoolCount { placeholderPoolIndex = 0 }
                    applyPoolEntry(placeholderPoolIndex, to: label, in: textView, animated: false)
                }
            }
            guard !UIAccessibility.isVoiceOverRunning else { return }
            if !hasFocusedOnce {
                hasFocusedOnce = true
                guard parent.placeholderRotatesOnFirstFocus else { return }
            }
            let count = rotationPoolCount
            guard count > 1 else { return }
            guard let label = textView.viewWithTag(999) as? UILabel else { return }

            var next = Int.random(in: 0..<count)
            while next == placeholderPoolIndex { next = Int.random(in: 0..<count) }
            placeholderPoolIndex = next
            hintLog.info("[rotate] swapped to pool[\(next)] of \(count) (usage=\(usagePage(atPoolIndex: next) != nil))")
            applyPoolEntry(next, to: label, in: textView, animated: true)
        }

        /// Re-resolve the on-screen text against the CURRENT pool, without animating and without picking a new
        /// entry.
        func refreshPlaceholderText(in textView: UITextView) {
            guard let label = textView.viewWithTag(999) as? UILabel else { return }
            if hasUnconsumedTransientHint, let hint = transientHint {
                if transientHintApplied,
                   label.text != Self.page(of: hint, at: transientPageIndex).text
                    || abs(textView.bounds.width - transientHintFitWidth) > 0.5
                    || textView.font.map({ $0.pointSize != transientHintFitBase }) == true {
                    label.attributedText = fittedHint(hint, in: textView, fallbackFont: label.font)
                }
                if transientHintApplied { startHintCarouselIfNeeded(in: textView) }
                return
            }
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
                placeholderPoolIndex = 0
                applyPoolEntry(0, to: label, in: textView, animated: false)
                return
            }
            let text = pool[placeholderPoolIndex]
            if label.text != text { label.text = text }
        }

        /// Track the at-bottom state while the user scrolls the composer, so swipe-to-send becomes available
        /// the moment they reach the end of a long value.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        /// Also refresh once deceleration/rubber-band settles.
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
            guard !willDecelerate, let tv = scrollView as? PastableUITextView else { return }
            publishAtBottom(tv)
        }

        /// Push the measured at-bottom state into SwiftUI, skipping no-op writes.
        private func publishAtBottom(_ tv: PastableUITextView) {
            let atBottom = tv.isScrolledToBottom
            guard parent.isAtScrollBottom != atBottom else { return }
            parent.isAtScrollBottom = atBottom
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            consumeTransientHintIfNeeded(in: textView)
            textView.invalidateIntrinsicContentSize()
            if let tv = textView as? PastableUITextView {
                tv.layoutIfNeeded()
                let scrollable = tv.overflowsMaxHeight
                if parent.isScrollable != scrollable { parent.isScrollable = scrollable }
                let atBottom = tv.isScrolledToBottom
                if parent.isAtScrollBottom != atBottom { parent.isAtScrollBottom = atBottom }
            }
            if let label = textView.viewWithTag(999) as? UILabel {
                label.isHidden = !textView.text.isEmpty
            }
            parent.onCaretChange?(textView.selectedRange.location)
        }

        /// Touch-keyboard Return interception.
        func textView(_ textView: UITextView,
                      shouldChangeTextIn range: NSRange,
                      replacementText text: String) -> Bool {
            if range.length > 0, !text.isEmpty, textView.markedTextRange == nil {
                let ns = textView.text as NSString
                if range.location + range.length <= ns.length {
                    let before = ns.substring(with: range)
                    parent.onSelectionReplace?(before, text)
                }
            }

            guard text == "\n" else { return true }
            if textView.markedTextRange != nil { return true }
            let behavior = UserDefaults.standard.integer(forKey: "returnKeyBehavior")
            guard behavior == 1 else { return true }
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
            rotatePlaceholderOnFocus(textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            pasteLog.debug("[Coordinator] textViewDidEndEditing isSyncing=\(self.isSyncingFocus) forSync=\(self.isResigningForSync)")
            if !isResigningForSync {
                focusRevision &+= 1
                lastRequestedFocus = false
                (textView as? PastableUITextView)?.allowsFirstResponder = false
                if parent.isFocused { parent.isFocused = false }
                let (isLeaving, leaving) = PastableTextView.leavingTransition(of: textView)
                pasteLog.debug("[Coordinator] external resign leaving=\(isLeaving) bindingAfterWrite=\(self.parent.isFocused)")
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
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.hasSelection = textView.selectedRange.length > 0
            parent.onCaretChange?(textView.selectedRange.location)
        }
}
