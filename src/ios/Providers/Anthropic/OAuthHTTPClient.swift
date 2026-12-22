import Foundation
import SwiftAnthropic
import os.log

private let logger = AppLogger(category: "AnthropicStreamTransport")

/// place.
enum ClaudeCLIMimicry {
    static let headers: [String: String] = [
        "User-Agent": "claude-cli/2.1.280 (external, cli)",
        "X-Stainless-Lang": "js",
        "X-Stainless-Package-Version": "0.106.0",
        "X-Stainless-OS": "Linux",
        "X-Stainless-Arch": "arm64",
        "X-Stainless-Runtime": "node",
        "X-Stainless-Runtime-Version": "v24.18.0",
        "X-Stainless-Retry-Count": "0",
        "X-Stainless-Timeout": "600",
        "X-App": "cli",
        "Anthropic-Dangerous-Direct-Browser-Access": "true",
    ]

    /// Apply every mimicry header to `request`.
    static func apply(to request: NSMutableURLRequest) {
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    }

    /// Apply every mimicry header to `request`.
    static func apply(to request: inout URLRequest) {
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    }
}

/// Replaces `x-api-key` with `Authorization: Bearer` via a custom URLProtocol.
final class OAuthHTTPClient: HTTPClient {

    private let underlying: URLSessionHTTPClientAdapter
    private let registryId: String

    init(tokenProvider: @escaping @Sendable () async throws -> String, quotaInstanceId: String? = nil) {
        let box = TokenBox()
        box.set(tokenProvider)
        box.quotaInstanceId = quotaInstanceId
        let rid = UUID().uuidString
        self.registryId = rid
        TokenBoxRegistry.shared.register(id: rid, box: box)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = anthropicRequestIdleTimeout
        config.protocolClasses = [OAuthURLProtocol.self]
        config.httpAdditionalHeaders = (config.httpAdditionalHeaders ?? [:]).merging(
            ["X-Psyche-OAuth-UUID": rid]) { _, new in new }
        let session = URLSession(configuration: config)
        self.underlying = URLSessionHTTPClientAdapter(urlSession: session)
    }

    deinit {
        TokenBoxRegistry.shared.deregister(id: registryId)
    }

    func data(for request: HTTPRequest) async throws -> (Data, HTTPResponse) {
        try await underlying.data(for: request)
    }

    func bytes(for request: HTTPRequest) async throws -> (HTTPByteStream, HTTPResponse) {
        try await underlying.bytes(for: request)
    }
}

// MARK: - Last Error Body Capture

/// Thread-safe storage for the last HTTP error body from the Anthropic API.
final class LastAPIErrorBody: @unchecked Sendable {
    static let shared = LastAPIErrorBody()
    private let lock = NSLock()
    private var _body: String?
    private var _statusCode: Int?

    /// The status is captured ALONGSIDE the body because the SwiftAnthropic SDK surfaces only a description
    /// string, and classifying by searching that string for "500"/"503"/… matches any digits anywhere in
    /// it.
    func set(_ body: String?, statusCode: Int? = nil) {
        lock.lock()
        _body = body
        _statusCode = statusCode
        lock.unlock()
    }

    /// Atomically read and clear the last error body.
    func take() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let val = _body
        _body = nil
        return val
    }

    /// Atomically read and clear the last error body together with the HTTP status it arrived with.
    func takeWithStatus() -> (body: String?, statusCode: Int?) {
        lock.lock()
        defer { lock.unlock() }
        let val = (_body, _statusCode)
        _body = nil
        _statusCode = nil
        return val
    }
}

// MARK: - Last Request Body Capture (Debug)

#if DEBUG

/// Read request body from httpBody or httpBodyStream.
private func readRequestBodyData(from request: NSMutableURLRequest) -> Data? {
    if let body = request.httpBody, !body.isEmpty {
        return body
    }
    if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65_536)
        defer { buf.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buf, maxLength: 65_536)
            if read <= 0 { break }
            data.append(buf, count: read)
        }
        if !data.isEmpty {
            request.httpBody = data
            return data
        }
    }
    return nil
}

/// Token usage captured from a completed LLM response.
struct CapturedUsage {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
}

