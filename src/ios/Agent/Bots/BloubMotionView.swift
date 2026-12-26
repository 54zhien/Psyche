import UIKit

/// A stable phase survives cell reuse and differs between Bots, even when
/// their views are mounted in the same run loop.
enum BloubMotionSeed {
    static func value(_ identity: String) -> UInt32 {
        identity.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }

    static func unit(_ seed: UInt32) -> Double {
        Double(seed % 10_000) / 10_000
    }
}

private final class BloubVectorSequence: NSObject {
    let poses: [BloubVectorPose]
    init(_ poses: [BloubVectorPose]) { self.poses = poses }
}

/// Geometry is independent of colour, size and display scale. Share it among
/// portraits, including repeated appearances of the same Bot.
@MainActor
private enum BloubSequences {
    private static let cache = NSCache<NSString, BloubVectorSequence>()
    private static var pending: [String: Task<BloubVectorSequence?, Never>] = [:]

    static func supports(_ activity: BloubActivity) -> Bool {
        switch activity {
        case .idle, .thinking, .wink, .wide, .egg, .hexagon, .sleep, .notify, .exclaim: return true
        default: return false
        }
    }

    private static func key(_ style: BloubStyle, _ activity: BloubActivity) -> String {
        "\(style.shape.rawValue):\(style.expression.rawValue):\(activity.rawValue)"
    }

    static func cached(style: BloubStyle, activity: BloubActivity) -> BloubVectorSequence? {
        cache.object(forKey: key(style, activity) as NSString)
    }

    static func load(style: BloubStyle, activity: BloubActivity) async -> BloubVectorSequence? {
        let key = Self.key(style, activity)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let task = pending[key] { return await task.value }
        let task = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<BloubVectorSequence?, Never>) in
                BloubEngine.queue.async {
                    let engine = BloubEngine()
                    // Idle blinks are animated natively. For the other simple
                    // poses, sample geometry once and interpolate the paths.
                    let times: [Double]
                    if activity == .idle {
                        times = [-1]
                    } else if activity == .thinking {
                        times = (0...36).map { 1.5 + Double($0) / 24 }
                    } else {
                        times = (0...36).map { Double($0) / 24 }
                    }
                    let poses = times.compactMap { engine.frame(style, activity, time: $0)?.vectorPose() }
                    continuation.resume(returning: poses.count == times.count ? BloubVectorSequence(poses) : nil)
                }
            }
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result { cache.setObject(result, forKey: key as NSString, cost: result.poses.count * 8_192) }
        return result
    }

    static func configure() {
        cache.countLimit = 96
        cache.totalCostLimit = 32 * 1024 * 1024
    }
}

/// The simple poses run as native path animations. No per-frame JavaScript,
/// image decoding or bitmap allocation is needed while a portrait is visible.
private final class BloubVectorLayer {
    private let canvas = CALayer()
    private let content = CALayer()
    private let border = CAShapeLayer()
    private let body = CAShapeLayer()
    private let eyes = [CAShapeLayer(), CAShapeLayer()]
    private let dots = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private let notchContainer = CALayer()
    private let notchMask = CAShapeLayer()
    private let notch = CAShapeLayer()
    private let notification = CAShapeLayer()
    private let box = CGRect(x: -158, y: -158, width: 316, height: 316)

    var hasMotion: Bool {
        content.animation(forKey: "sway") != nil || body.animation(forKey: "path") != nil
    }

    init(parent: CALayer) {
        canvas.isHidden = true
        canvas.bounds = box
        content.bounds = box
        content.position = .zero
        canvas.addSublayer(content)
        parent.addSublayer(canvas)
        for layer in [border, body] + eyes + dots {
            layer.bounds = box
            layer.position = .zero
            content.addSublayer(layer)
        }
        // Keep the notch clipped to the silhouette, as in the upstream drawing.
        content.insertSublayer(notchContainer, above: eyes.last)
        notchContainer.bounds = box
        notchContainer.position = .zero
        notchMask.bounds = box
        notchMask.position = .zero
        notchContainer.mask = notchMask
        notch.bounds = box
        notch.position = .zero
        notchContainer.addSublayer(notch)
        notification.bounds = box
        notification.position = .zero
        content.addSublayer(notification)
    }

