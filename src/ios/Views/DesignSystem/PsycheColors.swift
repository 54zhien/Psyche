import SwiftUI
import UIKit

enum PsycheUIColors {
    static func dynamic(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1
    ) -> UIColor {
        let lightColor = rgb(light, alpha: lightAlpha)
        let darkColor = rgb(dark, alpha: darkAlpha)
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkColor : lightColor
        }
    }

    private static func rgb(_ value: UInt32, alpha: CGFloat) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    // MARK: - Surfaces

    static let bgCanvas = dynamic(light: 0xFFFFFF, dark: 0x191A1E)
    static let bgCanvasSubtle = dynamic(light: 0xFCFCFC, dark: 0x17181C)
    static let bgPrimary = dynamic(light: 0xFFFFFF, dark: 0x212121)
    static let bgSecondary = dynamic(light: 0xE8E8E8, dark: 0x303030)
    static let bgTertiary = dynamic(light: 0xF3F3F3, dark: 0x414141)
    static let bgElevatedPrimary = dynamic(light: 0xFFFFFF, dark: 0x303030)
    static let bgElevatedSecondary = dynamic(light: 0xF3F3F3, dark: 0x212121)
    static let bgGrouped = dynamic(light: 0xF2F2F7, dark: 0x16171B)
    static let bgGroupedSurface = dynamic(light: 0xFFFFFF, dark: 0x2C2C2E)
    static let bgSystemElevated = dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let bgListIcon = dynamic(light: 0xF9F9F9, dark: 0x181818)
    static let bgUserBubble = dynamic(light: 0x000000, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.13)
    static let bgCodeBlock = dynamic(light: 0xF8F8F8, dark: 0x212121)
    static let bgInlineCode = dynamic(light: 0xF2F2F7, dark: 0x3A3A3C)
    static let bgScrim = dynamic(light: 0xE3E3E3, lightAlpha: 0.50, dark: 0x0D0D0D, darkAlpha: 0.50)
    static let bgProgressTrack = dynamic(light: 0x0D0D0D, lightAlpha: 0.12, dark: 0xFFFFFF, darkAlpha: 0.16)

    // MARK: - Borders and separators

    static let borderLight = dynamic(light: 0x0D0D0D, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.05)
    static let borderDefault = dynamic(light: 0x0D0D0D, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.15)
    static let borderHeavy = dynamic(light: 0x0D0D0D, lightAlpha: 0.15, dark: 0xFFFFFF, darkAlpha: 0.20)
    static let borderInput = dynamic(light: 0xEBEBEB, dark: 0xFFFFFF, darkAlpha: 0.15)
    static let borderListIcon = dynamic(light: 0x0D0D0D, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.12)
    static let separator = dynamic(light: 0xE8E8E8, dark: 0x38383B)

    // MARK: - Text and icons

    static let textPrimary = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let textSecondary = dynamic(light: 0x5D5D5D, dark: 0xCDCDCD)
    static let textTertiary = dynamic(light: 0x8F8F8F, dark: 0xAFAFAF)
    static let textInverse = dynamic(light: 0xFFFFFF, dark: 0x0D0D0D)
    static let textAccent = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let textLink = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let iconPrimary = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let iconSecondary = dynamic(light: 0x5D5D5D, dark: 0xCDCDCD)
    static let iconTertiary = dynamic(light: 0x8F8F8F, dark: 0xAFAFAF)
    static let iconAccent = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let iconDisclosure = dynamic(light: 0x8A8A8E, dark: 0x9F9FA5)

    // MARK: - Interactive

    // Match the launch artwork's gold falloff against the lighter home canvas.
    static let ambientGold = dynamic(light: 0xDDB169, dark: 0xDEAD65)
    // Glass and canvas have independent palettes. Only buttons catch the gold reflection.
    static let glassButtonTint = dynamic(light: 0xB5822D, lightAlpha: 0.33, dark: 0xD7A84F, darkAlpha: 0.40)
    static let glassButtonGold = dynamic(light: 0xD3A64E, dark: 0xE3BE70)
    static let glassButtonLabel = rgb(0x25190C, alpha: 1)
    static let interactivePrimaryBg = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let interactivePrimaryLabel = dynamic(light: 0xFFFFFF, dark: 0x0D0D0D)
    static let interactiveSecondaryBg = dynamic(light: 0xF3F3F3, dark: 0x303030)
    static let interactiveRowPress = dynamic(light: 0xF9F9F9, dark: 0x181818)
    static let interactiveControlDefault = dynamic(light: 0xCDCDCD, dark: 0x414141)
    static let interactiveProgressFill = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)

    // MARK: - Status

    static let statusErrorBg = dynamic(light: 0xFFF0F0, dark: 0x4D100E)
    static let statusErrorText = dynamic(light: 0xFF002A, dark: 0xFF8583)
    static let statusSuccessBg = dynamic(light: 0xD9F4E4, dark: 0x004F1F)
    static let statusSuccessText = dynamic(light: 0x004F1F, dark: 0xEDFAF2)
    static let statusWarningBg = dynamic(light: 0xFFF5F0, dark: 0x4A2206)
    static let statusWarningText = dynamic(light: 0xE25507, dark: 0xFF9E6C)
    static let connectionReady = dynamic(light: 0x1AC27D, dark: 0x1AC27D)
    static let streamingHighlight = dynamic(light: 0x0D0D0D, dark: 0xFFFFFF)
    static let thinkingNeutral = dynamic(light: 0x8F8F8F, dark: 0xAFAFAF)

    // MARK: - Loading

    static let loadingBg = dynamic(light: 0xEFEFF0, dark: 0x303030)
    static let loadingFg = dynamic(light: 0xFFFFFF, dark: 0x424242)

    static let syntaxDefault = PsycheSyntaxColors.defaultText
}

