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

        retractOrphanedLocationSession(caller: "setup")
        AgentLiveActivityManager.shared.cleanupStaleActivities(source: "BKA.setup")

        evaluateBackgroundActivitySession()

        if UIApplication.shared.applicationState == .background {
            appIsInBackground = true
            ISHKernel.shared.beginBackgroundCPUGovernor()
            logger.info("[BKA] launched in background — iSH CPU governor armed at setup")
        }

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.pendingForegroundTransition = false
                self.appIsInBackground = true
                self.backgroundEnteredAt = Date()
                ISHKernel.shared.beginBackgroundCPUGovernor()
                logger.info("[BKA] iSH background CPU governor STARTED")
                self.logLifecycleSnapshot("Background")
                self.scheduleBackgroundLocationArming()
                self.evaluateSilentAudio(caller: "didEnterBackground")
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.pendingForegroundTransition = true
                Task { @MainActor in
                    await Task.yield()
                    guard self.pendingForegroundTransition else { return }
                    self.pendingForegroundTransition = false
                    self.appIsInBackground = false
                    ISHKernel.shared.endBackgroundCPUGovernor()
                    logger.info("[BKA] iSH background CPU governor STOPPED (foreground)")
                    self.logLifecycleSnapshot("Foreground")
                    self.cleanupLocationStateOnForeground()
                    self.evaluateSilentAudio(caller: "willEnterForeground")
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.logLifecycleSnapshot("Inactive") }
            .store(in: &cancellables)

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
                if self?.continuedAwaitingForeground == true {
                    self?.evaluateContinuedProcessing(caller: "didBecomeActive")
                }
            }
            .store(in: &cancellables)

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

        $locationTrackingEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.evaluateLocationUpdates()
            }
            .store(in: &cancellables)

        $backgroundSpeakEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.evaluateSilentAudio(caller: "bgSpeakToggle")
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            VoiceOutputState.shared.$isReadingAloud,
            VoiceOutputState.shared.$speechPaused
        )
        .removeDuplicates { $0 == $1 }
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] reading, paused in
            self?.audioPlaybackStateChanged(source: "voiceOut(reading=\(reading),paused=\(paused))")
        }
        .store(in: &cancellables)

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
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.handleAudioInterruptionEnded()
                    }
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.handleAudioSessionPossiblyReclaimed(source: "routeChange", note: note)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AVAudioSession.silenceSecondaryAudioHintNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.handleAudioSessionPossiblyReclaimed(source: "silenceSecondaryAudioHint", note: note)
            }
            .store(in: &cancellables)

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

    /// Common handler for route-change / secondary-audio-hint notifications.
    func handleAudioSessionPossiblyReclaimed(source: String, note: Notification) {
        if source == "routeChange",
           let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           let reason = AVAudioSession.RouteChangeReason(rawValue: raw) {
            let outs = AVAudioSession.sharedInstance().currentRoute.outputs
                .map { $0.portType.rawValue }.joined(separator: "+")
            logger.info("[BKA][RouteChange] reason=\(reason) newRoute=\(outs.isEmpty ? "none" : outs) sessions=\(SessionActivityTracker.shared.busySessions.count) bg=\(self.appIsInBackground)")
        }

        reviveSilentAudioIfDead(source: source)
    }

    /// Make sure the keep-alive audio that should be playing really is, and restart it when it is not.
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
            logger.info("[BKA][\(source)] keep-alive wanted but not playing — re-evaluating")
            cancelPendingSilentAudioStop(reason: "\(source) not playing")
            evaluateSilentAudio(caller: source)
            return true
        }
    }

    /// Force-reset silent audio state after an AVAudioSession interruption ends.
    func handleAudioInterruptionEnded() {
        let sessionCount = SessionActivityTracker.shared.busySessions.count
        logger.info("[BackgroundKeepAlive] Audio session interruption ended — bg=\(self.appIsInBackground) sessions=\(sessionCount) playing=\(self.silentAudioActive)")
        if silentAudioActive {
            silentPlayerNode?.stop()
            audioEngine?.stop()
            silentPlayerNode = nil
            audioEngine = nil
            silentAudioActive = false
        }
        if appIsInBackground && sessionCount > 0 {
            cancelPendingSilentAudioStop(reason: "interruption ended, sessions active")
        }
        evaluateSilentAudio(caller: "interruptionEnded")
    }
}
