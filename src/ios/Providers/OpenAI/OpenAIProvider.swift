import Foundation
import os.log

private let logger = AppLogger(category: "OpenAIProvider")

/// Strips a trailing "/v1" segment (with or without trailing slash) from a base URL.
private func stripV1Suffix(_ base: String) -> String {
    var s = base
    while s.hasSuffix("/") { s = String(s.dropLast()) }
    if s.hasSuffix("/v1") { s = String(s.dropLast(3)) }
    return s
}

/// Resolve the base URL for an endpoint.
private func resolvedAPIBase(_ base: String, appendV1: Bool) -> String {
    appendV1 ? stripV1Suffix(base) : base
}

/// URLSession with a long read timeout for SSE streaming.
private let streamingSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 600  // 10 minutes
    let session = URLSession(configuration: config)
    LLMSessionRegistry.shared.register(session)
    return session
}()

/// A fresh session for one SSE stream, torn down when that stream ends.
private func makeStreamingSession() -> URLSession {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 600
    config.httpMaximumConnectionsPerHost = 1
    return URLSession(configuration: config)
}

/// LLMProvider implementation for OpenAI models.
final class OpenAIProvider: LLMProvider {
    static let codexClientVersion = "0.159.0"

    /// UserDefaults key for the Codex Fast Mode toggle.
    static let fastModeDefaultsKey = SpeedTierSettings.legacyFastModeKey

    /// `x-codex-routing-hint` on a ChatGPT-backend (Codex OAuth) Responses request, from the final body -
    /// call right before serialising it, so the header can never describe a different model or tier than
    /// the body.
    static func applyCodexRoutingHint(to request: inout URLRequest, body: [String: Any]) {
        guard let hint = SpeedTierSettings.codexRoutingHint(
            model: body["model"] as? String, serviceTier: body["service_tier"] as? String) else { return }
        request.setValue(hint, forHTTPHeaderField: SpeedTierSettings.routingHintHeaderField)
    }

    let name = "OpenAI"
    var model: LLMModel

    enum AuthMode {
        case apiKey(String)
        case oauth(() async throws -> String)
    }

    let authMode: AuthMode
    /// Codex account ID for OAuth mode (set by provider factory).
    var codexAccountId: String?
    /// Provider instance of a Codex OAuth provider, so a reply's `x-codex-*` usage headers update that
    /// instance's quota.
    var quotaInstanceId: String?
    /// Optional custom API base URL for proxy services (e.g. "https://my-proxy.com").
    var customBaseURL: String?
    /// When false, customBaseURL is used verbatim without appending "/v1".
    var appendV1Suffix: Bool
    /// Extra HTTP headers to include in every request.
    var extraHeaders: [String: String] = [:]

    /// Headers that depend on the REQUEST, not the provider - given the outgoing body so they can be
    /// derived from it.
    var perRequestHeaders: (@Sendable ([String: Any]) -> [String: String])?

    /// /images/generations JSON body, so `psyche-model-use` can pass provider-specific params our fixed
    /// schema never modeled.
    var imageExtraBody: [String: Any] = [:]

    /// the chat/completions and responses request bodies, mirroring `imageExtraBody` on the image path.
    var chatExtraBody: [String: Any] = [:]

    // MARK: - [T-model-custom-params] Per-model user overrides

    /// User-set sampling temperature for this model. nil = do not send the key.
    var overrideTemperature: Double?

    /// User-set nucleus-sampling cutoff. nil = do not send the key.
    var overrideTopP: Double?

    /// User-set body parameters merged into chat/responses requests.
    var overrideExtraBody: [String: String] = [:]

    /// Merge the per-model override body params into `body`.
    func applyModelOverrides(to body: inout [String: Any]) {
        if let t = overrideTemperature, body["temperature"] == nil {
            body["temperature"] = t
        }
        if let p = overrideTopP, body["top_p"] == nil {
            body["top_p"] = p
        }
        for (k, v) in overrideExtraBody where body[k] == nil {
            body[k] = v
        }
    }

    /// Absolute-path endpoint override.
    var absoluteEndpointOverride: String? = nil

    /// image request (e.g. a non-standard `/api/v3/images/generations`).
    var imagePathOverride: String? = nil
    /// When true, use `max_tokens` instead of `max_completion_tokens` and skip `stream_options`.
    var useOpenRouterCompat: Bool = false
    /// When true, this is Mistral's chat-completions endpoint.
    var isMistral: Bool = false

    /// The provider instance this was built from, so the thinking resolver can load user-authored rules for
    /// it.
    var providerInstanceId: String?
    /// When true, always use the Responses API format (/v1/responses) regardless of auth mode.
    var forceResponsesAPI: Bool = false

    /// Azure OpenAI mode.
    var isAzure: Bool = false

    /// Whether this request should carry `service_tier: "priority"` for xAI Priority Processing.
    var sendsPriorityServiceTier: Bool {
        isXAI && SpeedTierSettings.xaiServiceTier(stored: SpeedTierSettings.storedTier()) != nil
    }

    /// Whether this provider points at Alibaba DashScope (supports Qwen cache_control).
    var isDashScope: Bool {
        guard let base = customBaseURL?.lowercased() else { return false }
        return base.contains("dashscope")
    }

    /// Whether this is Cerebras' inference API (Psyche#361).
    var isCerebras: Bool {
        guard let base = customBaseURL?.lowercased() else { return false }
        return base.contains("cerebras.ai")
    }

    /// Whether this provider actually talks to OpenRouter.
    var isOpenRouter: Bool {
        guard let base = customBaseURL?.lowercased() else { return false }
        return base.contains("openrouter.ai")
    }

    /// [GH#191] OpenRouter does not enable Anthropic prompt caching automatically (unlike the OpenAI / Grok
    /// / Moonshot / Groq models it hosts, which cache with no opt-in).
    var needsOpenRouterAnthropicCacheControl: Bool {
        isOpenRouter && model.id.lowercased().hasPrefix("anthropic/")
    }

    /// Whether this endpoint applies OpenAI's `reasoning_effort` (Chat) / `reasoning.effort` (Responses)
    /// uniformly to every model it hosts - including third-party families (GLM / Kimi / DeepSeek /
    /// MiniMax).
    var usesUnifiedReasoningEffort: Bool {
        if isAzure { return true }
        guard let base = customBaseURL?.lowercased() else { return false }
        return base.contains("volces") || base.contains("ark.")
            || base.contains("api.venice.ai")
    }

    /// [Psyche#163] Talking to xAI's own API (api.x.ai), as opposed to a relay that merely serves
    /// grok-named models.
    var isXAI: Bool {
        guard let base = customBaseURL?.lowercased() else { return false }
        return base.contains("api.x.ai") || base.contains("//x.ai")
    }

    var isOAuth: Bool {
        if case .oauth = authMode { return true }
        return false
    }

    // MARK: - Azure helpers [T-ios-azure-openai]

