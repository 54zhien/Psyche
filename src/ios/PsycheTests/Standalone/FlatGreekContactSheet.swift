import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreText
#endif

/// Offline Flat Greek v2 contact sheet generator.
///
/// Usage: `flat-greek-contact-sheet [output.html]`
/// Defaults to `build/flat-greek/index.html` and creates parent directories.
///
/// Every preview is emitted as plain SVG polygons produced by
/// `FlatGreekEngine` — the same frames the app draws with SwiftUI Canvas.
/// Repeated stills are shared through <symbol>/<use> to keep the page small.
@main
enum FlatGreekContactSheet {

    static func main() {
        let arguments = CommandLine.arguments
        let outputPath = arguments.count > 1 && !arguments[1].isEmpty ? arguments[1] : "build/flat-greek/index.html"
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let outputURL = URL(fileURLWithPath: outputPath, relativeTo: cwd).standardizedFileURL

        do {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            // Animated GIFs are rendered alongside the HTML when CoreGraphics /
            // ImageIO are available (macOS CI). Elsewhere the sheet is HTML-only.
            let motionDirectory = outputURL.deletingLastPathComponent().appendingPathComponent("motion", isDirectory: true)
            let motion = writeMotionPreviews(into: motionDirectory)
            let html = buildHTML(motion: motion)
            try html.write(to: outputURL, atomically: true, encoding: .utf8)
            print("Wrote \(outputURL.path) (\(html.utf8.count) bytes)")
            for clip in motion {
                print("Linked motion \(clip.file)")
            }
        } catch {
            print("Failed to write \(outputURL.path): \(error)")
            exit(1)
        }
    }

    // MARK: - Symbol registry

    private final class Sheet {
        var symbols: [String] = []
        var symbolIDs = Set<String>()

        /// Registers `frame` as a reusable SVG symbol and returns its id.
        func define(_ id: String, _ frame: FlatGreekFrame) -> String {
            if !symbolIDs.contains(id) {
                symbolIDs.insert(id)
                symbols.append("<symbol id=\"\(id)\" viewBox=\"0 0 512 512\">\(Sheet.frameBody(frame))</symbol>")
            }
            return id
        }

        static func frameBody(_ frame: FlatGreekFrame) -> String {
            var parts: [String] = []
            parts.reserveCapacity(frame.fills.count)
            for fill in frame.fills {
                let hex = contactHex(fill.color)
                for poly in fill.polygons where poly.count >= 3 {
                    var s = "<polygon fill=\"#\(hex)\" points=\""
                    for (i, p) in poly.enumerated() {
                        if i > 0 { s.append(" ") }
                        s.append(contactFmt1(p.x))
                        s.append(",")
                        s.append(contactFmt1(p.y))
                    }
                    s.append("\"/>")
                    parts.append(s)
                }
            }
            return parts.joined()
        }
    }

    private static func contactHex(_ c: FlatGreekRGB) -> String {
        String(format: "%06X", c.hex)
    }

    private static func contactFmt1(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(format: "%.1f", value)
    }

    private static func contactFmt2(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(format: "%.2f", value)
    }

    private static func contactFmtInt(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(format: "%.0f", value)
    }

    // MARK: - HTML assembly

