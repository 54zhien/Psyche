import SwiftMath
import UIKit

private let logger = AppLogger(category: "SwiftMathRenderer")

/// Renders LaTeX math formulas to UIImage using SwiftMath (pure native, no WebView).
enum SwiftMathRenderer {

    /// LRU-style cache keyed by "D:<latex>" or "I:<latex>".
    private static let cache = NSCache<NSString, SwiftMathRenderResult>()
    private static let cacheSetup: Void = { cache.countLimit = 256 }()

    /// The interface style the formula bitmaps must be drawn for.
    static var interfaceStyle: UIUserInterfaceStyle {
        guard Thread.isMainThread else { return UITraitCollection.current.userInterfaceStyle }
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        guard let window else { return UITraitCollection.current.userInterfaceStyle }
        if window.overrideUserInterfaceStyle != .unspecified {
            return window.overrideUserInterfaceStyle
        }
        return window.traitCollection.userInterfaceStyle
    }

    /// `UIColor.label` resolved for `interfaceStyle` - a CONCRETE color, so it survives rasterisation in a
    /// trait-less context.
    private static func resolvedLabelColor() -> UIColor {
        UIColor.label.resolvedColor(with: UITraitCollection(userInterfaceStyle: interfaceStyle))
    }

    /// Render a LaTeX formula synchronously.
    static func render(latex: String, displayMode: Bool, fontSize: CGFloat = 17) -> SwiftMathRenderResult? {
        _ = cacheSetup

        let key = cacheKey(latex: latex, displayMode: displayMode, fontSize: fontSize) as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let preprocessed = preprocessLatex(latex)

        if containsUnrenderableText(preprocessed) {
            return nil
        }

        let label = MTMathUILabel()
        label.latex = preprocessed
        label.fontSize = fontSize
        label.textColor = resolvedLabelColor()
        label.labelMode = displayMode ? .display : .text
        label.textAlignment = displayMode ? .center : .left
        label.backgroundColor = .clear

        if let error = label.error {
            logger.warning("parse error for '\(latex.prefix(60))': \(error.localizedDescription)")
            return nil
        }

        label.sizeToFit()
        let size = label.intrinsicContentSize
        guard size.width > 0, size.height > 0 else {
            logger.warning("zero size for '\(latex.prefix(60))'")
            return nil
        }

        let hPad: CGFloat = 4
        let minLayoutHeight = fontSize / 2
        let pixelSize = CGSize(
            width: ceil(size.width + hPad),
            height: ceil(max(size.height, minLayoutHeight))
        )
        label.frame = CGRect(origin: .zero, size: pixelSize)
        label.layoutIfNeeded()

        let renderer = UIGraphicsImageRenderer(size: pixelSize)
        let image = renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.saveGState()
            cgCtx.translateBy(x: 0, y: pixelSize.height)
            cgCtx.scaleBy(x: 1, y: -1)
            label.layer.render(in: cgCtx)
            cgCtx.restoreGState()
        }

        var baselineFromBottom: CGFloat = 0
        if let display = label.displayList {
            let availableHeight = pixelSize.height - label.contentInsets.top - label.contentInsets.bottom
            var height = display.ascent + display.descent
            if height < fontSize / 2 { height = fontSize / 2 }
            baselineFromBottom = (availableHeight - height) / 2 + display.descent + label.contentInsets.bottom
        }

