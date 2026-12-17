import Foundation
import CryptoKit
import os.log

private let thinkingLogger = AppLogger(category: "Thinking")

extension OpenAIAgentProvider {
    // MARK: - Thinking Config

    /// [T-thinking-off-explicit] The wire value for "thinking OFF", or nil to
    /// keep the historical omit-the-field behavior. ALLOWLIST, not blanket:
    /// the first pass sent "minimal" to every custom-base vendor and the
    /// on-device sweep showed why that's wrong — MiMo's strict enum rejects
    /// it outright, and generic-branch vendors with unknown semantics (xAI
    /// grok, NVIDIA NIM-hosted models) can't be assumed to accept it either.
    /// Only vendors whose off tier is DOCUMENTED get an explicit value:
    ///   • official OpenAI base → "none" (their documented off tier);
    ///   • Volcano Ark (volces/ark bases, seed/doubao families) → "minimal"
    ///     (their smallest tier — the vendor whose non-off default motivated
    ///     this fix in the first place).
    /// Everyone else keeps field omission = the vendor's own default, which
    /// is exactly the pre-fix behavior.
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
    /// [T-xhigh-effort-clamp] Model families whose backends only accept
    /// low/medium/high for reasoning_effort and reject "xhigh" outright
    /// (MiMo-2.5/Pro → 400 literal_error; Agnes → 422 unknown variant).
    static func reasoningEffort(for model: LLMModel, level: ThinkingLevel = .medium) -> String? {
        guard model.supportsReasoning ?? false else { return nil }
        return switch level {
        case .off: nil
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        // [T-ios-ultra-effort-clamp] Ultra is a CLIENT-SIDE "Max + multi-agent
        // orchestration" toggle, not a server reasoning-effort tier. The wire
        // `reasoning.effort` field tops out at "max": ChatGPT/Codex compact
        // endpoints reject a literal "ultra" (400 invalid effort / silently
        // ignored), and CLIProxyAPI / sub2api both send "max" for Ultra (their
        // forwarding registries list levels only up to "max"; the "ultra" entry
        // is display-manifest-only and never enters the request body). So clamp
        // ultra → "max" here. If/when we implement the orchestration layer it
        // stays a local behavior; the effort string never becomes "ultra".
        case .max, .ultra: "max"
        }
    }

    /// Inject provider-specific thinking parameters into the Chat Completions request body.
    /// Different OpenAI-compatible providers use different mechanisms:
    ///   - OpenAI native: `reasoning_effort` (low/medium/high)
    ///   - Qwen3: `enable_thinking: true` + `thinking_budget` in extra body
    ///   - DeepSeek/GLM/Kimi/MiniMax: no params needed (model always reasons)
    /// [T-thinking-off-explicit] `offEffort` is the provider-appropriate wire
    /// value for "thinking OFF" ("none" for official OpenAI, "minimal" for
    /// custom-base providers like Volcano Ark whose smallest tier is minimal).
    /// nil = keep the historical omit-the-field behavior. Only the branches
    /// where an explicit off value is known-safe consume it; forced-reasoning
    /// families (DeepSeek pre-V4 / GLM / Kimi / MiniMax) and OpenRouter keep
    /// omitting, because those backends reject or misinterpret an off tier
    /// ("Reasoning is mandatory for this endpoint").
    /// - Parameter unifiedReasoningEffort: [T-unified-reasoning-effort] true when
    ///   the endpoint (Volcengine Ark / Azure) exposes EVERY model through a single
    ///   OpenAI `reasoning_effort` surface. When set, the vendor-native id branches
    ///   (`deepseek-v4` → `thinking:{}`, and the `deepseek/glm/kimi/minimax`
    ///   self-reasoning skip) are bypassed so those models fall through to the
    ///   generic `reasoning_effort` path instead. Only Ark/Azure set this, so
    ///   official direct DeepSeek/GLM/Kimi endpoints keep their native behavior.
    /// Inject the provider-specific thinking parameters for one request.
    ///
    /// [T-thinking-rules-phase1] The body of this function used to be a six-branch
    /// if-return chain keyed on model-id substrings. That logic now lives in
    /// `ThinkingRuleResolver` as a data-driven rule registry (see design §4/§5); this
    /// remains as the call-site-compatible entry point so every caller — and the golden
    /// snapshot that pins this exact signature — is unchanged.
    ///
    /// Behaviour is byte-for-byte identical to the pre-refactor chain, enforced by
    /// ThinkingWireGoldenSnapshotTests (105 rows generated against the old code and
    /// committed before the refactor, fdc28e2b).
    ///
    /// PHASE 1 SCOPE: OpenAI-compatible endpoints only. Gemini and Anthropic keep their
    /// own emitters and are not routed through the resolver yet.
    static func injectThinkingParams(into body: inout [String: Any], model: LLMModel, level: ThinkingLevel, isOpenRouter: Bool = false, maxTokens: Int = 0, offEffort: String? = nil, unifiedReasoningEffort: Bool = false, isMistral: Bool = false, isXAI: Bool = false, isDashScope: Bool = false, isCerebras: Bool = false, providerInstanceId: String? = nil) {
        // [T-thinking-rules-phase2] Load this instance's user-authored rules. Absent an
        // instance id (title-gen references, tests) or with no rules stored, this is []
        // and resolution is byte-for-byte the Phase 1 behaviour.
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
        // [T-thinking-vision-diag] The INPUTS the decision turned on, logged before the
        // decision itself. Every one of these was reconstructed by hand at least once
        // during the thinking-off 400 investigation — `authoritative` in particular is
        // invisible from the request body, from the model id, and from the endpoint URL,
        // so without it a log reader cannot tell a vendor's own declaration from a guess
        // about somebody else's relay.
        //
        // Debug-level: this is one extra line per request and, unlike the `[resolve]`
        // line below, it is only of interest once something already looks wrong.
        // Metadata only — no prompt, no key, no image.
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
        // [T-thinking-rules-observability] Design §8 / Psyche#100: which rule actually
        // won must be inspectable, or a rule layer just replaces one hidden variable with
        // a more complicated one. psyche-config exposure is Phase 2.
        //
        // [T-thinking-vision-diag] `trace.logLine` now also carries `gates=[…]` whenever a
        // gate intervened, so this single INFO line answers both "which rule won" and
        // "did anything override it, on what evidence" — the two questions the original
        // "Provider error: 400" report could not answer at all.
        thinkingLogger.info("[resolve] model=\(model.id) level=\(level.rawValue) \(trace.logLine)")
    }

