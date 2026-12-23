import SwiftUI

// MARK: - Waveform animation (shown while recording)

struct VoiceWaveformView: View {
    @ObservedObject var state: VoiceWaveformState
    var tint = PsycheColors.iconPrimary
    var height: CGFloat = PsycheSpacing.xxxl

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let visibleBarCount = 9

    var body: some View {
        let start = max(0, state.levels.count - Self.visibleBarCount)
        HStack(spacing: PsycheSpacing.xs) {
            ForEach(0..<Self.visibleBarCount, id: \.self) { index in
                let level = state.levels[min(state.levels.count - 1, start + index)]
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
