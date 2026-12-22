import Foundation
import Darwin.Mach
import os

/// Process-wide resource accounting for the failure class that killed 1.14(19): `EXC_RESOURCE` /
/// `PORT_SPACE`, "Exceeded system-wide per-process Port Limit".
enum ResourceDiagnostics {
    private static let logger = AppLogger(category: "ResourceDiag")

    // MARK: - Categorized counters

    private static let guestForks = ManagedAtomic()
    private static let taskInfoCalls = ManagedAtomic()
    private static let threadsCreated = ManagedAtomic()
    private static let threadPortsAcquired = ManagedAtomic()
    private static let threadPortsReleased = ManagedAtomic()
    private static let xpcActive = ManagedAtomic()
    private static let webViewActive = ManagedAtomic()

    /// A guest process fork/clone went through the iSH kernel's fork guard.
    static func noteGuestFork() { guestForks.increment() }

    /// A `task_info` (or equivalent MIG RPC) was issued.
    static func noteTaskInfoCall() { taskInfoCalls.increment() }

    /// A thread was created.
    static func noteThreadCreated() { threadsCreated.increment() }

    /// A `mach_thread_self()` send right was taken on the guest task exit path, and released.
    static func noteThreadPortAcquired() { threadPortsAcquired.increment() }
    static func noteThreadPortReleased() { threadPortsReleased.increment() }

    static func noteXPCConnectionOpened() { xpcActive.increment() }
    static func noteXPCConnectionClosed() { xpcActive.decrement() }
    static func noteWebViewOpened() { webViewActive.increment() }
    static func noteWebViewClosed() { webViewActive.decrement() }

    // MARK: - Port accounting

