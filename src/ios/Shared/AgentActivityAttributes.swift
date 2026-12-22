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
    /// True once this session's task has finished.
    var isCompleted: Bool = false
    /// One-line summary of the final assistant reply, shown when `isCompleted`.
    var lastMessage: String = ""
    /// True on the card of a conversation that is not running now but waits for its next scheduled run.
    var scheduledWaiting: Bool? = nil
    /// The next scheduled run; the card counts down to it. nil for a task that waits on another task's
    /// completion (no time to count down to).
    var nextRunAt: Date? = nil
    /// The chat pill's run counter ("2/30", "#7"); nil for a one-shot task.
    var runCounter: String? = nil

    var isScheduledWait: Bool { scheduledWaiting == true && !isCompleted }
}

@available(iOS 16.2, *)
struct AgentActivityAttributes: ActivityAttributes {
    var startDate: Date

    public struct ContentState: Codable, Hashable {
        var activeSessionCount: Int
        var sessions: [LiveSessionSnapshot]
        /// Index into `sessions` for the currently displayed session (rotates each update).
        var carouselIndex: Int
        var soulName: String
        /// SF Symbol for the most-recently-invoked tool across all sessions.
        var latestToolIcon: String = ""
        /// Drives the minimal-icon alternation: when true the minimal Dynamic Island shows `latestToolIcon`,
        /// otherwise the session-count badge.
        var minimalShowsTool: Bool = false
        /// True when ALL tasks have finished and the Live Activity is in its "completed" resting state.
        var allCompleted: Bool = false
        /// True while the global TTS/audio player (`GlobalAudioPlayer`) is actively playing a reply-narration
        /// or attachment audio.
        var isAudioPlaying: Bool = false
        /// True whenever the audio player has a file loaded (playing OR paused).
        var isAudioLoaded: Bool = false
        /// Short title of the current audio (the player's `fileName`), for optional display.
        var audioTitle: String = ""
        /// Wall-clock moment the LAST task finished, set only on the soft-finish (allCompleted) push.
        var finishedAt: Date? = nil
        /// True when the user has turned on Privacy Mode.
        var privacyMode: Bool = false
    }
}