    /// Apply auth to a non-OAuth request.
    private func applyKeyAuth(_ request: inout URLRequest, token: String) {
        guard !token.isEmpty else { return }
        if isAzure {
            request.setValue(token, forHTTPHeaderField: "api-key")
        } else {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    /// Build a URL from the provider's scheme+host(+port) only, with `path` replacing the entire URL path.
    /// `path` must start with "/" and may carry a query string.
    func hostRootURL(_ path: String) -> URL? {
        let baseStr = customBaseURL ?? "https://api.openai.com"
        guard var comps = URLComponents(string: baseStr) else { return nil }
        let qIdx = path.firstIndex(of: "?")
        comps.path = qIdx.map { String(path[..<$0]) } ?? path
        comps.query = qIdx.map { String(path[path.index(after: $0)...]) }
        comps.fragment = nil
        return comps.url
    }

    /// Resolve the effective URL for a modeled endpoint, honoring the absolute-path override when present.
    private func endpointURL(defaultPath: String) -> URL? {
        if let abs = absoluteEndpointOverride, abs.hasPrefix("/") {
            return hostRootURL(abs)
        }
        let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
        let v1Path = appendV1Suffix ? "/v1" : ""
        return URL(string: URLBuilding.join(base, v1Path, defaultPath))
    }

    /// `endpointURL` / `URL(string:)` return nil for a base the user typed wrong, and every call site used
    /// to force- unwrap that - so a typo in the provider's Base URL field crashed the app instead of
    /// showing an error.
    private func requireEndpointURL(defaultPath: String) throws -> URL {
        guard let url = endpointURL(defaultPath: defaultPath) else {
            let shown = customBaseURL ?? "(default)"
            throw LLMError.providerError(
                message: "Invalid endpoint URL: \(shown). Check the provider's Base URL — it must be a full URL such as https://host:port, with no spaces."
            )
        }
        return url
    }

    /// Same guard for the two `streamRaw` sites, which build their URL inline rather than through
    /// `endpointURL`.
    private func requireURL(_ string: String) throws -> URL {
        guard let url = URL(string: string) else {
            let shown = customBaseURL ?? "(default)"
            throw LLMError.providerError(
                message: "Invalid endpoint URL: \(shown). Check the provider's Base URL — it must be a full URL such as https://host:port, with no spaces."
            )
        }
        return url
    }

    /// Build the request URL for Azure OpenAI.
    private func azureURL(path: String) -> URL? {
        guard let base = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty else {
            return nil
        }
        var query = ""
        var pathPart = base
        if let qIdx = base.firstIndex(of: "?") {
            query = String(base[qIdx...])
            pathPart = String(base[..<qIdx])
        }
        var p = pathPart
        while p.hasSuffix("/") { p = String(p.dropLast()) }
        if p.hasSuffix("/v1") { p = String(p.dropLast(3)) }
        while p.hasSuffix("/") { p = String(p.dropLast()) }
        if p.hasSuffix("/openai") { p = String(p.dropLast("/openai".count)) }
        while p.hasSuffix("/") { p = String(p.dropLast()) }

        let deployment = model.id
        let endpointPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let full = "\(p)/openai/deployments/\(deployment)/\(endpointPath)\(query)"
        return URL(string: full)
    }

    init(apiKey: String, model: LLMModel = .gpt4oMini, customBaseURL: String? = nil, appendV1Suffix: Bool = true) {
        self.model = model
        self.authMode = .apiKey(apiKey)
        self.customBaseURL = customBaseURL
        self.appendV1Suffix = appendV1Suffix
    }

    init(oauthTokenProvider: @escaping @Sendable () async throws -> String, model: LLMModel = .codexMini) {
        self.model = model
        self.authMode = .oauth(oauthTokenProvider)
        self.appendV1Suffix = true
    }

    // MARK: - LLMProvider

    func sendMessage(
        messages: [LLMMessage],
        systemPrompt: String?,
        maxTokens: Int,
        temperature: Double?
    ) async throws -> LLMResponse {
        let useChat = usesChatCompletionsAPI

        let isCodexOAuthBackend = !useChat && !forceResponsesAPI && isOAuth && customBaseURL == nil
        if isCodexOAuthBackend {
            return try await sendMessageViaStream(
                messages: messages,
                systemPrompt: systemPrompt,
                maxTokens: maxTokens,
                temperature: temperature
            )
        }

        let serialized = messages.map { useChat ? Self.openAIMessageDict($0) : Self.responsesAPIMessageDict($0) }
        let request = try await buildRequest(
            systemPrompt: systemPrompt,
            messages: serialized,
            tools: nil,
            maxTokens: maxTokens,
            stream: false
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1

        guard (200..<300).contains(statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw mapHTTPError(statusCode: statusCode, body: body)
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]

        if usesChatCompletionsAPI {
            return parseChatCompletionsResult(json)
        } else {
            return parseResponsesAPIResult(json)
        }
    }

    /// Adapter for sendMessage callers when the target backend (Codex OAuth) refuses non-streaming
    /// requests.
    private func sendMessageViaStream(
        messages: [LLMMessage],
        systemPrompt: String?,
        maxTokens: Int,
        temperature: Double?
    ) async throws -> LLMResponse {
        var text = ""
        var stopReason: String?
        var usage: LLMUsage?
        let stream = try await streamMessage(
            messages: messages,
            systemPrompt: systemPrompt,
            maxTokens: maxTokens,
            temperature: temperature
        )
        for try await chunk in stream {
            switch chunk {
            case .text(let t): text += t
            case .usage(let u): usage = u
            case .finished(let s): stopReason = s
            default: break
            }
        }
        return LLMResponse(text: text, stopReason: stopReason, usage: usage)
    }

    func streamMessage(
        messages: [LLMMessage],
        systemPrompt: String?,
        maxTokens: Int,
        temperature: Double?
    ) async throws -> AsyncThrowingStream<LLMStreamChunk, Error> {
        let useChat = usesChatCompletionsAPI
        let serialized = messages.map { useChat ? Self.openAIMessageDict($0) : Self.responsesAPIMessageDict($0) }
        let request = try await buildRequest(
            systemPrompt: systemPrompt,
            messages: serialized,
            tools: nil,
            maxTokens: maxTokens,
            stream: true
        )

        let session = makeStreamingSession()
        let byteStream: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (byteStream, response) = try await session.bytes(for: request)
        } catch {
            session.finishTasksAndInvalidate()
            throw error
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1

        if !(200..<300).contains(statusCode) {
            var body = ""
            for try await line in byteStream.lines { body += line }
            session.finishTasksAndInvalidate()
            throw mapHTTPError(statusCode: statusCode, body: body)
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(.started)
                    for try await line in byteStream.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let after = line.dropFirst(5)
                        let payload = after.first == " " ? String(after.dropFirst()) : String(after)
                        if payload == "[DONE]" {
                            continuation.yield(.finished(stopReason: nil))
                            break
                        }
                        guard let eventData = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: eventData) as? [String: Any] else { continue }

                        if self.usesChatCompletionsAPI {
                            if let err = event["error"] as? [String: Any] {
                                let code = (err["code"] as? String)
                                    ?? (err["type"] as? String)
                                    ?? "unknown"
                                let message = (err["message"] as? String)
                                    ?? "stream error with no detail"
                                if code == "server_error" || code == "rate_limit_exceeded" {
                                    throw LLMError.transientError(message: "[\(code)] \(message)")
                                }
                                throw LLMError.providerError(message: "[\(code)] \(message)")
                            }
                            if let choices = event["choices"] as? [[String: Any]],
                               let delta = choices.first?["delta"] as? [String: Any],
                               let text = delta["content"] as? String {
                                continuation.yield(.text(text))
                            }
                            if let usage = event["usage"] as? [String: Any] {
                                continuation.yield(.usage(self.parseChatCompletionsUsage(usage)))
                            }
                        } else {
                            let responseType = event["type"] as? String
                            if responseType == "response.failed" || responseType == "error" {
                                let responseErr = (event["response"] as? [String: Any])?["error"] as? [String: Any]
                                let topErr = event["error"] as? [String: Any]
                                let code = (responseErr?["code"] as? String)
                                    ?? (event["code"] as? String)
                                    ?? (topErr?["code"] as? String)
                                    ?? "unknown"
                                let message = (responseErr?["message"] as? String)
                                    ?? (event["message"] as? String)
                                    ?? (topErr?["message"] as? String)
                                    ?? "response.failed with no error detail"
                                if code == "server_error" || code == "rate_limit_exceeded" {
                                    throw LLMError.transientError(message: "[\(code)] \(message)")
                                }
                                throw LLMError.providerError(message: "[\(code)] \(message)")
                            }
                            if let text = self.parseResponsesAPITextDelta(event) {
                                continuation.yield(.text(text))
                            }
                            if let usage = self.parseResponsesAPIUsage(event) {
                                continuation.yield(.usage(usage))
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: self.mapError(error))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                session.finishTasksAndInvalidate()
            }
        }
    }

    // MARK: - Request body size guard

    /// Hard ceiling on the serialized request body.
    private static let maxRequestBodyBytes = 32 * 1024 * 1024

    /// Ceiling for the DEBUG-only on-wire body capture, which copies the whole serialized body into a
    /// String.
    private static let maxDebugCaptureBytes = 8 * 1024 * 1024

    /// Approximate the serialized JSON size of a request body WITHOUT serializing it.
    private static func estimateSerializedSize(_ value: Any, depth: Int = 0) -> Int {
        if depth > 64 { return maxRequestBodyBytes }

        switch value {
        case let s as String:
            return (s.utf8.count * 5) / 4 + 2
        case let dict as [String: Any]:
            var total = 2
            for (k, v) in dict {
                total += k.utf8.count + 4
                total += estimateSerializedSize(v, depth: depth + 1)
                if total >= maxRequestBodyBytes { return total }
            }
            return total
        case let array as [Any]:
            var total = 2
            for v in array {
                total += estimateSerializedSize(v, depth: depth + 1) + 1
                if total >= maxRequestBodyBytes { return total }
            }
            return total
        case let data as Data:
            return data.count
        case is NSNull:
            return 4
        case let n as NSNumber:
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? 5 : 20
        default:
            return 16
        }
    }

    /// Reject a body that would abort the process during serialization.
    private func guardRequestBodySize(_ body: [String: Any], context: String) throws {
        let estimated = Self.estimateSerializedSize(body)
        if estimated >= Self.maxRequestBodyBytes {
            let estimatedMB = estimated / (1024 * 1024)
            let limitMB = Self.maxRequestBodyBytes / (1024 * 1024)
            logger.error(
                "🛑 [\(context)] request body ~\(estimatedMB)MB exceeds the \(limitMB)MB ceiling; "
                + "refusing to serialize (would risk an out-of-memory abort). "
                + "Conversation likely contains large inlined attachments."
            )
            throw LLMError.providerError(
                message: String(
                    format: AppLocalized("Request too large (about %1$d MB, limit %2$d MB). Start a new conversation or remove large images/attachments, then try again."),
                    estimatedMB, limitMB
                )
            )
        }

        let headroomFloor = 4 * 1024 * 1024
        if estimated > headroomFloor {
            let available = Int(os_proc_available_memory())
            if available > 0, estimated * 3 > available {
                let estimatedMB = estimated / (1024 * 1024)
                let availableMB = available / (1024 * 1024)
                logger.error(
                    "🛑 [\(context)] request body ~\(estimatedMB)MB needs ~\(estimatedMB * 3)MB to serialize "
                    + "but only \(availableMB)MB of process memory remains; refusing to serialize "
                    + "(would abort in __CFReallocationFailed)."
                )
                throw LLMError.providerError(
                    message: String(
                        format: AppLocalized("Not enough memory to send this request (about %1$d MB needed, %2$d MB free). Close other sessions or restart the app, then try again."),
                        estimatedMB * 3, availableMB
                    )
                )
            }
        }
    }

    // MARK: - Streaming for Agent (tool use)

    /// Build and execute a streaming request, returning raw SSE lines for the agent provider to parse.
    func streamRaw(
        body: [String: Any],
        isResponsesAPI: Bool
    ) async throws -> (AsyncThrowingStream<String, Error>, Int) {
        let url: URL
        var request: URLRequest

        let isCodexOAuth = isResponsesAPI && !forceResponsesAPI && isOAuth && customBaseURL == nil

        if isResponsesAPI && isCodexOAuth {
            url = URL(string: "https://chatgpt.com/backend-api/codex/responses")!
            request = URLRequest(url: url)
            let token = try await getToken()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(Self.codexClientVersion, forHTTPHeaderField: "Version")
            request.setValue("responses=experimental", forHTTPHeaderField: "Openai-Beta")
            request.setValue("codex_cli_rs/\(Self.codexClientVersion) (iOS; arm64)", forHTTPHeaderField: "User-Agent")
            request.setValue("codex_cli_rs", forHTTPHeaderField: "Originator")
            if let accountId = codexAccountId {
                request.setValue(accountId, forHTTPHeaderField: "Chatgpt-Account-Id")
            }
            if let cacheKey = body["prompt_cache_key"] as? String, !cacheKey.isEmpty {
                request.setValue(cacheKey, forHTTPHeaderField: "Session_id")
                request.setValue(cacheKey, forHTTPHeaderField: "Conversation_id")
            }
        } else if isResponsesAPI {
            if isAzure, let azure = azureURL(path: "/responses") {
                url = azure
            } else {
                let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
                let v1Path = appendV1Suffix ? "/v1" : ""
                url = try requireURL(URLBuilding.join(base, v1Path, "/responses"))
            }
            request = URLRequest(url: url)
            let token = try await getToken()
            applyKeyAuth(&request, token: token)
        } else {
            if isAzure, let azure = azureURL(path: "/chat/completions") {
                url = azure
            } else {
                let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
                let v1Path = appendV1Suffix ? "/v1" : ""
                url = try requireURL(URLBuilding.join(base, v1Path, "/chat/completions"))
            }
            request = URLRequest(url: url)
            let token = try await getToken()
            applyKeyAuth(&request, token: token)
        }

        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in perRequestHeaders?(body) ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }
        try guardRequestBodySize(body, context: "streamRaw")

        if isCodexOAuth { Self.applyCodexRoutingHint(to: &request, body: body) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        #if DEBUG
        if let onWireBody = request.httpBody {
            if onWireBody.count <= Self.maxDebugCaptureBytes,
               let bodyStr = String(data: onWireBody, encoding: .utf8) {
                LastAPIRequestBody.shared.set(bodyStr, provider: "OpenAI")
            } else {
                LastAPIRequestBody.shared.set(
                    "<body omitted: \(onWireBody.count) bytes exceeds the debug capture limit>",
                    provider: "OpenAI"
                )
            }
        }
        let maskedHeaders: [String: String] = (request.allHTTPHeaderFields ?? [:]).reduce(into: [:]) { acc, pair in
            acc[pair.key] = pair.key == "Authorization" ? "Bearer ***" : pair.value
        }
        LastAPIRequestBody.shared.setRequestMeta(
            url: url.absoluteString,
            method: "POST",
            headers: maskedHeaders
        )
        logOutgoingRequest(url: url, headers: request.allHTTPHeaderFields, body: body)
        #endif

        if !isResponsesAPI,
           let longer = ResponseIdleTimeoutSetting.requestTimeout(
               forIdleSeconds: ResponseIdleTimeoutSetting.seconds(forInstanceId: providerInstanceId)) {
            request.timeoutInterval = longer
        }
        let session = makeStreamingSession()
        let byteStream: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (byteStream, response) = try await session.bytes(for: request)
        } catch {
            session.finishTasksAndInvalidate()
            throw error
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        if isCodexOAuth, let http = response as? HTTPURLResponse {
            QuotaObservationSink.recordCodexResponse(instanceId: quotaInstanceId, response: http)
        }

        if !(200..<300).contains(statusCode) {
            var body = ""
            for try await line in byteStream.lines { body += line }
            session.finishTasksAndInvalidate()
            throw mapHTTPError(statusCode: statusCode, body: body)
        }

        let lineStream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in byteStream.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                session.finishTasksAndInvalidate()
            }
        }

        return (lineStream, statusCode)
    }

