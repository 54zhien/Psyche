import SwiftUI

struct PsycheSkeletonView: View {
    var width: CGFloat? = nil
    var height: CGFloat = PsycheSpacing.lg
    var cornerRadius: CGFloat = PsycheRadius.md

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    init(width: CGFloat? = nil, height: CGFloat = PsycheSpacing.lg, cornerRadius: CGFloat = PsycheRadius.md) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(PsycheColors.loadingBg)
            .frame(width: width, height: height)
            .overlay {
                if !reduceMotion && scenePhase == .active {
                    PsycheShimmerBand(color: PsycheColors.loadingFg)
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PsycheShimmeringText: View {
    private let text: Text
    private let baseColor: Color
    private let highlightColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    init(_ text: Text, baseColor: Color = PsycheColors.textSecondary, highlightColor: Color = PsycheColors.textPrimary) {
        self.text = text
        self.baseColor = baseColor
        self.highlightColor = highlightColor
    }

    init(_ title: LocalizedStringKey, baseColor: Color = PsycheColors.textSecondary, highlightColor: Color = PsycheColors.textPrimary) {
        self.init(Text(title), baseColor: baseColor, highlightColor: highlightColor)
    }

    var body: some View {
        text.foregroundStyle(baseColor)
            .overlay {
                if !reduceMotion && scenePhase == .active {
                    text.foregroundStyle(highlightColor)
                        .mask { PsycheShimmerBand(color: .white, peakOpacity: 1.0) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct PsycheShimmerBand: View {
    let color: Color
    var peakOpacity: Double = PsycheMotion.skeletonBandOpacity
    @State private var startTime = Date()

    var body: some View {
        TimelineView(.animation) { context in
            if let progress = sweepProgress(at: context.date) {
                GeometryReader { geometry in
                    band(in: geometry.size, progress: progress)
                }
            }
        }
    }

    private func sweepProgress(at date: Date) -> CGFloat? {
        let elapsed = date.timeIntervalSince(startTime) - PsycheMotion.shimmerInitialDelaySeconds
        guard elapsed >= 0 else { return nil }
        let phase = elapsed.truncatingRemainder(dividingBy: PsycheMotion.shimmerCycleSeconds)
        let sweepDuration = PsycheMotion.shimmerCycleSeconds - PsycheMotion.shimmerRestSeconds
        guard phase < sweepDuration else { return nil }
        return CGFloat(phase / sweepDuration)
    }

    private func band(in size: CGSize, progress: CGFloat) -> some View {
        let tilt: Angle = .degrees(18)
        let cosine = CGFloat(cos(tilt.radians))
        let tangent = CGFloat(tan(tilt.radians))
        let bandWidth = max(size.width * 0.42, PsycheSpacing.md)
        let overhang = (bandWidth / cosine + size.height * tangent) / 2
        let x = progress * (size.width + 2 * overhang) - overhang

        return LinearGradient(
            colors: [color.opacity(0), color.opacity(peakOpacity), color.opacity(0)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: bandWidth, height: size.height / cosine + bandWidth * tangent)
        .rotationEffect(tilt)
        .position(x: x, y: size.height / 2)
    }
}
