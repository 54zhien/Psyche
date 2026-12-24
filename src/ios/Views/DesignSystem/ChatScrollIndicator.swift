import SwiftUI
import UIKit

/// Both chat pages place this overlay outside the header and composer fades.
/// Scroll events move only the thumb, without invalidating SwiftUI message rows.
struct ChatScrollIndicator: UIViewRepresentable {
    @MainActor
    final class Source {
        weak var scrollView: UIScrollView? {
            didSet { if oldValue !== scrollView { overlay?.attach(scrollView) } }
        }
        fileprivate weak var overlay: Track?
        var onScrub: (() -> Void)?
        var onScrubEnd: (() -> Void)?
    }

    let source: Source

    func makeUIView(context: Context) -> Track {
        let track = Track(frame: .zero)
        track.source = source
        source.overlay = track
        track.attach(source.scrollView)
        return track
    }

    func updateUIView(_ view: Track, context: Context) {
        view.source = source
        source.overlay = view
        view.attach(source.scrollView)
    }

    static func dismantleUIView(_ view: Track, coordinator: ()) {
        view.attach(nil)
    }

    final class Track: UIView, UIGestureRecognizerDelegate {
        weak var source: Source?
        private let thumb = UIView()
        private weak var scroll: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var originalVisibility = true
        private var scrubStart: (touch: CGFloat, offset: CGFloat)?
        private var lastMovement: CFTimeInterval = 0
        private lazy var scrub: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(dragThumb(_:)))
            recognizer.minimumPressDuration = 0.18
            recognizer.delegate = self
            return recognizer
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            thumb.backgroundColor = UIColor.label.withAlphaComponent(0.48)
            thumb.layer.cornerRadius = 1.5
            thumb.alpha = 0
            addSubview(thumb)
        }

        required init?(coder: NSCoder) { return nil }

        func attach(_ next: UIScrollView?) {
            guard scroll !== next else { return }
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fade), object: nil)
            observation = nil
            scroll?.removeGestureRecognizer(scrub)
            scroll?.showsVerticalScrollIndicator = originalVisibility
            scroll = next
            thumb.alpha = 0
            scrubStart = nil
            guard let next else { return }
            originalVisibility = next.showsVerticalScrollIndicator
            next.showsVerticalScrollIndicator = false
            next.addGestureRecognizer(scrub)
            observation = next.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateThumb() }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateThumb()
        }

        private func geometry(_ scroll: UIScrollView) -> (track: CGRect, range: CGFloat) {
            let inset = scroll.adjustedContentInset
            let viewport = scroll.bounds.inset(by: inset)
            let visible = scroll.convert(viewport, to: self).intersection(bounds)
            return (visible.insetBy(dx: 0, dy: 3), scroll.contentSize.height - viewport.height)
        }

        private func updateThumb() {
            guard let scroll, let window, scroll.window === window else { return }
            if thumb.alpha == 0 && !scroll.isDragging && !scroll.isDecelerating && scrubStart == nil { return }
            let (track, range) = geometry(scroll)
            guard range > 1, !track.isNull, track.height > 24 else {
                thumb.alpha = 0
                return
            }
            let progress = min(1, max(0, (scroll.contentOffset.y + scroll.adjustedContentInset.top) / range))
            let height = max(24, track.height * track.height / (range + track.height))
            thumb.frame = CGRect(x: bounds.maxX - 6, y: track.minY + (track.height - height) * progress,
                                 width: 3, height: height)
            if scroll.isDragging || scroll.isDecelerating || scrubStart != nil {
                lastMovement = CACurrentMediaTime()
                if thumb.alpha != 1 {
                    thumb.layer.removeAllAnimations()
                    thumb.alpha = 1
                    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fade), object: nil)
                    perform(#selector(fade), with: nil, afterDelay: 0.5, inModes: [.common])
                }
            }
        }

        @objc private func fade() {
            let remaining = 0.5 - (CACurrentMediaTime() - lastMovement)
            if scrubStart != nil || scroll?.isTracking == true || remaining > 0 {
                perform(#selector(fade), with: nil, afterDelay: max(0.15, remaining), inModes: [.common])
                return
            }
            UIView.animate(withDuration: 0.25) { self.thumb.alpha = 0 }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            thumb.alpha > 0 && thumb.frame.insetBy(dx: -10, dy: -5).contains(touch.location(in: self))
        }

        @objc private func dragThumb(_ gesture: UILongPressGestureRecognizer) {
            guard let scroll else { return }
            let y = gesture.location(in: self).y
            switch gesture.state {
            case .began:
                scrubStart = (y, scroll.contentOffset.y)
                UISelectionFeedbackGenerator().selectionChanged()
            case .changed:
                guard let start = scrubStart else { return }
                let (track, range) = geometry(scroll)
                let travel = track.height - thumb.frame.height
                guard travel > 0, range > 0 else { return }
                let offset = start.offset + (y - start.touch) * range / travel
                let top = -scroll.adjustedContentInset.top
                scroll.contentOffset.y = min(top + range, max(top, offset))
                source?.onScrub?()
            default:
                if scrubStart != nil { source?.onScrubEnd?() }
                scrubStart = nil
            }
        }
    }
}
