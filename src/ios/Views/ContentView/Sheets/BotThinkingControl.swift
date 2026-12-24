import SwiftUI
import UIKit

/// The rail represents real efforts only. Inheritance and off are choices
/// above it, so neither consumes a stop or pretends to be an effort tier.
struct BotThinkingControl: View {
    let levels: [ThinkingLevel]
    let color: String
    @Binding var selection: ThinkingLevel?
    @Namespace private var highlight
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
            ViewThatFits(in: .horizontal) {
                rail
                    .simultaneousGesture(scrub)
                    .frame(minWidth: CGFloat(levels.count) * 44)
                ScrollView(.horizontal, showsIndicators: false) {
                    rail.fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(4)
            .background(PsycheColors.bgSecondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.top, 6)
    }

    @State private var railWidth: CGFloat = 0

    private var rail: some View {
        HStack(spacing: 0) {
            ForEach(levels, id: \.self) { level in
                stop(level)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { railWidth = $0 }
    }

    private func stop(_ level: ThinkingLevel) -> some View {
        let active = selected == level
        let rank = ThinkingLevel.allCases.firstIndex(of: level) ?? 1
        return Button {
            select(level)
        } label: {
            VStack(spacing: 4) {
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<5, id: \.self) { column in
                        let height = CGFloat(2 - abs(2 - column)) * CGFloat(rank)
                        Capsule().frame(width: 2.5, height: 4 + height)
                    }
                }
                .frame(height: 18)
                .foregroundStyle(active ? tint : PsycheColors.textTertiary)
                .scaleEffect(active ? 1.12 : 1)
                Text(verbatim: level.displayName)
                    .font(.caption.weight(active ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(active ? PsycheColors.textPrimary : PsycheColors.textSecondary)
            }
            .padding(.horizontal, 4)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 52)
            .background {
                if active {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    shape.fill(PsycheColors.bgElevatedPrimary)
                        .overlay(shape.fill(tint.opacity(0.08)))
                        .overlay(shape.strokeBorder(tint.opacity(0.5), lineWidth: 1))
                        .shadow(color: tint.opacity(0.14), radius: 4, y: 2)
                        .matchedGeometryEffect(id: "selected", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: level.displayName))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("bot.thinking." + level.rawValue)
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 8).onChanged { value in
            guard railWidth > 0, !levels.isEmpty,
                  abs(value.translation.width) > abs(value.translation.height) else { return }
            let fraction = min(1, max(0, value.location.x / railWidth))
            let position = direction == .rightToLeft ? 1 - fraction : fraction
            select(levels[min(levels.count - 1, Int(position * CGFloat(levels.count)))])
        }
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
