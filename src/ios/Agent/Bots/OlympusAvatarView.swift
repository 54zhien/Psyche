//
//  OlympusAvatarView.swift
//  Psyche - SwiftUI Canvas renderer for the Olympus Greek avatars.
//
//  The view owns no animation state beyond "when did the current state
//  start": every frame is sampled by OlympusEngine from the timeline date.
//  Motion runs at 15 / 24 / 30 fps depending on display size, and collapses
//  to a representative still when Reduce Motion is on.
//

import SwiftUI

struct OlympusAvatarView: View {
    let god: OlympusGod
    var size: CGFloat
    var state: OlympusAvatarState = .idle
    var animated: Bool = true
    var botId: String? = nil

    @ObservedObject private var activityCenter: OlympusActivityCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stateStart = Date()

    init(
        god: OlympusGod,
        size: CGFloat,
        state: OlympusAvatarState = .idle,
        animated: Bool = true,
        botId: String? = nil
    ) {
        self.god = god
        self.size = size
        self.state = state
        self.animated = animated
        self.botId = botId
        _activityCenter = ObservedObject(wrappedValue: OlympusActivityCenter.shared)
    }

    private var usesMotion: Bool { animated && !reduceMotion }

    /// Explicit `state` wins when there is no owning Bot; otherwise the icon
    /// mirrors that Bot's live Psyche activity (tool calls, approvals, rooms).
    private var resolvedState: OlympusAvatarState {
        guard let botId, !botId.isEmpty else { return state }
        return activityCenter.state(for: botId)
    }

    private var detail: OlympusDetail {
        OlympusDetail.forSize(Double(size))
    }

    private var frameInterval: Double {
        if size < 24 { return 1.0 / 15.0 }
        if size < 48 { return 1.0 / 24.0 }
        return 1.0 / 30.0
    }

    var body: some View {
        Group {
            if usesMotion {
                TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { timeline in
                    canvas(frame: animatedFrame(at: timeline.date))
                }
            } else {
                canvas(frame: OlympusEngine.staticFrame(god: god, state: resolvedState, detail: detail))
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            stateStart = Date()
        }
        // Single-parameter form: this target deploys to iOS 16, where the
        // two-parameter `onChange` (iOS 17+) is unavailable.
        .onChange(of: resolvedState) { _ in
            stateStart = Date()
        }
        .accessibilityHidden(true)
    }

    private func animatedFrame(at date: Date) -> OlympusFrame {
        let elapsed = max(0, date.timeIntervalSince(stateStart))
        return OlympusEngine.frame(
            god: god,
            state: resolvedState,
            time: date.timeIntervalSinceReferenceDate,
            stateTime: elapsed,
            detail: detail
        )
    }

    private func canvas(frame: OlympusFrame) -> some View {
        Canvas { context, canvasSize in
            var ctx = context
            Self.draw(frame, in: &ctx, side: min(canvasSize.width, canvasSize.height))
        }
    }

    private static func draw(_ frame: OlympusFrame, in context: inout GraphicsContext, side: CGFloat) {
        guard side > 0 else { return }
        let canvasScale = side / CGFloat(OlympusEngine.canvasSize)
        context.scaleBy(x: canvasScale, y: canvasScale)

        for group in frame.groups {
            var path = Path()
            for polygon in group.polygons {
                guard let first = polygon.first else { continue }
                path.move(to: CGPoint(x: first.x, y: first.y))
                for point in polygon.dropFirst() {
                    path.addLine(to: CGPoint(x: point.x, y: point.y))
                }
                path.closeSubpath()
            }
            let color = Color(red: group.color.r, green: group.color.g, blue: group.color.b)
            context.fill(path, with: .color(color), style: FillStyle(eoFill: false))
        }
    }
}

/// Picker shown from Soul Settings. BotEditorSheet has its own compact inline
/// strip; this sheet keeps the full Soul page's "Change icon" dialog simple
/// (the emoji picker normalizes every keystroke to one emoji and would erase
/// a `greek:<name>` token).
struct OlympusGodPickerSheet: View {
    let selectedIcon: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 132), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(OlympusGod.allCases) { god in
                            godButton(god)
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

    private func godButton(_ god: OlympusGod) -> some View {
        let selected = OlympusGod.parse(icon: selectedIcon) == god
        return Button {
            onPick(god.iconToken)
            dismiss()
        } label: {
            VStack(spacing: 6) {
                OlympusAvatarView(god: god, size: 84)
                Text(verbatim: god.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(verbatim: god.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(god.displayName), \(god.title)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
