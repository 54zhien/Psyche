import UIKit

final class BloubMotionView: UIImageView {
    private let engine = BloubEngine()
    private var style: BloubStyle?
    private var activity: BloubActivity = .idle
    private var enabled = false
    private var link: CADisplayLink?
    private var previousTime: Double?
    private var elapsed = 0.0
    private var pending = false

    func update(style: BloubStyle, activity: BloubActivity, enabled: Bool) {
        self.style = style
        if self.activity != activity {
            link?.preferredFramesPerSecond = activity == .idle ? 12 : 30
        }
        self.activity = activity
        self.enabled = enabled
        updateClock()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClock()
    }

    private func updateClock() {
        guard enabled, window != nil else {
            link?.invalidate()
            link = nil
            previousTime = nil
            return
        }
        guard link == nil else { return }
        let clock = CADisplayLink(target: self, selector: #selector(tick(_:)))
        clock.preferredFramesPerSecond = activity == .idle ? 12 : 30
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let style, let window, !isHidden,
              window.bounds.intersects(convert(bounds, to: window)) else {
            previousTime = nil
            return
        }
        guard !pending else { return }
        pending = true
        elapsed += link.timestamp - (previousTime ?? link.timestamp)
        previousTime = link.timestamp
        BloubEngine.queue.async { [weak self, engine, elapsed, activity] in
            let frame = engine.render(style, activity, time: elapsed)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                if self.style == style && self.activity == activity { self.image = frame }
            }
        }
    }
}
