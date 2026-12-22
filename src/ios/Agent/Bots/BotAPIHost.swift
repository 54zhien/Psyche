//
//  BotAPIHost.swift
//  Psyche - on-device HTTP/1.1 host for the Bot API (Agent/Bots)
//
//  A small TCP listener built on Network.framework. It owns sockets, framing
//  and timeouts only: every parsed request is handed to `handler` (the app
//  wires `BotAPIRouter.handle` there) and the returned `BotAPIResponse` is
//  serialized back with `Content-Length` + `Connection: close`.
//
//  Decoupled from BotStore / BotAPIService / SwiftUI so lifecycle can be
//  driven from anywhere. Thread-safe; all socket callbacks run on a private
//  serial queue and never touch UI state directly.
//

import Foundation
import Network

final class BotAPIHost: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case stopped
        case starting
        case listening(port: Int)
        case failed(String)
    }

    typealias Handler = @Sendable (BotAPIRequest) -> BotAPIResponse
    typealias StatusHandler = @Sendable (Status) -> Void

    /// Default port when nothing else is configured. Matches the service's
    /// `BotAPIService.defaultPort`; kept here so the host has no app deps.
    static let defaultPort: UInt16 = 8787
    /// Total listener start attempts (first try + retries) before giving up.
    static let maxStartAttempts = 3
    /// Cap concurrent open client connections to prevent FD / memory exhaustion on LAN.
    static let maxConcurrentConnections = 64

    private let queue = DispatchQueue(label: "com.psyche.botapi.host", qos: .userInitiated)
    /// Requests are handled off the socket queue so one long-running send
    /// (or a synchronous wait for a Bot reply) cannot stall other connections
    /// such as `GET .../messages` polls. `BotAPIRouter.handle` is stateless and
    /// the store/dispatcher are internally locked, so concurrent handling is safe.
    private let requestQueue = DispatchQueue(
        label: "com.psyche.botapi.requests",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let stateLock = NSLock()

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: BotTCPConnection] = [:]
    private var handler: Handler?
    private var statusHandler: StatusHandler?

    private var desiredPort: UInt16 = BotAPIHost.defaultPort
    private var generation: UInt64 = 0
    private var running = false
    private var status: Status = .stopped
    private var retryAttempt = 0
    private var retryToken: UInt64 = 0
    private var retryWorkItem: DispatchWorkItem?

    init(statusHandler: StatusHandler? = nil) {
        self.statusHandler = statusHandler
    }

    // MARK: - Public control

    /// Starts (or re-targets) the listener. Any previous listener and its
    /// in-flight connections are torn down first. Non-throwing: bind errors
    /// are reported through `Status` and retried a bounded number of times.
    func start(port: UInt16, handler: @escaping Handler) {
        stateLock.lock()
        generation &+= 1
        let generation = self.generation
        self.handler = handler
        desiredPort = port
        running = true
        retryAttempt = 0
        retryToken &+= 1
        retryWorkItem?.cancel()
        retryWorkItem = nil
        let oldListener = listener
        listener = nil
        let oldConnections = Array(connections.values)
        connections.removeAll()
        stateLock.unlock()

        oldListener?.cancel()
        for connection in oldConnections {
            connection.cancel()
        }
        setStatus(.starting)
        queue.async { [weak self] in
            self?.beginStart(generation: generation)
        }
    }

    func stop() {
        stateLock.lock()
        generation &+= 1
        running = false
        retryToken &+= 1
        retryWorkItem?.cancel()
        retryWorkItem = nil
        let oldListener = listener
        listener = nil
        let oldConnections = Array(connections.values)
        connections.removeAll()
        stateLock.unlock()

        oldListener?.cancel()
        for connection in oldConnections {
            connection.cancel()
        }
        setStatus(.stopped)
    }

    func restart(port: UInt16, handler: @escaping Handler) {
        start(port: port, handler: handler)
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if case .listening = status { return true }
        return false
    }

    var currentStatus: Status {
        stateLock.lock()
        defer { stateLock.unlock() }
        return status
    }

    func setStatusHandler(_ handler: StatusHandler?) {
        stateLock.lock()
        statusHandler = handler
        stateLock.unlock()
    }

    // MARK: - Listener lifecycle (queue: `queue`)

    private func beginStart(generation: UInt64) {
        stateLock.lock()
        let wanted = (generation == self.generation && running && listener == nil)
        let port = desiredPort
        stateLock.unlock()
        guard wanted else { return }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
            }
            let endpointPort: NWEndpoint.Port
            if port == 0 {
                endpointPort = .any
            } else if let raw = NWEndpoint.Port(rawValue: port) {
                endpointPort = raw
            } else {
                handleListenFailure(generation: generation, message: "Invalid port \(port)", failedListener: nil)
                return
            }

            let newListener = try NWListener(using: parameters, on: endpointPort)
            stateLock.lock()
            guard generation == self.generation, running, listener == nil else {
                stateLock.unlock()
                newListener.cancel()
                return
            }
            listener = newListener
            stateLock.unlock()

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self, let newListener else { return }
                self.listenerStateChanged(state, generation: generation, listener: newListener)
            }
            newListener.newConnectionHandler = { [weak self, weak newListener] connection in
                guard let self, let newListener else {
                    connection.cancel()
                    return
                }
                self.accept(connection, generation: generation, listener: newListener)
            }
            newListener.start(queue: queue)
        } catch {
            handleListenFailure(generation: generation, message: error.localizedDescription, failedListener: nil)
        }
    }

    private func listenerStateChanged(_ state: NWListener.State, generation: UInt64, listener: NWListener) {
        switch state {
        case .ready:
            stateLock.lock()
            let isCurrent = (generation == self.generation && self.listener === listener)
            if isCurrent { retryAttempt = 0 }
            let boundPort = Int(listener.port?.rawValue ?? 0)
            stateLock.unlock()
            guard isCurrent else { return }
            setStatus(.listening(port: boundPort))
            AppLogger(category: "BotAPI").info("Bot API server listening on port \(boundPort)")

        case .waiting(let error):
            // Covers "address already in use": NWListener parks in .waiting
            // instead of failing. Treat it as a failed attempt, cancel and retry.
            AppLogger(category: "BotAPI").warning("Bot API listener waiting: \(error.localizedDescription)")
            handleListenFailure(generation: generation, message: error.localizedDescription, failedListener: listener)

        case .failed(let error):
            handleListenFailure(generation: generation, message: error.localizedDescription, failedListener: listener)

        case .cancelled:
            stateLock.lock()
            let wasCurrent = (self.listener === listener)
            if wasCurrent { self.listener = nil }
            stateLock.unlock()
            guard wasCurrent else { return }
            handleListenFailure(generation: generation, message: "Listener stopped unexpectedly", failedListener: nil)

        default:
            break
        }
    }

    private func handleListenFailure(generation: UInt64, message: String, failedListener: NWListener?) {
        stateLock.lock()
        guard generation == self.generation, running else {
            stateLock.unlock()
            failedListener?.cancel()
            return
        }
        if let failedListener, let current = listener, current !== failedListener {
            // A stale callback from a listener we already replaced.
            stateLock.unlock()
            failedListener.cancel()
            return
        }
        let oldListener = listener
        listener = nil
        if retryWorkItem != nil {
            stateLock.unlock()
            oldListener?.cancel()
            failedListener?.cancel()
            return
        }

        retryAttempt += 1
        let attempt = retryAttempt
        let token = retryToken
        let port = desiredPort
        let willRetry = attempt < Self.maxStartAttempts
        var scheduled: DispatchWorkItem?
        if willRetry {
            let item = DispatchWorkItem { [weak self] in
                self?.retryStart(generation: generation, token: token)
            }
            retryWorkItem = item
            scheduled = item
        } else {
            running = false
        }
        stateLock.unlock()

        oldListener?.cancel()
        failedListener?.cancel()

        if let scheduled {
            let delay = min(2.0 * Double(attempt), 6.0)
            queue.asyncAfter(deadline: .now() + delay, execute: scheduled)
            AppLogger(category: "BotAPI").warning(
                "Bot API server could not listen on port \(port) (attempt \(attempt)/\(Self.maxStartAttempts)): \(message). Retrying in \(Int(delay))s."
            )
        } else {
            let finalMessage = "Port \(port) unavailable: \(message)"
            setStatus(.failed(finalMessage))
            AppLogger(category: "BotAPI").error("Bot API server failed to start: \(finalMessage)")
        }
    }

    private func retryStart(generation: UInt64, token: UInt64) {
        stateLock.lock()
        guard generation == self.generation, running, retryToken == token, listener == nil else {
            stateLock.unlock()
            return
        }
        retryWorkItem = nil
        stateLock.unlock()
        beginStart(generation: generation)
    }

    private func accept(_ connection: NWConnection, generation: UInt64, listener: NWListener) {
        stateLock.lock()
        let accepted = (generation == self.generation && running && self.listener === listener
                        && connections.count < Self.maxConcurrentConnections)
        var wrapper: BotTCPConnection?
        if accepted {
            wrapper = BotTCPConnection(
                connection: connection,
                queue: queue,
                requestQueue: requestQueue,
                generation: generation,
                host: self
            )
            connections[ObjectIdentifier(connection)] = wrapper
        }
        let droppedForCap = !accepted && generation == self.generation && running && self.listener === listener
        stateLock.unlock()

        guard let wrapper else {
            if droppedForCap {
                AppLogger(category: "BotAPI").warning("Bot API rejected connection: concurrent limit (\(Self.maxConcurrentConnections)) reached")
            }
            connection.cancel()
            return
        }
        wrapper.start()
    }

    // MARK: - Connection support (queue: `queue`)

    fileprivate func requestHandler(forGeneration generation: UInt64) -> Handler? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard generation == self.generation, running else { return nil }
        return handler
    }

    fileprivate func removeConnection(id: ObjectIdentifier) {
        stateLock.lock()
        connections[id] = nil
        stateLock.unlock()
    }

    private func setStatus(_ newStatus: Status) {
        stateLock.lock()
        let changed = (status != newStatus)
        status = newStatus
        let notify = statusHandler
        stateLock.unlock()
        if changed {
            notify?(newStatus)
        }
    }
}

