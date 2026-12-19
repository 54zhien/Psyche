// Generated from the reverse-engineered Grok Bot motion recipes (normalized.json).
// Do not edit by hand; regenerate with tools/gen-olympus-clips.mjs.
// Keyframe times are seconds; easings are cubic-bezier (x1,y1,x2,y2) with y allowed outside 0...1.

struct OlympusEase: Sendable {
    let x1: Double, y1: Double, x2: Double, y2: Double
    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
    }
    static let nr = OlympusEase(0.42, 0, 0.58, 1)
    static let tb = OlympusEase(0.4, 0.06, 0.18, 1)
    static let dx = OlympusEase(0.4, 0, 0.2, 1)
    static let vx = OlympusEase(0.42, 0, 0.58, 1)
}

struct OlympusKey: Sendable {
    let t: Double
    let v: [Double]
    let ease: OlympusEase
}

struct OlympusExprEvent: Sendable {
    let t: Double
    let name: String
    let throughBlink: Bool
}

struct OlympusClip: Sendable {
    let name: String
    let duration: Double
    let squashAnchor: Double
    let restTime: Double
    let inspectBias: Double
    let inspectFollowsTurn: Bool
    let position: [OlympusKey]
    let rotation: [OlympusKey]
    let squash: [OlympusKey]
    let zoom: [OlympusKey]
    let lids: [OlympusKey]
    let expression: [OlympusExprEvent]
}

enum OlympusClips {
    static let all: [String: OlympusClip] = {
        var d: [String: OlympusClip] = [:]
        clips.forEach { d[$0.name] = $0 }
        return d
    }()

    static func clip(_ name: String) -> OlympusClip {
        all[name] ?? clips[0]
    }