/// A single captured API round-trip for debug inspection.
final class CapturedAPIRequest {
    let provider: String
    let timestamp: Date
    let requestBody: String
    var requestHeaders: [String: String]?
    var requestURL: String?
    var requestMethod: String?
    var usage: CapturedUsage?
    var durationMs: Int?
    var responseStatusCode: Int?
    var responseHeaders: [String: String]?
    var responseBody: String?
    /// Optional usage label (e.g. "compact", "title").
    var tag: String?
    private let maxResponseBodySize = 65_536

    init(provider: String, timestamp: Date, requestBody: String) {
        self.provider = provider
        self.timestamp = timestamp
        self.requestBody = requestBody
    }

    /// Append a chunk of response data (SSE events arrive incrementally).
    func appendResponseBody(_ chunk: String) {
        if let existing = responseBody {
            guard existing.count < maxResponseBodySize else { return }
            responseBody = existing + chunk
        } else {
            responseBody = chunk
        }
    }

    /// Format as copyable text.
    func formatted(index: Int) -> String {
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm:ss"
        var header = "// --- #\(index) \(provider) \(tf.string(from: timestamp))"
        if let d = durationMs {
            header += " \(d)ms"
        }
        if let s = responseStatusCode {
            header += " HTTP \(s)"
        }
        if let u = usageFromResponseBody() ?? usage {
            header += " | in:\(u.inputTokens) out:\(u.outputTokens)"
            if u.cacheCreationTokens > 0 { header += " cache_create:\(u.cacheCreationTokens)" }
            if u.cacheReadTokens > 0 { header += " cache_read:\(u.cacheReadTokens)" }
        }
        header += " ---"

        var sections = [header]

        if let method = requestMethod, let url = requestURL {
            sections.append("// \(method) \(url)")
        }
        if let rh = requestHeaders, !rh.isEmpty {
            let filtered = rh.filter { !["authorization", "x-api-key"].contains($0.key.lowercased()) }
            if !filtered.isEmpty {
                sections.append("// Request Headers: " + filtered.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value)" }.joined(separator: " | "))
            }
        }
        sections.append(requestBody)

        if let rb = responseBody, !rb.isEmpty {
            sections.append("// --- Response (\(rb.count) chars) ---")
            sections.append(rb)
        }

        return sections.joined(separator: "\n")
    }

    /// Reconstruct the round-trip's usage from its own captured Anthropic SSE stream. `message_start`
    /// carries the input / cache tokens; `message_delta` carries the final `output_tokens`.
    private func usageFromResponseBody() -> CapturedUsage? {
        guard let body = responseBody else { return nil }

        func intField(_ key: String, in text: String) -> Int? {
            guard let r = text.range(of: "\"\(key)\"\\s*:\\s*(\\d+)", options: .regularExpression) else { return nil }
            let digits = text[r].drop { $0 != ":" }.dropFirst().filter { $0.isNumber }
            return Int(digits)
        }

        let startUsage = body.range(of: "\"type\"\\s*:\\s*\"message_start\"", options: .regularExpression)
            .map { String(body[$0.lowerBound...].prefix(600)) }
        let lastDelta: String? = {
            guard let last = body.range(of: "message_delta", options: .backwards) else { return nil }
            return String(body[last.lowerBound...].prefix(400))
        }()

        let input = startUsage.flatMap { intField("input_tokens", in: $0) }
        let cacheCreate = startUsage.flatMap { intField("cache_creation_input_tokens", in: $0) }
        let cacheRead = startUsage.flatMap { intField("cache_read_input_tokens", in: $0) }
        let output = lastDelta.flatMap { intField("output_tokens", in: $0) }

        guard output != nil || input != nil else { return nil }
        return CapturedUsage(
            inputTokens: input ?? 0,
            outputTokens: output ?? 0,
            cacheCreationTokens: cacheCreate ?? 0,
            cacheReadTokens: cacheRead ?? 0
        )
    }
}

/// Thread-safe ring buffer of the last N API round-trips, for debug copying.
final class LastAPIRequestBody: @unchecked Sendable {
    static let shared = LastAPIRequestBody()
    private let lock = NSLock()
    private let maxEntries = 5
    private var _entries: [CapturedAPIRequest] = []
    /// Latest captured request per tag - survives ring eviction.
    private var _sticky: [String: CapturedAPIRequest] = [:]
    /// When true, `set(...)` stops capturing new requests. `set` is the single entry point for every
    /// provider (the truncation choke point noted below), so gating it here covers all ~10 call sites at
    /// once.
    private var _paused = false

    /// Stop/resume capturing new LLM requests.
    func setPaused(_ paused: Bool) {
        lock.lock()
        _paused = paused
        lock.unlock()
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _paused
    }

