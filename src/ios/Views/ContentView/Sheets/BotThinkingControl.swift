import SwiftUI
import UIKit

/// Color and motion express a stop's rank in this model. The selected
/// ThinkingLevel itself always comes from the model's original list.
private enum EffortHue: UInt32 {
    case blue = 0x003CFF
    case purple = 0x8900FF
    case yellow = 0xFFEA00
    case orange = 0xFF8000
    case vermilion = 0xFF4000
    case red = 0xFF0000

    static func at(_ position: CGFloat, of count: Int) -> Self {
        guard count > 1 else { return .purple }
        // Even a two-stop drag passes through the full range of colors.
        let palette: [EffortHue] = count > 5
            ? [.blue, .purple, .yellow, .orange, .vermilion, .red]
            : [.blue, .purple, .yellow, .orange, .red]
        let rank = min(1, max(0, position / CGFloat(count - 1)))
        return palette[Int((rank * CGFloat(palette.count - 1)).rounded())]
    }

    var color: Color {
        let dark: UInt32
        switch self {
        case .blue: dark = 0x397AFF
        case .purple: dark = 0xAF48FF
        case .red: dark = 0xFF2424
        default: dark = rawValue
        }
        return Color(uiColor: PsycheUIColors.dynamic(light: rawValue, dark: dark))
    }

    var ink: Color {
        switch self {
        case .yellow: return Color(uiColor: PsycheUIColors.dynamic(light: 0xA87800, dark: rawValue))
        case .orange: return Color(uiColor: PsycheUIColors.dynamic(light: 0xD95A00, dark: rawValue))
        default: return color
        }
    }
}

private let thinkingThumbRadius: CGFloat = 15

/// The rail represents real efforts only. Inheritance and off are choices
/// above it, so neither consumes a stop or pretends to be an effort tier.
struct BotThinkingControl: View {
    let levels: [ThinkingLevel]
    @Binding var selection: ThinkingLevel?
    @GestureState private var dragPosition: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    // Older hosts pass a portrait color. Effort now owns its own palette.
    init(levels: [ThinkingLevel], color _: String? = nil, selection: Binding<ThinkingLevel?>) {
        self.levels = levels
        _selection = selection
    }

    private var selected: ThinkingLevel? {
        if let dragPosition {
            let stop = Int(dragPosition.rounded())
            if levels.indices.contains(stop) { return levels[stop] }
        }
        guard let selection, selection == .off || levels.contains(selection) else { return nil }
        return selection
    }

