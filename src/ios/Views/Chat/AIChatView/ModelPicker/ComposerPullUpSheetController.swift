//
//  ComposerPullUpSheetController.swift
//  Psyche - chat composer pull-up sheet
//
//  Drag-to-expand state for the floating sheet that lives behind the composer.
//
//  Why a manual spring instead of `withAnimation`:
//  - The sheet expands continuously from the finger, so progress is a live
//    presentation value, not a two-state Bool.
//  - A gesture must be able to grab the sheet mid-flight (opening or closing)
//    and continue from the exact on-screen progress, with the release velocity
//    carried into the spring. SwiftUI's implicit animation state cannot do that
//    without snapping back to the logical endpoint first.
//  - The spring is critically damped and the release velocity is bounded so the
//    sheet never crosses the collapsed or expanded end (no overshoot/bounce).
//
//  The display link only runs while a spring is settling; a resting sheet costs
//  nothing. Reduce Motion snaps on release (the drag itself still tracks 1:1).
//

import Combine
import Foundation
import UIKit

@MainActor
final class ComposerPullUpSheetController: NSObject, ObservableObject {
    /// 0 = fully collapsed behind the composer, 1 = fully expanded.
    @Published private(set) var progress: CGFloat = 0
    @Published private(set) var isDragging = false
    /// Logical target after release / VoiceOver adjustment. True while the sheet
    /// is expanded or springing toward expanded.
    @Published private(set) var isExpanded = false
    /// True while the sheet surface should exist in the hierarchy (dragging,
    /// open, or settling between the two). Kept separate from `progress` so the
    /// host view does not re-render its composer subtree on every frame.
    @Published private(set) var isSheetMounted = false

    private let springResponse: CGFloat
    private var velocity: CGFloat = 0
    private var targetProgress: CGFloat = 0
    private var dragStartProgress: CGFloat = 0
    private var dragTravel: CGFloat = 1
    private var lastSampleTime: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    /// Emits only when the logical expanded state flips (not per-frame progress),
    /// so hosts can react (e.g. state cleanup) without observing every tick.
    var expansionPublisher: AnyPublisher<Bool, Never> {
        $isExpanded.removeDuplicates().eraseToAnyPublisher()
    }

    private var angularFrequency: CGFloat {
        2 * .pi / max(0.05, springResponse)
    }

