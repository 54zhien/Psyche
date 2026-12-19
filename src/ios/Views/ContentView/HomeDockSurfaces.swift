//
//  HomeDockSurfaces.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI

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

struct HomeNewBotGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(.regular.tint(PsycheColors.interactivePrimaryBg).interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                .contentShape(Capsule())
        }
    }
}

