//
//  MarkdownTheme.swift
//  Psyche - markdown renderer module (Views/Chat/Markdown)
//
//  Visual vocabulary of rendered markdown.
//
//  - The original inline-code string is retained for copying across soft wraps.
//    Body text and table cells use the same native underline attributes.
//  - SelectableMarkdownTheme: UIKit mirror of the `.psycheChat` MarkdownUI theme
//    (fonts, colours, spacing). Attachments keep a copy of the theme they were
//    rendered with.
//  - renderMarkdownBlocks: one-shot render for callers outside the view, e.g.
//    AIChatViewModel caching the attributed string of a finished message.
//
//  Module map and conventions: Bridge/SelectableMarkdownView.swift.
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Custom Attributed String Keys

extension NSAttributedString.Key {
    static let inlineCodeText = NSAttributedString.Key("psycheInlineCodeText")
    static let blockquoteDepth = NSAttributedString.Key("psycheBlockquoteDepth")
}

// MARK: - SelectableMarkdownTheme

/// Mirrors the `.psycheChat` MarkdownUI theme using UIKit types.
struct SelectableMarkdownTheme {
    let baseFontSize: CGFloat
    let codeBlockCornerRadius = PsycheRadius.control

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
        default: size = baseFontSize; weight = .semibold // H4 and fallback
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    /// Let TextKit split the decoration at each line fragment. A native
    /// underline has no side padding and cannot cover a list indent or gap.
    func inlineCodeAttributes(_ code: String, inheriting base: [NSAttributedString.Key: Any])
        -> [NSAttributedString.Key: Any] {
        var attributes = base
        let surrounding = base[.font] as? UIFont
        let font = inlineCodeFont(matching: surrounding)
        attributes[.font] = font
        if let surrounding {
            let offset = (surrounding.xHeight - font.xHeight) / 2
            if abs(offset) > 0.25 { attributes[.baselineOffset] = offset }
        }
        attributes[.inlineCodeText] = code
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        if base[.link] == nil {
            attributes[.underlineColor] = UIColor.secondaryLabel
        }
        return attributes
    }

    var inlineCodeFont: UIFont { inlineCodeFont(matching: nil) }

    /// [T-md-inline-code-context-font] Inline code sized RELATIVE to the text
    /// it sits in — 0.845× the CONTEXT font, the exact ratio body text has
    /// always used (0.845 × baseFontSize), so paragraph rendering is
    /// unchanged while a code span inside an H1/H2 scales with the heading
    /// instead of rendering at body size and reading sunken/undersized.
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
/// Intended for one-shot rendering of completed messages (e.g. caching in AIChatViewModel).
@MainActor
func renderMarkdownBlocks(_ blocks: [BlockNode]) -> NSAttributedString {
    let renderer = MarkdownNSRenderer(baseFontSize: FontSettings.shared.scaledMessage(16.5))
    return renderer.render(blocks: blocks)
}
