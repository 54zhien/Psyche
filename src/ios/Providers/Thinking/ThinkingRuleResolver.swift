import Foundation

/// The context a resolution runs against - everything about the endpoint and the model that any rule is
/// allowed to look at.
struct ThinkingResolveContext {
    var modelId: String
    var supportsReasoning: Bool?
    var declaredEffortValues: [String]?
    /// [Psyche#163] The catalog affirmatively declares this model has NO effort tiers (reasons, but takes
    /// no `reasoning_effort`).
    var declaresNoEffortTiers: Bool = false

    /// True only when `declaredEffortValues` came from a catalog entry that describes this endpoint - i.e.
    /// the model's own provider matched a models.dev provider key.
    var effortDeclarationIsAuthoritative: Bool = false
    /// [Psyche#163] Endpoint is xAI's own API (api.x.ai), not a relay that merely serves grok-named models.
    var isXAI: Bool = false
    var level: ThinkingLevel
    var maxTokens: Int
    /// Vendor predicates, resolved by the caller from the provider's base URL.
    var isOpenRouter: Bool
    var usesUnifiedReasoningEffort: Bool
    var isMistral: Bool
    /// Endpoint is Alibaba DashScope itself, not a relay that merely serves qwen-named models.
    var isDashScope: Bool = false
    /// Endpoint is Cerebras (Psyche#361).
    var isCerebras: Bool = false
    /// The vendor's documented off tier, or nil to omit the field when thinking is off.
    var offEffort: String?

    /// User-authored rules for this provider instance, already in evaluation order.
    var userRules: [ThinkingRule] = []
}

/// What kind of evidence a gate decided on.
enum ThinkingEvidence: String {
    /// Model-id substring match (mimo/agnes, the deepseek/glm/kimi/minimax family list).
    case modelFamily
    /// models.dev, from an entry belonging to the model's OWN provider.
    case catalogAuthoritative
    /// models.dev declared tiers used WITHOUT regard to whose entry they came from - the plain membership
    /// test.
    case catalogHeuristic
    /// The endpoint's own identity - host match or an endpoint flag (xAI, unified gateway).
    case endpointIdentity
    /// The model's declared capability (`supportsReasoning`).
    case modelCapability
}

/// One gate that intervened during emission.
struct ThinkingGateEvent {
    /// Stable identifier, e.g. "strict-effort-enum".
    let id: String
    let evidence: ThinkingEvidence
    /// What the gate did, in the vocabulary of the design's `Verdict`.
    let verdict: String

    var logFragment: String { "\(id)/\(evidence.rawValue):\(verdict)" }
}

/// Why a particular wire shape was chosen.
struct ThinkingResolveTrace {
    var matchedRuleLabel: String
    var matchedRuleKind: ThinkingRule.Kind
    var formatSource: String
    var wireFormat: ThinkingWireFormat?
    var emittedKeys: [String]
    var clampedFrom: String?
    var clampedTo: String?
    /// Gates that actually intervened, in evaluation order.
    var gateEvents: [ThinkingGateEvent] = []

    /// One-line form for `AppLogger(category: "Thinking")`.
    var logLine: String {
        var parts = ["rule=\(matchedRuleLabel)", "kind=\(matchedRuleKind)", "src=\(formatSource)"]
        if let from = clampedFrom, let to = clampedTo, from != to {
            parts.append("clamp=\(from)->\(to)")
        }
        parts.append("keys=[\(emittedKeys.sorted().joined(separator: ","))]")
        if !gateEvents.isEmpty {
            parts.append("gates=[\(gateEvents.map(\.logFragment).joined(separator: " "))]")
        }
        return parts.joined(separator: " ")
    }
}

/// Process-wide cache of user-authored rules, keyed by provider instance id.
final class ThinkingRuleCache: @unchecked Sendable {
    static let shared = ThinkingRuleCache()

