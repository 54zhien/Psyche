import Foundation
import UIKit

/// The app's default outbound User-Agent for LLM provider requests.
enum PsycheUserAgent {
    /// Cached because the components are process-constant. `nonisolated(unsafe)` is safe: the value is
    /// computed once from immutable bundle/device info and only ever read thereafter.
    nonisolated(unsafe) private static var cached: String?

    static var `default`: String {
        if let cached { return cached }
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        let device = UIDevice.current
        let osVersion = device.systemVersion
        let model = device.model
        let ua = "Psyche/\(version) (iOS \(osVersion); \(model))"
        cached = ua
        return ua
    }
}