    /// Append a new request.
    private static let maxStoredBodySize = 512 * 1024
    /// Append a new request and RETURN the created entry as a token.
    @discardableResult
    func set(_ body: String?, provider: String = "Anthropic", tag: String? = nil) -> CapturedAPIRequest? {
        guard var body else { return nil }
        if body.utf8.count > Self.maxStoredBodySize {
            body = String(body.prefix(Self.maxStoredBodySize))
                + "\n... [truncated: \(body.utf8.count) bytes total]"
        }
        lock.lock()
        guard !_paused else {
            lock.unlock()
            return nil
        }
        let entry = CapturedAPIRequest(provider: provider, timestamp: Date(), requestBody: body)
        entry.tag = tag
        _entries.append(entry)
        if _entries.count > maxEntries {
            _entries.removeFirst(_entries.count - maxEntries)
        }
        if let tag {
            _sticky[tag] = entry
        }
        lock.unlock()
        return entry
    }

    /// Update the most recent entry with response usage and duration.
    func updateLatest(usage: CapturedUsage, durationMs: Int? = nil) {
        lock.lock()
        if !_paused, let last = _entries.last {
            last.usage = usage
            last.durationMs = durationMs
        }
        lock.unlock()
    }

    func updateLatest(usage: CapturedUsage, durationMs: Int? = nil, on entry: CapturedAPIRequest?) {
        guard let entry else { updateLatest(usage: usage, durationMs: durationMs); return }
        lock.lock()
        entry.usage = usage
        entry.durationMs = durationMs
        lock.unlock()
    }

    /// Record HTTP response metadata on the most recent entry (called from URLProtocol).
    func setHTTPResponse(statusCode: Int, headers: [String: String]?) {
        lock.lock()
        if !_paused, let last = _entries.last {
            last.responseStatusCode = statusCode
            last.responseHeaders = headers
        }
        lock.unlock()
    }

    func setHTTPResponse(statusCode: Int, headers: [String: String]?, on entry: CapturedAPIRequest?) {
        guard let entry else { setHTTPResponse(statusCode: statusCode, headers: headers); return }
        lock.lock()
        entry.responseStatusCode = statusCode
        entry.responseHeaders = headers
        lock.unlock()
    }

    /// Record request metadata on the most recent entry (called from URLProtocol).
    func setRequestMeta(url: String?, method: String?, headers: [String: String]?) {
        lock.lock()
        if !_paused, let last = _entries.last {
            last.requestURL = url
            last.requestMethod = method
            last.requestHeaders = headers
        }
        lock.unlock()
    }

    func setRequestMeta(url: String?, method: String?, headers: [String: String]?, on entry: CapturedAPIRequest?) {
        guard let entry else { setRequestMeta(url: url, method: method, headers: headers); return }
        lock.lock()
        entry.requestURL = url
        entry.requestMethod = method
        entry.requestHeaders = headers
        lock.unlock()
    }

    /// Append a chunk of response body to the most recent entry (SSE streaming).
    func appendResponseBody(_ chunk: String) {
        lock.lock()
        if !_paused { _entries.last?.appendResponseBody(chunk) }
        lock.unlock()
    }

    func appendResponseBody(_ chunk: String, on entry: CapturedAPIRequest?) {
        guard let entry else { appendResponseBody(chunk); return }
        lock.lock()
        entry.appendResponseBody(chunk)
        lock.unlock()
    }

    /// Get the most recent request body (backward-compatible).
    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return _entries.last?.requestBody
    }

    /// Promote the most recent ring entry to a sticky slot under `tag`.
    func tagLatest(_ tag: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let last = _entries.last else { return }
        last.tag = tag
        _sticky[tag] = last
    }

    /// Get all captured requests, newest last.
    func getAll() -> [CapturedAPIRequest] {
        lock.lock()
        defer { lock.unlock() }
        let ringSet = Set(_entries.map { ObjectIdentifier($0) })
        let stickyOnly = _sticky.values.filter { !ringSet.contains(ObjectIdentifier($0)) }
        if stickyOnly.isEmpty { return _entries }
        let merged = (_entries + stickyOnly).sorted { $0.timestamp < $1.timestamp }
        return merged
    }

    func clear() {
        lock.lock()
        _entries.removeAll()
        _sticky.removeAll()
        lock.unlock()
    }
}
#endif

// MARK: - Thread-safe token provider container

