import AppIntents
import Foundation

/// Shared constants for the Live Activity audio play/pause control's cross-process handoff.
enum AudioTogglePlaybackBridge {
    /// Darwin notification name the widget posts and the app observes.
    static let darwinNotificationName = "com.psyche.app.liveActivity.audioToggle"
}

/// Live Activity button intent that toggles play/pause on the app's global audio (TTS reply narration
/// or attachment playback) WITHOUT opening the app.
@available(iOS 17.0, *)
struct AudioTogglePlaybackIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Play or Pause Narration"
    static var description = IntentDescription("Toggles play/pause on Psyche audio narration from the Live Activity.")
    /// Never bring the app to the foreground - the whole point is to control playback from the Lock Screen
    /// / Dynamic Island in place.
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(AudioTogglePlaybackBridge.darwinNotificationName as CFString),
            nil, nil, true
        )
        return .result()
    }
}
