//
//  GrokAvatarView.swift
//  Psyche - SwiftUI Canvas renderer for the original Grok Bot avatars.
//
//  Owns a GrokAvatarController (official runtime + morph springs) and samples
//  GrokEngine from a TimelineView at 15 / 24 / 30 fps depending on size. The
//  frame is drawn flat: every fill is a plain opaque path into the Canvas,
//  with the eyes punched out of the body via an even-odd composite path.
//  When Reduce Motion is on or `animated` is false the view renders a
//  deterministic still instead.
//
//  A supplied `botId` maps live activity through OlympusActivityCenter to one
//  of the 53 official states; without it the avatar stays on `state` (idle).
//

import SwiftUI

struct GrokAvatarView: View {
    let identity: GrokAvatarIdentity
    var size: CGFloat
    /// Explicit state preset used when no `botId` activity is available.
    var state: String = "idle"
    /// Optional full runtime state name; takes precedence over `state`.
    var botState: String? = nil
    var animated: Bool = true
    /// Bot whose live activity state should drive this avatar, if any.
    var botId: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var activityCenter: OlympusActivityCenter
    @State private var controller: GrokAvatarController?

    init(
        identity: GrokAvatarIdentity,
        size: CGFloat,
        state: String = "idle",
        botState: String? = nil,
        animated: Bool = true,
        botId: String? = nil
    ) {
        self.identity = identity
        self.size = size
        self.state = state
        self.botState = botState
        self.animated = animated
        self.botId = botId
        _activityCenter = ObservedObject(wrappedValue: OlympusActivityCenter.shared)
    }

    private var usesMotion: Bool { animated && !reduceMotion }

    private var liveStateName: String? {
        guard let botId, !botId.isEmpty else { return nil }
        return activityCenter.rawState(for: botId)
    }

    private var requestedStateName: String {
        if let live = liveStateName, OlympusStates.state(live) != nil { return live }
        if let botState, OlympusStates.state(botState) != nil { return botState }
        if OlympusStates.state(state) != nil { return state }
        return "idle"
    }

    private var frameInterval: Double {
        if size < 24 { return 1.0 / 15.0 }
        if size < 48 { return 1.0 / 24.0 }
        return 1.0 / 30.0
    }

    /// The official black ink disappears on dark surfaces; switch that one
    /// color to a warm ivory so the cutout eyes stay readable.
    private var inkOverridesBody: Bool {
        colorScheme == .dark && identity.colorway.id == "black"
    }

