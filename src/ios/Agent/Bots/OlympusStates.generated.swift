// Generated from the reverse-engineered Grok Bot state recipes (normalized.json).
// Do not edit by hand; regenerate with tools/gen-olympus-clips.mjs.

struct OlympusStateDef: Sendable {
    let name: String
    let order: Int
    let clips: [String]
    let compactClips: [String]?
    let face: String?
    let morph: String?
    let next: String?
    let holdSeconds: Double?
}

enum OlympusStates {
    static let all: [String: OlympusStateDef] = {
        var d: [String: OlympusStateDef] = [:]
        list.forEach { d[$0.name] = $0 }
        return d
    }()

    static func state(_ name: String) -> OlympusStateDef? { all[name] }

    static let list: [OlympusStateDef] = [
        OlympusStateDef(name: "idle", order: 1, clips: ["Idle_B", "Idle_B", "Idle_D", "Idle_B", "Idle_A"], compactClips: ["Idle_B"], face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "listening", order: 2, clips: ["Idle_D"], compactClips: nil, face: "calm", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "thinking", order: 3, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "thinking", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "streaming", order: 4, clips: ["Streaming_A", "Streaming_B", "Streaming_C"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "searching", order: 5, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "radar", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "reading", order: 6, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "working", order: 7, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "coding", order: 8, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "running", order: 9, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "computing", order: 10, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "controlling", order: 11, clips: ["Working_A", "Working_B", "Working_C", "Working_D", "Working_E", "Working_F"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "waiting", order: 12, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "orbit", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "blocked", order: 13, clips: ["Blocked_A"], compactClips: nil, face: nil, morph: nil, next: "drowsy", holdSeconds: 120),
        OlympusStateDef(name: "finished", order: 14, clips: ["Done_B", "Done_A"], compactClips: nil, face: "happy", morph: nil, next: "idle", holdSeconds: nil),
        OlympusStateDef(name: "failed", order: 15, clips: ["Blocked_B"], compactClips: nil, face: nil, morph: nil, next: "idle", holdSeconds: nil),
        OlympusStateDef(name: "sleeping", order: 16, clips: ["Idle_B"], compactClips: nil, face: "sleepy", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "waking", order: 17, clips: ["Idle_B"], compactClips: nil, face: "surprised", morph: nil, next: "idle", holdSeconds: 1.6),
        OlympusStateDef(name: "happy", order: 18, clips: ["Done_A"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "excited", order: 19, clips: ["Done_C"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "laughing", order: 20, clips: ["Done_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "proud", order: 21, clips: ["Marketing_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "curious", order: 22, clips: ["Working_B"], compactClips: nil, face: "inspecting", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "playful", order: 23, clips: ["Bodymoves_A"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "shy", order: 24, clips: ["Idle_D"], compactClips: nil, face: "calm", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "surprised", order: 25, clips: ["Idle_B"], compactClips: nil, face: "surprised", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "suspicious", order: 26, clips: ["Idle_D"], compactClips: nil, face: "squinted", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "angry", order: 27, clips: ["Blocked_A"], compactClips: nil, face: "squinted", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "confused", order: 28, clips: ["Blocked_A"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "sad", order: 29, clips: ["Blocked_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "drowsy", order: 30, clips: ["Blocked_C"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "bored", order: 31, clips: ["Idle_B"], compactClips: nil, face: "sleepy", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "scared", order: 32, clips: ["Idle_D"], compactClips: nil, face: "surprised", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "celebrate", order: 33, clips: ["Rotation_A"], compactClips: nil, face: "happy", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "approving", order: 34, clips: ["Rotation_C"], compactClips: nil, face: nil, morph: nil, next: "idle", holdSeconds: nil),
        OlympusStateDef(name: "orbit", order: 35, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "orbit", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "radar", order: 36, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "radar", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "progress", order: 37, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "progress", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "spawning", order: 38, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "spawning", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "loading", order: 39, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "progress", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "dictating", order: 40, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "dictating", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "sending", order: 41, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "sending", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "receiving", order: 42, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "receiving", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "uploading", order: 43, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "uploading", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "writing", order: 44, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "writing", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "alerting", order: 45, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "alerting", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "bouncing", order: 46, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "bouncing", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "powering-down", order: 47, clips: ["Idle_B"], compactClips: nil, face: nil, morph: "powering-down", next: nil, holdSeconds: nil),
        OlympusStateDef(name: "humming", order: 48, clips: ["Idle_B"], compactClips: nil, face: "calm", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "notifying", order: 49, clips: ["Done_B"], compactClips: nil, face: "surprised", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "dragging", order: 50, clips: ["Idle_B"], compactClips: nil, face: "surprised", morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "logo", order: 51, clips: ["Logo_A", "Logo_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "showcase", order: 52, clips: ["Marketing_A", "Marketing_B", "Marketing_C", "Marketing_D"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
        OlympusStateDef(name: "turntable", order: 53, clips: ["Rotation_B"], compactClips: nil, face: nil, morph: nil, next: nil, holdSeconds: nil),
    ]
}
