import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Offline Flat Greek contact sheet generator.
///
/// Usage: `flat-greek-contact-sheet [output.html]`
/// Defaults to `build/flat-greek/index.html` and creates parent directories.
@main
enum FlatGreekContactSheet {
    static func main() {
        let arguments = CommandLine.arguments
        let outputPath = arguments.count > 1 && !arguments[1].isEmpty ? arguments[1] : "build/flat-greek/index.html"
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let outputURL = URL(fileURLWithPath: outputPath, relativeTo: cwd).standardizedFileURL
        let html = buildHTML()

        do {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            try html.write(to: outputURL, atomically: true, encoding: .utf8)
            print("Wrote \(outputURL.path) (\(html.utf8.count) bytes)")
        } catch {
            print("Failed to write \(outputURL.path): \(error)")
            exit(1)
        }
    }

    // MARK: - Document

    private static func buildHTML() -> String {
        var lines: [String] = []
        lines.append("<!DOCTYPE html>")
        lines.append("<html lang=\"en\">")
        lines.append("<head>")
        lines.append("<meta charset=\"utf-8\">")
        lines.append("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">")
        lines.append("<title>Flat Greek · pure flat Olympians</title>")
        lines.append("<style>")
        lines.append(css)
        lines.append("</style>")
        lines.append("</head>")
        lines.append("<body>")
        lines.append("<div class=\"page\">")
        lines.append(headerHTML())
        lines.append(heroSectionHTML())
        lines.append(smallSizesSectionHTML())
        lines.append(statesSectionHTML())
        lines.append(expressionsSectionHTML())
        lines.append(anatomySectionHTML())
        lines.append(footerHTML())
        lines.append("</div>")
        lines.append("</body>")
        lines.append("</html>")
        return lines.joined(separator: "\n")
    }

    private static func headerHTML() -> String {
        """
        <header class="hero">
          <div class="eyebrow">Psyche · Avatar system</div>
          <h1>Flat Greek · pure flat Olympians</h1>
          <p class="lede">Fifteen Greek gods as pure flat Bloub-style emblems: one organic harmonic body silhouette, deeply embedded accent and ink motifs, and solid ivory eyes gazing up-right. Props are merged into the body as pattern, headpiece or contour — never held.</p>
          <div class="legend">
            <span><strong>15</strong> gods</span>
            <span><strong>13</strong> states</span>
            <span><strong>16</strong> expressions</span>
            <span><strong>0</strong> assets</span>
            <span><strong>0</strong> hands</span>
            <span><strong>0</strong> weapons</span>
            <span><strong>3</strong> inks + shared ivory</span>
            <span>solid ivory up-right eyes</span>
          </div>
          <nav class="toc">
            <a href="#hero">Hero grid</a>
            <a href="#sizes">Small sizes</a>
            <a href="#states">All 13 states</a>
            <a href="#expressions">16 expressions</a>
            <a href="#anatomy">Anatomy &amp; palette</a>
          </nav>
        </header>
        """
    }

    private static func footerHTML() -> String {
        let godCount = FlatGreekGod.allCases.count
        let stateCount = FlatGreekState.allCases.count
        let expressionCount = FlatGreekExpression.allCases.count
        return """
        <footer class="footer">
          <p>Generated offline from FlatGreekCatalog and FlatGreekEngine · \(godCount) gods · \(stateCount) states · \(expressionCount) expressions · flat vector fills on a 512×512 canvas · no strokes, no gradients, no JavaScript, no external assets.</p>
        </footer>
        """
    }

    // MARK: - Sections

    private static func heroSectionHTML() -> String {
        var out: [String] = []
        out.append("<section id=\"hero\" class=\"section\">")
        out.append("  <div class=\"section-head\"><h2>Hero grid</h2><p class=\"section-sub\">Every god at 190 px across idle, happy, thinking, surprised, sleeping and their signature cycle state. Hades' showcase card uses a dark background (#17132A) to prove dark-mode readability.</p></div>")
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let showcase = showcaseState(for: spec)
            let showcaseLabel = "SHOWCASE · " + titleCase(showcase.rawValue)
            let cards: [(String, FlatGreekFrame)] = [
                ("IDLE", FlatGreekEngine.frame(god: god, state: .idle, time: 0.6)),
                ("HAPPY", FlatGreekEngine.frame(god: god, state: .happy, time: 0.9)),
                ("THINKING", FlatGreekEngine.frame(god: god, state: .thinking, time: 0.9)),
                ("SURPRISED", FlatGreekEngine.frame(god: god, state: .surprised, time: 0.9)),
                ("SLEEPING", FlatGreekEngine.frame(god: god, state: .sleeping, time: 1.2)),
                (showcaseLabel, FlatGreekEngine.frame(god: god, state: showcase, time: 0.9))
            ]
            out.append("  <article class=\"god-block\" id=\"god-\(escapeHTML(god.rawValue))\">")
            out.append("    <div class=\"god-head\">")
            out.append("      <div class=\"god-name\"><h3>\(escapeHTML(god.displayName))</h3><span class=\"god-title\">\(escapeHTML(god.title))</span></div>")
            out.append("      <div class=\"god-meta\">radius \(formatShort(spec.radius)) · \(spec.parts.count) parts · rest \(escapeHTML(spec.restingExpression.rawValue)) · \(escapeHTML(cycleSummary(for: spec)))</div>")
            out.append("    </div>")
            out.append("    <div class=\"hero-grid\">")
            for card in cards {
                let cardLabel = card.0
                let cardFrame = card.1
                let isDark = god == .hades && cardLabel.hasPrefix("SHOWCASE")
                let cardClass = isDark ? "card hero-card dark" : "card hero-card"
                let aria = "\(god.displayName) — \(god.title): \(cardLabel)"
                let svgMarkup = svg(for: cardFrame, size: 190, label: aria)
                out.append("      <div class=\"\(cardClass)\">")
                out.append("        <div class=\"art\">\(svgMarkup)</div>")
                out.append("        <div class=\"card-label\">\(escapeHTML(cardLabel))</div>")
                out.append("      </div>")
            }
            out.append("    </div>")
            out.append("  </article>")
        }
        out.append("</section>")
        return out.joined(separator: "\n")
    }