    var body: some View {
        Group {
            if usesMotion, let controller {
                TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { timeline in
                    canvas(frame: frame(for: controller, at: timeline.date))
                }
            } else {
                canvas(frame: staticFrame)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            installController()
        }
        .onDisappear {
            controller = nil
        }
        .onChange(of: identity) { _ in
            installController()
        }
        // Single-parameter form for iOS 16 compatibility (the app deploys to
        // iOS 16, before the two-parameter onChange gained initial:).
        .onChange(of: requestedStateName) { _ in
            syncState()
        }
        .onChange(of: size) { newSize in
            controller?.setCompact(newSize < 48)
        }
        .accessibilityHidden(true)
    }

    private var staticFrame: GrokFrame {
        GrokEngine.previewFrame(
            identity: identity,
            stateName: requestedStateName,
            time: 0.6,
            displaySize: Double(size)
        )
    }

    private func installController() {
        let now = Date().timeIntervalSinceReferenceDate
        let next = GrokAvatarController(
            identity: identity,
            stateName: requestedStateName,
            at: now,
            displaySize: Double(size)
        )
        next.setCompact(size < 48)
        controller = next
    }

    private func syncState() {
        guard let controller else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if controller.stateName != requestedStateName {
            controller.setState(requestedStateName, at: now)
        }
    }

    private func frame(for controller: GrokAvatarController, at date: Date) -> GrokFrame {
        controller.advance(to: date.timeIntervalSinceReferenceDate)
        return controller.frame()
    }

    private func canvas(frame: GrokFrame) -> some View {
        Canvas { context, canvasSize in
            var ctx = context
            Self.draw(
                frame,
                in: &ctx,
                side: min(canvasSize.width, canvasSize.height),
                inkOverridesBody: inkOverridesBody
            )
        }
    }

    private static let darkInk = GrokRGB(r: 0.95, g: 0.93, b: 0.88)

    private static func draw(
        _ frame: GrokFrame,
        in context: inout GraphicsContext,
        side: CGFloat,
        inkOverridesBody: Bool
    ) {
        guard side > 0 else { return }
        let scale = side / CGFloat(GrokEngine.canvasSize)
        context.scaleBy(x: scale, y: scale)

        for fill in frame.fills {
            let rgb = (inkOverridesBody && fill.color == GrokRGB(r: 0, g: 0, b: 0)) ? darkInk : fill.color
            let color = Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(fill.opacity)
            context.fill(
                path(for: fill.polygons),
                with: .color(color),
                style: FillStyle(eoFill: fill.evenOdd)
            )
        }
    }

    private static func path(for polygons: [[GrokRenderPoint]]) -> Path {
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

/// Full picker for Soul Settings and BotEditorSheet: one animated preview, the
/// 25 official shapes and the 11 official colorways. Every tap reports the new
/// `grok:<shape>:<color>` token through `onPick` immediately.
struct GrokAvatarPickerSheet: View {
    let selectedIcon: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var identity: GrokAvatarIdentity

    init(selectedIcon: String, onPick: @escaping (String) -> Void) {
        self.selectedIcon = selectedIcon
        self.onPick = onPick
        _identity = State(initialValue: GrokAvatarIdentity.parse(icon: selectedIcon) ?? GrokAvatarIdentity(shape: .sphere, colorID: "black"))
    }

    private let shapeColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    preview
                    sectionTitle(AppLocalized("Shape"))
                    LazyVGrid(columns: shapeColumns, spacing: 10) {
                        ForEach(GrokShape.allCases, id: \.self) { shape in
                            shapeButton(shape)
                        }
                    }
                    .padding(.horizontal, 16)

                    sectionTitle(AppLocalized("Color"))
                    colorRow
                }
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(AppLocalized("Grok Avatars"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLocalized("Done")) {
                        onPick(identity.token)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var preview: some View {
        VStack(spacing: 8) {
            GrokAvatarView(identity: identity, size: 132, state: "idle")
                .frame(width: 176, height: 176)
                .background(
                    RoundedRectangle(cornerRadius: 36, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            Text(verbatim: "\(identity.shape.displayName) · \(identity.colorway.displayName)")
                .font(.headline)
                .foregroundStyle(.primary)
            Text(verbatim: identity.token)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
    }

    private func shapeButton(_ shape: GrokShape) -> some View {
        let selected = identity.shape == shape
        let previewIdentity = GrokAvatarIdentity(shape: shape, colorID: identity.colorway.id)
        return Button {
            select(shape: shape)
        } label: {
            VStack(spacing: 4) {
                GrokAvatarView(identity: previewIdentity, size: 40, state: "idle", animated: false)
                    .frame(width: 44, height: 44)
                Text(verbatim: shape.displayName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: shape.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var colorRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(GrokColorways.all) { colorway in
                    colorButton(colorway)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func colorButton(_ colorway: GrokColorway) -> some View {
        let selected = identity.colorway.id == colorway.id
        return Button {
            select(color: colorway)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(Color(red: colorway.body.r, green: colorway.body.g, blue: colorway.body.b))
                        .frame(width: 34, height: 34)
                    if selected {
                        Circle()
                            .strokeBorder(Color(.systemBackground), lineWidth: 2)
                            .frame(width: 28, height: 28)
                    }
                }
                .frame(width: 42, height: 42)
                .background(
                    Circle()
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
                )
                Text(verbatim: colorway.displayName)
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: colorway.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select(shape: GrokShape) {
        identity = GrokAvatarIdentity(shape: shape, colorID: identity.colorway.id)
        onPick(identity.token)
    }

    private func select(color: GrokColorway) {
        identity = GrokAvatarIdentity(shape: identity.shape, colorID: color.id)
        onPick(identity.token)
    }
}
