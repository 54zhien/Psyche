import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

// [T-mac-dock-badge] BEGIN user-attention-badge
/// Whether the user is looking at Psyche.
///
/// On iPhone and iPad that is the app state. An iPad app running on a Mac is
/// different: measured on macOS (a UIKit probe app, and two weeks of Psyche logs
/// on a Mac with 32 task completions, every one `wasBackground=false` and no
/// scenePhase change at all), `applicationState` stays `.active` and the scene
/// stays `foregroundActive` while another app is frontmost. Switching apps only
/// posts AppKit's app-level activate/resign notifications, which UIKit on the
/// Mac forwards to `NotificationCenter.default`. So on a Mac "away" means "not
/// the frontmost app", tracked from those two notifications.
enum UserAttention {
    static let macDidBecomeActive = Notification.Name("NSApplicationDidBecomeActiveNotification")
    static let macDidResignActive = Notification.Name("NSApplicationDidResignActiveNotification")

    static func isAway(appState: UIApplication.State, onMac: Bool, macAppIsFrontmost: Bool) -> Bool {
        if appState != .active { return true }
        return onMac && !macAppIsFrontmost
    }
}

/// The app-icon badge (the Dock badge on a Mac): running tasks plus
/// notifications posted while the user was away and not yet seen.
enum AppBadge {
    static func total(runningSessions: Int, notificationsEnabled: Bool, unseenNotifications: Int) -> Int {
        (notificationsEnabled ? runningSessions : 0) + max(0, unseenNotifications)
    }
}
// [T-mac-dock-badge] END user-attention-badge