    private let lock = NSLock()
    private var byInstance: [String: [ThinkingRule]] = [:]

    func rules(for instanceId: String) -> [ThinkingRule] {
        lock.lock(); defer { lock.unlock() }
        return byInstance[instanceId] ?? []
    }

    func set(_ rules: [ThinkingRule], for instanceId: String) {
        lock.lock(); defer { lock.unlock() }
        if rules.isEmpty { byInstance.removeValue(forKey: instanceId) }
        else { byInstance[instanceId] = rules }
    }

    /// Replace the whole cache - used on app start once the DB has been read.
    func replaceAll(_ map: [String: [ThinkingRule]]) {
        lock.lock(); defer { lock.unlock() }
        byInstance = map.filter { !$0.value.isEmpty }
    }

    var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return byInstance.isEmpty
    }
}

/// Data-driven replacement for the thinking-parameter if-return chain.
enum ThinkingRuleResolver {

    // MARK: - Built-in registry

    /// The vendor rules, in priority order.
    static func builtInRules(for ctx: ThinkingResolveContext) -> [ThinkingRule] {
        var rules: [ThinkingRule] = []

        if ctx.isMistral {
            rules.append(ThinkingRule(
                kind: .officialVendor,
                scope: .allModels,
                wireFormat: .omitEverything,
                reasoningEcho: ReasoningEchoPolicy(fieldName: "reasoning_content", timing: .never),
                label: "mistral-official"
            ))
        }

        if ctx.isCerebras {
            rules.append(ThinkingRule(
                kind: .officialVendor,
                scope: .allModels,
                wireFormat: .reasoningEffort(offValue: ctx.offEffort),
                reasoningEcho: ReasoningEchoPolicy(fieldName: "reasoning_content", timing: .never),
                label: "cerebras-official"
            ))
        }

        if ctx.isOpenRouter {
            rules.append(ThinkingRule(
                kind: .officialVendor,
                scope: .allModels,
                wireFormat: .reasoningEffortNested(offValue: nil),
                label: "openrouter"
            ))
        }


        rules.append(ThinkingRule(
            kind: .officialVendor,
            scope: .modelPattern("o1*"),
            wireFormat: .reasoningEffort(offValue: ctx.offEffort),
            label: "openai-native"
        ))
        rules.append(ThinkingRule(kind: .officialVendor, scope: .modelPattern("o3*"),
                                  wireFormat: .reasoningEffort(offValue: ctx.offEffort), label: "openai-native"))
        rules.append(ThinkingRule(kind: .officialVendor, scope: .modelPattern("o4*"),
                                  wireFormat: .reasoningEffort(offValue: ctx.offEffort), label: "openai-native"))
        rules.append(ThinkingRule(kind: .officialVendor, scope: .modelPattern("gpt-5*"),
                                  wireFormat: .reasoningEffort(offValue: ctx.offEffort), label: "openai-native"))
        rules.append(ThinkingRule(kind: .officialVendor, scope: .modelPattern("gpt-4*"),
                                  wireFormat: .reasoningEffort(offValue: ctx.offEffort), label: "openai-native"))

        rules.append(ThinkingRule(
            kind: .officialVendor,
            scope: .modelPattern("*qwen*"),
            wireFormat: ctx.isDashScope ? .qwenDual : .qwenRootOnly,
            label: ctx.isDashScope ? "qwen-dashscope" : "qwen-root-only"
        ))

        if ctx.usesUnifiedReasoningEffort {
            rules.append(ThinkingRule(
                kind: .officialVendor,
                scope: .allModels,
                wireFormat: .reasoningEffort(offValue: ctx.offEffort),
                label: "unified-gateway(ark|azure|venice)"
            ))
        }

        rules.append(ThinkingRule(
            kind: .officialVendor,
            scope: .modelPattern("*deepseek-v4*"),
            wireFormat: .deepSeekSibling,
            reasoningEcho: ReasoningEchoPolicy(fieldName: "reasoning_content", timing: .afterToolUseOnly),
            label: "deepseek-v4-official"
        ))
        rules.append(ThinkingRule(
            kind: .officialVendor,
            scope: .modelPattern("deepseek-flash*"),
            wireFormat: .deepSeekSibling,
            reasoningEcho: ReasoningEchoPolicy(fieldName: "reasoning_content", timing: .afterToolUseOnly),
            label: "deepseek-flash-official"
        ))

        rules.append(ThinkingRule(
            kind: .providerTypeDefault,
            scope: .allModels,
            wireFormat: .reasoningEffort(offValue: ctx.offEffort),
            label: "openai-compatible-default"
        ))

        return rules
    }

