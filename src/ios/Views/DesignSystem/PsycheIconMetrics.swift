import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Normalize the design size before Dynamic Type scaling. Hit areas stay independent.
enum PsycheIconMetrics {
    static let decoration: CGFloat = 8
    static let badge: CGFloat = 14
    static let compact: CGFloat = 16
    static let inline: CGFloat = 18
    static let menu: CGFloat = 20
    static let action: CGFloat = 22
    static let prominent: CGFloat = 24
    static let file = prominent
    static let emptyState: CGFloat = 32
    static let result: CGFloat = 44

    static func defaultSide(for name: String) -> CGFloat {
        switch name {
        case "chevron.left", "chevron.backward":
            return prominent
        case "chevron.right", "chevron.forward", "chevron.down", "chevron.up", "chevron.up.chevron.down":
            return compact
        default:
            return action
        }
    }

    static func side(_ requested: CGFloat) -> CGFloat {
        switch requested {
        case ..<10: return decoration
        case ..<15: return badge
        case ..<17: return compact
        case ..<19: return inline
        case ..<21: return menu
        case ..<23: return action
        case ..<27: return prominent
        default: return requested // Respect explicit sizes on previews and media controls.
        }
    }
}
