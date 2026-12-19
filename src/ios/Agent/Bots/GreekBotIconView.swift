//
//  GreekBotIconView.swift
//  Psyche - animated Greek bot avatar view.
//
//  Draws the approved flat silhouette + calibrated official-style eyes on a
//  transparent Canvas, cutting eyes / morph marks out with `.clear` so the
//  icon keeps the official "cutout" look on any background. Motion comes from
//  GreekBotRuntime (clip state machine + expressions + ambient morph overlays).
//

import SwiftUI

struct GreekBotIconView: View {
    let avatar: GreekBotID
    let size: CGFloat
    /// When set, the icon follows the Bot's live Psyche activity (tool call,
    /// approval, room turn, pause) instead of staying in the fallback state.
    let botId: String?
    var state: String = "idle"

    @StateObject private var controller: GreekBotIconController
    @ObservedObject private var activityCenter: GreekBotActivityCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(avatar: GreekBotID, size: CGFloat, botId: String? = nil, state: String = "idle") {
        self.avatar = avatar
        self.size = size
        self.botId = botId
        self.state = state
        _controller = StateObject(wrappedValue: GreekBotIconController(avatar: avatar, stateName: state, isCompact: size < 48))
        _activityCenter = ObservedObject(wrappedValue: GreekBotActivityCenter.shared)
    }

    private var resolvedState: String {
        guard let botId, !botId.isEmpty else { return state }
        return activityCenter.state(for: botId)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            Canvas { context, canvasSize in
                var ctx = context
                controller.advance(to: timeline.date, isReducedMotion: reduceMotion)
                controller.render(in: &ctx, side: min(canvasSize.width, canvasSize.height))
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            controller.setState(resolvedState)
        }
        .onChange(of: resolvedState) { newValue in
            controller.setState(newValue)
        }
        .accessibilityHidden(true)
    }
}

final class GreekBotIconController: ObservableObject {
    private let runtime: GreekBotRuntime
    private var lastDate: Date?
    private var currentState: String

    init(avatar: GreekBotID, stateName: String, isCompact: Bool) {
        self.runtime = GreekBotRuntime(avatar: avatar, stateName: stateName, isCompact: isCompact)
        self.currentState = stateName
    }

    private static let busyStates: Set<String> = [
        "thinking", "streaming", "searching", "reading", "working", "coding",
        "running", "computing", "controlling", "writing", "waiting"
    ]

    func setState(_ state: String) {
        if state == currentState { return }
        let previous = currentState
        currentState = state
        // Leaving an active loop lands on the official `finished` recipe
        // (Done_B → Done_A → idle) instead of snapping straight back to idle.
        if state == "idle", Self.busyStates.contains(previous) {
            runtime.setState("finished")
        } else {
            runtime.setState(state)
        }
    }

    func advance(to date: Date, isReducedMotion: Bool) {
        guard !isReducedMotion else { return }
        let dt: Double
        if let last = lastDate {
            dt = min(0.1, max(0, date.timeIntervalSince(last)))
        } else {
            dt = 0
        }
        lastDate = date
        if dt > 0 {
            runtime.advance(dt)
        }
    }

