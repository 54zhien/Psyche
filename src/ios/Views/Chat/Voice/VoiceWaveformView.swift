import SwiftUI

// MARK: - Waveform animation (shown while recording)

struct VoiceWaveformView: View {
    @ObservedObject var state: VoiceWaveformState
    var visibleBarCount: Int = 9
    var tint = PsycheColors.iconPrimary
    var height: CGFloat = PsycheSpacing.xxxl

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let levels = state.levels
        let start = levels.count - visibleBarCount
        HStack(spacing: height <= 20 ? 2 : PsycheSpacing.xs) {
            ForEach(0..<visibleBarCount, id: \.self) { index in
                let level: Float = start + index >= 0 ? levels[start + index] : 0
                Capsule()
                    .fill(tint)
                    .frame(width: PsycheSpacing.xxs + 1, height: max(PsycheSpacing.xs, CGFloat(level) * height))
                    .opacity(0.68 + Double(level) * 0.32)
                    // Wave samples arrive continuously. A short ease-out tracks
                    // them without stacking a spring for each audio callback.
                    .animation(PsycheMotion.resolved(.easeOut(duration: 0.08), reduceMotion: reduceMotion), value: level)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