    // MARK: - Request Building

    /// Whether this provider should use the Chat Completions API shape.
    var usesChatCompletionsAPI: Bool {
        if forceResponsesAPI { return false }
        if !isOAuth { return true }
        if customBaseURL != nil { return true }
        return false
    }

    private func buildRequest(
        systemPrompt: String?,
        messages: [[String: Any]],
        tools: [[String: Any]]?,
        maxTokens: Int,
        stream: Bool
    ) async throws -> URLRequest {
        if usesChatCompletionsAPI {
            return try await buildChatCompletionsRequest(
                systemPrompt: systemPrompt,
                messages: messages,
                tools: tools,
                maxTokens: maxTokens,
                stream: stream
            )
        } else {
            return try await buildResponsesAPIRequest(
                systemPrompt: systemPrompt,
                messages: messages,
                tools: tools,
                maxTokens: maxTokens,
                stream: stream
            )
        }
    }

    private func buildChatCompletionsRequest(
        systemPrompt: String?,
        messages: [[String: Any]],
        tools: [[String: Any]]?,
        maxTokens: Int,
        stream: Bool
    ) async throws -> URLRequest {
        let url: URL
        if isAzure, let azure = azureURL(path: "/chat/completions") {
            url = azure
        } else {
            url = try requireEndpointURL(defaultPath: "/chat/completions")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let token = try await getToken()
        applyKeyAuth(&request, token: token)
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in perRequestHeaders?(["messages": messages]) ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }

        var allMessages = messages
        if let sys = systemPrompt, !sys.isEmpty {
            allMessages.insert(["role": "system", "content": sys], at: 0)
        }

        var body: [String: Any] = [
            "model": model.id,
            "messages": allMessages,
            "stream": stream,
        ]
        if useOpenRouterCompat {
            body["max_tokens"] = maxTokens
        } else {
            body["max_completion_tokens"] = maxTokens
            if stream {
                body["stream_options"] = ["include_usage": true]
            }
        }
        if needsOpenRouterAnthropicCacheControl {
            body["cache_control"] = ["type": "ephemeral"]
        }
        if let tools, !tools.isEmpty {
            body["tools"] = tools
        }
        if sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        applyModelOverrides(to: &body)
        if !chatExtraBody.isEmpty {
            for (k, v) in chatExtraBody { body[k] = v }
            body["model"] = model.id
        }

        try guardRequestBodySize(body, context: "chatCompletions")

        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        #if DEBUG
        logOutgoingRequest(url: url, headers: request.allHTTPHeaderFields, body: body)
        if let onWireBody = request.httpBody,
           let bodyStr = String(data: onWireBody, encoding: .utf8) {
            LastAPIRequestBody.shared.set(bodyStr, provider: "OpenAI")
        }
        let maskedHeaders: [String: String] = (request.allHTTPHeaderFields ?? [:]).reduce(into: [:]) { acc, pair in
            acc[pair.key] = pair.key == "Authorization" ? "Bearer ***" : pair.value
        }
        LastAPIRequestBody.shared.setRequestMeta(
            url: url.absoluteString,
            method: "POST",
            headers: maskedHeaders
        )
        #endif

        return request
    }

