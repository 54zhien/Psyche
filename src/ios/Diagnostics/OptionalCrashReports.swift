import Foundation
import Sentry

/// MetricKit is the sole source of reports. Never install a second signal
/// handler or pass the local diagnostic files, breadcrumbs or raw stacks to Sentry.
enum OptionalCrashReports {
    static let endpoint: URL? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PsycheSentryDSN") as? String,
              let url = URL(string: value), url.scheme == "https",
              url.host?.isEmpty == false, url.user?.isEmpty == false,
              url.password == nil, url.query == nil, url.fragment == nil,
              Int(url.lastPathComponent) != nil else { return nil }
        return url
    }()

    // A new destination must get its own consent.
    static var consentKey: String {
        guard let endpoint else { return "diagnostics.disabled" }
        return "diagnostics.optIn.\(endpoint.host ?? ""):\(endpoint.port ?? 443)\(endpoint.path)"
    }

    @MainActor private static var running = false

    @MainActor static func startIfEnabled() {
        guard !running, let endpoint, UserDefaults.standard.double(forKey: consentKey) > 0 else { return }
        SentrySDK.start { options in
            options.dsn = endpoint.absoluteString
            options.enableCrashHandler = false
            options.enableWatchdogTerminationTracking = false
            options.enableAutoSessionTracking = false
            options.enableAppHangTracking = false
            options.enableAppHangTrackingV2 = false
            options.enableMetricKit = false
            options.enableMetricKitRawPayload = false
            options.enableSwizzling = false
            options.enableAutoPerformanceTracing = false
            options.enableAutoBreadcrumbTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableNetworkTracking = false
            options.enableFileIOTracing = false
            options.enableCoreDataTracing = false
            options.enableUserInteractionTracing = false
            options.enableCaptureFailedRequests = false
            options.sendDefaultPii = false
            options.sendClientReports = false
            options.maxBreadcrumbs = 0
            options.attachStacktrace = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.beforeSend = { event in
                guard event.logger == "Psyche.MetricKit",
                      UserDefaults.standard.double(forKey: consentKey) > 0 else { return nil }
                // Rebuild from the allowlist after the SDK has applied its scope.
                let summary = Event(level: .error)
                summary.eventId = event.eventId
                summary.message = event.message
                summary.releaseName = event.releaseName
                summary.dist = event.dist
                summary.fingerprint = event.fingerprint
                summary.tags = event.tags?.filter { ["signal", "exception", "hang_ms", "offset"].contains($0.key) }
                return summary
            }
        }
        running = true
    }

    @MainActor static func setEnabled(_ enabled: Bool) {
        guard endpoint != nil else { return }
        if enabled {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: consentKey)
            startIfEnabled()
        } else {
            UserDefaults.standard.removeObject(forKey: consentKey)
            if running { SentrySDK.close() }
            running = false
        }
    }

    /// MetricKit may deliver an older batch after consent changes. Exclude the
    /// entire batch when its time interval overlaps a period without consent.
    static func record(since begin: Date, threads: [[String: Any]], signal: Int? = nil,
                       exception: Int? = nil, hangMilliseconds: Double? = nil) {
        guard endpoint != nil else { return }
        let start = UserDefaults.standard.double(forKey: consentKey)
        guard start > 0, begin.timeIntervalSince1970 >= start else { return }

        let attributed = threads.first { $0["threadAttributed"] as? Bool == true }
        let frames = attributed?["callStackRootFrames"] as? [[String: Any]] ?? []
        let executable = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        let offset = executable.flatMap { firstOffset(in: frames, executable: $0) }
        let title = hangMilliseconds == nil ? "MetricKit crash" : "MetricKit hang"
        var tags = [String: String]()
        if let signal { tags["signal"] = String(signal) }
        if let exception { tags["exception"] = String(exception) }
        if let offset { tags["offset"] = String(offset) }
        if let duration = hangMilliseconds, duration.isFinite {
            tags["hang_ms"] = String(format: "%.0f", duration)
        }

        DispatchQueue.main.async { [tags] in
            guard running, UserDefaults.standard.double(forKey: consentKey) == start else { return }
            let event = Event(level: .error)
            event.logger = "Psyche.MetricKit"
            event.message = SentryMessage(formatted: title)
            event.tags = tags
            event.fingerprint = [title, tags["signal"] ?? "-", tags["exception"] ?? "-", tags["offset"] ?? "-"]
            SentrySDK.capture(event: event)
        }
    }

    private static func firstOffset(in frames: [[String: Any]], executable: String) -> Int? {
        for frame in frames {
            if (frame["binaryName"] as? String) == executable,
               let offset = frame["offsetIntoBinaryTextSegment"] as? Int { return offset }
            if let children = frame["subFrames"] as? [[String: Any]],
               let offset = firstOffset(in: children, executable: executable) { return offset }
        }
        return nil
    }
}
