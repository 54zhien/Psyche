//
//  GrokContactSheet.swift
//  Psyche - renders the original Grok Bot avatars to a static HTML/SVG sheet.
//
//  Design-review artifact: uses the exact `GrokEngine` output that
//  `GrokAvatarView` paints in Canvas, flattened to SVG. No SwiftUI needed.
//
//  Usage:
//    xcrun swiftc <engine files> GrokContactSheet.swift -o grok-contact-sheet
//    ./grok-contact-sheet grok-avatars.html
//

import Foundation

@main
enum GrokContactSheet {
    static func hex(_ c: GrokRGB) -> String {
        let r = max(0, min(255, Int((c.r * 255).rounded())))
        let g = max(0, min(255, Int((c.g * 255).rounded())))
        let b = max(0, min(255, Int((c.b * 255).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func pathData(_ polygon: [GrokRenderPoint]) -> String {
        guard let first = polygon.first else { return "" }
        var out = "M\(String(format: "%.1f", first.x)) \(String(format: "%.1f", first.y))"
        for p in polygon.dropFirst() {
            out += "L\(String(format: "%.1f", p.x)) \(String(format: "%.1f", p.y))"
        }
        return out + "Z"
    }

    static func svg(_ frame: GrokFrame) -> String {
        var out = "<svg viewBox=\"0 0 512 512\" xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" height=\"100%\">"
        for fill in frame.fills {
            let color = hex(fill.color)
            let rule = fill.evenOdd ? "evenodd" : "nonzero"
            var d = ""
            for polygon in fill.polygons {
                d += pathData(polygon)
            }
            if !d.isEmpty {
                out += "<path d=\"\(d)\" fill=\"\(color)\" fill-opacity=\"\(String(format: "%.3f", fill.opacity))\" fill-rule=\"\(rule)\"/>"
            }
        }
        out += "</svg>"
        return out
    }

    static func escape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func cell(_ frame: GrokFrame, caption: String, pixel: Int) -> String {
        """
        <div class="cell">
          <div class="art" style="width:\(pixel)px;height:\(pixel)px">\(svg(frame))</div>
          <div class="caption">\(escape(caption))</div>
        </div>
        """
    }

    static func section(_ title: String, _ subtitle: String, _ body: String) -> String {
        """
        <section>
          <h2>\(escape(title))</h2>
          <p class="sub">\(escape(subtitle))</p>
          \(body)
        </section>
        """
    }

    static func main() {
        let args = CommandLine.arguments
        let outputPath = args.count > 1 ? args[1] : "grok-avatars.html"

        let black = GrokAvatarIdentity(shape: .sphere, colorID: "black")
        let states = OlympusStates.all.values.sorted { $0.order < $1.order }

        // 25 shapes × 11 colorways at idle, t = 0.6s.
        var matrix = ""
        for shape in GrokShape.allCases {
            var row = "<div class=\"row\"><div class=\"rowlabel\">\(escape(shape.displayName))</div><div class=\"rowcells\">"
            for color in GrokColorways.all {
                let identity = GrokAvatarIdentity(shape: shape, colorID: color.id)
                let frame = GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6)
                row += cell(frame, caption: color.id, pixel: 58)
            }
            row += "</div></div>"
            matrix += row
        }
        let shapesSection = section(
            "25 official shapes × 11 official colorways",
            "Idle at t = 0.6s. Flat single ink fill; the eyes are even-odd holes cut from the body.",
            "<div class=\"matrix\">\(matrix)</div>"
        )

        // All 53 official states on the default sphere/black avatar at 9s? No:
        // 0.9s, which shows idle, most expressions and the first frame of the
        // shot-limited morphs.
        var stateCells = ""
        for state in states {
            let frame = GrokEngine.previewFrame(identity: black, stateName: state.name, time: 0.9)
            stateCells += cell(frame, caption: state.name, pixel: 106)
        }
        let statesSection = section(
            "All 53 official states — sphere / black at t = 0.9s",
            "Same engine and state machine the app runs. Shot-limited morphs (progress, spawning/gather) return to the face between shots.",
            "<div class=\"grid states\">\(stateCells)</div>"
        )

        // 13 official morph compositions across time.
        let morphStates: [(state: String, title: String)] = [
            ("thinking", "dots"), ("orbit", "orbit"), ("radar", "radar"),
            ("progress", "progress"), ("spawning", "gather"), ("dictating", "wave"),
            ("sending", "send"), ("receiving", "receive"), ("uploading", "dock"),
            ("bouncing", "ball"), ("writing", "pencil"), ("alerting", "bang"),
            ("powering-down", "standby"),
        ]
        let times: [Double] = [0.3, 0.8, 1.5, 2.6]
        var morphRows = ""
        for entry in morphStates {
            var row = "<div class=\"row\"><div class=\"rowlabel\">\(escape("\(entry.title) · \(entry.state)"))</div><div class=\"rowcells\">"
            for time in times {
                let frame = GrokEngine.previewFrame(
                    identity: GrokAvatarIdentity(shape: .sphere, colorID: "black"),
                    stateName: entry.state,
                    time: time
                )
                row += cell(frame, caption: "t = \(time)s", pixel: 74)
            }
            row += "</div></div>"
            morphRows += row
        }
        let morphSection = section(
            "13 official morph compositions across time",
            "Progress and gather are shot-limited: 2.5s / 2.0s on, then a 1.5s pause before repeating.",
            "<div class=\"matrix\">\(morphRows)</div>"
        )

        // Small sizes row (the Soul icon is often drawn at 18–36pt).
        let smallSizes = [20, 28, 40, 56, 84]
        let featured: [GrokShape] = [.sphere, .cloud, .heartChubby, .starFlower, .sparkle, .leaf, .arch, .hex]
        var smallRows = ""
        for shape in featured {
            let identity = GrokAvatarIdentity(shape: shape, colorID: shape == .sphere ? "black" : "orange")
            var row = "<div class=\"row\"><div class=\"rowlabel\">\(escape(shape.displayName))</div><div class=\"rowcells smallrow\">"
            for size in smallSizes {
                let frame = GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6)
                row += """
                <div class="cell"><div class="smallart" style="width:\(size)px;height:\(size)px">\(svg(frame))</div><div class="caption">\(size)px</div></div>
                """
            }
            row += "</div></div>"
            smallRows += row
        }
        let smallSection = section(
            "Small sizes — 20 / 28 / 40 / 56 / 84 px",
            "Idle still, SVG scaled down exactly like the Canvas view. Eyes stay open and legible at 20px.",
            "<div class=\"matrix\">\(smallRows)</div>"
        )

        // Shapes on a dark surface: the picker preview sheet uses
        // secondarySystemGroupedBackground, which is dark in dark mode.
        var darkCells = ""
        for color in GrokColorways.all {
            let identity = GrokAvatarIdentity(shape: .sphere, colorID: color.id)
            let frame = GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6)
            darkCells += cell(frame, caption: color.id, pixel: 74)
        }
        let darkSection = section(
            "All 11 colorways on a light card",
            "In dark mode the app swaps black ink to warm ivory for legibility; colors stay official.",
            "<div class=\"grid inset\">\(darkCells)</div>"
        )

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Psyche — Original Grok Bot avatars</title>
        <style>
          :root { color-scheme: dark; }
          * { box-sizing: border-box; }
          body { margin: 0; padding: 40px 48px 80px; background: #111113; color: #F2EFE6;
                 font-family: ui-monospace, "SF Mono", Menlo, monospace; }
          h1 { font-size: 26px; letter-spacing: 0.02em; margin: 0 0 8px; }
          .lead { color: #A7A39A; font-size: 13px; line-height: 1.6; max-width: 880px; margin: 0 0 36px; }
          section { margin: 0 0 56px; }
          h2 { font-size: 17px; margin: 0 0 4px; color: #F2EFE6; }
          .sub { color: #85827B; font-size: 12px; margin: 0 0 16px; line-height: 1.5; }
          .matrix { display: flex; flex-direction: column; gap: 8px; }
          .row { display: flex; align-items: flex-start; gap: 14px; }
          .rowlabel { width: 150px; flex: none; padding-top: 6px; font-size: 11px; color: #C9C5BB; }
          .rowcells { display: flex; gap: 6px; flex-wrap: wrap; }
          .cell { display: flex; flex-direction: column; align-items: center; gap: 3px; }
          .art { background: #F6F1E8; border-radius: 16px; overflow: hidden; }
          .smallart { background: #F6F1E8; border-radius: 22%; overflow: hidden; }
          .caption { font-size: 9px; color: #827E76; text-align: center; line-height: 1.2; }
          .grid { display: flex; flex-wrap: wrap; gap: 8px; }
          .grid.states { gap: 6px; }
          .grid.states .art { border-radius: 14px; }
          .grid.states .cell { width: 112px; }
          .grid.inset { background: #F6F1E8; border-radius: 22px; padding: 18px; gap: 4px; }
          .grid.inset .art { background: transparent; }
          .grid.inset .caption { color: #6B675F; }
          .smallrow { align-items: flex-end; }
          footer { color: #605D57; font-size: 11px; margin-top: 24px; }
        </style>
        </head>
        <body>
        <h1>Psyche — Original Grok Bot avatars</h1>
        <p class="lead">Generated by GrokContactSheet from the pure GrokEngine output. Every cell is flat single-ink SVG:
        the body and morph decor share one color, and the eyes are real even-odd holes cut straight out of the body —
        the same geometry GrokAvatarView fills in Canvas. Card backgrounds sit behind the SVG so the cutouts read.</p>
        \(shapesSection)
        \(statesSection)
        \(morphSection)
        \(smallSection)
        \(darkSection)
        <footer>Engine: GrokShapeKit (25 silhouettes) · GrokFaceKit (eye projection + expression machine) ·
        GrokDecorKit (13 official morph compositions) · official 53 states / 28 motion clips · 11 ink colors.</footer>
        </body>
        </html>
        """

        do {
            try html.write(toFile: outputPath, atomically: true, encoding: .utf8)
            print("wrote \(outputPath) (\(html.utf8.count) bytes)")
        } catch {
            print("error writing \(outputPath): \(error)")
            exit(1)
        }
    }
}
