import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Normalize the design size before Dynamic Type scaling. Hit areas stay independent.
enum PsycheIconMetrics {
    static let badge: CGFloat = 12
    static let compact: CGFloat = 16
    static let action: CGFloat = 20
    static let prominent: CGFloat = 24

    static func side(_ requested: CGFloat) -> CGFloat {
        switch requested {
        case ..<10: return 8
        case ..<14: return badge
        case ..<17: return compact
        case ..<22: return action
        case ..<27: return prominent
        case ..<36: return 32
        default: return (requested / 8).rounded() * 8
        }
    }
}