    // MARK: - Resolution

    /// Resolve and apply the thinking parameters for one request.
    static func apply(to body: inout [String: Any], ctx: ThinkingResolveContext) -> ThinkingResolveTrace {
        let before = Set(body.keys)

        let rules = ctx.userRules + builtInRules(for: ctx)
        guard let winner = rules.first(where: { $0.scope.matches(ctx.modelId) }) else {
            return ThinkingResolveTrace(
                matchedRuleLabel: "none", matchedRuleKind: .providerTypeDefault,
                formatSource: "no-match", wireFormat: nil, emittedKeys: [],
                clampedFrom: nil, clampedTo: nil
            )
        }

        var formatSource = "rule"
        var format = winner.wireFormat
        if format == nil {
            format = .reasoningEffort(offValue: ctx.offEffort)
            formatSource = "providerTypeDefault"
        }

        var clampedFrom: String?
        var clampedTo: String?
        var gateEvents: [ThinkingGateEvent] = []

        if let format {
            let clamp = emit(format: format, ctx: ctx, into: &body, gateEvents: &gateEvents)
            clampedFrom = clamp.from
            clampedTo = clamp.to
        }

        let emitted = Array(Set(body.keys).subtracting(before))
        return ThinkingResolveTrace(
            matchedRuleLabel: winner.label,
            matchedRuleKind: winner.kind,
            formatSource: formatSource,
            wireFormat: format,
            emittedKeys: emitted,
            clampedFrom: clampedFrom,
            clampedTo: clampedTo,
            gateEvents: gateEvents
        )
    }

    // MARK: - Emission

