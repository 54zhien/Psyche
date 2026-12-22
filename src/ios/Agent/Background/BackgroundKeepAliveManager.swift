import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

private let logger = AppLogger(category: "BackgroundKeepAlive")

// MARK: - Background Keep Alive Manager

@MainActor
final class BackgroundKeepAliveManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = BackgroundKeepAliveManager()

    /// True when there are active sessions and enhanced background is enabled.
    @Published var isActive = false

    /// survival capability shown in Settings → Background → Status.
    enum BackgroundSurvivalTier: Equatable {
        /// Only the standard iOS background grace window (~30 seconds).
        case short
        /// Long-lived, via whichever legs are currently enabled: location = enhanced background
        /// (coarse-location heartbeat, needs permission); audio = background audio session (TTS / playback).
        case extended(location: Bool, audio: Bool)
    }

    /// Reactive: all inputs are @Published on this ObservableObject, so the Settings row re-renders on
    /// toggle/permission changes automatically.
    var survivalTier: BackgroundSurvivalTier {
        let locationLeg = enhancedBackgroundEnabled
            && (locationAuthStatus == .authorizedAlways || locationAuthStatus == .authorizedWhenInUse)
        let audioLeg = backgroundSpeakEnabled
        if locationLeg || audioLeg {
            return .extended(location: locationLeg, audio: audioLeg)
        }
        return .short
    }

    @Published var enhancedBackgroundEnabled: Bool = UserDefaults.standard.bool(forKey: "enhancedBackgroundExecution") {
        didSet {
            UserDefaults.standard.set(enhancedBackgroundEnabled, forKey: "enhancedBackgroundExecution")
            if enhancedBackgroundEnabled && !backgroundSpeakEnabled {
                backgroundSpeakEnabled = true
            }
        }
    }

    @Published var locationTrackingEnabled: Bool = UserDefaults.standard.bool(forKey: "locationTrackingEnabled") {
        didSet { UserDefaults.standard.set(locationTrackingEnabled, forKey: "locationTrackingEnabled") }
    }

    /// User switch for the agent-progress Live Activity (Lock Screen / Dynamic Island).
    @Published var liveActivityEnabled: Bool = (UserDefaults.standard.object(forKey: "liveActivityEnabled") as? Bool) ?? true {
        didSet {
            guard liveActivityEnabled != oldValue else { return }
            UserDefaults.standard.set(liveActivityEnabled, forKey: "liveActivityEnabled")
            if liveActivityEnabled {
                updateLiveActivityIfNeeded(source: "liveActivityToggleOn")
            } else {
                AgentLiveActivityManager.shared.endActivity()
            }
        }
    }

    @Published var backgroundSpeakEnabled: Bool = UserDefaults.standard.bool(forKey: "backgroundSpeakEnabled") {
        didSet {
            UserDefaults.standard.set(backgroundSpeakEnabled, forKey: "backgroundSpeakEnabled")
            evaluateContinuedProcessing(caller: "backgroundSpeakToggle")
        }
    }

    /// True only when the configuration can actually keep the app alive in the background.
    var enhancedBackgroundEffective: Bool {
        enhancedBackgroundEnabled && backgroundSpeakEnabled
    }

    /// When enabled, posts local notifications when agent tasks start and complete.
    @Published var backgroundNotificationsEnabled: Bool = {
        UserDefaults.standard.object(forKey: "backgroundNotificationsEnabled") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "backgroundNotificationsEnabled")
    }() {
        didSet { UserDefaults.standard.set(backgroundNotificationsEnabled, forKey: "backgroundNotificationsEnabled") }
    }

    /// When enabled, the Live Activity, the Dynamic Island and background task notifications stop surfacing
    /// session content - no session title, tool status/icon or reply summary.
    @Published var liveActivityPrivacyMode: Bool =
        UserDefaults.standard.bool(forKey: "liveActivityPrivacyMode") {
        didSet { UserDefaults.standard.set(liveActivityPrivacyMode, forKey: "liveActivityPrivacyMode") }
    }

    /// Settings › Background: "Prefer Continued Background Processing (iOS 26+)".
    static let continuedPreferredKey = "continuedProcessingPreferred"
    @Published var continuedProcessingPreferred: Bool =
        (UserDefaults.standard.object(forKey: BackgroundKeepAliveManager.continuedPreferredKey) as? Bool) ?? false {
        didSet {
            UserDefaults.standard.set(continuedProcessingPreferred, forKey: Self.continuedPreferredKey)
            logger.info("[BKA][Continued] setting preferred=\(continuedProcessingPreferred)")
            evaluateContinuedProcessing(caller: "settingToggle")
            evaluateLocationUpdates()
            evaluateBackgroundActivitySession()
        }
    }

    // MARK: - Speech Settings

    /// Speech rate (0.0 - 1.0).
    @Published var speechRate: Float = UserDefaults.standard.object(forKey: "speechRate") as? Float ?? AVSpeechUtteranceDefaultSpeechRate {
        didSet { UserDefaults.standard.set(speechRate, forKey: "speechRate") }
    }

    /// Pitch multiplier (0.5 - 2.0).
    @Published var speechPitch: Float = UserDefaults.standard.object(forKey: "speechPitch") as? Float ?? 1.0 {
        didSet { UserDefaults.standard.set(speechPitch, forKey: "speechPitch") }
    }

    /// Volume (0.0 - 1.0).
    @Published var speechVolume: Float = ReadAloudVolume.read(UserDefaults.standard) {
        didSet {
            ReadAloudVolume.write(speechVolume, to: UserDefaults.standard)
            let live = VoiceOutputState.shared
            if live.readAloudVolume != speechVolume { live.readAloudVolume = speechVolume }
        }
    }

    /// Voice identifier for Chinese TTS. nil = system default.
    @Published var speechVoiceZh: String = UserDefaults.standard.string(forKey: "speechVoiceZh") ?? "" {
        didSet { UserDefaults.standard.set(speechVoiceZh, forKey: "speechVoiceZh") }
    }

    /// Voice identifier for English TTS. nil = system default.
    @Published var speechVoiceEn: String = UserDefaults.standard.string(forKey: "speechVoiceEn") ?? "" {
        didSet { UserDefaults.standard.set(speechVoiceEn, forKey: "speechVoiceEn") }
    }

    /// Reset all speech settings to defaults.
    func resetSpeechSettings() {
        speechRate = AVSpeechUtteranceDefaultSpeechRate
        speechPitch = 1.0
        speechVolume = 1.0
        speechVoiceZh = ""
        speechVoiceEn = ""
    }

    /// Build a voice for the given language, respecting user's voice selection.
    func voiceForLanguage(_ lang: String) -> AVSpeechSynthesisVoice? {
        let identifier = lang.hasPrefix("zh") ? speechVoiceZh : speechVoiceEn
        if !identifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: lang)
    }

    @Published var locationAuthStatus: CLAuthorizationStatus = .notDetermined

    /// Timer for periodic Live Activity updates.
    var updateTimer: Timer?
    /// GCD timer for background audio updates.
    var audioUpdateTimer: DispatchSourceTimer?
    /// Mac only: whether Psyche is frontmost (see `observeMacFrontmost`).
    var macAppIsFrontmost = true
    var cancellables = Set<AnyCancellable>()
    /// `lazy`, not a stored `let`: allocating a CLLocationManager opens a connection to locationd, so a
    /// plain stored property would drag that IPC into this singleton's `init()` - i.e.
    lazy var locationManager = CLLocationManager()
    var locationUpdating = false
    var locationTimer: Timer?
    var appIsInBackground = false

    // MARK: - Continued processing (iOS 26+) [T-bka-continued-processing]
    /// The running BGContinuedProcessingTask (iOS 26+), as Any so the stored property needs no
    /// availability.
    var continuedTask: Any?
    /// Identifier of a submitted request whose task has not started yet.
    var continuedPendingId: String?
    var continuedProgressTimer: Timer?
    /// Released when the continued task is completed; the launch handler's thread waits on it, so the
    /// handler does not return while the task runs.
    var continuedHandlerHold: DispatchSemaphore?
    /// Set when this run's continued task could not be submitted or expired: no second request is made for
    /// the rest of the run.
    var continuedUnavailableThisRun = false
    /// The request was skipped only because the app was not in the foreground (the system refuses it
    /// there).
    var continuedAwaitingForeground = false
    /// Whether any session is busy - a "run" for the continued task, which (unlike isActive) does not
    /// depend on Enhanced Background being on.
    var continuedBusy = false
    /// One-shot callbacks for when the continued task ends before the run does (expired, stopped by the
    /// user, or no longer needed).
    var continuedEndCallbacks: [() -> Void] = []
    /// Last progress tick at which the continued task was holding the app in the background.
    var continuedLastBackgroundTick: Date?

    // MARK: - CLBackgroundActivitySession (iOS 17+)
    var bgActivitySession: Any?
    var liveUpdatesTask: Task<Void, Never>?
    var lastLocationLAUpdate: Date = .distantPast

    /// When the app last entered the background (diagnostics only).
    var backgroundEnteredAt: Date?
    static let locationLAMinInterval: TimeInterval = 5.0

    /// Gate for background location keep-alive.
    var backgroundLocationArmed = false
    var backgroundLocationArmTimer: Timer?
    /// How long to wait after backgrounding before arming location keep-alive.
    static let backgroundLocationArmDelay: TimeInterval = 15.0

    /// True between a `willEnterForeground` notification and its deferred (yielded) handler running.
    var pendingForegroundTransition = false

    // MARK: - Silent Audio Keep-Alive
    var audioEngine: AVAudioEngine?
    var silentPlayerNode: AVAudioPlayerNode?
    var silentAudioActive = false

    /// Pending debounced stop of silent audio.
    var pendingSilentAudioStop: DispatchWorkItem?
    /// Debounce window for a foreground-triggered stop while sessions are active.
    static let silentAudioStopDebounce: TimeInterval = 1.5

    /// How many consecutive `setActive(true)` failures the implementation've retried for the current start
    /// attempt.
    var silentAudioActivationRetries = 0
    static let maxActivationRetries = 3
    static let activationRetryDelay: TimeInterval = 0.5

    /// Wall-clock when the current debounced stop was scheduled, for logging the remaining window. nil when
    /// no stop is pending.
    var pendingStopScheduledAt: Date?

    /// One-shot timer holding keep-alive briefly after the last session ends.
    var idleGraceTimer: DispatchSourceTimer?
    /// When the current idle grace was armed, for log/diagnostic elapsed times.
    var idleGraceStartedAt: Date?
    /// How long keep-alive survives after going idle.
    static let idleGracePeriod: TimeInterval = 60.0

    // MARK: - [BKA] Diagnostic snapshot state (read by CrashReporter)

    /// Last `[BKA][...]` action recorded, e.g.
    var lastBKAEvent: String?
    var lastBKAEventAt: Date?
    /// Last lifecycle transition, e.g.
    var lastLifecycle: String?
    var lastLifecycleAt: Date?
    /// Audio-interruption state: "none" / "began" / "ended", with timestamp.
    var lastAudioInterruption: String = "none"
    var lastAudioInterruptionAt: Date?

    /// True if the keep-alive engine is genuinely running right now.
    var silentAudioIsPlaying: Bool { audioEngine?.isRunning ?? false }
    /// True if the shared audio session currently holds an active route.
    var audioSessionIsActive: Bool { silentAudioActive }
    /// True if a debounced stop is queued.
    var stopDebouncePending: Bool { pendingSilentAudioStop != nil }

    /// Record the most recent BKA action for the crash snapshot + log it.
    func recordBKAEvent(_ event: String) {
        lastBKAEvent = event
        lastBKAEventAt = Date()
    }

    /// Human-readable debounce-timer state for the lifecycle snapshot line.
    func debounceTimerDescription() -> String {
        guard pendingSilentAudioStop != nil else { return "nil" }
        guard let scheduledAt = pendingStopScheduledAt else { return "pending" }
        let left = Self.silentAudioStopDebounce - Date().timeIntervalSince(scheduledAt)
        return left > 0 ? "pending(\(String(format: "%.1f", left))s left)" : "pending(firing)"
    }

    /// One structured snapshot line covering every signal that decides whether the process survives in the
    /// background.
    func logLifecycleSnapshot(_ transition: String) {
        lastLifecycle = transition
        lastLifecycleAt = Date()
        let sessions = SessionActivityTracker.shared.busySessions.count
        let shellRunning = ShellCommandRingBuffer.hasRunningCommand
        let bgTask = isActive
        let remaining = UIApplication.shared.backgroundTimeRemaining
        let remainingStr = remaining > 99999 ? "unlimited" : String(format: "%.0fs", remaining)
        logger.info("[BKA][Lifecycle] → \(transition) | isActive=\(self.isActive) bg=\(self.appIsInBackground) sessions=\(sessions) shellRunning=\(shellRunning) bgTask=\(bgTask) bgTaskRemaining=\(remainingStr) silentAudioPlaying=\(self.silentAudioIsPlaying) suspendCount=\(self.silentAudioSuspendCount) bgSpeak=\(self.backgroundSpeakEnabled) stopDebounceTimer=\(self.debounceTimerDescription())")
    }

    /// When > 0, silent audio is suspended so media playback gets full volume.
    var silentAudioSuspendCount = 0

    /// Temporarily suspend silent audio for media playback (full volume).
    func suspendSilentAudioForMedia(caller: String = #function) {
        let before = silentAudioSuspendCount
        silentAudioSuspendCount += 1
        logger.info("[BackgroundKeepAlive] suspendSilentAudioForMedia: count \(before) → \(self.silentAudioSuspendCount) caller=\(caller)")
        if silentAudioSuspendCount == 1 && silentAudioActive {
            stopSilentAudio()
        }
    }

    /// Resume silent audio after media playback ends.
    func resumeSilentAudioForMedia(caller: String = #function) {
        let before = silentAudioSuspendCount
        silentAudioSuspendCount = max(0, silentAudioSuspendCount - 1)
        logger.info("[BackgroundKeepAlive] resumeSilentAudioForMedia: count \(before) → \(self.silentAudioSuspendCount) caller=\(caller)")
        if silentAudioSuspendCount == 0 {
            evaluateSilentAudio(caller: "resumeMedia")
        }
    }

    private override init() {
        super.init()
    }

    var didSetup = false

    /// Wire up the CLLocationManager.
    func configureLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager.pausesLocationUpdatesAutomatically = false
        locationAuthStatus = locationManager.authorizationStatus
    }

    /// Read the current authorization status on demand, for UI that displays it without having necessarily
    /// gone through `setup()` first.
    func refreshLocationAuthStatus() {
        locationAuthStatus = locationManager.authorizationStatus
    }
}
