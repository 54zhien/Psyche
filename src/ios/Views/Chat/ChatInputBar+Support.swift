import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - UIView helpers (local copy for cross-file access)

extension UIView {
    var chatInputBarNearestViewController: UIViewController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }
}

// MARK: - [T-ios-context-usage-hint] Tier colours for the placeholder line

extension ContextUsage.Tier {
    /// System dynamic colours so light and dark mode both get the intended
    /// contrast against `.placeholderText`; matches the orange the message
    /// footer's usage capsule already uses.
    ///
    /// Toned down with an alpha rather than a custom hex: the alpha is applied
    /// at draw time over the composer's own surface, so the colour tracks the
    /// light/dark appearance the way `.placeholderText` next to it does, and
    /// it stays a recognisable system red/orange — just no longer at full
    /// strength, which on device read as shouting inside a placeholder line.
    /// Red keeps a slightly lower alpha than orange because it is the more
    /// saturated hue; it still reads as the more urgent of the two.
    var highlightColor: UIColor? {
        switch self {
        case .normal: return nil
        // Orange is the lighter hue, so it needs the lower alpha to sit at the
        // same restraint as the red — on device 0.65 still read brighter than
        // the 0.60 red beside it.
        case .warning: return UIColor.systemOrange.withAlphaComponent(0.50)
        case .critical: return UIColor.systemRed.withAlphaComponent(0.60)
        }
    }
}

// MARK: - [T-ipad-floating-keyboard] Docked vs floating keyboard

/// Whether a visible keyboard is docked at the bottom edge of the screen.
/// iPad keyboards can float (the mini keyboard, dragged anywhere) or be
/// undocked / split; SwiftUI's keyboard avoidance still lifted the composer by
/// a docked keyboard's height then, leaving an empty band under it.
enum KeyboardDockRules {
    /// A floating keyboard is at least this tall; the iPad shortcut / assistant
    /// bar shown with a hardware keyboard is far shorter and keeps the normal
    /// avoidance (it sits at the bottom and would otherwise cover the composer).
    static let minFloatingHeight: CGFloat = 120

    /// `keyboardFrame` and `screenBounds` in screen coordinates (the
    /// keyboard-notification end frame and the screen's bounds).
    static func isUndocked(keyboardFrame f: CGRect, screenBounds s: CGRect) -> Bool {
        // Hidden or moving off screen: not a keyboard to lay out around.
        guard !f.isEmpty, f.minY < s.maxY - 1, f.intersects(s) else { return false }
        let touchesBottom = f.maxY >= s.maxY - 1
        let fullWidth = f.width >= s.width - 1
        if touchesBottom && fullWidth { return false }   // docked
        if !touchesBottom { return true }                 // undocked / split, or floating mid-screen
        // Narrow and at the bottom: a floating keyboard dragged down, or the
        // small shortcut bar. Only the former counts.
        return f.height >= minFloatingHeight
    }
}
