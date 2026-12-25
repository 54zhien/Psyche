import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One continuous progress value drives both axes and the destination reveal.
struct ConversationSendMotion {
    static let duration: TimeInterval = 0.39
    static let handoff: TimeInterval = 0.30
    static let targetWait: TimeInterval = 0.16

    /// Start only after the previews are laid out. A delayed first raster or
    /// a missed vsync must not consume the flight before the user sees it.
    struct FrameClock {
        private(set) var elapsed: TimeInterval = 0
        private var previous: TimeInterval?
        var started: Bool { previous != nil }

        mutating func start(at time: TimeInterval) { previous = time }

        mutating func sample(at time: TimeInterval) -> ConversationSendMotion {
            if let previous, time > previous {
                elapsed += min(time - previous, 1.0 / 30)
                self.previous = time
            }
            return ConversationSendMotion(elapsed: elapsed)
        }
    }

    private let horizontal: CGFloat
    private let vertical: CGFloat
    let scale: CGFloat
    let bubbleMix: CGFloat
    let reveal: Double
    let finished: Bool

    init(elapsed: TimeInterval) {
        let t = min(1, max(0, elapsed / Self.duration))
        // Independent, critically damped axes. The message gathers to the
        // outgoing edge first, then settles vertically with the list.
        func travel(_ rate: Double) -> CGFloat {
            let x = t * rate
            return CGFloat((1 - (1 + x) * exp(-x)) / (1 - (1 + rate) * exp(-rate)))
        }
        func ramp(_ start: Double, _ end: Double) -> Double {
            let p = min(1, max(0, (elapsed - start) / (end - start)))
            return p * p * (3 - 2 * p)
        }
        horizontal = travel(9.2)
        vertical = travel(6.1)
        scale = 1 - 0.045 * CGFloat(ramp(0, 0.082) * (1 - ramp(0.082, 0.29)))
        bubbleMix = CGFloat(ramp(0.018, 0.145))
        reveal = ramp(Self.handoff, Self.duration)
        finished = elapsed >= Self.duration
    }

    func frame(from source: CGRect, to target: CGRect) -> CGRect {
        if finished { return target }
        let w = source.width + (target.width - source.width) * vertical
        let h = source.height + (target.height - source.height) * vertical
        let x = source.minX + (target.minX - source.minX) * horizontal
        let y = source.minY + (target.minY - source.minY) * vertical
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The bottom line of the visible draft and the bottom line in its
    /// outgoing bubble stay registered, even when their line wraps differ.
    func textFrames(from source: CGRect, to bubble: CGRect, inset: CGSize) -> (draft: CGRect, bubble: CGRect) {
        let x = source.minX + (bubble.minX + inset.width - source.minX) * horizontal
        let y = source.maxY + (bubble.maxY - inset.height - source.maxY) * vertical
        let draft = CGRect(x: x, y: y - source.height * scale,
                           width: source.width * scale, height: source.height * scale)
        let result = CGRect(x: x - inset.width * scale, y: y - (bubble.height - inset.height) * scale,
                            width: bubble.width * scale, height: bubble.height * scale)
        return (draft, finished ? bubble : result)
    }
}

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit

/// Per-composer origin views, not global screen coordinates. The thumbnail is
/// the small image already decoded for the chip. Never read the file on send.
@MainActor
final class ComposerSendSource {
    fileprivate weak var field: UIView?
    fileprivate let tiles = NSMapTable<NSUUID, ComposerSendOrigin.Anchor>.strongToWeakObjects()
    private var generation = 0

    /// The text view supplies its own rendered text, including line breaks,
    /// mentions, the current scroll position and the configured font.
    func attach(_ textView: UITextView) { field = textView }

