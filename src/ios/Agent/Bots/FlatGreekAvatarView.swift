//
//  FlatGreekAvatarView.swift
//  Psyche - SwiftUI Canvas renderer for the Flat Greek avatars.
//
//  Draws the pure-vector `FlatGreekFrame` produced by `FlatGreekEngine`:
//  every fill is an opaque flat RGB polygon, including the solid ivory eyes.
//  No gradients, outlines, shadows, masks or `destinationOut` blends.
//
//  Animation runs from a `TimelineView(.periodic)` at 24 fps. When a `botId`
//  is supplied, live activity from `OlympusActivityCenter` is mapped through
//  `FlatGreekState.activity(_:)`; state changes cross-fade poses over 0.32s
//  using `FlatGreekPose.lerp`. Reduce Motion or `animated == false` renders
//  a single deterministic still instead.
//

import SwiftUI

public struct FlatGreekAvatarView: View {
    public let god: FlatGreekGod
    public let size: CGFloat
    public let animated: Bool
    public let botId: String?
    public let overrideState: FlatGreekState?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var activityCenter: OlympusActivityCenter
    @State private var previousState: FlatGreekState = .idle
    @State private var currentState: FlatGreekState = .idle
    @State private var transitionStart: Date = .distantPast

    /// Smoothstep duration between activity states, in seconds.
    private static let transitionDuration: Double = 0.32
    private static let frameInterval: Double = 1.0 / 24.0

    public init(
        god: FlatGreekGod,
        size: CGFloat,
        animated: Bool = true,
        botId: String? = nil,
        overrideState: FlatGreekState? = nil
    ) {
        self.god = god
        self.size = size
        self.animated = animated
        self.botId = botId
        self.overrideState = overrideState
        _activityCenter = ObservedObject(wrappedValue: OlympusActivityCenter.shared)
    }

    private var usesMotion: Bool { animated && !reduceMotion }

    /// The state the avatar should be showing right now.
    ///
    /// `overrideState` wins and ignores activity (picker showcase previews).
    /// Otherwise a `botId` maps live activity; no `botId` rests on the idle
    /// cycle.
    private var activeState: FlatGreekState {
        if let overrideState { return overrideState }
        guard let botId, !botId.isEmpty else { return .idle }
        return FlatGreekState.activity(activityCenter.rawState(for: botId))
    }

    /// Deterministic per-god / per-bot phase offset (seconds) so a screen full
    /// of icons does not idle-cycle in lockstep.
    private var phaseOffset: Double {
        var hash: UInt64 = 5381
        let key = god.rawValue + (botId ?? "")
        for scalar in key.unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ UInt64(scalar.value)
        }
        return Double(hash % 1000) / 1000.0 * 10.0
    }

    private var staticFrame: FlatGreekFrame {
        FlatGreekEngine.previewFrame(
            god: god,
            state: overrideState ?? .idle,
            time: 0.6
        )
    }

    public var body: some View {
        Group {
            if usesMotion {
                TimelineView(.periodic(from: .now, by: Self.frameInterval)) { timeline in
                    canvas(frame: frame(at: timeline.date))
                }
            } else {
                canvas(frame: staticFrame)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            let next = activeState
            previousState = next
            currentState = next
            transitionStart = .distantPast
        }
        // Single-parameter form for iOS 16 compatibility (the two-parameter
        // onChange with `initial:` is iOS 17+).
        .onChange(of: activeState) { newState in
            guard newState != currentState else { return }
            previousState = currentState
            currentState = newState
            transitionStart = Date()
        }
        .accessibilityLabel(Text(verbatim: "\(god.displayName), \(god.title)"))
        .accessibilityAddTraits(.isImage)
    }

    // MARK: - Frame sampling

    private func frame(at date: Date) -> FlatGreekFrame {
        let spec = FlatGreekCatalog.spec(for: god)
        let time = date.timeIntervalSinceReferenceDate + phaseOffset
        let target = overrideState ?? currentState

        if overrideState != nil || previousState == currentState {
            return FlatGreekEngine.frame(spec: spec, state: target, time: time)
        }

        let elapsed = date.timeIntervalSince(transitionStart)
        if elapsed >= Self.transitionDuration {
            return FlatGreekEngine.frame(spec: spec, state: target, time: time)
        }

        let progress = max(0, min(1, elapsed / Self.transitionDuration))
        let eased = progress * progress * (3 - 2 * progress)
        let poseA = FlatGreekEngine.pose(
            spec: spec,
            state: previousState,
            time: time
        )
        let poseB = FlatGreekEngine.pose(
            spec: spec,
            state: target,
            time: time
        )
        let pose = FlatGreekPose.lerp(poseA, poseB, t: eased)
        return FlatGreekEngine.render(spec: spec, pose: pose, time: time)
    }

    // MARK: - Canvas

    private func canvas(frame: FlatGreekFrame) -> some View {
        Canvas { context, canvasSize in
            var ctx = context
            Self.draw(
                frame,
                in: &ctx,
                side: min(canvasSize.width, canvasSize.height)
            )
        }
    }

    private static func draw(
        _ frame: FlatGreekFrame,
        in context: inout GraphicsContext,
        side: CGFloat
    ) {
        guard side > 0 else { return }
        let scale = side / CGFloat(FlatGreekEngine.canvasSize)
        context.scaleBy(x: scale, y: scale)

        for fill in frame.fills {
            let color = Color(
                red: fill.color.r,
                green: fill.color.g,
                blue: fill.color.b
            )
            context.fill(
                path(for: fill.polygons),
                with: .color(color),
                style: FillStyle(eoFill: fill.evenOdd)
            )
        }
    }

    private static func path(for polygons: [[FlatGreekPoint]]) -> Path {
        var path = Path()
        for polygon in polygons {
            guard let first = polygon.first else { continue }
            path.move(to: CGPoint(x: first.x, y: first.y))
            for point in polygon.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: point.y))
            }
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Picker

