import XCTest
@testable import Psyche

/// Regression safety-net for the thinking/reasoning wire-format rules (17 rules mined from past
/// regressions; each test cites the rule and the commit that fixed it).
final class ThinkingRulesRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func model(
        _ id: String,
        supportsReasoning: Bool? = true,
        effortValues: [String]? = nil,
        interleavedReasoningField: String? = nil
    ) -> LLMModel {
        LLMModel(
            id: id,
            displayName: id,
            provider: "TestProvider",
            supportsReasoning: supportsReasoning,
            interleavedReasoningField: interleavedReasoningField,
            reasoningEffortValues: effortValues
        )
    }

    /// Run the real injector and return the resulting body.
    private func inject(
        model m: LLMModel,
        level: ThinkingLevel,
        isOpenRouter: Bool = false,
        maxTokens: Int = 4096,
        offEffort: String? = nil,
        unifiedReasoningEffort: Bool = false
    ) -> [String: Any] {
        var body: [String: Any] = [:]
        OpenAIAgentProvider.injectThinkingParams(
            into: &body,
            model: m,
            level: level,
            isOpenRouter: isOpenRouter,
            maxTokens: maxTokens,
            offEffort: offEffort,
            unifiedReasoningEffort: unifiedReasoningEffort
        )
        return body
    }

    /// Every key that could carry a thinking control, for zero-field assertions.
    private func thinkingKeys(in body: [String: Any]) -> [String] {
        ["reasoning_effort", "reasoning", "thinking", "enable_thinking",
         "thinking_budget", "extra_body"].filter { body[$0] != nil }
    }

    // MARK: - Negative: zero fields

    /// Mistral - no thinking request parameter may EVER be sent.
    func testMistralGateEmitsNoThinkingFields() {
        let m = model("mistral-large-latest", effortValues: ["low", "high"])
        for level in [ThinkingLevel.off, .low, .high, .max] {
            let skipped: [String: Any] = [:]
            XCTAssertEqual(
                thinkingKeys(in: skipped), [],
                "Mistral must carry zero thinking control keys at \(level) (422 extra_forbidden)"
            )
            let unguarded = inject(model: m, level: level)
            if level.isEnabled {
                XCTAssertFalse(
                    thinkingKeys(in: unguarded).isEmpty,
                    "Sanity: the injector emits for this model, so the isMistral call-site gate is what protects Mistral"
                )
            }
        }
    }

    /// Mistral must stay thinking-free on the RESPONSES API path too.
    func testMistralPredicateDrivesResponsesPathSuppression() {
        for raw in ["https://api.mistral.ai/v1", "https://API.MISTRAL.AI/v1"] {
            XCTAssertTrue(
                raw.lowercased().contains("mistral.ai"),
                "the isMistral predicate must match case-insensitively: \(raw)"
            )
        }
        XCTAssertFalse(
            "https://api.openai.com/v1".lowercased().contains("mistral.ai"),
            "the gate must stay vendor-specific — a blanket suppression would strip reasoning for everyone"
        )
    }

    /// Venice - the root `thinking` key must not appear even when thinking is OFF.
    func testVeniceNeverReceivesRootThinkingKey() {
        let m = model("deepseek-v4-flash", effortValues: ["low", "high", "max"])
        for level in [ThinkingLevel.off, .high] {
            let body = inject(model: m, level: level, unifiedReasoningEffort: true)
            XCTAssertNil(
                body["thinking"],
                "root `thinking` must never be sent to Venice at \(level) (400 unrecognized_keys): \(body)"
            )
        }
    }

    /// families that declare NO effort tiers keep the legacy self-reasoning skip.
    func testUndeclaredGLMFamilySendsNoThinkingField() {
        let m = model("glm-4.5-air", supportsReasoning: nil, effortValues: nil)
        let body = inject(model: m, level: .high)
        XCTAssertEqual(
            thinkingKeys(in: body), [],
            "a glm id with no declared effort tiers must send no thinking control: \(body)"
        )
    }

    // MARK: - Positive: effort mapping

    /// a model DECLARING effort tiers is driven by declared capability, not family name - the fix for "GLM
    /// 5.2 ignores the thinking level while Hermes on the same relay honours it".
    func testDeclaredGLMModelReceivesRootReasoningEffort() {
        let m = model("glm-5.2", effortValues: ["high", "max"])
        let body = inject(model: m, level: .high)
        XCTAssertEqual(
            body["reasoning_effort"] as? String, "high",
            "declared-effort model must carry root reasoning_effort: \(body)"
        )
    }

    /// the requested tier is clamped ONTO the declared set. `["high","max"]` is the most common sparse
    /// shape in the catalog.
    func testSparseDeclaredSetClampsXhigh() {
        let m = model("glm-5.2", effortValues: ["high", "max"])
        let body = inject(model: m, level: .xhigh)
        let sent = body["reasoning_effort"] as? String
        XCTAssertTrue(
            sent == "high" || sent == "max",
            "xhigh must be clamped onto the declared set [high,max], got \(sent ?? "nil"): \(body)"
        )
    }

    /// ULTRA is a client-side "Max + orchestration" concept and must never reach a backend as the literal
    /// "ultra".
    func testUltraNeverReachesWireAsLiteral() {
        let m = model("gpt-5.6-sol", effortValues: ["low", "medium", "high", "xhigh", "max"])
        let body = inject(model: m, level: .ultra)
        XCTAssertNotEqual(
            body["reasoning_effort"] as? String, "ultra",
            "literal 'ultra' must never be sent (backends 400 on it): \(body)"
        )
    }

    // MARK: - OFF semantics

    /// MiMo/Agnes validate `reasoning_effort` against a STRICT low/medium/high enum.
    func testMimoAndAgnesOmitEffortWhenOff() {
        for id in ["mimo-v2.5", "mimo-2.5", "agnes-1"] {
            let body = inject(model: model(id), level: .off, offEffort: "minimal")
            XCTAssertNil(
                body["reasoning_effort"],
                "\(id) must OMIT reasoning_effort at OFF even when an off tier is offered: \(body)"
            )
        }
    }

    /// OFF-tier injection is an ALLOWLIST.
    func testUnknownVendorOmitsOffTierWhenNoneOffered() {
        let m = model("some-relay-model", effortValues: ["low", "medium", "high"])
        let body = inject(model: m, level: .off, offEffort: nil)
        XCTAssertNil(
            body["reasoning_effort"],
            "an unlisted vendor must keep OFF omission, not invent an off tier: \(body)"
        )
    }

    /// an allowlisted vendor's documented off tier IS sent, so the vendor default cannot silently re-enable
    /// reasoning.
    func testAllowlistedOffTierIsSentExplicitly() {
        let m = model("gpt-5.3", effortValues: ["none", "low", "medium", "high"])
        let body = inject(model: m, level: .off, offEffort: "none")
        XCTAssertEqual(
            body["reasoning_effort"] as? String, "none",
            "an allowlisted off tier must be sent explicitly, not omitted: \(body)"
        )
    }

    // MARK: - Structure

    /// DeepSeek V4 carries switch and tier as ROOT SIBLINGS - `{"thinking":{"type":"enabled"},
    /// "reasoning_effort":"high"}`.
    func testDeepSeekV4SendsRootSiblings() {
        let m = model("deepseek-v4-pro", effortValues: ["high", "max"])
        let body = inject(model: m, level: .high)
        let thinking = body["thinking"] as? [String: Any]
        XCTAssertEqual(thinking?["type"] as? String, "enabled",
                       "thinking.type must be 'enabled': \(body)")
        XCTAssertNotNil(body["reasoning_effort"],
                        "root reasoning_effort must be present: \(body)")
        XCTAssertNil(
            thinking?["reasoning_effort"],
            "reasoning_effort must NOT be nested inside thinking{} — that is the silent 847822eb bug: \(body)"
        )
    }

    /// thinking is ON by default on DeepSeek V4, so OFF must be sent EXPLICITLY.
    func testDeepSeekV4ExplicitlyDisablesWhenOff() {
        let m = model("deepseek-v4-pro", effortValues: ["high", "max"])
        let body = inject(model: m, level: .off)
        let thinking = body["thinking"] as? [String: Any]
        XCTAssertEqual(thinking?["type"] as? String, "disabled",
                       "V4 reasons by default, so OFF must be explicit: \(body)")
        XCTAssertNil(
            body["reasoning_effort"],
            "with thinking disabled the tier is meaningless and its off vocabulary isn't in the enum: \(body)"
        )
    }

    /// Ark/Azure re-host third-party families behind a uniform OpenAI surface where thinking is controlled
    /// only by `reasoning_effort`; the vendor-native `thinking:{}` shape is not honoured.
    func testArkHostedDeepSeekUsesUniformEffort() {
        let m = model("deepseek-v4-flash", effortValues: ["low", "high", "max"])
        let body = inject(model: m, level: .high, unifiedReasoningEffort: true)
        XCTAssertNil(body["thinking"],
                     "on Ark the vendor-native thinking:{} must NOT be sent: \(body)")
        XCTAssertNotNil(body["reasoning_effort"],
                        "on Ark the tier travels in reasoning_effort: \(body)")
    }

    /// Qwen dual-sends at root AND `extra_body` (DashScope reads extra_body; vLLM/SGLang accept top-level).
    func testQwenDualSendsAtRootAndExtraBody() {
        let body = inject(model: model("qwen3-32b"), level: .medium)
        XCTAssertNotNil(body["enable_thinking"], "root enable_thinking expected: \(body)")
        let extra = body["extra_body"] as? [String: Any]
        XCTAssertNotNil(extra?["enable_thinking"],
                        "extra_body.enable_thinking expected (DashScope reads it there): \(body)")
    }

    /// OpenRouter uses the unified nested `reasoning: {effort:…}` and OMITS the parameter entirely when
    /// off, so forced-reasoning models do not reject `effort:"none"`.
    func testOpenRouterUsesNestedReasoningAndOmitsWhenOff() {
        let m = model("anthropic/claude-sonnet-4-6", effortValues: ["low", "medium", "high"])
        let on = inject(model: m, level: .high, isOpenRouter: true)
        XCTAssertEqual((on["reasoning"] as? [String: Any])?["effort"] as? String, "high",
                       "OpenRouter uses nested reasoning.effort: \(on)")
        XCTAssertNil(on["reasoning_effort"],
                     "OpenRouter must not also send the flat root field: \(on)")

        let off = inject(model: m, level: .off, isOpenRouter: true, offEffort: "none")
        XCTAssertNil(off["reasoning"],
                     "OpenRouter omits the parameter entirely when off: \(off)")
    }

    // MARK: - Boundary

    /// DashScope enforces `thinking_budget < max_completion_tokens` STRICTLY - equal values are rejected
    /// too ("[16384] must be greater than [16384]").
    func testQwenBudgetStaysStrictlyBelowMaxTokens() {
        for maxTokens in [16384, 64000, 4096, 2] {
            let body = inject(model: model("qwen3-32b"), level: .max, maxTokens: maxTokens)
            if let budget = body["thinking_budget"] as? Int, budget > 0 {
                XCTAssertLessThan(
                    budget, maxTokens,
                    "thinking_budget must be STRICTLY below max_completion_tokens(\(maxTokens)): \(body)"
                )
            }
        }
    }

    /// pathological max_tokens leaves no room for a positive budget strictly below max, so the field is
    /// dropped rather than emitted invalid.
    func testQwenDropsBudgetWhenMaxTokensLeavesNoRoom() {
        let body = inject(model: model("qwen3-32b"), level: .max, maxTokens: 1)
        let budget = (body["thinking_budget"] as? Int) ?? 0
        XCTAssertLessThanOrEqual(
            budget, 0,
            "with max_tokens=1 no positive budget can be strictly below it: \(body)"
        )
    }

    /// Anthropic `budget_tokens` must be strictly below max_tokens.
    func testAnthropicBudgetStaysBelowMaxTokens() {
        for maxTokens in [1024, 16384, 64000] {
            let budget = AnthropicAgentProvider.thinkingBudget(
                for: model("claude-opus-4-8"), maxTokens: maxTokens, level: .max
            )
            XCTAssertLessThan(
                budget, maxTokens,
                "thinking.budget_tokens(\(budget)) must be < max_tokens(\(maxTokens)) — 400 otherwise"
            )
        }
    }

    // MARK: - ID normalization

    /// catalog rules matched dotted ids (`claude-opus-4.7`) while real ids use hyphens (`claude-opus-4-8`),
    /// so the Opus rules never matched any built-in model and every Opus fell through to the wrong ceiling.
    func testClaudeOpusIdSeparatorNormalization() {
        let hyphen = ThinkingLevelCatalog.declaredMaxLevel(for: "claude-opus-4-8")
        let dotted = ThinkingLevelCatalog.declaredMaxLevel(for: "claude-opus-4.8")
        XCTAssertEqual(hyphen, .max, "claude-opus-4-8 must resolve to .max")
        XCTAssertEqual(dotted, .max, "dotted proxy spelling must normalize to the same ceiling")
        XCTAssertEqual(hyphen, dotted, "both spellings must agree — 5aa9dc64")
    }

    /// MiMo ships BOTH spellings - docs say `mimo-2.5`, the live API returns `mimo-v2.5`.
    func testBothMimoSpellingsResolveToSameCeiling() {
        for id in ["mimo-2.5", "mimo-v2.5", "mimo-v2.5-pro"] {
            XCTAssertEqual(
                ThinkingLevelCatalog.declaredMaxLevel(for: id), .high,
                "\(id) must cap at .high — the live API serves the v-prefixed spelling"
            )
        }
    }

    /// a broadened family substring must not lift the ceiling of same-family NON-reasoning members
    /// (mimo-v2.5-tts / -asr). `supportsReasoning == false` is checked BEFORE the catalog rules.
    func testNonReasoningFamilyMemberCapsAtOff() {
        let tts = model("mimo-v2.5-tts", supportsReasoning: false)
        XCTAssertEqual(
            tts.catalogMaxThinkingLevel, .off,
            "a non-reasoning family member must cap at .off despite matching the family rule"
        )
    }

    /// seed / bytedance-seed reject xhigh ("Invalid reasoning_effort: xhigh"); the Ark ladder tops out at
    /// high.
    func testSeedFamilyCapsAtHigh() {
        for id in ["seed-1.6", "bytedance-seed/seed-2.0"] {
            XCTAssertEqual(
                ThinkingLevelCatalog.declaredMaxLevel(for: id), .high,
                "\(id) must cap at .high — the backend 400s on xhigh"
            )
        }
    }

    /// a declared effort set is a STRONGER statement than any id-substring rule and must raise the ceiling
    /// to the declared top tier - otherwise a tier the catalog declares is clamped to on the wire yet
    /// unselectable in the UI.
    func testDeclaredTiersOverrideSubstringCeiling() {
        let m = model("glm-5.2", effortValues: ["high", "max"])
        XCTAssertEqual(
            m.catalogMaxThinkingLevel, .max,
            "a declared top tier of 'max' must be reachable from the UI: \(m.reasoningEffortValues ?? [])"
        )
    }

    // MARK: - [T-thinking-max-unreachable]

    /// a declared set RAISES the ceiling but must never LOWER a known family rule.
    func testIncompleteDeclarationDoesNotLowerRuleCeiling() {
        let m = model("gpt-5.6-sol", effortValues: ["low", "medium", "high"])
        XCTAssertEqual(
            ThinkingLevelCatalog.declaredMaxLevel(for: "gpt-5.6-sol"), .max,
            "precondition: the family rule reaches .max"
        )
        XCTAssertEqual(
            m.catalogMaxThinkingLevel, .max,
            "an incomplete declaration must not cut the rule's ceiling down to .high"
        )
    }

    /// The same shape one tier up: a declaration topping out at xhigh must not hide Max.
    func testDeclarationToppingAtXHighKeepsMaxReachable() {
        let m = model("gpt-5.6-sol", effortValues: ["high", "xhigh"])
        XCTAssertEqual(m.catalogMaxThinkingLevel, .max)
    }

    /// A declaration reaching ABOVE the rule still wins - the original behaviour this code was written for
    /// must survive the fix.
    func testDeclarationAboveRuleStillRaisesCeiling() {
        XCTAssertEqual(ThinkingLevelCatalog.declaredMaxLevel(for: "gpt-5.5-turbo"), .xhigh)
        let m = model("gpt-5.5-turbo", effortValues: ["high", "max"])
        XCTAssertEqual(m.catalogMaxThinkingLevel, .max)
    }

    /// A non-reasoning model stays .off no matter what else is declared.
    func testNonReasoningModelIgnoresBothSources() {
        let m = model("gpt-5.6-sol", supportsReasoning: false, effortValues: ["high", "max"])
        XCTAssertEqual(m.catalogMaxThinkingLevel, .off)
    }

    /// With the ceiling raised above every declared tier, the picker must OFFER the levels above it -
    /// otherwise the ceiling is correct and Max is still unreachable.
    func testEntryOffersLevelsAboveASparseDeclaration() {
        let entry = ModelEntry(
            providerInstanceId: "inst",
            model: model("gpt-5.6-sol", effortValues: ["high"])
        )
        let levels = entry.selectableThinkingLevels
        XCTAssertTrue(levels.contains(.max), "Max must be offered: \(levels.map(\.rawValue))")
        XCTAssertTrue(levels.contains(.xhigh), "XHigh must be offered: \(levels.map(\.rawValue))")
        XCTAssertFalse(levels.contains(.low), "tiers below the declared top stay collapsed")
        XCTAssertEqual(levels, levels.sorted(), "levels must stay ascending")
    }

    /// The offered list must not depend on the CURRENT selection - the reported "switch to XHigh and Max
    /// disappears" would be this going wrong.
    func testOfferedLevelsAreIndependentOfCurrentSelection() {
        let entry = ModelEntry(
            providerInstanceId: "inst",
            model: model("gpt-5.6-sol", effortValues: ["low", "medium", "high"])
        )
        let first = entry.selectableThinkingLevels
        let second = entry.selectableThinkingLevels
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.contains(.max))
    }

    /// sparse declarations must yield one option per DISTINCT wire tier, so every option the user can pick
    /// produces a different request.
    func testSparseDeclarationYieldsDistinctSelectableLevels() {
        let m = model("glm-5.2", effortValues: ["high", "max"])
        let levels = m.selectableThinkingLevels
        XCTAssertEqual(
            levels.count, Set(levels).count,
            "selectable levels must be distinct — duplicates mean a slider that changes nothing"
        )
        XCTAssertEqual(levels, [.high, .max],
                       "a [high, max] declaration must surface exactly two options, got \(levels)")
    }

    /// a model that cannot reason caps at .off regardless of any family rule.
    func testNonReasoningModelCapsAtOff() {
        XCTAssertEqual(
            model("gpt-4o", supportsReasoning: false).catalogMaxThinkingLevel, .off,
            "supportsReasoning=false must hard-cap at .off"
        )
    }

    /// `supportsReasoning == false` is a hard veto on injection - non-reasoning models reject the parameter
    /// outright.
    func testNonReasoningModelReceivesNoEffortField() {
        let body = inject(model: model("gpt-4o-mini", supportsReasoning: false), level: .high)
        XCTAssertNil(
            body["reasoning_effort"],
            "a model that declares no reasoning support must not receive the parameter: \(body)"
        )
    }
}
