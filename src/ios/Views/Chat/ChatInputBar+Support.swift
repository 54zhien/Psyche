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
    /// System dynamic colours so light and dark mode both get the intended contrast against
    /// `.placeholderText`; matches the orange the message footer's usage capsule already uses.
    var highlightColor: UIColor? {
        switch self {
        case .normal: return nil
        case .warning: return UIColor.systemOrange.withAlphaComponent(0.50)
        case .critical: return UIColor.systemRed.withAlphaComponent(0.60)
        }
    }
}

// MARK: - [T-ipad-floating-keyboard] Docked vs floating keyboard

/// Whether a visible keyboard is docked at the bottom edge of the screen.
enum KeyboardDockRules {
    /// A floating keyboard is at least this tall; the iPad shortcut / assistant bar shown with a hardware
    /// keyboard is far shorter and keeps the normal avoidance (it sits at the bottom and would otherwise
    /// cover the composer).
    static let minFloatingHeight: CGFloat = 120

    /// `keyboardFrame` and `screenBounds` in screen coordinates (the keyboard-notification end frame and
    /// the screen's bounds).
    static func isUndocked(keyboardFrame f: CGRect, screenBounds s: CGRect) -> Bool {
        guard !f.isEmpty, f.minY < s.maxY - 1, f.intersects(s) else { return false }
        let touchesBottom = f.maxY >= s.maxY - 1
        let fullWidth = f.width >= s.width - 1
        if touchesBottom && fullWidth { return false }
        if !touchesBottom { return true }
        return f.height >= minFloatingHeight
    }
}