    func capture(text: String, files: [UUID]) -> ConversationSendFlight? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        let anchors = files.map { tiles.object(forKey: $0 as NSUUID) }
        guard let window = field?.window ?? anchors.compactMap({ $0?.window }).first else { return nil }
        let flight = ConversationSendFlight(source: self, generation: generation, window: window)
        if let field = field as? UITextView, field.window === window, !text.isEmpty {
            flight.addText(text, field: field, window: window)
        }
        for (index, anchor) in anchors.enumerated() {
            guard let anchor, anchor.window === window else { continue }
            flight.addFile(index, image: anchor.preview, name: anchor.name,
                           frame: anchor.convert(anchor.bounds, to: window))
        }
        return flight
    }

    func cancel() {
        generation &+= 1
        ConversationSendFlight.cancel(from: self)
    }

    fileprivate func isCurrent(_ value: Int) -> Bool { generation == value }
}

struct ComposerSendOrigin: UIViewRepresentable {
    let source: ComposerSendSource
    var file: UUID?
    var preview: UIImage?
    var name = ""

    final class Anchor: UIView {
        var preview: UIImage?
        var name = ""
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        if let file {
            view.preview = preview
            view.name = name
            source.tiles.setObject(view, forKey: file as NSUUID)
        } else {
            source.field = view
        }
    }
}

/// A table/collection cell clips its children, and may be remounted as local
/// attachment metadata arrives. Animate lightweight, non-interactive previews
/// in the originating window, following the actual row through those changes.
@MainActor
final class ConversationSendFlight: NSObject, ObservableObject {
    enum Part: Hashable { case text, file(Int) }

    @MainActor private final class Preview {
        let start: CGRect
        let view: UIView
        weak var target: UIView?
        var lastFrame: CGRect?
        var bubble: UIImageView?
        var render: (@MainActor (CGSize) -> UIImage?)?
        var attemptedRender = false

        func remove() {
            view.removeFromSuperview()
            bubble?.removeFromSuperview()
        }

        func mountBubble(in window: UIWindow, size: CGSize) {
            guard !attemptedRender, let render else { return }
            attemptedRender = true
            self.render = nil
            // Do not rasterize a whole document for a single send.
            guard size.width <= window.bounds.width, size.height <= window.bounds.height,
                  size.width * size.height <= 160_000, let image = render(size) else { return }
            let imageView = UIImageView(image: image)
            imageView.contentMode = .scaleToFill
            imageView.accessibilityIdentifier = "chat.send.bubblePreview"
            imageView.isUserInteractionEnabled = false
            imageView.accessibilityElementsHidden = true
            imageView.isAccessibilityElement = false
            bubble = imageView
        }

        init(_ view: UIView, at frame: CGRect) {
            self.start = frame
            self.view = view
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.isAccessibilityElement = false
        }
    }

    private static var pending: [String: ConversationSendFlight] = [:]
    private weak var source: ComposerSendSource?
    private let generation: Int
    private weak var window: UIWindow?
    private var previews: [Part: Preview] = [:]
    private var messageID: String?
    private var link: CADisplayLink?
    private var clock = ConversationSendMotion.FrameClock()
    private var deadline: CFTimeInterval = 0
    @Published private(set) var reveal: Double = 0

    fileprivate init(source: ComposerSendSource, generation: Int, window: UIWindow) {
        self.source = source
        self.generation = generation
        self.window = window
        super.init()
    }

    fileprivate func addText(_ text: String, field: UITextView, window: UIWindow) {
        guard !field.bounds.isEmpty else { return }
        let frame = Self.renderedFrame(field, in: window)
        guard !frame.isEmpty, window.bounds.intersects(frame) else { return }
        let view: UIView
        if let snapshot = field.snapshotView(afterScreenUpdates: false) {
            view = snapshot
        } else {
            // Some transitions do not provide a snapshot. Preserve the text
            // attributes and top alignment for that frame as a fallback.
            let label = UILabel()
            label.attributedText = field.attributedText
            label.font = field.font
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.textAlignment = field.textAlignment
            label.textColor = field.textColor
            view = label
        }
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.accessibilityIdentifier = "chat.send.textPreview"
        previews[.text] = Preview(view, at: frame)
    }