    private static func smallSizesSectionHTML() -> String {
        let sizes = [20, 28, 40, 56, 84]
        var out: [String] = []
        out.append("<section id=\"sizes\" class=\"section\">")
        out.append("  <div class=\"section-head\"><h2>Small sizes — 20 / 28 / 40 / 56 / 84 px</h2><p class=\"section-sub\">Idle at 0.6 s rendered at exact pixel sizes on cream strips: body silhouette, crown motif, ink accents and up-right eyes must stay readable down to 20 px.</p></div>")
        out.append("  <div class=\"size-rows\">")
        for god in FlatGreekGod.allCases {
            let frame = FlatGreekEngine.frame(god: god, state: .idle, time: 0.6)
            out.append("    <div class=\"size-row\">")
            out.append("      <div class=\"size-god\"><strong>\(escapeHTML(god.displayName))</strong><span>\(escapeHTML(god.title))</span></div>")
            out.append("      <div class=\"size-items\">")
            for size in sizes {
                let svgMarkup = svg(for: frame, size: size, label: "\(god.displayName) at \(size) px")
                out.append("        <div class=\"size-item\">\(svgMarkup)<span class=\"size-tag\">\(size) px</span></div>")
            }
            out.append("      </div>")
            out.append("    </div>")
        }
        out.append("  </div>")
        out.append("</section>")
        return out.joined(separator: "\n")
    }

    private static func statesSectionHTML() -> String {
        var out: [String] = []
        out.append("<section id=\"states\" class=\"section\">")
        out.append("  <div class=\"section-head\"><h2>All 13 states — Zeus at 0.9 s</h2><p class=\"section-sub\">Every FlatGreekState rendered directly (not through the idle cycle), each with its own pose, expression and eye geometry.</p></div>")
        out.append("  <div class=\"state-grid\">")
        for state in FlatGreekState.allCases {
            let frame = FlatGreekEngine.frame(god: .zeus, state: state, time: 0.9)
            let label = titleCase(state.rawValue)
            let svgMarkup = svg(for: frame, size: 150, label: "Zeus — \(label)")
            out.append("    <div class=\"card state-card\"><div class=\"art\">\(svgMarkup)</div><div class=\"card-label\">\(escapeHTML(label))</div></div>")
        }
        out.append("  </div>")
        out.append("</section>")
        return out.joined(separator: "\n")
    }

