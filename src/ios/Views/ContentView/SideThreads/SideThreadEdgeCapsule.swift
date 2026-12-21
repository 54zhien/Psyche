//
//  SideThreadEdgeCapsule.swift
//  Psyche - side-thread floating panel
//
//  Right-edge vertical capsule shown while the panel is hidden and the Bot
//  has at least one open side thread. One capsule represents all threads;
//  tapping it restores the most recently used (or newest) side thread.
//

import SwiftUI

struct SideThreadEdgeCapsule: View {
    let isVisible: Bool
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Capsule()
                    .fill(PsycheColors.textPrimary.opacity(0.72))
                    .frame(width: 4, height: 28)
            }
            .frame(
                width: SideThreadPanelLayout.capsuleVisualWidth,
                height: SideThreadPanelLayout.capsuleVisualHeight
            )
            .psycheFloatingGlassSheet(
                in: Capsule(),
                tint: nil,
                interactive: true,
                showsShadow: true
            )
            // Generous invisible hit area extending into the screen.
            .padding(.leading, SideThreadPanelLayout.capsuleLeadingHitInset)
            .padding(.vertical, SideThreadPanelLayout.capsuleVerticalHitInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Show side thread"))
        .accessibilityHint(Text("Opens the most recent side thread."))
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(reduceMotion ? 1 : (isVisible ? 1 : 0.86), anchor: .trailing)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .animation(capsuleAnimation, value: isVisible)
    }

    private var capsuleAnimation: Animation? {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.34, dampingFraction: 0.88)
    }
}
