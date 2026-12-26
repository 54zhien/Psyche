import SwiftUI
import UIKit

/// Shared by the home roster and its Settings stack.
enum HomeGold {
    static let canvasUI = PsycheUIColors.dynamic(light: 0xFFFCF6, dark: 0x141413)
    static let header = pair(0xFFF7DC, 0x2B2419)
    static let ink = pair(0x28241D, 0xFAF6E9)
    static let secondary = pair(0x5D5D58, 0xC2C2BC)
    static let timestamp = pair(0x71716B, 0xA8A8A1)
    static let accent = PsycheColors.glassButtonGold
    static let onGlass = PsycheColors.glassAction
    static let rule = pair(0x765819, 0xEAD6A4).opacity(0.26)
    static let disc = pair(0xFFFDF5, 0x2A2822)
    static let shade = pair(0xF9E9B9, 0x3E3322)

    // The star artwork has its own palette, independent of the action color.
    enum Star {
        static let sweep = Color(red: 244 / 255, green: 206 / 255, blue: 112 / 255)
        static let engraving = HomeGold.pair(0x805C17, 0xF5D27D)
        static let metal = HomeGold.pair(0xD7B567, 0xA68442)
        static let glint = HomeGold.pair(0xFFFEFA, 0xFFF7CE)
        static let rim = HomeGold.pair(0xFFFFFF, 0x867857)
        static let cast = HomeGold.pair(0x83521C, 0x040300)
    }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: PsycheUIColors.dynamic(light: light, dark: dark))
    }
}

/// The flat avatar stays unchanged. The plate behind it also separates
/// cream and near-black custom portraits from a similar canvas.
struct HomePortraitDisc: View {
    let bot: BotProfile?
    var starred = false
    @Environment(\.colorScheme) private var scheme

    private var plate: Color {
        let dark = scheme == .dark
        if let hex = bot?.flatColor {
            let value = BloubStyle.luminance(of: hex)
            if dark && value < 0.045 { return Color(white: 0.59) }
            if !dark && value > 0.78 { return Color(white: 0.48) }
        }
        return HomeGold.disc
    }

    var body: some View {
        if starred {
            Circle()
                .fill(AngularGradient(
                    colors: [HomeGold.Star.metal, HomeGold.Star.glint, HomeGold.disc, HomeGold.Star.metal.opacity(0.48),
                             HomeGold.Star.glint, HomeGold.Star.metal, HomeGold.Star.rim, HomeGold.Star.metal,
                             HomeGold.disc, HomeGold.Star.metal],
                    center: .center, angle: .degrees(130)
                ))
                .shadow(color: HomeGold.Star.cast.opacity(scheme == .dark ? 0.45 : 0.17), radius: 5, y: 3)
                .overlay {
                    Circle()
                        .inset(by: 1.4)
                        .stroke(HomeGold.Star.engraving.opacity(0.46), style: StrokeStyle(lineWidth: 1.35, dash: [0.52, 1.65]))
                }
                .overlay {
                    Circle()
                        .fill(plate)
                        .overlay {
                            Circle().fill(LinearGradient(
                                colors: [HomeGold.Star.rim.opacity(0.27), .clear, HomeGold.shade.opacity(0.68)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                        }
                        .overlay { Circle().strokeBorder(HomeGold.rule, lineWidth: 0.55) }
                        .padding(2.4)
                }
        } else {
            Circle()
                .fill(plate)
                .overlay {
                    if let hex = bot?.flatColor {
                        Circle().fill(Color(uiColor: BloubStyle.color(hex)).opacity(0.07))
                    }
                }
                .overlay { Circle().strokeBorder(HomeGold.rule.opacity(0.6), lineWidth: 0.55) }
        }
    }
}

struct HomeMedallion: ViewModifier {
    let bot: BotProfile?
    let pulse: Date
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swept = false

    func body(content: Content) -> some View {
        content
            .frame(width: HomeDockMetrics.starAvatarSize, height: HomeDockMetrics.starAvatarSize)
            .background { HomePortraitDisc(bot: bot, starred: true) }
            .overlay {
                if !reduceMotion {
                    Circle()
                        .strokeBorder(AngularGradient(
                            colors: [.clear, .clear, .clear, HomeGold.Star.sweep, HomeGold.Star.glint, .clear],
                            center: .center, startAngle: .degrees(0), endAngle: .degrees(120)
                        ), lineWidth: 2.2)
                        .rotationEffect(.degrees(swept ? 70 : -130))
                        .opacity(swept ? 0 : 1)
                        .allowsHitTesting(false)
                        .id(pulse)
                }
            }
            .task(id: pulse) {
                guard !reduceMotion else { return }
                swept = false
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                withAnimation(.easeInOut(duration: 1.25)) { swept = true }
            }
    }
}
