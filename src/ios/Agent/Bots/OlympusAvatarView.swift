//
//  OlympusAvatarView.swift
//  Psyche - SwiftUI Canvas renderer for the Olympus Greek avatars.
//
//  The view owns an OlympusRuntime (state machine + springs) and samples
//  OlympusEngine from a TimelineView. Motion runs at 15 / 24 / 30 fps
//  depending on display size and collapses to a representative still when
//  Reduce Motion is on or `animated` is false.
//
//  Eye holes are cut with a destination-out layer inside the Canvas, then
//  the overlay pass (prop, hands, front decor) is painted on top.
//

import SwiftUI

struct OlympusAvatarView: View {
    let god: OlympusGod
    var size: CGFloat
    /// Simplified preset kept for existing call sites.
    var state: OlympusAvatarState = .idle
    /// Optional full runtime state name (one of the 53 Grok-style states);
    /// when present it takes precedence over `state`.
    var botState: String? = nil
    var animated: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var runtime: OlympusRuntime?

    private var usesMotion: Bool { animated && !reduceMotion }

    private var requestedStateName: String {
        botState ?? state.botStateName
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
            if usesMotion, let runtime {
                TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { timeline in
                    canvas(frame: OlympusEngine.frame(
                        god: god,
                        runtime: runtime,
                        time: timeline.date.timeIntervalSinceReferenceDate,
                        detail: detail
                    ))
                }
            } else {
                canvas(frame: staticFrame)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            let now = Date().timeIntervalSinceReferenceDate
            let rt = OlympusRuntime(state: requestedStateName, at: now)
            rt.setCompact(size < 48)
            runtime = rt
        }
        .onDisappear {
            runtime = nil
        }
        // Single-parameter forms: the app deploys to iOS 16, where the
        // two-parameter `onChange` (iOS 17+) is unavailable.
        .onChange(of: state) { _ in
            syncState()
        }
        .onChange(of: botState) { _ in
            syncState()
        }
        .onChange(of: size) { newSize in
            runtime?.setCompact(newSize < 48)
        }
        .accessibilityHidden(true)
    }

    private var staticFrame: OlympusFrame {
        OlympusEngine.frame(
            god: god,
            stateName: requestedStateName,
            time: 0.6,
            stateTime: 0.6,
            detail: detail
        )
    }

    private func syncState() {
        guard let runtime else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if runtime.stateName != requestedStateName {
            runtime.setState(requestedStateName, at: now)
        }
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

        for group in frame.base {
            fill(group, in: &context)
        }

        if !frame.eyeHoles.isEmpty {
            let holePath = path(for: frame.eyeHoles)
            context.drawLayer { layer in
                layer.blendMode = .destinationOut
                layer.fill(holePath, with: .color(.black))
            }
        }

        for group in frame.overlay {
            fill(group, in: &context)
        }
    }

    private static func fill(_ group: OlympusFrame.FillGroup, in context: inout GraphicsContext) {
        let color = Color(red: group.color.r, green: group.color.g, blue: group.color.b)
        context.fill(path(for: group.polygons), with: .color(color), style: FillStyle(eoFill: false))
    }

    private static func path(for polygons: [OlympusPolygon]) -> Path {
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
                OlympusAvatarView(god: god, size: 84, animated: selected)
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
