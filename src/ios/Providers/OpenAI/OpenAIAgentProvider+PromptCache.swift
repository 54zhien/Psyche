import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - Prompt Cache Key

    /// Whether this provider may receive the `prompt_cache_key` request field.
    static func shouldSendPromptCacheKey(for provider: OpenAIProvider) -> Bool {
        if provider.customBaseURL == nil && !provider.isAzure { return true }
        return provider.forceResponsesAPI
    }

    /// Derives a stable per-conversation `prompt_cache_key` for the Responses API.
    static func derivePromptCacheKey(from messages: [AgentMessage]) -> String {
        for msg in messages where msg.role == .user {
            for part in msg.parts {
                if case .text(let t) = part, !t.isEmpty {
                    return cacheKey(hashing: t)
                }
            }
        }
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
        return cacheKey(hashing: "psyche-empty-conversation")
    }

    /// `psyche-<first 32 hex of SHA256>` - the shared shape for every cache key this type derives.
    static func cacheKey(hashing input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "psyche-\(hex.prefix(32))"
    }
}
