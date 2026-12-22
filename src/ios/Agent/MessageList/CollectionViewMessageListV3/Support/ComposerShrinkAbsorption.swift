//
//  ComposerShrinkAbsorption.swift
//  Psyche
//

import CoreGraphics

/// The composer's height as layout last reported it - not debounced.
final class ComposerLiveHeight {
    private(set) var value: CGFloat = 0
    /// Called after `value` changed.
    var onChange: (() -> Void)?

    func report(_ height: CGFloat) {
        guard height > 0, abs(height - value) > 0.5 else { return }
        value = height
        onChange?()
    }
}

/// Which part of a composer shrink that the debounce has not committed yet has already been taken out
/// of the list's bottom inset.
struct ComposerShrinkAbsorption {
    /// The debounced composer height the list's base inset is built from.
    private(set) var committed: CGFloat = 0
    /// Points of a not-yet-committed shrink already removed from the inset.
    private(set) var absorbed: CGFloat = 0

    /// The debounced height as the list sees it on every update.
    mutating func noteCommitted(_ height: CGFloat) {
        guard abs(height - committed) > 0.5 else { return }
        committed = height
        absorbed = 0
    }

    /// Shrink the composer has reported and no row has consumed yet.
    func pending(live: CGFloat) -> CGFloat {
        guard live > 0 else { return 0 }
        return max(0, committed - live - absorbed)
    }

    /// A pin is about to scroll the content up by `reach`.
    mutating func absorb(live: CGFloat, reach: CGFloat) -> CGFloat {
        let take = min(pending(live: live), reach)
        guard take > 0.5 else { return 0 }
        absorbed += take
        return take
    }

    /// The live height changed.
    mutating func release(live: CGFloat) -> CGFloat {
        let allowed = live > 0 ? max(0, committed - live) : 0
        guard absorbed > allowed + 0.5 else { return 0 }
        let give = absorbed - allowed
        absorbed = allowed
        return give
    }
}
