//
//  InlineVoiceInputSupport.swift
//  PsycheApp (split from InlineVoiceInputView.swift)
//

import SwiftUI
import UIKit

// MARK: - Delete control (tap = one char, long-press = repeat, swipe-up = clear all)

/// Holds the per-char repeat + 2s hold timers OUTSIDE the SwiftUI struct so they
/// survive body re-renders. A `@State var Timer?` lives in SwiftUI's backing
/// store and the gesture closures capture a stale `self` copy, so the timers
/// never fire reliably (long-press delete + Clear-all both silently break). A
/// reference-typed `@StateObject` is stable across re-renders, so the timers
/// stay live on the RunLoop.
final class DeleteButtonState: ObservableObject {
    /// Becomes true after a 2s hold — gates the "Clear all" affordance. Drives
    /// UI, so it's @Published.
    @Published var canClearAll = false

    private var repeatTimer: Timer?
    private var holdTimer: Timer?

    func startRepeat(action: @escaping () -> Void) {
        stopRepeat()
        // .common run-loop mode: while a DragGesture is active the main run loop is
        // in .tracking mode, where a default-mode Timer never fires — that's why the
        // long-press repeat-delete silently broke. Adding it in .common makes it
        // fire during the press.
        let t = Timer(timeInterval: 0.12, repeats: true) { _ in
            VoiceLog.log("[delete] repeat tick")
            action()
        }
        RunLoop.main.add(t, forMode: .common)
        repeatTimer = t
    }

    func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    func startHoldTimer(after seconds: TimeInterval) {
        stopHoldTimer()
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            withAnimation(.easeInOut(duration: 0.2)) { self?.canClearAll = true }
        }
        RunLoop.main.add(t, forMode: .common)
        holdTimer = t
    }

    func stopHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    /// Reset everything when the press ends.
    func reset() {
        stopRepeat()
        stopHoldTimer()
        canClearAll = false
    }
}

struct VoiceDeleteButton: View {
    let onDeleteOne: () -> Void
    let onClearAll: () -> Void
    /// Called each repeat tick; returns true when the transcript is empty so the
    /// Timer auto-stops (prevents lingering deletes eating newly-arrived text).
    var isEmpty: () -> Bool = { false }

    @StateObject private var state = DeleteButtonState()
    @State private var pressing = false
    /// Diameter of the delete button.
    private static let diameter: CGFloat = 47

    var body: some View {
        PsycheIconView(systemName: "delete.left.fill", size: 21, fallbackWeight: .medium)
            .foregroundStyle(PsycheColors.iconSecondary)
            .frame(width: Self.diameter, height: Self.diameter)
            .background(Circle().fill(PsycheColors.bgListIcon))
            .overlay(Circle().strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px))
            .scaleEffect(pressing ? 0.9 : 1.0)
            .overlay(
                DeletePressOverlay(
                    onBegan: { [state] in
                        pressing = true
                        onDeleteOne()
                        state.startRepeat {
                            if isEmpty() { state.reset(); return }
                            onDeleteOne()
                        }
                    },
                    onEnded: { [state] in
                        state.reset()
                        withAnimation(.easeInOut(duration: 0.15)) { pressing = false }
                    }
                )
            )
            .onDisappear { state.reset() }
            .accessibilityLabel(Text("Delete dictated text", comment: "Voice delete button"))
    }
}

/// UIKit-based press recognizer that fires immediately on touch-down and keeps
/// firing repeat-delete via the `DeleteButtonState` Timer until touch-up. Using
/// UIKit's `UILongPressGestureRecognizer(minimumPressDuration: 0)` completely
/// sidesteps SwiftUI's gesture priority — the parent's `highPriorityGesture`
/// (panel collapse drag) can no longer steal the delete button's press.
struct DeletePressOverlay: UIViewRepresentable {
    let onBegan: () -> Void
    let onEnded: () -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let gr = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        gr.minimumPressDuration = 0
        gr.cancelsTouchesInView = true
        v.addGestureRecognizer(gr)
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onBegan = onBegan
        context.coordinator.onEnded = onEnded
    }

    func makeCoordinator() -> Coordinator { Coordinator(onBegan: onBegan, onEnded: onEnded) }

    final class Coordinator: NSObject {
        var onBegan: () -> Void
        var onEnded: () -> Void
        init(onBegan: @escaping () -> Void, onEnded: @escaping () -> Void) {
            self.onBegan = onBegan; self.onEnded = onEnded
        }
        @objc func pressed(_ gr: UILongPressGestureRecognizer) {
            switch gr.state {
            case .began:  onBegan()
            case .ended, .cancelled, .failed: onEnded()
            default: break
            }
        }
    }
}