    private static func expressionsSectionHTML() -> String {
        let spec = FlatGreekCatalog.spec(for: .zeus)
        let basePose = FlatGreekEngine.pose(spec: spec, state: .idle, time: 0.6)
        var out: [String] = []
        out.append("<section id=\"expressions\" class=\"section\">")
        out.append("  <div class=\"section-head\"><h2>16 expressions — Zeus</h2><p class=\"section-sub\">Idle pose at 0.6 s with the expression overridden, eyes forced open (1 / 1) and no cycle block, then rendered through FlatGreekEngine.render(spec:pose:time:).</p></div>")
        out.append("  <div class=\"expr-grid\">")
        for expression in FlatGreekExpression.allCases {
            var pose = basePose
            pose.expression = expression
            pose.eyeOpenLeft = 1
            pose.eyeOpenRight = 1
            pose.blockIndex = nil
            let frame = FlatGreekEngine.render(spec: spec, pose: pose, time: 0.6)
            let label = titleCase(expression.rawValue)
            let svgMarkup = svg(for: frame, size: 130, label: "Zeus — \(label)")
            out.append("    <div class=\"card expr-card\"><div class=\"art\">\(svgMarkup)</div><div class=\"card-label\">\(escapeHTML(label))</div></div>")
        }
        out.append("  </div>")
        out.append("</section>")
        return out.joined(separator: "\n")
    }

    private static func anatomySectionHTML() -> String {
        var out: [String] = []
        out.append("<section id=\"anatomy\" class=\"section\">")
        out.append("  <div class=\"section-head\"><h2>Anatomy &amp; palette</h2><p class=\"section-sub\">Three inks per god (body, accent, ink) plus shared ivory, with part names, layers and inks. Pure flat fills only — no strokes, gradients, shadows or extra colours.</p></div>")
        out.append("  <div class=\"table-wrap\">")
        out.append("    <table class=\"anatomy\">")
        out.append("      <thead><tr><th>God</th><th>Palette</th><th>Parts</th></tr></thead>")
        out.append("      <tbody>")
        for god in FlatGreekGod.allCases {
            let spec = FlatGreekCatalog.spec(for: god)
            let palette = spec.palette
            out.append("        <tr>")
            out.append("          <td class=\"god-cell\"><strong>\(escapeHTML(god.displayName))</strong><span class=\"cell-sub\">\(escapeHTML(god.title))</span><span class=\"cell-meta\">radius \(formatShort(spec.radius)) · \(spec.parts.count) parts · cycle \(formatShort(totalCycleDuration(spec)))s</span></td>")
            let swatches: [(String, FlatGreekRGB)] = [
                ("Body", palette.body),
                ("Accent", palette.accent),
                ("Ink", palette.ink),
                ("Ivory", palette.ivory)
            ]
            out.append("          <td class=\"palette-cell\">")
            for swatch in swatches {
                let hex = hexString(swatch.1)
                out.append("            <div class=\"swatch-line\"><span class=\"swatch\" style=\"background:\(hex)\"></span><span class=\"swatch-name\">\(swatch.0)</span><code>\(hex)</code></div>")
            }
            out.append("          </td>")
            out.append("          <td class=\"parts-cell\">")
            for part in spec.parts {
                out.append("            <span class=\"chip\"><strong>\(escapeHTML(part.name))</strong> <span class=\"chip-lite\">\(escapeHTML(part.layer.rawValue)) · \(escapeHTML(part.ink.rawValue))</span></span>")
            }
            out.append("          </td>")
            out.append("        </tr>")
        }
        out.append("      </tbody>")
        out.append("    </table>")
        out.append("  </div>")
        out.append("</section>")
        return out.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func showcaseState(for spec: FlatGreekSpec) -> FlatGreekState {
        for block in spec.cycle {
            if block.state != .idle && block.state != .wink && block.state != .curious {
                return block.state
            }
        }
        return .celebrate
    }

    private static func totalCycleDuration(_ spec: FlatGreekSpec) -> Double {
        spec.cycle.reduce(0.0) { $0 + ($1.duration.isFinite ? $1.duration : 0.0) }
    }

    private static func cycleSummary(for spec: FlatGreekSpec) -> String {
        let sequence = spec.cycle.map { "\($0.state.rawValue) \(formatShort($0.duration))s" }.joined(separator: " → ")
        return "cycle \(formatShort(totalCycleDuration(spec)))s · \(sequence)"
    }

    private static func titleCase(_ raw: String) -> String {
        guard let first = raw.first else { return raw }
        return String(first).uppercased() + String(raw.dropFirst())
    }

    private static func escapeHTML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count + 8)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    private static func hexString(_ color: FlatGreekRGB) -> String {
        func component(_ value: Double) -> String {
            let byte = max(0, min(255, Int((value * 255.0).rounded())))
            let hex = String(byte, radix: 16, uppercase: true)
            return byte < 16 ? "0" + hex : hex
        }
        return "#" + component(color.r) + component(color.g) + component(color.b)
    }

