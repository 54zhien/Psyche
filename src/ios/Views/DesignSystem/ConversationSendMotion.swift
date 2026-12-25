import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One continuous progress value drives both axes and the destination reveal.
struct ConversationSendMotion {
    static let duration: TimeInterval = 0.36
    private let progress: CGFloat
    let reveal: Double
    let finished: Bool

    init(elapsed: TimeInterval) {
        let t = min(1, max(0, elapsed / Self.duration))
        // Cubic ease-out with a short ease-in at the start.
        let eased = t * t * (3 - 2 * t)
        progress = CGFloat(eased)
        let fade = min(1, max(0, (elapsed - 0.16) / (Self.duration - 0.16)))
        reveal = fade * fade * (3 - 2 * fade)
        finished = elapsed >= Self.duration
    }

    func frame(from source: CGRect, to target: CGRect) -> CGRect {
        if finished { return target }
        let w = source.width + (target.width - source.width) * progress
        let h = source.height + (target.height - source.height) * progress
        let centerX = source.midX + (target.midX - source.midX) * progress
        let centerY = source.midY + (target.midY - source.midY) * progress
        return CGRect(x: centerX - w / 2, y: centerY - h / 2, width: w, height: h)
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
    private var began: CFTimeInterval?
    private var deadline: CFTimeInterval = 0
    @Published private(set) var reveal: Double = 0

    fileprivate init(source: ComposerSendSource, generation: Int, window: UIWindow) {
        self.source = source
        self.generation = generation
        self.window = window
        super.init()
    }

    fileprivate func addText(_ text: String, field: UITextView, window: UIWindow) {
        let frame = field.convert(field.bounds, to: window)
        guard !frame.isEmpty else { return }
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
        guard !previews.isEmpty, source?.isCurrent(generation) == true, window != nil else { return }
        self.messageID = messageID
        Self.pending[messageID] = self
        deadline = CACurrentMediaTime() + 0.85
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFramesPerSecond = 0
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

    fileprivate func connect(_ view: UIView, part: Part) {
        previews[part]?.target = view
    }

    func finish() {
        link?.invalidate()
        link = nil
        if let messageID, Self.pending[messageID] === self {
            Self.pending.removeValue(forKey: messageID)
        }
        for preview in previews.values { preview.view.removeFromSuperview() }
        previews.removeAll()
        if reveal < 1 { reveal = 1 }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window, window.windowScene?.activationState == .foregroundActive,
              source?.isCurrent(generation) == true, !UIAccessibility.isReduceMotionEnabled,
              link.timestamp < deadline else { finish(); return }
        let motion = ConversationSendMotion(elapsed: link.timestamp - (began ?? link.timestamp))
        if motion.finished { finish(); return }
        var visible = false
        for (part, preview) in previews {
            let view = preview.view
            guard let target = preview.target, target.window === window, !target.bounds.isEmpty else {
                // Keep the captured source visible until the new row mounts.
                if began == nil {
                    if view.superview == nil { window.addSubview(view) }
                    view.frame = preview.start
                }
                continue
            }
            var rect = target.convert(target.bounds, to: window)
            guard window.bounds.intersects(rect) else { view.removeFromSuperview(); continue }
            if part == .text {
                rect = rect.insetBy(dx: UserMessageBubbleMetrics.horizontalPadding,
                                    dy: UserMessageBubbleMetrics.verticalPadding)
                // Move the captured layout to the destination's text origin.
                // The destination performs its own layout underneath the fade.
                rect.size = preview.start.size
            }
            guard !rect.isEmpty else { continue }
            visible = true
            if view.superview == nil { window.addSubview(view) }
            let frame = motion.frame(from: preview.start, to: rect)
            view.frame = frame
            view.alpha = 1 - motion.reveal
        }
        if visible, began == nil {
            began = link.timestamp
            deadline = link.timestamp + ConversationSendMotion.duration + 0.15
            // Publish once. SwiftUI interpolates the destination opacity on
            // its own, avoiding a message subtree update on every display tick.
            withAnimation(.easeInOut(duration: ConversationSendMotion.duration - 0.16).delay(0.16)) {
                reveal = 1
            }
        }
    }
}

private struct SendDestinationAnchor: UIViewRepresentable {
    let flight: ConversationSendFlight
    let part: ConversationSendFlight.Part
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        flight.connect(view, part: part)
    }
}

private struct SendingContent: ViewModifier {
    @ObservedObject var flight: ConversationSendFlight
    let part: ConversationSendFlight.Part

    func body(content: Content) -> some View {
        content
            .opacity(flight.reveal)
            .background { SendDestinationAnchor(flight: flight, part: part) }
    }
}

extension View {
    @MainActor @ViewBuilder
    func sendDestination(_ messageID: String?, part: ConversationSendFlight.Part) -> some View {
        if let messageID, let flight = ConversationSendFlight.lookup(id: messageID, part: part) {
            modifier(SendingContent(flight: flight, part: part))
        } else {
            self
        }
    }
}
#endif
