//
//  OlympusAvatarChecks.swift
//  PsycheTests - standalone checks for the Olympus Greek avatars.
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/OlympusGeometry.swift \
//      src/ios/Agent/Bots/OlympusRig.swift \
//      src/ios/Agent/Bots/OlympusEngine.swift \
//      src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift \
//      -o /tmp/psyche-olympus-avatar-checks
//
//  Foundation only on purpose: the SwiftUI Canvas wrapper is checked by the
//  normal Xcode build; everything that decides layout, motion and colour is
//  pure and lives in the three engine files.
//

import Foundation

@main
enum OlympusAvatarChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func checkPolygons(_ frame: OlympusFrame, _ label: String) {
        for (groupIndex, group) in frame.groups.enumerated() {
            expect(!group.polygons.isEmpty, "\(label): group \(groupIndex) has polygons")
            for (polygonIndex, polygon) in group.polygons.enumerated() {
                expect(polygon.count >= 3, "\(label): group \(groupIndex) polygon \(polygonIndex) has >= 3 points")
                let area = OlympusGeometry.signedArea(polygon)
                expect(area.isFinite && area > 1e-4,
                       "\(label): group \(groupIndex) polygon \(polygonIndex) has positive winding (area \(area))")
                for point in polygon {
                    expect(point.x.isFinite && point.y.isFinite,
                           "\(label): group \(groupIndex) polygon \(polygonIndex) coordinates are finite")
                }
            }
        }
    }

    static func main() {
        // MARK: Token parsing -------------------------------------------------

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
        for god in OlympusGod.allCases {
            expect(god.iconToken.hasPrefix(OlympusGod.tokenPrefix), "\(god.rawValue) token has prefix")
            expect(OlympusGod.parse(icon: god.iconToken) == god, "\(god.rawValue) token round-trips")
            expect(tokens.insert(god.iconToken).inserted, "\(god.rawValue) token is unique")
        }

        // MARK: Palette -------------------------------------------------------

        let palette = OlympusGod.zeus.palette
        expect(palette.body == OlympusRGB(hex: 0x4B5BEF), "zeus body ink")
        expect(palette.ivory == OlympusRGB(hex: 0xFFF7E8), "zeus ivory ink")
        expect(palette.accent == OlympusRGB(hex: 0xF5B93B), "zeus accent ink")
        expect(abs(palette.body.r - 75.0 / 255.0) < 1e-9, "hex red channel")
        expect(abs(palette.body.g - 91.0 / 255.0) < 1e-9, "hex green channel")
        expect(abs(palette.body.b - 239.0 / 255.0) < 1e-9, "hex blue channel")
        expect(palette.color(for: .accent) == palette.accent, "palette resolves accent")
        expect(palette.color(for: .ivory) == palette.ivory, "palette resolves ivory")
        expect(palette.color(for: .body) == palette.body, "palette resolves body")

        // MARK: Rig data ------------------------------------------------------

        let rig = OlympusGod.zeus.rig
        expect(rig.parts.filter { $0.role == .body }.count == 9, "zeus has 9 cloud lobes")
        expect(rig.parts.filter { $0.role == .accessory }.count == 1, "zeus has 1 crown part")
        expect(rig.parts.filter { $0.role == .prop }.count == 1, "zeus has 1 bolt prop")
        expect(rig.parts.filter { $0.role == .handLeft }.count == 1, "zeus has a left hand")
        expect(rig.parts.filter { $0.role == .handRight }.count == 1, "zeus has a right hand")
        expect(rig.eyes == OlympusEyePlacement(gap: 34, y: 28, z: 82, width: 22, height: 47), "zeus eye placement")

        if let accessory = rig.parts.first(where: { $0.role == .accessory }),
           case .planarOutlines(let crown, let planeZ, let halfThickness) = accessory.shape {
            expect(crown.count == 4, "crown has four planks")
            expect(planeZ == 86, "crown sits at z 86")
            expect(halfThickness == 2, "crown thickness")
            for (i, plank) in crown.enumerated() {
                expect(plank.count >= 4, "crown plank \(i) is a polygon")
            }
        } else {
            expect(false, "crown uses planar outlines")
        }

        if let prop = rig.parts.first(where: { $0.role == .prop }),
           case .prop(let outline, let center, let rotation, let scale, let halfThickness) = prop.shape {
            expect(outline.count == 6, "bolt outline has six points")
            expect(center == OlympusVec3(x: 160, y: 12, z: 16), "bolt centre")
            expect(rotation == -10, "bolt base rotation")
            expect(abs(scale.x - 54.6) < 1e-9 && abs(scale.y - 65.1) < 1e-9 && abs(scale.z - 1.05) < 1e-9, "bolt scale")
            expect(halfThickness == 7, "bolt half thickness")
        } else {
            expect(false, "bolt uses prop geometry")
        }

        // MARK: Geometry primitives ------------------------------------------

        let unitView = OlympusViewport(centerX: 0, centerY: 0, scale: 100)
        let circle = OlympusGeometry.ellipsoid(
            center: .zero,
            radii: OlympusVec3(x: 1, y: 1, z: 1),
            matrix: .identity,
            view: unitView,
            samples: 64
        )
        expect(circle.count == 64, "ellipsoid keeps requested samples")
        let circleArea = OlympusGeometry.signedArea(circle)
        let idealArea = Double.pi * 100 * 100
        expect(circleArea > 0, "ellipsoid winding is positive")
        expect(abs(circleArea - idealArea) / idealArea < 0.01, "unit sphere silhouette area matches circle")
        let circleBounds = OlympusBounds.enclosing([
            OlympusFrame.FillGroup(ink: .body, color: palette.body, polygons: [circle]),
        ])
        expect(abs(circleBounds.width - 200) < 0.01 && abs(circleBounds.height - 200) < 0.01, "unit sphere silhouette diameter")
        expect(abs(circleBounds.centerX) < 0.01 && abs(circleBounds.centerY) < 0.01, "ellipsoid centred at origin")

        // A non-uniform squash must scale the ellipse axes, not just the centre.
        let squashed = OlympusGeometry.ellipsoid(
            center: .zero,
            radii: OlympusVec3(x: 1, y: 1, z: 1),
            matrix: OlympusMat4.scale(2, 0.5, 1),
            view: unitView,
            samples: 64
        )
        let squashedBounds = OlympusBounds.enclosing([
            OlympusFrame.FillGroup(ink: .body, color: palette.body, polygons: [squashed]),
        ])
        expect(abs(squashedBounds.width - 400) < 0.05, "squash scales silhouette width")
        expect(abs(squashedBounds.height - 100) < 0.05, "squash scales silhouette height")

        let front = OlympusGeometry.extrude(
            outline: [
                OlympusVec2(x: -1, y: -1),
                OlympusVec2(x: 1, y: -1),
                OlympusVec2(x: 1, y: 1),
                OlympusVec2(x: -1, y: 1),
            ],
            matrix: OlympusMat4.rotationY(35 * OlympusGeometry.deg),
            halfThickness: 0.5,
            view: unitView
        )
        expect(!front.isEmpty, "extrude emits polygons")
        for (i, polygon) in front.enumerated() {
            expect(OlympusGeometry.signedArea(polygon) > 0, "extrude polygon \(i) winding is positive")
        }

        let pill = OlympusGeometry.roundedRect(width: 22, height: 47, radius: 11, cornerSamples: 5)
        expect(pill.count == 24, "pill corner sampling")
        expect(OlympusGeometry.signedArea(pill) > 0, "pill winding is positive")
        expect(OlympusGeometry.signedArea(pill) > 800, "pill area is plausible")
        let closedPill = OlympusGeometry.roundedRect(width: 26, height: 8, radius: 4, cornerSamples: 4)
        expect(OlympusGeometry.signedArea(closedPill) > 180, "closed-eye capsule area is plausible")

        // MARK: Idle frame structure -----------------------------------------

        let idle = OlympusEngine.frame(god: .zeus, state: .idle, time: 0, stateTime: 0, detail: .full)
        expect(idle.groups.map(\.ink) == [.body, .accent, .ivory, .accent, .body], "paint order body, crown, eyes, bolt, hands")
        expect(idle.groups.count == 5, "idle frame has five flat fills")
        expect(idle.groups[0].color == palette.body, "body group is body ink")
        expect(idle.groups[1].color == palette.accent, "crown group is accent ink")
        expect(idle.groups[2].color == palette.ivory, "eye group is ivory ink")
        expect(idle.groups[3].color == palette.accent, "bolt group is accent ink")
        expect(idle.groups[4].color == palette.body, "hands group is body ink")
        expect(idle.groups[0].polygons.count == 9, "body group merges nine lobes")
        expect(idle.groups[2].polygons.count == 2, "eye group has two eyes")
        expect(idle.groups[4].polygons.count == 2, "hands group has two hands")
        expect(idle.groups[1].polygons.count >= 8, "crown group projects four planks at rest")
        expect(idle.groups[3].polygons.count >= 2, "bolt group projects caps at rest")
        checkPolygons(idle, "idle t=0")

        expect(idle.bounds.isFinite, "idle bounds are finite")
        expect(idle.bounds.minX > 20 && idle.bounds.maxX < 492, "idle frame fits horizontally with margin")
        expect(idle.bounds.minY > 30 && idle.bounds.maxY < 482, "idle frame fits vertically with margin")
        expect(abs(idle.bounds.width - 400) < 16, "idle frame width is near 400 (got \(idle.bounds.width))")
        expect(abs(idle.bounds.height - 352) < 16, "idle frame height is near 352 (got \(idle.bounds.height))")
        expect(abs(idle.bounds.centerX - 256) < 12, "idle frame is balanced horizontally (centre \(idle.bounds.centerX))")
        expect(idle.bounds.centerY > 222 && idle.bounds.centerY < 250, "idle frame is balanced vertically (centre \(idle.bounds.centerY))")

        // Compact detail must not move the layout.
        let idleCompact = OlympusEngine.frame(god: .zeus, state: .idle, time: 0, stateTime: 0, detail: .compact)
        expect(abs(idleCompact.bounds.minX - idle.bounds.minX) < 4, "compact detail left edge stays put")
        expect(abs(idleCompact.bounds.maxX - idle.bounds.maxX) < 4, "compact detail right edge stays put")
        expect(abs(idleCompact.bounds.minY - idle.bounds.minY) < 4, "compact detail top edge stays put")
        expect(abs(idleCompact.bounds.maxY - idle.bounds.maxY) < 4, "compact detail bottom edge stays put")
        expect(OlympusDetail.forSize(18) == .compact, "18pt uses compact detail")
        expect(OlympusDetail.forSize(32) == .compact, "32pt uses compact detail")
        expect(OlympusDetail.forSize(44) == .full, "44pt uses full detail")
        expect(OlympusDetail.forSize(200) == .full, "200pt uses full detail")

        // MARK: Determinism & pose controls ----------------------------------

        let thinkA = OlympusEngine.frame(god: .zeus, state: .thinking, time: 2.3, stateTime: 1.1, detail: .compact)
        let thinkB = OlympusEngine.frame(god: .zeus, state: .thinking, time: 2.3, stateTime: 1.1, detail: .compact)
        expect(thinkA == thinkB, "same inputs produce identical frames")
        let thinkC = OlympusEngine.frame(god: .zeus, state: .thinking, time: 2.3, stateTime: 0.05, detail: .compact)
        expect(thinkA != thinkC, "stateTime changes the entrance settle")

        let idlePose0 = OlympusEngine.pose(state: .idle, time: 0, stateTime: 0)
        let idlePose1 = OlympusEngine.pose(state: .idle, time: 1.0, stateTime: 0)
        expect(idlePose0 != idlePose1, "idle pose evolves over time")
        expect(idlePose0.blink == 1, "idle starts with eyes open")
        expect(idlePose0.eyeShape == .pill && idlePose0.accessoryLift == 0, "idle neutral expression")

        let midBlink = OlympusEngine.pose(state: .idle, time: 1.23, stateTime: 0)
        expect(midBlink.blink < 0.4, "idle blinks at 1.23s (got \(midBlink.blink))")
        let afterBlink = OlympusEngine.pose(state: .idle, time: 1.9, stateTime: 0)
        expect(afterBlink.blink == 1, "idle eyes reopen after the double blink")
        let laterBlink = OlympusEngine.pose(state: .idle, time: 4.23, stateTime: 0)
        expect(laterBlink.blink < 0.4, "idle blinks again at 4.23s")
        expect(OlympusEngine.blink(time: 0, pulses: [], period: 5, duration: 0.3) == 1, "empty blink schedule stays open")

        // State poses.
        let happy = OlympusEngine.pose(state: .happy, time: 0, stateTime: 0)
        expect(happy.eyeShape == .happy, "happy uses arc eyes")
        expect(happy.rotation.z > 2.0, "happy leans slightly")
        expect(happy.handLeftOffset.y >= 7.0 && happy.handRightOffset.y >= 5.0, "happy raises both hands")
        expect(happy.accessoryLift > 0, "happy lifts the crown")
        expect(happy.blink == 1, "happy keeps arc eyes open")

        let thinking = OlympusEngine.pose(state: .thinking, time: 0, stateTime: 0)
        expect(thinking.eyeShape == .pill, "thinking keeps pill eyes")
        expect(thinking.rotation.x < -2.0 && thinking.rotation.z < -3.0, "thinking tilts head")
        expect(thinking.gaze.x < -2.0 && thinking.gaze.y > 2.0, "thinking looks up and aside")
        expect(thinking.propRotation < -3.0, "thinking swings the bolt back")

        let surprised = OlympusEngine.pose(state: .surprised, time: 0, stateTime: 0)
        expect(surprised.eyeShape == .surprised, "surprised uses round eyes")
        expect(surprised.squash.y > 1.0, "surprised stretches tall")
        expect(surprised.accessoryLift == 5.0, "surprised pops the crown at entrance")
        let surprisedSettled = OlympusEngine.pose(state: .surprised, time: 0, stateTime: 5)
        expect(abs(surprisedSettled.accessoryLift) < 0.1, "surprised entrance decays")

        let sleepy = OlympusEngine.pose(state: .sleepy, time: 0, stateTime: 0)
        expect(sleepy.eyeShape == .sleepy, "sleepy uses half-lidded eyes")
        expect(sleepy.rotation.z > 2.5, "sleepy leans")
        expect(sleepy.yOffset < 0, "sleepy sinks slightly")

        let wave = OlympusEngine.pose(state: .wave, time: 0, stateTime: 0)
        expect(wave.eyeShape == .happy, "wave uses happy eyes")
        expect(wave.handLeftOffset.y > 45.0, "wave raises the free left hand")
        expect(abs(wave.handRightOffset.x) < 0.01, "wave keeps the bolt hand steady at t=0")
        let waveLater = OlympusEngine.pose(state: .wave, time: 0.15, stateTime: 0)
        expect(abs(waveLater.handLeftOffset.x - wave.handLeftOffset.x) > 0.1, "wave hand moves sideways")

        // All states must stay on the canvas and keep positive winding.
        let sampleTimes: [Double] = [0, 0.37, 1.23, 3.4, 9.1]
        for state in OlympusAvatarState.allCases {
            for t in sampleTimes {
                for st in [0.0, 0.05, 0.6] {
                    let frame = OlympusEngine.frame(
                        god: .zeus,
                        state: state,
                        time: t,
                        stateTime: st,
                        detail: .compact
                    )
                    let label = "\(state.rawValue) t=\(t) st=\(st)"
                    expect(frame.groups.count == 5, "\(label): five paint groups")
                    expect(frame.bounds.isFinite, "\(label): finite bounds")
                    expect(frame.bounds.minX > 8 && frame.bounds.maxX < 504, "\(label): within horizontal canvas")
                    expect(frame.bounds.minY > 8 && frame.bounds.maxY < 504, "\(label): within vertical canvas")
                    for (groupIndex, group) in frame.groups.enumerated() {
                        for (polygonIndex, polygon) in group.polygons.enumerated() {
                            let area = OlympusGeometry.signedArea(polygon)
                            expect(area.isFinite && area > 1e-4,
                                   "\(label): group \(groupIndex) polygon \(polygonIndex) positive winding")
                        }
                    }
                }
            }
        }

        // Static frames: idle is sampled at rest; other states are sampled
        // after their entrance settle.
        let staticIdle = OlympusEngine.staticFrame(god: .zeus, state: .idle, detail: .full)
        expect(staticIdle == OlympusEngine.frame(god: .zeus, state: .idle, time: 0, stateTime: 0.6, detail: .full),
               "static idle equals neutral idle")
        let staticHappy = OlympusEngine.staticFrame(god: .zeus, state: .happy, detail: .full)
        expect(staticHappy == OlympusEngine.frame(god: .zeus, state: .happy, time: 0, stateTime: 0.6, detail: .full),
               "static happy uses stateTime 0.6")
        expect(staticHappy.groups[2].polygons.count == 2, "static happy keeps both arc eyes")

        // MARK: Explicit pose overrides --------------------------------------

        var zoomedOut = OlympusPose()
        zoomedOut.zoom = 0.8
        let smallFrame = OlympusEngine.frame(god: .zeus, pose: zoomedOut)
        var zoomedIn = OlympusPose()
        zoomedIn.zoom = 1.25
        let bigFrame = OlympusEngine.frame(god: .zeus, pose: zoomedIn)
        expect(bigFrame.bounds.width > smallFrame.bounds.width * 1.4, "zoom scales frame width")
        expect(bigFrame.bounds.height > smallFrame.bounds.height * 1.4, "zoom scales frame height")
        checkPolygons(bigFrame, "zoomed pose")

        var rotated = OlympusPose()
        rotated.rotation = OlympusVec3(x: 8, y: 24, z: 12)
        rotated.gaze = OlympusVec2(x: 3, y: -2)
        rotated.propRotation = 15
        let rotatedFrame = OlympusEngine.frame(god: .zeus, pose: rotated)
        expect(rotatedFrame.groups.count == 5, "rotated pose keeps all five groups")
        expect(rotatedFrame.bounds.isFinite, "rotated pose bounds are finite")
        for (i, group) in rotatedFrame.groups.enumerated() {
            expect(!group.polygons.isEmpty, "rotated group \(i) is non-empty")
        }
        checkPolygons(rotatedFrame, "rotated pose")
        expect(rotatedFrame.bounds.maxX < 520 && rotatedFrame.bounds.minX > -8, "rotated pose stays near canvas")

        var hiddenProp = OlympusPose()
        hiddenProp.hideProp = true
        let hiddenFrame = OlympusEngine.frame(god: .zeus, pose: hiddenProp)
        expect(hiddenFrame.groups.count == 4, "hideProp drops the bolt pass")

        var shifted = OlympusPose()
        shifted.zoom = 0.8
        shifted.balanceShift = 20
        shifted.position = OlympusVec2(x: 10, y: -6)
        let shiftedFrame = OlympusEngine.frame(god: .zeus, pose: shifted)
        expect(abs(shiftedFrame.bounds.width - smallFrame.bounds.width) < 1e-6, "translation does not resize the avatar")
        expect(abs(shiftedFrame.bounds.height - smallFrame.bounds.height) < 1e-6, "translation does not resize the avatar height")
        expect(shiftedFrame.bounds.minX > smallFrame.bounds.minX, "position / balance shift moves the frame")

        if failures > 0 {
            print("\(failures) Olympus avatar check(s) failed.")
            exit(1)
        }
        print("Olympus avatar checks passed.")
    }
}
