import UIKit

/// Animation stays on Core Animation's render server. Scrolling and streaming never
/// rebuild the portrait or advance a per-avatar timer.
final class BloubMotionView: UIView {
    private let stage = CALayer()
    private let head = CALayer()
    private let artwork = CALayer()
    private let gaze = CALayer()
    private let eyes = [CAShapeLayer(), CAShapeLayer()]
    private let highlights = [CAShapeLayer(), CAShapeLayer()]
    private let mouth = CAShapeLayer()
    private let accents = CALayer()
    private var style: BloubStyle?
    private var activity = BloubActivity.idle
    private var enabled = false
    private var running = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        layer.addSublayer(stage)
        stage.bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        for child in [head, accents] {
            child.frame = stage.bounds
            stage.addSublayer(child)
        }
        head.addSublayer(artwork)
        head.addSublayer(gaze)
        gaze.frame = head.bounds
        for (i, eye) in eyes.enumerated() {
            eye.fillColor = BloubStyle.color(0x282038)
            gaze.addSublayer(eye)
            eye.addSublayer(highlights[i])
            highlights[i].fillColor = UIColor.white.cgColor
        }
        mouth.fillColor = BloubStyle.color(0x572438)
        head.addSublayer(mouth)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    func update(style newStyle: BloubStyle, activity next: BloubActivity, enabled: Bool) {
        let changed = style != newStyle
        let previous = activity
        guard changed || next != previous || enabled != self.enabled else { return }
        self.enabled = enabled
        style = newStyle
        activity = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if changed {
            stage.setAffineTransform(CGAffineTransform(scaleX: newStyle.unit, y: newStyle.unit))
            let pad = newStyle.width / newStyle.unit
            artwork.frame = head.bounds.insetBy(dx: -pad, dy: -pad)
            artwork.contents = newStyle.image(face: nil).cgImage
            artwork.contentsScale = newStyle.scale
        }
        for (i, box) in BloubProfile.eyes(newStyle.id, next).enumerated() {
            let eye = eyes[i]
            eye.bounds = box
            eye.position = CGPoint(x: box.midX, y: box.midY)
            eye.path = BloubStyle.eye(box)
            highlights[i].isHidden = box.height <= 3
            let glint = BloubStyle.highlight(box)
            highlights[i].bounds = glint
            highlights[i].position = CGPoint(x: glint.midX, y: glint.midY)
            highlights[i].path = CGPath(ellipseIn: glint, transform: nil)
        }
        mouth.bounds = CGRect(x: 43, y: 63, width: 14, height: 12)
        mouth.position = CGPoint(x: 50, y: 69)
        mouth.path = BloubStyle.mouth(next)
        CATransaction.commit()
        refresh(restart: changed || next != previous, previous: !changed && running ? previous : nil)
    }

