import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - Prompt Cache Key

    /// [T-ios-prompt-cache-key-400] Whether this provider may receive the
    /// `prompt_cache_key` request field.
    ///
    /// ALLOWLIST, not blanket — same shape as `explicitOffEffort`. The field is
    /// a pure cache-locality hint with no behavioural meaning, so the cost of
    /// omitting it is a weaker cache hit rate, while the cost of sending it to a
    /// vendor that doesn't know it can be total request failure: strict-schema
    /// gateways answer `400 UNKNOWN_FIELD: 未知请求字段：prompt_cache_key`
    /// (reported against self-hosted deepseek-v4 endpoints) instead of ignoring
    /// the extra key. That asymmetry is why the default must be "don't send".
    ///
    /// Allowed:
    ///   • official OpenAI base (`customBaseURL == nil`, non-Azure) — the vendor
    ///     that defines the field; required on GPT-5.6+ for reliable prefix
    ///     matching.
    ///   • `forceResponsesAPI` relays — an explicit user opt-in declaring the
    ///     base speaks the Responses API (sub2api and friends). These need the
    ///     key because they synthesize no server-side fallback
    ///     (Wei-Shaw/sub2api#1134), and opting in is the user asserting
    ///     Responses-API compatibility.
    ///
    /// Everyone else — plain custom-base OpenAI-compatible endpoints, Azure —
    /// gets the field omitted, which is the pre-regression behaviour.
    ///
    /// TODO: if a specific non-`forceResponsesAPI` gateway is later confirmed to
    /// handle the field correctly, add it here by base-URL match rather than
    /// widening the default.
    static func shouldSendPromptCacheKey(for provider: OpenAIProvider) -> Bool {
        if provider.customBaseURL == nil && !provider.isAzure { return true }
        return provider.forceResponsesAPI
    }

    /// Derives a stable per-conversation `prompt_cache_key` for the Responses API.
    ///
    /// The Responses API hits prompt cache by matching stable prefixes keyed on
    /// `prompt_cache_key`. Codex CLI sets this to its `conversation_id`; at this
    /// layer we don't have one, so we hash the first user message's text, which
    /// is re-sent verbatim on every turn of the same chat and therefore stable
    /// across turns while differing between chats.
    ///
    /// When there is no user text yet (first turn with an empty placeholder,
    /// tool-only input, etc.) it falls back to hashing the FIRST message's
    /// structural shape instead. That shape is re-sent verbatim on later turns,
    /// so the key stays stable for the conversation.
    ///
    /// It used to return a fresh `UUID()` in that case, which guaranteed a
    /// different key on every request of such a conversation and therefore a
    /// permanent 100% cache miss — the exact failure mode this key exists to
    /// prevent. A constant is not an option either: distinct conversations must
    /// not collide onto one key.
    static func derivePromptCacheKey(from messages: [AgentMessage]) -> String {
        for msg in messages where msg.role == .user {
            for part in msg.parts {
                if case .text(let t) = part, !t.isEmpty {
                    return cacheKey(hashing: t)
                }
            }
        }
        // No user text anywhere — derive from the first message's shape so the
        // key is still deterministic across turns.
        if let first = messages.first {
            let shape = first.parts.map { part -> String in
                switch part {
                case .text(let t): return "t:\(t.count)"
                case .toolUse(let id, let name, _, _): return "tu:\(name):\(id)"
                case .toolResult(let id, let name, _, _, _, _, _, _, _): return "tr:\(name):\(id)"
                case .imageData(_, let mime, _): return "img:\(mime)"
                }
            }.joined(separator: "|")
            if !shape.isEmpty {
                return cacheKey(hashing: "\(first.role)|\(shape)")
            }
        }
        // Truly nothing to key on (empty message list). Constant rather than a
        // random UUID: with no content there is no prefix to collide over, and a
        // fixed value at least lets consecutive such requests share a cache
        // entry instead of guaranteeing a miss.
        return cacheKey(hashing: "psyche-empty-conversation")
    }

    /// `psyche-<first 32 hex of SHA256>` — the shared shape for every cache key
    /// this type derives.
    static func cacheKey(hashing input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "psyche-\(hex.prefix(32))"
    }
}
