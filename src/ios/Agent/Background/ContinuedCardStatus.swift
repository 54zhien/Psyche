import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

// BEGIN ContinuedCardStatus
/// [T-bka-continued-card-status] The continued-processing card's subtitle,
/// from one session's tool info (SessionActivityTracker.SessionToolInfo).
/// Foundation only, with localization injected, so the standalone test can
/// compile this block.
enum ContinuedCardStatus {
    /// Longest tool title kept; the card truncates anyway, this just keeps the
    /// tool name in view and the update small.
    static let maxDetailLength = 60

    static func text(toolName: String, toolStatus: String, localize: (String) -> String) -> String {
        let detail = toolStatus
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let shortDetail = detail.count > maxDetailLength ? String(detail.prefix(maxDetailLength)) + "…" : detail
        switch toolName {
        case "": return localize("Working…")
        case "thinking": return localize("Thinking deeply…")
        // The status of a text block is the token "streaming", never prose.
        case "text": return localize("Replying…")
        default:
            guard let label = toolLabel(toolName) else {
                return shortDetail.isEmpty ? localize("Working…") : shortDetail
            }
            return shortDetail.isEmpty ? localize(label) : "\(localize(label)) · \(shortDetail)"
        }
    }

    static func subtitle(status: String, sessionCount: Int, localize: (String) -> String) -> String {
        guard sessionCount > 1 else { return status }
        return String(format: localize("%lld sessions · %@"), sessionCount, status)
    }

    /// Catalog keys for the tools the Live Activity names
    /// (AgentLiveActivityManager.displayName); nil = show the title alone.
    static func toolLabel(_ toolName: String) -> String? {
        switch toolName {
        case "browser", "browser_use": return "Browser"
        case "shell", "shell_execute": return "Shell"
        case "file_read": return "Read File"
        case "file_write": return "Write File"
        case "file_edit": return "Edit File"
        case "read_image": return "Read Image"
        case "memory": return "Memory"
        case "code_interpret": return "Code"
        default: return nil
        }
    }
}
// END ContinuedCardStatus
