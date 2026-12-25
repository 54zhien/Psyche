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
        // Preserve the full 316-unit viewBox. Small controls reserve less layout
        // space than the transparent orbit margins.
        let canvas = playground ? size : size * 1.34
        let style = BloubStyle(shape: shape ?? bot?.flatShape ?? .ghost,
                               expression: expression ?? bot?.flatExpression ?? .curious,
                               ink: BloubStyle.color(color), paper: BloubStyle.paper(for: color, dark: scheme == .dark),
                               size: canvas, scale: displayScale, border: ring, width: ringWidth ?? 0)
        Group {
            if !snapshot && !reduceMotion && (live ?? (size >= 40 || activity != .idle)) {
                AnimatedPortrait(style: style, activity: activity, identity: botID ?? name,
                                 enabled: scene == .active)
            } else if snapshot {
                Image(uiImage: BloubEngine.Still(style, activity).snapshot()).resizable()
            } else {
                StillPortrait(request: BloubEngine.Still(style, activity))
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

private struct StillPortrait: View {
    let request: BloubEngine.Still
    @State private var result: (request: BloubEngine.Still, image: UIImage)?

    var body: some View {
        Group {
            if let result, result.request == request {
                Image(uiImage: result.image).resizable()
            } else if let image = request.cached {
                Image(uiImage: image).resizable()
            } else {
                Color.clear.task(id: request) {
                    let image = await request.load()
                    if !Task.isCancelled { result = (request, image) }
                }
            }
        }
    }
}

private struct AnimatedPortrait: UIViewRepresentable {
    let style: BloubStyle
    let activity: BloubActivity
    let identity: String
    let enabled: Bool

    func makeUIView(context: Context) -> BloubMotionView { BloubMotionView(frame: .zero) }

    func updateUIView(_ view: BloubMotionView, context: Context) {
        view.update(style: style, activity: activity, identity: identity, enabled: enabled)
    }
}

/// The speaking member's capsule retains its silhouette. The transcript
/// owns the separate three-dot waiting indicator.
struct BloubPillPortrait: View {
    let bot: BotProfile
    let size: CGFloat
    let mode: BloubActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var poseIndex = 0
    private let bodyPoses: [BloubActivity] = [.wide, .wink, .egg, .hexagon]

    private var cyclesBody: Bool {
        guard !reduceMotion else { return false }
        switch mode {
        case .thinking, .play, .orbit, .hexagon, .swirl, .comet: return true
        default: return false
        }
    }

    var body: some View {
        BloubAvatar(name: bot.name, size: size, botID: bot.id,
                    activity: cyclesBody ? bodyPoses[poseIndex] : (mode == .thinking ? .idle : mode), live: true,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
            .task(id: cyclesBody) {
                guard cyclesBody else { poseIndex = 0; return }
                while !Task.isCancelled {
                    let duration = bodyPoses[poseIndex].duration
                    do { try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    poseIndex = (poseIndex + 1) % bodyPoses.count
                }
            }
    }
}
