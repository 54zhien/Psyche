import Foundation
import AVFoundation
import UIKit

// MARK: - AudioSessionCoordinator

@MainActor
final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    private init() { registerInterruptionObserver() }

    enum Intent: Int {
        case backgroundKeepAlive = 0
        case replyTTS = 1
        case mediaAttachment = 2
        case capture = 3
    }

    private let logger = AppLogger(category: "AudioSession")
    private var active: Set<Intent> = []

    /// True while the mic is capturing - reply TTS is suppressed in this state.
    var isCapturing: Bool { active.contains(.capture) }

    // MARK: - Public API

    /// Posted when a media attachment preempts reply TTS - the active chat VM stops its System
    /// AVSpeechSynthesizer in response (cloud TTS is stopped directly).
    static let replyTTSPreemptedNotification = Notification.Name("AudioSession.replyTTSPreempted")

    /// Declare that `intent` now needs the audio session.
    func begin(_ intent: Intent) {
        beginInternal(intent)
    }

    /// `begin` + bounded wait for the profile to actually be applied.
    @discardableResult
    func beginAndWait(_ intent: Intent, timeout: TimeInterval = 1.0) -> Bool {
        beginInternal(intent)
        guard Self.pendingLock.withLock({ Self.pendingApplies }) > 0 else { return true }
        let sem = DispatchSemaphore(value: 0)
        Self.sessionQueue.async { sem.signal() }
        let hit = sem.wait(timeout: .now() + timeout) == .success
        if !hit {
            logger.error("[AudioSession] beginAndWait(\(intent)) timed out after \(timeout)s — proceeding")
        }
        return hit
    }

    private func beginInternal(_ intent: Intent) {
        if intent == .mediaAttachment, active.contains(.replyTTS) {
            VoiceOutputPlayer.shared.stopAll()
            NotificationCenter.default.post(name: Self.replyTTSPreemptedNotification, object: nil)
        }
        let was = highest
        active.insert(intent)
        if highest != was || !sessionActive {
            apply(reason: "begin(\(intent))")
        }
    }

    /// Declare that `intent` no longer needs the session.
    func end(_ intent: Intent) {
        guard active.contains(intent) else { return }
        active.remove(intent)
        apply(reason: "end(\(intent))")
    }

    /// Re-assert the correct session on foreground return (the stale-category fix) and stop the background
    /// keep-alive track (not needed in foreground).
    func reassertForForeground() {
        active.remove(.backgroundKeepAlive)
        apply(reason: "foreground")
    }

    // MARK: - Core (the ONLY setCategory/setActive site)

    private var sessionActive = false

    /// Error from the most recent `apply()`, or nil if it succeeded.
    nonisolated private static let lastApplyLock = NSLock()
    nonisolated(unsafe) private static var _lastApplyError: Error?

    /// The most recent activation failure, or nil if the last apply succeeded.
    nonisolated static var lastApplyError: Error? {
        lastApplyLock.withLock { _lastApplyError }
    }

    private var highest: Intent? { active.max(by: { $0.rawValue < $1.rawValue }) }

    private func profile(for intent: Intent) -> (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions) {
        switch intent {
        case .capture:
            return (.record, .measurement, [])
        case .mediaAttachment:
            return (.playback, .default, [.duckOthers])
        case .replyTTS:
            return (.playback, .spokenAudio, [.duckOthers])
        case .backgroundKeepAlive:
            return (.playback, .default, [.mixWithOthers])
        }
    }

    /// Serial queue that owns every blocking AVAudioSession mutation.
    private static let sessionQueue = DispatchQueue(label: "com.psyche.audiosession.apply")

    /// Number of profile switches enqueued on `sessionQueue` but not yet applied.
    nonisolated(unsafe) private static var pendingApplies = 0
    nonisolated private static let pendingLock = NSLock()

    private func apply(reason: String) {
        guard let top = highest else {
            if sessionActive {
                sessionActive = false
                logger.info("[AudioSession] \(reason) → idle, deactivating (async)")
                Self.sessionQueue.async {
                    try? AVAudioSession.sharedInstance()
                        .setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
            return
        }
        let (cat, mode, opts) = profile(for: top)
        let session = AVAudioSession.sharedInstance()
        let needsReconfig = session.category != cat
            || session.mode != mode
            || session.categoryOptions != opts
        let needsActivate = !sessionActive || needsReconfig
        guard needsReconfig || needsActivate else { return }
        if needsActivate { sessionActive = true }

        let log = logger
        Self.pendingLock.withLock { Self.pendingApplies += 1 }
        let t0 = CFAbsoluteTimeGetCurrent()
        Self.sessionQueue.async {
            Self.lastApplyLock.withLock { Self._lastApplyError = nil }
            do {
                if needsReconfig {
                    try session.setCategory(cat, mode: mode, options: opts)
                }
                if needsActivate {
                    try session.setActive(true)
                }
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                log.info("[VoiceInputDebug][AudioSession] \(reason) → \(top) (\(cat.rawValue)/\(mode.rawValue)) applied in \(String(format: "%.0f", ms))ms")
            } catch {
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                log.error("[VoiceInputDebug][AudioSession] \(reason) apply FAILED after \(String(format: "%.0f", ms))ms: \(error.localizedDescription)")
                Self.lastApplyLock.withLock { Self._lastApplyError = error }
                Task { @MainActor in self.sessionActive = false }
            }
            Self.pendingLock.withLock { Self.pendingApplies -= 1 }
        }
    }

    // MARK: - Unified interruption handling (replaces per-subsystem observers)

    /// Set by subsystems so the coordinator can resume them after an interruption.
    var onInterruptionEnded: (() -> Void)?

    /// True while TTS was paused by us because external audio took priority (interruption or
    /// secondary-audio-silence hint).
    private var pausedByExternalAudio = false

    private func registerInterruptionObserver() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSilenceSecondaryAudioHint(_:)),
            name: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification, object: nil)
    }

    @objc private func handleRouteChange(_ note: Notification) {
        let shouldSilence = AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
        if shouldSilence {
            pauseTTSForExternalAudio(reason: "route-change(secondary-silence)")
        } else {
            resumeTTSAfterExternalAudio(reason: "route-change(secondary-clear)")
        }
    }

    /// Pause reply TTS because external audio (interruption / recording in another app) needs to dominate.
    private func pauseTTSForExternalAudio(reason: String) {
        guard !pausedByExternalAudio else { return }
        pausedByExternalAudio = true
        VoiceOutputPlayer.shared.pause()
        VoiceOutputState.shared.reflectExternalPause(true)
        logger.info("[AudioSession] \(reason) → TTS paused (external audio)")
    }

    /// Resume reply TTS if (and only if) WE paused it for external audio.
    private func resumeTTSAfterExternalAudio(reason: String) {
        guard pausedByExternalAudio else { return }
        pausedByExternalAudio = false
        VoiceOutputPlayer.shared.resume()
        VoiceOutputState.shared.reflectExternalPause(false)
        logger.info("[AudioSession] \(reason) → TTS resumed")
    }

    /// Forget an external-audio pause because the user has explicitly asked for playback (read-aloud menu,
    /// resume button).
    @discardableResult
    func clearExternalPauseLatch(reason: String) -> Bool {
        guard pausedByExternalAudio else { return false }
        pausedByExternalAudio = false
        logger.info("[AudioSession] \(reason) → external-audio pause overridden by user")
        return true
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            logger.info("[AudioSession] interruption began")
            sessionActive = false
            pauseTTSForExternalAudio(reason: "interruption-began")
        case .ended:
            logger.info("[AudioSession] interruption ended → re-asserting")
            apply(reason: "interruption-ended")
            resumeTTSAfterExternalAudio(reason: "interruption-ended")
            onInterruptionEnded?()
        @unknown default:
            break
        }
    }

    @objc private func handleSilenceSecondaryAudioHint(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
              let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: raw) else { return }
        switch type {
        case .begin:
            logger.info("[AudioSession] silence-secondary-audio hint BEGIN")
            pauseTTSForExternalAudio(reason: "secondary-audio-hint")
        case .end:
            logger.info("[AudioSession] silence-secondary-audio hint END")
            resumeTTSAfterExternalAudio(reason: "secondary-audio-hint-end")
        @unknown default:
            break
        }
    }
}
