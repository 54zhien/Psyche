import UIKit
import Combine

enum BloubActivity: String, CaseIterable {
    case idle, thinking, wink, wide, alert, notify, exclaim, sleep
    case egg, hexagon, play, orbit, burst, comet, swirl

    var duration: Double {
        [2.4, 2.6, 1.6, 1.8, 2.4, 2.2, 2, 2.4, 1.8, 1.6, 2, 3.4, 2.6, 2.4, 1.3][Self.allCases.firstIndex(of: self)!]
    }
}

/// Shared by the title, visible reply and roster entry for a single session.
/// Published only on a phase change, never for each generated token.
@MainActor
final class BotWorkMotion: ObservableObject {
    static let resting = BotWorkMotion()
    @Published var phase: BloubActivity = .idle
    var observation: AnyCancellable?
    var finish: Task<Void, Never>?
}

struct BloubStyle: Equatable {
    static let palette = ["#0A0A0C", "#8B5E3C", "#E8483F", "#F08A24", "#F0B429", "#3ECF8E",
                          "#2FBFA0", "#3B93F0", "#8B5CF6", "#E152B0", "#A3A3A3", "#F1EFE9"]
    static func color(_ hex: String) -> UIColor {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x8b5cf6
        return UIColor(red: CGFloat((rgb >> 16) & 255)/255, green: CGFloat((rgb >> 8) & 255)/255,
                       blue: CGFloat(rgb & 255)/255, alpha: 1)
    }

    // Same contrast thresholds and sRGB linearisation as Bloub Playground.
    static func luminance(of hex: String) -> Double {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x8b5cf6
        func channel(_ shift: Int) -> Double {
            let x = Double((rgb >> shift) & 255) / 255
            return x <= 0.04045 ? x/12.92 : pow((x + 0.055)/1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    static func paper(for hex: String, dark: Bool) -> UIColor {
        color(luminance(of: hex) > (dark ? 0.12 : 0.4) ? "#222431" : "#F1F3FE")
    }

    /// Preserve the saved paint, even for a black avatar on the dark canvas.
    /// This line follows the original path independently of the group cutout.
    static func edge(for hex: String, dark: Bool) -> UIColor? {
        guard dark, luminance(of: hex) < 0.032 else { return nil }
        return color("#858891")
    }

    let shape: BotAvatarShape
    let expression: BotAvatarExpression
    let ink: UIColor
    let paper: UIColor
    let size: CGFloat
    let scale: CGFloat
    let border: UIColor
    let width: CGFloat
    var edgeInk: UIColor? = nil

    var edgeWidth: CGFloat { min(1.05, max(0.7, size * 0.016)) }
    var particleInk: UIColor { edgeInk == nil ? ink : paper }
}