    /// Write the fields for one wire format.
    private static func emit(
        format: ThinkingWireFormat,
        ctx: ThinkingResolveContext,
        into body: inout [String: Any],
        gateEvents: inout [ThinkingGateEvent]
    ) -> (from: String?, to: String?) {

        let lid = ctx.modelId.lowercased()
        let strictEffortEnum = lid.contains("mimo") || lid.contains("agnes")
        let declaredTiers = ctx.declaredEffortValues.map { Set($0.map { $0.lowercased() }) }
        let offTierNotDeclared: Bool = {
            guard ctx.effortDeclarationIsAuthoritative else { return false }
            guard let tiers = declaredTiers, !tiers.isEmpty else { return false }
            return tiers.isDisjoint(with: ["none", "off", "minimal", "disabled"])
        }()
        let offEffort = (strictEffortEnum || offTierNotDeclared) ? nil : ctx.offEffort

        if ctx.offEffort != nil, !ctx.level.isEnabled {
            if strictEffortEnum {
                gateEvents.append(ThinkingGateEvent(
                    id: "strict-effort-enum", evidence: .modelFamily, verdict: "suppressOffTier"))
            }
            if offTierNotDeclared {
                gateEvents.append(ThinkingGateEvent(
                    id: "off-tier-not-declared", evidence: .catalogAuthoritative,
                    verdict: "suppressOffTier"))
            }
        }

        switch format {
        case .omitEverything:
            return (nil, nil)

        case .reasoningEffortNested:
            guard ctx.level.isEnabled else { return (nil, nil) }
            let effort = OpenAIAgentProvider.wireEffort(for: ctx.level)
            body["reasoning"] = ["effort": effort]
            return (effort, effort)

        case .reasoningEffort:
            let isOpenAINative = lid.hasPrefix("o1") || lid.hasPrefix("o3") || lid.hasPrefix("o4")
                || lid.hasPrefix("gpt-5") || lid.hasPrefix("gpt-4")
            if isOpenAINative {
                if let effort = OpenAIAgentProvider.reasoningEffort(for: modelShim(ctx), level: ctx.level) {
                    body["reasoning_effort"] = effort
                    return (effort, effort)
                } else if !ctx.level.isEnabled, let offEffort, ctx.supportsReasoning ?? false {
                    body["reasoning_effort"] = offEffort
                    return (offEffort, offEffort)
                }
                return (nil, nil)
            }

            let declaresEffort = !(ctx.declaredEffortValues?.isEmpty ?? true)
            if !ctx.usesUnifiedReasoningEffort, !declaresEffort,
               ["deepseek", "glm", "kimi", "minimax"].contains(where: { lid.contains($0) }) {
                gateEvents.append(ThinkingGateEvent(
                    id: "self-reasoning-family", evidence: .modelFamily, verdict: "emitNothing"))
                return (nil, nil)
            }
            if ctx.isXAI, !ctx.usesUnifiedReasoningEffort,
               ctx.declaresNoEffortTiers, !declaresEffort {
                gateEvents.append(ThinkingGateEvent(
                    id: "xai-no-effort-tiers", evidence: .endpointIdentity, verdict: "emitNothing"))
                return (nil, nil)
            }
            guard ctx.supportsReasoning != false else {
                gateEvents.append(ThinkingGateEvent(
                    id: "non-reasoning-model", evidence: .modelCapability, verdict: "emitNothing"))
                return (nil, nil)
            }
            if !ctx.level.isEnabled {
                if let offEffort, ctx.declaredEffortValues?.contains(offEffort) ?? true {
                    body["reasoning_effort"] = offEffort
                    return (offEffort, offEffort)
                }
                if ctx.offEffort != nil, offEffort != nil {
                    gateEvents.append(ThinkingGateEvent(
                        id: "off-tier-not-in-declared-set", evidence: .catalogHeuristic,
                        verdict: "suppressOffTier"))
                }
                return (nil, nil)
            }
            let requested = OpenAIAgentProvider.wireEffort(for: ctx.level)
            let clamped = OpenAIAgentProvider.clampEffort(requested, to: ctx.declaredEffortValues)
            body["reasoning_effort"] = clamped
            return (requested, clamped)

        case .deepSeekSibling:
            if ctx.level.isEnabled {
                let requested = OpenAIAgentProvider.wireEffort(for: ctx.level)
                let clamped = OpenAIAgentProvider.clampEffort(requested, to: ctx.declaredEffortValues)
                body["thinking"] = ["type": "enabled"]
                body["reasoning_effort"] = clamped
                return (requested, clamped)
            }
            body["thinking"] = ["type": "disabled"]
            return (nil, nil)

        case .qwenDual:
            let enabled = ctx.level.isEnabled
            let budget = Self.qwenThinkingBudget(for: ctx)
            body["enable_thinking"] = enabled
            if budget > 0 { body["thinking_budget"] = budget }
            body["extra_body"] = [
                "enable_thinking": enabled,
                "thinking_budget": budget > 0 ? budget : NSNull(),
            ] as [String: Any]
            return (nil, nil)

        case .qwenRootOnly:
            body["enable_thinking"] = ctx.level.isEnabled
            return (nil, nil)

        case .booleanToggle(let path):
            setValue(true, at: path, in: &body, when: ctx.level.isEnabled, otherwiseWrite: false)
            return (nil, nil)

        case .extraBodyToggle(let path):
            setValue(true, at: path, in: &body, when: ctx.level.isEnabled, otherwiseWrite: false)
            return (nil, nil)

        case .customPath(let path, let values, let offValue):
            if ctx.level.isEnabled {
                guard let v = values[ctx.level] ?? values[.high] else { return (nil, nil) }
                setValue(v, at: path, in: &body, when: true, otherwiseWrite: nil)
                return (v, v)
            }
            guard let off = offValue else { return (nil, nil) }
            setValue(off, at: path, in: &body, when: true, otherwiseWrite: nil)
            return (off, off)

        case .anthropicThinking, .geminiBudget, .geminiThinkingLevel:
            assertionFailure("ThinkingWireFormat \(format) is not emitted on the OpenAI path in Phase 1")
            return (nil, nil)
        }
    }

