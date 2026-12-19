//
//  GrokAvatarChecks.swift
//  PsycheTests - standalone checks for the original Grok Bot avatars.
//
//  Runs with `xcrun swiftc` over the Grok engine files + this file:
//    src/ios/Agent/Bots/GrokShapeGeometry.generated.swift
//    src/ios/Agent/Bots/GrokShapeKit.swift
//    src/ios/Agent/Bots/GrokFaceData.generated.swift
//    src/ios/Agent/Bots/GrokFaceKit.swift
//    src/ios/Agent/Bots/GrokDecorKit.swift
//    src/ios/Agent/Bots/GrokAvatarCatalog.swift
//    src/ios/Agent/Bots/OlympusClips.generated.swift
//    src/ios/Agent/Bots/OlympusStates.generated.swift
//    src/ios/Agent/Bots/OlympusFace.swift
//    src/ios/Agent/Bots/OlympusGeometry.swift
//    src/ios/Agent/Bots/OlympusMotion.swift
//    src/ios/Agent/Bots/GrokEngine.swift
//    src/ios/PsycheTests/Standalone/GrokAvatarChecks.swift
//
//  Foundation only: the SwiftUI Canvas wrapper is checked by the normal Xcode
//  build; everything that decides shape, motion, morph decor and colour is
//  pure and lives in these files.
//

import Foundation

@main
enum GrokAvatarChecks {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var checks = 0

