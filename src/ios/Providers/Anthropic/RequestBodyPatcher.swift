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

    struct Options: Sendable {
        var images: [String: (data: Data, mimeType: String)] = [:]
        var modelId = ""
        var budget = 0
        var effort: String?
        var disabled = false
        var history: [String?]?
        var injectPlaceholder = false
        var extendedCacheTTL = false
    }

    // The SDK awaits its HTTP client in the calling task. URLProtocol runs on
    // another queue, so pass an opaque per-attempt key across that boundary.
    @TaskLocal static var currentToken: String?

    static func withOptions<T>(_ options: Options, operation: () async throws -> T) async rethrows -> T {
        let token = register(options)
        defer { remove(token) }
        return try await $currentToken.withValue(token, operation: operation)
    }

    static let requestTokenHeader = "X-Psyche-Request-Token"
    private static let lock = NSLock()
    private static var active: [String: Options] = [:]

    static func register(_ options: Options) -> String {
        let token = UUID().uuidString
        lock.lock()
        active[token] = options
        lock.unlock()
        return token
    }

    static func remove(_ token: String) {
        lock.lock()
        active[token] = nil
        lock.unlock()
    }

    static func options(for request: NSMutableURLRequest) -> Options {
        guard let token = request.value(forHTTPHeaderField: requestTokenHeader) else { return Options() }
        request.setValue(nil, forHTTPHeaderField: requestTokenHeader)
        lock.lock()
        defer { lock.unlock() }
        return active[token] ?? Options()
    }

    static func patchToolResultsWithImages(into request: NSMutableURLRequest, options: Options) {
        let images = options.images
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

    /// Anthropic-compat proxies (DeepSeek's deepseek-v4-pro etc.) reject
    /// history requests where a previous assistant turn produced a thinking
    /// block but the field isn't echoed back. Real Anthropic enforces this
    /// too via signed `thinking` blocks, which we don't carry over the wire,
    /// so this patch only runs for non-official endpoints (gated upstream).
    /// Synthesizes a `{type:"thinking", thinking:"..."}` block at the head
    /// of each assistant message that had captured reasoning content,
    /// satisfying the compat-proxy requirement without forging signatures.
    static func injectThinkingBlocksForCompatProxy(into request: NSMutableURLRequest, options: Options) {
        let (history, injectPlaceholder) = (options.history, options.injectPlaceholder)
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
    static func injectThinkingConfig(into request: NSMutableURLRequest, options: Options) {
        let budget = options.budget
        var effort = options.effort
        let disabledRaw = options.disabled
        let disabledForModel = options.modelId
        guard budget > 0 || effort != nil || disabledRaw else { return }

        guard let body = request.httpBody,
              var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }

        let modelId = (json["model"] as? String) ?? ""
        let useAdaptive = AnthropicProvider.modelUsesAdaptiveThinking(modelId)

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
    static func injectCacheTTL(into request: NSMutableURLRequest, options: Options) {
        guard options.extendedCacheTTL else { return }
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