// MARK: - Transcript geometry

// Measures the transcript's intrinsic content height so the panel can grow
// with content and then cap-and-scroll.
struct TranscriptContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Transcript scroll-boundary tracking
//
// [T-voice-scroll-gesture-priority] Shared mechanism for Conflicts I + H.
//
// The panel's outer `.highPriorityGesture(DragGesture(minimumDistance: 18))` sits
// on the OUTERMOST container, so it outranks any inner ScrollView's pan and used
// to hijack every vertical drag > 18pt — the user could never actually scroll a
// long transcript in EITHER mode: dragging to read simply collapsed the panel
// (or exited editing).
//
// The fix needs one reliable signal — "can this transcript still scroll in the
// direction the finger is moving?" — consulted by the panel gesture before it
// acts. SwiftUI's ScrollView exposes no offset on our deployment target (the app
// ships iOS 16.0, so iOS 17/18 ScrollPosition APIs are out), so we read it from
// UIKit: a zero-size probe planted inside the ScrollView walks up to the real
// UIScrollView backing it and observes contentOffset/contentSize/bounds.
//
// This deliberately does NOT rewrite the transcript editor as a
// UIViewRepresentable (the spec floated that): the editing branch is a
// `TextField(axis: .vertical)` whose focus/keyboard lifecycle we have just
// stabilised across several fixes (T-voice-panel-gap-after-edit). Swapping it for
// a custom UITextView would put all of that at risk for no added signal — the
// probe below yields the same contentOffset/contentSize facts without touching
// the editor.

/// Live scroll-boundary state for the transcript ScrollView, shared by the
/// panel's expand/collapse drag and the exit-edit drag.
@MainActor
final class TranscriptScrollState: ObservableObject {
    /// True when the content is taller than the viewport — i.e. there is anything
    /// to scroll at all. When false the panel gesture behaves exactly as it did
    /// before this change (immediate threshold, nothing to absorb).
    @Published var isScrollable = false
    /// True when the content is scrolled to (or past, via rubber-band) the top.
    @Published var atTop = true
    /// True when the content is scrolled to (or past) the bottom.
    @Published var atBottom = true

    /// Should the panel-level drag yield to the transcript's own scrolling?
    ///
    /// `dy > 0` is a downward finger drag, which scrolls content toward its TOP;
    /// it must be absorbed by the ScrollView while there is still room above.
    /// `dy < 0` drags up, scrolling toward the BOTTOM; absorbed while room below.
    /// A non-scrollable transcript never absorbs anything.
    func shouldAbsorbDrag(dy: CGFloat) -> Bool {
        guard isScrollable else { return false }
        return dy > 0 ? !atTop : !atBottom
    }

    func update(isScrollable: Bool, atTop: Bool, atBottom: Bool) {
        if self.isScrollable != isScrollable { self.isScrollable = isScrollable }
        if self.atTop != atTop { self.atTop = atTop }
        if self.atBottom != atBottom { self.atBottom = atBottom }
    }
}

