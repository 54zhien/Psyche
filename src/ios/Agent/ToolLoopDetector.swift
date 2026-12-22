import Foundation
import CryptoKit

private let logger = AppLogger(category: "ToolLoopDetector")

// MARK: - Public types

struct ToolCallRecord {
    let toolName: String
    let argsHash: String
    var resultHash: String?
    let unknownToolName: String?
    let toolCallId: String?
    let timestamp: TimeInterval
}

enum LoopLevel: Equatable {
    case none
    case warning
    case critical
}

struct LoopCheckResult: Equatable {
    let level: LoopLevel
    let message: String?
    let warningKey: String?

    static let pass = LoopCheckResult(level: .none, message: nil, warningKey: nil)
}

struct ToolLoopConfig {
    var historySize: Int
    var warningThreshold: Int
    var unknownToolThreshold: Int
    var criticalThreshold: Int
    var globalCircuitBreakerThreshold: Int
    /// Remind about a missing `tool_title` on the 1st, (N+1)th, (2N+1)th… missing-title call: prompt the
    /// first time, then at most once per N more, to keep the token cost negligible.
    var toolTitleReminderEvery: Int

    init(
        historySize: Int = 30,
        warningThreshold: Int = 10,
        unknownToolThreshold: Int = 10,
        criticalThreshold: Int = 20,
        globalCircuitBreakerThreshold: Int = 30,
        toolTitleReminderEvery: Int = 10
    ) {
        let w = max(1, warningThreshold)
        let c = max(w + 1, criticalThreshold)
        let g = max(c + 1, globalCircuitBreakerThreshold)
        let h = max(historySize, g)
        self.warningThreshold = w
        self.criticalThreshold = c
        self.globalCircuitBreakerThreshold = g
        self.unknownToolThreshold = max(1, unknownToolThreshold)
        self.historySize = h
        self.toolTitleReminderEvery = max(1, toolTitleReminderEvery)
    }
}

// MARK: - Detector

final class ToolLoopDetector {
    private let config: ToolLoopConfig
    private var history: [ToolCallRecord] = []
    /// Map<warningKey, lastBucket> - used to throttle repeated warnings to once per N triggers.
    private var warningBuckets: [String: Int] = [:]
    /// Cumulative count of titled tool calls that came back without a `tool_title`.
    private var missingTitleCount = 0
    /// 1 after a scheduled-task fire, until the next recorded call consumes it.
    private var scheduledFireExemption = 0
    private let lock = NSLock()

    init(config: ToolLoopConfig = ToolLoopConfig()) {
        self.config = config
    }

    /// Called BEFORE tool execution.
    func check(toolName: String, params: [String: Any]) -> LoopCheckResult {
        lock.lock()
        defer { lock.unlock() }

        let argsHash = argsHashFor(toolName, params)

        let unknownStreak = countUnknownStreakFromTail(toolName: toolName)
        if unknownStreak >= config.unknownToolThreshold {
            let msg = "[LOOP BLOCKED] CRITICAL: attempted unavailable tool '\(toolName)' \(unknownStreak) times. Stop retrying that missing tool and answer without it."
            logger.error("loop-detector: unknown_tool_repeat critical tool=\(toolName) streak=\(unknownStreak)")
            return LoopCheckResult(level: .critical, message: msg, warningKey: nil)
        }

        let noProgressStreak = getNoProgressStreak(toolName: toolName, argsHash: argsHash)
        if noProgressStreak >= config.globalCircuitBreakerThreshold {
            let msg = "[LOOP BLOCKED] CRITICAL: \(toolName) has repeated identical no-progress outcomes \(noProgressStreak) times. Session execution blocked by global circuit breaker."
            logger.error("loop-detector: global_circuit_breaker critical tool=\(toolName) streak=\(noProgressStreak)")
            return LoopCheckResult(level: .critical, message: msg, warningKey: nil)
        }

        if isPollTool(toolName, params) {
            if noProgressStreak >= config.criticalThreshold {
                let msg = "[LOOP BLOCKED] CRITICAL: Called \(toolName) \(noProgressStreak) times with identical no-progress results. Session execution blocked."
                logger.error("loop-detector: poll_no_progress critical tool=\(toolName) streak=\(noProgressStreak)")
                return LoopCheckResult(level: .critical, message: msg, warningKey: nil)
            }
            if noProgressStreak >= config.warningThreshold {
                let key = "poll:\(toolName):\(argsHash)"
                if shouldEmitWarning(warningKey: key, currentCount: noProgressStreak) {
                    let msg = "[LOOP WARNING] You have called \(toolName) \(noProgressStreak) times with no progress. Stop polling and either (1) increase wait time, or (2) report the task as failed."
                    logger.warning("loop-detector: poll_no_progress warning tool=\(toolName) streak=\(noProgressStreak)")
                    return LoopCheckResult(level: .warning, message: msg, warningKey: key)
                }
            }
        }

        if !isPollTool(toolName, params) {
            let totalCount = history.reduce(0) { acc, r in
                (r.toolName == toolName && r.argsHash == argsHash) ? acc + 1 : acc
            }
            if totalCount >= config.warningThreshold {
                let key = "repeat:\(toolName):\(argsHash)"
                if shouldEmitWarning(warningKey: key, currentCount: totalCount) {
                    let msg = "[LOOP WARNING] You have called \(toolName) \(totalCount) times with identical arguments. If this is not making progress, stop retrying and report the task as failed."
                    logger.warning("loop-detector: generic_repeat warning tool=\(toolName) count=\(totalCount)")
                    return LoopCheckResult(level: .warning, message: msg, warningKey: key)
                }
            }
        }

        return .pass
    }