    /// [T-thinking-levels-data-driven] The wire effort string for a UI level,
    /// before any per-model clamp. Single source for the mapping that was
    /// previously re-spelled in each branch.
    ///
    /// `.off` maps to "low" so callers can use this unconditionally — every
    /// caller guards on `level.isEnabled` first, and the OFF wire value is
    /// chosen separately by `explicitOffEffort`.
    /// [T-ios-ultra-effort-clamp] `.ultra` is a client-side orchestration
    /// concept; on the wire it tops out at "max".
    static func wireEffort(for level: ThinkingLevel) -> String {
        switch level {
        case .off, .low: "low"
        case .medium: "medium"
        case .high: "high"
        case .xhigh: "xhigh"
        case .max, .ultra: "max"
        }
    }

    /// [T-reasoning-effort-data-driven] Snap an effort string onto the tiers the
    /// model actually declares.
    ///
    /// Necessary because the catalog's effort sets are far from uniform —
    /// `["low","medium","high"]`, `["high","max"]`, `["high","xhigh"]`,
    /// `["none","high","max"]` all occur. Sending an undeclared tier is the same
    /// class of failure the MiMo/Agnes xhigh clamp already exists for ("Invalid
    /// reasoning_effort: xhigh" 400s), so honoring the declaration is what makes
    /// enabling these families safe.
    ///
    /// Nearest-tier semantics: walk down to the closest declared tier at or below
    /// the request, and only if none exists walk up to the lowest declared one.
    /// Downgrading is preferred because overshooting costs the user money and
    /// latency they did not ask for. `values == nil` (no declaration) passes the
    /// string through untouched, preserving the pre-existing behavior.
    static func clampEffort(_ effort: String, to values: [String]?) -> String {
        guard let values, !values.isEmpty else { return effort }
        if values.contains(effort) { return effort }
        // Canonical weakest → strongest ladder. Anything the catalog lists that
        // isn't on this ladder (unknown future tier) is ignored for ordering
        // purposes but still honored by the exact-match check above.
        let ladder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        guard let want = ladder.firstIndex(of: effort) else { return effort }
        let declared = values.compactMap { v in ladder.firstIndex(of: v).map { ($0, v) } }
            .sorted { $0.0 < $1.0 }
        guard !declared.isEmpty else { return effort }
        if let below = declared.last(where: { $0.0 <= want }) { return below.1 }
        return declared[0].1
    }
}
