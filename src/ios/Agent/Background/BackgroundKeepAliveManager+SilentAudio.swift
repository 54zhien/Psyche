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

@MainActor
extension BackgroundKeepAliveManager {
    // MARK: - Silent Audio Keep-Alive

    func evaluateSilentAudio(caller: String = #function) {
        // Self-heal a leaked suspendCount. suspend/resume should pair, but
        // task cancellation, network timeouts mid-playback, etc. occasionally
        // skip the resume call. If keepalive should be active and silent
        // audio is NOT running yet the count is stuck > 2, treat it as leaked
        // and reset so we can re-engage keepalive.
        if isActive && appIsInBackground && backgroundSpeakEnabled
            && !silentAudioActive && silentAudioSuspendCount > 2 {
            logger.warning("[BackgroundKeepAlive] silentAudioSuspendCount=\(self.silentAudioSuspendCount) looks leaked — resetting to 0")
            silentAudioSuspendCount = 0
        }

        let shouldPlay = isActive && backgroundSpeakEnabled && appIsInBackground && silentAudioSuspendCount == 0
        let sessions = SessionActivityTracker.shared.busySessions.count
        let reason: String = {
            if !isActive { return "isActive=false" }
            if !backgroundSpeakEnabled { return "bgSpeak=false" }
            if !appIsInBackground { return "bg=false" }
            if silentAudioSuspendCount > 0 { return "suspended=\(silentAudioSuspendCount)" }
            return "ok"
        }()
        // [BKA][Evaluate] decision chain — caller, all inputs, and the resolved
        // PLAY / STOP / NOOP decision so the crash-time timeline shows exactly
        // who triggered each evaluation and why it stopped or started audio.
        let decision: String = {
            if shouldPlay { return silentAudioActive ? "NOOP(already playing)" : "PLAY" }
            return silentAudioActive ? "STOP" : "NOOP(already stopped)"
        }()
        logger.info("[BKA][Evaluate] caller=\(caller) isActive=\(self.isActive) bgSpeak=\(self.backgroundSpeakEnabled) bg=\(self.appIsInBackground) sessions=\(sessions) suspended=\(self.silentAudioSuspendCount) playing=\(self.silentAudioActive) stopDebounce=\(self.stopDebouncePending ? "pending" : "nil") → decision=\(decision) reason=\(reason)")

        if shouldPlay {
            // [T-bg-idle-grace-cancel] Work is back (or never left): any idle
            // grace armed while the tracked set was briefly empty is moot.
            //
            // This used to live in a trailing `else if shouldPlay` branch that
            // could never run — the two branches below cover every shouldPlay
            // case first. The grace armed at a sub agent → parent handoff (the
            // child leaves the tracked set, the parent joins it milliseconds
            // later) therefore survived with the parent running, expired 60 s
            // later and stopped the keep-alive; iOS then terminated the app
            // mid-task with no crash report. Field log 2026-09-26: four
            // terminations, each `IdleGrace expired … sessions=1` followed by
            // `remaining: 0.0s`. Cancelled here, ahead of both branches.
            cancelIdleGrace(reason: "work resumed (shouldPlay)")
        }
        if shouldPlay && !silentAudioActive {
            // A fresh background signal (or any condition that re-enables play)
            // cancels any debounced stop in flight — the transient foreground
            // blip is over and we want to keep the audio running.
            cancelPendingSilentAudioStop(reason: "shouldPlay=true")
            startSilentAudio()
        } else if shouldPlay && silentAudioActive {
            // Already playing AND should keep playing — a transient foreground
            // blip that flipped back before its debounce fired. Make sure no
            // stale stop is still queued.
            cancelPendingSilentAudioStop(reason: "still shouldPlay")
        } else if !shouldPlay && silentAudioActive {
            // [T-ios-bg-idle-grace] Split the single "should stop" branch by WHY.
            // Only the pure-idle transition (isActive went false while every other
            // condition still says "keep playing") gets the 60s grace window.
            // Everything else — Background Speak switched off, an explicit media
            // suspend, a genuine foreground return — is an explicit intent to
            // stop and must take effect immediately, so those fall through to the
            // pre-existing path unchanged (which includes the 1.5s transient-
            // foreground debounce; the two windows never overlap because this
            // branch requires appIsInBackground && backgroundSpeakEnabled).
            let idleOnly = !isActive
                && backgroundSpeakEnabled
                && appIsInBackground
                && silentAudioSuspendCount == 0
            if idleOnly {
                beginIdleGraceIfNeeded()
            } else {
                // An explicit stop supersedes a grace window already in flight.
                cancelIdleGrace(reason: "explicit stop (\(reason))")
                requestStopSilentAudio(transientForeground: !appIsInBackground)
            }
        }
    }

