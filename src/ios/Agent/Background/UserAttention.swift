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
enum UserAttention {
    static let macDidBecomeActive = Notification.Name("NSApplicationDidBecomeActiveNotification")
    static let macDidResignActive = Notification.Name("NSApplicationDidResignActiveNotification")

    static func isAway(appState: UIApplication.State, onMac: Bool, macAppIsFrontmost: Bool) -> Bool {
        if appState != .active { return true }
        return onMac && !macAppIsFrontmost
    }
}

/// The app-icon badge (the Dock badge on a Mac): running tasks plus notifications posted while the user
/// was away and not yet seen.
enum AppBadge {
    static func total(runningSessions: Int, notificationsEnabled: Bool, unseenNotifications: Int) -> Int {
        (notificationsEnabled ? runningSessions : 0) + max(0, unseenNotifications)
    }
}
// [T-mac-dock-badge] END user-attention-badge
