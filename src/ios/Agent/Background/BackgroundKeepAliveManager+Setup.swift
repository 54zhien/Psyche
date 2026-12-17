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
    func setup() {
        guard !didSetup else { return }
        didSetup = true
        configureLocationManager()
        logger.info("[BackgroundKeepAlive] Setup: enabled=\(self.enhancedBackgroundEnabled), locationTracking=\(self.locationTrackingEnabled)")

        if #available(iOS 17.0, *), !Self.debugAutoRetractDisabled {
            let probe = CLBackgroundActivitySession()
            probe.invalidate()
            logger.info("[BKA] unconditional orphan-session retract on setup")
        }

        // [T-ios-bgactivitysession-leak] A CLBackgroundActivitySession outlives
        // app termination by design: if the previous process was force-killed
        // without invalidating it, iOS keeps the system location indicator
        // pinned to the Dynamic Island and relaunches us when the user taps it.
        // On cold start, before deciding whether keep-alive should run, clear
        // any orphaned session + stale Live Activity so a leaked session from a
        // prior run doesn't keep the indicator (and a dead Live Activity) up.
        retractOrphanedLocationSession(caller: "setup")
        AgentLiveActivityManager.shared.cleanupStaleActivities(source: "BKA.setup")

        evaluateBackgroundActivitySession()

        // [T-ish-bg-cpu-governor] Background LAUNCH coverage: a process
        // relaunched directly into the background (RunningBoard after-life,
        // push/location wake) never receives didEnterBackgroundNotification,
        // so the governor sink below would leave background CPU unguarded —
        // exactly the state a post-kill relaunch resumes into. Arm it here
        // when setup finds the app already backgrounded (begin is idempotent;
        // a later real didEnterBackground is a no-op).
        if UIApplication.shared.applicationState == .background {
            appIsInBackground = true
            ISHKernel.shared.beginBackgroundCPUGovernor()
            logger.info("[BKA] launched in background — iSH CPU governor armed at setup")
        }

        // Observe app lifecycle
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // [T-ios-scenephase-active-sigkill] Cancel any in-flight
                // foreground transition: a bg→fg→bg blip must not let the
                // deferred willEnterForeground handler flip appIsInBackground.
                self.pendingForegroundTransition = false
                self.appIsInBackground = true
                self.backgroundEnteredAt = Date()
                // [T-ish-bg-cpu-governor] Closed-loop governor replaces the
                // old fixed 80% duty cycle (which sat exactly on the iOS
                // background kill line and still measured 91% — see
                // docs/internal/ish-bg-cpu-governor-design.md).
                ISHKernel.shared.beginBackgroundCPUGovernor()
                logger.info("[BKA] iSH background CPU governor STARTED")
                self.logLifecycleSnapshot("Background")
                // [T-ios-bg-location-arm-delay] Don't start location keep-alive
                // immediately on backgrounding — arm it after a delay so a brief
                // bg blip never spins up location. evaluateLocationUpdates() runs
                // inside scheduleBackgroundLocationArming() once disarmed → armed.
                self.scheduleBackgroundLocationArming()
                self.evaluateSilentAudio(caller: "didEnterBackground")
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.pendingForegroundTransition = true
                // [T-ios-scenephase-active-sigkill] Defer @Published mutations
                // off the synchronous foreground-notification delivery. Flipping
                // appIsInBackground + evaluateSilentAudio triggers objectWillChange
                // on BackgroundKeepAliveManager, which invalidates any SwiftUI view
                // observing it — during the same tick as the foreground view-graph
                // transition. Yielding first avoids the overlap.
                Task { @MainActor in
                    await Task.yield()
                    // Guard against rapid bg→fg→bg cycling: if didEnterBackground
                    // fired between the notification and this yield it cleared the
                    // flag, so don't flip appIsInBackground. Uses a self-maintained
                    // flag rather than applicationState because `.inactive` is
                    // ambiguous (can mean "entering foreground" OR "entering
                    // background") and would let a backgrounding blip slip through.
                    guard self.pendingForegroundTransition else { return }
                    self.pendingForegroundTransition = false
                    self.appIsInBackground = false
                    ISHKernel.shared.endBackgroundCPUGovernor()
                    logger.info("[BKA] iSH background CPU governor STOPPED (foreground)")
                    self.logLifecycleSnapshot("Foreground")
                    // [T-ios-bg-location-arm-delay] Unified location-state
                    // cleanup on every foreground return — disarms, tears down
                    // our own session/timer, and retracts any orphaned session
                    // left pinned in the Dynamic Island (force-kill / crash).
                    self.cleanupLocationStateOnForeground()
                    self.evaluateSilentAudio(caller: "willEnterForeground")
                }
            }
            .store(in: &cancellables)

        // [BKA] willResignActive / didBecomeActive don't change appIsInBackground
        // (that's driven by did-enter-background / will-enter-foreground), but
        // they bracket the transient blip that the debounce defends against, so
        // we snapshot them too for the crash-time timeline.
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.logLifecycleSnapshot("Inactive") }
            .store(in: &cancellables)

        // [T-bka-la-after-task] Synchronous (no receive(on:)): still foreground
        // here, which a Live Activity request needs.
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, Self.laRestartAfterTask == "resignActive", self.continuedTask != nil else { return }
                    AgentLiveActivityManager.shared.restartForIslandPriority(reason: "willResignActive")
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.logLifecycleSnapshot("Active")
                self?.retractOrphanedLocationSession(caller: "didBecomeActive")
                // [T-bka-continued-retry-foreground]
                if self?.continuedAwaitingForeground == true {
                    self?.evaluateContinuedProcessing(caller: "didBecomeActive")
                }
            }
            .store(in: &cancellables)

        // Re-evaluate keep-alive whenever the active conversations or the
        // toggle change.
        //
        // [T-scheduled-active-session] Keep-alive reads the tracker's ACTIVE
        // conversations (`busySessions`), not just the running loops: a chat
        // waiting on its own scheduled follow-up, or on sub agents, is still
        // working, and ScheduledJobRunner fires from an in-process Task/sleep
        // that a suspended app never wakes. This replaces the former
        // job-registry special case ([T-scheduled-bka-keepalive]); keep-alive
        // itself knows nothing about jobs.
        Publishers.CombineLatest(
            SessionActivityTracker.shared.$busySessions,
            $enhancedBackgroundEnabled
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] sessions, enabled in
            guard let self else { return }
            self.reevaluate(sessions: sessions, enabled: enabled)
        }
        .store(in: &cancellables)

        // App-icon badge: running-task count (gated by
        // `backgroundNotificationsEnabled`, the same toggle that controls
        // task-completion banners) plus unseen notifications. Coming back
        // clears the unseen part: `PsycheApp.handleScenePhaseChange` on
        // iPhone/iPad, the Mac frontmost observer on a Mac.
        Publishers.CombineLatest(
            SessionActivityTracker.shared.$busySessions,
            $backgroundNotificationsEnabled
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] sessions, enabled in
            self?.refreshActiveTaskBadge(sessions: sessions, enabled: enabled)
        }
        .store(in: &cancellables)
        observeMacFrontmost()

        // Re-evaluate location when location toggle changes
        $locationTrackingEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.evaluateLocationUpdates()
            }
            .store(in: &cancellables)

        // Re-evaluate silent audio when background speak toggle changes
        $backgroundSpeakEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.evaluateSilentAudio(caller: "bgSpeakToggle")
            }
            .store(in: &cancellables)

        // [T-ios-live-activity-audio-toggle] Drive the Live Activity from the
        // read-aloud (TTS) engine state, NOT the chat audio-attachment player.
        // `VoiceOutputState.shared` mirrors both TTS engines: isReadingAloud ==
        // a reply is being read (starts/attaches the Live Activity, shows the
        // toggle), speechPaused flips the control icon, and reading-ends tears an
        // audio-only activity down. `removeDuplicates` avoids redundant pushes.
        // (Root-cause fix for b0f3f884: GlobalAudioPlayer.isPlaying/isLoaded
        // never change during read-aloud, so the toggle never appeared.)
        Publishers.CombineLatest(
            VoiceOutputState.shared.$isReadingAloud,
            VoiceOutputState.shared.$speechPaused
        )
        .removeDuplicates { $0 == $1 }
        .dropFirst() // skip the initial replay on subscribe
        .receive(on: DispatchQueue.main)
        .sink { [weak self] reading, paused in
            self?.audioPlaybackStateChanged(source: "voiceOut(reading=\(reading),paused=\(paused))")
        }
        .store(in: &cancellables)

        // Restart silent audio when an external app's audio interruption ends.
        // External media (Spotify, Apple Music, etc.) starting playback will
        // pause our AVAudioEngine via .interruptionTypeBegan; iOS sends
        // .ended once the foreign session relinquishes. Without re-evaluating
        // here, `silentAudioActive` stays true (engine is silently dead) and
        // the process becomes eligible for suspension/termination.
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    self.lastAudioInterruption = "began"
                    self.lastAudioInterruptionAt = Date()
                    let wasSuspended = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt)
                        == AVAudioSession.InterruptionReason.appWasSuspended.rawValue
                    logger.info("[BKA][Interrupt] began — appWasSuspended=\(wasSuspended) wasPlaying=\(self.silentAudioIsPlaying)")
                    self.recordBKAEvent("Interrupt began")
                case .ended:
                    let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map {
                        AVAudioSession.InterruptionOptions(rawValue: $0)
                    }
                    let shouldResume = opts?.contains(.shouldResume) ?? false
                    self.lastAudioInterruption = "ended"
                    self.lastAudioInterruptionAt = Date()
                    logger.info("[BKA][Interrupt] ended — shouldResume=\(shouldResume) sessions=\(SessionActivityTracker.shared.busySessions.count) bg=\(self.appIsInBackground)")
                    // 0.5s grace so the foreign session fully releases before we
                    // re-acquire .playback.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.handleAudioInterruptionEnded()
                    }
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)

        // [T-bg-keepalive-debounce] Route changes (e.g. another app's session
        // taking over, headphones unplugged) can leave our engine running into
        // a dead session, or signal the system reclaimed audio focus. When that
        // happens while a background task is active, re-acquire the session.
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.handleAudioSessionPossiblyReclaimed(source: "routeChange", note: note)
            }
            .store(in: &cancellables)

        // [T-bg-keepalive-debounce] The secondary-audio hint fires when the
        // system asks us to silence secondary audio (`.begin`) and again when
        // it's safe to resume (`.end`). An `.end` while we're backgrounded with
        // active sessions is another cue to make sure our keep-alive audio is
        // actually live.
        NotificationCenter.default.publisher(for: AVAudioSession.silenceSecondaryAudioHintNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.handleAudioSessionPossiblyReclaimed(source: "silenceSecondaryAudioHint", note: note)
            }
            .store(in: &cancellables)

        // [T-bka-audio-dead-watchdog] The engine posts this when the system
        // changed its I/O under it (a call ending, a route change) - and it
        // has STOPPED by then. Look a moment later, once the route settled.
        NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let engine = note.object as? AVAudioEngine, engine === self.audioEngine else { return }
                logger.info("[BKA][EngineConfigChange] keep-alive engine reconfigured — running=\(engine.isRunning)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.reviveSilentAudioIfDead(source: "engineConfigChange")
                }
            }
            .store(in: &cancellables)
    }

    /// [T-bg-keepalive-debounce] Common handler for route-change /
    /// secondary-audio-hint notifications: if we're backgrounded with active
    /// sessions and our silent audio is supposed to be playing, verify the
    /// engine is genuinely alive and re-acquire the session if not. This catches
    /// the case where iOS quietly tore down our session (so `silentAudioActive`
    /// is a lie) and the process becomes eligible for termination.
    func handleAudioSessionPossiblyReclaimed(source: String, note: Notification) {
        // [BKA][RouteChange] log the route transition (only routeChange carries
        // route info; secondary-hint just signals begin/end).
        if source == "routeChange",
           let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           let reason = AVAudioSession.RouteChangeReason(rawValue: raw) {
            let outs = AVAudioSession.sharedInstance().currentRoute.outputs
                .map { $0.portType.rawValue }.joined(separator: "+")
            logger.info("[BKA][RouteChange] reason=\(reason) newRoute=\(outs.isEmpty ? "none" : outs) sessions=\(SessionActivityTracker.shared.busySessions.count) bg=\(self.appIsInBackground)")
        }

        reviveSilentAudioIfDead(source: source)
    }

    /// [T-bka-audio-dead-watchdog] Make sure the keep-alive audio that should
    /// be playing really is, and restart it when it is not.
    ///
    /// Called from three places, because no single signal is reliable:
    /// - route change / secondary-audio hint (the original callers);
    /// - AVAudioEngineConfigurationChange, which is how the engine reports
    ///   that the system stopped it;
    /// - the 5 s background timer, as the backstop.
    ///
    /// The backstop is what the 2026-10-09 kill needed. A phone call began
    /// (interruption began, route -> Receiver); the route-change restart ran
    /// DURING the call and "succeeded"; the call ended (route -> Speaker) with
    /// the engine still reporting running, so that check passed; the engine
    /// then stopped, no `.ended` interruption was ever delivered, and nothing
    /// looked again. `silentAudio=false` was logged every 5 s for 30 s while
    /// the background time ran from 27 s to 0, and the app was killed.
    @discardableResult
    func reviveSilentAudioIfDead(source: String) -> Bool {
        let sessionCount = SessionActivityTracker.shared.busySessions.count
        let wantsKeepAlive = isActive && backgroundSpeakEnabled
            && appIsInBackground && silentAudioSuspendCount == 0 && sessionCount > 0
        switch SilentAudioWatchdog.decide(wantsKeepAlive: wantsKeepAlive, markedActive: silentAudioActive,
                                          engineRunning: audioEngine?.isRunning ?? false) {
        case .none:
            return false
        case .restart:
            // We think audio is active but the engine is not running: iOS
            // pulled the session out from under us. Tear down and restart.
            logger.warning("[BKA][\(source)] silentAudioActive but engine NOT running — session reclaimed, restarting")
            recordBKAEvent("Session reclaimed (\(source))")
            silentPlayerNode?.stop()
            audioEngine?.stop()
            silentPlayerNode = nil
            audioEngine = nil
            silentAudioActive = false
            cancelPendingSilentAudioStop(reason: "\(source) reclaim")
            startSilentAudio(reason: "\(source)Reclaim")
            return true
        case .evaluate:
            // Should be playing but isn't — re-evaluate (also covers a stale
            // pending stop from a prior foreground blip).
            logger.info("[BKA][\(source)] keep-alive wanted but not playing — re-evaluating")
            cancelPendingSilentAudioStop(reason: "\(source) not playing")
            evaluateSilentAudio(caller: source)
            return true
        }
    }

    /// Force-reset silent audio state after an AVAudioSession interruption
    /// ends. The engine may have been stopped silently by iOS while we still
    /// believe `silentAudioActive == true`, which prevents `evaluateSilentAudio`
    /// from restarting it.
    func handleAudioInterruptionEnded() {
        let sessionCount = SessionActivityTracker.shared.busySessions.count
        logger.info("[BackgroundKeepAlive] Audio session interruption ended — bg=\(self.appIsInBackground) sessions=\(sessionCount) playing=\(self.silentAudioActive)")
        // The engine may have been stopped silently by iOS while we still
        // believe `silentAudioActive == true`, which would block
        // `evaluateSilentAudio` from restarting it. Tear down the stale engine
        // unconditionally so evaluate can cleanly re-start.
        if silentAudioActive {
            silentPlayerNode?.stop()
            audioEngine?.stop()
            silentPlayerNode = nil
            audioEngine = nil
            silentAudioActive = false
        }
        // [T-bg-keepalive-debounce] An interruption ending mid-task (e.g. a
        // WeChat/phone call finishing while a background agent task is still
        // running) is exactly when we must re-acquire the session. If we're in
        // background with active sessions, force a fresh start with retry rather
        // than relying solely on evaluate (which is correct, but be explicit).
        if appIsInBackground && sessionCount > 0 {
            cancelPendingSilentAudioStop(reason: "interruption ended, sessions active")
        }
        evaluateSilentAudio(caller: "interruptionEnded")
    }
}