    // MARK: - Gemini / Anthropic (Phase 2 §1)

    /// The `generationConfig.thinkingConfig` dictionary for a Gemini request.
    static func geminiThinkingConfig(modelId: String, level: ThinkingLevel) -> [String: Any] {
        let id = modelId.lowercased()

        let noThinkingSuffixes = ["-tts", "-image", "-embedding", "-vision"]
        if noThinkingSuffixes.contains(where: { id.hasSuffix($0) || id.contains("\($0)-") }) {
            return [:]
        }

        if level.isEnabled {
            if id.contains("gemini-3") {
                let geminiLevel: String = switch level {
                case .off: "minimal"
                case .low: "low"
                case .medium: "medium"
                case .high, .xhigh, .max, .ultra: "high"
                }
                return ["thinkingLevel": geminiLevel, "includeThoughts": true]
            }
            if id.contains("2.5-pro") {
                let budget: Int = switch level {
                case .off: 128
                case .low: 2048
                case .medium: 8192
                case .high: 16384
                case .xhigh, .max, .ultra: 32768
                }
                return ["thinkingBudget": budget, "includeThoughts": true]
            }
            if id.contains("2.5-flash") && !id.contains("lite") {
                let budget: Int = switch level {
                case .off: 0
                case .low: 1024
                case .medium: 4096
                case .high: 8192
                case .xhigh, .max, .ultra: 16384
                }
                return ["thinkingBudget": budget, "includeThoughts": true]
            }
            let budget: Int = switch level {
            case .off: 128
            case .low: 1024
            case .medium: 4096
            case .high: 8192
            case .xhigh, .max, .ultra: 16384
            }
            return ["thinkingBudget": budget, "includeThoughts": true]
        }

        if id.contains("gemini-3") {
            let flashAcceptsMinimal = id.contains("flash")
                && (Self.geminiDottedMinorVersion(of: id).map { $0 < 7 } ?? true)
            return flashAcceptsMinimal ? ["thinkingLevel": "minimal"] : ["thinkingLevel": "low"]
        }
        if id.contains("2.5-pro") { return ["thinkingBudget": 128] }
        if id.contains("2.5-flash-lite") { return [:] }
        return ["thinkingBudget": 0]
    }

