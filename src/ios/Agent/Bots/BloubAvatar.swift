import SwiftUI
import UIKit

struct BloubAvatar: View {
    let name: String
    let size: CGFloat
    var botID: String? = nil
    var ringColor: Color? = nil
    var ringWidth: CGFloat? = nil
    var activity: BloubActivity = .idle
    var live: Bool? = nil
    var shape: BotAvatarShape?
    var expression: BotAvatarExpression?
    var hex: String?
    var playground = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.chatSnapshotRendering) private var snapshot

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let ring = UIColor(ringColor ?? PsycheColors.bgCanvas).resolvedColor(with: traits)
        let bot = botID.flatMap { BotStore.shared.bot(id: $0) }
        let color = hex ?? bot?.flatColor ?? "#8B5CF6"
        let isDark = scheme == .dark
        let paper = (color == "#F1EFE9" || (isDark && color != "#0A0A0C")) ? "#222431" : "#F1F3FE"
        // Preserve the full 316-unit viewBox. Small controls reserve less layout
        // space than the transparent orbit margins.
        let canvas = playground ? size : size * 1.34
        let style = BloubStyle(shape: shape ?? bot?.flatShape ?? .ghost,
                               expression: expression ?? bot?.flatExpression ?? .curious,
                               ink: BloubStyle.color(color), paper: BloubStyle.color(paper),
                               size: canvas, scale: displayScale, border: ring, width: ringWidth ?? 0)
        Group {
            if !snapshot && !reduceMotion && (live ?? (size >= 40 || activity != .idle)) {
                AnimatedPortrait(style: style, activity: activity, enabled: scene == .active)
            } else {
                Image(uiImage: style.image(face: activity))
                    .resizable()
            }
        }
        .frame(width: canvas, height: canvas)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BloubAvatarPreview: View {
    let name: String
    let size: CGFloat
    var botID: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing = false
    @State private var activity = BloubActivity.idle

    var body: some View {
        Button {
            playing.toggle()
        } label: {
            Color.clear.frame(width: size, height: size)
                .overlay { BloubAvatar(name: name, size: size, botID: botID, activity: activity) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? Text("Stop avatar animation") : Text("Preview avatar animation"))
        .task(id: playing) {
            guard playing else { activity = .idle; return }
            for mode in [BloubActivity.wink] + BloubActivity.allCases.filter({ $0 != .wink }) {
                guard !Task.isCancelled else { return }
                activity = mode
                do { try await Task.sleep(for: .seconds(mode.duration)) } catch { return }
            }
            playing = false
        }
        .onChange(of: reduceMotion) { reduced in if reduced { playing = false } }
        .disabled(reduceMotion)
    }
}

private struct AnimatedPortrait: UIViewRepresentable {
    let style: BloubStyle
    let activity: BloubActivity
    let enabled: Bool

    func makeUIView(context: Context) -> BloubMotionView { BloubMotionView(frame: .zero) }

    func updateUIView(_ view: BloubMotionView, context: Context) {
        view.update(style: style, activity: activity, enabled: enabled)
    }
}