private final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _provider: (@Sendable () async throws -> String)?
    /// The provider instance these requests belong to, so the URLProtocol can credit a reply's usage
    /// headers to it.
    var quotaInstanceId: String?

    func set(_ provider: @escaping @Sendable () async throws -> String) {
        lock.lock()
        _provider = provider
        lock.unlock()
    }

    func get() -> (@Sendable () async throws -> String)? {
        lock.lock()
        defer { lock.unlock() }
        return _provider
    }

    /// Fetch token asynchronously.
    func fetchToken(completion: @escaping (Result<String, Error>) -> Void) {
        guard let provider = get() else {
            completion(.failure(NSError(domain: "OAuthHTTPClient", code: -1,
                                       userInfo: [NSLocalizedDescriptionKey: "No token provider"])))
            return
        }
        Task.detached {
            do {
                let token = try await provider()
                completion(.success(token))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

// MARK: - Token Box Registry

/// Thread-safe global registry mapping UUID → TokenBox.
private final class TokenBoxRegistry: @unchecked Sendable {
    static let shared = TokenBoxRegistry()
    private let lock = NSLock()
    private var boxes: [String: TokenBox] = [:]

    func register(id: String, box: TokenBox) {
        lock.lock()
        boxes[id] = box
        lock.unlock()
    }

    func deregister(id: String) {
        lock.lock()
        boxes.removeValue(forKey: id)
        lock.unlock()
    }

    func box(for id: String) -> TokenBox? {
        lock.lock()
        defer { lock.unlock() }
        return boxes[id]
    }
}

// MARK: - URLProtocol that swaps auth headers

/// Idle timeout for Anthropic API requests: how long the server may send no bytes before the request
/// fails.
let anthropicRequestIdleTimeout: TimeInterval = 600

/// Session for the inner, real network request made by our Anthropic URLProtocols (OAuth /
/// eager-streaming / dual-auth).
func makeInnerProtocolSession(delegate: URLSessionDataDelegate) -> URLSession {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = anthropicRequestIdleTimeout
    return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
}

/// Intercepts outgoing requests that contain `x-api-key`, removes it, and injects `Authorization:
/// Bearer <token>` + the OAuth beta header.
private final class OAuthURLProtocol: URLProtocol, URLSessionDataDelegate {

    private lazy var innerSession: URLSession = makeInnerProtocolSession(delegate: self)
    private var innerTask: URLSessionDataTask?
    /// Instance this request belongs to (from its TokenBox).
    private var quotaInstanceId: String?
    #if DEBUG
    /// This request instance's capture entry, so response/usage updates target it and not `_entries.last`.
    private var captureToken: CapturedAPIRequest?
    #endif
    private var isStopped = false
    private let stateLock = NSLock()


    // MARK: - URLProtocol overrides

    override class func canInit(with request: URLRequest) -> Bool {
        guard request.value(forHTTPHeaderField: "x-api-key") != nil else { return false }
        return URLProtocol.property(forKey: "OAuthHandled", in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: "OAuthHandled", in: mutable)

        logger.info("[URLProtocol] Intercepted: \(mutable.httpMethod ?? "?") \(mutable.url?.absoluteString ?? "?")")

        let oauthUUID = mutable.value(forHTTPHeaderField: "X-Psyche-OAuth-UUID") ?? ""
        mutable.setValue(nil, forHTTPHeaderField: "X-Psyche-OAuth-UUID")

        guard let tokenBox = TokenBoxRegistry.shared.box(for: oauthUUID) else {
            logger.error("[URLProtocol] No TokenBox found for UUID \(oauthUUID)")
            client?.urlProtocol(self, didFailWithError: NSError(domain: "OAuthHTTPClient", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No token provider for this request"]))
            return
        }

        quotaInstanceId = tokenBox.quotaInstanceId

        mutable.setValue(nil, forHTTPHeaderField: "x-api-key")

        let existing = mutable.value(forHTTPHeaderField: "anthropic-beta") ?? ""
        let mimicryBetas = [
            "claude-code-20250219",
            "oauth-2025-04-20",
            "interleaved-thinking-2025-05-14",
            "prompt-caching-scope-2026-01-05",
            "effort-2025-11-24",
            "context-management-2025-06-27",
            "extended-cache-ttl-2025-04-11",
        ]
        var flags = existing.isEmpty ? [] : existing.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for flag in mimicryBetas where !flags.contains(flag) {
            flags.append(flag)
        }
        mutable.setValue(flags.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")

        ClaudeCLIMimicry.apply(to: mutable)

        #if DEBUG
        AgentRequestTrace.shared.step("urlprotocol.intercept", detail: "httpBody=\(mutable.httpBody?.count ?? -1) httpBodyStream=\(mutable.httpBodyStream != nil)")
        #endif
        RequestBodyPatcher.materializeBodyStream(mutable)
        #if DEBUG
        AgentRequestTrace.shared.step("urlprotocol.afterMaterialize", detail: "httpBody=\(mutable.httpBody?.count ?? -1) httpBodyStream=\(mutable.httpBodyStream != nil)")
        #endif

        RequestBodyPatcher.applyOAuthBodyPatches(to: mutable)
        #if DEBUG
        AgentRequestTrace.shared.step("urlprotocol.afterPatchers", detail: "httpBody=\(mutable.httpBody?.count ?? -1)")
        #endif

        let capturedBody = mutable.httpBody ?? Data()
        mutable.httpBody = nil
        #if DEBUG
        AgentRequestTrace.shared.step("urlprotocol.capturedBody", detail: "bytes=\(capturedBody.count)")
        #endif

        mutable.setValue(nil, forHTTPHeaderField: "Content-Length")

        tokenBox.fetchToken { [weak self] result in
            guard let self else { return }
            self.stateLock.lock()
            let stopped = self.isStopped
            self.stateLock.unlock()
            guard !stopped else { return }

            switch result {
            case .failure(let error):
                logger.error("[URLProtocol] Token fetch error: \(error.localizedDescription)")
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            case .success(let token):
                mutable.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                logger.info("[URLProtocol] Set Bearer token (len=\(token.count))")
            }

            #if DEBUG
            let headers = mutable.allHTTPHeaderFields ?? [:]
            var headerLines: [String] = ["[URLProtocol] Final Headers:"]
            for key in headers.keys.sorted() {
                headerLines.append("  " + LogRedaction.headerLine(key, headers[key] ?? ""))
            }
            logger.debug("\(headerLines.joined(separator: "\n"))")

            do {
                let prettyCap = 256 * 1024
                let formatted: String
                if capturedBody.count > prettyCap {
                    var head: String?
                    for backoff in 0..<4 {
                        head = String(data: capturedBody.prefix(prettyCap - backoff), encoding: .utf8)
                        if head != nil { break }
                    }
                    formatted = (head ?? "(binary \(capturedBody.count) bytes)")
                        + "\n... [truncated: \(capturedBody.count) bytes total]"
                } else if let json = try? JSONSerialization.jsonObject(with: capturedBody),
                   let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
                   let prettyStr = String(data: pretty, encoding: .utf8) {
                    formatted = prettyStr
                } else {
                    formatted = String(data: capturedBody, encoding: .utf8) ?? "(binary \(capturedBody.count) bytes)"
                }
                captureToken = LastAPIRequestBody.shared.set(formatted)
                LastAPIRequestBody.shared.setRequestMeta(
                    url: mutable.url?.absoluteString,
                    method: mutable.httpMethod,
                    headers: headers,
                    on: captureToken
                )
                logger.debug("[URLProtocol] Body: \(LogRedaction.bodySummary(capturedBody))")
            }
            #else
            let headers = mutable.allHTTPHeaderFields ?? [:]
            logger.info("[URLProtocol] Headers: \(headers.keys.sorted().joined(separator: ", "))")
            #endif

            self.stateLock.lock()
            guard !self.isStopped else {
                self.stateLock.unlock()
                return
            }
            #if DEBUG
            AgentRequestTrace.shared.step("urlprotocol.sendUploadTask", detail: "bodyBytes=\(capturedBody.count)")
            #endif
            let task = self.innerSession.uploadTask(with: mutable as URLRequest, from: capturedBody)
            self.innerTask = task
            self.stateLock.unlock()
            task.resume()
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        let task = innerTask
        innerTask = nil
        stateLock.unlock()
        task?.cancel()
        innerSession.invalidateAndCancel()
    }

    // MARK: - URLSessionDataDelegate (stream data incrementally)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            logger.info("[URLProtocol] Response status: \(http.statusCode)")
            #if DEBUG
            AgentRequestTrace.shared.step("urlprotocol.response", detail: "status=\(http.statusCode)")
            AgentRequestTrace.shared.setHTTPResponse(status: http.statusCode, body: nil)
            let respHeaders = (http.allHeaderFields as? [String: String])
                ?? Dictionary(uniqueKeysWithValues: http.allHeaderFields.map { ("\($0.key)", "\($0.value)") })
            LastAPIRequestBody.shared.setHTTPResponse(statusCode: http.statusCode, headers: respHeaders, on: captureToken)
            #endif
            QuotaObservationSink.recordAnthropicResponse(instanceId: quotaInstanceId, response: http)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let http = dataTask.response as? HTTPURLResponse {
            if http.statusCode >= 400 {
                if let body = String(data: data, encoding: .utf8) {
                    #if DEBUG
                    logger.error("[URLProtocol] Error body (\(http.statusCode)): \(body.prefix(500))")
                    #else
                    logger.error("[URLProtocol] Error body (\(http.statusCode))")
                    #endif
                    LastAPIErrorBody.shared.set(body, statusCode: http.statusCode)
                    #if DEBUG
                    AgentRequestTrace.shared.setHTTPResponse(status: http.statusCode, body: body)
                    AgentRequestTrace.shared.step("urlprotocol.errorBody", detail: String(body.prefix(500)))
                    AgentRequestTrace.shared.finish(error: "HTTP \(http.statusCode): \(body.prefix(200))")
                    #endif
                }
            }
            #if DEBUG
            if let body = String(data: data, encoding: .utf8), !body.isEmpty {
                LastAPIRequestBody.shared.appendResponseBody(body, on: captureToken)
                if http.statusCode < 400 {
                    let preview = String(body.prefix(300))
                    let suffix = body.count > 300 ? "..." : ""
                    logger.debug("[URLProtocol] Response data (\(data.count) bytes): \(preview)\(suffix)")
                }
            }
            #endif
        }
        if let str = String(data: data, encoding: .utf8) {
            if str.trimmingCharacters(in: .whitespacesAndNewlines) == "data: [DONE]" { return }
            if str.contains("data: [DONE]") {
                let filtered = str.replacingOccurrences(of: "data: [DONE]", with: "")
                if let fd = filtered.data(using: .utf8), !fd.isEmpty {
                    client?.urlProtocol(self, didLoad: fd)
                }
                return
            }
        }
        client?.urlProtocol(self, didLoad: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            logger.error("[URLProtocol] Completed with error: \(error.localizedDescription)")
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

// MARK: - Request Body Patcher (shared utility)

/// Injects `eager_input_streaming: true` into each tool definition in the request body.

// MARK: - Eager Streaming URLProtocol (for API key path)

/// Lightweight URLProtocol that only patches the request body to add `eager_input_streaming` - no auth
/// changes.
private final class EagerStreamingURLProtocol: URLProtocol, URLSessionDataDelegate {

    private lazy var innerSession: URLSession = makeInnerProtocolSession(delegate: self)
    private var innerTask: URLSessionDataTask?
    #if DEBUG
    /// This request instance's capture entry, so response/usage updates target it and not `_entries.last`.
    private var captureToken: CapturedAPIRequest?
    #endif


    override class func canInit(with request: URLRequest) -> Bool {
        return URLProtocol.property(forKey: "EagerHandled", in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: "EagerHandled", in: mutable)
        RequestBodyPatcher.materializeBodyStream(mutable)
        RequestBodyPatcher.applyKeyAuthBodyPatches(to: mutable)

        mutable.setValue(nil, forHTTPHeaderField: "Content-Length")

        #if DEBUG
        if let body = readRequestBodyData(from: mutable) {
            if let json = try? JSONSerialization.jsonObject(with: body),
               let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                captureToken = LastAPIRequestBody.shared.set(prettyStr)
            } else if let bodyStr = String(data: body, encoding: .utf8) {
                captureToken = LastAPIRequestBody.shared.set(bodyStr)
            }
            LastAPIRequestBody.shared.setRequestMeta(
                url: mutable.url?.absoluteString,
                method: mutable.httpMethod,
                headers: mutable.allHTTPHeaderFields,
                on: captureToken
            )
        }
        #endif

        let bodyData = mutable.httpBody ?? Data()
        mutable.httpBody = nil
        let task = innerSession.uploadTask(with: mutable as URLRequest, from: bodyData)
        innerTask = task
        task.resume()
    }

    override func stopLoading() {
        innerTask?.cancel()
        innerTask = nil
        innerSession.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        #if DEBUG
        if let http = response as? HTTPURLResponse {
            let respHeaders = (http.allHeaderFields as? [String: String])
                ?? Dictionary(uniqueKeysWithValues: http.allHeaderFields.map { ("\($0.key)", "\($0.value)") })
            LastAPIRequestBody.shared.setHTTPResponse(statusCode: http.statusCode, headers: respHeaders, on: captureToken)
        }
        #endif
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let http = dataTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            if let body = String(data: data, encoding: .utf8) {
                LastAPIErrorBody.shared.set(body, statusCode: http.statusCode)
            }
        }
        #if DEBUG
        if let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty {
            LastAPIRequestBody.shared.appendResponseBody(chunk, on: captureToken)
        }
        #endif
        if let str = String(data: data, encoding: .utf8),
           str.trimmingCharacters(in: .whitespacesAndNewlines) == "data: [DONE]" {
            return
        }
        if let str = String(data: data, encoding: .utf8), str.contains("data: [DONE]") {
            let filtered = str.replacingOccurrences(of: "data: [DONE]", with: "")
            if let filteredData = filtered.data(using: .utf8), !filteredData.isEmpty {
                client?.urlProtocol(self, didLoad: filteredData)
            }
            return
        }
        client?.urlProtocol(self, didLoad: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

// MARK: - Eager Streaming HTTP Client (for API key path)

/// HTTPClient wrapper that injects `eager_input_streaming` into tool definitions for the API key
/// authentication path.
final class EagerStreamingHTTPClient: HTTPClient {
    private let underlying: URLSessionHTTPClientAdapter

    /// Parameter customUserAgent: when non-nil, overrides the default URLSession `User-Agent` on every
    /// request through `httpAdditionalHeaders` (proxies that gate on client UA).
    init(customUserAgent: String? = nil) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = anthropicRequestIdleTimeout
        config.protocolClasses = [EagerStreamingURLProtocol.self]
        if let ua = customUserAgent {
            config.httpAdditionalHeaders = (config.httpAdditionalHeaders ?? [:]).merging(
                ["User-Agent": ua]) { _, new in new }
        }
        let session = URLSession(configuration: config)
        self.underlying = URLSessionHTTPClientAdapter(urlSession: session)
    }

    func data(for request: HTTPRequest) async throws -> (Data, HTTPResponse) {
        try await underlying.data(for: request)
    }

    func bytes(for request: HTTPRequest) async throws -> (HTTPByteStream, HTTPResponse) {
        try await underlying.bytes(for: request)
    }
}

/// HTTPClient that sends both `x-api-key` and `Authorization: Bearer` headers simultaneously.
final class DualAuthHTTPClient: HTTPClient {
    private let underlying: URLSessionHTTPClientAdapter

    /// Parameter customUserAgent: see `EagerStreamingHTTPClient.init`.
    init(customUserAgent: String? = nil) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = anthropicRequestIdleTimeout
        config.protocolClasses = [DualAuthURLProtocol.self]
        if let ua = customUserAgent {
            config.httpAdditionalHeaders = (config.httpAdditionalHeaders ?? [:]).merging(
                ["User-Agent": ua]) { _, new in new }
        }
        let session = URLSession(configuration: config)
        self.underlying = URLSessionHTTPClientAdapter(urlSession: session)
    }

    func data(for request: HTTPRequest) async throws -> (Data, HTTPResponse) {
        try await underlying.data(for: request)
    }

    func bytes(for request: HTTPRequest) async throws -> (HTTPByteStream, HTTPResponse) {
        try await underlying.bytes(for: request)
    }
}

// MARK: - Dual Auth URLProtocol

/// URLProtocol that keeps `x-api-key` AND adds `Authorization: Bearer` from the same value.
private final class DualAuthURLProtocol: URLProtocol, URLSessionDataDelegate {

    private lazy var innerSession: URLSession = makeInnerProtocolSession(delegate: self)
    private var innerTask: URLSessionDataTask?
    #if DEBUG
    /// This request instance's capture entry, so response/usage updates target it and not `_entries.last`.
    private var captureToken: CapturedAPIRequest?
    #endif

    override class func canInit(with request: URLRequest) -> Bool {
        return URLProtocol.property(forKey: "DualAuthHandled", in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: "DualAuthHandled", in: mutable)

        if let apiKey = mutable.value(forHTTPHeaderField: "x-api-key") {
            mutable.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        RequestBodyPatcher.materializeBodyStream(mutable)
        RequestBodyPatcher.applyKeyAuthBodyPatches(to: mutable)
        mutable.setValue(nil, forHTTPHeaderField: "Content-Length")

        #if DEBUG
        if let body = readRequestBodyData(from: mutable) {
            if let json = try? JSONSerialization.jsonObject(with: body),
               let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                captureToken = LastAPIRequestBody.shared.set(prettyStr)
            } else if let bodyStr = String(data: body, encoding: .utf8) {
                captureToken = LastAPIRequestBody.shared.set(bodyStr)
            }
            LastAPIRequestBody.shared.setRequestMeta(
                url: mutable.url?.absoluteString,
                method: mutable.httpMethod,
                headers: mutable.allHTTPHeaderFields,
                on: captureToken
            )
        }
        #endif

        let bodyData = mutable.httpBody ?? Data()
        mutable.httpBody = nil
        let task = innerSession.uploadTask(with: mutable as URLRequest, from: bodyData)
        innerTask = task
        task.resume()
    }

    override func stopLoading() {
        innerTask?.cancel()
        innerTask = nil
        innerSession.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        #if DEBUG
        if let http = response as? HTTPURLResponse {
            let respHeaders = (http.allHeaderFields as? [String: String])
                ?? Dictionary(uniqueKeysWithValues: http.allHeaderFields.map { ("\($0.key)", "\($0.value)") })
            LastAPIRequestBody.shared.setHTTPResponse(statusCode: http.statusCode, headers: respHeaders, on: captureToken)
        }
        #endif
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let http = dataTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            if let body = String(data: data, encoding: .utf8) {
                LastAPIErrorBody.shared.set(body, statusCode: http.statusCode)
            }
        }
        #if DEBUG
        if let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty {
            LastAPIRequestBody.shared.appendResponseBody(chunk, on: captureToken)
        }
        #endif
        if let str = String(data: data, encoding: .utf8),
           str.trimmingCharacters(in: .whitespacesAndNewlines) == "data: [DONE]" {
            return
        }
        if let str = String(data: data, encoding: .utf8), str.contains("data: [DONE]") {
            let filtered = str.replacingOccurrences(of: "data: [DONE]", with: "")
            if let filteredData = filtered.data(using: .utf8), !filteredData.isEmpty {
                client?.urlProtocol(self, didLoad: filteredData)
            }
            return
        }
        client?.urlProtocol(self, didLoad: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

// MARK: - Request body patch chains [T-image-real-seams]

// BEGIN AnthropicBodyPatchChains
extension RequestBodyPatcher {
    /// The body patches OAuthURLProtocol applies to every request, in order.
    static func applyOAuthBodyPatches(to mutable: NSMutableURLRequest) {
        RequestBodyPatcher.stampRequestToken(onto: mutable)
        RequestBodyPatcher.normalizeKeyOrder(in: mutable)
        RequestBodyPatcher.injectToolsCacheControl(into: mutable)
        RequestBodyPatcher.injectEagerInputStreaming(into: mutable)
        RequestBodyPatcher.patchToolResultsWithImages(into: mutable)
        RequestBodyPatcher.injectCacheTTL(into: mutable)
        RequestBodyPatcher.injectThinkingConfig(into: mutable)
        RequestBodyPatcher.stripRequestToken(from: mutable)
        RequestBodyPatcher.injectThinkingBlocksForCompatProxy(into: mutable)
    }

    /// The body patches EagerStreamingURLProtocol (API key) and DualAuthURLProtocol (manual OAuth token on
    /// a proxy) apply, in order.
    static func applyKeyAuthBodyPatches(to mutable: NSMutableURLRequest) {
        RequestBodyPatcher.stampRequestToken(onto: mutable)
        RequestBodyPatcher.normalizeKeyOrder(in: mutable)
        RequestBodyPatcher.injectToolsCacheControl(into: mutable)
        RequestBodyPatcher.injectEagerInputStreaming(into: mutable)
        RequestBodyPatcher.patchToolResultsWithImages(into: mutable)
        RequestBodyPatcher.injectCacheTTL(into: mutable)
        RequestBodyPatcher.injectThinkingConfig(into: mutable)
        RequestBodyPatcher.stripRequestToken(from: mutable)
        RequestBodyPatcher.injectThinkingBlocksForCompatProxy(into: mutable)
    }
}
// END AnthropicBodyPatchChains