    private static func buildHTML(motion: [FlatGreekMotionClip]) -> String {
        let sheet = Sheet()
        var out: [String] = []
        let gods = FlatGreekGod.allCases
        var specs: [FlatGreekGod: FlatGreekSpec] = [:]
        var colors: [FlatGreekGod: FlatGreekColors] = [:]
        var idleIDs: [FlatGreekGod: String] = [:]
        var idleFrames: [FlatGreekGod: FlatGreekFrame] = [:]

        for god in gods {
            let spec = FlatGreekCatalog.spec(for: god)
            specs[god] = spec
            colors[god] = FlatGreekCatalog.colors(for: god)
            // Clean rest still: resting expression, no blink/gaze drift, so
            // every hero card shows both solid ivory eyes open.
            let restPose = FlatGreekPose(state: .idle, expression: spec.restingExpression)
            let frame = FlatGreekEngine.render(spec: spec, pose: restPose, time: 0)
            idleFrames[god] = frame
            idleIDs[god] = sheet.define("g-\(god.rawValue)-idle", frame)
        }

        out.append("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">")
        out.append("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">")
        out.append("<title>Flat Greek v3 — domain-form clay gods</title>")
        out.append("<style>\(css)</style></head><body><div class=\"page\">")

        // Header
        out.append("<header class=\"hero\">")
        out.append("<div class=\"eyebrow\">Psyche · Bot Avatars · Redesign v3</div>")
        out.append("<h1>Flat Greek <em>v3</em></h1>")
        out.append("<p class=\"lede\">Domain-form clay gods: each body silhouette is its own symbol — Apollo is a sun disc with eight ray lobes, Poseidon a water drop with a wave crest, Dionysus an amphora — dressed in body regalia (peplos belt and pleats, pearl sash, baldric, woven shawl, medals and brooches) with hard crescent shadows, beveled accents and big solid ivory eyes. Pure flat vector — no gradients, blur, filters or external assets.</p>")
        out.append("<div class=\"stats\">")
        let stats: [(String, String)] = [
            ("15", "gods"),
            ("13", "activity states"),
            ("16", "eye expressions"),
            ("8", "flat tones per god"),
            ("448pt", "auto-fit box"),
        ]
        for (value, label) in stats {
            out.append("<div class=\"stat\"><strong>\(value)</strong><span>\(label)</span></div>")
        }
        out.append("</div></header>")

        // Spotlight: Zeus on three grounds
        out.append("<section class=\"section\"><h2>Zeus — master rig on light, warm &amp; dark grounds</h2>")
        out.append("<p class=\"sub\">Storm-cloud body with a three-point gold crown hugging the brow, a pale enamel lightning-bolt sash across the chest, beveled crown band with shine, and big solid ivory eyes that sit level on the face and slide across it with their gaze. Hard-edged crescent shadows plus a lit-side rim highlight on every lobe give flat dimensionality without a single gradient.</p>")
        out.append("<div class=\"spot-grid\">")
        let zeusID = idleIDs[.zeus] ?? ""
        out.append(spotCard(id: zeusID, label: "Light · cream card", cls: "light", size: 300))
        out.append(spotCard(id: zeusID, label: "Warm · parchment card", cls: "warm", size: 300))
        out.append(spotCard(id: zeusID, label: "Dark · night card", cls: "dark", size: 300))
        out.append("</div></section>")

        // Motion previews (animated GIFs rendered by the Swift engine on CI)
        if !motion.isEmpty {
            out.append("<section class=\"section\"><h2>Motion previews — animated GIFs</h2>")
            out.append("<p class=\"sub\">Frame-by-frame renders of the same Swift engine the app runs (poses sampled every 0.06s). They show live breathing, level eyes sliding across the face with the body leaning and the key light orbiting (crescent shadows and rim highlights sweeping, bevels turning, shadow thickness breathing), asymmetric blinking with a small reopen overshoot, the full idle cycle, and how the app's 0.32s pose cross-fade moves between all 13 activity states.</p>")
            out.append("<div class=\"motion-grid\">")
            for clip in motion {
                let cls = clip.width > 420 ? "motion-card wide" : "motion-card"
                out.append("<figure class=\"\(cls)\"><img src=\"\(clip.file)\" alt=\"\(clip.title)\" width=\"\(clip.width)\" height=\"\(clip.height)\" loading=\"lazy\"><figcaption><strong>\(clip.title)</strong><span>\(clip.detail)</span></figcaption></figure>")
            }
            out.append("</div></section>")
        }

        // All 15 gods
        out.append("<section class=\"section\"><h2>All 15 gods</h2>")
        out.append("<p class=\"sub\">Each card: 190px idle still, name, SOUL.md token, light small sizes (20–56px) and dark micro chips (20/28/40px). Every god answers to <code>greek:&lt;god&gt;</code>.</p>")
        out.append("<div class=\"god-grid\">")
        for god in gods {
            let id = idleIDs[god] ?? ""
            out.append("<article class=\"god-card\">")
            out.append("<div class=\"god-art\">\(useSVG(id, size: 190))</div>")
            out.append("<div class=\"god-name\">\(god.displayName)</div>")
            out.append("<div class=\"god-title\">\(god.title)</div>")
            out.append("<code class=\"token\">\(god.iconToken)</code>")
            out.append("<div class=\"mini-sizes\">")
            for s in [20, 24, 28, 40, 56] {
                out.append("<span class=\"sz\">\(useSVG(id, size: s))<i>\(s)</i></span>")
            }
            out.append("</div>")
            out.append("<div class=\"mini-dark\">")
            out.append("<span class=\"dark-tag\">dark</span>")
            for s in [20, 28, 40] {
                out.append("<span class=\"sz sz-dark\">\(useSVG(id, size: s))<i>\(s)</i></span>")
            }
            out.append("</div>")
            out.append("</article>")
        }
        out.append("</div></section>")

        // Closeups
        out.append("<section class=\"section\"><h2>Closeups — 340px</h2>")
        out.append("<p class=\"sub\">Readable domain silhouette → crown + body regalia (garments, sashes, badges, brooches pinned to the clay) → a few high-contrast accents → clean face space. Each god lists its lobes, accent solids and 8-tone palette.</p>")
        out.append("<div class=\"close-grid\">")
        for god in gods {
            let id = idleIDs[god] ?? ""
            guard let spec = specs[god], let cols = colors[god] else { continue }
            out.append("<article class=\"close-card\">")
            out.append("<div class=\"close-art\">\(useSVG(id, size: 340))</div>")
            out.append("<div class=\"close-meta\">")
            out.append("<div><strong>\(god.displayName)</strong> <span>\(god.title)</span></div>")
            out.append("<code>\(god.iconToken)</code>")
            out.append("</div>")
            out.append("<div class=\"chips\">")
            out.append("<span class=\"chip\">\(spec.lobes.count) lobes</span>")
            out.append("<span class=\"chip\">\(spec.parts.count) accent solids</span>")
            out.append("<span class=\"chip\">lean \(contactFmtInt(spec.leanDegrees))°</span>")
            if let frame = idleFrames[god] {
                out.append("<span class=\"chip\">rest \(contactFmtInt(frame.bounds.width))×\(contactFmtInt(frame.bounds.height))pt</span>")
            }
            out.append("</div>")
            out.append("<div class=\"swatches\">")
            let tones: [(String, FlatGreekRGB)] = [
                ("body", cols.body), ("shade", cols.shade), ("light", cols.light),
                ("accent", cols.accent), ("accShade", cols.accentShade), ("accLight", cols.accentLight),
                ("ink", cols.ink), ("ivory", cols.ivory),
            ]
            for (name, c) in tones {
                let hex = contactHex(c)
                out.append("<span class=\"sw\" title=\"\(name) #\(hex)\" style=\"background:#\(hex)\"></span>")
            }
            out.append("<span class=\"sw-note\">body · shade · light · accent · accentShade · accentLight · ink · ivory</span>")
            out.append("</div></article>")
        }
        out.append("</div></section>")

        // Gaze, body & light follow
        out.append("<section class=\"section\"><h2>Gaze, body &amp; light follow</h2>")
        out.append("<p class=\"sub\">Gaze is real pair translation: the eyes slide across the face instead of only tilting in place. The same displacement warps the clay body (less at the base, more toward the crown) so the mass leans after the look, while the key light swings and every crescent shadow and accent bevel re-aims with it. Explicit poses, no idle cycle, so each step of the coupling is visible.</p>")
        let followGods: [FlatGreekGod] = [.zeus, .hera, .hestia]
        let followPoses: [(String, FlatGreekPose)] = [
            ("look left", FlatGreekPose(state: .idle, expression: .neutral, rotationDegrees: -3, gaze: FlatGreekPoint(x: -0.6, y: -0.1), faceOffset: FlatGreekPoint(x: -0.04, y: 0))),
            ("centre", FlatGreekPose(state: .idle, expression: .neutral)),
            ("look right", FlatGreekPose(state: .idle, expression: .neutral, rotationDegrees: 3, gaze: FlatGreekPoint(x: 0.6, y: 0.1), faceOffset: FlatGreekPoint(x: 0.04, y: 0))),
            ("look up", FlatGreekPose(state: .idle, expression: .neutral, gaze: FlatGreekPoint(x: 0.05, y: 0.6))),
            ("look down", FlatGreekPose(state: .idle, expression: .neutral, gaze: FlatGreekPoint(x: 0.05, y: -0.55))),
        ]
        for god in followGods {
            guard let spec = specs[god] else { continue }
            out.append("<h3 class=\"sub-h\">\(god.displayName)</h3><div class=\"cell-grid\">")
            for (i, item) in followPoses.enumerated() {
                let frame = FlatGreekEngine.render(spec: spec, pose: item.1, time: 0)
                let id = sheet.define("g-\(god.rawValue)-look-\(i)", frame)
                out.append(cell(id: id, label: item.0, size: 120))
            }
            out.append("</div>")
        }
        out.append("</section>")

        // Key light sweep — explicit lightSwing / lightGain poses
        out.append("<section class=\"section\"><h2>Key light sweep — Zeus</h2>")
        out.append("<p class=\"sub\">The key light is an explicit animated channel: it orbits the form and breathes its strength, so every crescent shadow and rim highlight re-aims, the shadow grows or thins, and the accent bevel turns with it. Body pose is held still — only the light moves.</p>")
        if let zeusSpec = specs[.zeus] {
            let orbitRow: [(String, FlatGreekPose)] = [-30, -15, 0, 15, 30].map { swing in
                ("swing \(swing > 0 ? "+" : "")\(swing)°", FlatGreekPose(state: .idle, expression: .neutral, lightSwing: Double(swing), lightGain: 1.0))
            }
            let gainRow: [(String, FlatGreekPose)] = [0.72, 0.9, 1.0, 1.15, 1.32].map { gain in
                ("gain \(gain)", FlatGreekPose(state: .idle, expression: .neutral, lightSwing: 0, lightGain: gain))
            }
            out.append("<h3 class=\"sub-h\">Orbit — lightSwing −30° … +30°</h3><div class=\"cell-grid\">")
            for (i, item) in orbitRow.enumerated() {
                let frame = FlatGreekEngine.render(spec: zeusSpec, pose: item.1, time: 0)
                let id = sheet.define("g-zeus-orbit-\(i)", frame)
                out.append(cell(id: id, label: item.0, size: 120))
            }
            out.append("</div>")
            out.append("<h3 class=\"sub-h\">Strength — lightGain 0.72 … 1.32</h3><div class=\"cell-grid\">")
            for (i, item) in gainRow.enumerated() {
                let frame = FlatGreekEngine.render(spec: zeusSpec, pose: item.1, time: 0)
                let id = sheet.define("g-zeus-gain-\(i)", frame)
                out.append(cell(id: id, label: item.0, size: 120))
            }
            out.append("</div>")
        }
        out.append("</section>")

        // Sizes at a glance
        out.append("<section class=\"section\"><h2>Sizes at a glance — light &amp; dark</h2>")
        out.append("<p class=\"sub\">Same rest still at 20 / 24 / 28 / 40 / 56 / 84pt on cream and night grounds. App icons run 18–36pt; settings preview 72pt.</p>")
        out.append("<div class=\"size-table\">")
        for god in gods {
            let id = idleIDs[god] ?? ""
            out.append("<div class=\"size-row\">")
            out.append("<div class=\"size-name\">\(god.displayName)</div>")
            out.append("<div class=\"size-strip light-strip\">")
            for s in [20, 24, 28, 40, 56, 84] {
                out.append("<span class=\"sz\">\(useSVG(id, size: s))<i>\(s)</i></span>")
            }
            out.append("</div>")
            out.append("<div class=\"size-strip dark-strip\">")
            for s in [20, 24, 28, 40, 56, 84] {
                out.append("<span class=\"sz sz-dark\">\(useSVG(id, size: s))<i>\(s)</i></span>")
            }
            out.append("</div></div>")
        }
        out.append("</div></section>")

        // Expressions
        out.append("<section class=\"section\"><h2>Expressions — 16 eye presets</h2>")
        out.append("<p class=\"sub\">Bent-capsule eyes: level tall pills at rest, wide surprises, ∩ happy arches with clear gaps between the two eyes, ∪ sleepy arcs, slanted angry (outer-high) and sad (inner-high) brows, side-eye wary dashes and the flat unimpressed line. Every eye stays a solid ivory fill.</p>")
        let expressionGods: [FlatGreekGod] = [.zeus, .athena, .hades, .aphrodite]
        for god in expressionGods {
            guard let spec = specs[god] else { continue }
            out.append("<h3 class=\"sub-h\">\(god.displayName)</h3><div class=\"cell-grid\">")
            for expression in FlatGreekExpression.allCases {
                let pose = FlatGreekPose(state: .idle, expression: expression)
                let frame = FlatGreekEngine.render(spec: spec, pose: pose, time: 0)
                let id = sheet.define("g-\(god.rawValue)-e-\(expression.rawValue)", frame)
                out.append(cell(id: id, label: expression.rawValue, size: 104))
            }
            out.append("</div>")
        }
        out.append("</section>")

        // States
        out.append("<section class=\"section\"><h2>Activity states — 13 poses in motion</h2>")
        out.append("<p class=\"sub\">OlympusActivityCenter raw kinds map through <code>FlatGreekState.activity(_:)</code>. Each state has its own expression, gaze, rhythm and crown sway; frames sampled at t = 1.2s.</p>")
        for god in [FlatGreekGod.zeus, .hades] {
            guard let spec = specs[god] else { continue }
            out.append("<h3 class=\"sub-h\">\(god.displayName)</h3><div class=\"cell-grid state-grid\">")
            for state in FlatGreekState.allCases {
                let frame = FlatGreekEngine.frame(spec: spec, state: state, time: 1.2)
                let id = sheet.define("g-\(god.rawValue)-s-\(state.rawValue)", frame)
                out.append(cell(id: id, label: state.rawValue, size: 112))
            }
            out.append("</div>")
        }

        // Motion strips
        out.append("<h3 class=\"sub-h\">Zeus keyframe strips</h3>")
        out.append("<p class=\"sub\">Six consecutive frames across each motion: idle blink, the wink block of the idle cycle, celebrate hop, thinking drift and sleeping breath.</p>")
        if let zeusSpec = specs[.zeus] {
            let strips: [(String, FlatGreekState, [Double])] = [
                ("idle · blink", .idle, [0.0, 0.043, 0.087, 0.13, 0.173, 0.217]),
                ("idle cycle · wink block", .idle, [3.22, 3.30, 3.38, 3.46, 3.54, 3.60]),
                ("celebrate · hop", .celebrate, [0.90, 0.98, 1.06, 1.14, 1.22, 1.30]),
                ("thinking · drift", .thinking, [0.90, 1.15, 1.40, 1.65, 1.90, 2.15]),
                ("sleeping · breath", .sleeping, [0.90, 1.35, 1.80, 2.25, 2.70, 3.15]),
            ]
            out.append("<div class=\"strips\">")
            for (si, item) in strips.enumerated() {
                let (title, state, times) = item
                out.append("<div class=\"strip\"><div class=\"strip-title\">\(title)</div><div class=\"strip-frames\">")
                for (i, t) in times.enumerated() {
                    let frame = FlatGreekEngine.frame(spec: zeusSpec, state: state, time: t)
                    let id = sheet.define("m-zeus-\(si)-\(i)", frame)
                    out.append("<span class=\"strip-frame\">\(useSVG(id, size: 78))<i>t=\(contactFmt2(t))</i></span>")
                }
                out.append("</div></div>")
            }
            out.append("</div>")
        }
        out.append("</section>")

        // App contexts
        out.append("<section class=\"section\"><h2>App contexts — picker &amp; settings</h2>")
        out.append("<p class=\"sub\">Simulated picker tiles at 34pt (BotEditorSheet strip · 56pt grid in Soul Settings) and a 72pt settings preview on light &amp; dark surfaces.</p>")
        out.append("<div class=\"context\">")
        out.append("<div class=\"ctx-label\">Picker strip · 34pt icons in 44pt tiles</div>")
        out.append("<div class=\"tile-row\">")
        for god in gods {
            out.append("<div class=\"tile tile-light\">\(useSVG(idleIDs[god] ?? "", size: 34))</div>")
        }
        out.append("</div>")
        out.append("<div class=\"ctx-label\">Grid tiles · 56pt icons</div>")
        out.append("<div class=\"grid-row\">")
        for god in gods {
            out.append("<div class=\"picker-tile\"><div class=\"picker-art\">\(useSVG(idleIDs[god] ?? "", size: 56))</div><strong>\(god.displayName)</strong><span>\(god.title)</span></div>")
        }
        out.append("</div>")
        out.append("<div class=\"ctx-label\">Settings preview · 72pt (light)</div>")
        out.append("<div class=\"preview-row\">")
        for god in [FlatGreekGod.zeus, .athena, .aphrodite, .hermes, .hades] {
            out.append("<div class=\"preview-card light\"><div class=\"preview-art\">\(useSVG(idleIDs[god] ?? "", size: 72))</div><div><strong>\(god.displayName)</strong><span>\(god.title)</span><code>\(god.iconToken)</code></div></div>")
        }
        out.append("</div>")
        out.append("<div class=\"ctx-label\">Settings preview · 72pt (dark)</div>")
        out.append("<div class=\"preview-row dark-row\">")
        for god in [FlatGreekGod.poseidon, .artemis, .hephaestus, .dionysus, .hestia] {
            out.append("<div class=\"preview-card dark\"><div class=\"preview-art\">\(useSVG(idleIDs[god] ?? "", size: 72))</div><div><strong>\(god.displayName)</strong><span>\(god.title)</span><code>\(god.iconToken)</code></div></div>")
        }
        out.append("</div>")
        out.append("</div></section>")

        // Anatomy / design language
        out.append("<section class=\"section\"><h2>Design language — v3 domain forms</h2>")
        out.append("<div class=\"notes\">")
        out.append(noteCard(
            title: "1 · Flat dimensionality",
            body: "Every clay lobe is a flat base color plus a hard-edged crescent shadow computed analytically in ellipse space (light from the upper left). Every accent solid is beveled with a down-right shade copy. No gradients, blur, filters or outline stacks — eight tones per god reused consistently across all 15."
        ))
        out.append(noteCard(
            title: "2 · Clear hierarchy",
            body: "Silhouette first (4–10 chunky lobes shaped like the god's domain symbol), then crown and body regalia — garments, sashes, badges and brooches rooted in the clay (swing: 0 so they stay on the body instead of swinging around the crown pivot) — then two or three high-contrast accents and clean face space. Nothing floats as a sticker; the face zone stays clear of centered ornaments that would read as a nose or smile."
        ))
        out.append(noteCard(
            title: "3 · Intentional shapes",
            body: "Zeus storm-cloud puffs + lightning-bolt sash · Hera bell peplos gown + pleated skirt, belt, hem & brooch + peacock fan · Poseidon water drop + breaking wave crest + shell medallion & foam bubbles · Demeter wheat-ear sheaf + husk leaves + grain crown & harvest medallion · Athena owl body (ear tufts, folded wings, tail) + olive wreath + aegis badge · Apollo sun disc ringed by eight ray lobes + lyre medallion · Artemis crescent-moon cradle horns + star constellation + phase medallion · Ares war-helm bust (pauldrons, cheek guards, chin) + swept crest + baldric & war boss · Aphrodite scallop-shell fan + pearl sash + rose brooch + tiara pearl · Hephaestus anvil body (horn, waist, base) + forge flames + rivets & ember bed · Hermes spread-wing body + chlamys drape, clasp & herald badge · Dionysus amphora body (lip, neck, shoulders, belly, foot, loops) + grapes, leaves & belly band · Hades tall hooded cloak + crystal tiara + clasp chain & wisps · Persephone six-petal blossom body + spring leaves + pomegranate brooch + blossom · Hestia hearth flame body + flame plumes + woven shawl & hearth badge."
        ))
        out.append(noteCard(
            title: "Eyes & gaze",
            body: "Every god leans gently right (lean −4° / −5°), but the eye pair is anchored on the centre of its main head lobe and levelled on screen — the engine cancels the lean in the pair tilt, so resting eyes sit side by side at the same height (no staggered pair). Expressions keep a clear gap between the two eyes (∩ arches never merge) and slant only on purpose: angry outer-high, sad inner-high. Gaze translates the pair across the face — idle wander, waiting scans, confused side-to-side, working glances — while the clay body warps after the look and the key light follows. No hands, no weapons — ornaments merge into body, brow or crown."
        ))
        out.append(noteCard(
            title: "Moving key light",
            body: "The key light is an explicit pose channel. lightSwing orbits the source (±25° in idle, choreographed in every state) and lightGain breathes its strength (0.70–1.35); every lobe's crescent shadow and lit-side rim highlight re-aims analytically, the shadow thickens or thins as the highlight does the opposite, and accent bevels rotate and lengthen with the light. Counter-rotation against pose tilt keeps the light screen-fixed while the body turns under it."
        ))
        out.append(noteCard(
            title: "Eyes stay solid",
            body: "The two ivory eyes are always the final fills — drawn as solid bent capsules (Bezier centerline + round caps), never holes, never destinationOut. Blinks follow the reference timing: snap shut to 0.10 openness, brief hold, reopen with a +6% overshoot that settles back to 1 — closing faster than reopening. They survive every expression, state, cross-fade and small size."
        ))
        out.append(noteCard(
            title: "Pure Swift vectors",
            body: "Model, geometry, face, engine and catalog are Foundation-only value types with deterministic math and no global mutable state. SwiftUI Canvas draws the flat RGB polygons; the standalone checks compile the same five files on CI."
        ))
        out.append("</div></section>")

        // Anatomy table
        out.append("<section class=\"section\"><h2>Catalog anatomy</h2>")
        out.append("<div class=\"size-table anatomy\">")
        for god in gods {
            guard let spec = specs[god], let cols = colors[god] else { continue }
            out.append("<div class=\"size-row\">")
            out.append("<div class=\"size-name\">\(god.displayName)<code>\(god.iconToken)</code></div>")
            out.append("<div class=\"anat-meta\"><span>\(spec.lobes.count) lobes</span><span>\(spec.parts.count) parts</span><span>lean \(contactFmtInt(spec.leanDegrees))°</span><span>resting \(spec.restingExpression.rawValue)</span></div>")
            out.append("<div class=\"anat-swatches\">")
            let tones: [FlatGreekRGB] = [cols.body, cols.shade, cols.light, cols.accent, cols.accentShade, cols.accentLight, cols.ink, cols.ivory]
            for c in tones {
                let hex = contactHex(c)
                out.append("<span class=\"anat-sw\" style=\"background:#\(hex)\"><i>#\(hex)</i></span>")
            }
            out.append("</div></div>")
        }
        out.append("</div></section>")

        out.append("<footer>Generated offline by <code>FlatGreekContactSheet</code> from the same vector engine the app renders. 512×512 canvas · rest silhouette auto-fit into a 448pt box · deterministic poses.</footer>")
        out.append("</div>")

        // Hidden symbol sheet
        out.append("<svg width=\"0\" height=\"0\" style=\"position:absolute\" aria-hidden=\"true\"><defs>")
        out.append(sheet.symbols.joined())
        out.append("</defs></svg>")
        out.append("</body></html>")
        return out.joined(separator: "\n")
    }

    // MARK: - Small HTML helpers

    private static func useSVG(_ id: String, size: Int) -> String {
        "<svg class=\"av\" viewBox=\"0 0 512 512\" width=\"\(size)\" height=\"\(size)\" aria-hidden=\"true\"><use href=\"#\(id)\"/></svg>"
    }

    private static func spotCard(id: String, label: String, cls: String, size: Int) -> String {
        "<figure class=\"spot-card \(cls)\"><div>\(useSVG(id, size: size))</div><figcaption>\(label)</figcaption></figure>"
    }

    private static func cell(id: String, label: String, size: Int) -> String {
        "<figure class=\"cell light\"><div>\(useSVG(id, size: size))</div><figcaption>\(label)</figcaption></figure>"
    }

    private static func noteCard(title: String, body: String) -> String {
        "<article class=\"note\"><h3>\(title)</h3><p>\(body)</p></article>"
    }

    // MARK: - Stylesheet

    private static let css = """
    :root {
      --bg: #14111b;
      --bg-soft: #1c1727;
      --ink: #f3ecdf;
      --muted: #b8acc8;
      --line: #332a45;
      --card: #F6F1E7;
      --card-warm: #F1D7B0;
      --card-dark: #17131f;
      --text-on-card: #2b2233;
      --gold: #F5B93B;
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: var(--bg); color: var(--ink); }
    body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif; -webkit-font-smoothing: antialiased; }
    .page { max-width: 1180px; margin: 0 auto; padding: 44px 24px 72px; }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
    svg.av { display: block; }
    .hero { padding-bottom: 8px; }
    .eyebrow { font-size: 11px; font-weight: 700; letter-spacing: 0.14em; text-transform: uppercase; color: var(--gold); margin-bottom: 12px; }
    h1 { font-size: 46px; line-height: 1.02; letter-spacing: -0.025em; margin: 0 0 14px; }
    h1 em { font-style: normal; color: var(--gold); }
    .lede { font-size: 16px; line-height: 1.55; color: var(--muted); max-width: 820px; margin: 0 0 22px; }
    .stats { display: flex; flex-wrap: wrap; gap: 10px; }
    .stat { background: var(--bg-soft); border: 1px solid var(--line); border-radius: 14px; padding: 10px 16px; display: flex; align-items: baseline; gap: 8px; }
    .stat strong { font-size: 20px; letter-spacing: -0.01em; }
    .stat span { font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.08em; }
    .section { margin-top: 52px; }
    .section h2 { font-size: 24px; letter-spacing: -0.015em; margin: 0 0 8px; padding-bottom: 10px; border-bottom: 1px solid var(--line); }
    .sub { color: var(--muted); font-size: 13.5px; line-height: 1.55; margin: 10px 0 18px; max-width: 860px; }
    .sub-h { font-size: 15px; letter-spacing: 0.02em; text-transform: uppercase; color: var(--muted); margin: 26px 0 10px; }
    .spot-grid { display: flex; flex-wrap: wrap; gap: 16px; }
    .spot-card { margin: 0; border-radius: 26px; padding: 14px 14px 12px; display: flex; flex-direction: column; align-items: center; }
    .spot-card figcaption { font-size: 11px; font-weight: 700; letter-spacing: 0.06em; text-transform: uppercase; margin-top: 8px; color: #4A3F58; }
    .spot-card.light { background: var(--card); color: var(--text-on-card); }
    .spot-card.warm { background: var(--card-warm); color: var(--text-on-card); }
    .spot-card.dark { background: var(--card-dark); border: 1px solid #342a50; }
    .spot-card.dark figcaption { color: #EFE6FF; }
    .god-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(216px, 1fr)); gap: 14px; }
    .god-card { background: var(--card); color: var(--text-on-card); border-radius: 24px; padding: 12px 12px 12px; display: flex; flex-direction: column; align-items: center; text-align: center; }
    .god-art { border-radius: 18px; }
    .god-name { font-size: 17px; font-weight: 750; letter-spacing: -0.01em; margin-top: 4px; }
    .god-title { font-size: 11.5px; color: #6C6078; margin-top: 1px; }
    .token { margin-top: 6px; font-size: 10.5px; background: #ECE4D6; color: #4A3F58; border-radius: 999px; padding: 2px 9px; }
    .mini-sizes { display: flex; align-items: flex-end; gap: 8px; margin-top: 10px; }
    .mini-sizes .sz { display: flex; flex-direction: column; align-items: center; gap: 2px; }
    .mini-sizes i { font-style: normal; font-size: 8.5px; color: #8A7E94; }
    .mini-dark { display: flex; align-items: flex-end; gap: 8px; margin-top: 8px; background: var(--card-dark); border-radius: 12px; padding: 6px 10px; }
    .dark-tag { font-size: 8.5px; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase; color: #B8ACC8; align-self: center; }
    .sz-dark i { color: #9A8EB0; }
    .close-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 14px; }
    .close-card { background: var(--card); color: var(--text-on-card); border-radius: 26px; padding: 10px 14px 14px; display: flex; flex-direction: column; }
    .close-art { display: flex; justify-content: center; }
    .close-meta { display: flex; align-items: baseline; justify-content: space-between; gap: 8px; margin-top: 4px; }
    .close-meta strong { font-size: 17px; letter-spacing: -0.01em; }
    .close-meta span { font-size: 11.5px; color: #6C6078; margin-left: 4px; }
    .close-meta code { font-size: 10px; color: #6C6078; }
    .chips { display: flex; flex-wrap: wrap; gap: 5px; margin-top: 8px; }
    .chip { background: #ECE4D6; color: #4A3F58; border-radius: 999px; padding: 2px 8px; font-size: 10px; }
    .swatches { display: flex; align-items: center; flex-wrap: wrap; gap: 5px; margin-top: 9px; }
    .sw { width: 15px; height: 15px; border-radius: 50%; box-shadow: inset 0 0 0 1px rgba(43, 34, 51, 0.16); flex: 0 0 15px; }
    .sw-note { font-size: 9px; color: #8A7E94; margin-left: 4px; }
    .size-table { display: flex; flex-direction: column; gap: 10px; }
    .size-row { display: grid; grid-template-columns: 128px 1fr 1fr; gap: 12px; align-items: center; }
    .size-name { font-size: 14px; font-weight: 700; letter-spacing: -0.005em; display: flex; flex-direction: column; gap: 2px; }
    .size-name code { font-size: 10px; font-weight: 400; color: var(--muted); }
    .size-strip { display: flex; align-items: flex-end; gap: 14px; border-radius: 16px; padding: 10px 14px; }
    .size-strip .sz { display: flex; flex-direction: column; align-items: center; gap: 3px; }
    .size-strip i { font-style: normal; font-size: 9px; }
    .light-strip { background: var(--card); color: var(--text-on-card); }
    .light-strip i { color: #8A7E94; }
    .dark-strip { background: var(--card-dark); border: 1px solid #2c2440; }
    .dark-strip i { color: #9A8EB0; }
    .cell-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(118px, 1fr)); gap: 10px; }
    .cell { margin: 0; background: var(--card); color: var(--text-on-card); border-radius: 18px; padding: 8px 6px 7px; display: flex; flex-direction: column; align-items: center; }
    .cell figcaption { font-size: 10px; font-weight: 700; letter-spacing: 0.07em; text-transform: uppercase; color: #4A3F58; margin-top: 4px; }
    .strips { display: flex; flex-direction: column; gap: 10px; margin-top: 6px; }
    .strip { display: grid; grid-template-columns: 190px 1fr; align-items: center; gap: 12px; }
    .strip-title { font-size: 12.5px; font-weight: 700; color: var(--muted); }
    .strip-frames { display: flex; flex-wrap: wrap; gap: 8px; }
    .strip-frame { background: var(--card); border-radius: 14px; padding: 6px 6px 5px; display: flex; flex-direction: column; align-items: center; gap: 2px; }
    .strip-frame i { font-style: normal; font-size: 8.5px; color: #8A7E94; }
    .context { background: var(--bg-soft); border: 1px solid var(--line); border-radius: 24px; padding: 18px; display: flex; flex-direction: column; gap: 12px; }
    .ctx-label { font-size: 11px; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase; color: var(--muted); }
    .tile-row { display: flex; flex-wrap: wrap; gap: 8px; }
    .tile { width: 44px; height: 44px; border-radius: 12px; display: flex; align-items: center; justify-content: center; }
    .tile-light { background: #EFE9F3; }
    .grid-row { display: grid; grid-template-columns: repeat(auto-fill, minmax(124px, 1fr)); gap: 10px; }
    .picker-tile { background: #F7F3FA; color: #2b2233; border-radius: 18px; padding: 10px 6px 10px; display: flex; flex-direction: column; align-items: center; text-align: center; }
    .picker-art { width: 64px; height: 64px; display: flex; align-items: center; justify-content: center; }
    .picker-tile strong { font-size: 12px; margin-top: 4px; }
    .picker-tile span { font-size: 9.5px; color: #776c80; }
    .preview-row { display: grid; grid-template-columns: repeat(auto-fill, minmax(210px, 1fr)); gap: 10px; margin-top: 8px; }
    .preview-card { border-radius: 18px; padding: 12px 14px; display: flex; align-items: center; gap: 12px; }
    .preview-card.light { background: var(--card); color: var(--text-on-card); }
    .preview-card.dark { background: var(--card-dark); border: 1px solid #342a50; }
    .preview-art { width: 76px; height: 76px; display: flex; align-items: center; justify-content: center; flex: 0 0 76px; }
    .preview-card strong { display: block; font-size: 14px; }
    .preview-card span { display: block; font-size: 11px; opacity: 0.72; margin-top: 1px; }
    .preview-card code { display: block; font-size: 10px; opacity: 0.62; margin-top: 4px; }
    .dark-row { margin-top: 0; }
    .dark-row .preview-card { background: var(--card-dark); border: 1px solid #2c2440; }
    .notes { display: grid; grid-template-columns: repeat(auto-fill, minmax(300px, 1fr)); gap: 12px; }
    .note { background: var(--bg-soft); border: 1px solid var(--line); border-radius: 20px; padding: 16px 18px; }
    .note h3 { margin: 0 0 6px; font-size: 14px; letter-spacing: -0.005em; color: var(--gold); }
    .note p { margin: 0; font-size: 12.5px; line-height: 1.55; color: var(--muted); }
    .anatomy .size-row { grid-template-columns: 128px 300px 1fr; }
    .anat-meta { display: flex; flex-wrap: wrap; gap: 6px; }
    .anat-meta span { background: var(--bg-soft); border: 1px solid var(--line); border-radius: 999px; padding: 2px 8px; font-size: 10px; color: var(--muted); }
    .anat-swatches { display: flex; flex-wrap: wrap; gap: 5px; }
    .anat-sw { width: 54px; height: 34px; border-radius: 9px; display: flex; align-items: flex-end; justify-content: center; box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.08); overflow: hidden; }
    .anat-sw i { font-style: normal; font-size: 7.5px; color: rgba(255, 255, 255, 0.86); text-shadow: 0 1px 1px rgba(0, 0, 0, 0.55); letter-spacing: 0.02em; padding-bottom: 1px; }
    footer { margin-top: 56px; padding-top: 16px; border-top: 1px solid var(--line); color: #8E83A0; font-size: 11.5px; line-height: 1.6; }
    @media (max-width: 900px) {
      .close-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .size-row, .anatomy .size-row { grid-template-columns: 1fr; }
      .strip { grid-template-columns: 1fr; }
    }
    .motion-grid { display: flex; flex-wrap: wrap; gap: 14px; }
    .motion-card { margin: 0; background: var(--bg-soft); border: 1px solid var(--line); border-radius: 22px; padding: 12px; flex: 1 1 280px; display: flex; flex-direction: column; align-items: center; }
    .motion-card.wide { flex-basis: 100%; align-items: stretch; }
    .motion-card img { display: block; width: auto; max-width: 100%; height: auto; border-radius: 14px; background: #F6F1E7; }
    .motion-card.wide img { margin: 0 auto; }
    .motion-card figcaption { margin-top: 10px; align-self: stretch; }
    .motion-card strong { display: block; font-size: 13.5px; letter-spacing: -0.005em; }
    .motion-card span { display: block; font-size: 11.5px; line-height: 1.5; color: var(--muted); margin-top: 3px; }
    @media (max-width: 560px) {
      .page { padding: 28px 16px 52px; }
      h1 { font-size: 34px; }
      .close-grid { grid-template-columns: 1fr; }
    }
    """
}

// MARK: - Motion previews (animated GIFs)

private struct FlatGreekMotionClip: Sendable {
    let file: String
    let title: String
    let detail: String
    let width: Int
    let height: Int
}

private func writeMotionPreviews(into directory: URL) -> [FlatGreekMotionClip] {
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    return FlatGreekMotionGIF.writeAll(into: directory)
#else
    _ = directory
    return []
#endif
}

#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)

/// Renders a few short animated GIF loops straight from `FlatGreekEngine`
/// using CoreGraphics (bitmap fills) + ImageIO (GIF encoding) + CoreText
/// (labels). Only compiled on Apple platforms; the HTML sheet is unchanged
/// elsewhere.
private enum FlatGreekMotionGIF {

    static let frameDelay = 0.06
    static let cardBackground = FlatGreekRGB(hex: 0xF6F1E7)
    static let labelInk = FlatGreekRGB(hex: 0x4A3F58)

    static func writeAll(into directory: URL) -> [FlatGreekMotionClip] {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            print("Failed to create motion directory: \(error)")
            return []
        }
        var clips: [FlatGreekMotionClip] = []
        if let clip = writeLineupIdle(into: directory) { clips.append(clip) }
        if let clip = writeZeusIdleCycle(into: directory) { clips.append(clip) }
        if let clip = writeZeusStates(into: directory) { clips.append(clip) }
        return clips
    }

    // MARK: Clips

    /// All 15 gods breathing/blinking side by side for 4.8 seconds.
    static func writeLineupIdle(into directory: URL) -> FlatGreekMotionClip? {
        let gods = FlatGreekGod.allCases
        let specs = gods.map { FlatGreekCatalog.spec(for: $0) }
        let cols = 5
        let rows = 3
        let cellW = 160
        let cellH = 158
        let width = cols * cellW
        let height = rows * cellH
        let icon = 132.0
        let duration = 4.8
        let frames = Int((duration / frameDelay).rounded())
        let url = directory.appendingPathComponent("lineup-idle.gif")
        let ok = encodeGIF(to: url, width: width, height: height, frameCount: frames) { index, ctx in
            let t = Double(index) * frameDelay
            for (i, spec) in specs.enumerated() {
                let col = i % cols
                let row = i / cols
                let frame = FlatGreekEngine.frame(spec: spec, state: .idle, time: t)
                let cellX = Double(col * cellW)
                let cellY = Double(row * cellH)
                let x = cellX + (Double(cellW) - icon) * 0.5
                draw(frame, in: ctx, x: x, y: cellY + 4, size: icon)
                drawCenteredText(
                    gods[i].displayName,
                    in: ctx,
                    centerX: cellX + Double(cellW) * 0.5,
                    baselineY: cellY + Double(cellH) - 12,
                    fontSize: 12.5,
                    color: labelInk
                )
            }
        }
        guard ok else { return nil }
        print("Wrote motion \(url.lastPathComponent) (\(frames) frames, \(String(format: "%.2f", duration))s)")
        return FlatGreekMotionClip(
            file: "motion/lineup-idle.gif",
            title: "All 15 gods · idle lineup",
            detail: "4.8s — breathing, swaying crowns, level eyes sliding around the face with the body leaning after them, key light orbiting (shadows and rim highlights sweeping, bevels turning) and shadow strength breathing; every god auto-blinks once and several catch the wink or curious block of their idle cycle. Row-major catalog order: Zeus … Hestia.",
            width: width,
            height: height
        )
    }

    /// One full 10.22s Zeus idle cycle: calm → blink → wink block → curious block.
    static func writeZeusIdleCycle(into directory: URL) -> FlatGreekMotionClip? {
        let spec = FlatGreekCatalog.spec(for: .zeus)
        let total = spec.cycle.reduce(0) { $0 + max(0.05, $1.duration) }
        let frames = max(1, Int((total / frameDelay).rounded(.down)))
        let size = 256
        let url = directory.appendingPathComponent("zeus-idle-cycle.gif")
        let ok = encodeGIF(to: url, width: size, height: size, frameCount: frames) { index, ctx in
            let t = Double(index) * frameDelay
            let frame = FlatGreekEngine.frame(spec: spec, state: .idle, time: t)
            draw(frame, in: ctx, x: 0, y: 0, size: Double(size))
        }
        guard ok else { return nil }
        print("Wrote motion \(url.lastPathComponent) (\(frames) frames, \(String(format: "%.2f", total))s)")
        return FlatGreekMotionClip(
            file: "motion/zeus-idle-cycle.gif",
            title: "Zeus · full idle cycle",
            detail: "10.22s loop — calm breathing, level eyes wandering with the body and light following, key light orbiting with sweeping crescent shadows and rim highlights, auto-blink with reopen overshoot, then the 0.42s wink block and the 1.6s curious block before looping.",
            width: size,
            height: size
        )
    }

    /// Zeus walking all 13 activity states with the view's 0.32s cross-fade.
    static func writeZeusStates(into directory: URL) -> FlatGreekMotionClip? {
        let spec = FlatGreekCatalog.spec(for: .zeus)
        let states = FlatGreekState.allCases
        let hold = 1.5
        let transition = 0.32
        let segment = hold + transition
        let total = Double(states.count) * segment
        let frames = Int((total / frameDelay).rounded())
        let size = 256
        let icon = 232.0
        let url = directory.appendingPathComponent("zeus-states.gif")
        let ok = encodeGIF(to: url, width: size, height: size, frameCount: frames) { index, ctx in
            let t = Double(index) * frameDelay
            let wrapped = t.truncatingRemainder(dividingBy: total)
            let seg = min(states.count - 1, max(0, Int(wrapped / segment)))
            let local = wrapped - Double(seg) * segment
            let state = states[seg]
            let frame: FlatGreekFrame
            if local < transition {
                let previous = states[(seg + states.count - 1) % states.count]
                let poseA = FlatGreekEngine.pose(spec: spec, state: previous, time: t)
                let poseB = FlatGreekEngine.pose(spec: spec, state: state, time: t)
                let k = local / transition
                let eased = k * k * (3 - 2 * k)
                let pose = FlatGreekPose.lerp(poseA, poseB, t: eased)
                frame = FlatGreekEngine.render(spec: spec, pose: pose, time: t)
            } else {
                frame = FlatGreekEngine.frame(spec: spec, state: state, time: t)
            }
            draw(frame, in: ctx, x: (Double(size) - icon) * 0.5, y: 2, size: icon)
            drawCenteredText(
                state.rawValue,
                in: ctx,
                centerX: Double(size) * 0.5,
                baselineY: Double(size) - 10,
                fontSize: 15,
                color: labelInk
            )
        }
        guard ok else { return nil }
        print("Wrote motion \(url.lastPathComponent) (\(frames) frames, \(String(format: "%.2f", total))s)")
        return FlatGreekMotionClip(
            file: "motion/zeus-states.gif",
            title: "Zeus · 13 activity states",
            detail: "23.7s reel — idle, thinking, working, streaming, waiting, happy, celebrate, sleeping, wink, curious, surprised, confused, sad; each state walks its level eyes around the face with the body leaning, orbits the key light so shadows, rim highlights and bevels move, and breathes shadow strength, held 1.5s with the app's 0.32s pose cross-fade.",
            width: size,
            height: size
        )
    }

    // MARK: GIF encoding

    static func encodeGIF(
        to url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        body: (Int, CGContext) -> Void
    ) -> Bool {
        guard frameCount > 0 else { return false }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, frameCount, nil
        ) else {
            print("GIF destination failed: \(url.lastPathComponent)")
            return false
        }
        let fileProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        let frameProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime as String: frameDelay
            ]
        ]
        for index in 0..<frameCount {
            guard let ctx = makeContext(width: width, height: height) else {
                print("GIF context failed: \(url.lastPathComponent)")
                return false
            }
            body(index, ctx)
            guard let image = ctx.makeImage() else {
                print("GIF image failed: \(url.lastPathComponent)")
                return false
            }
            CGImageDestinationAddImage(destination, image, frameProperties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            print("GIF finalize failed: \(url.lastPathComponent)")
            return false
        }
        return true
    }

    static func makeContext(width: Int, height: Int) -> CGContext? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        // Map canvas coordinates (top-left origin, +y down) onto the bitmap.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(red: cardBackground.r, green: cardBackground.g, blue: cardBackground.b, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return ctx
    }

    static func draw(_ frame: FlatGreekFrame, in ctx: CGContext, x: Double, y: Double, size: Double) {
        let scale = size / FlatGreekEngine.canvasSize
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(x), y: CGFloat(y))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        for fill in frame.fills {
            ctx.setFillColor(red: fill.color.r, green: fill.color.g, blue: fill.color.b, alpha: 1)
            for polygon in fill.polygons where polygon.count >= 3 {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: polygon[0].x, y: polygon[0].y))
                for point in polygon.dropFirst() {
                    ctx.addLine(to: CGPoint(x: point.x, y: point.y))
                }
                ctx.closePath()
                // The engine never emits even-odd fills; plain fill is exact.
                ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }

    static func drawCenteredText(
        _ text: String,
        in ctx: CGContext,
        centerX: Double,
        baselineY: Double,
        fontSize: Double,
        color: FlatGreekRGB
    ) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(fontSize), nil)
        let cgColor = CGColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        // The bitmap context is y-flipped; flip locally so glyphs stay upright.
        ctx.translateBy(x: CGFloat(centerX - width * 0.5), y: CGFloat(baselineY))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

#endif