    private static func number(_ value: Double) -> String {
        formatNumber(value, decimals: 1)
    }

    private static func formatShort(_ value: Double) -> String {
        var text = formatNumber(value, decimals: 2)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text.isEmpty || text == "-0" || text == "-" { return "0" }
        return text
    }

    private static func formatNumber(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        var scale = 1.0
        for _ in 0..<decimals { scale *= 10.0 }
        let rounded = (value * scale).rounded() / scale
        let negative = rounded < 0
        let magnitude = abs(rounded)
        var whole = Int(magnitude)
        var fraction = decimals > 0 ? Int(((magnitude - Double(whole)) * scale).rounded()) : 0
        if fraction >= Int(scale) {
            whole += 1
            fraction = 0
        }
        let sign = (negative && !(whole == 0 && fraction == 0)) ? "-" : ""
        if decimals == 0 { return sign + "\(whole)" }
        var fractionText = String(fraction)
        while fractionText.count < decimals { fractionText = "0" + fractionText }
        return sign + "\(whole)." + fractionText
    }

    private static func svg(for frame: FlatGreekFrame, size: Int, label: String) -> String {
        var polygons: [String] = []
        polygons.reserveCapacity(frame.fills.count + 4)
        for fill in frame.fills {
            let hex = hexString(fill.color)
            for polygon in fill.polygons where polygon.count >= 3 {
                let points = polygon.map { number($0.x) + "," + number($0.y) }.joined(separator: " ")
                polygons.append("<polygon points=\"\(points)\" fill=\"\(hex)\"/>")
            }
        }
        let body = polygons.joined()
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 512 512\" width=\"\(size)\" height=\"\(size)\" role=\"img\" aria-label=\"\(escapeHTML(label))\" shape-rendering=\"geometricPrecision\">\(body)</svg>"
    }

    // MARK: - Stylesheet