    private func buildResponsesAPIRequest(
        systemPrompt: String?,
        messages: [[String: Any]],
        tools: [[String: Any]]?,
        maxTokens: Int,
        stream: Bool
    ) async throws -> URLRequest {
        let url: URL
        let isCodexOAuth = !forceResponsesAPI && isOAuth && customBaseURL == nil

        if isCodexOAuth {
            url = URL(string: "https://chatgpt.com/backend-api/codex/responses")!
        } else if isAzure, let azure = azureURL(path: "/responses") {
            url = azure
        } else {
            url = try requireEndpointURL(defaultPath: "/responses")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let token = try await getToken()
        applyKeyAuth(&request, token: token)

        if isCodexOAuth {
            request.setValue(Self.codexClientVersion, forHTTPHeaderField: "Version")
            request.setValue("responses=experimental", forHTTPHeaderField: "Openai-Beta")
            request.setValue("codex_cli_rs/\(Self.codexClientVersion) (iOS; arm64)", forHTTPHeaderField: "User-Agent")
            request.setValue("codex_cli_rs", forHTTPHeaderField: "Originator")
            if let accountId = codexAccountId {
                request.setValue(accountId, forHTTPHeaderField: "Chatgpt-Account-Id")
            }
        }

        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in perRequestHeaders?(["input": messages]) ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }

        var body: [String: Any] = [
            "model": model.id,
            "stream": stream,
            "store": false,
            "parallel_tool_calls": true,
            "input": messages,
        ]
        if maxTokens > 0, !isCodexOAuth {
            body["max_output_tokens"] = maxTokens
        }
        if isCodexOAuth {
            body["include"] = ["reasoning.encrypted_content"]
            body["reasoning"] = ["effort": "low"]
        }
        if let tier = SpeedTierSettings.responsesServiceTier(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            body["service_tier"] = tier
        }
        if let note = SpeedTierSettings.ultrafastUnsupportedNote(
            stored: SpeedTierSettings.storedTier(), modelId: model.id) {
            logger.info("[SpeedTier] \(note)")
        }
        if let sys = systemPrompt, !sys.isEmpty {
            body["instructions"] = sys
        }
        if let tools, !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        if sendsPriorityServiceTier {
            body["service_tier"] = "priority"
        }
        if !isCodexOAuth { applyModelOverrides(to: &body) }
        if !chatExtraBody.isEmpty && !isCodexOAuth {
            for (k, v) in chatExtraBody { body[k] = v }
            body["model"] = model.id
        }

        try guardRequestBodySize(body, context: "responsesAPI")

        if isCodexOAuth { Self.applyCodexRoutingHint(to: &request, body: body) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        #if DEBUG
        logOutgoingRequest(url: url, headers: request.allHTTPHeaderFields, body: body)
        #endif

        return request
    }

    // MARK: - Debug Logging

    #if DEBUG
    private func logOutgoingRequest(url: URL, headers: [String: String]?, body: [String: Any]) {
        var parts: [String] = []
        parts.append("📤 OpenAI Request")
        parts.append("  url: \(url.absoluteString)")
        parts.append("  model: \(body["model"] ?? "?")")
        parts.append("  stream: \(body["stream"] ?? "?")")
        let isCodexBackend = isOAuth && !forceResponsesAPI && customBaseURL == nil && !usesChatCompletionsAPI
        let modeLabel = forceResponsesAPI ? "Responses API"
            : isOAuth ? (isCodexBackend ? "OAuth (Codex)" : "OAuth") : "API Key"
        parts.append("  authMode: \(modeLabel)")

        if let accountId = codexAccountId {
            parts.append("  accountId: \(accountId)")
        }

        if let headers {
            for (key, val) in headers.sorted(by: { $0.key < $1.key }) {
                let display = key == "Authorization" ? "Bearer ***" : val
                parts.append("  header: \(key): \(display)")
            }
        }

        if let instructions = body["instructions"] as? String {
            let preview = String(instructions.prefix(200))
            parts.append("  instructions: \"\(preview)\"" + (instructions.count > 200 ? "..." : ""))
        }

        if let input = body["input"] as? [[String: Any]] {
            parts.append("  input messages: \(input.count)")
        } else if let messages = body["messages"] as? [[String: Any]] {
            parts.append("  messages: \(messages.count)")
        }

        if let tools = body["tools"] as? [[String: Any]] {
            let names = tools.compactMap { $0["name"] as? String }
            parts.append("  tools: [\(names.joined(separator: ", "))]")
        }

        if let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            let truncated = String(str.prefix(3000))
            parts.append("  Full Body:")
            parts.append(truncated)
            if str.count > 3000 {
                parts.append("  ... (\(str.count) chars total)")
            }
        }

        logger.debug("\(parts.joined(separator: "\n"))")
    }
    #endif

