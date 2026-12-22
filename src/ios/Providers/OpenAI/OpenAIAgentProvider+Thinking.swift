import Foundation
import CryptoKit
import os.log

private let thinkingLogger = AppLogger(category: "Thinking")

extension OpenAIAgentProvider {
    // MARK: - Thinking Config

    /// The wire value for "thinking OFF", or nil to keep the historical omit-the-field behavior.
    static func explicitOffEffort(for provider: OpenAIProvider, model: LLMModel, level: ThinkingLevel) -> String? {
        guard !level.isEnabled else { return nil }
        if provider.customBaseURL == nil && !provider.isAzure { return "none" }
        let base = provider.customBaseURL?.lowercased() ?? ""
        let lid = model.id.lowercased()
        if base.contains("volces") || base.contains("ark.")
            || lid.contains("seed-") || lid.contains("doubao") {
            return "minimal"
        }
        return nil
    }

    /// Returns the reasoning effort level string for the model, or nil if not supported.
    static func reasoningEffort(for model: LLMModel, level: ThinkingLevel = .medium) -> String? {
        guard model.supportsReasoning ?? false else { return nil }
        return switch level {
        case .off: nil
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max, .ultra: "max"
        }
    }

    /// Inject provider-specific thinking parameters into the Chat Completions request body.
    static func injectThinkingParams(into body: inout [String: Any], model: LLMModel, level: ThinkingLevel, isOpenRouter: Bool = false, maxTokens: Int = 0, offEffort: String? = nil, unifiedReasoningEffort: Bool = false, isMistral: Bool = false, isXAI: Bool = false, isDashScope: Bool = false, isCerebras: Bool = false, providerInstanceId: String? = nil) {
        let userRules = providerInstanceId.map { ThinkingRuleCache.shared.rules(for: $0) } ?? []
        let ctx = ThinkingResolveContext(
            modelId: model.id,
            supportsReasoning: model.supportsReasoning,
            declaredEffortValues: model.reasoningEffortValues,
            declaresNoEffortTiers: model.declaresNoEffortTiers ?? false,
            effortDeclarationIsAuthoritative: model.effortDeclarationIsAuthoritative ?? false,
            isXAI: isXAI,
            level: level,
            maxTokens: maxTokens,
            isOpenRouter: isOpenRouter,
            usesUnifiedReasoningEffort: unifiedReasoningEffort,
            isMistral: isMistral,
            isDashScope: isDashScope,
            isCerebras: isCerebras,
            offEffort: offEffort,
            userRules: userRules
        )
        thinkingLogger.debug(
            "[resolve.in] model=\(model.id) level=\(level.rawValue)"
            + " supportsReasoning=\(model.supportsReasoning.map(String.init(describing:)) ?? "nil")"
            + " declaredTiers=\(model.reasoningEffortValues.map { "[\($0.joined(separator: ","))]" } ?? "nil")"
            + " authoritative=\(model.effortDeclarationIsAuthoritative.map(String.init(describing:)) ?? "nil")"
            + " noEffortTiers=\(model.declaresNoEffortTiers.map(String.init(describing:)) ?? "nil")"
            + " offEffort=\(offEffort ?? "nil")"
            + " endpoint=[openrouter=\(isOpenRouter) unified=\(unifiedReasoningEffort)"
            + " mistral=\(isMistral) xai=\(isXAI) dashscope=\(isDashScope)]"
            + " userRules=\(userRules.count)"
        )
        let trace = ThinkingRuleResolver.apply(to: &body, ctx: ctx)
        thinkingLogger.info("[resolve] model=\(model.id) level=\(level.rawValue) \(trace.logLine)")
    }

    /// The wire effort string for a UI level, before any per-model clamp.
    static func wireEffort(for level: ThinkingLevel) -> String {
        switch level {
        case .off, .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max, .ultra: "max"
        }
    }

    /// Snap an effort string onto the tiers the model actually declares.
    static func clampEffort(_ effort: String, to values: [String]?) -> String {
        guard let values, !values.isEmpty else { return effort }
        if values.contains(effort) { return effort }
        let ladder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        guard let want = ladder.firstIndex(of: effort) else { return effort }
        let declared = values.compactMap { v in ladder.firstIndex(of: v).map { ($0, v) } }
            .sorted { $0.0 < $1.0 }
        guard !declared.isEmpty else { return effort }
        if let below = declared.last(where: { $0.0 <= want }) { return below.1 }
        return declared[0].1
    }
}