    func layout(in bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.position = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.setAffineTransform(CGAffineTransform(scaleX: bounds.width / 316, y: bounds.height / 316))
        CATransaction.commit()
    }

    func hide() { canvas.isHidden = true; content.removeAllAnimations()
        for layer in [border, body, notch, notchMask, notification] + eyes + dots { layer.removeAllAnimations() }
    }

    private func animate(_ layer: CAShapeLayer, key: String, values: [Any], duration: Double,
                         offset: Double, reverse: Bool = false) {
        guard values.count > 1 else { return }
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.autoreverses = reverse
        animation.calculationMode = .linear
        animation.timeOffset = offset
        layer.add(animation, forKey: key)
    }

    func show(_ sequence: BloubVectorSequence, style: BloubStyle, activity: BloubActivity,
              thinkingPose: Bool, seed: UInt32) {
        guard let first = sequence.poses.first else { return }
        let wasVisible = !canvas.isHidden && body.path != nil
        hide()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.isHidden = false
        for layer in [body, border, notch, notchMask, notification] + eyes + dots {
            layer.contentsScale = max(1, style.scale)
        }
        body.fillColor = style.ink.cgColor
        border.fillColor = UIColor.clear.cgColor
        border.strokeColor = style.border.cgColor
        border.lineWidth = style.size > 0 ? 2 * style.width * 316 / style.size : 0
        for eye in eyes { eye.fillColor = style.paper.cgColor }
        for dot in dots { dot.fillColor = style.particleInk.cgColor }
        notch.fillColor = style.paper.cgColor
        notch.path = first.notch
        notchMask.path = first.body
        notchContainer.isHidden = first.notch == nil
        notification.fillColor = BloubStyle.color("#2496E8").cgColor
        notification.path = first.notification
        notification.isHidden = first.notification == nil
        body.path = first.body
        border.path = first.body
        body.opacity = Float(first.bodyAlpha)
        border.opacity = Float(first.bodyAlpha)
        for (i, eye) in eyes.enumerated() {
            eye.path = first.eyes.indices.contains(i) ? first.eyes[i].open : nil
            eye.opacity = first.eyes.indices.contains(i) ? Float(first.eyes[i].alpha * first.bodyAlpha) : 0
        }
        for (i, dot) in dots.enumerated() {
            dot.path = first.dots.indices.contains(i) ? first.dots[i].path : nil
            dot.opacity = first.dots.indices.contains(i) ? Float(first.dots[i].alpha) : 0
        }
        CATransaction.commit()
        if wasVisible {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.16
            canvas.add(transition, forKey: "poseChange")
        }

        let phase = BloubMotionSeed.unit(seed)
        if activity == .idle {
            // Each portrait has its own blink period, including a second blink
            // for some Bots. Core Animation handles the whole cycle.
            let period = 4.2 + phase * 3.1
            for (i, eye) in eyes.enumerated() where first.eyes.indices.contains(i) {
                let pose = first.eyes[i]
                let blink = period * 0.36
                let points: [(Double, CGPath)] = seed & 1 == 0
                    ? [(0, pose.open), (blink - 0.08, pose.open), (blink, pose.closed),
                       (blink + 0.11, pose.open), (period, pose.open)]
                    : [(0, pose.open), (blink - 0.08, pose.open), (blink, pose.closed),
                       (blink + 0.11, pose.open), (blink + 0.21, pose.closed),
                       (blink + 0.32, pose.open), (period, pose.open)]
                let blinkAnimation = CAKeyframeAnimation(keyPath: "path")
                blinkAnimation.values = points.map { $0.1 }
                blinkAnimation.keyTimes = points.map { NSNumber(value: $0.0 / period) }
                blinkAnimation.duration = period
                blinkAnimation.repeatCount = .infinity
                blinkAnimation.timeOffset = phase * period
                eye.add(blinkAnimation, forKey: "blink")
            }
            let sway = CAKeyframeAnimation(keyPath: "transform")
            let movement = thinkingPose ? 4.0 : 0.8
            sway.values = [0.0, 1.0, 0.0, -1.0, 0.0].map { x -> NSValue in
                var t = CATransform3DMakeTranslation(CGFloat(x * movement), CGFloat(x * movement * 0.55), 0)
                t = CATransform3DRotate(t, CGFloat(x * (thinkingPose ? 0.028 : 0.008)), 0, 0, 1)
                t = CATransform3DScale(t, CGFloat(1 + x * 0.003), CGFloat(1 - x * 0.003), 1)
                return NSValue(caTransform3D: t)
            }
            sway.duration = 4.1 + phase * 3.3
            sway.repeatCount = .infinity
            sway.calculationMode = .cubic
            sway.timeOffset = phase * sway.duration
            content.add(sway, forKey: "sway")
            if thinkingPose {
                // Move the eyes together within the original silhouette. The
                // body never switches poses, including at the loop boundary.
                let glance = CAKeyframeAnimation(keyPath: "transform.translation")
                let offsets: [(CGFloat, CGFloat)] = [
                    (0, 0), (0, 0), (-7, -3), (-7, -3),
                    (5, -5), (5, -5), (0, 0), (0, 0)
                ]
                glance.values = offsets.map { NSValue(cgSize: CGSize(width: $0.0, height: $0.1)) }
                glance.keyTimes = [0, 0.15, 0.24, 0.43, 0.55, 0.72, 0.84, 1]
                glance.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 7)
                glance.duration = 3.8 + phase * 1.8
                glance.repeatCount = .infinity
                glance.timeOffset = phase * glance.duration
                for eye in eyes { eye.add(glance, forKey: "thinkingGlance") }
            }
            return
        }
        guard sequence.poses.count > 1 else { return }
        let duration = Double(sequence.poses.count - 1) / 24
        let offset = phase * duration * (activity == .thinking ? 1 : 2)
        let reverse = activity != .thinking
        let bodyPaths = sequence.poses.map { $0.body }
        let bodyAlpha = sequence.poses.map { NSNumber(value: Double($0.bodyAlpha)) }
        for layer in [border, body] {
            animate(layer, key: "path", values: bodyPaths, duration: duration, offset: offset, reverse: reverse)
            animate(layer, key: "opacity", values: bodyAlpha, duration: duration, offset: offset, reverse: reverse)
        }
        animate(notchMask, key: "path", values: bodyPaths, duration: duration, offset: offset, reverse: reverse)
        for (layer, paths) in [(notch, sequence.poses.map { $0.notch }),
                               (notification, sequence.poses.map { $0.notification })] {
            if paths.allSatisfy({ $0 != nil }) {
                animate(layer, key: "path", values: paths.compactMap { $0 }, duration: duration,
                        offset: offset, reverse: reverse)
            }
        }
        for (i, layer) in eyes.enumerated() {
            let fallback = first.eyes.first?.open
            let paths = sequence.poses.map { $0.eyes.indices.contains(i) ? $0.eyes[i].open : fallback }
            if paths.allSatisfy({ $0 != nil }) {
                animate(layer, key: "path", values: paths.compactMap { $0 }, duration: duration,
                        offset: offset, reverse: reverse)
            }
            let alpha = sequence.poses.map { pose in
                NSNumber(value: Double(pose.eyes.indices.contains(i) ? pose.eyes[i].alpha * pose.bodyAlpha : 0))
            }
            animate(layer, key: "opacity", values: alpha, duration: duration, offset: offset, reverse: reverse)
        }
        for (i, layer) in dots.enumerated() {
            let fallback = first.dots.first?.path
            let paths = sequence.poses.map { $0.dots.indices.contains(i) ? $0.dots[i].path : fallback }
            if paths.allSatisfy({ $0 != nil }) {
                animate(layer, key: "path", values: paths.compactMap { $0 }, duration: duration,
                        offset: offset, reverse: reverse)
            }
            let alpha = sequence.poses.map { pose in
                NSNumber(value: Double(pose.dots.indices.contains(i) ? pose.dots[i].alpha : 0))
            }
            animate(layer, key: "opacity", values: alpha, duration: duration, offset: offset, reverse: reverse)
        }
    }
}

