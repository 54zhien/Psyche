//
//  MarkdownTheme.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Custom Attributed String Keys

extension NSAttributedString.Key {
    static let inlineCodeBackground = NSAttributedString.Key("psycheInlineCodeBackground")
    static let inlineCodeText = NSAttributedString.Key("psycheInlineCodeText")
    static let blockquoteDepth = NSAttributedString.Key("psycheBlockquoteDepth")
}

// MARK: - SelectableMarkdownTheme

/// Shared by the theme, layout manager, and table cells.
let psycheInlineCodeBackgroundColor = PsycheUIColors.bgInlineCode

/// Mirrors the `.psycheChat` MarkdownUI theme using UIKit types.
struct SelectableMarkdownTheme {
    let baseFontSize: CGFloat
    let codeBlockCornerRadius = PsycheRadius.control
    let inlineCodeCornerRadius: CGFloat = 5

    init(baseFontSize: CGFloat? = nil) {
        self.baseFontSize = baseFontSize ?? 16.5
    }

    var baseFont: UIFont { .systemFont(ofSize: baseFontSize) }
    var labelColor: UIColor { .label }
    var secondaryLabelColor: UIColor { .secondaryLabel }
    var accentColor: UIColor { .systemOrange }
    var linkColor: UIColor { PsycheUIColors.textLink }
    var codeBlockBackground: UIColor { PsycheUIColors.bgCodeBlock }
    var codeBlockTextColor: UIColor { PsycheUIColors.syntaxDefault }
    var inlineCodeBackground: UIColor { psycheInlineCodeBackgroundColor }
    var inlineCodeColor: UIColor { .systemOrange }
    var blockquoteBarColor: UIColor { PsycheUIColors.borderHeavy }
    var tableBorderColor: UIColor { PsycheUIColors.borderDefault }

    func headingFont(level: Int) -> UIFont {
        let size: CGFloat
        let weight: UIFont.Weight
        switch level {
        case 1: size = baseFontSize * 1.5; weight = .bold
        case 2: size = baseFontSize * 1.3; weight = .bold
        case 3: size = baseFontSize * 1.15; weight = .semibold
        case 5: size = baseFontSize * 0.875; weight = .semibold
        case 6: size = baseFontSize * 0.85; weight = .semibold
        default: size = baseFontSize; weight = .semibold
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    var inlineCodeFont: UIFont { inlineCodeFont(matching: nil) }

    /// Inline code sized RELATIVE to the text it sits in - 0.845× the CONTEXT font, the exact ratio body
    /// text has always used (0.845 × baseFontSize).
    func inlineCodeFont(matching contextFont: UIFont?) -> UIFont {
        let size = (contextFont?.pointSize ?? baseFontSize) * 0.845
        if let menlo = UIFont(name: "Menlo", size: size) {
            let descriptor = menlo.fontDescriptor.addingAttributes([
                .cascadeList: [UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])]
            ])
            return UIFont(descriptor: descriptor, size: size)
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    var codeBlockFont: UIFont {
        PsycheProseMetrics.monospacedFont(ofSize: baseFontSize * 0.85)
    }
}

/// Renders markdown blocks into an NSAttributedString using a fresh MarkdownNSRenderer.
@MainActor
func renderMarkdownBlocks(_ blocks: [BlockNode]) -> NSAttributedString {
    let renderer = MarkdownNSRenderer(baseFontSize: FontSettings.shared.scaledMessage(16.5))
    return renderer.render(blocks: blocks)
}
