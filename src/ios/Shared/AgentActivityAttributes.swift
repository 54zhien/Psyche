import ActivityKit
import Foundation

struct LiveSessionSnapshot: Codable, Hashable {
    var sessionId: String
    var title: String
    /// SF Symbol name for the current tool (e.g. "globe", "terminal", "doc.text").
    var toolIcon: String
    /// Human-readable tool status (e.g. "navigate...", "running...", "get_text...").
    var toolStatus: String
    var loopIteration: Int
    /// True once this session's task has finished. Drives the "completed" look
    /// (checkmark + last message) in the Live Activity. Defaulted so all
    /// existing snapshot construction sites compile unchanged.
    var isCompleted: Bool = false
    /// One-line summary of the final assistant reply, shown when `isCompleted`.
    var lastMessage: String = ""
    /// [T-live-activity-scheduled] True on the card of a conversation that is
    /// not running now but waits for its next scheduled run. The three fields
    /// are optional so states encoded before they existed still decode.
    var scheduledWaiting: Bool? = nil
    /// The next scheduled run; the card counts down to it. nil for a task that
    /// waits on another task's completion (no time to count down to).
    var nextRunAt: Date? = nil
    /// The chat pill's run counter ("2/30", "#7"); nil for a one-shot task.
    var runCounter: String? = nil

    /// Per-turn timing survives renewals of the containing Live Activity.
    var startedAt: Date? = nil
    var endedAt: Date? = nil
    /// Internal lookup key. Removed when producing the widget payload.
    var botID: String? = nil
    var isRedacted: Bool? = nil

    var isScheduledWait: Bool { scheduledWaiting == true && !isCompleted }
}

@available(iOS 16.2, *)
struct AgentActivityAttributes: ActivityAttributes {
    var startDate: Date

    public struct ContentState: Codable, Hashable {
        var activeSessionCount: Int
        var sessions: [LiveSessionSnapshot]
        // Kept for decoding activities started by older versions.
        var carouselIndex: Int
        var soulName: String
        var latestToolIcon: String = ""
        var minimalShowsTool: Bool = false

        /// One bounded, transparent portrait shared by all presentations.
        var botName: String? = nil
        var botAvatarPNG: Data? = nil
        var totalSessionCount: Int? = nil
        /// True when ALL tasks have finished and the Live Activity is in its
        /// "completed" resting state: it shows a checkmark +
        /// each session's last message, and lingers (instead of ending instantly)
        /// until the user taps it and Psyche decides whether to dismiss it.
        /// [T-ios-live-activity-soft-finish]
        var allCompleted: Bool = false
        /// [T-ios-live-activity-audio-toggle] True while the global TTS/audio
        /// player (`GlobalAudioPlayer`) is actively playing a reply-narration or
        /// attachment audio. Drives the play/pause control shown beside the Agent
        /// identity capsule in the Dynamic Island expanded view. Defaulted so old
        /// encoded ContentStates (written before this field existed) still decode.
        var isAudioPlaying: Bool = false
        /// [T-ios-live-activity-audio-toggle] True whenever the audio player has a
        /// file loaded (playing OR paused). Distinguishes "audio present, show the
        /// control" from "no audio at all, hide it". When true but `isAudioPlaying`
        /// is false, the control shows a play (resume) glyph. Defaulted for
        /// backward-compatible decoding.
        var isAudioLoaded: Bool = false
        /// [T-ios-live-activity-audio-toggle] Short title of the current audio
        /// (the player's `fileName`), for optional display. Defaulted for decoding.
        var audioTitle: String = ""
        /// [T-ios-live-activity-privacy-duration] Wall-clock moment the LAST
        /// task finished, set only on the soft-finish (allCompleted) push. The
        /// widget renders `finishedAt − attributes.startDate` as a static
        /// "total run time" capsule in the completed resting state — the live
        /// `.timer` stops there, and Privacy Mode's redacted rows otherwise
        /// carry no informative content at all. Optional + defaulted so
        /// ContentStates encoded before this field existed still decode.
        var finishedAt: Date? = nil
        /// [T-ios-live-activity-privacy-mode] True when the user has turned on
        /// Privacy Mode. The manager already redacts the sensitive fields
        /// (session title / tool status / tool icon / last message / soul name)
        /// before pushing, so the widget mostly renders correctly without
        /// checking this. It is carried anyway so the view can suppress the few
        /// things data-redaction alone can't (e.g. forcing the neutral minimal
        /// icon). Defaulted so ContentStates encoded before this field existed
        /// still decode.
        var privacyMode: Bool = false
    }
}