/// Paths are interpolated at display time. Reuse the layers across frames
/// so no image allocations or JavaScript calls are needed during playback.
@MainActor
private final class OlympusLayer {
    private let canvas = CALayer()
    private let artwork = CALayer()
    private var layers: [CAShapeLayer] = []
    private var cutoutSlots: [Int] = []
    private let motion: OlympusMotion
    private let style: BloubStyle
    private let activity: BloubActivity
    private let idleOffset: Double?
    private let start: Double
    private let still: Bool
    private(set) var lastTime: Double

    // Only retain the visible paths of a departing pose, never its player.
    // Each drawing expires on its own deadline, even if new events interrupt
    // the blend. The view has just one live clip and no queue of stale states.
    private struct Departure {
        let start: Double
        let artwork: CALayer
        let opacity: Float
        let dots: [(layer: CAShapeLayer, x: CGFloat)]
    }
    private var departures: [Departure] = []
    private var fadeStart: Double?
    private var gatherStart: Double?

    var needsFrames: Bool { !still || fadeStart != nil || gatherStart != nil || !departures.isEmpty }

    init(parent: CALayer, motion: OlympusMotion, style: BloubStyle, identity: String,
         activity: BloubActivity, start: Double, still: Bool, replacing previous: OlympusLayer?) {
        self.motion = motion
        self.style = style
        self.activity = activity
        self.start = start
        self.still = still
        lastTime = start
        // Overlays and their cutouts share the same phase. Editor portraits
        // and all work states always enter at the beginning of the clip.
        idleOffset = activity == .idle && !identity.isEmpty
            ? BloubMotionSeed.unit(BloubMotionSeed.value(identity)) * 36 : nil
        canvas.bounds = CGRect(x: -158, y: -158, width: 316, height: 316)
        artwork.bounds = canvas.bounds
        if let previous, previous.style == style || (identity.isEmpty && previous.style.shape != style.shape) {
            departures = previous.departures
            gatherStart = previous.gatherStart
            fadeStart = previous.fadeStart
            if previous.artwork.opacity > 0 {
                let dots = previous.visibleDots
                departures.append(Departure(start: lastTime, artwork: previous.artwork,
                                             opacity: previous.artwork.opacity, dots: dots))
                if !dots.isEmpty { gatherStart = lastTime }
                fadeStart = lastTime
            }
            for drawing in departures { canvas.addSublayer(drawing.artwork) }
        }
        previous?.remove()
        canvas.addSublayer(artwork)
        parent.addSublayer(canvas)
        layout(in: parent.bounds)
    }