    /// Called AFTER tool execution.
    @discardableResult
    func record(
        toolName: String,
        params: [String: Any],
        result: String?,
        errorMessage: String? = nil,
        toolCallId: String? = nil
    ) -> LoopCheckResult {
        lock.lock()
        defer { lock.unlock() }

        if scheduledFireExemption > 0 {
            scheduledFireExemption -= 1
            logger.info("loop-detector: \(toolName) exempted (scheduled fire) — not counted")
            return .pass
        }

        let argsHash = argsHashFor(toolName, params)
        let resultHash = resultHashFor(result: result, errorMessage: errorMessage)
        let unknown = extractUnknownToolName(errorMessage: errorMessage)

        let record = ToolCallRecord(
            toolName: toolName,
            argsHash: argsHash,
            resultHash: resultHash,
            unknownToolName: unknown,
            toolCallId: toolCallId,
            timestamp: Date().timeIntervalSince1970
        )
        appendHistory(record)

        if isPollTool(toolName, params) {
            let streak = getNoProgressStreak(toolName: toolName, argsHash: argsHash)
            if streak >= config.warningThreshold && streak < config.criticalThreshold {
                let key = "poll:\(toolName):\(argsHash)"
                if shouldEmitWarning(warningKey: key, currentCount: streak) {
                    let msg = "[LOOP WARNING] You have called \(toolName) \(streak) times with no progress. Stop polling and either (1) increase wait time, or (2) report the task as failed."
                    return LoopCheckResult(level: .warning, message: msg, warningKey: key)
                }
            }
        } else {
            let totalCount = history.reduce(0) { acc, r in
                (r.toolName == toolName && r.argsHash == argsHash) ? acc + 1 : acc
            }
            if totalCount >= config.warningThreshold {
                let key = "repeat:\(toolName):\(argsHash)"
                if shouldEmitWarning(warningKey: key, currentCount: totalCount) {
                    let msg = "[LOOP WARNING] You have called \(toolName) \(totalCount) times with identical arguments. If this is not making progress, stop retrying and report the task as failed."
                    return LoopCheckResult(level: .warning, message: msg, warningKey: key)
                }
            }
        }

        return .pass
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        history.removeAll()
        warningBuckets.removeAll()
        missingTitleCount = 0
        scheduledFireExemption = 0
    }

    /// Called when a scheduled task (a `psyche-scheduled` timer / loop) fires into this session.
    func exemptNextCallForScheduledFire() {
        lock.lock()
        defer { lock.unlock() }
        scheduledFireExemption = 1
    }

    /// Called after a tool ran, next to `record(...).
    func recordToolTitle(params: [String: Any], titleDeclared: Bool) -> String? {
        guard titleDeclared, ToolTitleReminder.isMissingTitle(params) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        missingTitleCount += 1
        guard shouldEmitEvery(warningKey: "title:missing", count: missingTitleCount,
                              period: config.toolTitleReminderEvery) else { return nil }
        logger.info("loop-detector: tool_title missing count=\(missingTitleCount) — soft reminder due")
        return ToolTitleReminder.text
    }