/// Scrollable picker for all 15 Flat Greek gods.
///
/// `.grid` is the full picker (Soul Settings); `.strip` is the compact
/// horizontal strip used in BotEditorSheet. The selected god plays a showcase
/// state, every other god is a static idle still. Selection is reported as an
/// optional so a clear option can restore the default icon.
public struct FlatGreekGodPicker: View {
    public enum Style {
        case grid
        case strip
    }

    private let selected: FlatGreekGod?
    private let style: Style
    private let showsNone: Bool
    private let onSelect: (FlatGreekGod?) -> Void

    private let showcaseState: FlatGreekState = .celebrate
    private let gridColumns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    public init(
        selected: FlatGreekGod?,
        style: Style = .grid,
        showsNone: Bool = false,
        onSelect: @escaping (FlatGreekGod?) -> Void
    ) {
        self.selected = selected
        self.style = style
        self.showsNone = showsNone
        self.onSelect = onSelect
    }

    public var body: some View {
        Group {
            if style == .strip {
                stripBody
            } else {
                gridBody
            }
        }
    }

    // MARK: Grid (Soul Settings sheet)

    private var gridBody: some View {
        ScrollView {
            VStack(spacing: 14) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(FlatGreekGod.allCases) { god in
                        gridButton(god)
                    }
                    if showsNone {
                        gridNoneButton
                    }
                }

                Text("Animated on iOS. Saved in SOUL.md as greek:<name>.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func gridButton(_ god: FlatGreekGod) -> some View {
        let isSelected = selected == god
        return Button {
            onSelect(god)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    FlatGreekAvatarView(
                        god: god,
                        size: 56,
                        animated: isSelected,
                        overrideState: isSelected ? showcaseState : nil
                    )
                    .accessibilityHidden(true)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .background(
                                Circle()
                                    .fill(Color(.systemBackground))
                                    .frame(width: 12, height: 12)
                            )
                            .offset(x: 2, y: -2)
                    }
                }
                Text(verbatim: god.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(verbatim: god.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isSelected
                          ? Color.accentColor.opacity(0.16)
                          : Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.clear,
                        lineWidth: 1.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(god.displayName), \(god.title)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var gridNoneButton: some View {
        Button {
            onSelect(nil)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, height: 56)
                Text("None")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Default icon")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: AppLocalized("Default icon")))
        .accessibilityAddTraits(selected == nil ? .isSelected : [])
    }

    // MARK: Strip (BotEditorSheet inline row)

    private var stripBody: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PsycheSpacing.sm) {
                if showsNone {
                    stripNoneButton
                }
                ForEach(FlatGreekGod.allCases) { god in
                    stripButton(god)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func stripButton(_ god: FlatGreekGod) -> some View {
        let isSelected = selected == god
        return Button {
            onSelect(god)
        } label: {
            FlatGreekAvatarView(
                god: god,
                size: 34,
                animated: isSelected,
                overrideState: isSelected ? showcaseState : nil
            )
            .frame(width: 40, height: 40)
            .background(
                RoundedRectangle(cornerRadius: PsycheRadius.control,
                               style: .continuous)
                    .fill(isSelected
                          ? PsycheColors.textAccent.opacity(0.16)
                          : PsycheColors.bgTertiary)
            )
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: god.displayName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var stripNoneButton: some View {
        Button {
            onSelect(nil)
        } label: {
            Text("Default")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 52, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: PsycheRadius.control,
                                   style: .continuous)
                        .fill(PsycheColors.bgTertiary)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: AppLocalized("Default icon")))
    }
}

/// Sheet wrapper used by Soul Settings' "Choose Greek Avatar…" dialog.
struct FlatGreekGodPickerSheet: View {
    let selectedIcon: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FlatGreekGodPicker(
                selected: FlatGreekGod.parse(icon: selectedIcon),
                showsNone: true
            ) { god in
                onPick(god?.iconToken ?? "")
                dismiss()
            }
            .navigationTitle(AppLocalized("Greek Avatars"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