    func remove() { canvas.removeFromSuperlayer() }

    /// The entrance timing differs by character. Inspect the displayed
    /// silhouette only at handoff, including its matching outline layers.
    private var visibleDots: [(layer: CAShapeLayer, x: CGFloat)] {
        guard activity == .thinking else { return [] }
        var dots: [(CAShapeLayer, CGFloat)] = []
        var fills = 0
        for layer in layers where !layer.isHidden && layer.opacity > 0 {
            guard let bounds = layer.path?.boundingBoxOfPath,
                  bounds.width <= 52, bounds.height <= 52 else { return [] }
            if layer.fillColor != nil { fills += 1 }
            dots.append((layer, bounds.midX))
        }
        return fills == 3 ? dots : []
    }

    func layout(in bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.position = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.setAffineTransform(CGAffineTransform(scaleX: bounds.width / 316, y: bounds.height / 316))
        CATransaction.commit()
    }

    func display(at localTime: Double) {
        lastTime = max(lastTime, localTime)
        let elapsed = idleOffset.map { lastTime + $0 } ?? (lastTime - start)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if fadeStart != nil || gatherStart != nil || !departures.isEmpty { blend(at: lastTime) }
        if still && !layers.isEmpty { return }
        let parts = motion.parts(elapsed: still ? nil : elapsed)
        // The satellite crosses behind the planet and back in front. Rebuild
        // the mask groups only when the drawing order changes.
        let slots = parts.indices.filter { parts[$0].paint == .cutout }
        if slots != cutoutSlots {
            artwork.sublayers = nil
            layers.removeAll(keepingCapacity: true)
            cutoutSlots = slots
        }
        while layers.count < parts.count {
            let layer = CAShapeLayer()
            layer.bounds = canvas.bounds
            layer.position = .zero
            layer.contentsScale = style.scale
            layer.lineCap = .round
            layer.lineJoin = .round
            if parts[layers.count].paint == .cutout {
                // Mask only what has already been drawn. Later strokes,
                // eyes and the surrounding view remain untouched.
                let group = CALayer()
                group.bounds = canvas.bounds
                for child in artwork.sublayers ?? [] { group.addSublayer(child) }
                layer.fillRule = .evenOdd
                group.mask = layer
                artwork.addSublayer(group)
            } else {
                artwork.addSublayer(layer)
            }
            layers.append(layer)
        }
        for (index, layer) in layers.enumerated() {
            guard index < parts.count else { layer.isHidden = true; continue }
            let part = parts[index]
            layer.isHidden = false
            if part.paint == .cutout {
                let mask = CGMutablePath()
                mask.addRect(canvas.bounds)
                let hole = part.width > 0
                    ? part.path.copy(strokingWithWidth: part.width, lineCap: .round, lineJoin: .round, miterLimit: 10)
                    : part.path
                mask.addPath(hole)
                layer.path = mask
                // As Atlas dissolves into the thinking dots, fade the hole
                // together with the ring instead of dimming the whole group.
                layer.backgroundColor = part.alpha < 1 ? part.color.copy(alpha: 1 - part.alpha) : nil
                continue
            }
            layer.path = part.path
            layer.opacity = Float(part.alpha)
            layer.fillColor = part.width == 0 ? part.color : nil
            layer.strokeColor = part.width > 0 ? part.color : nil
            layer.lineWidth = part.width
        }
    }