    private var selectedIndex: Int? { selected.flatMap { levels.firstIndex(of: $0) } }
    private var hue: EffortHue? {
        guard let index = selectedIndex else { return nil }
        return EffortHue.at(dragPosition ?? CGFloat(index), of: levels.count)
    }
    private var tint: Color { hue?.color ?? PsycheColors.textTertiary }
    private var colorChange: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.22) }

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
                        Circle().fill(tint)
                            .frame(width: 7, height: 7)
                            .animation(colorChange, value: hue)
                        Text(verbatim: selected?.displayName ?? AppLocalized("Default"))
                            .contentTransition(.opacity)
                            .animation(colorChange, value: selected)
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
                GeometryReader { proxy in
                    let track = Track(width: proxy.size.width, count: levels.count)
                    VStack(spacing: 4) {
                        rail(track)
                        labels(track)
                    }
                }
                .frame(height: 44 + 4 + 34)
            }
        }
        .padding(.top, 4)
    }

    // Only the thumb radius is reserved at either end. Both hit testing
    // and drawing use the same span, including for sparse two-tier models.
    private struct Track {
        let width: CGFloat
        let count: Int
        let radius = thinkingThumbRadius
        var step: CGFloat { max(0, width - 2 * radius) / CGFloat(max(1, count - 1)) }

        func center(_ index: CGFloat) -> CGFloat {
            count == 1 ? width / 2 : radius + index * step
        }

        func position(_ x: CGFloat) -> CGFloat {
            guard count > 1, step > 0 else { return 0 }
            return min(CGFloat(count - 1), max(0, (x - radius) / step))
        }
    }

    private func labels(_ track: Track) -> some View {
        HStack(spacing: 0) {
            ForEach(levels.indices, id: \.self) { i in
                let level = levels[i]
                let active = selected == level
                let first = i == 0 && levels.count > 1
                let last = i == levels.count - 1 && levels.count > 1
                let width = first || last ? track.radius + track.step / 2 : track.step
                Button { select(level) } label: {
                    Text(verbatim: level.displayName)
                        .font(.caption.weight(active ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundStyle(active ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                        .frame(minWidth: 2 * track.radius)
                        .frame(width: levels.count == 1 ? track.width : width, height: 34,
                               alignment: first ? .leading : last ? .trailing : .center)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("bot.thinking." + level.rawValue)
            }
        }
    }

    private func rail(_ track: Track) -> some View {
        let index = selectedIndex
        let value = dragPosition ?? CGFloat(index ?? 0)
        let center = track.center(value)
        let rank = levels.count == 1 ? 0.5 : min(1, max(0, Double(value) / Double(levels.count - 1)))
        let snap: Animation? = reduceMotion || dragPosition != nil ? nil : .easeOut(duration: 0.14)
        return ZStack(alignment: .leading) {
            ZStack(alignment: .leading) {
                PsycheColors.bgProgressTrack
                if let hue {
                    PsycheColors.bgCanvas
                        .overlay(hue.color.opacity(0.22))
                        .animation(colorChange, value: hue)
                        .frame(width: center)
                    ThinkingStream(rank: rank, trackWidth: track.width)
                        .foregroundStyle(hue.ink)
                        .animation(colorChange, value: hue)
                        // Leave a short stream visible beyond the thumb at the first stop.
                        .frame(width: max(center, min(68, track.width)))
                }
                ForEach(levels.indices, id: \.self) { i in
                    Circle().fill(PsycheColors.textTertiary.opacity(0.55))
                        .frame(width: 4, height: 4)
                        .opacity(CGFloat(i) < value ? 0 : 1)
                        .padding(.leading, track.center(CGFloat(i)) - 2)
                }
            }
            .frame(height: 20)
            .clipShape(Capsule())
            ThinkingThumbFace()
                .frame(width: 2 * track.radius, height: 2 * track.radius)
                .compositingGroup()
                .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                .scaleEffect(dragPosition == nil || reduceMotion ? 1 : (track.radius + 1) / track.radius)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: dragPosition != nil)
                .padding(.leading, center - track.radius)
        }
        .frame(width: track.width, height: 44)
        .animation(snap, value: value)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($dragPosition) { drag, state, _ in
                let x = direction == .rightToLeft ? track.width - drag.location.x : drag.location.x
                let position = track.position(x)
                let previous = state.map { Int($0.rounded()) } ?? index
                if previous != Int(position.rounded()) { UISelectionFeedbackGenerator().selectionChanged() }
                state = position
            }
            .onEnded { drag in
                let x = direction == .rightToLeft ? track.width - drag.location.x : drag.location.x
                let stop = Int(track.position(x).rounded())
                if levels.indices.contains(stop) { selection = levels[stop] }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Thinking Level"))
        .accessibilityValue(Text(verbatim: selected?.displayName ?? AppLocalized("Default")))
        .accessibilityAdjustableAction { adjustment in
            let index = selectedIndex ?? -1
            let next = adjustment == .increment ? index + 1 : index - 1
            if levels.indices.contains(next) { select(levels[next]) }
        }
        .accessibilityIdentifier("bot.thinking.slider")
    }

    private func select(_ level: ThinkingLevel?) {
        guard selection != level else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        selection = level
    }
}

/// The marble and its shallow inscription stay neutral at every effort.
private struct ThinkingThumbFace: View {
    private static let rows = ["ΘΛΨΞ", "ΠΦΓΔΣ", "ΛΩΘΦ", "ΞΣΨΑΠ", "ΔΓΩΛ"]

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(-14))
            for (row, letters) in Self.rows.enumerated() {
                let middle = CGFloat(letters.count - 1) / 2
                for (column, letter) in letters.enumerated() {
                    let x = (CGFloat(column) - middle) * 6
                    let y = (CGFloat(row) - 2) * 5.3
                    let depth = 0.11 + 0.025 * Double((row + column * 2) % 3)
                    var mark = context.resolve(Text(verbatim: String(letter))
                        .font(.system(size: 5.7, weight: .semibold, design: .serif)))
                    mark.shading = .color(.white.opacity(0.38))
                    context.draw(mark, at: CGPoint(x: x, y: y + 0.4), anchor: .center)
                    mark.shading = .color(.black.opacity(depth))
                    context.draw(mark, at: CGPoint(x: x, y: y), anchor: .center)
                }
            }
        }
        .background {
            Image("ThinkingMarble")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
        }
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Runes travel in points along the rail. Their identities and the particle
/// trajectories stay fixed when the thumb reveals a longer part of the stream.
private struct ThinkingStream: View {
    let rank: Double
    let trackWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var flow: Flow

    private static let runes = [
        "Ψ", "α", "Δ", "ρ", "Ω", "κ", "✦", "Φ", "ε", "μ", "Λ", "τ", "ο",
        "Θ", "ζ", "Σ", "β", "Ξ", "η", "✦", "Γ", "υ", "χ", "Π", "ν", "ι"
    ]

    private struct Particle {
        let origin = Double.random(in: 0..<1)
        let height = Double.random(in: 0.12...0.88)
        let speed = Double.random(in: 0.55...1.48)
        let radius = Double.random(in: 0.45...1.12)
        let opacity = Double.random(in: 0.36...0.88)
    }

    private static let particles = (0..<512).map { _ in Particle() }

    // Integrate the changing speed so switching tiers never resets the stream.
    private struct Flow {
        let start: Date
        let origin: Double
        let initial: Double
        let target: Double

        func sample(_ date: Date) -> (rank: Double, distance: Double) {
            let t = max(0, date.timeIntervalSince(start))
            let decay = exp(-t / 0.09)
            let rank = target + (initial - target) * decay
            let integral = target * t + (initial - target) * 0.09 * (1 - decay)
            return (rank, origin + 18 * t + 96 * integral)
        }
    }

    init(rank: Double, trackWidth: CGFloat) {
        self.rank = rank
        self.trackWidth = trackWidth
        _flow = State(initialValue: Flow(start: .now, origin: 0, initial: rank, target: rank))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || scenePhase != .active)) { time in
            let motion = flow.sample(time.date)
            let strength = reduceMotion ? rank : motion.rank
            let distance = reduceMotion ? 0 : motion.distance
            Canvas { context, size in
                drawParticles(in: context, size: size, strength: strength, distance: distance)
                drawRunes(in: context, size: size, strength: strength, distance: distance)
            } symbols: {
                ForEach(Self.runes.indices, id: \.self) { i in
                    Text(verbatim: Self.runes[i])
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .tag(i)
                }
            }
        }
        .onChange(of: rank) { next in
            let now = Date.now
            let current = flow.sample(now)
            flow = Flow(start: now, origin: current.distance, initial: current.rank, target: next)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawRunes(in context: GraphicsContext, size: CGSize, strength: Double, distance: Double) {
        let width = Double(size.width)
        let spacing = 14.0
        let passed = Int(distance / spacing)
        for column in -1...Int(ceil(width / spacing)) {
            // An ID follows one letter all the way across. Fade additional
            // letters into the gaps instead of re-spacing the visible ones.
            let id = column - passed
            let phase = Double(id) * 2.4
            let seed = Double(id) * 0.618034 + 0.115
            let threshold = seed - floor(seed)
            let visibility = min(1, (0.39 + 0.73 * strength - threshold) / 0.12)
            guard visibility > 0 else { continue }
            let x = Double(id) * spacing + distance + 1.5 * sin(phase * 3 + distance * 0.028)
            let edge = min(1, x / 11, (width - x) / 15)
            guard edge > 0 else { continue }
            let index = (id % Self.runes.count + Self.runes.count) % Self.runes.count
            guard let symbol = context.resolveSymbol(id: index) else { continue }
            let y = Double(size.height) / 2 + 2.4 * sin(phase + x * 0.03) + 1.2 * sin(phase * 2.17)
            let depth = 0.5 + 0.5 * cos(phase * 1.72)
            let scale = 0.68 + 0.32 * depth
            var ink = context
            ink.opacity = visibility * edge * (0.58 + 0.40 * depth)
            ink.translateBy(x: x, y: y)
            ink.scaleBy(x: scale, y: scale)
            ink.draw(symbol, at: .zero, anchor: .center)
        }
    }

    private func drawParticles(in context: GraphicsContext, size: CGSize, strength: Double, distance: Double) {
        let span = max(1, Double(trackWidth))
        let width = Double(size.width)
        let count = span * (0.16 + 0.38 * strength)
        var dust = context
        for (i, p) in Self.particles.prefix(Int(count)).enumerated() {
            let x = (p.origin * span + distance * p.speed).truncatingRemainder(dividingBy: span)
            let edge = min(1, x / 8, (width - x) / 12)
            guard edge > 0 else { continue }
            let y = p.height * Double(size.height) + 1.1 * sin(p.origin * 30 + x * 0.055)
            let opacity = p.opacity * edge * min(1, (count - Double(i)) / 6)
            let r = p.radius
            if p.speed > 1.1 {
                let length = r * (2 + 5 * strength)
                dust.opacity = opacity * 0.32
                let tail = CGRect(x: x - length, y: y - r * 0.6, width: length, height: 1.2 * r)
                dust.fill(Path(ellipseIn: tail), with: .foreground)
            }
            dust.opacity = opacity
            let dot = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
            dust.fill(Path(ellipseIn: dot), with: .foreground)
        }
    }
}