    fileprivate func addFile(_ index: Int, image: UIImage?, name: String, frame: CGRect) {
        guard !frame.isEmpty, let window, window.bounds.intersects(frame) else { return }
        let tile: UIView
        if let image {
            let photo = UIImageView(image: image)
            photo.contentMode = .scaleAspectFill
            tile = photo
        } else {
            let file = UILabel()
            file.text = name
            file.numberOfLines = 2
            file.textAlignment = .center
            file.font = .preferredFont(forTextStyle: .caption2)
            file.lineBreakMode = .byTruncatingMiddle
            file.backgroundColor = .secondarySystemBackground
            tile = file
        }
        tile.layer.cornerCurve = .continuous
        tile.layer.cornerRadius = 12
        tile.clipsToBounds = true
        previews[.file(index)] = Preview(tile, at: frame)
    }

    /// Register only a particular new local message. History, reloaded rows
    /// and simultaneous identical sends cannot consume each other's animation.
    func register(messageID: String) {
        guard !previews.isEmpty, source?.isCurrent(generation) == true, let window else { return }
        // Bridge the same transaction that clears the composer. Waiting for
        // the first display-link callback here leaves an empty frame.
        for preview in previews.values {
            preview.view.frame = preview.start
            window.addSubview(preview.view)
        }
        self.messageID = messageID
        Self.pending[messageID] = self
        deadline = CACurrentMediaTime() + ConversationSendMotion.targetWait
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        let refresh = Float(window.screen.maximumFramesPerSecond)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    fileprivate static func lookup(id: String, part: Part) -> ConversationSendFlight? {
        guard let flight = pending[id], flight.previews[part] != nil else { return nil }
        return flight
    }

    fileprivate static func cancel(from source: ComposerSendSource) {
        for flight in Array(pending.values) where flight.source === source { flight.finish() }
    }

    fileprivate func connect(_ view: UIView, part: Part, render: (@MainActor (CGSize) -> UIImage?)?) {
        guard let preview = previews[part] else { return }
        preview.target = view
        if !preview.attemptedRender { preview.render = render }
    }

    /// During an animated keyboard or list inset update, UIView.convert reports
    /// the final model geometry. Sample both ends in the same presentation tree.
    private static func renderedFrame(_ view: UIView, in window: UIWindow) -> CGRect {
        if let layer = view.layer.presentation(), layer.superlayer != nil,
           let root = window.layer.presentation(), !layer.bounds.isEmpty {
            let frame = layer.convert(layer.bounds, to: root)
            if !frame.isNull, !frame.isInfinite, !frame.isEmpty { return frame }
        }
        return view.convert(view.bounds, to: window)
    }

    func finish() {
        link?.invalidate()
        link = nil
        if let messageID, Self.pending[messageID] === self {
            Self.pending.removeValue(forKey: messageID)
        }
        for preview in previews.values { preview.remove() }
        previews.removeAll()
        if reveal < 1 { reveal = 1 }
    }

    // A very long message may exceed the bitmap budget. Let its live row
    // appear immediately instead of pulling a cropped draft across the screen.
    private func dissolve(in window: UIWindow) {
        link?.invalidate()
        link = nil
        for preview in previews.values {
            let view = preview.view
            if view.superview == nil { window.addSubview(view) }
            view.frame = preview.start
        }
        let duration = 0.15
        withAnimation(.easeOut(duration: duration)) { reveal = 1 }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            for preview in self.previews.values { preview.view.alpha = 0 }
        } completion: { _ in
            self.finish()
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window, window.windowScene?.activationState == .foregroundActive,
              source?.isCurrent(generation) == true, !UIAccessibility.isReduceMotionEnabled,
              link.timestamp < deadline else { finish(); return }
        let motion = clock.sample(at: link.timestamp)
        if motion.finished { finish(); return }
        var visible = false
        for (part, preview) in previews {
            let view = preview.view
            if let target = preview.target, target.window === window, !target.bounds.isEmpty {
                let rect = Self.renderedFrame(target, in: window)
                guard !rect.isEmpty, window.bounds.intersects(rect) else {
                    preview.lastFrame = nil
                    preview.remove()
                    continue
                }
                preview.lastFrame = rect
                if part == .text {
                    preview.mountBubble(in: window, size: target.bounds.size)
                    if preview.bubble == nil, !clock.started {
                        dissolve(in: window)
                        return
                    }
                }
            }
            // Keep moving toward the last observed frame during a cell remount.
            // Never wait with an invisible row after the source preview is gone.
            guard let rect = preview.lastFrame else {
                if clock.started { preview.remove() }
                continue
            }
            visible = true
            if view.superview == nil { window.addSubview(view) }
            let opacity = CGFloat(1 - motion.reveal)
            if part == .text {
                let padding = CGSize(width: UserMessageBubbleMetrics.horizontalPadding,
                                     height: UserMessageBubbleMetrics.verticalPadding)
                let frames = motion.textFrames(from: preview.start, to: rect, inset: padding)
                view.frame = frames.draft
                if let bubble = preview.bubble {
                    if bubble.superview == nil { window.addSubview(bubble) }
                    bubble.frame = frames.bubble
                    bubble.alpha = opacity * motion.bubbleMix
                    view.alpha = opacity * (1 - motion.bubbleMix)
                } else {
                    view.alpha = opacity
                }
            } else {
                view.frame = motion.frame(from: preview.start, to: rect)
                view.alpha = opacity
            }
        }
        if visible, !clock.started {
            let ready = CACurrentMediaTime()
            clock.start(at: ready)
            deadline = ready + 1.5
        }
        // Drive the live row from displayed progress, not a second delay
        // measured from the start of an expensive layout pass.
        if reveal == 0, clock.elapsed >= ConversationSendMotion.handoff {
            let remaining = ConversationSendMotion.duration - clock.elapsed
            withAnimation(.easeInOut(duration: remaining)) { reveal = 1 }
        }
    }
}

private struct SendDestinationAnchor: UIViewRepresentable {
    let flight: ConversationSendFlight
    let part: ConversationSendFlight.Part
    let renderer: (@MainActor (CGSize, EnvironmentValues) -> UIImage?)?
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        if let renderer {
            let environment = context.environment
            flight.connect(view, part: part) { size in renderer(size, environment) }
        } else {
            flight.connect(view, part: part, render: nil)
        }
    }
}

