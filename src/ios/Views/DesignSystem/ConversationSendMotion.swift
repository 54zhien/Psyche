import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The first part of a send moves across the composer. The vertical rise
/// follows slightly later. Both channels settle without an overshoot.
struct ConversationSendMotion {
    private let horizontal: CGFloat
    private let vertical: CGFloat
    let reveal: Double
    let finished: Bool

    init(elapsed: TimeInterval) {
        let duration = 0.42
        let x = min(1, max(0, elapsed / duration))
        let y = min(1, max(0, (elapsed - 0.045) / (duration - 0.045)))
        horizontal = CGFloat(1 - pow(1 - x, 5))
        vertical = CGFloat(1 - pow(1 - y, 4))
        let fade = min(1, max(0, (elapsed - 0.16) / 0.22))
        reveal = fade * fade * (3 - 2 * fade)
        finished = elapsed >= duration
    }

    func frame(from source: CGRect, to target: CGRect) -> CGRect {
        if finished { return target }
        let w = source.width + (target.width - source.width) * vertical
        let h = source.height + (target.height - source.height) * vertical
        let centerX = source.midX + (target.midX - source.midX) * horizontal
        let centerY = source.midY + (target.midY - source.midY) * vertical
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

    func capture(text: String, files: [UUID]) -> ConversationSendFlight? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        let anchors = files.map { tiles.object(forKey: $0 as NSUUID) }
        guard let window = field?.window ?? anchors.compactMap({ $0?.window }).first else { return nil }
        let flight = ConversationSendFlight(source: self, generation: generation, window: window)
        if let field, field.window === window, !text.isEmpty {
            flight.addText(text, field: field.convert(field.bounds, to: window))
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

    fileprivate func addText(_ text: String, field: CGRect) {
        guard !field.isEmpty else { return }
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.text = String(text.prefix(512))
        label.numberOfLines = 5
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .label
        let size = label.sizeThatFits(CGSize(width: field.width, height: field.height))
        let height = min(field.height, size.height)
        previews[.text] = Preview(label, at: CGRect(x: field.minX, y: field.midY - height / 2,
                                                    width: min(field.width, size.width), height: height))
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
                view.removeFromSuperview()
                continue
            }
            var rect = target.convert(target.bounds, to: window)
            guard window.bounds.intersects(rect) else { view.removeFromSuperview(); continue }
            if part == .text {
                rect = rect.insetBy(dx: UserMessageBubbleMetrics.horizontalPadding,
                                    dy: UserMessageBubbleMetrics.verticalPadding)
                // Cap the moving preview for a long or scrolled draft. The
                // real cell is already typeset at its final width below it.
                rect.size.height = min(rect.height, preview.start.height)
            }
            guard !rect.isEmpty else { continue }
            visible = true
            if view.superview == nil { window.addSubview(view) }
            let frame = motion.frame(from: preview.start, to: rect)
            if part == .text {
                // Keep the text at the composer's line breaks during flight.
                view.frame = CGRect(origin: frame.origin, size: preview.start.size)
            } else {
                view.frame = frame
            }
            view.alpha = 1 - motion.reveal
        }
        if visible, began == nil {
            began = link.timestamp
            deadline = link.timestamp + 0.65
        }
        if reveal != motion.reveal { reveal = motion.reveal }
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