enum PsycheColors {
    // MARK: - Surfaces

    static let bgCanvas = Color(uiColor: PsycheUIColors.bgCanvas)
    static let bgCanvasSubtle = Color(uiColor: PsycheUIColors.bgCanvasSubtle)
    static let bgPrimary = Color(uiColor: PsycheUIColors.bgPrimary)
    static let bgSecondary = Color(uiColor: PsycheUIColors.bgSecondary)
    static let bgTertiary = Color(uiColor: PsycheUIColors.bgTertiary)
    static let bgElevatedPrimary = Color(uiColor: PsycheUIColors.bgElevatedPrimary)
    static let bgElevatedSecondary = Color(uiColor: PsycheUIColors.bgElevatedSecondary)
    static let bgGrouped = Color(uiColor: PsycheUIColors.bgGrouped)
    static let bgGroupedSurface = Color(uiColor: PsycheUIColors.bgGroupedSurface)
    static let bgSystemElevated = Color(uiColor: PsycheUIColors.bgSystemElevated)
    static let bgListIcon = Color(uiColor: PsycheUIColors.bgListIcon)
    static let bgUserBubble = Color(uiColor: PsycheUIColors.bgUserBubble)
    static let bgCodeBlock = Color(uiColor: PsycheUIColors.bgCodeBlock)
    static let bgInlineCode = Color(uiColor: PsycheUIColors.bgInlineCode)
    static let bgScrim = Color(uiColor: PsycheUIColors.bgScrim)
    static let bgProgressTrack = Color(uiColor: PsycheUIColors.bgProgressTrack)

    // MARK: - Borders and separators

    static let borderLight = Color(uiColor: PsycheUIColors.borderLight)
    static let borderDefault = Color(uiColor: PsycheUIColors.borderDefault)
    static let borderHeavy = Color(uiColor: PsycheUIColors.borderHeavy)
    static let borderInput = Color(uiColor: PsycheUIColors.borderInput)
    static let borderListIcon = Color(uiColor: PsycheUIColors.borderListIcon)
    static let separator = Color(uiColor: PsycheUIColors.separator)

    // MARK: - Text and icons

    static let textPrimary = Color(uiColor: PsycheUIColors.textPrimary)
    static let textSecondary = Color(uiColor: PsycheUIColors.textSecondary)
    static let textTertiary = Color(uiColor: PsycheUIColors.textTertiary)
    static let textInverse = Color(uiColor: PsycheUIColors.textInverse)
    static let textAccent = Color(uiColor: PsycheUIColors.textAccent)
    static let textLink = Color(uiColor: PsycheUIColors.textLink)
    static let iconPrimary = Color(uiColor: PsycheUIColors.iconPrimary)
    static let iconSecondary = Color(uiColor: PsycheUIColors.iconSecondary)
    static let iconTertiary = Color(uiColor: PsycheUIColors.iconTertiary)
    static let iconAccent = Color(uiColor: PsycheUIColors.iconAccent)
    static let iconDisclosure = Color(uiColor: PsycheUIColors.iconDisclosure)

    // MARK: - Interactive

