//
//  RequestBodyPatcher.swift
//  Psyche
//

import Foundation
import os.log

private let logger = AppLogger(category: "AnthropicStreamTransport")

enum RequestBodyPatcher {
    /// If the request uses httpBodyStream instead of httpBody, read the stream and assign the result to
    /// httpBody so subsequent patchers can access it.
    static func materializeBodyStream(_ request: NSMutableURLRequest) {
        if let body = request.httpBody, !body.isEmpty { return }
        guard let stream = request.httpBodyStream else { return }
        stream.open()
        var data = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65_536)
        defer { buf.deallocate() }
        while true {
            let n = stream.read(buf, maxLength: 65_536)
            if n > 0 {
                data.append(buf, count: n)
            } else {
                break
            }
        }
        stream.close()
        request.httpBody = data
    }

    /// Re-serialize the JSON body with `.sortedKeys` to ensure deterministic key ordering across requests.
    static func normalizeKeyOrder(in request: NSMutableURLRequest) {
        guard let body = request.httpBody,
              let json = try? JSONSerialization.jsonObject(with: body),
              let normalized = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return }
        request.httpBody = normalized
    }

    /// Cheap pre-check for the tool-patching injectors below.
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

    /// Inject cache_control on the last tool definition so that tools + system form a stable cached prefix.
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

    /// Set pending tool result images for the next outgoing request (called from AnthropicAgentProvider
    /// before the SDK builds the body).
    static func setToolResultImages(_ images: [String: (data: Data, mimeType: String)],
                                    requestToken: String) {
        guard !images.isEmpty else { return }
        imageLock.lock()
        _toolResultImagesByToken[requestToken] = images
        _imageTokenOrder.removeAll { $0 == requestToken }
        _imageTokenOrder.append(requestToken)
        while _imageTokenOrder.count > maxPendingImageEntries {
            _toolResultImagesByToken.removeValue(forKey: _imageTokenOrder.removeFirst())
        }
        imageLock.unlock()
    }

    /// Header the request token travels on.
    static let requestTokenHeader = "X-Psyche-Request-Token"

    private static let tokenLock = NSLock()
    private static var _pendingRequestToken: String?

    /// Hand the next Anthropic request a correlation token.
    static func setRequestToken(_ token: String) {
        tokenLock.lock()
        _pendingRequestToken = token
        tokenLock.unlock()
    }

    /// Move the pending token onto this request's headers.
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
    static func stripRequestToken(from request: NSMutableURLRequest) {
        request.setValue(nil, forHTTPHeaderField: requestTokenHeader)
    }

    /// Cap on un-consumed image payloads; see `setToolResultImages`.
    private static let maxPendingImageEntries = 16
    private static var _toolResultImagesByToken: [String: [String: (data: Data, mimeType: String)]] = [:]
    /// Tokens of `_toolResultImagesByToken`, oldest first (eviction order).
    private static var _imageTokenOrder: [String] = []

    /// Atomically take and clear the pending images for ONE request.
    private static func takeToolResultImages(requestToken: String?) -> [String: (data: Data, mimeType: String)] {
        guard let requestToken else { return [:] }
        imageLock.lock()
        defer { imageLock.unlock() }
        _imageTokenOrder.removeAll { $0 == requestToken }
        return _toolResultImagesByToken.removeValue(forKey: requestToken) ?? [:]
    }

    /// Rewrites tool_result blocks that have associated images (looked up by tool_use_id) into multi-part
    /// content arrays with image + text blocks.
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
    /// Model the pending `_thinkingDisabled` intent was computed for; "" means unstamped (legacy callers).
    private static var _thinkingDisabledModelId: String = ""

    /// One request's thinking intent.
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

    /// Explicitly disable thinking for the next request.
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
    /// One entry per assistant message in chronological order.
    private static var _reasoningHistory: [String?]? = nil
    /// When true, assistant turns with nil/empty reasoning still get an empty `{type:"thinking",
    /// thinking:""}` block prepended.
    private static var _reasoningInjectPlaceholder: Bool = false

    /// Stash the captured `reasoningContent` for each assistant turn (in order).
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

    /// Anthropic-compat proxies (DeepSeek's deepseek-v4-pro etc.) reject history requests where a previous
    /// assistant turn produced a thinking block but the field is not echoed back.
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
            if !hasReal && !injectPlaceholder { continue }

            var contentArray: [[String: Any]]
            if let arr = messages[mi]["content"] as? [[String: Any]] {
                contentArray = arr
            } else if let str = messages[mi]["content"] as? String {
                contentArray = str.isEmpty ? [] : [["type": "text", "text": str]]
            } else {
                contentArray = []
            }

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
    static func injectThinkingConfig(into request: NSMutableURLRequest) {
        let requestToken = request.value(forHTTPHeaderField: requestTokenHeader)
        let budget: Int
        var effort: String?
        let disabledRaw: Bool
        let disabledForModel: String
        if let requestToken, !requestToken.isEmpty {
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
        }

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
            json["thinking"] = ["type": "adaptive", "display": "summarized"]
            var oc = (json["output_config"] as? [String: Any]) ?? [:]
            oc["effort"] = effort ?? "medium"
            json["output_config"] = oc
            (json["thinking"] as? [String: Any]).map { _ in
                if var t = json["thinking"] as? [String: Any] {
                    t.removeValue(forKey: "budget_tokens")
                    json["thinking"] = t
                }
            }
        } else {
            let effectiveBudget = budget > 0 ? budget : 16384
            json["thinking"] = ["type": "enabled", "budget_tokens": effectiveBudget]
        }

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