    /// The `<minor>` of the FIRST `gemini-<major>.<minor>` occurrence in a lowercased model id, or nil when
    /// the id carries no dotted version (e.g. "gemini-3-flash-preview").
    private static func geminiDottedMinorVersion(of id: String) -> Int? {
        guard let range = id.range(of: #"gemini-\d+\.\d+"#, options: .regularExpression),
              let dot = id[range].lastIndex(of: ".") else { return nil }
        return Int(id[id.index(after: dot)..<range.upperBound])
    }

    /// The abstract thinking shape for an Anthropic request, as a small dictionary the caller translates
    /// into RequestBodyPatcher calls.
    static func anthropicThinkingShape(
        modelId: String,
        supportsReasoning: Bool?,
        level: ThinkingLevel,
        maxTokens: Int
    ) -> [String: Any] {
        let adaptive = AnthropicProvider.modelUsesAdaptiveThinking(modelId)
        if level.isEnabled, supportsReasoning ?? false {
            if adaptive {
                return ["effort": AnthropicAgentProvider.thinkingEffort(for: level)]
            }
            let budget = AnthropicAgentProvider.thinkingBudget(
                for: LLMModel(id: modelId, displayName: modelId, provider: "resolver",
                              supportsReasoning: supportsReasoning),
                maxTokens: maxTokens, level: level
            )
            return budget > 0 ? ["budget_tokens": budget] : [:]
        }
        return AnthropicProvider.offThinking(for: modelId) == .omit
            ? [:]
            : ["disabled": true]
    }

    /// The Qwen thinking budget for this level, already clamped against `maxTokens`.
    private static func qwenThinkingBudget(for ctx: ThinkingResolveContext) -> Int {
        var budget: Int = switch ctx.level {
        case .off: 0
        case .low: 4096
        case .medium: 16384
        case .high: 32768
        case .xhigh, .max, .ultra: 65536
        }
        guard budget > 0, ctx.maxTokens > 0 else { return budget }
        if ctx.maxTokens < 2 { return 0 }
        let margin = max(2048, ctx.maxTokens / 8)
        let ceiling = max(1, min(ctx.maxTokens - margin, ctx.maxTokens - 1))
        if budget >= ceiling { budget = ceiling }
        return budget
    }

    /// Write `value` at a dotted `path` inside `body`, creating intermediate objects.
    private static func setValue(
        _ value: Any,
        at path: String,
        in body: inout [String: Any],
        when condition: Bool,
        otherwiseWrite fallback: Any?
    ) {
        let toWrite: Any? = condition ? value : fallback
        guard let toWrite else { return }
        let parts = path.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return }
        body = Self.inserting(toWrite, parts: parts, into: body)
    }

    private static func inserting(_ value: Any, parts: [String], into dict: [String: Any]) -> [String: Any] {
        var out = dict
        guard let head = parts.first else { return out }
        if parts.count == 1 {
            out[head] = value
            return out
        }
        let child = out[head] as? [String: Any] ?? [:]
        out[head] = Self.inserting(value, parts: Array(parts.dropFirst()), into: child)
        return out
    }

    /// `reasoningEffort(for:level:)` takes an LLMModel; the resolver works on a context.
    private static func modelShim(_ ctx: ThinkingResolveContext) -> LLMModel {
        LLMModel(
            id: ctx.modelId,
            displayName: ctx.modelId,
            provider: "resolver",
            supportsReasoning: ctx.supportsReasoning,
            reasoningEffortValues: ctx.declaredEffortValues
        )
    }

    /// The built-in rules as the UI should DISPLAY them.
    @MainActor
    static func builtInRulesForDisplay(instanceId: String) -> [ThinkingRule] {
        let store = ProviderConfigStore.shared
        guard let instance = store.instance(for: instanceId) else { return [] }
        let base = instance.effectiveCustomBaseURL?.lowercased() ?? ""
        let ctx = ThinkingResolveContext(
            modelId: "", supportsReasoning: true, declaredEffortValues: nil,
            level: .high, maxTokens: 8192,
            isOpenRouter: base.contains("openrouter.ai"),
            usesUnifiedReasoningEffort: base.contains("volces") || base.contains("ark.")
                || base.contains("api.venice.ai"),
            isMistral: base.contains("mistral.ai"),
            isDashScope: base.contains("dashscope"),
            isCerebras: base.contains("cerebras.ai"),
            offEffort: nil, userRules: []
        )
        let all = builtInRules(for: ctx)
        let modelIds = store.entries(for: instanceId).map(\.baseModel.id)

        return all.filter { rule in
            switch rule.scope {
            case .allModels:
                return true
            case .modelPattern:
                return modelIds.isEmpty || modelIds.contains { rule.scope.matches($0) }
            }
        }
    }

}