    static func expect(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func checkFrame(_ frame: GrokFrame, _ label: String, allowEmpty: Bool = false) {
        checks += 1
        if frame.fills.isEmpty {
            if !allowEmpty {
                failures += 1
                print("FAIL: \(label): empty frame")
            }
            return
        }
        var ok = true
        var points = 0
        for fill in frame.fills {
            if !(fill.opacity.isFinite && fill.opacity >= -1e-9 && fill.opacity <= 1 + 1e-9) { ok = false }
            if fill.color.r.isFinite == false || fill.color.g.isFinite == false || fill.color.b.isFinite == false { ok = false }
            for polygon in fill.polygons {
                if polygon.count < 3 { ok = false }
                points += polygon.count
                for p in polygon {
                    if !p.x.isFinite || !p.y.isFinite { ok = false }
                    // Generous canvas bound: official zoom can push decor to
                    // the canvas edge during spins and morph transitions, but
                    // nothing should wander hundreds of points off-canvas.
                    if p.x < -256 || p.x > 768 || p.y < -256 || p.y > 768 { ok = false }
                }
            }
        }
        if points == 0 { ok = false }
        if !ok {
            failures += 1
            print("FAIL: \(label): non-finite/out-of-bounds/empty polygon geometry")
        }
    }

    static func eyeCount(_ frame: GrokFrame) -> Int {
        max(0, (frame.fills.first?.polygons.count ?? 0) - 1)
    }

    static func main() {
        checkCatalog()
        checkShapes()
        checkFaces()
        checkNormalFrames()
        checkAllStates()
        checkMorphs()
        checkDeterminismAndController()
        checkActivityCenterNames()
        print("Grok avatar checks: \(checks - failures)/\(checks) passed")
        if failures > 0 {
            print("FAILED: \(failures) check(s)")
            exit(1)
        }
    }

    // MARK: Catalog

    static func checkCatalog() {
        expect(GrokShape.allCases.count == 25, "25 official shapes")
        expect(Set(GrokShape.allCases.map(\.rawValue)).count == 25, "shape raw values unique")
        expect(GrokColorways.all.count == 11, "11 official colorways")
        expect(Set(GrokColorways.all.map(\.id)).count == 11, "color ids unique")
        expect(GrokColorways.defaultID == "black", "default color is black")
        expect(GrokColorways.named("orange")?.hex == "#FF6700", "official orange hex")

        let identity = GrokAvatarIdentity(shape: .cloud, colorID: "orange")
        expect(identity.token == "grok:cloud:orange", "canonical token")
        let parsed = GrokAvatarIdentity.parse(icon: "grok:heart:blue")
        expect(parsed?.shape == .heartChubby, "alias heart canonicalizes to heartChubby")
        expect(parsed?.token == "grok:heartChubby:blue", "parsed token canonical")
        let defaultColor = GrokAvatarIdentity.parse(icon: "grok:star")
        expect(defaultColor?.shape == .star6 && defaultColor?.colorway.id == "black",
               "grok:<shape> resolves to default black")
        expect(GrokAvatarIdentity.parse(icon: "grok:sphere:notacolor") == nil, "reject unknown color")
        expect(GrokAvatarIdentity.parse(icon: "grok:notashape:blue") == nil, "reject unknown shape")
        expect(GrokAvatarIdentity.parse(icon: "greek:zeus") == nil, "grok parser ignores greek tokens")
        expect(GrokAvatarIdentity.parse(icon: "grok:") == nil, "reject empty grok token")
    }

    // MARK: Shapes

    static func checkShapes() {
        var signatures: [String: Int] = [:]
        for shape in GrokShape.allCases {
            let pose = GrokShapePose()
            let points = GrokShapeKit.silhouette(shape: shape, pose: pose, samples: 160)
            expect(points.count == 160, "\(shape.rawValue): 160 silhouette points")
            var ok = true
            var minX = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for p in points {
                if !p.x.isFinite || !p.y.isFinite { ok = false }
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            expect(ok, "\(shape.rawValue): finite silhouette")
            expect(maxX - minX > 30 && maxY - minY > 30, "\(shape.rawValue): non-degenerate bounds")
            expect(minX > 0 && maxX < 512 && minY > 0 && maxY < 512,
                   "\(shape.rawValue): default zoom fits inside 512 canvas")
            // Coarse quantized signature to prove the 25 silhouettes differ.
            var signature = 0
            for (index, p) in points.enumerated() where index % 8 == 0 {
                signature = signature &* 31 &+ Int((p.x * 0.5).rounded())
                signature = signature &* 31 &+ Int((p.y * 0.5).rounded())
            }
            signatures[shape.rawValue] = signature
        }
        expect(Set(signatures.values).count == 25, "all 25 silhouettes are distinct")
    }

    // MARK: Faces

    static func checkFaces() {
        let params = GrokFaceKit.Parameters(zoom: 0.6, canvasSize: 512)
        let neutral = GrokFaceState(expression: "neutral", at: 0)
        let neutralLoops = neutral.eyeLoops(at: 0.8, parameters: params)
        expect(neutralLoops.count == 2, "neutral has two eye loops")
        expect(neutralLoops.allSatisfy { $0.count >= 8 }, "neutral eye loops are polygons")
        let happy = GrokFaceState(expression: "happy", at: 0)
        let happyLoops = happy.eyeLoops(at: 0.8, parameters: params)
        expect(happyLoops.count == 2, "happy has two eye loops")
        let happyPoints = happyLoops.flatMap { $0 }
        let neutralPoints = neutralLoops.flatMap { $0 }
        let area: ([GrokFacePoint]) -> Double = { pts in
            guard pts.count > 2 else { return 0 }
            var sum = 0.0
            for i in 0..<pts.count {
                let a = pts[i]
                let b = pts[(i + 1) % pts.count]
                sum += a.x * b.y - b.x * a.y
            }
            return abs(sum) / 2
        }
        expect(abs(area(happyPoints) - area(neutralPoints)) > 1e-3, "happy eyes differ from neutral")
        expect(GrokFaceKit.canonicalExpression("sleep") == "sleepy", "sleep alias canonicalizes to sleepy")
        expect(GrokFaceKit.canonicalExpression("unknown-expression") == "neutral", "unknown expression falls back to neutral")
        var transitioning = neutral
        transitioning.setExpression("surprised", throughBlink: false, at: 1.1)
        let before = transitioning.eyeLoops(at: 1.1, parameters: params).flatMap { $0 }
        let mid = transitioning.eyeLoops(at: 1.25, parameters: params).flatMap { $0 }
        let after = transitioning.eyeLoops(at: 1.7, parameters: params).flatMap { $0 }
        let target = GrokFaceState(expression: "surprised", at: 0)
        let targetLoops = target.eyeLoops(at: 1.7, parameters: params).flatMap { $0 }
        expect(!samePoints(before, mid), "transition changes eye loops mid-way")
        expect(samePoints(after, targetLoops), "settled expression equals target loops")

        // Blink timing: a blink at t=1.0 returns to open by t=1.4.
        var blinking = neutral
        blinking.blink(at: 1.0)
        let blinkMid = blinking.eyeLoops(at: 1.12, parameters: params).flatMap { $0 }
        let blinkEnd = blinking.eyeLoops(at: 1.5, parameters: params).flatMap { $0 }
        expect(!samePoints(blinkMid, neutralPoints), "blink changes the eye loops mid-way")
        expect(samePoints(blinkEnd, neutralPoints), "eyes reopen after blink")
    }

    // MARK: Normal frames

    static func checkNormalFrames() {
        var featured: [GrokAvatarIdentity] = [
            GrokAvatarIdentity(shape: .sphere, colorID: "black"),
            GrokAvatarIdentity(shape: .cloud, colorID: "orange"),
            GrokAvatarIdentity(shape: .heartChubby, colorID: "red"),
            GrokAvatarIdentity(shape: .starFlower, colorID: "yellow"),
            GrokAvatarIdentity(shape: .sparkle, colorID: "violet"),
        ]
        for color in GrokColorways.all {
            featured.append(GrokAvatarIdentity(shape: .sphere, colorID: color.id))
        }
        for identity in featured {
            let frame = GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6)
            checkFrame(frame, "idle \(identity.token)")
            expect(frame.fills.count == 1, "idle \(identity.token): single flat ink fill")
            expect(frame.fills.first?.evenOdd == true, "idle \(identity.token): even-odd cutout fill")
            expect(eyeCount(frame) == 2, "idle \(identity.token): two cutout eyes")
            expect(frame.fills.first?.color == identity.colorway.body, "idle \(identity.token): official ink color")
        }
        // All 25 shapes render a valid idle frame with eyes.
        for shape in GrokShape.allCases {
            let identity = GrokAvatarIdentity(shape: shape, colorID: "blue")
            let frame = GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6)
            checkFrame(frame, "idle shape \(shape.rawValue)")
            expect(eyeCount(frame) == 2, "idle shape \(shape.rawValue): two cutout eyes")
        }
    }

