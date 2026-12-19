//
//  OlympusContactSheet.swift
//  Psyche - renders the Olympus avatars to a static HTML/SVG contact sheet.
//
//  This is the design-review artifact for the Greek avatar engine: it uses
//  the exact same pure `OlympusEngine.frame` output that `OlympusAvatarView`
//  paints in Canvas, flattened to SVG paths. No SwiftUI needed.
//
//  Usage:
//    xcrun swiftc <engine files> OlympusContactSheet.swift -o contact-sheet
//    ./contact-sheet olympus-avatars.html
//

import Foundation

@main
enum OlympusContactSheet {
    static func hex(_ c: OlympusRGB) -> String {
        let r = Int((c.r * 255).rounded())
        let g = Int((c.g * 255).rounded())
        let b = Int((c.b * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func pathData(_ polygon: OlympusPolygon) -> String {
        guard let first = polygon.first else { return "" }
        var out = "M\(String(format: "%.1f", first.x)) \(String(format: "%.1f", first.y))"
        for p in polygon.dropFirst() {
            out += "L\(String(format: "%.1f", p.x)) \(String(format: "%.1f", p.y))"
        }
        return out + "Z"
    }

    static func svg(_ frame: OlympusFrame, maskID: String) -> String {
        var out = "<svg viewBox=\"0 0 512 512\" xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" height=\"100%\">"
        out += "<defs><mask id=\"\(maskID)\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"512\" height=\"512\">"
        out += "<rect x=\"0\" y=\"0\" width=\"512\" height=\"512\" fill=\"#FFFFFF\"/>"
        for hole in frame.eyeHoles {
            out += "<path d=\"\(pathData(hole))\" fill=\"#000000\"/>"
        }
        out += "</mask></defs><g mask=\"url(#\(maskID))\">"
        for group in frame.base {
            let fill = hex(group.color)
            for poly in group.polygons {
                out += "<path d=\"\(pathData(poly))\" fill=\"\(fill)\"/>"
            }
        }
        out += "</g><g>"
        for group in frame.overlay {
            let fill = hex(group.color)
            for poly in group.polygons {
                out += "<path d=\"\(pathData(poly))\" fill=\"\(fill)\"/>"
            }
        }
        out += "</g></svg>"
        return out
    }

    static func cell(_ god: OlympusGod, state: String, time: Double, background: String, index: Int, size: Double = 132, label: String? = nil) -> String {
        let frame = OlympusEngine.frame(god: god, stateName: state, time: time, stateTime: time)
        let caption = label ?? state
        return "<figure class=\"cell\" style=\"background:\(background)\">"
            + "<div class=\"art\">\(svg(frame, maskID: "m\(index)"))</div>"
            + "<figcaption>\(caption)</figcaption></figure>"
    }

    static func main() {
        let args = CommandLine.arguments
        let outputPath = args.count > 1 ? args[1] : "olympus-avatars.html"
        let states: [(String, String, Double)] = [
            ("idle", "idle", 0.6),
            ("happy", "happy", 0.8),
            ("thinking", "thinking", 1.5),
            ("surprised", "surprised", 0.8),
            ("sleeping", "sleeping", 0.7),
            ("showcase", "showcase", 1.2),
        ]
        let backgrounds = ["#F6F1E7", "#F1D7B0", "#17171F"]
        var maskCounter = 0
        var html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Olympus Greek Avatars - Contact Sheet</title>
        <style>
        :root{color-scheme:dark}
        *{box-sizing:border-box}
        body{margin:0;background:#0F0F15;color:#F2EEE6;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
        .wrap{max-width:1480px;margin:0 auto;padding:40px 28px 80px}
        h1{font-size:30px;margin:0 0 6px;letter-spacing:-.02em}
        p.sub{margin:0 0 30px;color:#9C98A8;font-size:13px;line-height:1.5}
        h2{font-size:18px;margin:44px 0 14px;border-top:1px solid #2A2A35;padding-top:22px}
        .heroes{display:grid;grid-template-columns:repeat(3,1fr);gap:14px}
        .heroes .cell{height:320px}
        .grid{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:10px}
        .cell{margin:0;border-radius:16px;overflow:hidden;display:flex;flex-direction:column;align-items:stretch}
        .cell .art{flex:1;padding:8px;min-height:0}
        .cell figcaption{font-size:11px;letter-spacing:.02em;padding:6px 4px 8px;text-align:center;background:#0F0F15;color:#A9A5B6;text-transform:uppercase}
        .god-row{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:8px;margin-bottom:8px}
        .god-label{grid-column:1/-1;display:flex;align-items:baseline;gap:10px;margin:16px 0 2px}
        .god-label strong{font-size:15px}
        .god-label span{font-size:12px;color:#8B8798}
        .god-label code{font-size:11px;color:#C9B26A;margin-left:auto}
        .smallrow{display:flex;flex-wrap:wrap;gap:10px;align-items:flex-end}
        .small{background:#F6F1E7;border-radius:12px;padding:6px;display:flex;flex-direction:column;align-items:center;gap:3px}
        .small .art{width:var(--s);height:var(--s)}
        .small span{font-size:9px;color:#5A4C3B}
        .states{display:grid;grid-template-columns:repeat(8,minmax(0,1fr));gap:8px}
        .states .cell{height:112px}
        .states .cell figcaption{font-size:9px;padding:3px 2px 5px}
        .states .cell .art{padding:2px}
        .note{font-size:12px;color:#B9A56A;margin-top:8px}
        </style></head><body><div class="wrap">
        <h1>Olympus &mdash; Greek avatars</h1>
        <p class="sub">Same pure <code>OlympusEngine.frame</code> output the app paints in Canvas, flattened to SVG. 15 gods &middot; 3 flat inks &middot; Grok-style parametric solids, orthographic projection and eye holes.</p>
        <h2>Zeus on light / warm / dark</h2><div class="heroes">
        """
        for (i, bg) in backgrounds.enumerated() {
            html += cell(.zeus, state: "idle", time: 0.6, background: bg, index: maskCounter, label: "idle on \(bg)")
            maskCounter += 1
        }
        html += "</div><h2>Roster &mdash; six states each</h2>"
        for god in OlympusGod.allCases {
            html += "<div class=\"god-label\"><strong>\(god.displayName)</strong><span>\(god.title)</span><code>\(god.iconToken)</code></div><div class=\"god-row\">"
            for (stateName, label, time) in states {
                let bg = stateName == "thinking" ? "#17171F" : "#F6F1E7"
                html += cell(god, state: stateName, time: time, background: bg, index: maskCounter, label: label)
                maskCounter += 1
            }
            html += "</div>"
        }
        html += "<h2>Small sizes &mdash; 20 / 28 / 40 / 56 / 84 px</h2><div class=\"smallrow\">"
        let sizes: [(Double, OlympusDetail)] = [(20, .compact), (28, .compact), (40, .compact), (56, .full), (84, .full)]
        for god in OlympusGod.allCases {
            for (size, detail) in sizes {
                let frame = OlympusEngine.frame(god: god, state: .idle, time: 0.6, stateTime: 0.6, detail: detail)
                html += "<div class=\"small\" style=\"--s:\(size)px\"><div class=\"art\">\(svg(frame, maskID: "m\(maskCounter)"))</div><span>\(size == 20 || size == 84 ? god.displayName : "&nbsp;")</span></div>"
                maskCounter += 1
            }
        }
        html += "</div><h2>All 53 states &mdash; Zeus at 0.9s</h2><div class=\"states\">"
        for state in OlympusStates.list {
            let frame = OlympusEngine.frame(god: .zeus, stateName: state.name, time: 0.9, stateTime: 0.9)
            html += "<figure class=\"cell\" style=\"background:#F6F1E7\"><div class=\"art\">\(svg(frame, maskID: "m\(maskCounter)"))</div><figcaption>\(state.name)</figcaption></figure>"
            maskCounter += 1
        }
        html += "</div><p class=\"note\">Generated by OlympusContactSheet. Eye holes are real SVG masks cut out of the base pass (destination-out in the app).</p>"
        html += "</div></body></html>"

        do {
            try html.write(toFile: outputPath, atomically: true, encoding: .utf8)
            print("wrote \(outputPath) (\(html.utf8.count) bytes, \(maskCounter) frames)")
        } catch {
            print("error: \(error)")
            exit(1)
        }
    }
}
