import Foundation

/// CPU attribution for sub agent runs and tool calls.
enum PerfProbe {
    private static let logger = AppLogger(category: "PerfProbe")

    /// A single event whose CPU reading is high enough to be worth one line of its own.
    private static let cpuOutlierThreshold: Double = 150.0
    private static let outlierMinInterval: TimeInterval = 10

    private static let flushInterval: TimeInterval = 60

    // MARK: - Buckets

    private struct Bucket {
        var count = 0
        var okCount = 0
        var errCount = 0
        var cancelCount = 0
        var cpuSum: Double = 0
        var cpuSamples = 0
        var cpuMax: Double = 0
        var durSum: TimeInterval = 0
        var durMax: TimeInterval = 0

        mutating func record(cpu: Double, duration: TimeInterval, outcome: String?) {
            count += 1
            if cpu >= 0 {
                cpuSum += cpu
                cpuSamples += 1
                cpuMax = max(cpuMax, cpu)
            }
            durSum += duration
            durMax = max(durMax, duration)
            switch outcome {
            case "done": okCount += 1
            case "cancelled": cancelCount += 1
            case .some: errCount += 1
            case nil: break
            }
        }

        var metrics: String {
            let cpuAvg = cpuSamples > 0 ? String(format: "%.1f%%", cpuSum / Double(cpuSamples)) : "n/a"
            let cpuMaxS = cpuSamples > 0 ? String(format: "%.1f%%", cpuMax) : "n/a"
            let durAvg = count > 0 ? String(format: "%.1fs", durSum / Double(count)) : "n/a"
            return "n=\(count) cpu_avg=\(cpuAvg) cpu_max=\(cpuMaxS) "
                + "dur_avg=\(durAvg) dur_max=\(String(format: "%.1fs", durMax))"
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var toolBuckets: [String: Bucket] = [:]
    nonisolated(unsafe) private static var agentBuckets: [String: Bucket] = [:]
    nonisolated(unsafe) private static var lastOutlierLog: TimeInterval = 0
    nonisolated(unsafe) private static var flushTimer: DispatchSourceTimer?
    private static let flushQueue = DispatchQueue(label: "com.psyche.perfprobe", qos: .utility)
    nonisolated(unsafe) private static var didStart = false

    /// Begin periodic flushing.
    static func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !didStart else { return }
        didStart = true
        let t = DispatchSource.makeTimerSource(queue: flushQueue)
        t.schedule(deadline: .now() + flushInterval, repeating: flushInterval)
        t.setEventHandler { flush() }
        flushTimer = t
        t.resume()
    }

    /// Emit one summary line per non-empty bucket and reset.
    static func flush() {
        lock.lock()
        let tools = toolBuckets
        let agents = agentBuckets
        toolBuckets.removeAll(keepingCapacity: true)
        agentBuckets.removeAll(keepingCapacity: true)
        lock.unlock()

        for (key, b) in tools.sorted(by: { $0.value.cpuMax > $1.value.cpuMax }) {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            let tool = parts.first ?? key
            let caller = parts.count > 1 ? parts[1] : "?"
            logger.info("[ToolCallPerf] tool=\(tool) caller=\(caller) \(b.metrics)")
        }
        for (agent, b) in agents.sorted(by: { $0.value.cpuMax > $1.value.cpuMax }) {
            logger.info("[SubAgentPerf] agent=\(agent) \(b.metrics) "
                + "ok=\(b.okCount) err=\(b.errCount) cancel=\(b.cancelCount)")
        }
    }

    // MARK: - Recording

    private static func record(
        into buckets: inout [String: Bucket],
        key: String, cpu: Double, duration: TimeInterval, outcome: String?
    ) {
        var b = buckets[key] ?? Bucket()
        b.record(cpu: cpu, duration: duration, outcome: outcome)
        buckets[key] = b
    }

    /// Log one line for a single event that stands out, at most once per `outlierMinInterval`.
    private static func noteOutlierIfNeeded(_ line: @autoclosure () -> String, cpu: Double) {
        guard cpu >= cpuOutlierThreshold else { return }
        let now = Date().timeIntervalSince1970
        lock.lock()
        guard now - lastOutlierLog >= outlierMinInterval else { lock.unlock(); return }
        lastOutlierLog = now
        lock.unlock()
        logger.warning("[PerfProbe][HIGH-CPU] \(line())")
    }

    // MARK: - Sub agent lifecycle

    /// A sub agent run is starting.
    static func subAgentStart(job: String, agent: String?) -> Date { Date() }

    /// A sub agent run ended. `outcome` separates completion from failure and cancellation - a cancelled
    /// run's CPU profile means something different from a completed one's.
    static func subAgentEnd(job: String, agent: String?, outcome: String, started: Date?) {
        let cpu = BrowserResourceMonitor.currentAppCPUPercent()
        let duration = started.map { Date().timeIntervalSince($0) } ?? 0
        let name = agent ?? "builtin"

        lock.lock()
        record(into: &agentBuckets, key: name, cpu: cpu, duration: duration, outcome: outcome)
        lock.unlock()

        noteOutlierIfNeeded(
            "job=\(job) agent=\(name) outcome=\(outcome) cpu=\(String(format: "%.1f%%", cpu)) "
            + "duration=\(String(format: "%.1fs", duration))",
            cpu: cpu)
    }

    // MARK: - Tool calls

    static func toolBefore(tool: String, job: String) -> Date { Date() }

    static func toolAfter(tool: String, job: String, started: Date) {
        let cpu = BrowserResourceMonitor.currentAppCPUPercent()
        let duration = Date().timeIntervalSince(started)

        lock.lock()
        record(into: &toolBuckets, key: "\(tool)|\(job)", cpu: cpu, duration: duration, outcome: nil)
        lock.unlock()

        noteOutlierIfNeeded(
            "tool=\(tool) caller=\(job) cpu=\(String(format: "%.1f%%", cpu)) "
            + "duration=\(String(format: "%.1fs", duration))",
            cpu: cpu)
    }
}