    init(springResponse: CGFloat = 0.34) {
        self.springResponse = springResponse
        super.init()
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - Drag

    func beginDrag(travel: CGFloat) {
        guard !isDragging else { return }
        stopDisplayLink()
        isDragging = true
        velocity = 0
        dragStartProgress = progress
        dragTravel = max(1, travel)
        lastSampleTime = 0
        isSheetMounted = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
    }

    /// `translation` is the drag gesture's vertical translation from its start
    /// point (positive = finger moved down). Dragging up increases progress.
    func updateDrag(translation: CGFloat) {
        guard isDragging else { return }
        let raw = dragStartProgress - translation / dragTravel
        // Clamp at the ends rather than rubber-banding past them: the sheet must
        // never peek past its collapsed or expanded resting state mid-drag.
        let next = min(1, max(0, raw))
        let now = CACurrentMediaTime()
        if lastSampleTime > 0 {
            let dt = now - lastSampleTime
            if dt > 0.001, dt < 0.12 {
                let instantaneous = (next - progress) / CGFloat(dt)
                // Light smoothing removes pointer jitter without lagging the finger.
                velocity = min(12, max(-12, velocity * 0.6 + instantaneous * 0.4))
            } else if dt >= 0.12 {
                velocity = 0
            }
        }
        lastSampleTime = now
        if abs(next - progress) > 0.0001 {
            progress = next
        }
    }

    func endDrag(predictedTranslation: CGFloat, reduceMotion: Bool) {
        guard isDragging else { return }
        isDragging = false
        let now = CACurrentMediaTime()
        if now - lastSampleTime > 0.12 {
            velocity = 0
        }
        let predictedRaw = dragStartProgress - predictedTranslation / dragTravel
        let projected = min(1, max(0, predictedRaw))
        let target: CGFloat = projected >= 0.5 ? 1 : 0
        var initialVelocity = velocity
        if (target - progress) * initialVelocity <= 0 {
            initialVelocity = 0
        }
        startSpring(to: target, initialVelocity: initialVelocity, reduceMotion: reduceMotion)
    }

    // MARK: - Programmatic / VoiceOver transitions

    func expand(reduceMotion: Bool) {
        guard !isDragging else { return }
        startSpring(to: 1, initialVelocity: 0, reduceMotion: reduceMotion)
    }

    func collapse(reduceMotion: Bool) {
        guard !isDragging else { return }
        startSpring(to: 0, initialVelocity: 0, reduceMotion: reduceMotion)
    }

    /// Snap back behind the composer without animating. Used when the host hides
    /// the handle (search/overlays) or the composer anchor disappears.
    func collapseImmediately() {
        cancel()
    }

    /// Stop everything and hide the sheet. Called on disappear so a running
    /// display link cannot keep the controller alive.
    func cancel() {
        stopDisplayLink()
        isDragging = false
        velocity = 0
        targetProgress = 0
        isExpanded = false
        isSheetMounted = false
        if progress != 0 {
            progress = 0
        }
    }

    // MARK: - Spring

    private func startSpring(to target: CGFloat, initialVelocity: CGFloat, reduceMotion: Bool) {
        stopDisplayLink()
        let resolvedTarget: CGFloat = target >= 0.5 ? 1 : 0
        let distance = resolvedTarget - progress
        targetProgress = resolvedTarget
        isExpanded = resolvedTarget >= 0.5
        isSheetMounted = isExpanded || abs(distance) > 0.0005

        if reduceMotion || abs(distance) < 0.0005 {
            settle(at: resolvedTarget)
            return
        }

        let omega = angularFrequency
        var v = initialVelocity
        if distance * v <= 0 {
            v = 0
        }
        // A critically damped spring with |v0| <= omega * |distance| starting
        // toward the target cannot cross it. Bounding the release velocity
        // keeps the snap free of overshoot at both ends.
        let maxVelocity = omega * abs(distance)
        velocity = min(maxVelocity, max(-maxVelocity, v))
        lastFrameTime = 0
        startDisplayLink()
    }

    private func settle(at target: CGFloat) {
        stopDisplayLink()
        velocity = 0
        targetProgress = target
        isExpanded = target >= 0.5
        isSheetMounted = target >= 0.5
        if progress != target {
            progress = target
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        // Ask ProMotion displays for their full refresh rate during the short
        // settle. This is a preference, so 60Hz displays and system power or
        // thermal policy still select a supported rate.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        guard !isDragging else {
            stopDisplayLink()
            return
        }
        let now = CACurrentMediaTime()
        if lastFrameTime == 0 {
            lastFrameTime = now
            return
        }
        let dt = min(1.0 / 30.0, max(0.001, now - lastFrameTime))
        lastFrameTime = now

        // Closed-form critically damped step:
        //   x(t) = (x0 + (v0 + w*x0) * t) * e^(-w*t)
        //   v(t) = (v0 - w * (v0 + w*x0) * t) * e^(-w*t)
        let omega = angularFrequency
        let x0 = progress - targetProgress
        let v0 = velocity
        let b = v0 + omega * x0
        let decay = CGFloat(exp(-Double(omega * CGFloat(dt))))
        let newX = (x0 + b * CGFloat(dt)) * decay
        let newV = (v0 - omega * b * CGFloat(dt)) * decay
        let next = min(1, max(0, targetProgress + newX))
        if next != progress {
            progress = next
        }
        velocity = newV

        if abs(next - targetProgress) < 0.0005, abs(newV) < 0.02 {
            settle(at: targetProgress)
        }
    }
}
