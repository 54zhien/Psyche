import Foundation

enum ThinkingLevelCatalog {
    private static let rules: [(match: (String) -> Bool, max: ThinkingLevel)] = [
        ({ $0.hasPrefix("gpt-6-astra") }, .max),
        ({ $0.hasPrefix("gpt-6-sol") || $0.hasPrefix("gpt-6-luna") }, .max),
        ({ $0.hasPrefix("gpt-6.1-sol") || $0.hasPrefix("gpt-6-1-sol") }, .max),
        ({ $0.hasPrefix("gpt-5.6-sol") || $0.hasPrefix("gpt-5.6-terra") }, .max),
        ({ $0.hasPrefix("gpt-5.6-luna") }, .max),
        ({ $0.hasPrefix("gpt-5.5") }, .xhigh),
        ({ $0.contains("mimo") || $0.contains("agnes") }, .high),
        ({ $0.contains("seed-") || $0.contains("bytedance-seed") }, .high),
        ({ Self.normalizedHasPrefix($0, "claude-opus-4") }, .max),
        ({ Self.normalizedHasPrefix($0, "claude-opus-5") }, .max),
        ({ Self.normalizedHasPrefix($0, "claude-sonnet-5-5") }, .max),
        ({ $0.contains("deepseek-flash") || $0.contains("deepseek-v4") }, .max),
    ]

    static func declaredMaxLevel(for modelId: String) -> ThinkingLevel? {
        let lid = modelId.lowercased()
        return rules.first { $0.match(lid) }?.max
    }

    private static func normalizedHasPrefix(_ id: String, _ prefix: String) -> Bool {
        let normalized = id.replacingOccurrences(of: ".", with: "-")
        return normalized.hasPrefix(prefix)
    }
}
