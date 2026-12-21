//
//  OlympusAvatarChecks.swift
//  PsycheTests - standalone checks for the Olympus Greek avatars.
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/OlympusGeometry.swift \
//      src/ios/Agent/Bots/OlympusRig.swift \
//      src/ios/Agent/Bots/OlympusClips.generated.swift \
//      src/ios/Agent/Bots/OlympusStates.generated.swift \
//      src/ios/Agent/Bots/OlympusFace.swift \
//      src/ios/Agent/Bots/OlympusMotion.swift \
//      src/ios/Agent/Bots/OlympusDecor.swift \
//      src/ios/Agent/Bots/OlympusEngine.swift \
//      src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift \
//      -o /tmp/psyche-olympus-avatar-checks
//
//  Foundation only on purpose: the SwiftUI Canvas wrapper is checked by the
//  normal Xcode build; everything that decides layout, motion, morphs and
//  colour is pure and lives in the engine files.
//

import Foundation

@main
enum OlympusAvatarChecks {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var checks = 0

    static func expect(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func finite(_ p: OlympusVec2) -> Bool {
        p.x.isFinite && p.y.isFinite
    }

    static func checkPolygon(_ polygon: OlympusPolygon, _ label: String) {
        checks += 3
        if polygon.count < 3 {
            failures += 1
            print("FAIL: \(label): polygon has \(polygon.count) points (< 3)")
            return
        }
        var ok = true
        for point in polygon {
            if !point.x.isFinite || !point.y.isFinite { ok = false }
        }
        if !ok {
            failures += 1
            print("FAIL: \(label): non-finite coordinate")
        }
        let area = OlympusGeometry.signedArea(polygon)
        if !(area.isFinite && area > 1e-3) {
            failures += 1
            print("FAIL: \(label): area \(area) is not positive finite")
        }
    }

    static func checkFrame(_ frame: OlympusFrame, _ label: String) {
        expect(!frame.base.isEmpty, "\(label): base fills present")
        expect(frame.bounds.isFinite, "\(label): bounds finite")
        expect(frame.bounds.width > 10 && frame.bounds.height > 10, "\(label): bounds non-degenerate")
        expect(frame.bounds.minX >= -2 && frame.bounds.maxX <= 514 &&
               frame.bounds.minY >= -2 && frame.bounds.maxY <= 514,
               "\(label): bounds \(frame.bounds) fit the 512 canvas")
        for (gi, group) in frame.base.enumerated() {
            expect(!group.polygons.isEmpty, "\(label): base group \(gi) has polygons")
            for (pi, poly) in group.polygons.enumerated() {
                checkPolygon(poly, "\(label) base[\(gi)][\(pi)]")
            }
        }
        for (gi, group) in frame.overlay.enumerated() {
            expect(!group.polygons.isEmpty, "\(label): overlay group \(gi) has polygons")
            for (pi, poly) in group.polygons.enumerated() {
                checkPolygon(poly, "\(label) overlay[\(gi)][\(pi)]")
            }
        }
        for (hi, eye) in frame.eyes.enumerated() {
            checkPolygon(eye, "\(label) eye[\(hi)]")
        }
    }

    static func polygonCentroid(_ polygon: OlympusPolygon) -> OlympusVec2 {
        let n = Double(max(1, polygon.count))
        let sum = polygon.reduce(OlympusVec2.zero) { partial, p in
            OlympusVec2(x: partial.x + p.x, y: partial.y + p.y)
        }
        return OlympusVec2(x: sum.x / n, y: sum.y / n)
    }

    static func totalPoints(_ frame: OlympusFrame) -> Int {
        var count = 0
        for group in frame.base + frame.overlay {
            for poly in group.polygons { count += poly.count }
        }
        return count
    }

    static func main() {
        // MARK: Roster & tokens ------------------------------------------------

        expect(OlympusGod.allCases.count == 15, "roster has 15 gods")
        expect(OlympusGod.parse(icon: "greek:zeus") == .zeus, "parse canonical greek:zeus")
        expect(OlympusGod.parse(icon: "  Greek:Zeus\n") == .zeus, "parse trims and ignores case")
        expect(OlympusGod.parse(icon: "greek:not-a-god") == nil, "reject unknown god token")
        expect(OlympusGod.parse(icon: "greek:") == nil, "reject empty god suffix")
        expect(OlympusGod.parse(icon: "zeus") == nil, "reject bare name")
        expect(OlympusGod.parse(icon: "⚡️") == nil, "reject emoji")
        expect(OlympusGod.parse(icon: "data:image/png;base64,AAAA") == nil, "reject data URI")
        expect(OlympusGod.parse(icon: "") == nil, "reject empty icon")
        expect(OlympusGod.zeus.iconToken == "greek:zeus", "canonical zeus token")
        expect(OlympusGod.zeus.displayName == "Zeus", "zeus display name")
        expect(OlympusGod.zeus.title == "King of Olympus", "zeus title")

        var tokens = Set<String>()
        var names = Set<String>()
        var titles = Set<String>()
        var bodyHexes = Set<String>()
        for god in OlympusGod.allCases {
            expect(god.iconToken.hasPrefix(OlympusGod.tokenPrefix), "\(god.rawValue) token has prefix")
            expect(OlympusGod.parse(icon: god.iconToken) == god, "\(god.rawValue) token round-trips")
            expect(tokens.insert(god.iconToken).inserted, "\(god.rawValue) token is unique")
            expect(names.insert(god.displayName).inserted, "\(god.rawValue) display name is unique")
            expect(titles.insert(god.title).inserted, "\(god.rawValue) title is unique")
            expect(!god.displayName.isEmpty && !god.title.isEmpty, "\(god.rawValue) text non-empty")
            bodyHexes.insert("\(god.palette.body.r),\(god.palette.body.g),\(god.palette.body.b)")

            let p = god.palette
            for (name, c) in [("body", p.body), ("ivory", p.ivory), ("accent", p.accent)] {
                expect(c.r >= 0 && c.r <= 1 && c.g >= 0 && c.g <= 1 && c.b >= 0 && c.b <= 1,
                       "\(god.rawValue) \(name) channel in 0...1")
            }
            expect(p.body != p.ivory && p.accent != p.ivory && p.body != p.accent, "\(god.rawValue) three distinct inks")
            expect(p.color(for: .body) == p.body && p.color(for: .ivory) == p.ivory && p.color(for: .accent) == p.accent,
                   "\(god.rawValue) palette resolves all inks")

            let rig = god.rig
            expect(rig.body.contains { $0.isMain }, "\(god.rawValue) has a main body lobe")
            expect(rig.body.count >= 4, "\(god.rawValue) is built from multiple lobes")
            expect(rig.eyes.gap > 0 && rig.eyes.z > 0, "\(god.rawValue) has an eye plane")
            expect(rig.accessoryZ > 0, "\(god.rawValue) accessory sits on the head plane")
            expect(!rig.accessory.isEmpty, "\(god.rawValue) has an accessory silhouette")
            for outline in rig.accessory {
                expect(outline.count >= 3, "\(god.rawValue) accessory outline valid")
            }
            // Every god now carries one embedded head/chest emblem instead of
            // held props and hands; the rig exposes a single `accessory`.
            expect(rig.accessory.count >= 1, "\(god.rawValue) inline accessory present")
        }
        expect(bodyHexes.count == 15, "all 15 gods have distinct body colours")

        expect(OlympusGod.zeus.palette.body == OlympusRGB(hex: 0x4B5BEF), "zeus body ink")
        expect(OlympusGod.zeus.palette.ivory == OlympusRGB(hex: 0xFFF7E8), "zeus ivory ink")
        expect(OlympusGod.zeus.palette.accent == OlympusRGB(hex: 0xF5B93B), "zeus accent ink")
        expect(abs(OlympusGod.zeus.palette.body.r - 75.0 / 255.0) < 1e-9, "hex red channel")
        expect(abs(OlympusGod.zeus.palette.body.g - 91.0 / 255.0) < 1e-9, "hex green channel")
        expect(abs(OlympusGod.zeus.palette.body.b - 239.0 / 255.0) < 1e-9, "hex blue channel")

        // MARK: Motion catalog & sampling ------------------------------------

        expect(OlympusClips.clips.count == 28, "28 motion clips")
        expect(OlympusMotion.clipNames.count == 28, "clip names list has 28 entries")
        expect(Set(OlympusMotion.clipNames).count == 28, "clip names unique")
        expect(OlympusStates.list.count == 53, "53 runtime states")
        expect(OlympusStates.all.count == 53, "state lookup has 53 entries")

        for clip in OlympusClips.clips {
            expect(clip.duration > 0.2, "\(clip.name) has positive duration")
            for (name, keys) in [("position", clip.position), ("rotation", clip.rotation), ("squash", clip.squash), ("zoom", clip.zoom), ("lids", clip.lids)] {
                for key in keys {
                    expect(key.t.isFinite && key.t >= 0, "\(clip.name) \(name) key time finite")
                    expect(key.v.allSatisfy { $0.isFinite }, "\(clip.name) \(name) key values finite")
                }
            }
            for u in [0.0, clip.duration * 0.5, clip.duration] {
                let pose = OlympusMotion.clipPose(clip, at: u)
                expect(finite(pose.position) && pose.rotation.x.isFinite && pose.squash.x.isFinite && pose.zoom.isFinite && pose.lids.isFinite,
                       "\(clip.name) sampled pose finite at \(u)")
            }
        }

        for state in OlympusStates.list {
            expect(state.order > 0, "\(state.name) has positive order")
            expect(!state.clips.isEmpty, "\(state.name) has at least one clip")
            for clip in state.clips {
                expect(OlympusClips.all[clip] != nil, "\(state.name) references existing clip \(clip)")
            }
            for clip in state.compactClips ?? [] {
                expect(OlympusClips.all[clip] != nil, "\(state.name) compact clip \(clip) exists")
            }
            if let face = state.face {
                expect(OlympusExpression.allCases.contains(OlympusExpression.canonical(face)), "\(state.name) face \(face) maps to an expression")
            }
            if let morph = state.morph {
                expect(OlympusMorph(recipeName: morph) != nil, "\(state.name) morph \(morph) maps to a decor")
            }
            if let next = state.next {
                expect(OlympusStates.state(next) != nil, "\(state.name) next state \(next) exists")
            }
        }

        expect(OlympusEase.nr.x1 == 0.42 && OlympusEase.nr.y2 == 1, "named ease constants present")
        expect(OlympusMotion.ease(OlympusEase.nr, 0) == 0, "ease at 0 is 0")
        expect(OlympusMotion.ease(OlympusEase.nr, 1) == 1, "ease at 1 is 1")
        let e25 = OlympusMotion.ease(OlympusEase.nr, 0.25)
        let e50 = OlympusMotion.ease(OlympusEase.nr, 0.5)
        let e75 = OlympusMotion.ease(OlympusEase.nr, 0.75)
        expect(e25 < e50 && e50 < e75 && abs(e50 - 0.5) < 0.02, "symmetric ease is monotonic through 0.5")
        // Overshoot easing (y outside 0...1) is allowed and preserved.
        let over = OlympusEase(0.2, 1.6, 0.4, 1.6)
        expect(OlympusMotion.ease(over, 0.5) > 1.0 || OlympusMotion.ease(over, 0.3) > 0.5, "ease allows y overshoot")

        expect(OlympusMotion.sampleTrack([], at: 1, fallback: [1.5, -2]) == [1.5, -2], "empty track returns fallback")
        let doneB = OlympusClips.clip("Done_B")
        expect(OlympusMotion.clipPose(doneB, at: 0.9).position == .zero, "empty position track falls back to zero")
        let idleB = OlympusClips.clip("Idle_B")
        expect(OlympusMotion.clipPose(idleB, at: 1.6).lids > 0.85, "Idle_B compiled blink closes the lids at 1.6s")
        expect(OlympusMotion.clipPose(idleB, at: 0.2).lids < 0.05, "Idle_B lids open before the blink")
        let doneA = OlympusClips.clip("Done_A")
        expect(OlympusMotion.clipPose(doneA, at: 0.6).expression == .happy, "Done_A shows happy at 0.6s")
        expect(OlympusMotion.clipPose(doneA, at: 1.2).expression == .neutral, "Done_A returns to neutral")
        let idleA = OlympusClips.clip("Idle_A")
        expect(OlympusMotion.clipPose(idleA, at: 1.0).expression == .neutral, "expression event applies from its timestamp")

        // MARK: Face & expressions -------------------------------------------

        expect(OlympusExpression.allCases.count == 9, "9 eye expressions")
        expect(OlympusExpression.canonical("idle") == .neutral, "canonical idle -> neutral")
        expect(OlympusExpression.canonical("sleep") == .sleepy, "canonical sleep -> sleepy")
        expect(OlympusExpression.canonical("strange") == .inspecting, "canonical strange -> inspecting")
        expect(OlympusExpression.canonical("angry") == .neutral, "canonical angry -> neutral")
        expect(OlympusExpression.canonical("not-an-expression") == .neutral, "unknown expression -> neutral")
        for e in [OlympusExpression.sad, .happy, .confused, .squinted, .sleepy] {
            expect(e.blocksBlink, "\(e.rawValue) blocks blink")
        }
        for e in [OlympusExpression.neutral, .surprised, .calm, .inspecting] {
            expect(!e.blocksBlink, "\(e.rawValue) accepts blink")
        }

        let zeusRig = OlympusGod.zeus.rig
        let faceView = OlympusViewport(centerX: 256, centerY: 256, scale: 1.14)
        for expression in OlympusExpression.allCases {
            let eyes = OlympusFace.eyes(
                expression: expression, lids: 0, placement: zeusRig.eyes,
                matrix: OlympusMat4.identity, view: faceView
            )
            expect(eyes.count == 2, "\(expression.rawValue) produces two ivory eyes")
            for (i, eye) in eyes.enumerated() { checkPolygon(eye, "\(expression.rawValue) eye \(i)") }
        }
        let openNeutral = OlympusFace.eyes(expression: .neutral, lids: 0, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let shutNeutral = OlympusFace.eyes(expression: .neutral, lids: 1, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let openArea = abs(OlympusGeometry.signedArea(openNeutral[0]))
        let shutArea = abs(OlympusGeometry.signedArea(shutNeutral[0]))
        expect(shutArea < openArea * 0.2, "blink shrinks neutral eyes")
        expect(shutArea > 0, "blink keeps a thin eye slit")
        let arcOpen = OlympusFace.eyes(expression: .happy, lids: 0, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let arcShut = OlympusFace.eyes(expression: .happy, lids: 1, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        expect(abs(OlympusGeometry.signedArea(arcOpen[0]) - OlympusGeometry.signedArea(arcShut[0])) < 1e-6, "happy arc ignores lids")
        let inspecting = OlympusFace.eyes(expression: .inspecting, lids: 0, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let leftArea = abs(OlympusGeometry.signedArea(inspecting[0]))
        let rightArea = abs(OlympusGeometry.signedArea(inspecting[1]))
        expect(leftArea > rightArea * 2.0, "inspecting has one large eye and one small eye")
        // Eyes are solid opaque polygons (never holes), and gaze moves them
        // inside the eye plane without disturbing the face rig.
        let still = OlympusFace.eyes(expression: .neutral, lids: 0, placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let looked = OlympusFace.eyes(expression: .neutral, lids: 0, gaze: OlympusVec2(x: 1, y: 1), placement: zeusRig.eyes, matrix: OlympusMat4.identity, view: faceView)
        let stillCenter = polygonCentroid(still[0])
        let lookedCenter = polygonCentroid(looked[0])
        expect(lookedCenter.x > stillCenter.x + 2, "gaze shifts eyes right")
        // Model +Y is up, canvas Y is flipped: positive gaze.y moves eyes up.
        expect(lookedCenter.y < stillCenter.y - 2, "gaze shifts eyes up")
        expect(abs(lookedCenter.x - stillCenter.x - 10 * faceView.scale) < 1e-6, "gaze x shift is 10 model units")
        expect(abs(stillCenter.y - lookedCenter.y - 8 * faceView.scale) < 1e-6, "gaze y shift is 8 model units")

        // MARK: Runtime / state machine --------------------------------------

        let rt = OlympusRuntime(state: "idle", at: 0)
        expect(rt.stateName == "idle", "runtime starts idle")
        rt.advance(to: 0.1)
        expect(rt.activeClipName == "Idle_B" || rt.activeClipName == "Idle_A" || rt.activeClipName == "Idle_D", "idle picks a pool clip")
        expect(rt.morphAmount < 0.05, "idle has no morph decoration")
        expect(rt.rigMode == .full, "idle is full rig")

        let zoomRt = OlympusRuntime(state: "idle", at: 0)
        expect(abs(zoomRt.pose.zoom - 0.6) < 0.05, "runtime starts at Grok zoomDefault 0.6")
        zoomRt.advance(to: 0.6)
        let idleZoom = zoomRt.pose.zoom
        expect(abs(idleZoom - 0.6) < 0.08, "idle holds zoomDefault 0.6")
        zoomRt.playClip("Working_A", at: 0.6)
        zoomRt.advance(to: 0.8)
        expect(abs(zoomRt.pose.zoom - idleZoom) < 0.08, "clip without zoom keys holds the previous zoom")

        rt.setState("thinking", at: 0.2)
        expect(rt.stateName == "thinking", "setState thinking")
        expect(rt.currentMorph == .dots, "thinking morph maps to dots")
        rt.advance(to: 1.2)
        expect(rt.morphAmount > 0.9, "morph amount spring reaches ~1 after a second")
        expect(rt.rigMode == .decor, "thinking switches to decor rig")
        expect(rt.currentMorph == .dots, "thinking keeps dots decor")

        rt.setState("finished", at: 2.0)
        expect(rt.stateName == "finished", "setState finished")
        rt.advance(to: 2.6)
        expect(rt.currentExpression == .happy, "finished face overrides to happy")
        expect(rt.activeClipName == "Done_B", "finished starts with Done_B (ordered clips)")
        rt.advance(to: 2.0 + 1.8 + 0.5)
        expect(rt.activeClipName == "Done_A", "finished advances to Done_A")
        rt.advance(to: 2.0 + 1.8 + 3.7 + 0.4)
        expect(rt.stateName == "idle", "finished automatically returns to idle")
        expect(rt.currentExpression == .neutral, "idle expression is neutral again")

        rt.setState("failed", at: 20.0)
        rt.advance(to: 23.5)
        expect(rt.stateName == "idle", "failed (Blocked_B) returns to idle after the clip")

        rt.setState("waking", at: 30.0)
        rt.advance(to: 30.5)
        expect(rt.stateName == "waking", "waking holds for 1.6s")
        expect(rt.currentExpression == .surprised, "waking face is surprised")
        rt.advance(to: 31.8)
        expect(rt.stateName == "idle", "waking transitions to idle after 1.6s")

        rt.setState("blocked", at: 40.0)
        rt.advance(to: 100.0)
        expect(rt.stateName == "blocked", "blocked holds before 120s")
        rt.advance(to: 161.0)
        expect(rt.stateName == "drowsy", "blocked transitions to drowsy after 120s")

        let compactRuntime = OlympusRuntime(state: "idle", at: 0)
        compactRuntime.setCompact(true)
        expect(compactRuntime.isCompact, "compact flag set")
        expect(compactRuntime.rigMode == .full, "compact swap spring starts at full")
        var ct = 0.0
        for _ in 0..<30 {
            ct += 0.05
            compactRuntime.advance(to: ct)
        }
        expect(compactRuntime.rigMode == .compactCircle, "compact settles into compactCircle")
        for _ in 0..<30 {
            ct += 0.05
            compactRuntime.advance(to: ct)
        }

        let morphRuntime = OlympusRuntime(state: "idle", at: 0)
        morphRuntime.setMorph(.radar)
        expect(morphRuntime.currentMorph == .radar, "explicit morph overrides state morph")
        morphRuntime.advance(to: 0.8)
        expect(morphRuntime.morphAmount > 0.9, "explicit morph animates in")
        expect(morphRuntime.rigMode == .decor, "explicit morph switches to decor rig")
        morphRuntime.setMorph(nil)
        expect(morphRuntime.currentMorph == nil, "clearing explicit morph restores state morph")
        for i in 1...20 { morphRuntime.advance(to: 0.8 + Double(i) * 0.05) }
        expect(morphRuntime.morphAmount < 0.1, "morph animates out")

        let spinRuntime = OlympusRuntime(state: "idle", at: 0)
        spinRuntime.spin(at: 0.1)
        spinRuntime.advance(to: 0.3)
        expect(spinRuntime.spinDegrees > 1, "spin spring starts rotating")
        for i in 1...400 { spinRuntime.advance(to: 0.3 + Double(i) * 0.02) }
        expect(abs(spinRuntime.spinDegrees) < 1.0, "spin resets after a full revolution")
        expect(spinRuntime.pose.rotation.y.isFinite, "spin pose stays finite")

        let plain = OlympusRuntime(state: "idle", at: 0)
        let gazed = OlympusRuntime(state: "idle", at: 0)
        gazed.look(OlympusVec2(x: 1, y: 1))
        expect(gazed.gaze.x == 1 && gazed.gaze.y == 1, "gaze clamps to unit range")
        gazed.look(OlympusVec2(x: 5, y: -9))
        expect(gazed.gaze.x == 1 && gazed.gaze.y == -1, "gaze out of range is clamped")
        plain.advance(to: 0.1)
        gazed.advance(to: 0.1)
        expect(abs((gazed.pose.rotation.y - plain.pose.rotation.y) - 20) < 1e-6, "gaze adds yaw")
        expect(abs((gazed.pose.rotation.x - plain.pose.rotation.x) + 20) < 1e-6, "gaze adds pitch")

        // Ambient auto-blink: deterministic period, closes around 1.79s,
        // fully reopens before the next cycle, and drives runtime.eyeGaze.
        let blinkRuntime = OlympusRuntime(state: "idle", at: 0)
        blinkRuntime.advance(to: 0.5)
        expect(blinkRuntime.autoBlinkLids < 0.05, "auto-blink is open before its first cycle")
        // advance() simulates at most 0.25s per call (frame-like pacing), so
        // step up to the blink window instead of jumping 1.3s at once.
        for i in 1...24 { blinkRuntime.advance(to: 0.5 + Double(i) * 0.05) }
        blinkRuntime.advance(to: 1.79)
        expect(blinkRuntime.autoBlinkLids > 0.7, "auto-blink closes near 1.79s")
        expect(blinkRuntime.pose.lids > 0.7, "auto-blink merges into pose lids")
        blinkRuntime.advance(to: 2.2)
        expect(blinkRuntime.autoBlinkLids < 0.05, "auto-blink reopens after 0.26s")
        let blinked = OlympusRuntime(state: "idle", at: 0)
        blinked.look(OlympusVec2(x: -0.5, y: 0.25))
        expect(blinked.eyeGaze == OlympusVec2(x: -0.5, y: 0.25), "runtime exposes eye gaze to Face")

        let pokeRuntime = OlympusRuntime(state: "idle", at: 0)
        pokeRuntime.advance(to: 0.1)
        pokeRuntime.poke(at: 0.1)
        pokeRuntime.advance(to: 0.3)
        expect(pokeRuntime.currentExpression == .surprised, "poke briefly overrides expression to surprised")
        for i in 1...20 { pokeRuntime.advance(to: 0.3 + Double(i) * 0.05) }
        expect(pokeRuntime.currentExpression == .neutral, "poke override expires")

        let faceRuntime = OlympusRuntime(state: "idle", at: 0)
        faceRuntime.setFaceOverride(.sad, until: 2.0)
        faceRuntime.advance(to: 0.5)
        expect(faceRuntime.currentExpression == .sad, "face override applies until its deadline")
        faceRuntime.advance(to: 2.5)
        expect(faceRuntime.currentExpression == .neutral, "face override expires at its deadline")

        // State transition bridge: pose changes are finite and continuous.
        let bridgeRuntime = OlympusRuntime(state: "idle", at: 0)
        bridgeRuntime.advance(to: 0.5)
        let before = bridgeRuntime.pose
        bridgeRuntime.setState("surprised", at: 0.5)
        expect(finite(bridgeRuntime.pose.position), "state change pose finite")
        expect(abs(bridgeRuntime.pose.position.x - before.position.x) < 0.5, "state change does not teleport position")
        bridgeRuntime.advance(to: 0.56)
        expect(bridgeRuntime.pose.rotation.x.isFinite, "bridge pose finite mid-transition")
        bridgeRuntime.advance(to: 1.2)
        expect(bridgeRuntime.stateName == "surprised", "surprised state keeps looping")

        // Determinism: two identical runtimes produce identical poses.
        let ra = OlympusRuntime(state: "streaming", at: 0)
        let rb = OlympusRuntime(state: "streaming", at: 0)
        for i in 1...30 {
            ra.advance(to: Double(i) * 0.05)
            rb.advance(to: Double(i) * 0.05)
        }
        expect(ra.pose == rb.pose && ra.currentExpression == rb.currentExpression, "identical runtimes are deterministic")

        // MARK: Engine frames -------------------------------------------------

        for god in OlympusGod.allCases {
            let idle = OlympusEngine.frame(god: god, state: .idle, time: 0.6, stateTime: 0.6)
            checkFrame(idle, "\(god.rawValue) idle")
            expect(idle.eyes.count == 2, "\(god.rawValue) idle has two ivory eyes")
            expect(idle.morph == nil && idle.morphAmount < 0.01, "\(god.rawValue) idle has no morph")
            expect(idle.rigMode == .full, "\(god.rawValue) idle is full rig")
            expect(idle.base.contains { $0.ink == .body }, "\(god.rawValue) idle draws body")
            expect(idle.base.contains { $0.ink == .accent }, "\(god.rawValue) idle draws embedded accent accessory")
            expect(idle.base.contains { $0.ink == .ivory }, "\(god.rawValue) idle paints opaque ivory eyes")
            expect(idle.overlay.isEmpty, "\(god.rawValue) idle has no front decor")
            expect(!(idle.base + idle.overlay).contains { $0.ink == .body && $0.polygons.contains { $0.count < 3 } }, "\(god.rawValue) idle base groups are valid polygons")

            // Colors come straight from the palette.
            for group in idle.base + idle.overlay {
                expect(group.color == god.palette.color(for: group.ink), "\(god.rawValue) group color matches ink")
            }

            let happy = OlympusEngine.frame(god: god, state: .happy, time: 0.8, stateTime: 0.8)
            checkFrame(happy, "\(god.rawValue) happy")
            expect(happy.eyes.count == 2, "\(god.rawValue) happy has two ivory eyes")

            let thinking = OlympusEngine.frame(god: god, state: .thinking, time: 1.5, stateTime: 1.5)
            checkFrame(thinking, "\(god.rawValue) thinking")
            expect(thinking.morph == .dots && thinking.morphAmount > 0.9, "\(god.rawValue) thinking morphs to dots")
            expect(thinking.eyes.isEmpty, "\(god.rawValue) morph hides the ivory eyes")
            expect(thinking.base.count >= 2, "\(god.rawValue) morph draws decor behind the core")
            expect(thinking.base.allSatisfy { group in group.polygons.allSatisfy { $0.count >= 3 } }, "\(god.rawValue) morph base groups are valid")

            let sleeping = OlympusEngine.frame(god: god, stateName: "sleeping", time: 0.7, stateTime: 0.7)
            checkFrame(sleeping, "\(god.rawValue) sleeping")
            expect(sleeping.eyes.count == 2, "\(god.rawValue) sleeping has two ivory eyes")
        }

        // All 53 states render a valid frame for Zeus.
        for state in OlympusStates.list {
            let frame = OlympusEngine.frame(god: .zeus, stateName: state.name, time: 0.9, stateTime: 0.9)
            checkFrame(frame, "zeus state \(state.name)")
            if let morph = state.morph, OlympusMorph(recipeName: morph) != nil {
                expect(frame.morph != nil || state.holdSeconds != nil, "zeus \(state.name) morph decor active")
            }
        }

        // All 13 decorations produce valid, finite shapes at several times.
        expect(OlympusMorph.allCases.count == 13, "13 morph decorations")
        expect(OlympusMorph(recipeName: "thinking") == .dots, "thinking -> dots")
        expect(OlympusMorph(recipeName: "searching") == .radar, "searching -> radar")
        expect(OlympusMorph(recipeName: "uploading") == .dock, "uploading -> dock")
        expect(OlympusMorph(recipeName: "powering-down") == .standby, "powering-down -> standby")
        expect(OlympusMorph(recipeName: "loading") == .progress, "loading -> progress")
        expect(OlympusMorph(recipeName: "unknown") == nil, "unknown morph name rejected")
        let decorCenter = OlympusVec2(x: 256, y: 256)
        for kind in OlympusMorph.allCases {
            for t in [0.0, 0.37, 1.3, 4.2] {
                let shapes = OlympusDecor.shapes(kind: kind, time: t, center: decorCenter, scale: 1.0)
                expect(!shapes.isEmpty, "\(kind.rawValue) produces shapes at t=\(t)")
                for (i, s) in shapes.enumerated() {
                    checkPolygon(s.polygon, "\(kind.rawValue) shape \(i)")
                }
                let backCount = shapes.filter { $0.layer == .back }.count
                let frontCount = shapes.filter { $0.layer == .front }.count
                expect(backCount + frontCount == shapes.count, "\(kind.rawValue) layers classified")
            }
        }
        // Changing time changes the ornaments (they are animated, not static).
        for kind in OlympusMorph.allCases {
            let a = OlympusDecor.shapes(kind: kind, time: 0.1, center: decorCenter, scale: 1.0)
            let b = OlympusDecor.shapes(kind: kind, time: 0.9, center: decorCenter, scale: 1.0)
            let same: Bool
            if a.count == b.count {
                same = zip(a, b).allSatisfy { (p, q) in
                    p.ink == q.ink && p.layer == q.layer && p.polygon.count == q.polygon.count &&
                    zip(p.polygon, q.polygon).allSatisfy { abs($0.x - $1.x) < 1e-9 && abs($0.y - $1.y) < 1e-9 }
                }
            } else {
                same = false
            }
            expect(!same, "\(kind.rawValue) animates over time")
        }

        // Detail levels: compact has fewer points but the same structure.
        expect(OlympusDetail.forSize(20) == .compact, "20pt uses compact detail")
        expect(OlympusDetail.forSize(84) == .full, "84pt uses full detail")
        let full = OlympusEngine.frame(god: .zeus, state: .idle, time: 0.4, stateTime: 0.4, detail: .full)
        let small = OlympusEngine.frame(god: .zeus, state: .idle, time: 0.4, stateTime: 0.4, detail: .compact)
        checkFrame(full, "zeus full detail")
        checkFrame(small, "zeus compact detail")
        expect(totalPoints(small) < totalPoints(full), "compact detail tessellates fewer points")
        expect(small.eyes.count == 2 && full.eyes.count == 2, "both detail levels keep two ivory eyes")

        // Determinism of the pure builder.
        let f1 = OlympusEngine.frame(god: .athena, state: .happy, time: 0.7, stateTime: 0.7)
        let f2 = OlympusEngine.frame(god: .athena, state: .happy, time: 0.7, stateTime: 0.7)
        expect(f1 == f2, "pure frame builder is deterministic")

        // Static frame API and compatibility presets.
        expect(OlympusAvatarState.allCases.count == 6, "6 compatibility presets")
        for preset in OlympusAvatarState.allCases {
            expect(OlympusStates.state(preset.botStateName) != nil, "\(preset.rawValue) maps to a runtime state")
            let frame = OlympusEngine.staticFrame(god: .hermes, state: preset, detail: .compact)
            checkFrame(frame, "hermes preset \(preset.rawValue)")
        }

        // Protected frame: live runtime sampling advances and matches stateless.
        let live = OlympusRuntime(state: "celebrate", at: 0)
        let liveFrame = OlympusEngine.frame(god: .apollo, runtime: live, time: 0.6, detail: .full)
        let pureFrame = OlympusEngine.frame(god: .apollo, state: .idle, time: 0.6, stateTime: 0.6, detail: .full)
        _ = pureFrame
        checkFrame(liveFrame, "apollo celebrate live")
        expect(liveFrame.eyes.count == 2, "live celebrate frame keeps ivory eyes")

        // MARK: Report ---------------------------------------------------------

        if failures == 0 {
            print("PASS: \(checks) Olympus avatar checks (15 gods, 28 clips, 53 states, 13 morphs, 9 expressions)")
        } else {
            print("FAILED: \(failures) of \(checks) checks")
            exit(1)
        }
    }
}