        let result = SwiftMathRenderResult(image: image, size: pixelSize, baselineFromBottom: baselineFromBottom)
        cache.setObject(result, forKey: key)
        return result
    }

    // MARK: - Fitting to the line width

    /// Render `latex` so it is no wider than `maxWidth`.
    static func renderFitting(latex: String, displayMode: Bool, fontSize: CGFloat = 17,
                              maxWidth: CGFloat) -> SwiftMathRenderResult? {
        _ = cacheSetup
        let width = floor(maxWidth)
        guard width > 20 else { return nil }
        let key = ("W\(Int(width)):" + cacheKey(latex: latex, displayMode: displayMode, fontSize: fontSize)) as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let result: SwiftMathRenderResult
        if let full = render(latex: latex, displayMode: displayMode, fontSize: fontSize) {
            if full.size.width <= width { return full }
            guard Thread.isMainThread else { return scaled(full, toWidth: width) }
            result = wrapAtRelations(latex: latex, full: full, displayMode: displayMode,
                                     fontSize: fontSize, width: width)
        } else if let wrapped = renderFallback(latex: latex, displayMode: displayMode,
                                               fontSize: fontSize, wrapWidth: width) {
            result = wrapped.size.width <= width ? wrapped : scaled(wrapped, toWidth: width)
        } else {
            return nil
        }
        if Thread.isMainThread { cache.setObject(result, forKey: key) }
        return result
    }

    private static func wrapAtRelations(latex: String, full: SwiftMathRenderResult, displayMode: Bool,
                                        fontSize: CGFloat, width: CGFloat) -> SwiftMathRenderResult {
        let pieces = splitAtTopLevelRelations(latex)
        guard pieces.count > 1 else { return scaled(full, toWidth: width) }
        var rows: [SwiftMathRenderResult] = []
        var current = ""
        for piece in pieces {
            let candidate = current + piece
            if !current.isEmpty,
               let r = render(latex: candidate, displayMode: displayMode, fontSize: fontSize),
               r.size.width > width {
                guard let row = render(latex: current, displayMode: displayMode, fontSize: fontSize) else {
                    return scaled(full, toWidth: width)
                }
                rows.append(row)
                current = piece
            } else {
                current = candidate
            }
        }
        guard let last = render(latex: current, displayMode: displayMode, fontSize: fontSize) else {
            return scaled(full, toWidth: width)
        }
        rows.append(last)
        return stack(rows.map { $0.size.width > width ? scaled($0, toWidth: width) : $0 },
                     centered: displayMode, width: width, gap: ceil(fontSize * 0.25))
    }

    /// Relations a formula may break before.
    private static let breakRelations = ["\\Leftrightarrow", "\\Rightarrow", "\\approx", "\\equiv",
                                         "\\neq", "\\leq", "\\geq", "\\ne", "\\le", "\\ge",
                                         "=", "<", ">"]

    /// Split `latex` before every relation that sits at brace depth 0 and outside `\left…\right`.
    static func splitAtTopLevelRelations(_ latex: String) -> [String] {
        guard !latex.contains("\\begin") else { return [latex] }
        let chars = Array(latex)
        var pieces: [String] = []
        var current = ""
        var depth = 0, leftRight = 0
        var i = 0
        func matches(_ token: String, at index: Int) -> Bool {
            let t = Array(token)
            guard index + t.count <= chars.count, Array(chars[index..<index + t.count]) == t else { return false }
            if t.first == "\\", index + t.count < chars.count, chars[index + t.count].isLetter { return false }
            return true
        }
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && i + 1 < chars.count && (chars[i + 1] == "{" || chars[i + 1] == "}") {
                current.append(c); current.append(chars[i + 1]); i += 2; continue
            }
            if c == "{" { depth += 1 } else if c == "}" { depth = max(0, depth - 1) }
            if matches("\\left", at: i) { leftRight += 1 } else if matches("\\right", at: i) { leftRight = max(0, leftRight - 1) }
            if depth == 0 && leftRight == 0 && !current.trimmingCharacters(in: .whitespaces).isEmpty,
               let token = breakRelations.first(where: { matches($0, at: i) }) {
                pieces.append(current)
                current = token
                i += token.count
                continue
            }
            current.append(c)
            i += 1
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    static func scaled(_ r: SwiftMathRenderResult, toWidth width: CGFloat) -> SwiftMathRenderResult {
        guard r.size.width > width, r.size.width > 0 else { return r }
        let f = width / r.size.width
        let size = CGSize(width: width, height: ceil(r.size.height * f))
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            r.image.draw(in: CGRect(origin: .zero, size: size))
        }
        return SwiftMathRenderResult(image: image, size: size, baselineFromBottom: r.baselineFromBottom * f)
    }

    /// Rows stacked top to bottom; the baseline is the last row's, so an inline formula's final row sits on
    /// the surrounding text's baseline.
    private static func stack(_ rows: [SwiftMathRenderResult], centered: Bool, width: CGFloat,
                              gap: CGFloat) -> SwiftMathRenderResult {
        let w = min(width, rows.map(\.size.width).max() ?? 0)
        let h = rows.map(\.size.height).reduce(0, +) + gap * CGFloat(rows.count - 1)
        let size = CGSize(width: ceil(w), height: ceil(h))
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            var y: CGFloat = 0
            for row in rows {
                let x = centered ? (size.width - row.size.width) / 2 : 0
                row.image.draw(in: CGRect(x: x, y: y, width: row.size.width, height: row.size.height))
                y += row.size.height + gap
            }
        }
        return SwiftMathRenderResult(image: image, size: size,
                                     baselineFromBottom: rows.last?.baselineFromBottom ?? 0)
    }

    // MARK: - Internal

    private static func cacheKey(latex: String, displayMode: Bool, fontSize: CGFloat) -> String {
        let style = interfaceStyle == .dark ? "dk:" : "lt:"
        return style + (displayMode ? "D:" : "I:") + "\(Int(fontSize)):" + latex
    }

    /// [issue #117-2] True when the formula carries characters SwiftMath 1.7.3 drops on the floor instead
    /// of reporting as an error - CJK, emoji, and anything else outside the Latin Modern coverage its atom
    /// factory knows.
    private static func containsUnrenderableText(_ latex: String) -> Bool {
        latex.unicodeScalars.contains { scalar in
            scalar.value > 0x2FFF
        }
    }

    /// Normalize LaTeX commands that SwiftMath does not support well.
    private static func preprocessLatex(_ latex: String) -> String {
        var s = latex
            .trimmingCharacters(in: .whitespacesAndNewlines)

        s = s.replacingOccurrences(of: "\\dots", with: "\\ldots")
        s = s.replacingOccurrences(of: "\\implies", with: "\\Rightarrow")
        s = s.replacingOccurrences(of: "\\iff", with: "\\Leftrightarrow")
        s = s.replacingOccurrences(of: "\\dfrac", with: "\\frac")
        s = s.replacingOccurrences(of: "\\tfrac", with: "\\frac")
        s = s.replacingOccurrences(of: "\\begin{align}", with: "\\begin{aligned}")
        s = s.replacingOccurrences(of: "\\end{align}", with: "\\end{aligned}")
        s = s.replacingOccurrences(of: "\\begin{align*}", with: "\\begin{aligned}")
        s = s.replacingOccurrences(of: "\\end{align*}", with: "\\end{aligned}")
        s = s.replacingOccurrences(of: "\\begin{gather}", with: "\\begin{gathered}")
        s = s.replacingOccurrences(of: "\\end{gather}", with: "\\end{gathered}")
        s = s.replacingOccurrences(of: "\\begin{gather*}", with: "\\begin{gathered}")
        s = s.replacingOccurrences(of: "\\end{gather*}", with: "\\end{gathered}")
        s = s.replacingOccurrences(of: "\\bold{", with: "\\mathbf{")
        s = s.replacingOccurrences(of: "\\displaystyle", with: "")

        return s
    }

    // MARK: - Unicode Fallback

    /// Render a LaTeX formula to UIImage by converting to Unicode text and drawing with the system font.
    static func renderFallback(latex: String, displayMode: Bool, fontSize: CGFloat = 17,
                               wrapWidth: CGFloat? = nil) -> SwiftMathRenderResult? {
        let wrapTag = wrapWidth.map { "W\(Int($0)):" } ?? ""
        let key = ("F:" + wrapTag + cacheKey(latex: latex, displayMode: displayMode, fontSize: fontSize)) as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let unicode = latexToUnicode(latex)
        guard !unicode.isEmpty else { return nil }

        let textFont = UIFont.systemFont(ofSize: fontSize)
        let mathFont = UIFont(name: "STIXTwoMath-Regular", size: fontSize) ?? textFont
        let boldFont = UIFont.boldSystemFont(ofSize: fontSize)

        let attributed = buildAttributedString(unicode, textFont: textFont, mathFont: mathFont, boldFont: boldFont)
        guard attributed.length > 0 else { return nil }

        let constraintWidth: CGFloat = wrapWidth.map { max(1, $0 - 4) } ?? (displayMode ? 600 : 2000)
        let maxHeight: CGFloat = displayMode ? 2000 : 200
        let boundingRect = attributed.boundingRect(
            with: CGSize(width: constraintWidth, height: maxHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let scriptPad: CGFloat = 3
        let pixelSize = CGSize(
            width: ceil(boundingRect.width) + 4,
            height: min(ceil(boundingRect.height) + scriptPad * 2, maxHeight) + 2
        )
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }

        let renderer = UIGraphicsImageRenderer(size: pixelSize)
        let image = renderer.image { _ in
            attributed.draw(in: CGRect(origin: CGPoint(x: 2, y: 1 + scriptPad), size: boundingRect.size))
        }
        let result = SwiftMathRenderResult(image: image, size: pixelSize)
        cache.setObject(result, forKey: key)
        return result
    }

    private static func buildAttributedString(_ text: String, textFont: UIFont, mathFont: UIFont, boldFont: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let textColor = resolvedLabelColor()

        var scriptDepth = 0
        var isSuperscript = true

        for ch in text {
            if ch == supOpen { scriptDepth += 1; isSuperscript = true; continue }
            if ch == subOpen { scriptDepth += 1; isSuperscript = false; continue }
            if ch == scriptClose { scriptDepth = max(0, scriptDepth - 1); continue }

            guard scriptDepth > 0 else {
                let font = fallbackFont(for: ch, textFont: textFont, mathFont: mathFont)
                result.append(NSAttributedString(string: String(ch), attributes: [.font: font, .foregroundColor: textColor]))
                continue
            }

            let map = isSuperscript ? superscriptMap : subscriptMap
            if scriptDepth == 1, let mapped = map[ch] {
                let font = fallbackFont(for: mapped, textFont: textFont, mathFont: mathFont)
                result.append(NSAttributedString(string: String(mapped), attributes: [.font: font, .foregroundColor: textColor]))
                continue
            }

            let baseSize = fallbackFont(for: ch, textFont: textFont, mathFont: mathFont).pointSize
            let scale = pow(0.72, CGFloat(min(scriptDepth, 2)))
            let scriptSize = max(baseSize * scale, baseSize * 0.5)
            let shift = (isSuperscript ? 1.0 : -1.0) * baseSize * 0.34 * (scriptDepth == 1 ? 1.0 : 1.35)
            let shrunk = fallbackFont(for: ch, textFont: textFont.withSize(scriptSize), mathFont: mathFont.withSize(scriptSize))
            result.append(NSAttributedString(string: String(ch), attributes: [
                .font: shrunk,
                .foregroundColor: textColor,
                .baselineOffset: shift,
            ]))
        }
        return result
    }

    /// Pick the text or math face for one character - the original rule, extracted so the script path can
    /// reuse it at a reduced size.
    private static func fallbackFont(for ch: Character, textFont: UIFont, mathFont: UIFont) -> UIFont {
        guard let scalar = ch.unicodeScalars.first else { return mathFont }
        return (scalar.properties.isAlphabetic && !scalar.properties.isMath) ? textFont : mathFont
    }

    /// Convert common LaTeX to Unicode text.
    private static func latexToUnicode(_ latex: String) -> String {
        var s = latex.trimmingCharacters(in: .whitespacesAndNewlines)

        let textPattern = try! NSRegularExpression(pattern: #"\\(?:text|textbf|mathrm|operatorname|mathbf|bold)\{([^}]*)\}"#)
        s = textPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")

        let fracPattern = try! NSRegularExpression(pattern: #"\\(?:frac|dfrac|tfrac)\{([^}]*)\}\{([^}]*)\}"#)
        s = fracPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1/$2")

        let sqrtPattern = try! NSRegularExpression(pattern: #"\\sqrt\{([^}]*)\}"#)
        s = sqrtPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "√($1)")

        let replacements: [(String, String)] = [
            ("\\div", "÷"), ("\\times", "×"), ("\\cdot", "·"),
            ("\\pm", "±"), ("\\mp", "∓"), ("\\leq", "≤"), ("\\geq", "≥"),
            ("\\neq", "≠"), ("\\approx", "≈"), ("\\equiv", "≡"),
            ("\\infty", "∞"), ("\\sum", "∑"), ("\\prod", "∏"),
            ("\\int", "∫"), ("\\partial", "∂"), ("\\nabla", "∇"),
            ("\\forall", "∀"), ("\\exists", "∃"),
            ("\\in", "∈"), ("\\notin", "∉"), ("\\subset", "⊂"), ("\\supset", "⊃"),
            ("\\cup", "∪"), ("\\cap", "∩"),
            ("\\to", "→"), ("\\rightarrow", "→"), ("\\leftarrow", "←"),
            ("\\Rightarrow", "⇒"), ("\\Leftarrow", "⇐"), ("\\Leftrightarrow", "⇔"),
            ("\\implies", "⇒"), ("\\iff", "⇔"),
            ("\\ldots", "…"), ("\\cdots", "⋯"), ("\\vdots", "⋮"),
            ("\\circ", "°"), ("\\degree", "°"), ("\\deg", "°"),
            ("\\prime", "′"), ("\\angle", "∠"), ("\\perp", "⊥"), ("\\propto", "∝"),
            ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
            ("\\epsilon", "ε"), ("\\zeta", "ζ"), ("\\eta", "η"), ("\\theta", "θ"),
            ("\\iota", "ι"), ("\\kappa", "κ"), ("\\lambda", "λ"), ("\\mu", "μ"),
            ("\\nu", "ν"), ("\\xi", "ξ"), ("\\pi", "π"), ("\\rho", "ρ"),
            ("\\sigma", "σ"), ("\\tau", "τ"), ("\\upsilon", "υ"), ("\\phi", "φ"),
            ("\\chi", "χ"), ("\\psi", "ψ"), ("\\omega", "ω"),
            ("\\Gamma", "Γ"), ("\\Delta", "Δ"), ("\\Theta", "Θ"), ("\\Lambda", "Λ"),
            ("\\Xi", "Ξ"), ("\\Pi", "Π"), ("\\Sigma", "Σ"), ("\\Phi", "Φ"),
            ("\\Psi", "Ψ"), ("\\Omega", "Ω"),
            ("\\quad", "  "), ("\\qquad", "    "), ("\\,", " "),
            ("\\;", " "), ("\\!", ""),
            ("\\displaystyle", ""), ("\\left", ""), ("\\right", ""),
            ("\\big", ""), ("\\Big", ""), ("\\bigg", ""), ("\\Bigg", ""),
        ]
        for (cmd, repl) in replacements {
            s = s.replacingOccurrences(of: cmd, with: repl)
        }

        let cmdPattern = try! NSRegularExpression(pattern: #"\\[a-zA-Z]+"#)
        s = cmdPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")

        s = markScripts(in: s)

        s = s.replacingOccurrences(of: "{", with: "")
        s = s.replacingOccurrences(of: "}", with: "")

        let multiSpace = try! NSRegularExpression(pattern: #" {3,}"#)
        s = multiSpace.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "  ")

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Superscript / subscript handling (issue #117-2 follow-up)

    /// Private-use sentinels delimiting a script span.
    private static let supOpen: Character = "\u{E000}"
    private static let subOpen: Character = "\u{E001}"
    private static let scriptClose: Character = "\u{E002}"

    /// Rewrite `^{...}.
    private static func markScripts(in input: String) -> String {
        var out = ""
        var i = input.startIndex

        while i < input.endIndex {
            let ch = input[i]
            guard ch == "^" || ch == "_" else {
                out.append(ch)
                i = input.index(after: i)
                continue
            }

            let opener = (ch == "^") ? supOpen : subOpen
            var j = input.index(after: i)
            guard j < input.endIndex else { break }

            if input[j] == "{" {
                var depth = 0
                var body = ""
                var closed = false
                while j < input.endIndex {
                    let c = input[j]
                    if c == "{" {
                        depth += 1
                        if depth == 1 { j = input.index(after: j); continue }
                    } else if c == "}" {
                        depth -= 1
                        if depth == 0 { closed = true; j = input.index(after: j); break }
                    }
                    body.append(c)
                    j = input.index(after: j)
                }
                if closed {
                    let inner = markScripts(in: body)
                    if !inner.isEmpty {
                        out.append(opener); out.append(contentsOf: inner); out.append(scriptClose)
                    }
                    i = j
                    continue
                }
                if !body.isEmpty {
                    out.append(contentsOf: markScripts(in: body))
                }
                i = j
                continue
            }

            let c = input[j]
            if c != " " {
                out.append(opener); out.append(c); out.append(scriptClose)
            }
            i = input.index(after: j)
        }
        return out
    }

    /// Unicode superscript forms.
    private static let superscriptMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "n": "ⁿ", "i": "ⁱ",
    ]

    /// Unicode subscript forms.
    private static let subscriptMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ",
        "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ",
        "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ",
    ]
}

// MARK: - Render Result

final class SwiftMathRenderResult: NSObject {
    let image: UIImage
    let size: CGSize
    /// [issue #117-4] Distance from the image's BOTTOM edge up to the formula's typographic baseline, in
    /// points.
    let baselineFromBottom: CGFloat

    init(image: UIImage, size: CGSize, baselineFromBottom: CGFloat = 0) {
        self.image = image
        self.size = size
        self.baselineFromBottom = baselineFromBottom
    }
}