    func render(in ctx: inout GraphicsContext, side: CGFloat) {
        guard side > 0 else { return }
        let frame = runtime.snapshot()
        let book = runtime.book
        let shape = runtime.shape
        let scale = side / 512.0
        var canvas = ctx
        canvas.scaleBy(x: scale, y: scale)

        let base = book.baseEulerDeg
        let bx = base.count > 0 ? base[0] : 0
        let by = base.count > 1 ? base[1] : 0
        let bz = base.count > 2 ? base[2] : 0
        let rot = frame.rotation
        let dx = (rot.count > 0 ? rot[0] : 0) - bx
        let dy = (rot.count > 1 ? rot[1] : 0) - by
        let dz = (rot.count > 2 ? rot[2] : 0) - bz

        let rollDeg = dz * 0.62 + dy * 0.05
        let yawScale = GMath.clamp(cos(dy * GMath.deg), 0.72, 1.08)
        let pitchScale = GMath.clamp(cos(dx * GMath.deg), 0.72, 1.08)
        let zoomFactor = GMath.clamp(frame.zoom / max(0.01, book.constants.runtime.zoomDefault), 0.82, 1.22)

        let sx = frame.squash.count > 0 ? GMath.clamp(frame.squash[0], 0.55, 1.5) : 1
        let sy = frame.squash.count > 1 ? GMath.clamp(frame.squash[1], 0.55, 1.5) : 1
        let px = (frame.position.count > 0 ? frame.position[0] : 0) * 180.0
        let py = (frame.position.count > 1 ? frame.position[1] : 0) * 180.0
        let anchorShift = -180.0 * frame.squashAnchor * (1 - sy)

        let morph = frame.morph
        let kindZoom = morph.kind.flatMap { book.constants.morph.kindZoom[$0] } ?? 1.6
        let coreScale = 1 - morph.amount * (1 - 1 / max(1, kindZoom))
        let markUnit = 180.0 / 114.2705
        var ballLift = 0.0
        if morph.kind == "ball" {
            let bounce = abs(sin(morph.stateTime * .pi / 0.62))
            ballLift = -bounce * 34.0 * markUnit * morph.amount
        }

        // Common outer transform shared by body, eyes and morph marks.
        var common = canvas
        common.translateBy(x: 256 + px, y: 256 - py + anchorShift + ballLift)
        common.scaleBy(x: zoomFactor * coreScale, y: zoomFactor * coreScale)
        common.rotate(by: .degrees(rollDeg))
        common.scaleBy(x: sx, y: sy)
        common.translateBy(x: -256, y: -256)

        // Body silhouette (squashed slightly by the 3D-looking yaw/pitch).
        if let shape, !shape.body.isEmpty {
            var bodyCtx = common
            bodyCtx.translateBy(x: 256, y: 256)
            bodyCtx.scaleBy(x: yawScale, y: pitchScale)
            bodyCtx.translateBy(x: -256, y: -256)
            bodyCtx.fill(Self.polygonPath(shape.body), with: .color(runtime.avatar.color))
        }

        // Eyes are true cutouts: clear the canvas pixels under each eye.
        if !frame.eyePaths.isEmpty {
            var eyeCtx = common
            eyeCtx.blendMode = .clear
            for pts in frame.eyePaths where pts.count >= 3 {
                eyeCtx.fill(Self.polygonPath(pts), with: .color(.black))
            }
        }

        // Ambient morph marks replace the eyes once the morph is dominant;
        // they are also cut out of the body silhouette.
        if let kind = morph.kind, morph.amount > 0.01 {
            var markCtx = common
            markCtx.translateBy(x: 256, y: 256)
            markCtx.scaleBy(x: markUnit, y: markUnit)
            markCtx.translateBy(x: -114.2705, y: -114.2705)
            markCtx.blendMode = .clear
            Self.drawMorph(kind: kind, amount: morph.amount, stateTime: morph.stateTime, shotTime: morph.shotTime, in: &markCtx, constants: book.constants)
        }
    }