    /// Test-only inspection.
    func _historySnapshot() -> [ToolCallRecord] {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    // MARK: - Private helpers

    private func appendHistory(_ r: ToolCallRecord) {
        history.append(r)
        if history.count > config.historySize {
            history.removeFirst(history.count - config.historySize)
        }
    }

    /// Throttle: emit a warning once per `warningThreshold` increments of currentCount.
    private func shouldEmitWarning(warningKey: String, currentCount: Int) -> Bool {
        let bucket = currentCount / config.warningThreshold
        if let last = warningBuckets[warningKey], last >= bucket { return false }
        warningBuckets[warningKey] = bucket
        return true
    }

    /// Like `shouldEmitWarning`, but first-hit based: buckets are `(count - 1) / period`, so it fires on
    /// counts 1, period+1, 2·period+1… (the loop warnings fire on the threshold itself, 10, 20…).
    private func shouldEmitEvery(warningKey: String, count: Int, period: Int) -> Bool {
        let bucket = (count - 1) / max(1, period)
        if let last = warningBuckets[warningKey], last >= bucket { return false }
        warningBuckets[warningKey] = bucket
        return true
    }

    /// Stable JSON serialization with sorted keys (recursively).
    private func stableJson(_ value: Any) -> String {
        let normalized = normalizeForStableJson(value)
        guard let data = try? JSONSerialization.data(
            withJSONObject: normalized,
            options: [.sortedKeys, .fragmentsAllowed]
        ),
        let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// Recursively normalize so the implementation never feed un-serializable types to JSONSerialization.
    private func normalizeForStableJson(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = normalizeForStableJson(v) }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map { normalizeForStableJson($0) }
        }
        if value is NSNull { return NSNull() }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n }
        if let b = value as? Bool { return b }
        return String(describing: value)
    }

    private func sha256(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// UI/telemetry-only fields that the model freely varies.
    private static let argsHashIgnoredKeys: Set<String> = [
        "tool_title",
    ]

    private func argsHashFor(_ toolName: String, _ params: [String: Any]) -> String {
        var filtered = params
        for k in Self.argsHashIgnoredKeys { filtered.removeValue(forKey: k) }
        return sha256("\(toolName):\(stableJson(filtered))")
    }

    /// Hash only the "did the world change" facets of a tool's outcome.
    private func resultHashFor(result: String?, errorMessage: String?) -> String {
        if let err = errorMessage, !err.isEmpty {
            return sha256("ERR:\(stripVolatile(err))")
        }
        let payload = result ?? ""
        return sha256("OK:\(stripVolatile(payload))")
    }

    private func stripVolatile(_ s: String) -> String {
        var out = s
        out = out.replacingOccurrences(
            of: #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})?"#,
            with: "<TS>",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"(?i)\b(elapsed|duration|took)\b[^\d]{0,4}\d+(\.\d+)?\s?(ms|s)\b"#,
            with: "<DUR>",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"(?i)\b(request[_-]?id|call[_-]?id|trace[_-]?id)["']?\s*[:=]\s*["']?[A-Za-z0-9_-]+["']?"#,
            with: "<ID>",
            options: .regularExpression
        )
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractUnknownToolName(errorMessage: String?) -> String? {
        guard let msg = errorMessage, !msg.isEmpty else { return nil }
        let patterns = [
            #"unknown tool[:\s]+["']?([a-zA-Z0-9_.-]+)["']?"#,
            #"tool\s+["']?([a-zA-Z0-9_.-]+)["']?\s+(?:not found|is not available)"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(msg.startIndex..., in: msg)
                if let m = regex.firstMatch(in: msg, options: [], range: range),
                   m.numberOfRanges >= 2,
                   let r = Range(m.range(at: 1), in: msg) {
                    return String(msg[r])
                }
            }
        }
        return nil
    }

    private func isPollTool(_ toolName: String, _ params: [String: Any]) -> Bool {
        if toolName == "command_status" { return true }
        if toolName == "process" {
            if let action = params["action"] as? String,
               action == "poll" || action == "log" {
                return true
            }
        }
        return false
    }

    /// Walk the history backwards.
    private func getNoProgressStreak(toolName: String, argsHash: String) -> Int {
        var streak = 0
        var pinnedHash: String?
        for rec in history.reversed() {
            guard rec.toolName == toolName, rec.argsHash == argsHash else { continue }
            guard let rh = rec.resultHash else {
                break
            }
            if let pinned = pinnedHash {
                if rh != pinned { break }
            } else {
                pinnedHash = rh
            }
            streak += 1
        }
        return streak
    }

    /// Walk history backwards; count contiguous unknown-tool errors for `toolName`.
    private func countUnknownStreakFromTail(toolName: String) -> Int {
        var streak = 0
        for rec in history.reversed() {
            guard let unknown = rec.unknownToolName, unknown == toolName,
                  rec.toolName == toolName else { break }
            streak += 1
        }
        return streak + 1
    }
}