    // MARK: - [T-ios-bg-idle-grace] Idle grace period

    /// Arm the one-shot idle grace timer, unless one is already pending.
    ///
    /// Purely time-driven: it consults no "is something still running" signal.
    /// It buys a fixed, bounded window of background battery in exchange for
    /// tolerating a state-sync hiccup around the moment the last session ends.
    ///
    /// Leak safety — this timer is cleared in EVERY one of these paths:
    ///   1. its own handler, which always nils it before doing anything else;
    ///   2. `cancelIdleGrace` from `evaluateSilentAudio` when work returns
    ///      (`shouldPlay`) or when an explicit stop reason appears;
    ///   3. `stopSilentAudio` — catches direct callers (media suspend,
    ///      interruption teardown) that bypass `evaluateSilentAudio` entirely;
    ///   4. `startSilentAudio` — a restart must never leave a stale stop queued;
    ///   5. `prepareForTermination`.
    /// Non-repeating by construction (`.now() + interval`, no `repeating:`), so
    /// even a missed cleanup can only ever fire once.
    func beginIdleGraceIfNeeded() {
        // Idempotent: never let repeated evaluations stack timers or slide the
        // deadline forward, which is what would turn this into "keep-alive that
        // never stops".
        guard idleGraceTimer == nil else {
            let waited = idleGraceStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            logger.info("[BKA][IdleGrace] already pending (\(String(format: "%.1f", waited))s elapsed) — not re-arming")
            return
        }
        logger.info("[BKA][IdleGrace] idle — holding keep-alive for \(Int(Self.idleGracePeriod))s before stopping")
        recordBKAEvent("IdleGrace(start,\(Int(Self.idleGracePeriod))s)")
        idleGraceStartedAt = Date()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.idleGracePeriod)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // Clear state FIRST so every path below leaves no residue, and so a
            // stop triggered from here can't re-enter this handler.
            self.idleGraceTimer?.cancel()
            self.idleGraceTimer = nil
            self.idleGraceStartedAt = nil
            // Unconditional stop. Re-checking "is it still idle" here would
            // reintroduce a branch that can expire WITHOUT stopping, which is
            // exactly the failure mode this design forbids. It is safe to be
            // unconditional: any path that made keep-alive wanted again
            // (evaluateSilentAudio -> shouldPlay, startSilentAudio) has already
            // cancelled this timer, so reaching here means nothing re-armed it.
            logger.info("[BKA][IdleGrace] expired — stopping keep-alive now")
            self.stopSilentAudio(reason: "idle_grace_expired(\(Int(Self.idleGracePeriod))s)")
        }
        idleGraceTimer = timer
        timer.resume()
    }

    /// Cancel a pending idle grace. Safe to call unconditionally; a no-op when
    /// nothing is armed.
    func cancelIdleGrace(reason: String) {
        guard let timer = idleGraceTimer else { return }
        timer.cancel()
        idleGraceTimer = nil
        let waited = idleGraceStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        idleGraceStartedAt = nil
        logger.info("[BKA][IdleGrace] cancelled after \(String(format: "%.1f", waited))s — \(reason)")
        recordBKAEvent("IdleGrace(cancel,\(reason))")
    }

    /// [T-bg-keepalive-debounce] Decide whether to stop silent audio now or
    /// after a debounce window. A stop caused purely by a `foreground` signal
    /// (`transientForeground == true`) while sessions are still active is the
    /// dangerous case: it may be the brief blip of an app switch (call ending,
    /// app-switcher peek, Dynamic Island tap, Siri/Control Center) that is about
    /// to background again. We delay it so a `background` signal arriving within
    /// the window can cancel it. Every other reason (no active sessions, media
    /// suspend, Background Speak turned off) is a genuine intent to stop, so we
    /// stop immediately.
    func requestStopSilentAudio(transientForeground: Bool) {
        let sessionCount = SessionActivityTracker.shared.busySessions.count
        let shouldDebounce = transientForeground && sessionCount > 0
        guard shouldDebounce else {
            cancelPendingSilentAudioStop(reason: "immediate stop")
            recordBKAEvent("Stop(reason=\(transientForeground ? "foreground,sessions=0" : "non-foreground"))")
            stopSilentAudio(reason: transientForeground ? "foreground_sessions0" : "evaluate")
            return
        }
        // Already have a pending stop — let it ride (don't reset the timer, so a
        // burst of foreground passes can't indefinitely postpone the real stop).
        if pendingSilentAudioStop != nil {
            logger.info("[BKA][Debounce] already scheduled — keeping existing timer (sessions=\(sessionCount))")
            return
        }
        logger.info("[BKA][Debounce] scheduled stop in \(Self.silentAudioStopDebounce)s — sessions=\(sessionCount) caller=foregroundSignal")
        recordBKAEvent("Stop(reason=foreground,debounce=pending)")
        let scheduledAt = Date()
        pendingStopScheduledAt = scheduledAt
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSilentAudioStop = nil
            self.pendingStopScheduledAt = nil
            let nowSessions = SessionActivityTracker.shared.busySessions.count
            // Re-check the world at fire time: if we went back to background (or
            // any other reason now keeps it playing), do NOT stop.
            let stillForeground = !self.appIsInBackground
            let stillActive = self.isActive && self.backgroundSpeakEnabled
                && self.silentAudioSuspendCount == 0
            if stillForeground || !stillActive {
                logger.info("[BKA][Debounce] fired — proceeding to stop (sessions=\(nowSessions), foreground=\(stillForeground))")
                self.stopSilentAudio(reason: "debounce_expired(\(Self.silentAudioStopDebounce)s)")
            } else {
                logger.info("[BKA][Debounce] fired — skipping stop, app re-backgrounded (sessions=\(nowSessions)) — KEEPING silent audio")
                self.recordBKAEvent("Stop skipped (re-backgrounded)")
            }
        }
        pendingSilentAudioStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.silentAudioStopDebounce, execute: work)
    }

    /// Cancel any in-flight debounced stop of silent audio.
    func cancelPendingSilentAudioStop(reason: String) {
        guard let pending = pendingSilentAudioStop else { return }
        pending.cancel()
        pendingSilentAudioStop = nil
        let elapsed = pendingStopScheduledAt.map { Date().timeIntervalSince($0) }
        pendingStopScheduledAt = nil
        let elapsedStr = elapsed.map { String(format: "elapsed=%.1fs", $0) } ?? ""
        logger.info("[BKA][Debounce] cancelled — \(reason) \(elapsedStr)")
        recordBKAEvent("Debounce cancelled (\(reason))")
    }

    func startSilentAudio(reason: String = "evaluate") {
        guard !silentAudioActive else { return }
        // Starting up means we definitely don't want any queued stop to fire.
        cancelPendingSilentAudioStop(reason: "startSilentAudio")
        cancelIdleGrace(reason: "startSilentAudio")
        let attempt = silentAudioActivationRetries + 1
        let sessions = SessionActivityTracker.shared.busySessions.count
        logger.info("[BKA][Start] reason=\(reason) sessions=\(sessions) attempt=\(attempt)/\(Self.maxActivationRetries)")
        recordBKAEvent("Start(reason=\(reason),attempt=\(attempt))")

        // [T-bg-keepalive-debounce] Activate the session, retrying on failure.
        // After a stopSilentAudio() the session was deactivated with
        // notifyOthersOnDeactivation; the system may briefly reject a
        // re-activation while another app is still re-acquiring focus, or while
        // a call/media session is releasing. A single sync attempt here closes
        // the common case; on failure we schedule an async retry (0.5s apart,
        // up to 3 total attempts) by re-invoking startSilentAudio, so we never
        // block the main thread yet still recover from the transient rejection.
        // The session category/active is owned by AudioSessionCoordinator. Declare
        // the keep-alive intent (lowest priority) — the coordinator applies the
        // .mixWithOthers profile ONLY when nothing higher (reply TTS / media /
        // capture) is active, so the silent track no longer clobbers TTS's profile.
        // The silent AVAudioEngine below plays regardless to keep the process alive.
        MainActor.assumeIsolated {
            AudioSessionCoordinator.shared.begin(.backgroundKeepAlive)
        }
        logger.info("[BKA][Start] begin(.backgroundKeepAlive) — acquiring engine")

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)

        // Create a silent audio buffer (1 second of silence, looping)
        let sampleRate: Double = 44100
        let frameCount = AVAudioFrameCount(sampleRate) // 1 second
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            logger.error("[BackgroundKeepAlive] Failed to create silent audio buffer")
            MainActor.assumeIsolated {
                AudioSessionCoordinator.shared.end(.backgroundKeepAlive)
            }
            return
        }
        buffer.frameLength = frameCount
        // Buffer is already zero-filled (silent)

        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.001

        do {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            audioEngine = engine
            silentPlayerNode = player
            silentAudioActive = true
            silentAudioActivationRetries = 0
            startAudioUpdateTimer()
            logger.info("[BKA][Start] engine running — silent audio keep-alive ACTIVE")
        } catch {
            logger.error("[BKA][Start] engine.start() FAILED: \(error.localizedDescription)")
            MainActor.assumeIsolated {
                AudioSessionCoordinator.shared.end(.backgroundKeepAlive)
            }
            scheduleSilentAudioActivationRetry()
        }
    }

    /// [T-bg-keepalive-debounce] Schedule a delayed re-attempt of
    /// `startSilentAudio` after a `setActive(true)` rejection, up to
    /// `maxActivationRetries` total attempts. At fire time we re-check that
    /// keep-alive is still wanted (background + active + not suspended) so we
    /// don't fight a state that has since changed.
    func scheduleSilentAudioActivationRetry() {
        silentAudioActivationRetries += 1
        guard silentAudioActivationRetries < Self.maxActivationRetries else {
            logger.error("[BKA][Start] exhausted \(Self.maxActivationRetries) activation attempts — giving up")
            recordBKAEvent("Start FAILED (exhausted retries)")
            silentAudioActivationRetries = 0
            return
        }
        let attempt = silentAudioActivationRetries
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.activationRetryDelay) { [weak self] in
            guard let self else { return }
            let stillWanted = self.isActive && self.backgroundSpeakEnabled
                && self.appIsInBackground && self.silentAudioSuspendCount == 0
                && !self.silentAudioActive
            guard stillWanted else {
                logger.info("[BKA][Start] activation retry #\(attempt) skipped — keep-alive no longer wanted")
                self.silentAudioActivationRetries = 0
                return
            }
            logger.info("[BKA][Start] activation retry #\(attempt) — re-attempting")
            self.startSilentAudio(reason: "activationRetry#\(attempt)")
        }
    }

    /// Called by SpeechFinishedDelegate when TTS completes, to restart silent audio if needed.
    func evaluateSilentAudioFromDelegate() {
        evaluateSilentAudio(caller: "ttsFinished")
    }

    /// [T-shortcuts-eager-keepalive] Eager keep-alive hook for AppIntent entry
    /// points (Shortcuts automations). Call this synchronously at the top of an
    /// Intent's `perform()` BEFORE any `await` that would let iOS suspend the
    /// AppIntent-woken process. It:
    ///   1) records the (already-known) session id in the tracker so the
    ///      Combine publisher fires and `reevaluate` flips `isActive` to true,
    ///   2) immediately re-evaluates silent audio so the AVAudioEngine
    ///      spins up while the process still has wall-clock time.
    ///
    /// STRICTLY gated on `enhancedBackgroundEffective` (the user's
    /// enhancedBackgroundEnabled AND backgroundSpeakEnabled toggles both being
    /// on). If the user hasn't opted into background keep-alive, this is a
    /// no-op — we do NOT silently start background audio playback behind their
    /// back. Returns `(armed, skipReason)` — a non-nil `skipReason` accompanies
    /// `armed=false` so callers can log/persist WHY we skipped without having
    /// to reconstruct the gating logic.
    @MainActor
    @discardableResult
    func armEagerlyForShortcut(sessionId: String, caller: String) -> (armed: Bool, skipReason: String?) {
        let enhancedOn = enhancedBackgroundEnabled
        let bgSpeakOn = backgroundSpeakEnabled
        if !enhancedOn || !bgSpeakOn {
            let reason: String
            if !enhancedOn && !bgSpeakOn {
                reason = "enhancedBackgroundEnabled=false;backgroundSpeakEnabled=false"
            } else if !enhancedOn {
                reason = "enhancedBackgroundEnabled=false"
            } else {
                reason = "backgroundSpeakEnabled=false"
            }
            logger.info("[ShortcutDiag] eagerKeepAlive caller=\(caller) decision=SKIPPED reason=\(reason)")
            return (false, reason)
        }
        logger.info("[ShortcutDiag] eagerKeepAlive caller=\(caller) decision=STARTED session=\(sessionId.prefix(8))")
        SessionActivityTracker.shared.setActive(sessionId, source: "\(caller).eager")
        evaluateSilentAudio(caller: "\(caller).eager")
        return (true, nil)
    }

    func stopSilentAudio(reason: String = "direct") {
        // A direct stop supersedes any debounced one and aborts pending retries.
        cancelPendingSilentAudioStop(reason: "stopSilentAudio called")
        // [T-ios-bg-idle-grace] Also clear a pending idle grace. Required, not
        // belt-and-braces: stopSilentAudio has direct callers (media suspend,
        // interruption teardown) that never go through evaluateSilentAudio, and
        // the grace timer's own handler calls in here — clearing it first there
        // makes this a no-op rather than re-entrancy.
        cancelIdleGrace(reason: "stopSilentAudio called")
        silentAudioActivationRetries = 0
        guard silentAudioActive else { return }
        let sessions = SessionActivityTracker.shared.busySessions.count
        logger.info("[BKA][Stop] reason=\(reason) sessions=\(sessions)")
        recordBKAEvent("Stop(reason=\(reason))")
        stopAudioUpdateTimer()
        silentPlayerNode?.stop()
        audioEngine?.stop()
        silentPlayerNode = nil
        audioEngine = nil
        silentAudioActive = false
        // End the keep-alive intent — the coordinator re-applies the next-highest
        // intent's profile (reply TTS / capture) or deactivates the session,
        // letting other apps resume. (No direct setActive here anymore.)
        MainActor.assumeIsolated {
            AudioSessionCoordinator.shared.end(.backgroundKeepAlive)
        }
        logger.info("[BKA][Stop] engine.stop() + end(.backgroundKeepAlive)")
    }

}
