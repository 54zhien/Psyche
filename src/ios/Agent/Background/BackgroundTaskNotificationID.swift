import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

// [T-sched-notif-in-place] BEGIN bg-task-notification-id
/// Identity of the "task finished in the background" notification.
enum BackgroundTaskNotificationID {
    static func make(sessionId: String, scheduledJobId: String?, now: Date) -> String {
        if let scheduledJobId, !scheduledJobId.isEmpty {
            return "bg-task-\(sessionId)-job-\(scheduledJobId)"
        }
        return "bg-task-\(sessionId)-\(now.timeIntervalSince1970)"
    }

    /// The scheduled task whose firing opened a turn, from the text parts of the user message that opened
    /// it.
    static func scheduledJobId(inTurnTexts texts: [String]) -> String? {
        for text in texts {
            guard let callback = AgentCallback.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  callback.kind == .scheduled else { continue }
            return callback.jobId
        }
        return nil
    }
}
// [T-sched-notif-in-place] END bg-task-notification-id
