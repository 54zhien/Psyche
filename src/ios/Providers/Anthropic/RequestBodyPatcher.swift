//
//  RequestBodyPatcher.swift
//  PsycheApp (split from OAuthHTTPClient.swift)
//

import Foundation
import os.log

private let logger = AppLogger(category: "AnthropicStreamTransport")

enum RequestBodyPatcher {
    /// If the request uses httpBodyStream instead of httpBody, read the stream
    /// and assign the result to httpBody so subsequent patchers can access it.
    static func materializeBodyStream(_ request: NSMutableURLRequest) {
        if let body = request.httpBody, !body.isEmpty { return }
        guard let stream = request.httpBodyStream else { return }
        stream.open()
        var data = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65_536)
        defer { buf.deallocate() }
        // Read until EOF — don't rely on hasBytesAvailable which can be false
        // before the first read on some stream types.
        while true {
            let n = stream.read(buf, maxLength: 65_536)
            if n > 0 {
                data.append(buf, count: n)
            } else {
                break  // 0 = EOF, -1 = error
            }
        }
        stream.close()
        // Always set httpBody (even if empty) since the stream is now consumed
        request.httpBody = data
    }

    /// Re-serialize the JSON body with `.sortedKeys` to ensure deterministic key
    /// ordering across requests. This is critical for Anthropic prompt caching:
    /// the SDK encodes with `JSONEncoder` (which has its own key order), but the
    /// patchers below round-trip through `JSONSerialization`. Without `.sortedKeys`,
    /// the key ordering is non-deterministic and can change between requests even
    /// for identical logical content, breaking cache prefix matching.
    static func normalizeKeyOrder(in request: NSMutableURLRequest) {
        guard let body = request.httpBody,
              let json = try? JSONSerialization.jsonObject(with: body),
              let normalized = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return }
        request.httpBody = normalized
    }

    /// [T-ios-listsessions-perf] Cheap pre-check for the tool-patching
    /// injectors below. Each of them parses the ENTIRE request body — system
    /// prompt, full message history, every tool schema — and re-serialises it,
    /// but then does nothing unless a "tools" key is present. A request with no
    /// tools (title generation, the compaction summariser, any plain
    /// completion) therefore paid two full JSON passes to reach a `return`.
    ///
    /// A byte scan for the key is orders of magnitude cheaper than
    /// JSONSerialization and cannot produce a false NEGATIVE: if the body
    /// really has a top-level "tools" key, those exact bytes are in it. A false
    /// positive (the string appearing inside message text) merely falls through
    /// to the parse that would have happened anyway.
    private static func bodyMentionsTools(_ body: Data) -> Bool {
        let needle = Array("\"tools\"".utf8)
        let n = needle.count
        guard body.count >= n else { return false }
        return body.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            let limit = body.count - n
            var i = 0
            while i <= limit {
                if base[i] == needle[0] {
                    var k = 1
                    while k < n, base[i + k] == needle[k] { k += 1 }
                    if k == n { return true }
                }
                i += 1
            }
            return false
        }
    }

    /// Inject cache_control on the last tool definition so that tools + system
    /// form a stable cached prefix.
    static func injectToolsCacheControl(into request: NSMutableURLRequest) {
        guard let body = request.httpBody,
              bodyMentionsTools(body),
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              var tools = json["tools"] as? [[String: Any]],
              !tools.isEmpty else { return }

        let lastIdx = tools.count - 1
        if tools[lastIdx]["cache_control"] == nil {
            tools[lastIdx]["cache_control"] = ["type": "ephemeral"]
            json["tools"] = tools
            if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
                request.httpBody = newBody
            }
        }
    }

    static func injectEagerInputStreaming(into request: NSMutableURLRequest) {
        guard let body = request.httpBody,
              bodyMentionsTools(body),
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              var tools = json["tools"] as? [[String: Any]] else { return }

        var modified = false
        for i in tools.indices {
            if tools[i]["eager_input_streaming"] == nil {
                tools[i]["eager_input_streaming"] = true
                modified = true
            }
        }

        guard modified else { return }
        json["tools"] = tools

        if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
            request.httpBody = newBody
        }
    }

    // MARK: - Structured tool result images

    private static let imageLock = NSLock()
    private static var _toolResultImages: [String: (data: Data, mimeType: String)] = [:]

    /// [T-anthropic-toolimages-cross-request] Set pending tool result images for
    /// the next outgoing request (called from AnthropicAgentProvider before the
    /// SDK builds the body).
    ///
    /// This is process-global state consumed by whichever request reaches
    /// `URLProtocol.startLoading` next — exactly the hazard already documented
    /// for the thinking flags below ([T-ios-thinking-flag-cross-request]), and
    /// this pair had no equivalent guard.
    ///
    /// With several chat sessions streaming at once (device log 2026-09-17:
    /// 4 sessions, 14 concurrent AnthropicStreamTransport threads) the set/take
    /// handoff interleaves:
    ///
    ///     session A  setToolResultImages(A)
    ///     session B  setToolResultImages(B)      <- overwrites A's entry
    ///     session A  request goes out, take()    <- gets B's images
    ///     session B  request goes out, take()    <- gets nothing
    ///
    /// The result is A's request being patched with B's image payload: tool_result
    /// blocks rewritten against `tool_use_id`s that belong to a different
    /// conversation, and B's own images silently dropped.
    ///
    /// Images are now keyed by the request they were computed for. The token is
    /// only a correlation id, so a request that carries none (legacy callers,
    /// non-agent paths) simply finds nothing and is left unpatched rather than
    /// consuming someone else's payload.
    static func setToolResultImages(_ images: [String: (data: Data, mimeType: String)],
                                    requestToken: String) {
        guard !images.isEmpty else { return }
        imageLock.lock()
        _toolResultImagesByToken[requestToken] = images
        _imageTokenOrder.removeAll { $0 == requestToken }
        _imageTokenOrder.append(requestToken)
        // Bound the table: a request that is built but never sent (cancelled
        // mid-turn, provider fallback picking another vendor) would otherwise
        // leave its entry behind forever. Entries are tiny, but this is a
        // process-global dictionary on a path that runs every turn.
        //
        // [T-anthropic-keyauth-toolimages] Evict the OLDEST entries, by write
        // order. This used to drop the lexicographically smallest tokens -
        // random UUIDs, so the entry just written for the request about to go
        // out was as likely to go as any stale one. While the key-auth chain
        // never claimed its entries the table sat at the cap, and an OAuth
        // request could lose its own freshly staged images.
        while _imageTokenOrder.count > maxPendingImageEntries {
            _toolResultImagesByToken.removeValue(forKey: _imageTokenOrder.removeFirst())
        }
        imageLock.unlock()
    }

    /// [T-anthropic-toolimages-cross-request] Header the request token travels
    /// on. Stripped before the request leaves the device, the same way
    /// `X-Psyche-OAuth-UUID` is.
    static let requestTokenHeader = "X-Psyche-Request-Token"

    private static let tokenLock = NSLock()
    private static var _pendingRequestToken: String?

    /// Hand the next Anthropic request a correlation token. Consumed by
    /// `stampRequestToken`, which writes it onto the actual URLRequest.
    static func setRequestToken(_ token: String) {
        tokenLock.lock()
        _pendingRequestToken = token
        tokenLock.unlock()
    }

    /// Move the pending token onto this request's headers.
    ///
    /// This handoff is still last-writer-wins, but the window is the one the
    /// SDK needs to build a body — and unlike the image payload it is
    /// self-correcting: a request that picks up the wrong token simply finds
    /// no images under it and goes out unpatched, instead of being patched
    /// with another conversation's data.
    static func stampRequestToken(onto request: NSMutableURLRequest) {
        tokenLock.lock()
        let token = _pendingRequestToken
        _pendingRequestToken = nil
        tokenLock.unlock()
        if let token {
            request.setValue(token, forHTTPHeaderField: requestTokenHeader)
        }
    }

    /// Strip the correlation header before the request leaves the device.
    /// Runs after every patcher that needs to read the token.
    static func stripRequestToken(from request: NSMutableURLRequest) {
        request.setValue(nil, forHTTPHeaderField: requestTokenHeader)
    }

    /// Cap on un-consumed image payloads; see `setToolResultImages`.
    private static let maxPendingImageEntries = 16
    private static var _toolResultImagesByToken: [String: [String: (data: Data, mimeType: String)]] = [:]
    /// Tokens of `_toolResultImagesByToken`, oldest first (eviction order).
    private static var _imageTokenOrder: [String] = []

    /// Atomically take and clear the pending images for ONE request.
    ///
    /// Returns empty when the request carries no token or its entry is gone —
    /// both mean "this request has no images of its own", which is the correct
    /// answer. Never falls back to another request's payload.
    private static func takeToolResultImages(requestToken: String?) -> [String: (data: Data, mimeType: String)] {
        guard let requestToken else { return [:] }
        imageLock.lock()
        defer { imageLock.unlock() }
        _imageTokenOrder.removeAll { $0 == requestToken }
        return _toolResultImagesByToken.removeValue(forKey: requestToken) ?? [:]
    }

    /// Rewrites tool_result blocks that have associated images (looked up by tool_use_id)
    /// into multi-part content arrays with image + text blocks.
    ///
    /// SwiftAnthropic encodes `.toolResult(id, content)` as a string, but the API
    /// accepts an array of content blocks for vision. This replaces the string content
    /// using structured image data passed via `setToolResultImages()`.
    static func patchToolResultsWithImages(into request: NSMutableURLRequest) {
        let token = request.value(forHTTPHeaderField: requestTokenHeader)
        let images = takeToolResultImages(requestToken: token)
        guard !images.isEmpty else { return }

        guard let body = request.httpBody,
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              var messages = json["messages"] as? [[String: Any]] else { return }

        var modified = false

        for mi in messages.indices {
            guard var content = messages[mi]["content"] as? [[String: Any]] else { continue }
            for ci in content.indices {
                guard content[ci]["type"] as? String == "tool_result",
                      let toolUseId = content[ci]["tool_use_id"] as? String,
                      let imageInfo = images[toolUseId] else { continue }

                let textContent = content[ci]["content"] as? String ?? ""
                let base64 = imageInfo.data.base64EncodedString()

                // Build multi-part content array
                var contentArray: [[String: Any]] = [
                    [
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": imageInfo.mimeType,
                            "data": base64
                        ]
                    ]
                ]
                if !textContent.isEmpty {
                    contentArray.append(["type": "text", "text": textContent])
                }

                content[ci]["content"] = contentArray
                modified = true
            }
            messages[mi]["content"] = content
        }

        guard modified else { return }
        json["messages"] = messages

        if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
            request.httpBody = newBody
            logger.info("[RequestBodyPatcher] Patched tool results with image content blocks")
        }
    }

    // MARK: - Extended cache TTL

    private static let ttlLock = NSLock()
    private static var _extendedCacheTTL = false

    /// Enable or disable 1-hour cache TTL injection for subsequent requests.
    static func setExtendedCacheTTL(_ enabled: Bool) {
        ttlLock.lock()
        _extendedCacheTTL = enabled
        ttlLock.unlock()
    }

    private static var extendedCacheTTLEnabled: Bool {
        ttlLock.lock()
        defer { ttlLock.unlock() }
        return _extendedCacheTTL
    }

    // MARK: - Thinking config

    private static let thinkingLock = NSLock()
    private static var _thinkingBudget: Int = 0
    private static var _thinkingEffort: String? = nil
    private static var _thinkingDisabled: Bool = false
    /// [T-ios-thinking-flag-cross-request] Model the pending `_thinkingDisabled`
    /// intent was computed for; "" means unstamped (legacy callers).
    private static var _thinkingDisabledModelId: String = ""

    /// One request's thinking intent. A provider that has a request token
    /// stages its intent under that token, so concurrent Anthropic requests
    /// (main chat vs title generation / warmup, or several sessions) cannot
    /// consume each other's flag. Legacy callers without a token keep using
    /// the single pending slot above.
    private struct ThinkingIntent {
        var budget: Int = 0
        var effort: String? = nil
        var disabled: Bool = false
        var modelId: String = ""
    }
    private static var _thinkingIntentsByToken: [String: ThinkingIntent] = [:]
    private static var _thinkingIntentOrder: [String] = []
    private static let maxPendingThinkingEntries = 16

    private static func updateThinkingIntent(token: String, _ body: (inout ThinkingIntent) -> Void) {
        thinkingLock.lock()
        defer { thinkingLock.unlock() }
        var intent = _thinkingIntentsByToken[token] ?? ThinkingIntent()
        body(&intent)
        _thinkingIntentsByToken[token] = intent
        _thinkingIntentOrder.removeAll { $0 == token }
        _thinkingIntentOrder.append(token)
        while _thinkingIntentOrder.count > maxPendingThinkingEntries {
            _thinkingIntentsByToken.removeValue(forKey: _thinkingIntentOrder.removeFirst())
        }
    }

    private static func takeThinkingIntent(requestToken: String) -> ThinkingIntent? {
        thinkingLock.lock()
        defer { thinkingLock.unlock() }
        _thinkingIntentOrder.removeAll { $0 == requestToken }
        return _thinkingIntentsByToken.removeValue(forKey: requestToken)
    }

    /// Set thinking budget tokens for the next request (0 = disabled).
    /// Used for legacy Claude models (<= 4.5) that take `thinking.type="enabled"`
    /// + `budget_tokens`.
    static func setThinkingBudget(_ budget: Int, requestToken: String? = nil, modelId: String = "") {
        if let requestToken {
            updateThinkingIntent(token: requestToken) { intent in
                intent.budget = budget
                if !modelId.isEmpty { intent.modelId = modelId }
            }
            return
        }
        thinkingLock.lock()
        _thinkingBudget = budget
        thinkingLock.unlock()
    }

    /// Set adaptive thinking effort for the next request (nil = unset).
    /// Used for Claude 4.6+ which take `thinking.type="adaptive"` +
    /// `output_config.effort = low|medium|high|xhigh|max` and ignore the
    /// older budget-based form.
    static func setThinkingEffort(_ effort: String?, requestToken: String? = nil, modelId: String = "") {
        if let requestToken {
            updateThinkingIntent(token: requestToken) { intent in
                intent.effort = effort
                if !modelId.isEmpty { intent.modelId = modelId }
            }
            return
        }
        thinkingLock.lock()
        _thinkingEffort = effort
        thinkingLock.unlock()
    }

    /// Explicitly disable thinking for the next request. Needed for adaptive
    /// models (Claude 4.6+/5) whose SERVER default is thinking-on when the
    /// request has no thinking field — omission is not "off" there.
    ///
    /// [T-ios-thinking-flag-cross-request] `modelId` is the model the intent was
    /// computed FOR. These three flags are process-global and are consumed by
    /// whichever request reaches `URLProtocol.startLoading` next — and the set
    /// (in AnthropicAgentProvider, before the SDK builds the body) is separated
    /// from the take (when the request actually goes out) by a wide window.
    /// Anything else that fires an Anthropic request in between — title
    /// generation, which calls `streamAgentMessage(thinkingLevel: .off)` on a
    /// possibly DIFFERENT model — can consume an intent that was never meant
    /// for it, or leave one behind for the next turn. Stamping the model lets
    /// the consumer drop a mismatched intent instead of applying it blindly.
    static func setThinkingDisabled(modelId: String = "", requestToken: String? = nil) {
        if let requestToken {
            updateThinkingIntent(token: requestToken) { intent in
                intent.disabled = true
                intent.modelId = modelId
            }
            return
        }
        thinkingLock.lock()
        _thinkingDisabled = true
        _thinkingDisabledModelId = modelId
        thinkingLock.unlock()
    }

    /// Returns (disabled, modelIdItWasSetFor).
    private static func takeThinkingDisabled() -> (Bool, String) {
        thinkingLock.lock()
        defer { thinkingLock.unlock() }
        let d = _thinkingDisabled
        let m = _thinkingDisabledModelId
        _thinkingDisabled = false
        _thinkingDisabledModelId = ""
        return (d, m)
    }

    private static func takeThinkingBudget() -> Int {
        thinkingLock.lock()
        defer { thinkingLock.unlock() }
        let b = _thinkingBudget
        _thinkingBudget = 0
        return b
    }

    private static func takeThinkingEffort() -> String? {
        thinkingLock.lock()
        defer { thinkingLock.unlock() }
        let e = _thinkingEffort
        _thinkingEffort = nil
        return e
    }

    // MARK: - Compat-proxy reasoning echo

    private static let reasoningEchoLock = NSLock()
    /// One entry per assistant message in chronological order. Non-nil values
    /// are echoed back as a synthesized `{"type":"thinking","thinking":...}`
    /// content block at the head of the corresponding assistant message.
    /// Drained by the next request (single-shot like the other patcher state).
    private static var _reasoningHistory: [String?]? = nil
    /// When true, assistant turns with nil/empty reasoning still get an empty
    /// `{type:"thinking", thinking:""}` block prepended. Required by
    /// compat-proxies (e.g. DeepSeek V4) that demand the field be present on
    /// every assistant turn once any thinking has occurred — interrupted
    /// streams or cross-provider sessions otherwise produce 400s.
    private static var _reasoningInjectPlaceholder: Bool = false

    /// Stash the captured `reasoningContent` for each assistant turn (in
    /// order). Called by AnthropicAgentProvider just before kicking off the
    /// SDK request when the configured endpoint isn't the official one and
    /// thinking is enabled — see AnthropicProvider.isOfficialAnthropicEndpoint
    /// for why this is gated.
    static func setReasoningHistory(_ history: [String?]?, injectPlaceholder: Bool = false) {
        reasoningEchoLock.lock()
        _reasoningHistory = history
        _reasoningInjectPlaceholder = injectPlaceholder
        reasoningEchoLock.unlock()
    }

    private static func takeReasoningHistory() -> (history: [String?]?, injectPlaceholder: Bool) {
        reasoningEchoLock.lock()
        defer { reasoningEchoLock.unlock() }
        let h = _reasoningHistory
        let p = _reasoningInjectPlaceholder
        _reasoningHistory = nil
        _reasoningInjectPlaceholder = false
        return (h, p)
    }

    /// Anthropic-compat proxies (DeepSeek's deepseek-v4-pro etc.) reject
    /// history requests where a previous assistant turn produced a thinking
    /// block but the field isn't echoed back. Real Anthropic enforces this
    /// too via signed `thinking` blocks, which we don't carry over the wire,
    /// so this patch only runs for non-official endpoints (gated upstream).
    /// Synthesizes a `{type:"thinking", thinking:"..."}` block at the head
    /// of each assistant message that had captured reasoning content,
    /// satisfying the compat-proxy requirement without forging signatures.
    static func injectThinkingBlocksForCompatProxy(into request: NSMutableURLRequest) {
        let (history, injectPlaceholder) = takeReasoningHistory()
        guard history != nil || injectPlaceholder else { return }
        let h = history ?? []

        guard let body = request.httpBody,
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              var messages = json["messages"] as? [[String: Any]] else { return }

        var assistantIdx = 0
        var injectedReal = 0
        var injectedPlaceholder = 0
        for mi in messages.indices {
            guard (messages[mi]["role"] as? String) == "assistant" else { continue }
            defer { assistantIdx += 1 }

            let reasoning: String? = (assistantIdx < h.count) ? h[assistantIdx] : nil
            let hasReal = reasoning?.isEmpty == false
            // Skip when there's nothing to inject for this turn and placeholder
            // is off — keeps no-op turns untouched.
            if !hasReal && !injectPlaceholder { continue }

            // Materialize content into the array form (the API accepts both
            // a string and an array of blocks; we need an array to prepend).
            var contentArray: [[String: Any]]
            if let arr = messages[mi]["content"] as? [[String: Any]] {
                contentArray = arr
            } else if let str = messages[mi]["content"] as? String {
                contentArray = str.isEmpty ? [] : [["type": "text", "text": str]]
            } else {
                contentArray = []
            }

            // Skip if the message already starts with a thinking block (defensive
            // — shouldn't happen given our convertMessages doesn't emit them).
            if let first = contentArray.first, first["type"] as? String == "thinking" { continue }

            let thinkingText = hasReal ? reasoning! : ""
            contentArray.insert([
                "type": "thinking",
                "thinking": thinkingText,
            ], at: 0)
            messages[mi]["content"] = contentArray
            if hasReal { injectedReal += 1 } else { injectedPlaceholder += 1 }
        }

        guard injectedReal + injectedPlaceholder > 0 else { return }
        json["messages"] = messages
        if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
            request.httpBody = newBody
            logger.info("[RequestBodyPatcher] Injected thinking blocks for compat-proxy endpoint: real=\(injectedReal) placeholder=\(injectedPlaceholder)")
        }
    }

    /// Inject the appropriate thinking config + beta headers based on the model.
    ///
    /// Two protocol shapes:
    ///   - Adaptive (Claude 4.6+): `thinking.type="adaptive"` + `output_config.effort`,
    ///     plus the `effort-2025-11-24` beta. The older budget form is silently
    ///     ignored by these models so the user sees "thinking enabled but no
    ///     thinking output". Confirmed against CLIProxyAPI / sub2api.
    ///   - Legacy budget (Claude <= 4.5): `thinking.type="enabled"` +
    ///     `budget_tokens=N`, plus the `interleaved-thinking-2025-05-14` beta.
    ///
    /// In both cases temperature handling follows AnthropicProvider.modelRejectsTemperature
    /// — Claude 4.6+ rejects temperature entirely, so we drop it.
    static func injectThinkingConfig(into request: NSMutableURLRequest) {
        let requestToken = request.value(forHTTPHeaderField: requestTokenHeader)
        let budget: Int
        var effort: String?
        let disabledRaw: Bool
        let disabledForModel: String
        if let requestToken, !requestToken.isEmpty {
            // Token-stamped request: only the intent staged for THIS token
            // applies. An unstaged request gets nothing rather than consuming
            // another request's pending flag.
            let intent = takeThinkingIntent(requestToken: requestToken)
            budget = intent?.budget ?? 0
            effort = intent?.effort
            disabledRaw = intent?.disabled ?? false
            disabledForModel = intent?.modelId ?? ""
        } else {
            budget = takeThinkingBudget()
            effort = takeThinkingEffort()
            let taken = takeThinkingDisabled()
            disabledRaw = taken.0
            disabledForModel = taken.1
        }
        // Nothing to do if the caller didn't set any thinking intent for this request.
        guard budget > 0 || effort != nil || disabledRaw else { return }

        guard let body = request.httpBody,
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }

        let modelId = (json["model"] as? String) ?? ""
        let useAdaptive = AnthropicProvider.modelUsesAdaptiveThinking(modelId)

        // [T-ios-thinking-flag-cross-request] Honour the disable intent only if
        // it was computed for THIS model. The flags are process-global and are
        // claimed by whichever request reaches startLoading first, so an intent
        // set for model A can otherwise be applied to a request for model B
        // (title generation fires its own `.off` Anthropic request on a
        // possibly different model between the set and the take). An unstamped
        // intent ("" — no caller passed a model) is honoured as before so this
        // cannot silently drop a legitimate disable.
        let disabled = disabledRaw
            && (disabledForModel.isEmpty || disabledForModel == modelId)
        if disabledRaw && !disabled {
            logger.info("[Thinking] dropped cross-request disable intent set for \(disabledForModel) — this request is \(modelId)")
        }

        if disabled, budget <= 0, effort == nil {
            // Explicit off (an enable intent, if both were set, wins and skips this).
            // [T-claude5-thinking-off] The literal is per model, re-derived from the
            // on-wire model id rather than the resolver's shape: `disabled` 400s on
            // Claude 5.5 / Fable, `between_tools` 400s on everything but Sonnet 5.5,
            // and sending nothing leaves Claude 5 thinking at its default effort.
            let thinking: [String: Any]
            switch AnthropicProvider.offThinking(for: modelId) {
            case .omit:
                return
            case .disabled:
                thinking = ["type": "disabled"]
            case .betweenTools:
                thinking = ["type": "between_tools"]
            case .lowEffort:
                thinking = [:]
                effort = "low"
            }
            if !thinking.isEmpty {
                json["thinking"] = thinking
                if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
                    request.httpBody = newBody
                }
                return
            }
            // .lowEffort: thinking cannot be switched off on this model, so fall
            // through to the adaptive branch below at the lowest effort.
        }

        // Beta headers: each protocol needs its own beta token. Append without
        // disturbing any tokens the SDK / OAuth path already set.
        var betas: [String] = []
        if let existing = request.value(forHTTPHeaderField: "anthropic-beta"), !existing.isEmpty {
            betas = existing.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        if useAdaptive {
            if !betas.contains("effort-2025-11-24") { betas.append("effort-2025-11-24") }
        } else {
            if !betas.contains("interleaved-thinking-2025-05-14") { betas.append("interleaved-thinking-2025-05-14") }
        }
        request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")

        if useAdaptive {
            // Adaptive: thinking.type=adaptive, no budget_tokens; effort goes
            // under output_config.effort. If the caller only set a budget
            // (legacy code path), default to "medium" so we still get thinking.
            //
            // [T-anthropic-thinking-display] Explicitly request
            // `display: "summarized"`. Adaptive thinking's `display` field
            // controls whether the server returns readable thinking-summary text
            // ("summarized") or blanks the thinking block ("omitted", thinking:""
            // + signature only — indistinguishable from redacted). The DEFAULT
            // flipped from "summarized" (Sonnet/Opus 4.6) to "omitted" on Opus
            // 4.7+ / newer tiers, so relying on the default left claude-sonnet-5
            // etc. with empty thinking even after we dropped the redact-thinking
            // beta (958ee16c). Setting it explicitly makes thinking text visible
            // regardless of the model's default. Independent mechanism from the
            // beta header — both were needed.
            json["thinking"] = ["type": "adaptive", "display": "summarized"]
            var oc = (json["output_config"] as? [String: Any]) ?? [:]
            oc["effort"] = effort ?? "medium"
            json["output_config"] = oc
            // Strip any legacy budget that may have been left around.
            (json["thinking"] as? [String: Any]).map { _ in
                if var t = json["thinking"] as? [String: Any] {
                    t.removeValue(forKey: "budget_tokens")
                    json["thinking"] = t
                }
            }
        } else {
            // Legacy: thinking.type=enabled with budget_tokens.
            // Defensive: if the caller only set effort (newer code path) but
            // we hit a pre-4.6 model, fall back to a reasonable budget.
            let effectiveBudget = budget > 0 ? budget : 16384
            json["thinking"] = ["type": "enabled", "budget_tokens": effectiveBudget]
        }

        // Anthropic requires temperature=1 when legacy thinking is enabled,
        // but Claude >= 4.6 rejects the temperature parameter entirely
        // (see AnthropicProvider.modelRejectsTemperature). Adaptive thinking
        // models all fall under that rejection rule.
        if AnthropicProvider.modelRejectsTemperature(modelId) {
            json.removeValue(forKey: "temperature")
        } else {
            json["temperature"] = 1
        }

        if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
            request.httpBody = newBody
        }
    }

    /// Injects `"ttl": "1h"` into every `cache_control` object in messages and system prompt.
    static func injectCacheTTL(into request: NSMutableURLRequest) {
        guard extendedCacheTTLEnabled else { return }
        guard let body = request.httpBody,
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }

        var modified = false

        // Patch messages
        if var messages = json["messages"] as? [[String: Any]] {
            for mi in messages.indices {
                guard var content = messages[mi]["content"] as? [[String: Any]] else { continue }
                for ci in content.indices {
                    if var cc = content[ci]["cache_control"] as? [String: Any], cc["ttl"] == nil {
                        cc["ttl"] = "1h"
                        content[ci]["cache_control"] = cc
                        modified = true
                    }
                }
                messages[mi]["content"] = content
            }
            json["messages"] = messages
        }

        // Patch system prompt blocks
        if var system = json["system"] as? [[String: Any]] {
            for si in system.indices {
                if var cc = system[si]["cache_control"] as? [String: Any], cc["ttl"] == nil {
                    cc["ttl"] = "1h"
                    system[si]["cache_control"] = cc
                    modified = true
                }
            }
            json["system"] = system
        }

        guard modified else { return }
        if let newBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) {
            request.httpBody = newBody
        }
    }
}