    static let glassButtonTint = Color(uiColor: PsycheUIColors.glassButtonTint)
    static let glassButtonGold = Color(uiColor: PsycheUIColors.glassButtonGold)
    static let glassButtonLabel = Color(uiColor: PsycheUIColors.glassButtonLabel)
    static let goldReflection = LinearGradient(stops: [
        .init(color: Color(red: 1, green: 0.95, blue: 0.77).opacity(0.34), location: 0),
        .init(color: Color(red: 1, green: 0.88, blue: 0.59).opacity(0.13), location: 0.22),
        .init(color: Color(red: 0.49, green: 0.30, blue: 0.09).opacity(0.10), location: 0.40),
        .init(color: .clear, location: 0.58),
        .init(color: Color(red: 1, green: 0.94, blue: 0.73).opacity(0.22), location: 0.82),
        .init(color: Color(red: 0.60, green: 0.40, blue: 0.12).opacity(0.12), location: 1)
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let interactivePrimaryBg = Color(uiColor: PsycheUIColors.interactivePrimaryBg)
    static let interactivePrimaryLabel = Color(uiColor: PsycheUIColors.interactivePrimaryLabel)
    static let interactiveSecondaryBg = Color(uiColor: PsycheUIColors.interactiveSecondaryBg)
    static let interactiveRowPress = Color(uiColor: PsycheUIColors.interactiveRowPress)
    static let interactiveControlDefault = Color(uiColor: PsycheUIColors.interactiveControlDefault)
    static let interactiveProgressFill = Color(uiColor: PsycheUIColors.interactiveProgressFill)

    // MARK: - Status

    static let statusErrorBg = Color(uiColor: PsycheUIColors.statusErrorBg)
    static let statusErrorText = Color(uiColor: PsycheUIColors.statusErrorText)
    static let statusSuccessBg = Color(uiColor: PsycheUIColors.statusSuccessBg)
    static let statusSuccessText = Color(uiColor: PsycheUIColors.statusSuccessText)
    static let statusWarningBg = Color(uiColor: PsycheUIColors.statusWarningBg)
    static let statusWarningText = Color(uiColor: PsycheUIColors.statusWarningText)
    static let connectionReady = Color(uiColor: PsycheUIColors.connectionReady)
    static let streamingHighlight = Color(uiColor: PsycheUIColors.streamingHighlight)
    static let thinkingNeutral = Color(uiColor: PsycheUIColors.thinkingNeutral)

    // MARK: - Loading

    static let loadingBg = Color(uiColor: PsycheUIColors.loadingBg)
    static let loadingFg = Color(uiColor: PsycheUIColors.loadingFg)

    static let syntaxDefault = Color(uiColor: PsycheUIColors.syntaxDefault)
}

enum PsycheSyntaxColors {
    static let defaultText = PsycheUIColors.dynamic(light: 0x000000, dark: 0xABB2BF)
    static let keyword = PsycheUIColors.dynamic(light: 0xAA0D91, dark: 0xC678DD)
    static let string = PsycheUIColors.dynamic(light: 0xC41A16, dark: 0x98C379)
    static let comment = PsycheUIColors.dynamic(light: 0x007400, dark: 0x5C6370)
    static let number = PsycheUIColors.dynamic(light: 0x1C00CF, dark: 0xD19A66)
    static let type = PsycheUIColors.dynamic(light: 0x5C2699, dark: 0xE6C07B)
    static let function = PsycheUIColors.dynamic(light: 0x1C00CF, dark: 0x61AEEE)
    static let variable = PsycheUIColors.dynamic(light: 0x3F6E74, dark: 0xD19A66)
    static let attribute = PsycheUIColors.dynamic(light: 0xAA0D91, dark: 0x98C379)
    static let addition = PsycheUIColors.dynamic(light: 0x268A1F, dark: 0x98C379)
    static let deletion = PsycheUIColors.dynamic(light: 0xD73A49, dark: 0xE06C75)
    static let meta = PsycheUIColors.dynamic(light: 0x9B2393, dark: 0x61AEEE)
}

/// Muted foreground tints for session and tool symbols.
enum PsycheCategoryTint {
    case neutral, blue, green, orange, purple, red

    var color: Color { Color(uiColor: uiColor) }

    var uiColor: UIColor {
        switch self {
        case .neutral: PsycheUIColors.iconSecondary
        case .blue: Self.mutedBlue
        case .green: Self.mutedGreen
        case .orange: Self.mutedOrange
        case .purple: Self.mutedPurple
        case .red: Self.mutedRed
        }
    }

    private static let mutedBlue = PsycheUIColors.dynamic(light: 0x425E78, dark: 0x9AB6CF)
    private static let mutedGreen = PsycheUIColors.dynamic(light: 0x456557, dark: 0x9CBDAA)
    private static let mutedOrange = PsycheUIColors.dynamic(light: 0x79573B, dark: 0xCDAE91)
    private static let mutedPurple = PsycheUIColors.dynamic(light: 0x655479, dark: 0xB7A8CB)
    private static let mutedRed = PsycheUIColors.dynamic(light: 0x7D5057, dark: 0xCEA4A9)
}
