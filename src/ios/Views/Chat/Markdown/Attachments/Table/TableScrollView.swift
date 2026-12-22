//
//  TableScrollView.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

/// UIScrollView subclass that re-resolves its `layer.borderColor` whenever the active trait collection
/// changes.
final class TableScrollView: UIScrollView, UIScrollViewDelegate {
    /// Closure called every time the trait collection changes; should return a CGColor resolved for the
    /// supplied trait collection.
    var borderColorProvider: ((UITraitCollection) -> CGColor)?

    /// One-shot callback fired when a user scroll interaction fully ends (finger lifted with no momentum,
    /// or deceleration settled).
    var onInteractionEnded: (() -> Void)?

    /// Reports every USER-driven offset change (finger down or momentum) so the owning TableAttachment can
    /// persist the position across streaming rebuilds.
    var onUserScroll: ((CGPoint) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isTracking || isDragging || isDecelerating {
            onUserScroll?(contentOffset)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { fireInteractionEnded() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        fireInteractionEnded()
    }

    private func fireInteractionEnded() {
        guard let callback = onInteractionEnded else { return }
        onInteractionEnded = nil
        callback()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyBorderColorForCurrentTraits()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyBorderColorForCurrentTraits()
    }

    func applyBorderColorForCurrentTraits() {
        guard let provider = borderColorProvider else { return }
        layer.borderColor = provider(traitCollection)
    }
}

/// Minimal UITextView subclass for table cells with tappable links.
