//
//  SideThreadPager.swift
//  Psyche - side-thread floating panel
//
//  Horizontal pager physics for the side-thread carousel. A main-runloop
//  CADisplayLink integrates a damped spring from the live on-screen position
//  with the finger's release velocity, so a new drag can grab and redirect
//  the track mid-settle instead of waiting for the previous animation.
//

import Combine
import Foundation
import QuartzCore

enum SideThreadPagerRubberBand {
    /// Soft resistance past `lower...upper`, in page units. Matches the
    /// standard rubber-band curve: the further past the edge, the less the
    /// track follows the finger, and it never runs away to infinity.
    static func apply(
        _ value: CGFloat,
        lower: CGFloat,
        upper: CGFloat,
        dimension: CGFloat = 1.0,
        constant: CGFloat = 0.55
    ) -> CGFloat {
        if value < lower {
            return lower - rubber(lower - value, dimension: dimension, constant: constant)
        }
        if value > upper {
            return upper + rubber(value - upper, dimension: dimension, constant: constant)
        }
        return value
    }

    private static func rubber(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat) -> CGFloat {
        let d = max(dimension, 0.0001)
        return (overshoot * d * constant) / (d + constant * abs(overshoot))
    }
}

/// Main-thread-only pager animator. `position` is measured in pages relative
/// to the first thread (0 = first page centered).
final class SideThreadPagerAnimator: ObservableObject {
    @Published private(set) var position: CGFloat = 0

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var targetPosition: CGFloat = 0
    /// Pages per second.
    private var velocity: CGFloat = 0
    private var springResponse: CGFloat = 0.30
    private var springDamping: CGFloat = 1.0
    private var isSpringActive = false

    deinit {
        displayLink?.invalidate()
    }

    func isMoving(toward target: CGFloat) -> Bool {
        isSpringActive && abs(targetPosition - target) < 0.0005
    }

    /// Finger-driven tracking: no animation, starts from whatever is currently
    /// on screen (including an interrupted spring).
    func setInteractivePosition(_ value: CGFloat) {
        stop()
        if position != value {
            position = value
        }
    }

    /// Jump without animation (panel hidden, context change, Reduce Motion).
    func snap(to value: CGFloat) {
        stop()
        if position != value {
            position = value
        }
    }

    /// Settle on `target`, carrying release velocity forward. Damping stays
    /// critically damped (1.0) unless the gesture carried momentum, matching
    /// the system feel of a flicked page; edge snaps stay critically damped so
    /// the track never springs past the rubber-banded boundary.
    func spring(
        to target: CGFloat,
        initialVelocity: CGFloat,
        bouncy: Bool = false
    ) {
        stop()
        let distance = target - position
        if abs(distance) < 0.0005 && abs(initialVelocity) < 0.02 {
            if position != target {
                position = target
            }
            return
        }
        let hasMomentum = bouncy && abs(initialVelocity) > 0.25
        springResponse = hasMomentum ? 0.34 : 0.30
        springDamping = hasMomentum ? 0.82 : 1.0
        targetPosition = target
        velocity = initialVelocity
        isSpringActive = true
        lastTimestamp = 0

        let targetProxy = SideThreadPagerDisplayLinkTarget(animator: self)
        let link = CADisplayLink(target: targetProxy, selector: #selector(SideThreadPagerDisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
        isSpringActive = false
        velocity = 0
    }

    fileprivate func handleDisplayLink(_ link: CADisplayLink) {
        guard isSpringActive else {
            stop()
            return
        }
        let now = link.timestamp
        guard lastTimestamp != 0 else {
            lastTimestamp = now
            return
        }
        var dt = CGFloat(now - lastTimestamp)
        lastTimestamp = now
        guard dt > 0 else { return }
        dt = min(dt, 1.0 / 30.0)

        // Integrate the whole frame locally and assign `position` once, so
        // `@Published` fires a single time per frame instead of once per
        // sub-step (up to eight SwiftUI invalidations per frame).
        let omega = 2 * CGFloat.pi / max(springResponse, 0.1)
        let stiffness = omega * omega
        let damping = 2 * springDamping * omega
        var newPosition = position
        var newVelocity = velocity
        let maxStep = 1.0 / 240.0
        var remaining = dt
        while remaining > 0 {
            let step = min(remaining, maxStep)
            let displacement = newPosition - targetPosition
            // Semi-implicit Euler in small fixed sub-steps.
            newVelocity += (-stiffness * displacement - damping * newVelocity) * step
            newPosition += newVelocity * step
            remaining -= step
        }
        velocity = newVelocity
        if newPosition != position {
            position = newPosition
        }

        if abs(velocity) < 0.015 && abs(position - targetPosition) < 0.001 {
            let finalPosition = targetPosition
            stop()
            if position != finalPosition {
                position = finalPosition
            }
        }
    }
}

/// Non-isolated display-link target so the animator is not retained by the
/// runloop and `@objc` selector dispatch stays straightforward.
private final class SideThreadPagerDisplayLinkTarget: NSObject {
    weak var animator: SideThreadPagerAnimator?

    init(animator: SideThreadPagerAnimator) {
        self.animator = animator
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let animator else {
            link.invalidate()
            return
        }
        animator.handleDisplayLink(link)
    }
}