    private static let css = """
    :root {
      --ink: #0E0B14;
      --panel: #F6F1E7;
      --panel-ink: #2B2233;
      --panel-muted: #776C80;
      --text: #F3ECDF;
      --muted: #B4A8C2;
      --line: rgba(243, 236, 223, 0.14);
      --gold: #E6C17A;
    }
    * { box-sizing: border-box; }
    html { scroll-behavior: smooth; }
    body {
      margin: 0;
      background: var(--ink);
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
      line-height: 1.45;
      -webkit-font-smoothing: antialiased;
    }
    .page { max-width: 1270px; margin: 0 auto; padding: 48px 28px 80px; }
    .hero { padding-bottom: 8px; }
    .eyebrow { font-size: 11px; letter-spacing: 0.18em; text-transform: uppercase; color: var(--gold); font-weight: 700; }
    h1 { margin: 10px 0 12px; font-size: clamp(32px, 5vw, 54px); line-height: 1.04; letter-spacing: -0.02em; font-weight: 700; color: #FBF5EA; }
    .lede { margin: 0 0 18px; max-width: 880px; color: var(--muted); font-size: 15.5px; }
    .legend { display: flex; flex-wrap: wrap; gap: 8px; margin: 18px 0 16px; }
    .legend span { display: inline-flex; align-items: center; gap: 6px; padding: 5px 11px; border: 1px solid var(--line); border-radius: 999px; font-size: 12px; color: #DCD2E7; background: rgba(255, 255, 255, 0.025); }
    .legend strong { color: var(--gold); font-weight: 700; }
    .toc { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }
    .toc a { color: #CFC3DD; text-decoration: none; font-size: 12px; padding: 5px 10px; border-radius: 999px; border: 1px solid transparent; }
    .toc a:hover { border-color: var(--line); color: #FBF5EA; }
    .section { margin-top: 54px; scroll-margin-top: 18px; }
    .section-head h2 { margin: 0 0 4px; font-size: 24px; letter-spacing: -0.01em; color: #FBF5EA; }
    .section-sub { margin: 0 0 18px; color: var(--muted); font-size: 13px; max-width: 840px; }
    .god-block { margin-top: 30px; }
    .god-head { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 6px 22px; padding-bottom: 8px; margin-bottom: 12px; border-bottom: 1px solid var(--line); }
    .god-name { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; }
    .god-name h3 { margin: 0; font-size: 19px; color: #FBF5EA; letter-spacing: -0.01em; }
    .god-title { font-size: 12px; color: var(--gold); letter-spacing: 0.04em; }
    .god-meta { font-size: 12px; color: #9F93AE; }
    .hero-grid { display: grid; grid-template-columns: repeat(auto-fill, 190px); gap: 14px; }
    .card { background: var(--panel); color: var(--panel-ink); border-radius: 20px; display: flex; flex-direction: column; align-items: center; }
    .art { line-height: 0; }
    .art svg { display: block; }
    .hero-grid .card { width: 190px; padding: 10px 0 11px; }
    .state-grid { display: grid; grid-template-columns: repeat(auto-fill, 150px); gap: 14px; }
    .state-grid .card { width: 150px; padding: 8px 0 10px; }
    .expr-grid { display: grid; grid-template-columns: repeat(auto-fill, 130px); gap: 14px; }
    .expr-grid .card { width: 130px; padding: 8px 0 10px; }
    .card-label { margin-top: 6px; padding: 0 8px; font-size: 10px; font-weight: 700; letter-spacing: 0.09em; text-transform: uppercase; color: #4A3F58; text-align: center; line-height: 1.35; }
    .hero-card.dark { background: #17132A; color: #F6F1E7; border: 1px solid #342A50; }
    .hero-card.dark .card-label { color: #EFE6FF; }
    .size-rows { display: flex; flex-direction: column; gap: 10px; }
    .size-row { display: flex; align-items: center; gap: 16px; background: var(--panel); color: var(--panel-ink); border-radius: 16px; padding: 10px 18px; overflow-x: auto; }
    .size-god { flex: 0 0 112px; display: flex; flex-direction: column; line-height: 1.25; }
    .size-god strong { font-size: 13px; letter-spacing: 0.01em; }
    .size-god span { font-size: 10px; color: var(--panel-muted); }
    .size-items { display: flex; align-items: flex-end; gap: 24px; padding-left: 6px; }
    .size-item { display: flex; flex-direction: column; align-items: center; gap: 4px; }
    .size-item svg { display: block; }
    .size-tag { font-size: 9.5px; letter-spacing: 0.04em; color: var(--panel-muted); white-space: nowrap; }
    .table-wrap { overflow-x: auto; border-radius: 16px; }
    .anatomy { width: 100%; min-width: 820px; border-collapse: separate; border-spacing: 0 8px; }
    .anatomy th { text-align: left; padding: 0 14px 4px; font-size: 10.5px; letter-spacing: 0.12em; text-transform: uppercase; color: #A99DB8; font-weight: 700; }
    .anatomy td { background: var(--panel); color: var(--panel-ink); padding: 13px 14px; vertical-align: top; font-size: 12px; }
    .anatomy tbody tr td:first-child { border-radius: 16px 0 0 16px; width: 24%; }
    .anatomy tbody tr td:nth-child(2) { width: 24%; }
    .anatomy tbody tr td:last-child { border-radius: 0 16px 16px 0; width: 42%; }
    .god-cell strong { display: block; font-size: 15px; letter-spacing: -0.01em; }
    .cell-sub { display: block; font-size: 11px; color: var(--panel-muted); margin-top: 1px; }
    .cell-meta { display: block; font-size: 10px; color: #8A7F94; margin-top: 5px; letter-spacing: 0.01em; }
    .swatch-line { display: flex; align-items: center; gap: 6px; margin-bottom: 4px; }
    .swatch { width: 16px; height: 16px; border-radius: 50%; display: inline-block; flex: 0 0 16px; box-shadow: inset 0 0 0 1px rgba(43, 34, 51, 0.18); }
    .swatch-name { font-size: 11px; color: #5B4F69; min-width: 42px; }
    .swatch-line code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 10.5px; color: #40364D; }
    .chip { display: inline-block; background: #EBE3D6; border-radius: 999px; padding: 3px 9px; margin: 0 4px 4px 0; font-size: 10.5px; line-height: 1.5; }
    .chip strong { font-weight: 700; color: #322840; }
    .chip-lite { color: #7A6F86; }
    .footer { margin-top: 54px; padding-top: 16px; border-top: 1px solid var(--line); color: #8E83A0; font-size: 11.5px; }
    @media (max-width: 640px) {
      .page { padding: 28px 16px 56px; }
      .section { margin-top: 40px; }
    }
    """
}
