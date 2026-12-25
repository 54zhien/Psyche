//
//  HomeDockSurfaces.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI
import UIKit

/// A screen-sized background. Only Core Animation moves the light, so the
/// roster, search field and settings controls don't update on animation frames.
struct PsycheGoldBackdrop: UIViewRepresentable {
    enum Page { case home, settings }
    let page: Page
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GoldView { GoldView(frame: .zero) }

    func updateUIView(_ view: GoldView, context: Context) {
        view.configure(dark: scheme == .dark, settings: page == .settings,
                       moving: !reduceMotion, active: scene == .active)
    }

    final class GoldView: UIView {
        private struct Glow {
            let start: CGPoint
            let end: CGPoint
            let size: CGSize
            let period: Double
            let strength: Float
            let light = CAGradientLayer()
        }

        // Keep the brighter centers near the margins and the middle quiet.
        private let glows = [
            Glow(start: CGPoint(x: 0.04, y: 0.25), end: CGPoint(x: 0.28, y: 0.46),
                 size: CGSize(width: 1.06, height: 0.68), period: 23, strength: 1),
            Glow(start: CGPoint(x: 0.95, y: 0.61), end: CGPoint(x: 0.76, y: 0.29),
                 size: CGSize(width: 1.13, height: 0.73), period: 31, strength: 0.89),
            Glow(start: CGPoint(x: 0.32, y: 0.87), end: CGPoint(x: 0.06, y: 0.66),
                 size: CGSize(width: 1.12, height: 0.49), period: 27, strength: 0.64)
        ]
        private var palette: (dark: Bool, settings: Bool)?
        private var moving = true
        private var laidOutSize = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            clipsToBounds = true
            for glow in glows {
                let light = glow.light
                light.type = .radial
                light.startPoint = CGPoint(x: 0.5, y: 0.5)
                light.endPoint = CGPoint(x: 1, y: 1)
                light.locations = [0, 0.19, 0.43, 0.67, 0.86, 1]
                layer.addSublayer(light)
            }
        }

        required init?(coder: NSCoder) { nil }

        private func applyPalette(dark: Bool, settings: Bool) {
            palette = (dark, settings)
            backgroundColor = PsycheUIColors.bgCanvas.resolvedColor(
                with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            )
            let center = dark ? UIColor(red: 1, green: 0.83, blue: 0.52, alpha: 1)
                              : UIColor(red: 1, green: 0.79, blue: 0.32, alpha: 1)
            let amber = UIColor(red: 1, green: 0.64, blue: 0.14, alpha: 1)
            let peak: Float = (dark ? 0.23 : 0.33) * (settings ? 0.82 : 1)
            let colors = [center.cgColor, center.withAlphaComponent(0.92).cgColor,
                          amber.withAlphaComponent(0.65).cgColor, amber.withAlphaComponent(0.26).cgColor,
                          amber.withAlphaComponent(0.055).cgColor, amber.withAlphaComponent(0).cgColor]
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for glow in glows {
                glow.light.colors = colors
                glow.light.opacity = peak * glow.strength
            }
            CATransaction.commit()
        }

        func configure(dark: Bool, settings: Bool, moving: Bool, active: Bool) {
            if palette?.dark != dark || palette?.settings != settings {
                applyPalette(dark: dark, settings: settings)
            }
            if self.moving != moving {
                self.moving = moving
                laidOutSize = .zero
                setNeedsLayout()
            }
            if !active, layer.speed != 0 {
                let elapsed = layer.convertTime(CACurrentMediaTime(), from: nil)
                layer.speed = 0
                layer.timeOffset = elapsed
            } else if active, layer.speed == 0 {
                let elapsed = layer.timeOffset
                layer.speed = 1
                layer.timeOffset = 0
                layer.beginTime = 0
                layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - elapsed
                setNeedsLayout()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty, window != nil else { return }
            guard laidOutSize != bounds.size || (moving && glows[0].light.animation(forKey: "drift") == nil) else { return }
            laidOutSize = bounds.size
            let w = bounds.width, h = bounds.height
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for glow in glows {
                let light = glow.light
                let start = CGPoint(x: w * glow.start.x, y: h * glow.start.y)
                let end = CGPoint(x: w * glow.end.x, y: h * glow.end.y)
                light.removeAllAnimations()
                light.bounds = CGRect(x: 0, y: 0, width: w * glow.size.width, height: h * glow.size.height)
                light.position = start
                guard moving else { continue }

                // Closed, tangent-continuous paths, each with a different
                // period. The overlapping falloffs change shape as they pass.
                let path = UIBezierPath()
                path.move(to: start)
                let dx = (end.y - start.y) * 0.29, dy = (start.x - end.x) * 0.46
                path.addCurve(to: end, controlPoint1: CGPoint(x: start.x + dx, y: start.y + dy),
                              controlPoint2: CGPoint(x: end.x + dx, y: end.y + dy))
                path.addCurve(to: start, controlPoint1: CGPoint(x: end.x - dx, y: end.y - dy),
                              controlPoint2: CGPoint(x: start.x - dx, y: start.y - dy))
                let drift = CAKeyframeAnimation(keyPath: "position")
                drift.path = path.cgPath
                drift.calculationMode = .paced
                drift.duration = glow.period
                drift.repeatCount = .infinity
                light.add(drift, forKey: "drift")

                let swell = CABasicAnimation(keyPath: "transform")
                swell.fromValue = NSValue(caTransform3D: CATransform3DMakeRotation(-0.22, 0, 0, 1))
                let expanded = CATransform3DScale(CATransform3DMakeRotation(0.28, 0, 0, 1), 1.18, 0.92, 1)
                swell.toValue = NSValue(caTransform3D: expanded)
                swell.duration = glow.period * 0.37
                swell.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                swell.autoreverses = true
                swell.repeatCount = .infinity
                light.add(swell, forKey: "swell")
            }
        }
    }
}

// MARK: - Dock Surfaces & Running Indicator

struct HomeBotRunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(PsycheColors.connectionReady)
            .frame(width: 9, height: 9)
            .overlay {
                Circle()
                    .strokeBorder(PsycheColors.bgCanvas, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .scaleEffect(pulsing ? 1.18 : 0.92)
            .opacity(pulsing ? 0.85 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}

struct HomeDockGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(PsycheColors.borderDefault, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
        }
    }
}

