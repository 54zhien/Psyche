import SwiftUI
import UIKit

struct BloubAvatar: View {
    let name: String
    let size: CGFloat
    var botID: String? = nil
    var ringColor: Color? = nil
    var ringWidth: CGFloat? = nil
    var keepsRingOnBlack = false
    var activity: BloubActivity = .idle
    var live: Bool? = nil
    var thinkingPose = false
    var shape: BotAvatarShape?
    var expression: BotAvatarExpression?
    var hex: String?
    var playground = false
    var replay = 0
    /// Stacked portraits rest on a single frame, but the same player
    /// handles entering and leaving work without swapping SwiftUI branches.
    var keepsPlayerWhenStill = false
    @State private var hasPlayed = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.chatSnapshotRendering) private var snapshot

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let ring = UIColor(ringColor ?? PsycheColors.bgCanvas).resolvedColor(with: traits)
        let bot = botID.flatMap { BotStore.shared.bot(id: $0) }
        let requestedShape = shape ?? bot?.flatShape ?? .nephele
        let appearance = requestedShape.olympusShape ?? requestedShape
        let color = hex ?? bot?.flatColor ?? appearance.avatarHex
        let black = BloubStyle.isBlack(color)
        let hideRing = black && !keepsRingOnBlack && (ringWidth ?? 0) > 0 && Self.isLightRing(ring)
        let width = hideRing ? 0 : (ringWidth ?? 0)
        // Preserve the full 316-unit viewBox. Small controls reserve less layout
        // space than the transparent orbit margins.
        let canvas = playground ? size : size * 1.34
        let style = BloubStyle(shape: appearance,
                               expression: expression ?? bot?.flatExpression ?? .curious,
                               ink: BloubStyle.color(color),
                               paper: BloubStyle.paper(for: color, dark: scheme == .dark, shape: appearance),
                               size: canvas, scale: displayScale, border: ring, width: width,
                               lightParticles: scheme == .dark && black,
                               contrastEdge: BloubStyle.needsContrastEdge(color, dark: scheme == .dark))
        let playing = live ?? (size >= 40 || activity != .idle)
        // Once a live reply becomes history, let its existing portrait ease
        // to rest. Rows opened as history still use the shared image cache.
        let retained = (keepsPlayerWhenStill || hasPlayed) && appearance.olympusShape != nil
        Group {
            if !snapshot && !reduceMotion && (playing || retained) {
                AnimatedPortrait(style: style, activity: activity, identity: playground ? "" : (botID ?? name),
                                 thinkingPose: thinkingPose, enabled: scene == .active, still: !playing, replay: replay)
                    .onAppear { hasPlayed = true }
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

    private static func isLightRing(_ ring: UIColor) -> Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard ring.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return false }
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.7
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
    let thinkingPose: Bool
    let enabled: Bool
    let still: Bool
    let replay: Int

    func makeUIView(context: Context) -> BloubMotionView { BloubMotionView(frame: .zero) }

    func updateUIView(_ view: BloubMotionView, context: Context) {
        view.update(style: style, activity: activity, identity: identity, thinkingPose: thinkingPose,
                    enabled: enabled, still: still, replay: replay)
    }
}

/// Older Flat portraits use their compact listening pose in the title.
/// Olympus portraits play the same activity as the corresponding message.
struct BloubPillPortrait: View {
    let bot: BotProfile
    let size: CGFloat
    let mode: BloubActivity
    private var thinking: Bool {
        guard bot.flatShape.olympusShape == nil else { return false }
        switch mode {
        case .thinking, .play, .orbit, .hexagon, .swirl, .comet: return true
        default: return false
        }
    }

    var body: some View {
        BloubAvatar(name: bot.name, size: size, botID: bot.id,
                    activity: thinking ? .idle : mode, live: true, thinkingPose: thinking,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
    }
}