// MARK: - Connection

/// One accepted TCP connection speaking a single HTTP/1.1 request/response.
/// All methods are called on the host's serial queue.
private final class BotTCPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let requestQueue: DispatchQueue
    private let generation: UInt64
    private weak var host: BotAPIHost?
    private let id: ObjectIdentifier

    private var parser = BotHTTPRequestParser()
    private var requestHandled = false
    private var closed = false
    private var deadlineWorkItem: DispatchWorkItem?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        requestQueue: DispatchQueue,
        generation: UInt64,
        host: BotAPIHost
    ) {
        self.connection = connection
        self.queue = queue
        self.requestQueue = requestQueue
        self.generation = generation
        self.host = host
        self.id = ObjectIdentifier(connection)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .failed, .waiting:
                self.close()
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, !self.closed, !self.requestHandled else { return }
            self.sendErrorAndClose(status: 408, message: "Request timeout")
        }
        deadlineWorkItem = deadline
        queue.asyncAfter(deadline: .now() + BotHTTPLimits.readTimeout, execute: deadline)
        connection.start(queue: queue)
        receiveNext()
    }

    func cancel() {
        close()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed, !self.requestHandled else { return }

            if let data, !data.isEmpty {
                self.parser.append(data)
                switch self.parser.nextOutcome() {
                case .incomplete:
                    if isComplete {
                        self.sendErrorAndClose(status: 400, message: "Incomplete request")
                        return
                    }
                    if error != nil {
                        self.close()
                        return
                    }
                    self.receiveNext()
                    return

                case .failure(let status, let message):
                    self.sendErrorAndClose(status: status, message: message)
                    return

                case .complete(let request):
                    self.handle(request)
                    return
                }
            }

            if isComplete {
                if self.parser.buffer.isEmpty {
                    // Peer opened and closed without sending anything.
                    self.close()
                } else {
                    self.sendErrorAndClose(status: 400, message: "Incomplete request")
                }
                return
            }
            if error != nil {
                self.close()
                return
            }
            self.receiveNext()
        }
    }

    private func handle(_ request: BotHTTPInboundRequest) {
        guard !requestHandled else { return }
        requestHandled = true
        deadlineWorkItem?.cancel()
        deadlineWorkItem = nil

        guard let handler = host?.requestHandler(forGeneration: generation) else {
            close()
            return
        }
        let apiRequest = BotAPIRequest(
            method: request.method,
            path: request.target,
            headers: request.headers,
            body: request.body
        )
        // The router may block for seconds waiting on a Bot turn (send) or
        // run on the same serial queue as socket I/O; run it on the concurrent
        // request queue instead, then hand the response back to the socket
        // queue so all connection state stays confined to one queue.
        requestQueue.async { [weak self] in
            let response = handler(apiRequest)
            self?.queue.async {
                self?.send(response)
            }
        }
    }

    private func send(_ response: BotAPIResponse) {
        let payload = BotHTTPResponseSerializer.serialize(
            status: response.status,
            headers: response.headers,
            body: response.body
        )
        sendPayloadAndClose(payload)
    }

    private func sendErrorAndClose(status: Int, message: String) {
        guard !closed, !requestHandled else {
            close()
            return
        }
        requestHandled = true
        deadlineWorkItem?.cancel()
        deadlineWorkItem = nil
        let payload = BotHTTPResponseSerializer.errorResponse(status: status, message: message)
        sendPayloadAndClose(payload)
    }

    private func sendPayloadAndClose(_ payload: Data) {
        guard !closed else { return }
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
        let writeDeadline = DispatchWorkItem { [weak self] in
            self?.close()
        }
        queue.asyncAfter(deadline: .now() + BotHTTPLimits.writeTimeout, execute: writeDeadline)
    }

    private func close() {
        guard !closed else { return }
        closed = true
        deadlineWorkItem?.cancel()
        deadlineWorkItem = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        host?.removeConnection(id: id)
        host = nil
    }
}
