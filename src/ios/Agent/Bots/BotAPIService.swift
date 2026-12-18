//
//  BotAPIService.swift
//  Psyche - app-side wiring for the Bot API / webhook server (Agent/Bots)
//
//  Owns the process-wide pieces:
//    * persistent `BotWebhookStore` under ApplicationSupport/Psyche/bots/api
//    * `BotAPITriggerDispatcher` (Bot runtime bridge + thread state)
//    * `BotAPIRouter` (the only request entry point; the host never
//      re-implements routing/auth)
//    * `BotAPIHost` (NWListener) with lifecycle driven by settings/foreground
//
//  Coordinator wiring (BotAppServices is owned elsewhere):
//    1. `BotAppServices.start()`: `BotAPIService.shared.start()`
//    2. `BotAppServices.appDidEnterBackground()`:
//       `BotAPIService.shared.applicationDidEnterBackground()`
//    3. `BotAppServices.appWillEnterForeground()`:
//       `BotAPIService.shared.applicationWillEnterForeground()`
//  `start()`/`applicationWillEnterForeground()` are no-ops unless the user
//  enabled the server (UserDefaults keys in `BotAPIConfiguration`).
//

import Combine
import Darwin
import Dispatch
import Foundation

enum BotAPIConfiguration {
    static let enabledKey = "botAPI.enabled"
    static let portKey = "botAPI.port"
    static let defaultPort: UInt16 = BotAPIHost.defaultPort
    static let minimumPort: UInt16 = 1024
    static let maximumPort: UInt16 = 65535
    /// BotAPIRouter's route prefix: POST/GET `<prefix>/<botId>/messages`,
    /// GET `<prefix>/<botId>/status`.
    static let routePrefix = "/hooks/api/bots"

    static func isValidPort(_ port: UInt16) -> Bool {
        port >= minimumPort && port <= maximumPort
    }
}

@MainActor
final class BotAPIService: ObservableObject {
    static let shared = BotAPIService()

    /// Shared on-disk store (endpoints + attempts). UI and router use the same
    /// instance; `BotWebhookStore` is internally locked.
    let store: BotWebhookStore
    let dispatcher: BotAPITriggerDispatcher
    let host: BotAPIHost
    let router: BotAPIRouter

    /// UserDefaults keys are exposed through `BotAPIConfiguration`.
    private let defaults: UserDefaults

    @Published private(set) var isEnabled: Bool
    @Published private(set) var port: UInt16
    @Published private(set) var isRunning = false
    @Published private(set) var boundPort: Int?
    @Published private(set) var lastErrorDescription: String?

    private var isForeground = true

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("api", isDirectory: true)
        let store = BotWebhookStore(directory: directory)
        self.store = store

        let dispatcher = BotAPITriggerDispatcher()
        self.dispatcher = dispatcher
        // requiresSignature stays at BotAPIRouter's default (false) so the
        // router semantics match the standalone webhook API checks; every
        // request still must present a valid endpoint key.
        self.router = BotAPIRouter(
            store: store,
            dispatcher: { dispatch in
                dispatcher.dispatch(dispatch)
            },
            threadStatus: { botId, threadId in
                dispatcher.threadStatus(botId: botId, threadId: threadId)
            },
            approvalList: { botId, threadId in
                BotApprovalMainActorBridge.run {
                    BotApprovalCenter.shared.pendingSnapshots(botId: botId, sessionId: threadId)
                }
            },
            approvalResolve: { botId, threadId, approvalId, allow in
                BotApprovalMainActorBridge.run {
                    BotApprovalCenter.shared.resolvePendingApproval(
                        botId: botId,
                        sessionId: threadId,
                        approvalId: approvalId,
                        allow: allow
                    )
                } ?? false
            }
        )

        let host = BotAPIHost()
        self.host = host

        let enabled = defaults.bool(forKey: BotAPIConfiguration.enabledKey)
        let resolvedPort: UInt16
        if let intValue = defaults.object(forKey: BotAPIConfiguration.portKey) as? Int,
           intValue >= Int(BotAPIConfiguration.minimumPort),
           intValue <= Int(BotAPIConfiguration.maximumPort),
           let value = UInt16(exactly: intValue) {
            resolvedPort = value
        } else if let stringValue = defaults.object(forKey: BotAPIConfiguration.portKey) as? String,
                  let intValue = Int(stringValue),
                  intValue >= Int(BotAPIConfiguration.minimumPort),
                  intValue <= Int(BotAPIConfiguration.maximumPort),
                  let value = UInt16(exactly: intValue) {
            resolvedPort = value
        } else {
            resolvedPort = BotAPIConfiguration.defaultPort
        }
        self.isEnabled = enabled
        self.port = resolvedPort

