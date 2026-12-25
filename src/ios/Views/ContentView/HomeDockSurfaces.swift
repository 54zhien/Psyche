//
//  HomeDockSurfaces.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI
import UIKit

/// Continue the static system launch image only while the first local roster loads.
/// The app can recreate its root (e.g. a language change) without a new launch.
@MainActor
struct PsycheLaunchHandoff: View {
    let loaded: Bool
    let isHome: Bool
    private static var didPresent = false
    @State private var eligible = !PsycheLaunchHandoff.didPresent
    @State private var revealed = false
    @State private var showsStatus = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showingLaunch: Bool { eligible && isHome && !loaded }

    /// Match the storyboard's first frame, then open the letter spacing slightly.
    private struct Wordmark: View, Animatable {
        var animatableData: Double

        var body: some View {
            Text(verbatim: "Psyche")
                .font(.system(size: 25, weight: .medium))
                .tracking(0.9 * animatableData)
                .opacity(0.76 + 0.24 * animatableData)
        }
    }

    var body: some View {
        ZStack {
            if showingLaunch {
                Image("PsycheLaunchGlow")
                    .resizable()
                    .overlay { PsycheGoldBackdrop(page: .launch) }
                    .overlay {
                        Wordmark(animatableData: revealed ? 1 : 0)
                            .overlay {
                                if !reduceMotion {
                                    ReattachingSpinner(
                                        size: 16, lineWidth: 1.6,
                                        color: Color("PsycheLaunchInk").opacity(0.76)
                                    )
                                    .offset(y: 35)
                                    .opacity(revealed ? 1 : 0)
                                }
                                if showsStatus {
                                    Text(verbatim: "正在启动")
                                        .font(.system(size: 13))
                                        .opacity(0.68)
                                        .offset(y: reduceMotion ? 34 : 63)
                                        .transition(.opacity)
                                }
                            }
                            .foregroundStyle(Color("PsycheLaunchInk"))
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(isHome && !reduceMotion ? .easeIn(duration: 0.48) : nil, value: loaded)
        .onAppear {
            Self.didPresent = true
            if scene == .background || SessionLockStore.shared.appIsLocked { eligible = false }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.36)) {
                revealed = true
            }
        }
        // Cancel as soon as the roster is ready, even while the image fades out.
        .task(id: showingLaunch) {
            guard showingLaunch else { return }
            let remaining = 1.5 - Date().timeIntervalSince(PsycheApp.processLaunchedAt)
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.24)) {
                showsStatus = true
            }
        }
        .onChange(of: scene) { phase in
            if phase == .background { eligible = false }
        }
    }
}

/// A screen-sized background. Only Core Animation moves the light, so the
/// roster, search field and settings controls don't update on animation frames.
struct PsycheGoldBackdrop: UIViewRepresentable {
    enum Page { case launch, home, settings }
    let page: Page
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GoldView { GoldView(page: page) }

    func updateUIView(_ view: GoldView, context: Context) {
        let active = page == .launch ? scene != .background : scene == .active
        view.configure(dark: scheme == .dark, moving: !reduceMotion, active: active)
    }

    final class GoldView: UIView {
        private struct Glow {
            let start: CGPoint
            let end: CGPoint
            let period: Double
            let light = CALayer()
        }

        private let page: Page
        // The opaque edge of each mirrored arc stays just outside the viewport.
        private let glows = [
            Glow(start: CGPoint(x: 0.20, y: 0.45), end: CGPoint(x: 0.23, y: 0.55), period: 39),
            Glow(start: CGPoint(x: 0.80, y: 0.55), end: CGPoint(x: 0.77, y: 0.45), period: 47)
        ]
        private var darkPalette: Bool?
        private var moving = true
        private var laidOutSize = CGSize.zero

        init(page: Page) {
            self.page = page
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            clipsToBounds = true
            for glow in glows {
                if glow.start.x > 0.5 {
                    glow.light.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
                }
                layer.addSublayer(glow.light)
            }
        }

        required init?(coder: NSCoder) { nil }

        private func applyPalette(dark: Bool) {
            darkPalette = dark
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            backgroundColor = page == .launch ? .clear : PsycheUIColors.bgCanvas.resolvedColor(with: traits)
            // Share one tinted texture. The fine grain is baked into its alpha.
            let gold = PsycheUIColors.ambientGold.resolvedColor(with: traits)
            let arc = UIImage(named: "PsycheFrostedArc")?
                .withTintColor(gold, renderingMode: .alwaysOriginal).cgImage
            let peak: Float
            switch page {
            case .launch: peak = 0  // The image already contains the full resting glow.
            case .home: peak = dark ? 0.078 : 0.115
            case .settings: peak = dark ? 0.097 : 0.143
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for glow in glows {
                glow.light.contents = arc
                glow.light.opacity = peak
            }
            CATransaction.commit()
        }

        func configure(dark: Bool, moving: Bool, active: Bool) {
            if darkPalette != dark { applyPalette(dark: dark) }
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

        private func addShimmer(to light: CALayer, right: Bool) {
            // Add only to the arc's resting opacity, never to the label or canvas.
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.isAdditive = true
            if page == .launch {
                pulse.values = [0, 0.062, 0, 0.029, 0]
                pulse.keyTimes = right ? [0, 0.24, 0.49, 0.71, 1] : [0, 0.14, 0.36, 0.59, 1]
                pulse.duration = 1.12
            } else {
                pulse.values = [0, 0.014, -0.005, 0.008, -0.008, 0]
                pulse.keyTimes = right ? [0, 0.27, 0.42, 0.61, 0.84, 1] : [0, 0.15, 0.33, 0.48, 0.76, 1]
                pulse.duration = right ? 4.7 : 3.9
            }
            pulse.timingFunctions = Array(
                repeating: CAMediaTimingFunction(name: .easeInEaseOut),
                count: (pulse.values?.count ?? 1) - 1
            )
            pulse.repeatCount = .infinity
            light.add(pulse, forKey: "shimmer")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty, window != nil else { return }
            guard laidOutSize != bounds.size || (moving && glows[0].light.animation(forKey: "shimmer") == nil) else { return }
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
                light.bounds = CGRect(x: 0, y: 0, width: w * 0.58, height: h * 1.16)
                let right = glow.start.x > 0.5
                let centered = CGPoint(x: (right ? 0.79 : 0.21) * w, y: h * 0.5)
                light.position = moving && page != .launch ? start : centered
                guard moving else { continue }
                addShimmer(to: light, right: right)
                guard page != .launch else { continue }

                // Keep the drift continuous without swinging either arc across the center.
                let path = UIBezierPath()
                path.move(to: start)
                let dx = (glow.end.y - glow.start.y) * w * 0.17
                let dy = (start.x - end.x) * 0.46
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