    // MARK: - Message Serialization

    /// Convert an LLMMessage to an OpenAI-compatible message dict.
    static func openAIMessageDict(_ msg: LLMMessage) -> [String: Any] {
        guard !msg.images.isEmpty || !msg.audios.isEmpty else {
            return ["role": msg.role.rawValue, "content": msg.content]
        }
        var parts: [[String: Any]] = []
        for img in msg.images {
            let dataURL = "data:\(img.mimeType);base64,\(img.data.base64EncodedString())"
            parts.append([
                "type": "image_url",
                "image_url": ["url": dataURL]
            ])
        }
        for audio in msg.audios {
            // GH#67: official Chat Completions audio-input shape.
            parts.append([
                "type": "input_audio",
                "input_audio": ["data": audio.base64Data, "format": audio.format]
            ])
        }
        if !msg.content.isEmpty {
            parts.append(["type": "text", "text": msg.content])
        }
        return ["role": msg.role.rawValue, "content": parts]
    }

    /// Responses-API counterpart of `openAIMessageDict`.
    static func responsesAPIMessageDict(_ msg: LLMMessage) -> [String: Any] {
        if msg.images.isEmpty && msg.audios.isEmpty {
            return ["role": msg.role.rawValue, "content": msg.content]
        }
        var parts: [[String: Any]] = []
        for img in msg.images {
            let dataURL = "data:\(img.mimeType);base64,\(img.data.base64EncodedString())"
            parts.append([
                "type": "input_image",
                "image_url": dataURL,
            ])
        }
        for audio in msg.audios {
            // GH#67: the Responses API keeps the SAME nested input_audio shape
            // as Chat Completions ({data, format}), unlike input_image which
            // flattens image_url to a string.
            parts.append([
                "type": "input_audio",
                "input_audio": ["data": audio.base64Data, "format": audio.format]
            ])
        }
        if !msg.content.isEmpty {
            parts.append(["type": "input_text", "text": msg.content])
        }
        return ["role": msg.role.rawValue, "content": parts]
    }

    // MARK: - Token

    private func getToken() async throws -> String {
        switch authMode {
        case .apiKey(let key):
            return key
        case .oauth(let provider):
            return try await provider()
        }
    }

    // MARK: - Response Parsing (non-streaming)

