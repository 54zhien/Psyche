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

// MARK: - Background behaviour profile (DEBUG) [T-bka-debug-profile]

#if DEBUG
/// One switchboard for every background-behaviour knob, so combinations can
/// be tried on a device from the debug server without a rebuild
/// (debug.bka.getProfile / debug.bka.setProfile). Setters go through the
/// live @Published properties - not just UserDefaults - so a change applies
/// at once (config.set on speech.backgroundEnabled only wrote UserDefaults,
/// and the running keep-alive kept its old value until relaunch).
extension BackgroundKeepAliveManager {
    func debugProfile() -> [String: Any] {
        let d = UserDefaults.standard
        return [
            "settings": [
                "enhancedBackground": enhancedBackgroundEnabled,
                "backgroundSpeak": backgroundSpeakEnabled,
                "locationTracking": locationTrackingEnabled,
                "liveActivity": liveActivityEnabled,
                "continuedPreferred": continuedProcessingPreferred,
            ],
            "debug": [
                "continuedMode": d.string(forKey: Self.continuedModeKey) ?? "(default)",
                "continuedModeEffective": Self.continuedMode.rawValue,
                "locationMode": d.string(forKey: Self.locationLAModeKey) ?? "(default)",
                "locationModeEffective": Self.locationLAMode.rawValue,
                "liveActivityRelevance": AgentLiveActivityManager.relevanceScore,
                "laRestartAfterTask": Self.laRestartAfterTask,
            ],
            "runtime": [
                "appInBackground": appIsInBackground,
                "sinceBackgroundSec": appIsInBackground ? Self.ago(backgroundEnteredAt) : "-",
                "runActive(isActive)": isActive,
                "busy": continuedBusy,
                "continuedTaskRunning": continuedTask != nil,
                "locationSessionOpen": bgActivitySession != nil,
                "silentAudioPlaying": silentAudioIsPlaying,
                "enhancedBackgroundEffective": enhancedBackgroundEffective,
            ],
        ]
    }

    /// Presets first, then explicit keys on top. Returns the new profile.
    func debugApplyProfile(_ params: [String: Any]) throws -> [String: Any] {
        var p: [String: Any] = [:]
        if let preset = params["preset"] as? String {
            switch preset {
            case "legacy":
                p = ["continuedPreferred": false, "continuedMode": "default", "locationMode": "default"]
            case "bgtask":
                p = ["continuedPreferred": true, "continuedMode": "default", "locationMode": "default"]
            case "bgtask-only":
                p = ["continuedPreferred": true, "continuedMode": "default", "locationMode": "off", "backgroundSpeak": false]
            case "audio-only":
                p = ["continuedPreferred": false, "continuedMode": "default", "locationMode": "off", "backgroundSpeak": true]
            default:
                throw DebugProfileError.badValue("preset must be legacy / bgtask / bgtask-only / audio-only")
            }
        }
        for (k, v) in params where k != "preset" { p[k] = v }

        let d = UserDefaults.standard
        if let v = p["continuedMode"] as? String {
            if v == "default" { d.removeObject(forKey: Self.continuedModeKey) }
            else if ContinuedMode(rawValue: v) != nil { d.set(v, forKey: Self.continuedModeKey) }
            else { throw DebugProfileError.badValue("continuedMode must be preferred / fallback / off / default") }
        }
        if let v = p["locationMode"] as? String {
            if v == "default" { d.removeObject(forKey: Self.locationLAModeKey) }
            else if LocationLAMode(rawValue: v) != nil { d.set(v, forKey: Self.locationLAModeKey) }
            else { throw DebugProfileError.badValue("locationMode must be continuous / off / default") }
        }
        if let v = p["laRestartAfterTask"] as? String {
            guard ["off", "taskStart", "resignActive"].contains(v) else {
                throw DebugProfileError.badValue("laRestartAfterTask must be off / taskStart / resignActive")
            }
            d.set(v, forKey: Self.laRestartAfterTaskKey)
        }
        if let v = p["liveActivityRelevance"] as? Double {
            d.set(v, forKey: AgentLiveActivityManager.relevanceScoreKey)
        }
        // Keys of the removed kick / release experiments, so an old build's
        // values cannot linger.
        for k in ["bka.continuedKickEnabled", "bka.continuedKickHoldSec", "bka.continuedReleaseAfterBgSec"] {
            d.removeObject(forKey: k)
        }
        // Live settings last: their didSet re-evaluates with the modes above.
        if let v = p["enhancedBackground"] as? Bool, v != enhancedBackgroundEnabled { enhancedBackgroundEnabled = v }
        if let v = p["backgroundSpeak"] as? Bool, v != backgroundSpeakEnabled { backgroundSpeakEnabled = v }
        if let v = p["locationTracking"] as? Bool, v != locationTrackingEnabled { locationTrackingEnabled = v }
        if let v = p["liveActivity"] as? Bool, v != liveActivityEnabled { liveActivityEnabled = v }
        if let v = p["continuedPreferred"] as? Bool, v != continuedProcessingPreferred {
            continuedProcessingPreferred = v
        } else {
            evaluateContinuedProcessing(caller: "debugProfile")
            evaluateLocationUpdates()
            evaluateBackgroundActivitySession()
        }
        logger.info("[BKA][Profile] applied \(p.keys.sorted().joined(separator: ","))")
        return debugProfile()
    }

    enum DebugProfileError: Error, CustomStringConvertible {
        case badValue(String)
        var description: String { if case .badValue(let m) = self { return m }; return "" }
    }
}
#endif
