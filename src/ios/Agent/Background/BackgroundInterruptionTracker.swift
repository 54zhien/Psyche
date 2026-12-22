import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

// MARK: - Background Interruption Tracker

@MainActor
final class BackgroundInterruptionTracker: ObservableObject {
    static let shared = BackgroundInterruptionTracker()

    @Published var showBanner = false

    /// Why the banner is up.
    enum Reason { case interrupted, ranSlowly }
    @Published private(set) var reason: Reason = .interrupted

    /// Deep-link focus for "Enable": the switches that make the audio keep-alive effective, plus Location
    /// Tracking - the standing location session is what keeps the Live Activity refreshing.
    static var enableFocusQuery: String {
        var q = "enhancedBackgroundExecution:true,backgroundSpeakEnabled:true"
        if BackgroundKeepAliveManager.locationKeepAliveUsed { q += ",locationTrackingEnabled:true" }
        return q
    }

    /// How many interruptions must accumulate before the banner is shown again.
    private static let minInterval = 1
    private static let maxInterval = 10
    private static let intervalKey = "enhancedBackgroundRemindInterval"
    private static let countKey = "enhancedBackgroundInterruptionCount"

    /// Current reminder frequency (show the banner once every `remindInterval` interruptions).
    var remindInterval: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: Self.intervalKey)
            return stored <= 0 ? 1 : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.intervalKey) }
    }

    /// Accumulated interruptions since the last time the banner was shown or the user tapped "Remind me
    /// later".
    private var interruptionCount: Int {
        get { UserDefaults.standard.integer(forKey: Self.countKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.countKey) }
    }

    private var wasInterrupted = false
    private var ranOnContinuedTask = false
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    /// Auto-dismiss the banner once enhanced background is turned on, so the user is not left wondering
    /// what else they need to enable after tapping "Enable" and flipping the switch.
    private var didSubscribe = false
    func startObservingIfNeeded() {
        guard !didSubscribe else { return }
        didSubscribe = true
        BackgroundKeepAliveManager.shared.$enhancedBackgroundEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self, enabled, self.showBanner else { return }
                self.showBanner = false
            }
            .store(in: &cancellables)
    }

    func recordInterruption() {
        wasInterrupted = true
    }

    /// The continued-processing task held the app in the background (called from its progress ticks).
    func recordContinuedFallback() {
        ranOnContinuedTask = true
    }

    /// Called when app returns to foreground.
    func checkOnForeground() {
        let interrupted = wasInterrupted
        let slow = ranOnContinuedTask
        wasInterrupted = false
        ranOnContinuedTask = false
        guard interrupted || slow,
              !BackgroundKeepAliveManager.shared.enhancedBackgroundEffective else { return }

        interruptionCount += 1
        guard interruptionCount >= remindInterval else { return }
        interruptionCount = 0
        reason = interrupted ? .interrupted : .ranSlowly
        showBanner = true
    }

    func dismiss() {
        showBanner = false
    }

    /// "Remind me later" - back off the reminder frequency (double it, clamped to [minInterval,
    /// maxInterval]), clear the accumulated count, and dismiss.
    func remindLaterAndDismiss() {
        let doubled = remindInterval * 2
        remindInterval = min(max(doubled, Self.minInterval), Self.maxInterval)
        interruptionCount = 0
        showBanner = false
    }
}