    private func refresh(restart: Bool = false, previous: BloubActivity? = nil) {
        let active = enabled && window != nil && style != nil
        guard restart || active != running else { return }
        running = active
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for layer in [head, gaze, mouth, accents, eyes[0], eyes[1]] { layer.removeAllAnimations() }
        accents.sublayers = nil
        guard active, let style else { return }
        let phase = Double(style.id.kind.rawValue * 8 + style.id.variation) * 0.37
        let duration = activity.duration
        if let previous, previous != activity {
            animate(head, "transform.scale", [1, 0.94, 1.035, 1], activity.morph, once: true)
            if activity.blinkIn {
                animate(gaze, "opacity", [1, 0.28, 1], 0.16, once: true)
            }
            if activity == .idle && (previous == .thinking || previous == .play) {
                rays(once: true)
            }
        }

        if activity != .sleep && activity != .wink {
            let blink = 4.6 + phase.truncatingRemainder(dividingBy: 1.2)
            for eye in eyes {
                animate(eye, "transform.scale.y", [1, 1, 0.08, 1, 1], blink,
                        times: [0, 0.70, 0.717, 0.737, 1], offset: phase.truncatingRemainder(dividingBy: 3))
            }
        }
        switch activity {
        case .idle:
            animate(head, "transform.translation.y", [0, -1.6, 0], 3.8, offset: phase)
            animate(gaze, "transform.translation.x", [0, 0, 1.9, 1.9, 0, 0, -1.7, -1.7, 0], 8.4,
                    times: [0, 0.26, 0.29, 0.38, 0.41, 0.73, 0.76, 0.84, 1], offset: phase)
        case .thinking:
            animate(head, "transform.rotation", [0, -0.085, 0], duration)
            animate(gaze, "transform.translation.x", [0, -4, 0], duration)
            for i in 0..<3 {
                let dot = circle(x: 66 + 11 * CGFloat(i), y: 14, r: 4, color: 0xFFCA4B)
                animate(dot, "transform.translation.y", [0, -8, 0, 0, 0], duration / 2, offset: Double(2-i)*0.16)
            }
        case .wink:
            animate(head, "transform.rotation", [0, -0.12, -0.08, 0], duration)
            animate(eyes[1], "transform.scale.y", [3, 1, 1, 1, 3], duration)
            sparkle(at: CGPoint(x: 87, y: 42), size: 10)
        case .wide:
            animate(head, "transform.scale.y", [1, 1.05, 1], duration)
            animate(gaze, "transform.translation.x", [0, -2.6, 2.6, 0], duration)
        case .alert, .exclaim:
            animate(head, "transform.rotation", [0, -0.09, 0.09, -0.04, 0, 0, 0], duration)
            let mark = circle(x: 85, y: 16, r: 13, color: activity == .alert ? 0xE44352 : 0xEB832A)
            let bar = CGMutablePath()
            bar.addRoundedRect(in: CGRect(x: 82.9, y: 7, width: 4.2, height: 11), cornerWidth: 2, cornerHeight: 2)
            bar.addEllipse(in: CGRect(x: 82.9, y: 20, width: 4.2, height: 4.2))
            _ = shape(bar, color: 0xFFFFFF, parent: mark)
            animate(mark, "transform.scale", [1, 1.15, 0.94, 1, 1], duration / 2)
        case .notify:
            let dot = circle(x: 84, y: 15, r: 9, color: 0xF05268)
            dot.strokeColor = style.border.cgColor
            dot.lineWidth = 3
            animate(dot, "transform.scale", [0.8, 1.22, 1, 1, 0.8], duration)
        case .sleep:
            animate(head, "transform.translation.y", [0, 3, 0], duration)
            animate(mouth, "transform.scale", [1, 1.5, 1], duration)
            for i in 0..<2 {
                let bubble = circle(x: 84, y: 33, r: 4, color: 0x9EDBFF)
                let offset = Double(i) * duration / 2
                animate(bubble, "transform.translation.y", [0, -27], duration, offset: offset)
                animate(bubble, "opacity", [0, 1, 0], duration, offset: offset)
                animate(bubble, "transform.scale", [0.4, 1.5], duration, offset: offset)
            }
        case .egg:
            animate(head, "transform.scale.x", [1, 0.84, 1.07, 1], duration)
            animate(head, "transform.scale.y", [1, 1.08, 0.91, 1], duration)
            animate(head, "transform.rotation", [0, -0.17, 0.13, 0], duration)
        case .hexagon:
            let path = CGMutablePath()
            for i in 0..<6 {
                let t = CGFloat(i) * .pi / 3
                let x: CGFloat = 50 + 50 * sin(t)
                let y: CGFloat = 50 - 50 * cos(t)
                let point = CGPoint(x: x, y: y)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            let hexagon = shape(path, color: 0xFFCB55)
            hexagon.strokeColor = hexagon.fillColor
            hexagon.fillColor = nil
            hexagon.lineJoin = .round
            hexagon.lineWidth = 3
            animate(hexagon, "transform.rotation", [0, .pi / 3], duration)
            animate(head, "transform.scale", [1, 0.85, 1], duration)
        case .play:
            animate(mouth, "transform.scale.y", [0.5, 1.1, 0.38, 1.25, 0.5], duration / 2)
            animate(head, "transform.translation.y", [0, -3, 0, -1.5, 0], duration)
        case .orbit, .comet:
            let comet = activity == .comet
            for i in 0..<(comet ? 6 : 3) {
                let a = CGFloat(i) * (comet ? -0.18 : 2 * .pi / 3)
                let radius: CGFloat = comet ? 5 - CGFloat(i) * 0.65 : 4
                _ = circle(x: 50 + 47 * sin(a), y: 50 - 47 * cos(a), r: radius,
                           color: i.isMultiple(of: 2) ? 0xFFCB55 : 0xFFEDB0)
            }
            animate(accents, "transform.rotation", [0, .pi * 2], duration, linear: true)
            animate(gaze, "transform.translation.x", [0, 3, 0, -3, 0], duration)
        case .burst: rays(once: false)
        case .swirl:
            animate(head, "transform.rotation", [0, -0.18, .pi * 2 + 0.13, .pi * 2], duration)
            animate(head, "transform.scale", [1, 0.78, 1], duration)
        }
    }

    private func animate(_ target: CALayer, _ path: String, _ values: [Double], _ duration: Double,
                         times: [NSNumber]? = nil, offset: Double = 0, once: Bool = false, linear: Bool = false) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = times
        let curve = CAMediaTimingFunction(name: linear ? .linear : .easeInEaseOut)
        animation.timingFunctions = Array(repeating: curve, count: values.count - 1)
        animation.duration = duration
        animation.repeatCount = once ? 1 : .infinity
        animation.timeOffset = offset.truncatingRemainder(dividingBy: duration)
        target.add(animation, forKey: path)
    }

    private func shape(_ path: CGPath, color: Int, parent: CALayer? = nil) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.bounds = path.boundingBoxOfPath
        layer.position = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        layer.path = path
        layer.fillColor = BloubStyle.color(color)
        (parent ?? accents).addSublayer(layer)
        return layer
    }

    private func circle(x: CGFloat, y: CGFloat, r: CGFloat, color: Int) -> CAShapeLayer {
        let box = BloubStyle.circleBounds(x: x, y: y, radius: r)
        return shape(CGPath(ellipseIn: box, transform: nil), color: color)
    }

    private func sparkle(at center: CGPoint, size: CGFloat, once: Bool = false) {
        let path = CGMutablePath()
        for i in 0..<8 {
            let t = CGFloat(i) * .pi / 4
            let r = i.isMultiple(of: 2) ? size : size * 0.36
            let point = CGPoint(x: center.x + r * sin(t), y: center.y + r * cos(t))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        let star = shape(path, color: 0xFFCB55)
        star.opacity = 0
        let duration = once ? 0.85 : activity.duration
        animate(star, "opacity", [0, 1, 1, 0], duration, once: once)
        animate(star, "transform.scale", [0.2, 1, 0.5], duration, once: once)
        animate(star, "transform.translation.y", [6, -6], duration, once: once)
    }

    private func rays(once: Bool) {
        sparkle(at: CGPoint(x: 16, y: 23), size: 10, once: once)
        sparkle(at: CGPoint(x: 83, y: 16), size: 11, once: once)
        sparkle(at: CGPoint(x: 86, y: 75), size: 7, once: once)
    }
}