/// Zero-size probe placed INSIDE a SwiftUI ScrollView. Walks up the UIKit view
/// tree to the UIScrollView that backs it and keeps `state` in sync with its
/// scroll position. Purely an observer — it installs no gesture recognizer and
/// never alters hit-testing, so it cannot disturb the scroll it is measuring.
struct TranscriptScrollProbe: UIViewRepresentable {
    @ObservedObject var state: TranscriptScrollState

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        context.coordinator.attach(to: v)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.state = state
        // Re-resolve on every update: the transcript grows/shrinks as text
        // arrives, and the editing/non-editing branch swap rebuilds the tree.
        context.coordinator.attach(to: uiView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    final class Coordinator: NSObject {
        var state: TranscriptScrollState
        private weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []

        init(state: TranscriptScrollState) {
            self.state = state
        }

        func attach(to view: UIView) {
            // Defer one runloop turn: at makeUIView time the probe is not yet in
            // the window, so the UIScrollView ancestor does not exist to find.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard let sv = Self.enclosingScrollView(of: view) else { return }
                guard sv !== self.scrollView else {
                    self.publish(from: sv)   // same scroll view, refresh metrics
                    return
                }
                self.detach()
                self.scrollView = sv
                // Observe the three properties that define the boundary state.
                // KVO (not a delegate) so we never take over UIScrollView's
                // delegate, which SwiftUI itself owns.
                let keyPaths: [KeyPath<UIScrollView, CGPoint>] = [\.contentOffset]
                for kp in keyPaths {
                    self.observations.append(sv.observe(kp, options: [.new, .initial]) { [weak self] sv, _ in
                        MainActor.assumeIsolated { self?.publish(from: sv) }
                    })
                }
                self.observations.append(sv.observe(\.contentSize, options: [.new, .initial]) { [weak self] sv, _ in
                    MainActor.assumeIsolated { self?.publish(from: sv) }
                })
                self.observations.append(sv.observe(\.bounds, options: [.new, .initial]) { [weak self] sv, _ in
                    MainActor.assumeIsolated { self?.publish(from: sv) }
                })
                self.publish(from: sv)
            }
        }

        func detach() {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            scrollView = nil
        }

        @MainActor
        private func publish(from sv: UIScrollView) {
            // Viewport height net of insets is the true visible extent.
            let viewport = sv.bounds.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom
            let content = sv.contentSize.height
            // 1pt of slack absorbs sub-point layout rounding, which would
            // otherwise leave a fully-scrolled view reporting "not at bottom"
            // and permanently swallow the hand-off drag.
            let scrollable = content > viewport + 1
            let minY = -sv.adjustedContentInset.top
            let maxY = max(minY, content - viewport + minY)
            let y = sv.contentOffset.y
            state.update(
                isScrollable: scrollable,
                // `<=` / `>=` so a rubber-band overscroll still counts as "at the
                // boundary" — otherwise a bounce would re-swallow the hand-off.
                atTop: !scrollable || y <= minY + 1,
                atBottom: !scrollable || y >= maxY - 1
            )
        }

        private static func enclosingScrollView(of view: UIView) -> UIScrollView? {
            var v: UIView? = view.superview
            while let cur = v {
                if let sv = cur as? UIScrollView { return sv }
                v = cur.superview
            }
            return nil
        }
    }
}

/// [T-voice-scroll-gesture-priority] Attaches the panel's collapse/expand/
/// exit-edit drag at a priority that depends on the transcript's scroll state.
///
/// SwiftUI cannot change a gesture's priority in place, so the two cases are
/// distinct modifiers applied by a branch:
///   • `absorbedByScroll` — the transcript still has scrolling to do in this
///     region, so attach with `.gesture` (DEFAULT priority). The inner
///     ScrollView's pan outranks it and the content scrolls normally; the panel
///     stays put.
///   • otherwise — attach with `.highPriorityGesture`, the original behaviour, so
///     the panel reliably claims the drag (necessary because a bouncing
///     ScrollView holds onto the touch even at its boundary, and a default-
///     priority parent would never fire).
///
/// The branch changes the gesture's identity, so SwiftUI tears the old recognizer
/// down and installs the new one.
///
/// [T-voice-edit-gesture-exclusive] EDIT MODE INSTALLS NO PANEL GESTURE AT ALL.
/// When `isEditing` is true this modifier attaches nothing, so the transcript
/// TextField's own native gestures (caret placement, selection, internal scroll)
/// are the ONLY thing recognizing touches — there is no panel drag to arbitrate
/// with, race, or suppress. This replaces the earlier approach of keeping the
/// drag installed and rejecting its synthetic/mid-touch callbacks
/// (`panelDragInFlight`): the user asked for true mutual exclusion in edit mode,
/// not a per-trigger patch. Removing the recognizer is exclusion at the source —
/// the edit-entry double-tap can no longer flip the gesture's identity mid-touch
/// (the recognizer isn't there), and no in-edit drag can reach the panel.
///
/// Exit-edit is NOT lost: it moves to the transcript editor's own swipe-down
/// (see the editing branch in transcriptArea), which is a gesture ON the text
/// area, consistent with "only the text box's gestures respond while editing."
struct PanelDragGestureModifier: ViewModifier {
    let isEditing: Bool
    let absorbedByScroll: Bool
    let onDragChanged: () -> Void
    let onDragEnded: (DragGesture.Value) -> Void

    private var drag: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { _ in onDragChanged() }
            .onEnded(onDragEnded)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEditing {
            // Mutual exclusion: no panel-level gesture competes with the editor.
            content
        } else if absorbedByScroll {
            content.gesture(drag)
        } else {
            content.highPriorityGesture(drag)
        }
    }
}

