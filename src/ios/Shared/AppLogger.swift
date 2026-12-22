import Foundation

struct AppLogger {
    let category: String

    init(subsystem: String = "com.psyche.app", category: String) {
        self.category = category
    }

    // MARK: - Log level

    /// How much detail reaches the log file.
    enum Level: Int, Comparable, CaseIterable {
        case verbose = 0
        case info    = 1

        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        var displayName: String {
            switch self {
            case .verbose: return "Verbose"
            case .info:    return "Info"
            }
        }
    }

    private static let levelKey = "logging.level"

    /// The active threshold.
    nonisolated(unsafe) private static var cachedLevel: Level = {
        guard let raw = UserDefaults.standard.object(forKey: levelKey) as? Int,
              let lvl = Level(rawValue: raw) else { return .info }
        return lvl
    }()

    private static let levelLock = NSLock()

    static var level: Level {
        get {
            levelLock.lock(); defer { levelLock.unlock() }
            return cachedLevel
        }
        set {
            levelLock.lock()
            cachedLevel = newValue
            levelLock.unlock()
            UserDefaults.standard.set(newValue.rawValue, forKey: levelKey)
        }
    }

    /// True when `.verbose` output is currently being recorded.
    static var isVerboseEnabled: Bool { level <= .verbose }

    func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        log("DEBUG", message())
        #endif
    }
    /// High-frequency trace.
    func verbose(_ message: @autoclosure () -> String) {
        guard Self.level <= .verbose else { return }
        log("VERBOSE", message())
    }

    func info(_ message: String)     { log("INFO", message) }
    func notice(_ message: String)   { log("NOTICE", message) }
    func warning(_ message: String)  { log("WARN", message) }
    func error(_ message: String)    { log("ERROR", message) }
    func critical(_ message: String) { log("CRIT", message) }
    func fault(_ message: String)    { log("FAULT", message) }

    private func log(_ level: String, _ message: String) {
        if Self.deferDuringCriticalInit {
            Self.enqueueDeferred(category: category, level: level, message: message)
            return
        }
        emit(level, message)
    }

    private func emit(_ level: String, _ message: String) {
        NSLog("[%@] [%@] %@", category, level, message)
        if level == "VERBOSE" || level == "INFO" || level == "WARN" || level == "ERROR" {
            let ts = Date().formatted(.dateTime.hour().minute().second())
            let line = "[\(ts)] [\(category)] \(message)"
            CrashReporter.shared.appendLog(line)
        }
    }

    // MARK: - Deferred logging during one-time initialization

    private static let deferralDepthKey = "com.psyche.applogger.deferralState"

    private final class DeferralBox {
        var depth = 0
        var buffer: [(String, String, String)] = []
    }

    private static var deferralBox: DeferralBox? {
        Thread.current.threadDictionary[deferralDepthKey] as? DeferralBox
    }

    private static func deferralBoxCreating() -> DeferralBox {
        if let existing = deferralBox { return existing }
        let box = DeferralBox()
        Thread.current.threadDictionary[deferralDepthKey] = box
        return box
    }

    private static var deferDuringCriticalInit: Bool {
        (deferralBox?.depth ?? 0) > 0
    }

    private static func enqueueDeferred(category: String, level: String, message: String) {
        guard let box = deferralBox else { return }
        if box.buffer.count < 512 {
            box.buffer.append((category, level, message))
        }
    }

    /// Run `body` with logging buffered rather than emitted.
    static func withDeferredLogging<T>(_ body: () throws -> T) rethrows -> T {
        let box = deferralBoxCreating()
        box.depth += 1

        defer {
            box.depth -= 1
            let shouldFlush = box.depth == 0
            let pending = shouldFlush ? box.buffer : []
            if shouldFlush {
                box.buffer.removeAll(keepingCapacity: false)
                Thread.current.threadDictionary.removeObject(forKey: deferralDepthKey)
            }

            if !pending.isEmpty {
                DispatchQueue.global(qos: .utility).async {
                    for (category, level, message) in pending {
                        AppLogger(category: category).emit(level, message)
                    }
                }
            }
        }

        return try body()
    }
}
