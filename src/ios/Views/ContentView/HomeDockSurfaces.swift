//
//  HomeDockSurfaces.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI
import UIKit

/// Crossfade the system launch artwork into the first mounted home screen.
/// The roster, room recovery and session history load independently of this view.
@MainActor
struct PsycheLaunchHandoff: View {
    let isHome: Bool
    private static var didPresent = false
    @State private var eligible = !PsycheLaunchHandoff.didPresent
    @State private var revealed = false
    @State private var fadingOut = false
    @State private var showsStatus = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showingLaunch: Bool { eligible && isHome && !reduceMotion }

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
                    .overlay { LaunchShimmer() }
                    .overlay {
                        Wordmark(animatableData: revealed ? 1 : 0)
                            .overlay {
                                ReattachingSpinner(
                                    size: 16, lineWidth: 1.6,
                                    color: Color("PsycheLaunchInk").opacity(0.76)
                                )
                                .offset(y: 35)
                                .opacity(revealed ? 1 : 0)
                                if showsStatus {
                                    Text(verbatim: "正在启动")
                                        .font(.system(size: 13))
                                        .opacity(revealed ? 0.68 : 0)
                                        .offset(y: 63)
                                }
                            }
                            .foregroundStyle(Color("PsycheLaunchInk"))
                    }
                    .opacity(fadingOut ? 0 : 1)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            Self.didPresent = true
            if !showingLaunch || scene == .background || SessionLockStore.shared.appIsLocked {
                eligible = false
                return
            }
            showsStatus = Date().timeIntervalSince(PsycheApp.processLaunchedAt) >= 1.5
            CrashBreadcrumbs.record("launch.fade", detail: "begin")
            withAnimation(.easeOut(duration: 0.36)) { revealed = true }
        }
        .task(id: showingLaunch) {
            guard eligible else { return }
            guard showingLaunch else { eligible = false; return }
            // Fade immediately. The sleep only retires the spinner and layers after
            // the fade; no storage or routing task can hold them over the roster.
            let duration = 0.48
            withAnimation(.easeIn(duration: duration)) { fadingOut = true }
            try? await Task.sleep(for: .seconds(duration))
            eligible = false
            CrashBreadcrumbs.record("launch.hide", detail: "end")
        }
        .onChange(of: scene) { phase in
            if phase != .active && eligible { eligible = false }
        }
    }
}

/// Only the launch artwork carries these two short reflections. The home
/// screen and Settings use a flat canvas behind the system material.
private struct LaunchShimmer: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> ShimmerView { ShimmerView(frame: .zero) }

    func updateUIView(_ view: ShimmerView, context: Context) {
        view.setPalette(dark: scheme == .dark)
    }

    final class ShimmerView: UIView {
        private let lights = [CALayer(), CALayer()]
        private var darkPalette: Bool?

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            isUserInteractionEnabled = false
            lights[1].setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
            for light in lights {
                light.opacity = 0
                layer.addSublayer(light)
            }
        }

        required init?(coder: NSCoder) { nil }

        func setPalette(dark: Bool) {
            guard darkPalette != dark else { return }
            darkPalette = dark
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            let gold = PsycheUIColors.ambientGold.resolvedColor(with: traits)
            let arc = UIImage(named: "PsycheFrostedArc")?
                .withTintColor(gold, renderingMode: .alwaysOriginal).cgImage
            for light in lights { light.contents = arc }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty, window != nil else { return }
            let w = bounds.width, h = bounds.height
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for (index, light) in lights.enumerated() {
                let right = index == 1
                light.bounds = CGRect(x: 0, y: 0, width: w * 0.58, height: h * 1.16)
                light.position = CGPoint(x: (right ? 0.79 : 0.21) * w, y: h * 0.5)
                guard light.animation(forKey: "shimmer") == nil else { continue }
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.isAdditive = true
                pulse.values = [0, 0.062, 0, 0.029, 0]
                pulse.keyTimes = right ? [0, 0.24, 0.49, 0.71, 1] : [0, 0.14, 0.36, 0.59, 1]
                pulse.duration = 1.12
                pulse.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
                pulse.repeatCount = .infinity
                light.add(pulse, forKey: "shimmer")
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

struct HomeGlass: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: true))
    }
}

