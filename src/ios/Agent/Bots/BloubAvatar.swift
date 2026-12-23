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
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.chatSnapshotRendering) private var snapshot

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let ring = UIColor(ringColor ?? PsycheColors.bgCanvas).resolvedColor(with: traits)
        let width = ringWidth ?? max(1, size * 0.043)
        let style = BloubStyle(id: BloubProfile.identity(botID ?? name), size: size, scale: displayScale,
                               border: ring, width: width)
        Group {
            if !snapshot && !reduceMotion && (live ?? (size >= 40 || activity != .idle)) {
                AnimatedPortrait(style: style, activity: activity, enabled: scene == .active)
            } else {
                Image(uiImage: style.image(face: activity))
                    .resizable()
            }
        }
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