    static let clips: [OlympusClip] = [
        OlympusClip(name: "Blocked_A", duration: 2.12, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0, v: [0, 0], ease: OlympusEase(0.796898, 0.023359, 0.258052, 0.939947)), OlympusKey(t: 0.386399, v: [0.020363, 0.032172], ease: OlympusEase(0.796898, 0.023359, 0.258052, 0.939947)), OlympusKey(t: 0.746062, v: [-0.132006, 0.049285], ease: OlympusEase(0.162066, 0.657372, 0.477658, 0.989094)), OlympusKey(t: 0.866099, v: [-0.002722, 0.050839], ease: OlympusEase(0.347207, -0.008777, 0.269501, 1.025217)), OlympusKey(t: 1.049357, v: [-0.120389, 0.042352], ease: OlympusEase(0.277381, 0.292814, 0.353411, 1.073767)), OlympusKey(t: 1.298666, v: [-0.002722, 0.050839], ease: OlympusEase(0.347207, -0.008777, 0.269501, 1.025217)), OlympusKey(t: 1.756921, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [0, 0, 0], ease: OlympusEase(0.819996, -0.175344, 0.354905, 0.958838)), OlympusKey(t: 0.386399, v: [6.596422, 26.266589, 6.122578], ease: OlympusEase(0.819996, -0.175344, 0.354905, 0.958838)), OlympusKey(t: 0.746062, v: [4.030723, -14.070822, -8.088521], ease: OlympusEase(0.162066, 0.657372, 0.477658, 0.989094)), OlympusKey(t: 0.866099, v: [10.306252, 13.969026, 7.524804], ease: OlympusEase(0.347207, -0.008777, 0.269501, 1.025217)), OlympusKey(t: 1.049357, v: [8.006914, -9.270764, -8.50531], ease: OlympusEase(0.277381, 0.292814, 0.353411, 1.073767)), OlympusKey(t: 1.298666, v: [10.306252, 13.969026, 7.524804], ease: OlympusEase(0.347207, -0.008777, 0.269501, 1.025217)), OlympusKey(t: 1.756921, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [OlympusKey(t: 0, v: [0.6], ease: OlympusEase(0.42, 0, 0.069443, 0.967974)), OlympusKey(t: 0.386399, v: [0.6], ease: OlympusEase(0.42, 0, 0.069443, 0.967974)), OlympusKey(t: 1.149496, v: [0.5], ease: OlympusEase(0.791027, -0.02655, 0.197328, 1)), OlympusKey(t: 1.900276, v: [0.6], ease: OlympusEase(0.42, 0, 0.069443, 0.967974))],
            lids: [],
            expression: [OlympusExprEvent(t: 0.469261, name: "confused", throughBlink: false), OlympusExprEvent(t: 1.606009, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Blocked_B", duration: 3, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 1.259357, v: [0.004259, -0.223205], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 1.259357, v: [22.380408, -0.113749, -1.325454], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "sad", throughBlink: false)]),
        OlympusClip(name: "Blocked_C", duration: 1.4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0, v: [-0.1016, 0.000577], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.681623, v: [0.068295, 0.000577], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.392988, v: [-0.1016, 0.000577], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [22.10063, -15.657631, -4.681428], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.681623, v: [21.919069, 11.388653, 0.738224], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.392988, v: [22.10063, -15.657631, -4.681428], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "sleepy", throughBlink: false)]),
        OlympusClip(name: "Bodymoves_A", duration: 5, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.331687, v: [-0.1, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.667316, v: [-0.1, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1, v: [0.1, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.335676, v: [0.1, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.654303, v: [0, 0.1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2, v: [0, 0.1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.32955, v: [0, -0.1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.667602, v: [0, -0.1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.998597, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.331687, v: [0, -20, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.667316, v: [0, -20, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1, v: [0, 20, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.335676, v: [0, 20, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.654303, v: [-20, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2, v: [-20, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.32955, v: [20, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.667602, v: [20, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.998597, v: [0, 0, 0], ease: OlympusEase(0.734052, 0, 0.024582, 1)), OlympusKey(t: 4.546162, v: [0, 360, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Done_A", duration: 3.7, squashAnchor: -1, restTime: 0.072285, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.215231, v: [0, 0], ease: OlympusEase(0.262235, 0.694725, 0.194806, 0.903866)), OlympusKey(t: 0.411439, v: [0.000043, 0.265889], ease: OlympusEase(0.617472, -0.128554, 0.955806, 1.455834)), OlympusKey(t: 0.773355, v: [0, 0.002763], ease: OlympusEase(0.095382, 0.587872, 0.079936, 0.942469)), OlympusKey(t: 0.989776, v: [0.000043, 0.272462], ease: OlympusEase(0.836373, -0.062305, 0.998254, 1.5)), OlympusKey(t: 1.24633, v: [0, 0.004099], ease: OlympusEase(0.002785, 0.747585, 0.290285, 1.075894)), OlympusKey(t: 1.427755, v: [0.000043, 0.209275], ease: OlympusEase(0.641819, 0.069197, 0.999115, 1.005168)), OlympusKey(t: 1.615457, v: [0, -0.001272], ease: OlympusEase(0.143932, 0.556946, 0.406758, 0.898665)), OlympusKey(t: 1.691991, v: [0.000043, 0.128267], ease: OlympusEase(0.735713, -0.236083, 0.998983, 1.024191)), OlympusKey(t: 1.838861, v: [0, -0.00406], ease: OlympusEase(0.167787, 0.598298, 0.26046, 0.884497)), OlympusKey(t: 1.866711, v: [0.000043, 0.079034], ease: OlympusEase(0.468503, -0.429536, 0.920273, 0.852506)), OlympusKey(t: 1.947287, v: [0, -0.006228], ease: OlympusEase(0.002785, 1.5, 0.488655, 0.955126))],
            rotation: [OlympusKey(t: 0.078941, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.58908, v: [-30.114679, -0.348152, 14.221022], ease: OlympusEase(0.730033, -0.124054, 0.336584, 0.801789)), OlympusKey(t: 1.142186, v: [-22.577941, 6.412921, -21.655639], ease: OlympusEase(0.583299, -0.337607, 0.320455, 1.096354)), OlympusKey(t: 1.967254, v: [-2.078104, 2.770117, -1.109725], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.265132, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [OlympusKey(t: 0.02617, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.171233, v: [1.095, 0.95], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.251948, v: [1, 1.1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.58908, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.712817, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.766956, v: [1.095, 0.95], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.989776, v: [1, 1.05], ease: OlympusEase(0.42, 0, 0.895143, 0.340757)), OlympusKey(t: 1.201785, v: [1, 1], ease: OlympusEase(0.311599, 0.388697, 0.58, 1)), OlympusKey(t: 1.24426, v: [1.02, 0.95], ease: OlympusEase(0.42, 0, 0, 0.963626)), OlympusKey(t: 1.370786, v: [1, 1.05], ease: OlympusEase(0.42, -0.062062, 0.58, 1)), OlympusKey(t: 1.565979, v: [1, 1.05], ease: OlympusEase(0.42, -0.062062, 0.58, 1)), OlympusKey(t: 1.722524, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1))],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.540443, name: "happy", throughBlink: false), OlympusExprEvent(t: 1.100964, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Done_B", duration: 1.8, squashAnchor: -1, restTime: 0, inspectBias: -1, inspectFollowsTurn: false,
            position: [],
            rotation: [],
            squash: [OlympusKey(t: 0, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.24, v: [1.12, 0.88], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.46, v: [0.93, 1.09], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.68, v: [1.04, 0.97], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.92, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1))],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.1, name: "happy", throughBlink: false)]),
        OlympusClip(name: "Done_C", duration: 2, squashAnchor: -1, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0, v: [0, 0], ease: OlympusEase(0.42, 0, 0.407334, 1.01819)), OlympusKey(t: 0.37981, v: [-0.105475, 0.12478], ease: OlympusEase(0.644643, 0.013555, 0.262737, 1.046444)), OlympusKey(t: 0.942672, v: [0.106178, 0.155063], ease: OlympusEase(0.899266, 0.062265, 0.689743, 1.06068)), OlympusKey(t: 1.382287, v: [0.01114, -0.172501], ease: OlympusEase(0.536977, 0.096395, 0.424284, 0.86558)), OlympusKey(t: 1.576818, v: [0.009658, 0.024189], ease: OlympusEase(0.102857, 0.442981, 0.58, 1)), OlympusKey(t: 1.754576, v: [0.00557, -0.0865], ease: OlympusEase(0.113932, 0.208429, 0.58, 1)), OlympusKey(t: 1.955755, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [0, 0, 0], ease: OlympusEase(0.75219, 0, 0.296804, 1.228413)), OlympusKey(t: 0.37981, v: [-31.253651, -5.533499, 13.746824], ease: OlympusEase(0.665096, 0.081879, 0.027404, 1.175375)), OlympusKey(t: 0.942672, v: [-30.61624, 14.144576, -12.739742], ease: OlympusEase(0.899266, 0.062265, 0.689743, 1.06068)), OlympusKey(t: 1.397258, v: [19.356473, 0.12303, -1.669787], ease: OlympusEase(0.536977, 0.096395, 0.424284, 0.86558)), OlympusKey(t: 1.587336, v: [-4.965246, -1.410803, -0.08557], ease: OlympusEase(0.102857, 0.442981, 0.58, 1)), OlympusKey(t: 1.757489, v: [12.94522, -0.95493, -1.354176], ease: OlympusEase(0.113932, 0.208429, 0.58, 1)), OlympusKey(t: 1.955755, v: [0, 0, 0], ease: OlympusEase(0.75219, 0, 0.296804, 1.228413))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "happy", throughBlink: false), OlympusExprEvent(t: 1.190233, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Idle_A", duration: 6, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.487447, v: [0, 0], ease: OlympusEase(0.399197, -0.138091, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-0.146479, 0.027266], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-0.146479, 0.027266], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.75, v: [-0.07459, -0.165966], ease: OlympusEase(0.792438, 0.082033, 0.202577, 0.570877)), OlympusKey(t: 2.926148, v: [-0.07459, -0.165966], ease: OlympusEase(0.902412, 0.095284, 0.311872, 0.928612)), OlympusKey(t: 4.079567, v: [0, 0], ease: OlympusEase(0.877284, 0.093965, 0, 0.937849)), OlympusKey(t: 5.754212, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0.487447, v: [0, 0, 0], ease: OlympusEase(0.399197, -0.138091, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-16.083597, -32.693169, -11.038561], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-13.471262, -31.664037, -11.622988], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.75, v: [10.373818, 13.583423, 10.666197], ease: OlympusEase(0.792438, 0.082033, 0.202577, 0.570877)), OlympusKey(t: 2.926148, v: [22.819836, 5.292312, 5.163005], ease: OlympusEase(1, -0.5, 0.405166, 0.887227)), OlympusKey(t: 4.079567, v: [-24.875245, 31.812787, 15.074443], ease: OlympusEase(0.877284, 0.093965, 0, 0.937849)), OlympusKey(t: 5.754212, v: [0, 360, 0], ease: OlympusEase(0.912292, 0.038551, 0.425161, 0.817202))],
            squash: [],
            zoom: [],
            lids: [OlympusKey(t: 1.162897, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.279897, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.422897, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.004398, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.121398, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.264398, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: [OlympusExprEvent(t: 5.643315, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Idle_B", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 1.605482, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0.901037, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.289277, 0.962424)), OlympusKey(t: 1.616369, v: [0.120321, -8.658513, -2.542642], ease: OlympusEase(0.874781, -0.036259, 0.25467, 0.898023)), OlympusKey(t: 2.490205, v: [0.965955, 5.6589, 1.712924], ease: OlympusEase(0.602721, -0.23085, 0.29025, 0.981547)), OlympusKey(t: 3.45705, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [OlympusKey(t: 0, v: [0.6], ease: OlympusEase(0.618045, 0.001243, 0.183913, 0.93587)), OlympusKey(t: 1.605482, v: [0.64], ease: OlympusEase(0.865871, -0.079955, 0.299791, 1.019512)), OlympusKey(t: 3.841942, v: [0.6], ease: OlympusEase(0.618045, 0.001243, 0.183913, 0.940553))],
            lids: [OlympusKey(t: 1.481103, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.598103, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.741103, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.45705, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.57405, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.71705, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: []),
        OlympusClip(name: "Idle_D", duration: 6, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.651107, 0, 0.326839, 1)), OlympusKey(t: 0.586736, v: [-34.323396, 16.861967, 15.137355], ease: OlympusEase(0.599672, 0, 0.246711, 1)), OlympusKey(t: 1.078331, v: [-34.323396, 16.861967, 15.137355], ease: OlympusEase(0.599672, 0, 0.106574, 1)), OlympusKey(t: 1.962639, v: [-6.168254, 3.098853, 14.34942], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.671749, v: [-6.168254, 3.098853, 14.34942], ease: OlympusEase(0.42, 0, 0.202906, 1)), OlympusKey(t: 3.914378, v: [7.572939, 40.386943, 25.47389], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.785706, v: [7.572939, 40.386943, 25.47389], ease: OlympusEase(0.631555, 0, 0.216413, 1)), OlympusKey(t: 5.632733, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.651107, 0, 0.326839, 1))],
            squash: [],
            zoom: [],
            lids: [OlympusKey(t: 0.59291, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.70991, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.85291, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.069138, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.186138, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.329138, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.372291, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.489291, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.632291, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.24748, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.36448, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.50748, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: []),
        OlympusClip(name: "Logo_A", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.940309, 0, 0.832218, 0.428413)), OlympusKey(t: 0.932543, v: [-15.896271, 290.361296, 25.384801], ease: OlympusEase(0.083703, 0.782186, 0.176235, 1)), OlympusKey(t: 1.956794, v: [-15.896271, 393.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Logo_B", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.773238, 0, 0.198183, 0.947681)), OlympusKey(t: 0.71851, v: [-11.287779, -33.002315, -21.062449], ease: OlympusEase(0.271775, -0.263699, 0.60052, 0.023492)), OlympusKey(t: 1.141528, v: [-11.399397, -31.396635, -19.937494], ease: OlympusEase(0.913767, 0.040169, 0.832218, 0.428413)), OlympusKey(t: 2.074071, v: [-15.896271, 290.361296, 25.384801], ease: OlympusEase(0.083703, 0.782186, 0.176235, 1)), OlympusKey(t: 3.098321, v: [-15.896271, 393.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Marketing_A", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.616706, v: [0, 0], ease: OlympusEase(0.577139, 0, 0.416541, 1)), OlympusKey(t: 1.419077, v: [-0.163875, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.268423, v: [-0.163875, 0.059044], ease: OlympusEase(0.58072, 0, 0, 1)), OlympusKey(t: 3.161028, v: [0, 0], ease: OlympusEase(0.577139, 0, 0.416541, 1))],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.616706, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.862591, -0.041614, 0.259523, 1.049784)), OlympusKey(t: 1.419077, v: [-2.975899, -26.234479, -3.25445], ease: OlympusEase(0.781813, 0.153463, 0.326877, 1.117362)), OlympusKey(t: 2.268423, v: [-31.584762, -3.710798, 24.071416], ease: OlympusEase(0.362298, -0.17418, 0.287566, 1.245284)), OlympusKey(t: 2.796245, v: [-27.874087, 0.739249, 5.007074], ease: OlympusEase(0.42, 0.044882, 0.58, 1)), OlympusKey(t: 3.272589, v: [-19.255584, -17.41412, -7.023063], ease: OlympusEase(0.494154, -0.031041, 0.290757, 1)), OlympusKey(t: 3.843576, v: [-19.353875, 20.030445, 19.013275], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.980573, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.059605, name: "neutral", throughBlink: false), OlympusExprEvent(t: 2.243432, name: "surprised", throughBlink: false)]),
        OlympusClip(name: "Marketing_B", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.616706, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.862591, -0.041614, 0.259523, 1.049784)), OlympusKey(t: 1.419077, v: [-2.975899, -26.234479, -3.25445], ease: OlympusEase(0.781813, 0.153463, 0.326877, 1.117362)), OlympusKey(t: 2.268423, v: [20.165652, -20.644447, 22.472734], ease: OlympusEase(0.362298, -0.17418, 0.287566, 1.245284)), OlympusKey(t: 3.272589, v: [-20.988693, -21.248461, -6.205736], ease: OlympusEase(0.494154, -0.031041, 0.290757, 1)), OlympusKey(t: 4, v: [-23.757982, 24.836274, 18.82084], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "neutral", throughBlink: false), OlympusExprEvent(t: 1.447187, name: "calm", throughBlink: false)]),
        OlympusClip(name: "Marketing_C", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.616706, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.862591, -0.041614, 0.259523, 1.049784)), OlympusKey(t: 1.419077, v: [-2.975899, -26.234479, -3.25445], ease: OlympusEase(0.781813, 0.153463, 0.326877, 1.117362)), OlympusKey(t: 2.268423, v: [20.165652, -20.644447, 22.472734], ease: OlympusEase(0.362298, -0.17418, 0.287566, 1.245284)), OlympusKey(t: 3.272589, v: [-20.988693, -21.248461, -6.205736], ease: OlympusEase(0.494154, -0.031041, 0.290757, 1)), OlympusKey(t: 4, v: [-23.757982, 24.836274, 18.82084], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "neutral", throughBlink: false), OlympusExprEvent(t: 1.447187, name: "calm", throughBlink: false)]),
        OlympusClip(name: "Marketing_D", duration: 4, squashAnchor: -1, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-6.345525, 19.726305, 7.225894], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.68, v: [-6.345525, 19.726305, 7.225894], ease: OlympusEase(0.628772, 0, 0.165287, 1)), OlympusKey(t: 1.808862, v: [7.946317, -27.372379, -13.611633], ease: OlympusEase(0.588822, 0, 0, 1)), OlympusKey(t: 3.406449, v: [0, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.887429, v: [-6.345525, 19.726305, 7.225894], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [OlympusKey(t: 0.68, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.92, v: [1.12, 0.88], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.14, v: [0.93, 1.09], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.36, v: [1.04, 0.97], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.6, v: [1, 1], ease: OlympusEase(0.42, 0, 0.58, 1))],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.054981, name: "neutral", throughBlink: false), OlympusExprEvent(t: 0.752225, name: "happy", throughBlink: false), OlympusExprEvent(t: 3.188381, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Rotation_A", duration: 6, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [2.312095, -34.698072, 6.287221], ease: OlympusEase(0.001, 0.001, 0.999, 0.999)), OlympusKey(t: 3.042058, v: [-15.896271, 393.293156, 25.384801], ease: OlympusEase(0.001, 0.001, 0.999, 0.999)), OlympusKey(t: 5.685519, v: [-26.2, 719.4, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Rotation_B", duration: 10, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [],
            rotation: [OlympusKey(t: 0, v: [-5.861702, -66.485796, 11.013855], ease: OlympusEase(0.001, 0.001, 0.999, 0.999)), OlympusKey(t: 10, v: [-5.861702, 293.514204, 11.013855], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Rotation_C", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [-35, -28.5, 8.9], ease: OlympusEase(0.001, 0.001, 0.999, 0.999)), OlympusKey(t: 3.954889, v: [30.3, -25.030324, 25.838583], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [OlympusKey(t: 2.021379, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.138379, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.281379, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: []),
        OlympusClip(name: "Streaming_A", duration: 2.6, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.008051, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.348008, v: [0, -0.098935], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.587355, v: [0, 0.046548], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.834382, v: [0, 0.004684], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.218366, v: [0, 0], ease: OlympusEase(0.42, 0, 0.27744, 0.936798)), OlympusKey(t: 1.618592, v: [0.12655, 0], ease: OlympusEase(0.603731, -0.030489, 0.270096, 0.928255)), OlympusKey(t: 2.060204, v: [-0.136209, 0], ease: OlympusEase(0.483735, -0.095423, 0.265487, 1)), OlympusKey(t: 2.593141, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [-17.330878, 2.26328, 15.443629], ease: OlympusEase(0.730033, -0.124054, 0.405859, 1.005038)), OlympusKey(t: 0.345818, v: [9.638629, 2.025895, -1.252765], ease: OlympusEase(0.422471, 0.002297, 0.58, 0.992735)), OlympusKey(t: 0.581369, v: [-15.366004, -2.619837, -2.165499], ease: OlympusEase(0.73225, -0.011667, 0, 0.914148)), OlympusKey(t: 0.834382, v: [4.338039, 0.493488, -3.708741], ease: OlympusEase(0.158032, -0.076113, 0.320455, 1.096354)), OlympusKey(t: 1.218366, v: [-0.279344, 0, 0], ease: OlympusEase(0.720264, 0, 0.414581, 0.9498)), OlympusKey(t: 1.618592, v: [-5.399116, 14.530503, 3.128579], ease: OlympusEase(0.603731, -0.030489, 0.270096, 0.930519)), OlympusKey(t: 2.060204, v: [-2.088336, -10.814209, -20.009405], ease: OlympusEase(0.483735, -0.095423, 0.265487, 1)), OlympusKey(t: 2.593141, v: [-17.330878, 2.26328, 15.443629], ease: OlympusEase(0.730033, -0.124054, 0.405859, 1.005038))],
            squash: [],
            zoom: [],
            lids: [],
            expression: []),
        OlympusClip(name: "Streaming_B", duration: 2.6, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.008051, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.348008, v: [0, -0.098935], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.834382, v: [0, 0.004684], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.365684, v: [0.12655, 0], ease: OlympusEase(0.603731, -0.030489, 0.270096, 0.928255)), OlympusKey(t: 2.060204, v: [-0.136209, 0], ease: OlympusEase(0.483735, -0.095423, 0.265487, 1)), OlympusKey(t: 2.593141, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.730033, -0.124054, 0.405859, 1.005038)), OlympusKey(t: 0.345818, v: [9.638629, 2.025895, -1.252765], ease: OlympusEase(0.422471, 0.002297, 0.58, 0.992735)), OlympusKey(t: 0.834382, v: [-13.158705, -16.907977, -2.914418], ease: OlympusEase(0.158032, -0.076113, 0.320455, 1.096354)), OlympusKey(t: 1.218366, v: [3.33371, 21.543228, 4.461699], ease: OlympusEase(0.720264, 0, 0.414581, 0.9498)), OlympusKey(t: 1.618592, v: [-5.399116, 14.530503, 3.128579], ease: OlympusEase(0.603731, -0.030489, 0.270096, 0.930519)), OlympusKey(t: 2.060204, v: [-2.088336, -10.814209, -20.009405], ease: OlympusEase(0.483735, -0.095423, 0.265487, 1)), OlympusKey(t: 2.593141, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.730033, -0.124054, 0.405859, 1.005038))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.834382, name: "surprised", throughBlink: false), OlympusExprEvent(t: 2.167916, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Streaming_C", duration: 2.4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.007537, v: [0, 0], ease: OlympusEase(0.80697, 0.060684, 0.22177, 1.052957)), OlympusKey(t: 0.696701, v: [0.16304, 0.106083], ease: OlympusEase(0.633744, 0.039159, 0.240606, 0.955201)), OlympusKey(t: 1.3, v: [-0.161093, 0.111277], ease: OlympusEase(0.80697, 0.060684, 0.059679, 0.997618)), OlympusKey(t: 2.383058, v: [0, 0], ease: OlympusEase(0.762298, -0.392744, 0.22177, 1.052957))],
            rotation: [OlympusKey(t: 0.007537, v: [-30.114679, -0.348152, 10.657734], ease: OlympusEase(0.80697, 0.060684, 0.22177, 1.052957)), OlympusKey(t: 0.696701, v: [-25.983934, 7.767555, -17.97884], ease: OlympusEase(0.633744, 0.039159, 0.240606, 0.955201)), OlympusKey(t: 1.3, v: [-27.316298, -1.390701, 11.301626], ease: OlympusEase(0.80697, 0.060684, 0.059679, 0.997618)), OlympusKey(t: 2.383058, v: [-30.114679, 359.651848, 10.657734], ease: OlympusEase(0.545887, -0.164882, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.093043, name: "squinted", throughBlink: false)]),
        OlympusClip(name: "Working_A", duration: 8, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.487447, v: [0, 0], ease: OlympusEase(0.399197, -0.138091, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-0.146479, 0.027266], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-0.146479, 0.027266], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.596133, v: [0.062094, 0.036364], ease: OlympusEase(0.682301, 0.039751, 0.58, 0.746299)), OlympusKey(t: 3.066378, v: [-0.016487, 0.080421], ease: OlympusEase(0.803408, -0.082763, 0.651011, 0.812826)), OlympusKey(t: 3.426086, v: [-0.008916, -0.213582], ease: OlympusEase(0.174402, -0.5, 0.886552, -0.221417)), OlympusKey(t: 4.004398, v: [-0.005225, -0.125156], ease: OlympusEase(0.023813, 0.313414, 0.044895, 1.065831)), OlympusKey(t: 5.00503, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 6.298779, v: [0.038139, -0.019258], ease: OlympusEase(0.576933, 0.007828, 0.126102, 0.959886)), OlympusKey(t: 6.952427, v: [-0.25, -0.004138], ease: OlympusEase(0.832609, -0.063921, 0.365446, 1.03529)), OlympusKey(t: 7.900964, v: [0, 0], ease: OlympusEase(0.399197, -0.138091, 0.15951, 1))],
            rotation: [OlympusKey(t: 0.487447, v: [0, 0, 0], ease: OlympusEase(0.399197, -0.138091, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-11.013174, -20.059834, -12.896783], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-17.489755, -18.703977, -12.678205], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.596133, v: [-14.554913, 17.164836, 9.376529], ease: OlympusEase(0.682301, 0.039751, 0.58, 0.924034)), OlympusKey(t: 3.179602, v: [-24.586252, 0.141339, -0.747722], ease: OlympusEase(0.803408, -0.082763, 0.914331, 0.485103)), OlympusKey(t: 3.467914, v: [-1.094328, -1.134622, -0.711695], ease: OlympusEase(0.120409, -0.188725, 0.948178, -0.209179)), OlympusKey(t: 4.001861, v: [-147.110695, -0.675781, -0.423886], ease: OlympusEase(0.031319, 0.864491, 0.044895, 1.065831)), OlympusKey(t: 5.00503, v: [-360, 0, 0], ease: OlympusEase(0.797093, -0.5, 0.241181, 0.736155)), OlympusKey(t: 6.298779, v: [-364.893235, 18.62618, -0.259823], ease: OlympusEase(0.576933, 0.007828, 0.126102, 0.974274)), OlympusKey(t: 6.952427, v: [-366.804239, -23.365336, -3.339162], ease: OlympusEase(0.832609, -0.063921, 0.365446, 1.03529)), OlympusKey(t: 7.900964, v: [-360, 0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [OlympusKey(t: 1.1672, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.2842, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.4272, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: [OlympusExprEvent(t: 1.779653, name: "surprised", throughBlink: false), OlympusExprEvent(t: 5.643315, name: "neutral", throughBlink: false), OlympusExprEvent(t: 6.298779, name: "inspecting", throughBlink: false), OlympusExprEvent(t: 7.311534, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Working_B", duration: 4.8, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.177467, v: [0, 0], ease: OlympusEase(0.807067, 0.026673, 0.053973, 1.051967)), OlympusKey(t: 1.414107, v: [-0.1, -0.000015], ease: OlympusEase(0.705469, 0.152908, 0, 0.901118)), OlympusKey(t: 2.75, v: [0.1, -0.001953], ease: OlympusEase(0.82402, -0.247927, 0.299393, 1)), OlympusKey(t: 4.782402, v: [0, 0], ease: OlympusEase(0.42, 0, 0.070717, 1.303216))],
            rotation: [OlympusKey(t: 0.177467, v: [0, 0, 0], ease: OlympusEase(0.807067, 0.026673, 0.053973, 1.051967)), OlympusKey(t: 1.414107, v: [1.431495, -16.14032, -36.051754], ease: OlympusEase(0.705469, 0.152908, 0, 0.95078)), OlympusKey(t: 2.75, v: [-3.793664, 16.145027, 23.111556], ease: OlympusEase(0.814518, 0.058684, 0.718739, 0.822074)), OlympusKey(t: 3.30037, v: [-0.658471, 32.094525, 23.002842], ease: OlympusEase(0.952938, -0.034122, 0.714317, 0.525402)), OlympusKey(t: 3.89633, v: [-0.030182, -273.02901, 5.757593], ease: OlympusEase(0.112703, 0.66903, 0.231666, 0.973837)), OlympusKey(t: 4.782402, v: [-0.02728, -360, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [OlympusKey(t: 0.177792, v: [0.6], ease: OlympusEase(0.807067, 0.026673, 0.053973, 0.901002)), OlympusKey(t: 1.414107, v: [0.421584], ease: OlympusEase(0.758518, -0.08985, 0.30745, 0.907065)), OlympusKey(t: 2.25, v: [0.528152], ease: OlympusEase(1, 0.125291, 0.385163, 0.842635)), OlympusKey(t: 2.988336, v: [0.615339], ease: OlympusEase(0.618593, -0.268751, 0.341687, 1)), OlympusKey(t: 4.608224, v: [0.6], ease: OlympusEase(0.807067, 0.026673, 0.053973, 1.051967))],
            lids: [],
            expression: [OlympusExprEvent(t: 0.746649, name: "inspecting", throughBlink: false), OlympusExprEvent(t: 2.556109, name: "surprised", throughBlink: false), OlympusExprEvent(t: 3.759215, name: "neutral", throughBlink: false)]),
        OlympusClip(name: "Working_C", duration: 5, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.174918, v: [-0.068352, -0.000015], ease: OlympusEase(0.48051, 0.061362, 0.999, 1.5)), OlympusKey(t: 1.510811, v: [0.032133, -0.001953], ease: OlympusEase(0.001, 0.240902, 0.58, 1)), OlympusKey(t: 1.797152, v: [-0.068352, -0.000015], ease: OlympusEase(0.48051, 0.061362, 0.999, 1.5)), OlympusKey(t: 3.133045, v: [0.032133, -0.001953], ease: OlympusEase(0.001, 0.240902, 0.58, 1)), OlympusKey(t: 3.408329, v: [-0.068352, -0.000015], ease: OlympusEase(0.48051, 0.061362, 0.999, 1.5)), OlympusKey(t: 4.777368, v: [0.032133, -0.001953], ease: OlympusEase(0.001, 0.240902, 0.58, 1)), OlympusKey(t: 5, v: [-0.068352, -0.000015], ease: OlympusEase(0.48051, 0.061362, 0.999, 1.5))],
            rotation: [OlympusKey(t: 0.174918, v: [22.808321, -5.474402, -34.854653], ease: OlympusEase(0.48051, 0.061362, 0.999433, 1.5)), OlympusKey(t: 1.510811, v: [25.822364, 8.163456, 36.349269], ease: OlympusEase(0, 0.240902, 0.58, 1)), OlympusKey(t: 1.797152, v: [22.808321, -5.474402, -34.854653], ease: OlympusEase(0.48051, 0.061362, 0.999433, 1.5)), OlympusKey(t: 3.133045, v: [25.822364, 8.163456, 36.349269], ease: OlympusEase(0, 0.240902, 0.58, 1)), OlympusKey(t: 3.408329, v: [22.808321, -5.474402, -34.854653], ease: OlympusEase(0.48051, 0.061362, 0.999433, 1.5)), OlympusKey(t: 4.777368, v: [25.822364, 8.163456, 36.349269], ease: OlympusEase(0, 0.240902, 0.58, 1)), OlympusKey(t: 5, v: [22.808321, -5.474402, -34.854653], ease: OlympusEase(0.48051, 0.061362, 0.999433, 1.5))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0, name: "surprised", throughBlink: false)]),
        OlympusClip(name: "Working_D", duration: 5, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 1.52641, v: [0, 0], ease: OlympusEase(0.818379, 0, 0.42063, 0.891619)), OlympusKey(t: 2.253821, v: [0.133026, 0.085997], ease: OlympusEase(0.716482, -0.070598, 0.158562, 1)), OlympusKey(t: 2.636972, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0, v: [-2.975899, -26.234479, -3.25445], ease: OlympusEase(0.781813, 0.153463, 0.326877, 1.117362)), OlympusKey(t: 0.003821, v: [2.46156, -24.921016, 2.790543], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.522244, v: [20.165652, -20.644447, 22.472734], ease: OlympusEase(0.362298, -0.17418, 0.287566, 1.245284)), OlympusKey(t: 1.52641, v: [-20.988693, -21.248461, -6.205736], ease: OlympusEase(0.494154, -0.031041, 0.290757, 1)), OlympusKey(t: 2.253821, v: [-23.757982, 24.836274, 18.82084], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.636972, v: [8.316133, -27.390741, -9.531736], ease: OlympusEase(0.122476, -0.002558, 0.704301, 0.577304)), OlympusKey(t: 3.494457, v: [6.333528, -0.176297, 0.656567], ease: OlympusEase(0.42, 0.503839, 0.58, 1)), OlympusKey(t: 4.253821, v: [8.170368, 24.729658, 10.395084], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 4.971121, v: [2.46156, -24.921016, 2.790543], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.003821, name: "calm", throughBlink: false)]),
        OlympusClip(name: "Working_E", duration: 4, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.616706, v: [0, 0], ease: OlympusEase(0.577139, 0, 0.416541, 1)), OlympusKey(t: 1.419077, v: [-0.163875, 0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 2.268423, v: [-0.163875, 0.059044], ease: OlympusEase(0.58072, 0, 0, 1)), OlympusKey(t: 3.161028, v: [0, 0], ease: OlympusEase(0.577139, 0, 0.416541, 1))],
            rotation: [OlympusKey(t: 0, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 0.616706, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.862591, -0.041614, 0.259523, 1.049784)), OlympusKey(t: 1.419077, v: [-2.975899, -26.234479, -3.25445], ease: OlympusEase(0.781813, 0.153463, 0.326877, 1.117362)), OlympusKey(t: 2.268423, v: [-31.584762, -3.710798, 24.071416], ease: OlympusEase(0.362298, -0.17418, 0.287566, 1.245284)), OlympusKey(t: 2.796245, v: [-27.874087, 0.739249, 5.007074], ease: OlympusEase(0.42, 0.044882, 0.58, 1)), OlympusKey(t: 3.272589, v: [-19.255584, -17.41412, -7.023063], ease: OlympusEase(0.494154, -0.031041, 0.290757, 1)), OlympusKey(t: 3.843576, v: [-10.064416, 12.982763, 19.192265], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 3.980573, v: [-15.896271, 33.293156, 25.384801], ease: OlympusEase(0.42, 0, 0.58, 1))],
            squash: [],
            zoom: [],
            lids: [],
            expression: [OlympusExprEvent(t: 0.059605, name: "neutral", throughBlink: false), OlympusExprEvent(t: 2.243432, name: "surprised", throughBlink: false)]),
        OlympusClip(name: "Working_F", duration: 5, squashAnchor: 0, restTime: 0, inspectBias: -1, inspectFollowsTurn: true,
            position: [OlympusKey(t: 0.487447, v: [0, 0], ease: OlympusEase(0.677836, -0.224397, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-0.146479, 0.027266], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-0.146479, 0.027266], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.596133, v: [0.062094, 0.036364], ease: OlympusEase(0.682301, 0.039751, 0.58, 0.746299)), OlympusKey(t: 3.066378, v: [-0.016487, 0.080421], ease: OlympusEase(0.803408, -0.082763, 0.651011, 0.812826)), OlympusKey(t: 3.426086, v: [-0.008916, -0.213582], ease: OlympusEase(0.174402, -0.5, 0.886552, -0.221417)), OlympusKey(t: 4.004398, v: [-0.005225, -0.125156], ease: OlympusEase(0.023813, 0.313414, 0.044895, 1.065831)), OlympusKey(t: 4.893927, v: [0, 0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            rotation: [OlympusKey(t: 0.487447, v: [0, 0, 0], ease: OlympusEase(0.677836, -0.224397, 0.15951, 1)), OlympusKey(t: 1.3832, v: [-11.013174, -20.059834, -12.896783], ease: OlympusEase(0.582526, 0.310171, 0.046179, 1.361061)), OlympusKey(t: 1.779653, v: [-17.489755, -18.703977, -12.678205], ease: OlympusEase(0.22006, 0.310171, 0.046179, 0.965231)), OlympusKey(t: 2.596133, v: [-14.554913, 17.164836, 9.376529], ease: OlympusEase(0.682301, 0.039751, 0.58, 0.924034)), OlympusKey(t: 3.179602, v: [-24.586252, 0.141339, -0.747722], ease: OlympusEase(0.803408, -0.082763, 0.914331, 0.485103)), OlympusKey(t: 3.467914, v: [-1.094328, -1.134622, -0.711695], ease: OlympusEase(0.120409, -0.188725, 0.948178, -0.209179)), OlympusKey(t: 4.001861, v: [-147.110695, -0.675781, -0.423886], ease: OlympusEase(0.031319, 0.864491, 0.044895, 1.065831)), OlympusKey(t: 4.893927, v: [-360, 0, 0], ease: OlympusEase(0.797093, -0.5, 0.241181, 0.736155))],
            squash: [],
            zoom: [],
            lids: [OlympusKey(t: 1.1672, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.2797, v: [1], ease: OlympusEase(0.42, 0, 0.58, 1)), OlympusKey(t: 1.4172, v: [0], ease: OlympusEase(0.42, 0, 0.58, 1))],
            expression: [OlympusExprEvent(t: 1.85083, name: "surprised", throughBlink: false), OlympusExprEvent(t: 4.893927, name: "neutral", throughBlink: false)])
    ]
}
