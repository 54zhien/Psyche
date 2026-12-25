import Foundation

@main
struct ThinkingFlowChecks {
    static func main() {
        let factors = (0..<512).map { ThinkingFlow.multiplier(index: $0) }
        let slow = factors.min()!
        let fast = factors.max()!
        for count in 2...6 {
            for width in [180.0, 320.0, 768.0] {
                var previous = 0.0
                var previousRate = 0.0
                for stop in 0..<count {
                    let rank = Double(stop) / Double(count - 1)
                    let exposed = max(68, 15 + (width - 30) * rank)
                    let target = ThinkingFlow.speed(rank: rank, visibleWidth: exposed)
                    precondition(target * slow > previous * fast)
                    precondition(target / exposed * slow > previousRate * fast)
                    let low = ThinkingFlow(now: 0, speed: previous)
                    let high = ThinkingFlow(now: 0, speed: width)
                    let up = ThinkingFlow(now: 1, speed: target, previous: low)
                    let down = ThinkingFlow(now: 1, speed: target, previous: high)
                    for curve in [up, down] {
                        let settled = curve.sample(at: 4)
                        precondition(abs(settled.speed - target) < 1e-8)
                        precondition(abs(curve.sample(at: 5).distance - settled.distance - target) < 1e-8)
                    }
                    for frame in 1...30 {
                        let t = 1 + Double(frame) / 120
                        precondition(up.sample(at: t).speed >= up.sample(at: t - 1.0 / 120).speed)
                        precondition(down.sample(at: t).speed <= down.sample(at: t - 1.0 / 120).speed)
                    }
                    let reversal = ThinkingFlow(now: 1.05, speed: previous, previous: up)
                    precondition(reversal.sample(at: 1.05) == up.sample(at: 1.05))
                    previous = target
                    previousRate = target / exposed
                }
            }
        }
        print("Thinking particles accelerate across every stop and settle independently of direction")
    }
}
