import Foundation

/// Movement is in points, but the eye also follows the time it takes a spark
/// to cross the exposed rail. Both rates must increase when the rail grows.
struct ThinkingFlow {
    static let transition: Double = 0.12

    static func speed(rank: Double, visibleWidth: Double) -> Double {
        max(1, visibleWidth) * (0.32 + 0.40 * min(1, max(0, rank)))
    }

    // Keep depth variation narrow enough that even the slowest new sparks
    // beat the fastest at the previous stop on a six-tier control.
    static func multiplier(index: Int) -> Double {
        0.96 + 0.08 * (Double((index * 37) % 101) / 100)
    }

    private let start: Double
    private let origin: Double
    private let initial: Double
    let target: Double

    init(now: Double, speed: Double, previous: ThinkingFlow? = nil) {
        let sample = previous?.sample(at: now)
        start = now
        origin = sample?.distance ?? 0
        initial = sample?.speed ?? speed
        target = speed
    }

    func sample(at time: Double) -> (speed: Double, distance: Double) {
        let t = max(0, time - start)
        let u = min(1, t / Self.transition)
        // Smoothstep and its integral. After 120 ms there is no residual
        // drag direction in the speed, including when reversing mid-drag.
        let delta = target - initial
        let v = initial + delta * u * u * (3 - 2 * u)
        let tween = Self.transition * (initial * u + delta * u * u * u * (1 - 0.5 * u))
        return (v, origin + tween + target * max(0, t - Self.transition))
    }
}