        host.setStatusHandler { [weak self] status in
            Task { @MainActor [weak self] in
                self?.applyHostStatus(status)
            }
        }
    }

    // MARK: - Coordinator lifecycle hooks

    /// Call from `BotAppServices.start()`. Starts listening only when the
    /// user enabled the server.
    func start() {
        guard isEnabled, isForeground else {
            host.stop()
            return
        }
        lastErrorDescription = nil
        host.start(port: port, handler: makeHostHandler())
    }

    /// Stops listening without changing the persisted enabled flag.
    func stop() {
        host.stop()
    }

    func restart() {
        start()
    }

    func applicationDidEnterBackground() {
        isForeground = false
        host.stop()
    }

    func applicationWillEnterForeground() {
        isForeground = true
        if isEnabled {
            start()
        }
    }

    // MARK: - Settings

    /// Persists `botAPI.enabled` and starts/stops the listener immediately.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: BotAPIConfiguration.enabledKey)
        if enabled, isForeground {
            start()
        } else {
            host.stop()
            lastErrorDescription = nil
            isRunning = false
            boundPort = nil
        }
    }

    /// Validates and persists `botAPI.port`. Restarts the listener on the new
    /// port when the server is enabled and the app is foreground. Returns
    /// false when the port is outside the allowed range.
    @discardableResult
    func setPort(_ newPort: UInt16) -> Bool {
        guard BotAPIConfiguration.isValidPort(newPort) else { return false }
        guard newPort != port else { return true }
        port = newPort
        defaults.set(Int(newPort), forKey: BotAPIConfiguration.portKey)
        if isEnabled, isForeground {
            lastErrorDescription = nil
            host.start(port: newPort, handler: makeHostHandler())
        }
        return true
    }

    // MARK: - Derived state

    var displayedPort: Int {
        boundPort ?? Int(port)
    }

    /// Base URL for clients. Uses the first local IPv4 address (Wi-Fi /
    /// hotspot) when one exists, otherwise loopback.
    func baseURL(host hostOverride: String? = nil) -> String {
        let displayHost = hostOverride ?? Self.localIPv4Addresses().first ?? "127.0.0.1"
        return "http://\(displayHost):\(displayedPort)"
    }

    func messagesPath(botId: String) -> String {
        "\(BotAPIConfiguration.routePrefix)/\(botId)/messages"
    }

    func statusPath(botId: String) -> String {
        "\(BotAPIConfiguration.routePrefix)/\(botId)/status"
    }

    func messagesURL(botId: String, host hostOverride: String? = nil) -> String {
        baseURL(host: hostOverride) + messagesPath(botId: botId)
    }

    func statusURL(botId: String, host hostOverride: String? = nil) -> String {
        baseURL(host: hostOverride) + statusPath(botId: botId)
    }

    /// Human-readable state for settings rows.
    var statusDescription: String {
        if !isEnabled { return AppLocalized("Off") }
        if let lastErrorDescription {
            return AppLocalized("Not running: \(lastErrorDescription)")
        }
        if isRunning {
            return AppLocalized("Listening on port \(displayedPort)")
        }
        return isForeground ? AppLocalized("Starting…") : AppLocalized("Paused while in background")
    }

    // MARK: - Host bridge

    private func makeHostHandler() -> BotAPIHost.Handler {
        let router = self.router
        return { request in
            router.handle(request)
        }
    }

    private func applyHostStatus(_ status: BotAPIHost.Status) {
        switch status {
        case .stopped:
            isRunning = false
            boundPort = nil
        case .starting:
            isRunning = false
            boundPort = nil
        case .listening(let port):
            isRunning = true
            boundPort = port
            lastErrorDescription = nil
        case .failed(let message):
            isRunning = false
            boundPort = nil
            lastErrorDescription = message
        }
    }

    // MARK: - Local addresses

    /// Active non-loopback IPv4 addresses, Wi-Fi (`en*`) first.
    static func localIPv4Addresses() -> [String] {
        var results: [(name: String, address: String)] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            defer { cursor = pointer.pointee.ifa_next }
            let flags = Int32(bitPattern: pointer.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let address = pointer.pointee.ifa_addr,
                  Int32(address.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: pointer.pointee.ifa_name)
            if name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw")
                || name.hasPrefix("bridge") || name.hasPrefix("ipsec") || name.hasPrefix("anpi") {
                continue
            }
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let ip: String? = hostBuffer.withUnsafeMutableBufferPointer { buffer -> String? in
                let result = getnameinfo(
                    address,
                    socklen_t(address.pointee.sa_len),
                    buffer.baseAddress,
                    socklen_t(buffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                guard result == 0, let base = buffer.baseAddress else { return nil }
                return String(cString: base)
            }
            guard let ip, !ip.isEmpty, !results.contains(where: { $0.address == ip }) else { continue }
            results.append((name: name, address: ip))
        }

        results.sort { lhs, rhs in
            let lhsWiFi = lhs.name.hasPrefix("en")
            let rhsWiFi = rhs.name.hasPrefix("en")
            if lhsWiFi != rhsWiFi { return lhsWiFi }
            return lhs.name < rhs.name
        }
        return results.map(\.address)
    }
}

// MARK: - Bot approval MainActor bridge

/// Lock-protected result box for the synchronous background-to-main bridge.
private final class BotApprovalBridgeState<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: T?
    private var hasValue = false
    private var abandoned = false

    func finish(_ value: T) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !abandoned else { return false }
        storedValue = value
        hasValue = true
        return true
    }

    /// Mark the bridge as timed out; returns a value that landed right at the
    /// deadline, if any.
    func cancel() -> T? {
        lock.lock()
        defer { lock.unlock() }
        abandoned = true
        return hasValue ? storedValue : nil
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandoned
    }

    func value() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return hasValue ? storedValue : nil
    }
}

private enum BotApprovalMainActorBridge {
    /// Run `work` on the main actor and wait up to `timeout` for its result.
    /// The Bot API host invokes the router from its background request queue,
    /// so waiting on the semaphore never blocks the main actor itself. When
    /// the caller is already on the main thread (tests, previews),
    /// `assumeIsolated` runs the work directly instead of deadlocking. On
    /// timeout the queued task is abandoned before it starts and `nil` is
    /// returned, so the HTTP request can never hang forever.
    static func run<T: Sendable>(
        timeout: DispatchTimeInterval = .seconds(2),
        _ work: @escaping @Sendable @MainActor () -> T
    ) -> T? {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { work() }
        }
        let state = BotApprovalBridgeState<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            guard !state.isCancelled() else {
                semaphore.signal()
                return
            }
            let result = work()
            if state.finish(result) {
                semaphore.signal()
            }
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            return state.cancel()
        }
        return state.value()
    }
}
