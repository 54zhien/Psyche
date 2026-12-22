import SwiftUI

// MARK: - Waveform animation (shown while recording)

struct VoiceWaveformView: View {
    let levels: [Float]
    var tint = PsycheColors.iconPrimary
    var height: CGFloat = PsycheSpacing.xxxl

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PsycheSpacing.xxs) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(tint)
                    .frame(width: PsycheSpacing.xxs, height: max(PsycheSpacing.xs, CGFloat(level) * height))
                    .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: level)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