    private func parseChatCompletionsResult(_ json: [String: Any]) -> LLMResponse {
        let choices = json["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        let stopReason = choices.first?["finish_reason"] as? String
        let usage = (json["usage"] as? [String: Any]).map { parseChatCompletionsUsage($0) }

        var text = ""
        var attachments: [LLMMediaAttachment] = []

        if let stringContent = message["content"] as? String {
            text = stringContent
        } else if let arrayContent = message["content"] as? [[String: Any]] {
            for block in arrayContent {
                let blockType = block["type"] as? String ?? ""
                if blockType == "text", let t = block["text"] as? String {
                    text += t
                } else if blockType == "image_url",
                          let imgObj = block["image_url"] as? [String: Any],
                          let url = imgObj["url"] as? String,
                          let attachment = Self.parseDataURL(url, mediaType: .image) {
                    attachments.append(attachment)
                }
            }
        }

        if let images = message["images"] as? [[String: Any]] {
            for img in images {
                if let imgObj = img["image_url"] as? [String: Any],
                   let url = imgObj["url"] as? String,
                   let attachment = Self.parseDataURL(url, mediaType: .image) {
                    attachments.append(attachment)
                }
            }
        }

        var response = LLMResponse(text: text, stopReason: stopReason, usage: usage)
        response.mediaAttachments = attachments
        return response
    }

    /// Parse a data URL (e.g. "data:image/png;base64,iVBOR...") into an LLMMediaAttachment.
    private static func parseDataURL(_ url: String, mediaType: LLMMediaAttachment.MediaType) -> LLMMediaAttachment? {
        guard url.hasPrefix("data:") else { return nil }
        let rest = url.dropFirst(5)
        guard let semicolonIdx = rest.firstIndex(of: ";"),
              let commaIdx = rest.firstIndex(of: ",") else { return nil }
        let mimeType = String(rest[rest.startIndex..<semicolonIdx])
        let b64String = String(rest[rest.index(after: commaIdx)...])
        guard let data = Data(base64Encoded: b64String) else { return nil }
        return LLMMediaAttachment(type: mediaType, mimeType: mimeType, data: data)
    }

    private func parseResponsesAPIResult(_ json: [String: Any]) -> LLMResponse {
        var text = ""
        if let output = json["output"] as? [[String: Any]] {
            for item in output {
                if let content = item["content"] as? [[String: Any]] {
                    for c in content {
                        if let t = c["text"] as? String { text += t }
                    }
                }
            }
        }
        let usage = (json["usage"] as? [String: Any]).map { parseResponsesAPIUsageDict($0) }
        return LLMResponse(text: text, stopReason: json["status"] as? String, usage: usage)
    }

    // MARK: - SSE Parsing Helpers

    func parseResponsesAPITextDelta(_ event: [String: Any]) -> String? {
        let type = event["type"] as? String
        if type == "response.output_text.delta" {
            return event["delta"] as? String
        }
        return nil
    }

    func parseResponsesAPIUsage(_ event: [String: Any]) -> LLMUsage? {
        let type = event["type"] as? String
        if type == "response.completed",
           let response = event["response"] as? [String: Any],
           let usage = response["usage"] as? [String: Any] {
            return parseResponsesAPIUsageDict(usage)
        }
        return nil
    }

    // MARK: - Usage Parsing

    private func parseChatCompletionsUsage(_ usage: [String: Any]) -> LLMUsage {
        let cacheRead = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
            ?? (usage["prompt_cache_hit_tokens"] as? Int)
        let promptTokens = usage["prompt_tokens"] as? Int ?? 0
        let freshInput = (cacheRead.map { promptTokens - $0 }).flatMap { $0 >= 0 ? $0 : nil } ?? promptTokens
        return LLMUsage(
            inputTokens: freshInput,
            outputTokens: usage["completion_tokens"] as? Int ?? 0,
            cacheCreationInputTokens: nil,
            cacheReadInputTokens: cacheRead
        )
    }

    private func parseResponsesAPIUsageDict(_ usage: [String: Any]) -> LLMUsage {
        let cacheRead = (usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
        let totalInput = usage["input_tokens"] as? Int ?? 0
        let freshInput = (cacheRead.map { totalInput - $0 }).flatMap { $0 >= 0 ? $0 : nil } ?? totalInput
        return LLMUsage(
            inputTokens: freshInput,
            outputTokens: usage["output_tokens"] as? Int ?? 0,
            cacheCreationInputTokens: nil,
            cacheReadInputTokens: cacheRead
        )
    }

    // MARK: - Image Generation (/images/generations)

    /// Call the `/images/generations` endpoint to generate images.
    // MARK: - Raw Passthrough [T-model-use-passthrough-mode]

    /// Result of a raw passthrough call: unparsed response bytes + HTTP status + the fully-assembled URL
    /// that was actually hit (surfaced to the caller per the passthrough-mode contract).
    struct RawPassthroughResult {
        let data: Data
        let status: Int
        let contentType: String?
        let url: String
    }

    /// Execute a verbatim request against this provider instance's base URL with the instance's
    /// credentials.
    func rawPassthroughRequest(
        endpoint: String?,
        method: String,
        headers: [String: String],
        bodyObject: [String: Any]?
    ) async throws -> RawPassthroughResult {
        let url: URL
        if let ep = endpoint, ep.hasPrefix("/") {
            guard let u = hostRootURL(ep) else {
                throw LLMError.providerError(message: "Invalid passthrough endpoint: \(ep)")
            }
            url = u
        } else if let ep = endpoint {
            let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
            let v1Path = appendV1Suffix ? "/v1" : ""
            guard let u = URL(string: URLBuilding.join(base, v1Path, "/" + ep)) else {
                throw LLMError.providerError(message: "Invalid passthrough endpoint: \(ep)")
            }
            url = u
        } else {
            url = try requireEndpointURL(defaultPath: "/chat/completions")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = try await getToken()
        applyKeyAuth(&request, token: token)
        for (k, v) in extraHeaders { request.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in perRequestHeaders?(bodyObject ?? [:]) ?? [:] {
            request.setValue(v, forHTTPHeaderField: k)
        }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        if let bodyObject, method.uppercased() != "GET" {
            try guardRequestBodySize(bodyObject, context: "rawPassthrough")
            request.httpBody = try JSONSerialization.data(withJSONObject: bodyObject, options: [.sortedKeys])
        }

        let logURL = url.absoluteString.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url.absoluteString
        logger.info("[ModelUseRoute] route=raw-passthrough method=\(method) url=\(logURL) bodyKeys=[\((bodyObject ?? [:]).keys.sorted().joined(separator: ","))] headerOverrides=[\(headers.keys.sorted().joined(separator: ","))]")
        #if DEBUG
        if let bodyObject {
            logOutgoingRequest(url: url, headers: request.allHTTPHeaderFields, body: bodyObject)
            if let onWire = request.httpBody, let s = String(data: onWire, encoding: .utf8) {
                LastAPIRequestBody.shared.set(s, provider: "OpenAI")
            }
            let masked: [String: String] = (request.allHTTPHeaderFields ?? [:]).reduce(into: [:]) { acc, p in
                acc[p.key] = p.key.lowercased() == "authorization" ? "Bearer ***" : p.value
            }
            LastAPIRequestBody.shared.setRequestMeta(url: url.absoluteString, method: method, headers: masked)
        }
        #endif

        let (data, response) = try await streamingSession.data(for: request)
        let http = response as? HTTPURLResponse
        return RawPassthroughResult(
            data: data,
            status: http?.statusCode ?? -1,
            contentType: http?.value(forHTTPHeaderField: "Content-Type"),
            url: url.absoluteString
        )
    }

    func generateImage(
        prompt: String,
        n: Int = 1,
        size: String? = nil,
        quality: String? = nil
    ) async throws -> LLMResponse {
        let imagePath = imagePathOverride ?? "/images/generations"
        let url: URL
        if let abs = absoluteEndpointOverride, abs.hasPrefix("/"), let u = hostRootURL(abs) {
            url = u
        } else if isAzure, let azure = azureURL(path: imagePath) {
            url = azure
        } else {
            let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
            let v1Path = appendV1Suffix ? "/v1" : ""
            guard let u = URL(string: URLBuilding.join(base, v1Path, imagePath)) else {
                throw LLMError.providerError(message: "Invalid URL for \(imagePath)")
            }
            url = u
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600

        let token = try await getToken()
        applyKeyAuth(&request, token: token)
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in perRequestHeaders?([:]) ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }

        logger.info("🖼️ /images/generations auth: \(LogRedaction.secret(token)) isOAuth=\(isOAuth)")

        var body: [String: Any] = [
            "model": model.id,
            "prompt": prompt,
            "n": n,
        ]
        if let size { body["size"] = size }
        if let quality { body["quality"] = quality }

        for (k, v) in imageExtraBody { body[k] = v }
        body["model"] = model.id
        let userSetResponseFormat = imageExtraBody["response_format"] != nil

        try guardRequestBodySize(body, context: "generateImage")

        var triedWithoutFormat = userSetResponseFormat
        while true {
            if !triedWithoutFormat {
                body["response_format"] = "b64_json"
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            #if DEBUG
            logOutgoingRequest(url: url, headers: request.allHTTPHeaderFields, body: body)
            if let onWireBody = request.httpBody,
               let bodyStr = String(data: onWireBody, encoding: .utf8) {
                LastAPIRequestBody.shared.set(bodyStr, provider: "OpenAI")
            }
            let maskedHeaders: [String: String] = (request.allHTTPHeaderFields ?? [:]).reduce(into: [:]) { acc, pair in
                acc[pair.key] = pair.key == "Authorization" ? "Bearer ***" : pair.value
            }
            LastAPIRequestBody.shared.setRequestMeta(
                url: url.absoluteString,
                method: "POST",
                headers: maskedHeaders
            )
            #endif

            let (data, response) = try await streamingSession.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1

            #if DEBUG
            let httpResp = response as? HTTPURLResponse
            let respHeaders: [String: String]? = (httpResp?.allHeaderFields as? [String: Any])?
                .reduce(into: [String: String]()) { acc, pair in acc[pair.key] = "\(pair.value)" }
            LastAPIRequestBody.shared.setHTTPResponse(statusCode: statusCode, headers: respHeaders)
            if let preview = String(data: data.prefix(8 * 1024), encoding: .utf8) {
                LastAPIRequestBody.shared.appendResponseBody(preview)
            }
            #endif

            if !triedWithoutFormat && statusCode == 400 {
                let responseBody = String(data: data, encoding: .utf8) ?? ""
                if responseBody.lowercased().contains("response_format") || responseBody.contains("b64_json") {
                    logger.info("🖼️ Provider rejected b64_json, retrying without response_format")
                    body.removeValue(forKey: "response_format")
                    triedWithoutFormat = true
                    continue
                }
            }

            guard (200..<300).contains(statusCode) else {
                let responseBody = String(data: data, encoding: .utf8) ?? ""
                throw mapHTTPError(statusCode: statusCode, body: responseBody)
            }

            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            return try await parseImageGenerationsResult(json)
        }
    }

    /// Parse the `/images/generations` response.
    private func parseImageGenerationsResult(_ json: [String: Any]) async throws -> LLMResponse {
        guard let dataArray = json["data"] as? [[String: Any]] else {
            if json["choices"] != nil {
                throw LLMError.providerError(message: "[404] /images/generations not supported (got chat completions response)")
            }
            return LLMResponse(text: "", stopReason: "end_turn", usage: nil)
        }

        var attachments: [LLMMediaAttachment] = []
        var revisedPrompts: [String] = []

        for item in dataArray {
            let hintMime = item["mime_type"] as? String

            if let b64 = item["b64_json"] as? String,
               let imageData = Data(base64Encoded: b64) {
                let mime = hintMime ?? Self.detectImageMime(imageData)
                attachments.append(LLMMediaAttachment(type: .image, mimeType: mime, data: imageData))
            } else if let urlStr = item["url"] as? String, let url = URL(string: urlStr) {
                do {
                    let (imageData, urlResponse) = try await streamingSession.data(from: url)
                    let contentType = (urlResponse as? HTTPURLResponse)?
                        .value(forHTTPHeaderField: "Content-Type")
                    let mime = hintMime ?? contentType ?? Self.detectImageMime(imageData)
                    attachments.append(LLMMediaAttachment(type: .image, mimeType: mime, data: imageData))
                    logger.info("🖼️ Downloaded image from URL (\(imageData.count) bytes)")
                } catch {
                    logger.warning("🖼️ Failed to download image from \(urlStr): \(error.localizedDescription)")
                }
            }

            if let revised = item["revised_prompt"] as? String, !revised.isEmpty {
                revisedPrompts.append(revised)
            }
        }

        let text = revisedPrompts.isEmpty ? "" : revisedPrompts.joined(separator: "\n")
        var response = LLMResponse(text: text, stopReason: "end_turn", usage: nil)
        response.mediaAttachments = attachments
        return response
    }

    // MARK: - Image Editing (/images/edits)

    /// Call the `/images/edits` endpoint for image-to-image editing.
    func editImage(
        prompt: String,
        images: [LLMMessage.ImageAttachment],
        n: Int = 1,
        size: String? = nil,
        quality: String? = nil
    ) async throws -> LLMResponse {
        let url: URL
        if isAzure, let azure = azureURL(path: "/images/edits") {
            url = azure
        } else {
            let base = resolvedAPIBase(customBaseURL ?? "https://api.openai.com", appendV1: appendV1Suffix)
            let v1Path = appendV1Suffix ? "/v1" : ""
            guard let u = URL(string: URLBuilding.join(base, v1Path, "/images/edits")) else {
                throw LLMError.providerError(message: "Invalid URL for /images/edits")
            }
            url = u
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600

        let token = try await getToken()
        applyKeyAuth(&request, token: token)
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in perRequestHeaders?([:]) ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        func appendFile(_ name: String, filename: String, mimeType: String, data: Data) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n".data(using: .utf8)!)
        }

        appendField("model", model.id)
        appendField("prompt", prompt)
        appendField("n", "\(n)")
        appendField("response_format", "b64_json")
        if let size { appendField("size", size) }
        if let quality { appendField("quality", quality) }

        for (idx, img) in images.enumerated() {
            let ext = img.mimeType.split(separator: "/").last.map(String.init) ?? "png"
            let fieldName = idx == 0 ? "image" : "image[]"
            appendFile(fieldName, filename: "image\(idx).\(ext)", mimeType: img.mimeType, data: img.data)
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        #if DEBUG
        logger.debug("📤 OpenAI /images/edits request: model=\(model.id) prompt=\(prompt.prefix(100)) images=\(images.count)")
        let editSummary: [String: Any] = [
            "_endpoint": "/v1/images/edits",
            "_note": "multipart/form-data — binary fields elided",
            "model": model.id,
            "prompt": prompt,
            "n": n,
            "size": size as Any,
            "quality": quality as Any,
            "images": images.enumerated().map { idx, img in
                ["index": idx, "mime_type": img.mimeType, "bytes": img.data.count]
            },
        ]
        if let summary = try? JSONSerialization.data(withJSONObject: editSummary, options: [.prettyPrinted, .sortedKeys]),
           let summaryStr = String(data: summary, encoding: .utf8) {
            LastAPIRequestBody.shared.set(summaryStr, provider: "OpenAI")
        }
        let editHeaders: [String: String] = (request.allHTTPHeaderFields ?? [:]).reduce(into: [:]) { acc, pair in
            acc[pair.key] = pair.key == "Authorization" ? "Bearer ***" : pair.value
        }
        LastAPIRequestBody.shared.setRequestMeta(
            url: url.absoluteString,
            method: "POST",
            headers: editHeaders
        )
        #endif

        let (data, response) = try await streamingSession.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1

        #if DEBUG
        let httpResp = response as? HTTPURLResponse
        let respHeaders: [String: String]? = (httpResp?.allHeaderFields as? [String: Any])?
            .reduce(into: [String: String]()) { acc, pair in acc[pair.key] = "\(pair.value)" }
        LastAPIRequestBody.shared.setHTTPResponse(statusCode: statusCode, headers: respHeaders)
        if let preview = String(data: data.prefix(8 * 1024), encoding: .utf8) {
            LastAPIRequestBody.shared.appendResponseBody(preview)
        }
        #endif

        guard (200..<300).contains(statusCode) else {
            let responseBody = String(data: data, encoding: .utf8) ?? ""
            throw mapHTTPError(statusCode: statusCode, body: responseBody)
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        return try await parseImageGenerationsResult(json)
    }

    /// Detect image MIME type from magic bytes.
    private static func detectImageMime(_ data: Data) -> String {
        guard data.count >= 4 else { return "image/png" }
        let bytes = [UInt8](data.prefix(4))
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes[0] == 0xFF && bytes[1] == 0xD8 {
            return "image/jpeg"
        }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
            return "image/webp"
        }
        if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 {
            return "image/gif"
        }
        return "image/png"
    }

    // MARK: - Image Generation (Codex OAuth image_generation tool)

    /// Generate (or edit) an image through the Codex OAuth `image_generation` tool.
    func generateImageViaCodexResponses(
        prompt: String,
        inputImages: [LLMMessage.ImageAttachment] = [],
        topLevelModel: String? = nil,
        imageModel: String? = nil,
        size: String? = nil,
        quality: String? = nil
    ) async throws -> LLMResponse {
        let userContent = "Use the image generation tool to create: \(prompt)"
        var input: [[String: Any]]
        if inputImages.isEmpty {
            input = [["role": "user", "content": userContent]]
        } else {
            var parts: [[String: Any]] = [["type": "input_text", "text": userContent]]
            for img in inputImages {
                parts.append([
                    "type": "input_image",
                    "image_url": "data:\(img.mimeType);base64,\(img.data.base64EncodedString())",
                    "detail": "auto",
                ])
            }
            input = [["role": "user", "content": parts]]
        }

        let resolvedImageModel = imageModel ?? model.id
        var imageTool: [String: Any] = ["type": "image_generation"]
        if LLMModel.codexImageToolNeedsExplicitModel(resolvedImageModel) {
            imageTool["model"] = resolvedImageModel
        }

        let body: [String: Any] = [
            "model": topLevelModel ?? model.id,
            "instructions": "You are a helpful assistant. Use tools when available.",
            "input": input,
            "store": false,
            "tools": [imageTool],
            "reasoning": ["effort": "low"],
            "include": [],
            "tool_choice": "auto",
            "parallel_tool_calls": true,
            "stream": true,
        ]

        let (lineStream, _) = try await streamRaw(body: body, isResponsesAPI: true)
        return try await consumeCodexImageStream(lineStream)
    }

    /// Consume a Codex Responses SSE stream and extract a generated image, distinguishing the four
    /// documented failure modes (summary §5/§8/§11.3).
    private func consumeCodexImageStream(
        _ lineStream: AsyncThrowingStream<String, Error>
    ) async throws -> LLMResponse {
        var b64Result: String?
        var revisedPrompt: String?
        var imageCallFailed = false
        var refusalText: String?

        func scanItem(_ item: [String: Any]) {
            guard let type = item["type"] as? String else { return }
            if type == "image_generation_call" {
                if let status = item["status"] as? String, status == "failed" {
                    imageCallFailed = true
                }
                if let r = item["result"] as? String, !r.isEmpty { b64Result = r }
                if let rp = item["revised_prompt"] as? String { revisedPrompt = rp }
            } else if type == "message" || type == "output_text" {
                if let content = item["content"] as? [[String: Any]] {
                    for c in content where (c["type"] as? String)?.contains("text") == true {
                        if let t = c["text"] as? String, !t.isEmpty { refusalText = t }
                    }
                } else if let t = item["text"] as? String, !t.isEmpty {
                    refusalText = t
                }
            }
        }

        do {
            for try await line in lineStream {
                guard let payload = Self.ssePayloadLocal(line) else { continue }
                if payload == "[DONE]" { break }
                guard let data = payload.data(using: .utf8),
                      let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }

                switch event["type"] as? String {
                case "response.output_item.done":
                    if let item = event["item"] as? [String: Any] { scanItem(item) }
                case "response.output_text.done", "response.output_text.delta":
                    if let t = event["text"] as? String, !t.isEmpty { refusalText = t }
                    else if let delta = event["delta"] as? String, !delta.isEmpty {
                        refusalText = (refusalText ?? "") + delta
                    }
                case "response.completed":
                    if b64Result == nil,
                       let resp = event["response"] as? [String: Any],
                       let output = resp["output"] as? [[String: Any]] {
                        output.forEach(scanItem)
                    }
                case "response.failed", "error":
                    let msg = ((event["response"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                        ?? (event["error"] as? [String: Any])?["message"] as? String
                        ?? "Codex image generation failed"
                    throw LLMError.providerError(message: msg)
                default:
                    break
                }
            }
        } catch let e as LLMError {
            throw e
        } catch {
            throw LLMError.networkError(underlying: error)
        }

        if let b64 = b64Result, let imgData = Data(base64Encoded: b64) {
            let mime = Self.detectImageMime(imgData)
            var response = LLMResponse(text: revisedPrompt ?? "", stopReason: "end_turn", usage: nil)
            response.mediaAttachments = [LLMMediaAttachment(type: .image, mimeType: mime, data: imgData)]
            return response
        }

        if imageCallFailed || refusalText != nil {
            let reason = refusalText?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LLMError.providerError(
                message: "Image generation rejected by safety system" + (reason.map { ": \($0)" } ?? ""))
        }

        throw LLMError.providerError(message: "No image data in Codex response")
    }

    /// Local copy of OpenAIAgentProvider.ssePayload (avoids widening that type's access).
    private static func ssePayloadLocal(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let after = line.dropFirst(5)
        return after.first == " " ? String(after.dropFirst()) : String(after)
    }

    // MARK: - Error Handling

    func mapError(_ error: Error) -> LLMError {
        if error is CancellationError { return .cancelled }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorCancelled { return .cancelled }
            return .networkError(underlying: error)
        }
        if let llmError = error as? LLMError { return llmError }
        return .providerError(message: error.localizedDescription)
    }

    func mapHTTPError(statusCode: Int, body: String) -> LLMError {
        if statusCode == 401 || statusCode == 403 { return .invalidAPIKey(detail: "HTTP \(statusCode): \(String(body.prefix(200)))") }
        if statusCode == 429 { return .rateLimited }

        let transientStatusCodes: Set<Int> = [500, 502, 503, 504, 529]
        if transientStatusCodes.contains(statusCode) {
            return .transientError(message: "HTTP \(statusCode): \(body.prefix(200))", statusCode: statusCode)
        }

        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return .providerError(message: "[\(statusCode)] \(message)")
        }

        return .providerError(message: "HTTP \(statusCode): \(body.prefix(500))")
    }
}