    /// Number of Mach port names held by this process, or nil if unreadable.
    static func currentPortCount() -> Int? {
        var names: mach_port_name_array_t?
        var nameCount: mach_msg_type_number_t = 0
        var types: mach_port_type_array_t?
        var typeCount: mach_msg_type_number_t = 0

        let kr = mach_port_names(mach_task_self_, &names, &nameCount, &types, &typeCount)
        guard kr == KERN_SUCCESS else { return nil }

        if let names {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: names)),
                          vm_size_t(Int(nameCount) * MemoryLayout<mach_port_name_t>.stride))
        }
        if let types {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: types)),
                          vm_size_t(Int(typeCount) * MemoryLayout<mach_port_type_t>.stride))
        }
        return Int(nameCount)
    }

    /// Live thread count for this process, or nil if unreadable.
    static func currentThreadCount() -> Int? {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS,
              let list else { return nil }
        for i in 0..<Int(count) {
            mach_port_deallocate(mach_task_self_, list[i])
        }
        vm_deallocate(mach_task_self_,
                      vm_address_t(UInt(bitPattern: list)),
                      vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        return Int(count)
    }

    // MARK: - Snapshot

    struct Snapshot {
        let portCount: Int?
        let threadCount: Int?
        let guestForks: UInt64
        let taskInfoCalls: UInt64
        let threadsCreated: UInt64
        /// Threads created since the previous sample - the churn figure.
        let threadsCreatedDelta: UInt64
        let threadPortsAcquired: UInt64
        let threadPortsReleased: UInt64
        let xpcActive: Int
        let webViewActive: Int

        /// Outstanding `mach_thread_self()` rights.
        var threadPortsOutstanding: UInt64 {
            threadPortsAcquired >= threadPortsReleased
                ? threadPortsAcquired - threadPortsReleased : 0
        }

        var portLine: String {
            "port_count=\(portCount.map(String.init) ?? "n/a") "
            + "threads=\(threadCount.map(String.init) ?? "n/a") "
            + "threads_new_60s=\(threadsCreatedDelta)"
        }

        var trackLine: String {
            "guestForks=\(guestForks) taskInfoCalls=\(taskInfoCalls) "
            + "threadsCreated=\(threadsCreated) "
            + "threadPorts=\(threadPortsAcquired)/\(threadPortsReleased) "
            + "threadPortsOutstanding=\(threadPortsOutstanding) "
            + "xpcConnActive=\(xpcActive) webviewActive=\(webViewActive)"
        }
    }

    private static let lastThreadsCreated = ManagedAtomic()

    static func snapshot() -> Snapshot {
        let created = threadsCreated.load()
        let previous = lastThreadsCreated.exchange(created)
        return Snapshot(
            portCount: currentPortCount(),
            threadCount: currentThreadCount(),
            guestForks: guestForks.load(),
            taskInfoCalls: taskInfoCalls.load(),
            threadsCreated: created,
            threadsCreatedDelta: created >= previous ? created - previous : 0,
            threadPortsAcquired: threadPortsAcquired.load(),
            threadPortsReleased: threadPortsReleased.load(),
            xpcActive: Int(xpcActive.load()),
            webViewActive: Int(webViewActive.load())
        )
    }

    // MARK: - Periodic sampling

    /// Observed per-process ceiling from the 2026-09-15 reports (the kernel reported limits of
    /// 114835/114866/114883, i.e. it is not a fixed constant).
    private static let portLimitEstimate = 114_835
    private static let portWarnThreshold = Int(Double(portLimitEstimate) * 0.8)

    private static let sampleInterval: TimeInterval = 60
    nonisolated(unsafe) private static var timer: DispatchSourceTimer?
    private static let timerQueue = DispatchQueue(label: "com.psyche.resourcediag", qos: .utility)
    private static let started = ManagedAtomic()
    private static let startTime = Date()
    /// Warn once per crossing, not once per sample - a sustained high count would otherwise print every
    /// minute for the rest of the session.
    nonisolated(unsafe) private static var warnedAboveThreshold = false
    /// Previous sample, so a quiet app logs nothing.
    nonisolated(unsafe) private static var lastPortCount = 0
    nonisolated(unsafe) private static var lastGuestForks: UInt64 = 0
    nonisolated(unsafe) private static var lastTaskInfoCalls: UInt64 = 0

    /// Begin periodic sampling.
    static func start() {
        guard started.exchange(1) == 0 else { return }
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + sampleInterval, repeating: sampleInterval)
        t.setEventHandler { sampleAndLog() }
        timer = t
        t.resume()
        logger.info("[ResourceDiag] sampling every \(Int(sampleInterval))s (port warn threshold \(portWarnThreshold))")
    }

    private static func sampleAndLog() {
        let s = snapshot()
        let uptime = Int(Date().timeIntervalSince(startTime))

        let portsMoved = s.portCount.map { abs($0 - lastPortCount) >= 200 } ?? false
        let countersMoved = s.guestForks != lastGuestForks
            || s.taskInfoCalls != lastTaskInfoCalls
            || s.threadsCreatedDelta > 0
        if portsMoved || countersMoved || uptime < Int(sampleInterval) * 2 {
            logger.info("[PortMonitor] \(s.portLine) t=+\(uptime)s")
            logger.info("[ResourceTrack] \(s.trackLine)")
        }
        if let p = s.portCount { lastPortCount = p }
        lastGuestForks = s.guestForks
        lastTaskInfoCalls = s.taskInfoCalls

        guard let ports = s.portCount else { return }
        if ports >= portWarnThreshold {
            if !warnedAboveThreshold {
                warnedAboveThreshold = true
                logger.warning("""
                [PortMonitor][WARNING] port_count=\(ports) approaching per-process limit(~\(portLimitEstimate)) \
                — possible port leak. \(s.trackLine)
                """)
            }
        } else {
            warnedAboveThreshold = false
        }
    }

    // MARK: - Crash-report contribution

    /// One-line resource summary for the in-app crash report.
    static func crashReportLines() -> String {
        let s = snapshot()
        var out = "\nPort count:       \(s.portCount.map(String.init) ?? "unavailable")"
        out += "\nLive threads:     \(s.threadCount.map(String.init) ?? "unavailable")"
        out += "\nThreads created:  \(s.threadsCreated) total (+\(s.threadsCreatedDelta) since last sample)"
        out += "\nGuest forks:      \(s.guestForks)"
        out += "\nMIG task_info:    \(s.taskInfoCalls)"
        out += "\nThread ports:     \(s.threadPortsAcquired) taken / \(s.threadPortsReleased) released "
            + "(\(s.threadPortsOutstanding) outstanding)"
        out += "\nXPC connections:  \(s.xpcActive) active"
        out += "\nActive WebViews:  \(s.webViewActive)"
        return out
    }
}

/// Minimal thread-safe counter.
final class ManagedAtomic: @unchecked Sendable {
    private var value: UInt64 = 0
    private var lock = os_unfair_lock_s()

    init() {}

    func increment() {
        os_unfair_lock_lock(&lock)
        value &+= 1
        os_unfair_lock_unlock(&lock)
    }

    func decrement() {
        os_unfair_lock_lock(&lock)
        if value > 0 { value &-= 1 }
        os_unfair_lock_unlock(&lock)
    }

    func load() -> UInt64 {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return value
    }

    func exchange(_ new: UInt64) -> UInt64 {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let old = value
        value = new
        return old
    }
}

// MARK: - C entry points

@_cdecl("psyche_diag_note_guest_fork")
public func psyche_diag_note_guest_fork() {
    ResourceDiagnostics.noteGuestFork()
}

@_cdecl("psyche_diag_note_task_info_call")
public func psyche_diag_note_task_info_call() {
    ResourceDiagnostics.noteTaskInfoCall()
}

@_cdecl("psyche_diag_note_thread_created")
public func psyche_diag_note_thread_created() {
    ResourceDiagnostics.noteThreadCreated()
}

@_cdecl("psyche_diag_note_thread_port_acquired")
public func psyche_diag_note_thread_port_acquired() {
    ResourceDiagnostics.noteThreadPortAcquired()
}

@_cdecl("psyche_diag_note_thread_port_released")
public func psyche_diag_note_thread_port_released() {
    ResourceDiagnostics.noteThreadPortReleased()
}
