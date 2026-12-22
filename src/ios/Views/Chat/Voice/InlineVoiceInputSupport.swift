//
//  InlineVoiceInputSupport.swift
//  Psyche
//

import SwiftUI
import UIKit

// MARK: - Delete control (tap = one char, long-press = repeat, swipe-up = clear all)

/// Holds the per-char repeat + 2s hold timers OUTSIDE the SwiftUI struct so they survive body
/// re-renders.
final class DeleteButtonState: ObservableObject {
    /// Becomes true after a 2s hold - gates the "Clear all" affordance.
    @Published var canClearAll = false

    private var repeatTimer: Timer?
    private var holdTimer: Timer?

    func startRepeat(action: @escaping () -> Void) {
        stopRepeat()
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
    /// Called each repeat tick; returns true when the transcript is empty so the Timer auto-stops (prevents
    /// lingering deletes eating newly-arrived text).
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

/// UIKit-based press recognizer that fires immediately on touch-down and keeps firing repeat-delete via
/// the `DeleteButtonState` Timer until touch-up.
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

struct TranscriptContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Transcript scroll-boundary tracking

/// Live scroll-boundary state for the transcript ScrollView, shared by the panel's expand/collapse drag
/// and the exit-edit drag.
@MainActor
final class TranscriptScrollState: ObservableObject {
    /// True when the content is taller than the viewport - i.e. there is anything to scroll at all.
    @Published var isScrollable = false
    /// True when the content is scrolled to (or past, via rubber-band) the top.
    @Published var atTop = true
    /// True when the content is scrolled to (or past) the bottom.
    @Published var atBottom = true

    /// Should the panel-level drag yield to the transcript's own scrolling?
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

/// Zero-size probe placed INSIDE a SwiftUI ScrollView.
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
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard let sv = Self.enclosingScrollView(of: view) else { return }
                guard sv !== self.scrollView else {
                    self.publish(from: sv)
                    return
                }
                self.detach()
                self.scrollView = sv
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
            let viewport = sv.bounds.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom
            let content = sv.contentSize.height
            let scrollable = content > viewport + 1
            let minY = -sv.adjustedContentInset.top
            let maxY = max(minY, content - viewport + minY)
            let y = sv.contentOffset.y
            state.update(
                isScrollable: scrollable,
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

/// Attaches the panel's collapse/expand/ exit-edit drag at a priority that depends on the transcript's
/// scroll state.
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
            content
        } else if absorbedByScroll {
            content.gesture(drag)
        } else {
            content.highPriorityGesture(drag)
        }
    }
}

// BEGIN TranscribingRingGeometry
/// Where the blue "transcribing" arc sits on the white mic disc: on the inside, flush with the rim.
enum TranscribingRingGeometry {
    static let line: CGFloat = 3
    /// A quarter point, not 0: at 3pt the line's antialiased outer fringe crossed the rim by up to 0.17pt
    /// (0.5px @3x) at some angles in the rendered test.
    static let gap: CGFloat = 0.25
    /// Arc length; one turn takes 0.9s (the caller's rotation).
    static let sweepDegrees: Double = 75
    /// Share of the arc, at EACH end, over which the colour fades out (0.1 of 75 degrees = 7.5 degrees);
    /// the rest is solid.
    static let endFadeFraction: Double = 0.1
    /// Opacity at the very tips of both ends.
    static let endOpacity: Double = 0.35

    /// Opacity at `fraction` (0 = tail tip, 1 = head tip) along the arc: `endOpacity` at the tips, eased
    /// (smoothstep) up to 1 over `endFadeFraction`, 1 in between.
    static func opacity(atFraction fraction: Double) -> Double {
        let fromEnd = min(max(fraction, 0), max(1 - fraction, 0))
        guard fromEnd < endFadeFraction else { return 1 }
        let t = fromEnd / endFadeFraction
        return endOpacity + (1 - endOpacity) * t * t * (3 - 2 * t)
    }

    /// Fractions where the gradient gets a stop: each fade sampled finely enough that the eased curve shows
    /// no kinks, plus its two ends.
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

/// The arc itself, unrotated; the caller spins it.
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