    private func blend(at time: Double) {
        func ease(_ elapsed: Double, _ a: Double, _ b: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, (elapsed - a) / (b - a))))
            return t * t * (3 - 2 * t)
        }
        departures.removeAll { drawing in
            let elapsed = time - drawing.start
            let merging = !drawing.dots.isEmpty
            if elapsed >= (merging ? 0.17 : 0.14) {
                drawing.artwork.removeFromSuperlayer()
                return true
            }
            if merging {
                let gather = ease(elapsed, 0, 0.14)
                for dot in drawing.dots { dot.layer.position.x = -dot.x * gather }
                let swell = 1 + 0.38 * gather
                drawing.artwork.setAffineTransform(CGAffineTransform(scaleX: swell, y: swell))
            }
            let fade = merging ? ease(elapsed, 0.105, 0.17) : ease(elapsed, 0.055, 0.14)
            drawing.artwork.opacity = drawing.opacity * Float(1 - fade)
            return false
        }
        if let fadeStart {
            let elapsed = time - fadeStart
            let fade = gatherStart == fadeStart ? ease(elapsed, 0.078, 0.15) : ease(elapsed, 0, 0.105)
            artwork.opacity = Float(fade)
            if fade >= 1 { self.fadeStart = nil }
        }
        if let gatherStart {
            // A new tool arriving mid-gather inherits the same expansion.
            let elapsed = time - gatherStart
            let size = 0.18 + 0.85 * ease(elapsed, 0.073, 0.26) - 0.03 * ease(elapsed, 0.26, 0.34)
            artwork.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
            if elapsed >= 0.34 { self.gatherStart = nil }
        }
    }
}

