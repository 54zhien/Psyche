import UIKit

enum BloubActivity: String, CaseIterable {
    case idle, thinking, wink, wide, alert, notify, exclaim, sleep
    case egg, hexagon, play, orbit, burst, comet, swirl

    var duration: Double {
        [2.4, 2.6, 1.6, 1.8, 2.4, 2.2, 2, 2.4, 1.8, 1.6, 2, 3.4, 2.6, 2.4, 1.3][Self.allCases.firstIndex(of: self)!]
    }
}

struct BloubStyle: Equatable {
    static let palette = ["#0A0A0C", "#8B5E3C", "#E8483F", "#F08A24", "#F0B429", "#3ECF8E",
                          "#2FBFA0", "#3B93F0", "#8B5CF6", "#E152B0", "#A3A3A3", "#F1EFE9"]
    static func color(_ hex: String) -> UIColor {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x8b5cf6
        return UIColor(red: CGFloat((rgb >> 16) & 255)/255, green: CGFloat((rgb >> 8) & 255)/255,
                       blue: CGFloat(rgb & 255)/255, alpha: 1)
    }

    let shape: BotAvatarShape
    let expression: BotAvatarExpression
    let ink: UIColor
    let paper: UIColor
    let size: CGFloat
    let scale: CGFloat
    let border: UIColor
    let width: CGFloat

    func image(face: BloubActivity) -> UIImage {
        BloubEngine.still(self, face)
    }
}
