//
//  SyncStatusIndicators.swift
//  Psyche
//

import SwiftUI

/// Rotate-and-pause animation for the "syncing" title indicator.
struct PulseRotateIcon: View {
    @State private var rotation: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PsycheIconView(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(PsycheColors.textSecondary)
            .rotationEffect(.degrees(reduceMotion ? 0 : rotation))
            .accessibilityLabel(Text("iCloud Sync"))
            .task(id: reduceMotion) {
                if !reduceMotion { await pulseLoop() }
            }
    }
    /// Reads SyncCore's currentSendDelay (5s sync sheet → 60s background) and converts to an animation
    /// cadence: animation phase ≈ delay/4, hold phase ≈ delay/4.
    private func currentPeriod() -> (anim: TimeInterval, hold: TimeInterval) {
        let delay: TimeInterval
        if #available(iOS 17.0, *) {
            delay = SyncCore.shared.currentSendDelay
        } else {
            delay = 10
        }
        let anim = max(0.8, min(2.5, delay / 12 + 0.5))
        let hold = anim
        return (anim, hold)
    }
    @MainActor
    private func pulseLoop() async {
        while !Task.isCancelled {
            let (anim, hold) = currentPeriod()
            withAnimation(.easeInOut(duration: anim)) {
                rotation += 180
            }
            let total = UInt64((anim + hold) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: total)
        }
    }
}

/// Transient confirmation banner shown after a Force Sync runs against a multi-session selection.
struct ForceSyncToastBanner: View {
    let text: String
    var body: some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: "icloud.and.arrow.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, PsycheSpacing.smPlus)
        .background(PsycheColors.bgSecondary, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .padding(.horizontal, PsycheMetrics.Sidebar.rowPaddingH)
        .frame(maxWidth: 480)
    }
}