/// Share one clock across Olympus paths and legacy gradient poses.
/// Offscreen views skip drawing, and inactive scenes release the clock.
@MainActor
private final class BloubFrameClock: NSObject {
    static let shared = BloubFrameClock()
    private let views = NSHashTable<BloubMotionView>.weakObjects()
    private var link: CADisplayLink?

    func add(_ view: BloubMotionView) {
        views.add(view)
        guard link == nil else { return }
        let clock = CADisplayLink(target: self, selector: #selector(tick(_:)))
        clock.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    func remove(_ view: BloubMotionView) {
        views.remove(view)
        if views.allObjects.isEmpty { link?.invalidate(); link = nil }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let visibleViews = views.allObjects
        guard !visibleViews.isEmpty else { link.invalidate(); self.link = nil; return }
        for view in visibleViews { view.renderFrame(at: link.targetTimestamp) }
    }
}

@MainActor
final class BloubMotionView: UIView {
    private let engine = BloubEngine()
    private let raster = UIImageView()
    private var vector: BloubVectorLayer?
    private var olympus: OlympusLayer?
    private var phaseStart: Double?
    private var style: BloubStyle?
    private var activity: BloubActivity = .idle
    private var thinkingPose = false
    private var still = false
    private var identity = ""
    private var enabled = false
    private var generation = 0
    private var needsRefresh = true
    private var pending = false
    private var started: Double?
    private var lastRaster: Double = -Double.infinity
    private var usesClock = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        raster.contentMode = .scaleToFill
        raster.isHidden = true
        addSubview(raster)
        BloubSequences.configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(style: BloubStyle, activity: BloubActivity, identity: String, thinkingPose: Bool,
                enabled: Bool, still: Bool) {
        let restart = self.identity != identity || self.activity != activity || self.style?.shape != style.shape
            || self.still != still
        let changed = restart || self.style != style || self.thinkingPose != thinkingPose
        if restart { phaseStart = nil }
        // A recycled row must never display the previous Bot during a cache miss.
        if self.style != nil, self.identity != identity {
            vector?.hide()
            olympus?.remove()
            olympus = nil
            raster.image = nil
            raster.isHidden = true
        }
        self.style = style
        self.activity = activity
        self.identity = identity
        self.thinkingPose = thinkingPose
        self.still = still
        let enabledChanged = self.enabled != enabled
        self.enabled = enabled
        if enabledChanged { setPlayback(enabled: enabled) }
        // UIKit may discard animations during a long suspension. Reinstall
        // them only when missing, keeping the existing paths visible.
        if changed || (enabledChanged && enabled && !needsRefresh && needsLegacyPlayback) {
            needsRefresh = true
            refresh()
        }
        if enabledChanged, usesClock {
            if enabled, window != nil { BloubFrameClock.shared.add(self) }
            else { BloubFrameClock.shared.remove(self) }
        }
    }

    private var needsLegacyPlayback: Bool { olympus == nil && !usesClock && vector?.hasMotion != true }

    override func layoutSubviews() {
        super.layoutSubviews()
        raster.frame = bounds
        vector?.layout(in: bounds)
        olympus?.layout(in: bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            generation &+= 1
            BloubFrameClock.shared.remove(self)
        } else {
            setPlayback(enabled: enabled)
            if needsRefresh || (enabled && needsLegacyPlayback) { refresh() }
            else if usesClock, enabled { BloubFrameClock.shared.add(self) }
        }
    }

    /// Keep the last rendered portrait attached while the scene is inactive.
    /// Pausing the layer preserves the animation phase across foregrounding.
    private func setPlayback(enabled: Bool) {
        if enabled {
            guard layer.speed == 0 else { return }
            let pausedTime = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
        } else {
            guard layer.speed != 0 else { return }
            let pausedTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = pausedTime
        }
    }

    private func refresh() {
        generation &+= 1
        let request = generation
        started = nil
        lastRaster = -Double.infinity
        guard window != nil, let style else { return }
        let activity = activity
        if style.shape.olympusShape != nil {
            if let motion = OlympusMotion(style, activity, cachedOnly: true) {
                show(motion, style: style)
                return
            }
            // Continue ticking the previous pose while decoding. Only the
            // latest request may take over, including after a row is reused.
            if olympus == nil { stopClock() }
            BloubEngine.queue.async { [weak self] in
                let motion = OlympusMotion(style, activity)
                DispatchQueue.main.async {
                    guard let self, self.generation == request, self.window != nil else { return }
                    guard let motion else {
                        assertionFailure("Missing Olympus animation for \(style.shape).\(activity)")
                        return
                    }
                    self.show(motion, style: style)
                }
            }
            return
        }
        stopClock()
        olympus?.remove()
        olympus = nil
        if !BloubSequences.supports(activity) {
            usesClock = true
            if enabled { BloubFrameClock.shared.add(self) }
            return
        }
        if let sequence = BloubSequences.cached(style: style, activity: activity) {
            show(sequence, style: style, activity: activity)
            return
        }
        Task { @MainActor [weak self] in
            let sequence = await BloubSequences.load(style: style, activity: activity)
            guard let self, self.generation == request, self.window != nil else { return }
            guard let sequence else {
                self.usesClock = true
                if self.enabled { BloubFrameClock.shared.add(self) }
                return
            }
            self.show(sequence, style: style, activity: activity)
        }
    }

    private func stopClock() {
        usesClock = false
        BloubFrameClock.shared.remove(self)
    }

    private func show(_ motion: OlympusMotion, style: BloubStyle) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        vector?.hide()
        raster.isHidden = true
        raster.image = nil
        // A display link may already have drawn the upcoming refresh.
        // Start the next clip on that same timeline, at its first frame.
        let localTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        let now = max(localTime, olympus?.lastTime ?? localTime)
        let start = phaseStart ?? now
        phaseStart = start
        let player = OlympusLayer(parent: layer, motion: motion, style: style, identity: identity,
                                  activity: activity, start: start, still: still, replacing: olympus)
        player.display(at: now)
        olympus = player
        needsRefresh = false
        usesClock = player.needsFrames
        if usesClock && enabled { BloubFrameClock.shared.add(self) }
        else { BloubFrameClock.shared.remove(self) }
    }

    private func show(_ sequence: BloubVectorSequence, style: BloubStyle, activity: BloubActivity) {
        if vector == nil { vector = BloubVectorLayer(parent: layer) }
        vector?.layout(in: bounds)
        vector?.show(sequence, style: style, activity: activity, thinkingPose: thinkingPose,
                    seed: BloubMotionSeed.value(identity))
        raster.isHidden = true
        needsRefresh = false
    }

    fileprivate func renderFrame(at time: Double) {
        guard usesClock, let style, let window, !isHidden,
              window.bounds.intersects(convert(bounds, to: window)) else {
            started = nil
            return
        }
        let localTime = layer.convertTime(time, from: nil)
        if let olympus {
            olympus.display(at: localTime)
            if !olympus.needsFrames { stopClock() }
            return
        }
        // Complex legacy raster poses are limited to 60 samples per second.
        guard !pending, time - lastRaster >= 1.0 / 60.0 - 0.001 else { return }
        lastRaster = time
        if started == nil { started = localTime }
        let elapsed = max(0, localTime - (started ?? localTime)) + BloubMotionSeed.unit(BloubMotionSeed.value(identity)) * 12
        let activity = activity
        let request = generation
        pending = true
        BloubEngine.queue.async { [weak self, engine] in
            let frame = engine.render(style, activity, time: elapsed)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending = false
                if self.generation == request, self.usesClock {
                    self.raster.image = frame
                    self.needsRefresh = false
                    if self.raster.isHidden {
                        self.vector?.hide()
                        self.raster.isHidden = false
                    }
                }
            }
        }
    }
}