    // MARK: All 53 official states

    static func checkAllStates() {
        let identity = GrokAvatarIdentity(shape: .sphere, colorID: "black")
        expect(OlympusStates.all.count == 53, "53 official states")
        let states = OlympusStates.all.values.sorted { $0.order < $1.order }
        let names = Set(states.map(\.name))
        expect(names.count == 53, "state names unique")
        var withEyes = 0
        for state in states {
            for time in [0.0, 0.35, 0.9, 1.8] {
                let frame = GrokEngine.previewFrame(identity: identity, stateName: state.name, time: time)
                checkFrame(frame, "state \(state.name)@\(time)")
            }
            let frame = GrokEngine.previewFrame(identity: identity, stateName: state.name, time: 0.9)
            if eyeCount(frame) == 2 { withEyes += 1 }
        }
        // Morph states hide the face while their decor dominates; the vast
        // majority of the 53 states still show two eyes at t=0.9.
        expect(withEyes >= 35, "most states show two cutout eyes at t=0.9 (got \(withEyes))")
        expect(GrokEngine.previewFrame(identity: identity, stateName: "not-a-state", time: 0.6)
                == GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6),
               "unknown state falls back to idle")
        // Every official state name maps to a valid runtime state.
        for state in states {
            expect(OlympusStates.state(state.name)?.name == state.name, "state lookup \(state.name)")
        }
    }

    // MARK: Morphs

    static let morphStates: [(state: String, kind: GrokMorphKind)] = [
        ("thinking", .dots),
        ("orbit", .orbit),
        ("radar", .radar),
        ("progress", .progress),
        ("spawning", .gather),
        ("dictating", .wave),
        ("sending", .send),
        ("receiving", .receive),
        ("uploading", .dock),
        ("bouncing", .ball),
        ("writing", .pencil),
        ("alerting", .bang),
        ("powering-down", .standby),
        ("loading", .progress),
    ]

    static func run(_ identity: GrokAvatarIdentity, state: String, seconds: Double) -> GrokAvatarController {
        let controller = GrokAvatarController(identity: identity, stateName: state, at: 0)
        var t = 0.0
        let step = 1.0 / 30.0
        while t < seconds - 1e-9 {
            t = min(seconds, t + step)
            controller.advance(to: t)
        }
        return controller
    }

    static func checkMorphs() {
        let identity = GrokAvatarIdentity(shape: .sphere, colorID: "black")
        for (state, kind) in morphStates {
            let controller = run(identity, state: state, seconds: 0.9)
            expect(controller.morphKind == kind, "\(state) -> morph \(kind.rawValue) (got \(String(describing: controller.morphKind)))")
            expect(controller.morphAmount > 0.4, "\(state): morph amount rises")
            let frame = controller.frame()
            checkFrame(frame, "morph \(state)")
            if state == "bouncing" {
                // Official `ball` has no decor parts: the whole body is the
                // bouncing ball. Verify the morph moves the body instead.
                let a = run(identity, state: state, seconds: 0.5).frame()
                let b = run(identity, state: state, seconds: 1.1).frame()
                checkFrame(a, "morph bouncing a")
                checkFrame(b, "morph bouncing b")
                let pa = a.fills.first?.polygons.first?.first
                let pb = b.fills.first?.polygons.first?.first
                expect(pa?.x != pb?.x || pa?.y != pb?.y, "bouncing: body animates without decor parts")
            } else {
                // Decor parts are painted as extra fills on top of the single
                // body ink fill; their absence would mean the recipe never ran.
                // Some generators only show decor during part of the shot,
                // so probe a few times inside the first shot.
                var maxFills = frame.fills.count
                for probe in [0.5, 1.1, 1.5, 1.9] {
                    maxFills = max(maxFills, run(identity, state: state, seconds: probe).frame().fills.count)
                }
                expect(maxFills >= 2, "\(state): morph decor produces extra fills")
            }

            // Morph states run through an exit: after the state ends and the
            // amount spring decays, the controller clears its kind.
            let idle = run(identity, state: "idle", seconds: 0.6)
            expect(idle.morphKind == nil, "idle has no morph")
            expect(idle.frame() == GrokEngine.previewFrame(identity: identity, stateName: "idle", time: 0.6),
                   "idle controller frame matches previewFrame")
        }
        // Shot-limited kinds hide and then return: progress is visible at
        // 0.9s, hidden after 3.0s, and back after 5.0s (2.5 on + 1.5 off).
        let progress = run(identity, state: "progress", seconds: 0.9)
        expect(progress.morphKind == .progress, "progress active early")
        let hidden = run(identity, state: "progress", seconds: 3.2)
        expect(hidden.morphAmount < 0.5 || hidden.morphKind == nil, "progress hides after its shot")
        let returned = run(identity, state: "progress", seconds: 5.4)
        expect(returned.morphAmount > 0.4, "progress returns after the pause")

        // Reduced motion snaps the swap spring on a kind change but keeps the
        // morph decor itself (it is informative, not decorative).
        let reduced = GrokAvatarController(
            identity: identity, stateName: "orbit", at: 0, reducedMotion: true
        )
        var t = 0.0
        while t < 0.9 { t += 1.0 / 30.0; reduced.advance(to: min(0.9, t)) }
        expect(reduced.morphKind == .orbit, "reduced motion still shows orbit morph")
        checkFrame(reduced.frame(), "reduced motion orbit")
    }

    // MARK: Determinism + controller

    static func checkDeterminismAndController() {
        let a = GrokAvatarIdentity(shape: .cloud, colorID: "vanilla-invalid")
        expect(a.colorway.id == "black", "invalid color falls back to black")
        let identity = GrokAvatarIdentity(shape: .cloud, colorID: "green")
        let c1 = run(identity, state: "working", seconds: 1.7)
        let c2 = run(identity, state: "working", seconds: 1.7)
        expect(c1.frame() == c2.frame(), "same inputs produce identical frames")
        expect(c1.morphKind == c2.morphKind, "same inputs produce identical morph state")
        expect(c1.expressionName == c2.expressionName, "same inputs produce identical expression")

        // Invalid timestamps do not poison the controller.
        let c3 = GrokAvatarController(identity: identity, stateName: "idle", at: 0)
        c3.advance(to: -5)
        c3.advance(to: .nan)
        checkFrame(c3.frame(), "controller survives invalid time")

        // State switching + actions stay finite and produce valid frames.
        let c4 = GrokAvatarController(identity: identity, stateName: "idle", at: 0)
        var t = 0.0
        func step(_ target: Double) {
            while t < target - 1e-9 {
                t = min(target, t + 1.0 / 30.0)
                c4.advance(to: t)
            }
        }
        step(0.5)
        c4.setState("thinking", at: t)
        expect(c4.stateName == "thinking", "setState updates runtime state")
        c4.look(x: 0.8, y: -0.4)
        step(1.6)
        checkFrame(c4.frame(), "thinking after switch")
        expect(c4.morphKind == .dots, "switching to thinking starts dots morph")
        c4.poke(at: t)
        c4.spin(at: t)
        step(3.0)
        checkFrame(c4.frame(), "after poke/spin")
        c4.setState("idle", at: t)
        c4.setState("not-a-state", at: t)
        expect(c4.stateName == "idle", "unknown state is ignored by setState")
        step(6.0)
        checkFrame(c4.frame(), "back to idle")
        expect(c4.morphKind == nil, "morph clears after returning to idle")

        // Smaller display sizes feed the decor damping path; frames stay valid.
        let tiny = GrokAvatarController(
            identity: identity, stateName: "thinking", at: 0, displaySize: 20
        )
        tiny.setCompact(true)
        var tt = 0.0
        while tt < 0.9 { tt += 1.0 / 30.0; tiny.advance(to: min(0.9, tt)) }
        checkFrame(tiny.frame(), "tiny thinking")
    }

    // MARK: Activity center state names

    static func checkActivityCenterNames() {
        // The shared center is expected to expose official runtime states, so
        // every raw state the view can receive must resolve in OlympusStates.
        let sample = ["idle", "listening", "thinking", "working", "searching", "reading",
                      "coding", "streaming", "approving", "computing", "waking",
                      "happy", "sleeping", "blocked", "failed"]
        for raw in sample {
            expect(OlympusStates.state(raw) != nil, "activity raw state \(raw) is an official state")
        }
    }

    static func samePoints(_ a: [GrokFacePoint], _ b: [GrokFacePoint], tolerance: Double = 1e-6) -> Bool {
        guard a.count == b.count else { return false }
        for (p, q) in zip(a, b) {
            if abs(p.x - q.x) > tolerance || abs(p.y - q.y) > tolerance { return false }
        }
        return true
    }
}