private struct SendingContent: ViewModifier {
    @ObservedObject var flight: ConversationSendFlight
    let part: ConversationSendFlight.Part
    let renderer: (@MainActor (CGSize, EnvironmentValues) -> UIImage?)?

    func body(content: Content) -> some View {
        content
            .opacity(flight.reveal)
            .background { SendDestinationAnchor(flight: flight, part: part, renderer: renderer) }
    }
}

extension View {
    @MainActor @ViewBuilder
    func sendDestination(_ messageID: String?, part: ConversationSendFlight.Part) -> some View {
        if let messageID, let flight = ConversationSendFlight.lookup(id: messageID, part: part) {
            if part == .text {
                modifier(SendingContent(flight: flight, part: part) { size, environment in
                    // Render just the final text bubble once. This preserves its actual
                    // SwiftUI font, line wrapping, mentions and neighboring corners.
                    let renderer = ImageRenderer(content: self
                        .environment(\.colorScheme, environment.colorScheme)
                        .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
                        .environment(\.layoutDirection, environment.layoutDirection)
                        .environment(\.displayScale, environment.displayScale))
                    renderer.proposedSize = ProposedViewSize(size)
                    renderer.scale = environment.displayScale
                    return renderer.uiImage
                })
            } else {
                modifier(SendingContent(flight: flight, part: part, renderer: nil))
            }
        } else {
            self
        }
    }
}
#endif
