//
//  PerfTrace.swift
//  Psyche
//

import Foundation
import QuartzCore

enum PerfTrace {

    #if DEBUG
    private static let logger = AppLogger(category: "PerfTrace")

    /// Runtime opt-in.
    nonisolated(unsafe) private static var _enabled = false

    /// Whether span timing + stack capture is currently active.
    static var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _enabled
    }

    /// Enable span timing. `thresholdMs` sets the trip point (default 16ms = one 60fps frame).
    static func start(thresholdMs: Double? = nil, throttleWindow: Double? = nil) {
        lock.lock()
        if let t = thresholdMs { PerfTrace.thresholdMs = min(max(t, 1), 5000) }
        if let w = throttleWindow { PerfTrace.throttleWindow = max(w, 0) }
        _enabled = true
        lock.unlock()
        logger.info("PerfTrace enabled (threshold=\(String(format: "%.0f", PerfTrace.thresholdMs))ms)")
    }

    /// Disable span timing and flush any pending worst-samples.
    static func stop() {
        lock.lock()
        _enabled = false
        lock.unlock()
        flushAll()
        logger.info("PerfTrace disabled")
    }

    /// Default jank threshold: one frame at 60Hz.
    static var thresholdMs: Double = 16.0

    /// Per-label throttle so a single scroll gesture that trips the same closure 200× does not flood the
    /// log - the implementation keep the SLOWEST sample per label inside each window and emit it once per
    /// `throttleWindow`.
    static var throttleWindow: Double = 0.5

    private struct Pending {
        var worstMs: Double
        var worstStack: [String]
        var count: Int
        var windowStart: Double
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: [String: Pending] = [:]
    #endif

    /// Time a synchronous closure.
    @inline(__always)
    @discardableResult
    static func measure<T>(_ label: String,
                           thresholdMs: Double? = nil,
                           _ body: () -> T) -> T {
        #if DEBUG
        lock.lock()
        let on = _enabled
        lock.unlock()
        guard on else { return body() }

        let start = CACurrentMediaTime()
        let result = body()
        let elapsedMs = (CACurrentMediaTime() - start) * 1000.0
        let limit = thresholdMs ?? PerfTrace.thresholdMs
        if elapsedMs >= limit {
            let stack = Thread.callStackSymbols
            record(label: label, ms: elapsedMs, stack: stack)
        }
        return result
        #else
        return body()
        #endif
    }

    #if DEBUG
    /// Coalesce by label within a throttle window, keep the worst, emit once.
    private static func record(label: String, ms: Double, stack: [String]) {
        let now = CACurrentMediaTime()
        var emit: (worstMs: Double, count: Int, stack: [String])?
        lock.lock()
        if var p = pending[label] {
            if now - p.windowStart >= throttleWindow {
                emit = (p.worstMs, p.count, p.worstStack)
                p = Pending(worstMs: ms, worstStack: stack, count: 1, windowStart: now)
            } else {
                p.count += 1
                if ms > p.worstMs { p.worstMs = ms; p.worstStack = stack }
            }
            pending[label] = p
        } else {
            pending[label] = Pending(worstMs: ms, worstStack: stack, count: 1, windowStart: now)
        }
        lock.unlock()
        if let e = emit { flush(label: label, e: e) }
    }

    private static func flush(label: String, e: (worstMs: Double, count: Int, stack: [String])) {
        let trimmed = e.stack
            .drop { $0.contains("PerfTrace") }
            .prefix(24)
        var lines = ["[JANK] \(label) worst=\(String(format: "%.1f", e.worstMs))ms hits=\(e.count) (threshold=\(String(format: "%.0f", thresholdMs))ms)"]
        for (i, f) in trimmed.enumerated() {
            lines.append("  #\(i) \(f)")
        }
        logger.warning(lines.joined(separator: "\n"))
    }

    /// Force-emit any pending worst-sample for every label.
    static func flushAll() {
        lock.lock()
        let snapshot = pending
        pending.removeAll()
        lock.unlock()
        for (label, p) in snapshot {
            flush(label: label, e: (p.worstMs, p.count, p.worstStack))
        }
    }
    #endif
}
