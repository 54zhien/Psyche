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
    /// [T-composer-placeholder-clip-ios16] Clip only while scrolling.
    ///
    /// The empty composer is one line + `minHeightExtra` tall, and a placeholder
    /// that wraps (e.g. the context-usage hint) hangs its second line below the
    /// text view into the gap above the button row - the user's choice over
    /// growing the box a full line ([T-composer-placeholder-room]). That only
    /// shows where the text view does not clip: on iOS 27 a non-scrolling
    /// UITextView reports clipsToBounds == false (measured on an iPhone 11), but
    /// on iOS 16.6 it keeps UIScrollView's default `true` and the second line
    /// was cut off (user screenshot). While scrolling is off the view is sized to its content, so there is
    /// nothing of the TYPED text to clip; once it scrolls (past maxHeight) it
    /// must clip, or the scrolled-away lines would draw over the chat.
    override var isScrollEnabled: Bool {
        didSet { clipsToBounds = isScrollEnabled }
    }

    /// Replace the whole text from code (the SwiftUI binding changed: cleared
    /// after send, draft restored, session switched).
    ///
    /// [T-composer-undo-range-crash] Assigning `text` does NOT clear the text
    /// view's undo stack: the typing operations recorded for the OLD text stay,
    /// and Undo (the iPad keyboard shortcut bar, shake, cmd+Z) replays their
    /// ranges against the new, shorter storage -> NSRangeException out of
    /// -[NSMutableRLEArray replaceObjectsInRange:withObject:length:], an abort
    /// with no app frames (crashpoint CvY8hje8GickQbwj8mQbej, iOS 16.2 iPad).
    /// Those operations describe text that no longer exists, so drop them;
    /// typing after this write registers fresh, valid ones.
    func applyProgrammaticText(_ newText: String) {
        text = newText
        undoManager?.removeAllActions()
    }

    var onPasteImage: ((UIImage) -> Void)?
    var onPasteFile: ((URL) -> Void)?
    /// [T-paste-placeholder] Long pasted text → the vm stashes it and returns
    /// the `[pasted#N]` literal to insert. nil (not wired) falls through to a
    /// plain text paste — never to the removed file conversion.
    var onPasteLongText: ((String) -> String?)?
    var onCaretChange: ((Int) -> Void)?
    var onReturnKey: (() -> Void)?
    /// Returns true if the arrow key was consumed (slash menu active).
    var onArrowUp: (() -> Bool)?
    /// Returns true if the arrow key was consumed (slash menu active).
    var onArrowDown: (() -> Bool)?
    /// Returns true if Tab was consumed (slash menu autocomplete).
    var onTab: (() -> Bool)?
    /// [T-ipad-composer-resize] The composer's natural growth cap. Single
    /// source of truth so the SwiftUI side and the text view can't drift.
    static let defaultMaxHeight: CGFloat = 120
    /// [T-composer-placeholder-room] Extra height below the first line when
    /// the composer is at its smallest. The placeholder label can wrap to a
    /// second line (e.g. the context-usage hint) that the one-line box does not
    /// size for, so it drew flush against the button row below. A small
    /// margin, not a full second line — the user settled on 1pt (2pt was
    /// tried first).
    static let minHeightExtra: CGFloat = 1

    /// The composer's smallest height: one line of the input font plus
    /// `minHeightExtra`.
    static func minHeight(for font: UIFont?) -> CGFloat {
        (font?.lineHeight ?? 20) + minHeightExtra
    }
    /// The height at which typing stops growing the composer and starts
    /// scrolling inside it. Raised while the user drags the composer taller.
    var maxHeight: CGFloat = PastableUITextView.defaultMaxHeight

    /// [T-ipad-composer-resize] A FIXED height the user dragged the composer to.
    ///
    /// Distinct from `maxHeight`, which is only a cap: with a cap, short text
    /// still reports its own (short) intrinsic height, so the box would collapse
    /// back around one line and the drag would appear to snap back. When pinned,
    /// the intrinsic height IS this value regardless of content.
    var pinnedHeight: CGFloat?

    // [T-voice-text-switch-autofocus-race] Gate against UIKit promoting this
    // freshly-mounted text view to first responder unsolicited. When the user
    // switches voice→text, the voice panel's transcript editor (or the raised
    // keyboard) resigns during teardown, and UIKit hands first-responder to the
    // next text input in the chain — this newly-created composer — WITHOUT any
    // user touch and WITHOUT our programmatic focus-sync asking for it. That
    // spontaneous focus raises the keyboard, floats the composer on a phantom
    // avoidance inset (bottom gap), and only heals ~1s later when the lagging
    // updateUIView focus-sync resigns it. Blocking the promotion at the source
    // is the fix: focus is allowed only when the user actually taps the view
    // (touchesBegan sets the flag before UIKit's own tap-to-focus calls
    // becomeFirstResponder) or when the SwiftUI focus-sync explicitly requests
    // it. An unsolicited chain hand-off satisfies neither and is refused, so
    // the keyboard never rises and no bottom gap ever appears.
    var allowsFirstResponder = false

    override var canBecomeFirstResponder: Bool {
        allowsFirstResponder && super.canBecomeFirstResponder
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A direct touch is an unambiguous focus intent — open the gate before
        // UIKit's tap-to-focus runs, then let super drive the tap handling.
        allowsFirstResponder = true
        super.touchesBegan(touches, with: event)
    }

    // [T-ios-composer-tap-focus-scroll-delay GH#143] Backstop for a tap whose
    // focus attempt was already refused before the gate opened.
    //
    // The hitTest override below should make that unreachable, but a refusal is
    // silent and the user's only recourse is to tap again — so if the touch ends
    // as a tap (no scrolling happened, we are still not first responder, and the
    // gate is now open), claim focus explicitly rather than leaving the tap to do
    // nothing. `isDragging`/`isDecelerating` distinguish a tap from a scroll
    // gesture, so this never steals focus from a flick that merely started on the
    // text.
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard allowsFirstResponder, !isFirstResponder, !isDragging, !isDecelerating,
              window != nil, isEditable else { return }
        // Place the caret where the user actually tapped. Without this the
        // recovered focus would restore the previous selection, which for a long
        // pre-existing draft usually means the caret lands somewhere the user did
        // not point at — the issue explicitly expects "光标应出现在用户点击的位置".
        if let touch = touches.first, let pos = closestPosition(to: touch.location(in: self)) {
            selectedTextRange = textRange(from: pos, to: pos)
        }
        becomeFirstResponder()
    }

    // [T-ios-composer-tap-focus-scroll-delay GH#143] Open the gate at hit-test
    // time, not only in touchesBegan.
    //
    // UITextView IS a UIScrollView, and it flips `isScrollEnabled = true` as soon
    // as the text exceeds maxHeight — i.e. exactly the "lots of text" case users
    // reported. A scrollable UIScrollView has `delaysContentTouches = true` by
    // default, so it withholds `touchesBegan` from the content while its pan
    // recognizer decides whether the touch is a scroll. UIKit's own tap-to-focus
    // recognizer is not subject to that delay, so it can reach
    // `canBecomeFirstResponder` while `allowsFirstResponder` is STILL false —
    // the gate refuses focus, and because a refusal is silent the tap simply
    // does nothing. Short text never scrolls, so the delay never engages and the
    // bug never appears; that asymmetry is the reported "more text = more likely".
    //
    // It also explains the workarounds in the report: a long press outlives the
    // delay window (touchesBegan is eventually delivered, opening the gate), and
    // repeated tapping wins whenever one tap happens to be delivered undelayed.
    //
    // hitTest runs during delivery, before any gesture arbitration or delay, so
    // opening the gate here makes a tap on the composer always eligible for
    // focus. This does NOT reopen the hole the gate was built for
    // (T-voice-text-switch-autofocus-race): an unsolicited responder-chain
    // hand-off involves no touch, so it never hit-tests this view and the gate
    // stays shut.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self || (hit.map { $0.isDescendant(of: self) } ?? false) {
            allowsFirstResponder = true
        }
        return hit
    }

    private var dropInteractionInstalled = false
    private lazy var customDropInteraction = UIDropInteraction(delegate: self)

    /// Install a custom drop interaction that intercepts file/image drops
    /// before the default UITextView text-drop behavior converts them to text.
    func installDropInteraction() {
        guard !dropInteractionInstalled else { return }
        dropInteractionInstalled = true
        addInteraction(customDropInteraction)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // UIKit lazily adds the built-in text drop interaction after the view
        // is inserted into the window hierarchy. Remove it here so our custom
        // UIDropInteraction takes precedence.
        for interaction in interactions {
            if interaction is UIDropInteraction && interaction !== customDropInteraction {
                removeInteraction(interaction)
            }
        }
    }

    // MARK: - UIDropInteractionDelegate

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        true // Accept everything — we sort in performDrop
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        for item in session.items {
            let provider = item.itemProvider
            let types = provider.registeredTypeIdentifiers

            // Determine if this item represents a file (not just inline text).
            // A dragged .txt file will conform to both public.plain-text AND
            // public.file-url (or a concrete file UTI like public.text).
            // Inline text (e.g. selected text from Safari) only has public.plain-text / public.utf8-plain-text.
            let hasFileType = types.contains(where: { id in
                guard let ut = UTType(id) else { return false }
                return ut.conforms(to: .fileURL)
                    || ut.conforms(to: .image)
                    || ut.conforms(to: .movie)
                    || ut.conforms(to: .pdf)
                    || ut.conforms(to: .data) && !ut.conforms(to: .plainText)
            })
            // Also treat it as a file when the suggested name has a file extension
            let hasFileName = provider.suggestedName.map {
                !($0 as NSString).pathExtension.isEmpty
            } ?? false

            let isFile = hasFileType || hasFileName

            if isFile {
                // Load as file via the most specific content type to preserve
                // the original file (not a text conversion).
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
                        // File URL — load the URL directly
                        provider.loadItem(forTypeIdentifier: fileTypeID) { [weak self] data, _ in
                            guard let data = data as? Data,
                                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                            DispatchQueue.main.async { self?.onPasteFile?(url) }
                        }
                    } else {
                        // Non-URL file content — load via file representation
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

            // Inline text (selected text dragged from another app) — insert normally
            if provider.canLoadObject(ofClass: String.self) {
                provider.loadObject(ofClass: String.self) { [weak self] object, _ in
                    guard let text = object as? String else { return }
                    DispatchQueue.main.async { self?.insertText(text) }
                }
                continue
            }
        }
    }

    // Return an empty, zero-height accessory view so iPadOS hides the
    // floating keyboard shortcut bar when a hardware keyboard is connected.
    private var _inputAccessoryView: UIView? = {
        let v = UIView(frame: .zero)
        v.translatesAutoresizingMaskIntoConstraints = true
        return v
    }()
    override var inputAccessoryView: UIView? {
        get {
            // [T-ipad-ios27-keyboard-constraint-crash] Not on iOS 27+. One iPad
            // (iPad13,4, iOS 27.0 24A437) crashed 4+ times since 1.14 with an
            // uncaught NSLayoutConstraint exception thrown from
            // -[NSLayoutConstraint _setActive:mutuallyExclusiveConstraints:]
            // inside -[UIInputWindowControllerHostingItem updateViewConstraints]
            // / updateSupportsDockViewController, while a touch switched the
            // minimized hardware-keyboard bar to the full software keyboard
            // (_UIRemoteKeyboards _updateEventSource -> UIKeyboard setMinimized:
            // -> maximize). No app frame is on the stack; this zero-size
            // accessory is the only custom piece of that path, and it predates
            // iOS 27 without trouble, so iOS 27's keyboard-dock layout is the
            // likely trigger. Cost: with a hardware keyboard on iPadOS 26+ the
            // (already emptied) shortcut bar may show again - cosmetic.
            //
            // [T-ipad-ios26-keyboard-inputviewset-crash] Extended to iPad on iOS 26.
            // 1.15 (13) on one iPad12,1 (iOS 26.0.1) crashed twice inside
            // -[UITrackingElementWindowController changeToInputViewSet:]:
            // once messaging a freed object while a context-menu dismissal
            // restored the keyboard placement, once adding a nil input
            // assistant child controller (updateInputAssistantView:). Same
            // keyboard-host path, no app frame; the accessory is again the
            // only custom input view in the set. iPad only: the iPhone
            // keyboard has no shortcut bar and no report points at it.
            // There is no shortcut bar to suppress on iPhone. Leave the
            // software keyboard's backdrop and docking to UIKit.
            if UIDevice.current.userInterfaceIdiom == .phone { return nil }
            if #available(iOS 27, *) { return nil }
            if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad { return nil }
            return _inputAccessoryView
        }
        set { _inputAccessoryView = newValue }
    }

    var onExpandEmptyReturn: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        // Return (no modifiers) → send message (hardware keyboard only)
        let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleReturnKey))
        // Shift+Return → insert newline
        let newline = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturnKey))
        // Arrow keys for slash menu navigation
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleArrowUp))
        up.wantsPriorityOverSystemBehavior = true
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleArrowDown))
        down.wantsPriorityOverSystemBehavior = true
        // Tab for slash menu autocomplete
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
        tab.wantsPriorityOverSystemBehavior = true
        return [send, newline, up, down, tab]
    }

    @objc private func handleReturnKey() {
        if markedTextRange == nil, text.isEmpty,
           UserDefaults.standard.integer(forKey: "returnKeyBehavior") != 1, let expand = onExpandEmptyReturn {
            expand()
            return
        }
        onReturnKey?()
    }

    @objc private func handleShiftReturnKey() {
        insertText("\n")
    }

    @objc private func handleArrowUp() {
        if onArrowUp?() != true {
            // Not consumed — fall through to default cursor movement
            let start = beginningOfDocument
            if let newPos = position(from: selectedTextRange?.start ?? start, in: .up, offset: 1) {
                selectedTextRange = textRange(from: newPos, to: newPos)
            }
        }
    }

    @objc private func handleArrowDown() {
        if onArrowDown?() != true {
            // Not consumed — fall through to default cursor movement
            let end = endOfDocument
            if let newPos = position(from: selectedTextRange?.end ?? end, in: .down, offset: 1) {
                selectedTextRange = textRange(from: newPos, to: newPos)
            }
        }
    }

    @objc private func handleTab() {
        if onTab?() != true {
            // Not consumed — insert tab character (default behavior)
            insertText("\t")
        }
    }

    /// Pure content height for `width`, measured straight from TextKit.
    ///
    /// [T-composer-multiline-growth] Root-cause fix for the clipping / jumping
    /// multiline growth. The old path measured through `UITextView.sizeThatFits`
    /// while `layoutSubviews` wrote absorbed slack into `textContainerInset.bottom`
    /// to top-align short text in taller frames. `UITextView.sizeThatFits`
    /// INCLUDES `textContainerInset`, so that slack became part of the next
    /// measurement: once the view had ever been taller than its content (after
    /// shrinking back below `maxHeight`, or in a pinned/transient tall frame),
    /// the measured height stayed stuck near the old frame height. The composer
    /// then refused to shrink, and content growing past the stale slack looked
    /// like it already overflowed `maxHeight`, so `isScrollEnabled` flipped early
    /// and clipped the text. Measurement here deliberately reads
    /// `layoutManager.usedRect` (+ the extra line fragment for a trailing
    /// newline) at the REQUESTED width, ignoring every inset, so the slack
    /// written for display can never feed back into height.
    ///
    /// It also sets the text container to `width` before laying out. The old
    /// measurement mutated the container width while `bounds.width` still held
    /// the previous width, so `intrinsicContentSize` / `overflowsMaxHeight`
    /// (which measured at `bounds.width`) could disagree with the proposed
    /// width during a width change and report a height for the wrong wrap point.
    ///
    /// The container HEIGHT must be unconstrained too: UIKit clamps
    /// `textContainer.size.height` to the view's bounds during `layoutSubviews`
    /// (see SelectableMarkdownTextView+Layout.swift), and a clamped container
    /// makes NSLayoutManager exclude everything past the visible frame. Measuring
    /// a scrolled composer that way reported only the viewport height and made
    /// `shouldScroll` flip back to false, clipping the text. Assign only when
    /// actually constrained — an identical `setSize:` still triggers a full
    /// layout invalidation in UIKit.
    func naturalHeight(forWidth width: CGFloat) -> CGFloat {
        let minimum = Self.minHeight(for: font)
        guard width > 0, !text.isEmpty else { return minimum }
        if abs(textContainer.size.width - width) > 0.5
            || textContainer.size.height < CGFloat.greatestFiniteMagnitude {
            textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        var used = layoutManager.usedRect(for: textContainer)
        // A trailing newline creates an empty last line that lives in
        // `extraLineFragmentRect`, outside `usedRect`.
        let extra = layoutManager.extraLineFragmentRect
        if extra.height > 0 {
            used = used.union(extra)
        }
        return max(ceil(used.height), minimum)
    }

    /// Sync the scroll flag with a freshly measured content height. Only
    /// assigns on change; `isScrollEnabled.didSet` updates `clipsToBounds`.
    private func updateScrollState(contentHeight: CGFloat) {
        let shouldScroll = contentHeight > maxHeight
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
        }
    }

    override var intrinsicContentSize: CGSize {
        // Guard against zero-width layout pass (happens on iOS 16 during keyboard animation)
        // to prevent sizeThatFits returning an inflated height that causes the input bar to jump.
        guard bounds.width > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: Self.minHeight(for: font))
        }
        let contentHeight = naturalHeight(forWidth: bounds.width)
        updateScrollState(contentHeight: contentHeight)
        // [T-ipad-composer-resize] A dragged composer keeps its height even when
        // the text is short; otherwise the box would shrink back around one line.
        if let pinnedHeight {
            return CGSize(width: UIView.noIntrinsicMetric, height: pinnedHeight)
        }
        return CGSize(width: UIView.noIntrinsicMetric,
                      height: min(contentHeight, maxHeight))
    }

    /// [T-ios-composer-paste-scroll-stale] Whether the CURRENT text overflows
    /// `maxHeight`, measured on demand instead of read back off
    /// `isScrollEnabled`.
    ///
    /// `isScrollEnabled` is only refreshed as a side effect of
    /// `intrinsicContentSize` / `sizeThatFits`, both of which UIKit runs on a
    /// LATER layout pass. When text arrives in one shot (paste, share-sheet,
    /// programmatic set) `updateUIView` assigns it and then reads
    /// `isScrollEnabled` in the same turn — still the pre-paste value. The
    /// incremental typing/ASR path never showed this because
    /// `textViewDidChange` drives the re-measure before the read.
    ///
    /// Callers that need the value NOW (to publish into SwiftUI state) must use
    /// this rather than the flag.
    var overflowsMaxHeight: Bool {
        let width = bounds.width > 0 ? bounds.width : textContainer.size.width
        guard width > 0 else { return false }
        return naturalHeight(forWidth: width) > maxHeight
    }

    /// [T-ios-composer-swipe-send-at-bottom] Whether the text is scrolled to
    /// (or past) the end of its content — the point where there is nothing left
    /// to reveal by dragging up, so a further upward drag can be handed to
    /// swipe-to-send instead of being swallowed by a scroll that cannot move.
    ///
    /// `bottomSlack` absorbs sub-pixel content-height rounding AND rubber-band
    /// overscroll: `contentOffset.y` exceeds `maxOffsetY` while the user is
    /// stretching past the end, which must still count as "at bottom" or the
    /// hand-off would flicker off exactly when the user pulls further.
    /// Non-scrollable text is trivially at bottom (there is no scrolling to
    /// finish first), which keeps the short-text case behaving as it always did.
    var isScrolledToBottom: Bool {
        guard isScrollEnabled else { return true }
        let maxOffsetY = contentSize.height - bounds.height
        // Content shorter than the viewport: nothing to scroll through.
        guard maxOffsetY > 0.5 else { return true }
        let bottomSlack: CGFloat = 2
        return contentOffset.y >= maxOffsetY - bottomSlack
    }

    /// [T-ios-composer-paste-truncation] Settle scrollability + content layout
    /// whenever the view's real geometry is known.
    ///
    /// The round-1 fix (0024cbd3) did this inside `updateUIView`, which only
    /// covers text arriving through the SwiftUI binding. An IN-APP paste never
    /// goes that way: `PastableUITextView.paste(_:)` falls through to
    /// `super.paste(_:)`, so UIKit mutates the text directly and the only
    /// follow-up is `textViewDidChange` → `invalidateIntrinsicContentSize()`,
    /// which merely SCHEDULES a re-measure. Nothing enabled scrolling or grew
    /// `contentSize`, so a long pasted reply rendered clipped with no way to
    /// reach the rest.
    ///
    /// Even in `updateUIView` the round-1 sequence was order-dependent: it ran
    /// `ensureLayout` while the view still had its OLD (short) frame, so
    /// `contentSize` was computed against the wrong viewport and stayed stale.
    ///
    /// `layoutSubviews` is the one place where the frame is authoritative, and
    /// UIKit calls it after every text mutation on every path — so doing the
    /// work here fixes all writers at once and is inherently order-safe.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        // [T-composer-multiline-growth] `naturalHeight` pins both the container
        // width and its unconstrained height to the authoritative frame width
        // BEFORE measuring (the old code measured against whatever width a
        // previous representable `sizeThatFits` call had left behind, and a
        // height UIKit had clamped to the visible frame).
        let contentHeight = naturalHeight(forWidth: bounds.width)
        let shouldScroll = contentHeight > maxHeight
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
            // Toggling this changes how the view derives its own height; ask for
            // a fresh intrinsic measurement rather than waiting for the next
            // unrelated invalidation.
            invalidateIntrinsicContentSize()
        }
        // [T-ipad-composer-resize] Pin short text to the TOP of a taller frame.
        //
        // UITextView IS a UIScrollView, and when its content is shorter than its
        // bounds UIKit vertically CENTERS the text. That never showed before
        // this feature because the frame always hugged the content (fixedSize),
        // so the two heights matched. Once the user drags the composer to a
        // fixed height, a one-line message renders floating in the middle of a
        // tall empty box. Nudging contentOffset back to the top has no effect —
        // the centering is applied on every layout pass — so the fix is to
        // absorb the surplus as BOTTOM inset, which leaves the first line at the
        // top edge where the caret belongs.
        //
        // [T-composer-multiline-growth] Measure the surplus from the PURE
        // `contentHeight` (never from a sizeThatFits that includes this inset),
        // otherwise the absorbed slack feeds back into the next height report
        // and freezes the composer at its tallest frame / flips scrolling early.
        let surplus = max(0, bounds.height - contentHeight)
        let desiredBottomInset = shouldScroll ? 0 : surplus
        if abs(textContainerInset.bottom - desiredBottomInset) > 0.5 {
            textContainerInset = UIEdgeInsets(
                top: 0, left: 0, bottom: desiredBottomInset, right: 0)
        }
        guard shouldScroll else { return }
        // Enabling scrolling does not itself recompute contentSize — the text
        // needs laying out against the CURRENT viewport. Without this the scroll
        // view reports contentSize == bounds and refuses to scroll at all.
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
            // Also allow paste when itemProviders contain files or images
            for provider in pb.itemProviders {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    return true
                }
            }
        }
        // Only expose the "Insert Line Break" action while the user has
        // opted into Send-on-Return — otherwise the plain Return key already
        // inserts a newline and the menu item would be redundant.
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
        // If the user has a selection, the standard insertText behavior
        // replaces it with the newline; if the caret is a zero-length range,
        // the newline is inserted at the caret. Both match what the Return
        // key would do in newline mode, which is the mental model we're
        // reproducing here.
        insertText("\n")
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general

        // Priority 1: File URLs (images, videos, documents, etc.)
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

        // Priority 2: Item providers with file representations (e.g. files copied from Files.app)
        // Must check before pb.hasImages — copied files often carry a thumbnail image
        // that would incorrectly match the image check.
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

        // Priority 3: Images (only after ruling out file URLs above)
        if pb.hasImages, let images = pb.images, !images.isEmpty {
            for image in images {
                pasteLog.debug("[Paste] pasting image \(image.size.width)x\(image.size.height)")
                onPasteImage?(image)
            }
            return
        }

        // Priority 4: Item providers with image-only representations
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

        // Priority 5: Long text → session paste buffer + `[pasted#N]` literal
        // at the caret. [T-paste-placeholder] Replaces the old "write a .txt
        // and attach it" behaviour: models treat file attachments through a
        // different (often worse) path than inline text, so the full text now
        // stays inline — stashed in the vm's buffer and expanded back into the
        // message by send(). Threshold lives in PastePlaceholder.isLong,
        // shared with the voice panel's paste menu.
        if let text = pb.string, PastePlaceholder.isLong(text), let handler = onPasteLongText {
            // [T-paste-huge-file-composer-residue] The handler ALWAYS consumes
            // a long text: it returns the `[Pasted#N]` literal to insert, or
            // nil when the text crossed the file-attachment threshold and
            // became a .txt card (stashPastedText's only other nil-free path
            // is the write-failure fallback, which returns a placeholder).
            // nil used to fall through to `super.paste(sender)`, dumping the
            // full raw text into the composer NEXT TO the file card — exactly
            // what routing to a file exists to prevent. Now nil inserts
            // nothing: the card carries the content, the composer stays as
            // the user left it.
            if let placeholder = handler(text) {
                pasteLog.debug("[Paste] long text (\(text.count) chars) → placeholder \(placeholder)")
                // insertText replaces the current selection / inserts at the
                // caret, exactly like typing — the normal editing pipeline
                // (delegate → binding) runs, no special settle needed for a
                // dozen-character literal.
                insertText(placeholder)
            } else {
                pasteLog.debug("[Paste] huge text (\(text.count) chars) → .txt attachment card, composer untouched")
            }
            return
        }

        // Priority 6: Normal text paste
        pasteLog.debug("[Paste] pasting text fallback")
        super.paste(sender)
    }
}
