import SwiftUI
import UIKit

/// The rail represents real efforts only. Inheritance and off are choices
/// above it, so neither consumes a stop or pretends to be an effort tier.
struct BotThinkingControl: View {
    let levels: [ThinkingLevel]
    let color: String
    @Binding var selection: ThinkingLevel?
    @GestureState private var dragPosition: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    private var selected: ThinkingLevel? {
        guard let selection, selection == .off || levels.contains(selection) else { return nil }
        return selection
    }

    private var tint: Color {
        let luminance = BloubStyle.luminance(of: color)
        let tooFaint = scheme == .dark ? luminance < 0.12 : luminance > 0.62
        return tooFaint ? PsycheColors.textPrimary : Color(uiColor: BloubStyle.color(color))
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("Thinking Level")
                Spacer(minLength: 0)
                Menu {
                    Button("Default") { select(nil) }
                    Button("Off") { select(.off) }
                    Divider()
                    ForEach(levels, id: \.self) { level in
                        Button { select(level) } label: { Text(verbatim: level.displayName) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(selected?.isEnabled == true ? tint : PsycheColors.textTertiary)
                            .frame(width: 7, height: 7)
                        Text(verbatim: selected?.displayName ?? AppLocalized("Default"))
                        PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Thinking Level"))
                .accessibilityValue(Text(verbatim: selected?.displayName ?? AppLocalized("Default")))
            }
            if !levels.isEmpty {
                rail
                HStack(spacing: 0) {
                    ForEach(levels, id: \.self) { level in
                        let active = selected == level
                        Button { select(level) } label: {
                            Text(verbatim: level.displayName)
                                .font(.caption.weight(active ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .foregroundStyle(active ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("bot.thinking." + level.rawValue)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private var rail: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let interval = width / CGFloat(max(1, levels.count))
            let index = selected.flatMap { levels.firstIndex(of: $0) }
            let value = dragPosition ?? CGFloat(index ?? 0)
            let center = interval * (0.5 + value)
            let intensity = selected.flatMap { ThinkingLevel.allCases.firstIndex(of: $0) } ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.11)).frame(height: 20)
                if index != nil {
                    ThinkingWave(tint: tint, intensity: intensity)
                        .frame(width: center + 8, height: 20)
                        .clipShape(Capsule())
                }
                HStack(spacing: 0) {
                    ForEach(levels.indices, id: \.self) { i in
                        Circle().fill(CGFloat(i) < value ? Color.white.opacity(0.85) : tint.opacity(0.42))
                            .frame(width: 5, height: 5)
                            .frame(maxWidth: .infinity)
                    }
                }
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(tint.opacity(0.26), lineWidth: 1))
                    .overlay(Circle().fill(index == nil ? PsycheColors.textTertiary : tint).frame(width: 10))
                    .frame(width: 30, height: 30)
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                    .scaleEffect(dragPosition == nil || reduceMotion ? 1 : 1.13)
                    .offset(x: center - 15)
            }
            .frame(width: width, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragPosition) { drag, state, _ in
                    state = position(drag.location.x, width: width)
                }
                .onChanged { drag in
                    let stop = Int(position(drag.location.x, width: width).rounded())
                    if levels.indices.contains(stop) { select(levels[stop]) }
                })
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Thinking Level"))
        .accessibilityValue(Text(verbatim: selected?.displayName ?? AppLocalized("Default")))
        .accessibilityAdjustableAction { adjustment in
            let index = selected.flatMap { levels.firstIndex(of: $0) } ?? -1
            let next = adjustment == .increment ? index + 1 : index - 1
            if levels.indices.contains(next) { select(levels[next]) }
        }
        .accessibilityIdentifier("bot.thinking.slider")
    }

    private func position(_ x: CGFloat, width: CGFloat) -> CGFloat {
        let fraction = x / max(1, width)
        let logical = direction == .rightToLeft ? 1 - fraction : fraction
        return min(CGFloat(max(0, levels.count - 1)), max(0, logical * CGFloat(levels.count) - 0.5))
    }

    private func select(_ level: ThinkingLevel?) {
        guard selection != level else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(PsycheMotion.resolved(.spring(response: 0.28, dampingFraction: 0.8),
                                            reduceMotion: reduceMotion)) {
            selection = level
        }
    }
}

/// Only the filled portion of the track redraws as the current travels.
private struct ThinkingWave: View {
    let tint: Color
    let intensity: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || scenePhase != .active)) { time in
            Canvas { context, size in
                let speed = 0.8 + Double(intensity) * 0.66
                let phase = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate * speed
                for i in 0..<2 {
                    let offset = i == 0 ? 0.0 : Double.pi
                    var path = Path()
                    for x in stride(from: 0.0, through: Double(size.width) + 2, by: 2.0) {
                        let amplitude = 2 + Double(intensity) * 0.45
                        let y = Double(size.height) * 0.5 + sin(x / 10 - phase + offset) * amplitude
                        let point = CGPoint(x: x, y: y)
                        if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(.white.opacity(i == 0 ? 0.68 : 0.28)), lineWidth: 1.5)
                }
            }
        }
        .background(LinearGradient(colors: [tint.opacity(0.60), tint], startPoint: .leading, endPoint: .trailing))
        .allowsHitTesting(false)
    }
}