// BEGIN TranscribingRingGeometry
/// [T-voice-ring-inside] Where the blue "transcribing" arc sits on the white
/// mic disc: on the inside, flush with the rim. `.stroke` centres its line on
/// the path, so the path is the disc minus the line width; the line's outer
/// edge then coincides with the rim, round caps included (a cap only extends
/// along the path, never outward).
///
/// History: in the very first version the path WAS the rim, so half the line
/// hung outside the button (an outer ring); 836201306 / d8e937e0e then left a
/// 3pt / 5pt white gap, which is not what was asked - the arc belongs flush
/// against the inside of the edge (08a40ddc9). [T-voice-ring-soft] The ends
/// looked hard at 2.5pt: the line is 3pt (rounder caps). [T-voice-ring-ends]
/// The arc is solid colour; only a short stretch at each end fades a little
/// (ec549d0c3 faded the whole arc from tail to head, which was too much).
enum TranscribingRingGeometry {
    static let line: CGFloat = 3
    /// A quarter point, not 0: at 3pt the line's antialiased outer fringe
    /// crossed the rim by up to 0.17pt (0.5px @3x) at some angles in the
    /// rendered test. 0.25pt keeps every blue pixel on the disc and still
    /// reads as flush.
    static let gap: CGFloat = 0.25
    /// Arc length; one turn takes 0.9s (the caller's rotation).
    static let sweepDegrees: Double = 75
    /// Share of the arc, at EACH end, over which the colour fades out
    /// (0.1 of 75 degrees = 7.5 degrees); the rest is solid.
    static let endFadeFraction: Double = 0.1
    /// Opacity at the very tips of both ends.
    static let endOpacity: Double = 0.35

    /// Opacity at `fraction` (0 = tail tip, 1 = head tip) along the arc:
    /// `endOpacity` at the tips, eased (smoothstep) up to 1 over
    /// `endFadeFraction`, 1 in between. Symmetric.
    static func opacity(atFraction fraction: Double) -> Double {
        let fromEnd = min(max(fraction, 0), max(1 - fraction, 0))
        guard fromEnd < endFadeFraction else { return 1 }
        let t = fromEnd / endFadeFraction
        return endOpacity + (1 - endOpacity) * t * t * (3 - 2 * t)
    }

    /// Fractions where the gradient gets a stop: each fade sampled finely
    /// enough that the eased curve shows no kinks, plus its two ends.
    static let stopFractions: [Double] = {
        let steps = 6
        let fade = (0...steps).map { endFadeFraction * Double($0) / Double(steps) }
        return fade + fade.reversed().map { 1 - $0 }
    }()

    static func pathDiameter(disc: CGFloat) -> CGFloat {
        disc - 2 * gap - line
    }

    /// Distance from the disc's rim to the line's outer edge.
    static func clearance(disc: CGFloat) -> CGFloat {
        disc / 2 - (pathDiameter(disc: disc) / 2 + line / 2)
    }
}

/// [T-voice-ring-soft] The arc itself, unrotated; the caller spins it.
///
/// The trimmed circle runs clockwise from 0 degrees (3 o'clock) to
/// `sweepDegrees`. The AngularGradient spans exactly the arc in the shape's
/// own coordinates, so it turns with the arc: no seam, no jump. The round
/// caps reach a little past both ends; SwiftUI fills the angles outside a
/// partial angular gradient with its end colours, so both caps keep the
/// `endOpacity` of their tips.
struct TranscribingRingArc: View {
    let color: Color
    let disc: CGFloat

    var body: some View {
        let d = TranscribingRingGeometry.pathDiameter(disc: disc)
        Circle()
            .trim(from: 0, to: TranscribingRingGeometry.sweepDegrees / 360)
            .stroke(
                AngularGradient(
                    stops: TranscribingRingGeometry.stopFractions.map {
                        .init(color: color.opacity(TranscribingRingGeometry.opacity(atFraction: $0)), location: $0)
                    },
                    center: .center,
                    startAngle: .degrees(0),
                    endAngle: .degrees(TranscribingRingGeometry.sweepDegrees)),
                style: StrokeStyle(lineWidth: TranscribingRingGeometry.line, lineCap: .round))
            .frame(width: d, height: d)
    }
}
// END TranscribingRingGeometry