    private static func polygonPath(_ points: [G2]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x, y: first.y))
        for p in points.dropFirst() {
            path.addLine(to: CGPoint(x: p.x, y: p.y))
        }
        path.closeSubpath()
        return path
    }

    private static func disc(_ ctx: inout GraphicsContext, cx: Double, cy: Double, r: Double) {
        guard r > 0.05 else { return }
        ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)), with: .color(.black))
    }

    private static func ring(_ ctx: inout GraphicsContext, cx: Double, cy: Double, r: Double, width: Double) {
        guard r > 0.1, width > 0.05 else { return }
        let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
        ctx.stroke(Path(ellipseIn: rect), with: .color(.black), lineWidth: width)
    }

    private static func frac(_ x: Double) -> Double {
        let v = x - floor(x)
        return v < 0 ? v + 1 : v
    }

    private static func drawMorph(kind: String, amount: Double, stateTime: Double, shotTime: Double, in ctx: inout GraphicsContext, constants: GConstants) {
        let m = constants.morph
        let c = 114.2705
        let ms = stateTime * 1000
        let intro = GMath.smoothstep(0, 0.45, min(1, stateTime / 0.45))
        let reveal = GMath.clamp(intro) * GMath.clamp(amount)

        switch kind {
        case "dots":
            let period = max(1, m.liftPeriodMs)
            let phase = frac(ms / period + 0.119)
            for i in 0..<2 {
                let xOff = m.dotsGap / 2 * (i == 0 ? -1 : 1)
                let tt = GMath.clamp((phase - Double(i) * m.dotsStagger) / max(0.001, 1 - Double(i) * m.dotsStagger))
                let visible = GMath.smoothstep(0.01, 0.25, tt) * reveal
                let lift = sin(.pi * tt) * m.liftAmp * 1.2
                disc(&ctx, cx: c + xOff, cy: c - lift, r: 12.0 * visible)
            }
        case "orbit":
            let r = 52 * reveal
            let angleBase = ms * m.orbitRadPerMs
            for i in 0..<5 {
                let a = angleBase + Double(i) * GMath.tau / 5
                let x = c + r * sin(a)
                let y = c - r * 0.42 * cos(a)
                let front = 0.55 + 0.45 * GMath.clamp(sin(a) * 0.5 + 0.5)
                disc(&ctx, cx: x, cy: y, r: 7.5 * front * reveal)
            }
        case "radar":
            let period = 1300.0
            for i in 0..<3 {
                let p = frac(ms / period + Double(i) / 3)
                let r = 19 + (104 - 19) * p
                let w = 4.8 * (1 - p * 0.55) * reveal
                ring(&ctx, cx: c, cy: c, r: r, width: w)
            }
        case "progress":
            let r = 62 * reveal
            let o = GMath.clamp(shotTime * 1000 / max(1, m.progressShotMs))
            let s = GMath.clamp(o / 0.85)
            if s > 0.01 {
                var path = Path()
                path.addArc(center: CGPoint(x: c, y: c), radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * s), clockwise: false)
                ctx.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
            }
        case "gather":
            let period = max(1, m.gatherShotMs)
            let p = GMath.clamp(shotTime * 1000 / period)
            if p < 0.999 {
                let r = 90 * (1 - p) * reveal
                for i in 0..<5 {
                    let a = Double(i) * GMath.tau / 5 + p * 2.4
                    disc(&ctx, cx: c + cos(a) * r, cy: c + sin(a) * r, r: (10 - 5 * p) * reveal)
                }
            }
        case "wave":
            let offsets = m.waveOffsets.isEmpty ? [-2.0, -1.0, 1.0, 2.0] : m.waveOffsets
            for (i, off) in offsets.enumerated() {
                let h = 20 + 16 * (0.5 + 0.5 * sin(ms * 0.006 + Double(i) * 1.2))
                let x = c + off * 15.0
                let rect = CGRect(x: x - 4.5, y: c - h / 2, width: 9, height: h)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 4.5), with: .color(.black))
            }
        case "send":
            let period = max(1, m.sendPeriodMs)
            let p = frac(ms / period)
            let e = GMath.smoothstep(0, 1, p)
            let dir = GMath.tau * 0.0 + (-0.72)
            let r = 96 * e
            // travel up-right
            disc(&ctx, cx: c + r * 0.74, cy: c + r * -0.62, r: 10.5 * (1 - 0.35 * e) * reveal)
            ring(&ctx, cx: c, cy: c, r: 24 + 62 * e, width: 5 * (1 - e) * reveal)
            _ = dir
        case "receive":
            let period = max(1, m.receivePeriodMs)
            let p = frac(ms / period)
            let e = GMath.smoothstep(0, 1, p)
            let r = 96 * (1 - e)
            disc(&ctx, cx: c - r * 0.74, cy: c + r * 0.62, r: 10.5 * (0.65 + 0.35 * e) * reveal)
            ring(&ctx, cx: c, cy: c, r: 30 + 55 * e, width: 5 * (1 - e * 0.7) * reveal)
        case "dock":
            let period = 1400.0
            let p = frac(ms / period)
            let e = GMath.smoothstep(0, 1, p)
            let off = 92 * (1 - e)
            disc(&ctx, cx: c - off, cy: c, r: 10 * reveal)
            disc(&ctx, cx: c + off, cy: c, r: 10 * reveal)
        case "pencil":
            let period = max(1, m.pencilPeriodMs)
            let p = frac(ms / period)
            let drawFrac = m.pencilDrawFrac
            if p < drawFrac {
                let u = GMath.smoothstep(0, 1, p / drawFrac)
                let x = c - 54 + 118 * u
                let y = c + 26 + sin(p / drawFrac * 24) * 2.2
                let rect = CGRect(x: x - 26, y: y - 6, width: 52, height: 12)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(.black))
                for k in 1...3 {
                    disc(&ctx, cx: x - 34 - Double(k) * 12, cy: y + Double(k) * 1.5, r: max(1.5, 5.5 - Double(k) * 1.2) * reveal)
                }
            } else {
                let u = GMath.smoothstep(0, 1, (p - drawFrac) / max(0.001, 1 - drawFrac))
                let x = c + 64 - 118 * u
                let y = c + 26 - 20 * sin(.pi * u)
                let rect = CGRect(x: x - 16, y: y - 5, width: 32, height: 10)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(.black))
            }
        case "bang":
            let pulse = 0.9 + 0.1 * sin(ms * 0.008)
            let bar = CGRect(x: c - 6 * pulse, y: c - 60, width: 12 * pulse, height: 34 * pulse)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 6), with: .color(.black))
            disc(&ctx, cx: c, cy: c - 12 * pulse, r: 7 * pulse * reveal)
        case "standby":
            let pulse = 64 + 5 * sin(ms * m.standbyRadPerMs)
            ring(&ctx, cx: c, cy: c, r: pulse, width: 6.5 * reveal)
            ring(&ctx, cx: c, cy: c, r: pulse * 0.62, width: 4.5 * reveal)
        default:
            break
        }
    }
}
