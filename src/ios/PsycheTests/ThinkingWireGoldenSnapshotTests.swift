import XCTest
@testable import Psyche

/// GOLDEN SNAPSHOT of `OpenAIAgentProvider.injectThinkingParams`.
final class ThinkingWireGoldenSnapshotTests: XCTestCase {

    // MARK: - Canonical rendering

    /// Deterministic textual form of a request body: keys sorted at every level, so the output depends only
    /// on content, never on Dictionary iteration order.
    private func canonical(_ value: Any) -> String {
        switch value {
        case let dict as [String: Any]:
            let inner = dict.keys.sorted().map { "\($0):\(canonical(dict[$0]!))" }.joined(separator: ",")
            return "{\(inner)}"
        case let array as [Any]:
            return "[\(array.map { canonical($0) }.joined(separator: ","))]"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return "\(n)"
        case let s as String:
            return "\"\(s)\""
        case is NSNull:
            return "null"
        default:
            return "\(value)"
        }
    }

    /// `authoritative` mirrors `LLMModel.effortDeclarationIsAuthoritative`, which is a post-init property
    /// rather than an init parameter - hence the two-step build.
    private func model(
        _ id: String,
        supportsReasoning: Bool? = true,
        effortValues: [String]? = nil,
        declaresNoEffortTiers: Bool? = nil,
        authoritative: Bool? = nil
    ) -> LLMModel {
        var m = LLMModel(
            id: id,
            displayName: id,
            provider: "Golden",
            supportsReasoning: supportsReasoning,
            reasoningEffortValues: effortValues,
            declaresNoEffortTiers: declaresNoEffortTiers
        )
        m.effortDeclarationIsAuthoritative = authoritative
        return m
    }

    private func emit(
        model m: LLMModel,
        level: ThinkingLevel,
        isOpenRouter: Bool,
        maxTokens: Int,
        offEffort: String?,
        unified: Bool,
        isXAI: Bool = false
    ) -> String {
        var body: [String: Any] = [:]
        OpenAIAgentProvider.injectThinkingParams(
            into: &body,
            model: m,
            level: level,
            isOpenRouter: isOpenRouter,
            maxTokens: maxTokens,
            offEffort: offEffort,
            unifiedReasoningEffort: unified,
            isXAI: isXAI
        )
        return canonical(body)
    }

    // MARK: - Matrix definition

    /// One representative model per branch of the injectThinkingParams if-return chain, including the
    /// branches the named regression suite does not cover.
    private struct Case {
        let label: String
        let model: LLMModel
        let isOpenRouter: Bool
        let unified: Bool
        let offEffort: String?
        let maxTokens: Int
        var isXAI: Bool = false
    }

    private func matrix() -> [Case] {
        [
            Case(label: "openai-gpt5", model: model("gpt-5.3", effortValues: ["none", "low", "medium", "high", "xhigh"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "openai-o3", model: model("o3-mini"),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "openai-gpt4o-nonreasoning", model: model("gpt-4o", supportsReasoning: false),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "openrouter", model: model("anthropic/claude-sonnet-4-6", effortValues: ["low", "medium", "high"]),
                 isOpenRouter: true, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "qwen", model: model("qwen3-32b"),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 16384),
            Case(label: "qwen-tiny-max", model: model("qwen3-32b"),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 1),
            Case(label: "deepseek-v4", model: model("deepseek-v4-pro", effortValues: ["high", "max"]),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "deepseek-v4-unified", model: model("deepseek-v4-pro", effortValues: ["high", "max"]),
                 isOpenRouter: false, unified: true, offEffort: "minimal", maxTokens: 8192),
            Case(label: "glm-declared", model: model("glm-5.2", effortValues: ["high", "max"]),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "glm-undeclared", model: model("glm-4.5-air", supportsReasoning: nil),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "mimo", model: model("mimo-v2.5"),
                 isOpenRouter: false, unified: false, offEffort: "minimal", maxTokens: 8192),
            Case(label: "agnes", model: model("agnes-1"),
                 isOpenRouter: false, unified: false, offEffort: "minimal", maxTokens: 8192),
            Case(label: "seed", model: model("seed-1.6"),
                 isOpenRouter: false, unified: false, offEffort: "minimal", maxTokens: 8192),
            Case(label: "generic-unknown", model: model("some-relay-model"),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "sparse-high-max", model: model("vendor-x", effortValues: ["high", "max"]),
                 isOpenRouter: false, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "xai-grok-no-effort-tiers",
                 model: model("grok-build-0.1", declaresNoEffortTiers: true),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192,
                 isXAI: true),
            Case(label: "relay-no-effort-tiers-not-xai",
                 model: model("grok-build-0.1", declaresNoEffortTiers: true),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "xai-catalog-silent",
                 model: model("grok-build-0.1"),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192,
                 isXAI: true),
            Case(label: "xai-no-effort-tiers-on-unified",
                 model: model("grok-build-0.1", declaresNoEffortTiers: true),
                 isOpenRouter: false, unified: true, offEffort: "minimal", maxTokens: 8192,
                 isXAI: true),

            Case(label: "qwen-on-unified", model: model("qwen3-32b"),
                 isOpenRouter: false, unified: true, offEffort: "minimal", maxTokens: 8192),
            Case(label: "gpt5-on-unified", model: model("gpt-5.3", effortValues: ["low", "high"]),
                 isOpenRouter: false, unified: true, offEffort: "minimal", maxTokens: 8192),
            Case(label: "mimo-on-unified", model: model("mimo-v2.5"),
                 isOpenRouter: false, unified: true, offEffort: "minimal", maxTokens: 8192),
            Case(label: "qwen-on-openrouter", model: model("qwen3-32b"),
                 isOpenRouter: true, unified: false, offEffort: nil, maxTokens: 8192),
            Case(label: "deepseek-v4-on-openrouter", model: model("deepseek-v4-pro", effortValues: ["high", "max"]),
                 isOpenRouter: true, unified: false, offEffort: nil, maxTokens: 8192),

            Case(label: "minimax-on-tiers-only",
                 model: model("minimax-m3", effortValues: ["low", "medium", "high"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "glm-declares-off-tier",
                 model: model("glm-5.2", effortValues: ["none", "minimal", "low", "medium", "high"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "kimi-declares-off-tier",
                 model: model("moonshotai/Kimi-K3", effortValues: ["none", "low", "high", "max"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "minimax-declares-off-tier",
                 model: model("minimax-m2.5", effortValues: ["none", "minimal", "low", "medium", "high"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "vendorx-on-tiers-only",
                 model: model("vendor-x-reasoner", effortValues: ["low", "high"]),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),

            Case(label: "authoritative-on-tiers-only-offvalue-declared",
                 model: model("minimax-m3", effortValues: ["low", "medium", "high"],
                              authoritative: true),
                 isOpenRouter: false, unified: false, offEffort: "low", maxTokens: 8192),
            Case(label: "nonauthoritative-on-tiers-only-offvalue-declared",
                 model: model("minimax-m3", effortValues: ["low", "medium", "high"],
                              authoritative: false),
                 isOpenRouter: false, unified: false, offEffort: "low", maxTokens: 8192),
            Case(label: "authoritative-declares-off-tier",
                 model: model("glm-5.2", effortValues: ["none", "minimal", "low", "high"],
                              authoritative: true),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
            Case(label: "authoritative-no-declared-tiers",
                 model: model("relay-unknown-model", authoritative: true),
                 isOpenRouter: false, unified: false, offEffort: "none", maxTokens: 8192),
        ]
    }

    private let levels: [ThinkingLevel] = [.off, .low, .medium, .high, .xhigh, .max, .ultra]

    // MARK: - The snapshot

    /// Full matrix rendered as one stable, human-readable block.
    func testGoldenSnapshotOfEveryBranch() {
        var lines: [String] = []
        for c in matrix() {
            for level in levels {
                let out = emit(
                    model: c.model, level: level, isOpenRouter: c.isOpenRouter,
                    maxTokens: c.maxTokens, offEffort: c.offEffort, unified: c.unified,
                    isXAI: c.isXAI
                )
                lines.append("\(c.label)/\(level.rawValue) -> \(out)")
            }
        }
        let actual = lines.joined(separator: "\n")

        XCTAssertEqual(
            actual, Self.expectedSnapshot,
            """
            THINKING WIRE FORMAT CHANGED.

            This is the byte-for-byte oracle for the Thinking Rules refactor. If you are
            mid-refactor and see this fail, the new rule engine emits a different request
            than the old if-return chain for at least one (model, level) pair.

            Do not "fix" this by pasting the new output in. Diff the two blocks, identify
            which branch moved, and either restore parity or justify the change explicitly.
            """
        )
    }

    /// Generated from the PRE-refactor implementation.
    static let expectedSnapshot = #"""
openai-gpt5/off -> {reasoning_effort:"none"}
openai-gpt5/low -> {reasoning_effort:"low"}
openai-gpt5/medium -> {reasoning_effort:"medium"}
openai-gpt5/high -> {reasoning_effort:"high"}
openai-gpt5/xhigh -> {reasoning_effort:"xhigh"}
openai-gpt5/max -> {reasoning_effort:"max"}
openai-gpt5/ultra -> {reasoning_effort:"max"}
openai-o3/off -> {reasoning_effort:"none"}
openai-o3/low -> {reasoning_effort:"low"}
openai-o3/medium -> {reasoning_effort:"medium"}
openai-o3/high -> {reasoning_effort:"high"}
openai-o3/xhigh -> {reasoning_effort:"xhigh"}
openai-o3/max -> {reasoning_effort:"max"}
openai-o3/ultra -> {reasoning_effort:"max"}
openai-gpt4o-nonreasoning/off -> {}
openai-gpt4o-nonreasoning/low -> {}
openai-gpt4o-nonreasoning/medium -> {}
openai-gpt4o-nonreasoning/high -> {}
openai-gpt4o-nonreasoning/xhigh -> {}
openai-gpt4o-nonreasoning/max -> {}
openai-gpt4o-nonreasoning/ultra -> {}
openrouter/off -> {}
openrouter/low -> {reasoning:{effort:"low"}}
openrouter/medium -> {reasoning:{effort:"medium"}}
openrouter/high -> {reasoning:{effort:"high"}}
openrouter/xhigh -> {reasoning:{effort:"xhigh"}}
openrouter/max -> {reasoning:{effort:"max"}}
openrouter/ultra -> {reasoning:{effort:"max"}}
qwen/off -> {enable_thinking:false,extra_body:{enable_thinking:false,thinking_budget:null}}
qwen/low -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:4096},thinking_budget:4096}
qwen/medium -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:14336},thinking_budget:14336}
qwen/high -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:14336},thinking_budget:14336}
qwen/xhigh -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:14336},thinking_budget:14336}
qwen/max -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:14336},thinking_budget:14336}
qwen/ultra -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:14336},thinking_budget:14336}
qwen-tiny-max/off -> {enable_thinking:false,extra_body:{enable_thinking:false,thinking_budget:null}}
qwen-tiny-max/low -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
qwen-tiny-max/medium -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
qwen-tiny-max/high -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
qwen-tiny-max/xhigh -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
qwen-tiny-max/max -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
qwen-tiny-max/ultra -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:null}}
deepseek-v4/off -> {thinking:{type:"disabled"}}
deepseek-v4/low -> {reasoning_effort:"high",thinking:{type:"enabled"}}
deepseek-v4/medium -> {reasoning_effort:"high",thinking:{type:"enabled"}}
deepseek-v4/high -> {reasoning_effort:"high",thinking:{type:"enabled"}}
deepseek-v4/xhigh -> {reasoning_effort:"high",thinking:{type:"enabled"}}
deepseek-v4/max -> {reasoning_effort:"max",thinking:{type:"enabled"}}
deepseek-v4/ultra -> {reasoning_effort:"max",thinking:{type:"enabled"}}
deepseek-v4-unified/off -> {}
deepseek-v4-unified/low -> {reasoning_effort:"high"}
deepseek-v4-unified/medium -> {reasoning_effort:"high"}
deepseek-v4-unified/high -> {reasoning_effort:"high"}
deepseek-v4-unified/xhigh -> {reasoning_effort:"high"}
deepseek-v4-unified/max -> {reasoning_effort:"max"}
deepseek-v4-unified/ultra -> {reasoning_effort:"max"}
glm-declared/off -> {}
glm-declared/low -> {reasoning_effort:"high"}
glm-declared/medium -> {reasoning_effort:"high"}
glm-declared/high -> {reasoning_effort:"high"}
glm-declared/xhigh -> {reasoning_effort:"high"}
glm-declared/max -> {reasoning_effort:"max"}
glm-declared/ultra -> {reasoning_effort:"max"}
glm-undeclared/off -> {}
glm-undeclared/low -> {}
glm-undeclared/medium -> {}
glm-undeclared/high -> {}
glm-undeclared/xhigh -> {}
glm-undeclared/max -> {}
glm-undeclared/ultra -> {}
mimo/off -> {}
mimo/low -> {reasoning_effort:"low"}
mimo/medium -> {reasoning_effort:"medium"}
mimo/high -> {reasoning_effort:"high"}
mimo/xhigh -> {reasoning_effort:"xhigh"}
mimo/max -> {reasoning_effort:"max"}
mimo/ultra -> {reasoning_effort:"max"}
agnes/off -> {}
agnes/low -> {reasoning_effort:"low"}
agnes/medium -> {reasoning_effort:"medium"}
agnes/high -> {reasoning_effort:"high"}
agnes/xhigh -> {reasoning_effort:"xhigh"}
agnes/max -> {reasoning_effort:"max"}
agnes/ultra -> {reasoning_effort:"max"}
seed/off -> {reasoning_effort:"minimal"}
seed/low -> {reasoning_effort:"low"}
seed/medium -> {reasoning_effort:"medium"}
seed/high -> {reasoning_effort:"high"}
seed/xhigh -> {reasoning_effort:"xhigh"}
seed/max -> {reasoning_effort:"max"}
seed/ultra -> {reasoning_effort:"max"}
generic-unknown/off -> {}
generic-unknown/low -> {reasoning_effort:"low"}
generic-unknown/medium -> {reasoning_effort:"medium"}
generic-unknown/high -> {reasoning_effort:"high"}
generic-unknown/xhigh -> {reasoning_effort:"xhigh"}
generic-unknown/max -> {reasoning_effort:"max"}
generic-unknown/ultra -> {reasoning_effort:"max"}
sparse-high-max/off -> {}
sparse-high-max/low -> {reasoning_effort:"high"}
sparse-high-max/medium -> {reasoning_effort:"high"}
sparse-high-max/high -> {reasoning_effort:"high"}
sparse-high-max/xhigh -> {reasoning_effort:"high"}
sparse-high-max/max -> {reasoning_effort:"max"}
sparse-high-max/ultra -> {reasoning_effort:"max"}
xai-grok-no-effort-tiers/off -> {}
xai-grok-no-effort-tiers/low -> {}
xai-grok-no-effort-tiers/medium -> {}
xai-grok-no-effort-tiers/high -> {}
xai-grok-no-effort-tiers/xhigh -> {}
xai-grok-no-effort-tiers/max -> {}
xai-grok-no-effort-tiers/ultra -> {}
relay-no-effort-tiers-not-xai/off -> {reasoning_effort:"none"}
relay-no-effort-tiers-not-xai/low -> {reasoning_effort:"low"}
relay-no-effort-tiers-not-xai/medium -> {reasoning_effort:"medium"}
relay-no-effort-tiers-not-xai/high -> {reasoning_effort:"high"}
relay-no-effort-tiers-not-xai/xhigh -> {reasoning_effort:"xhigh"}
relay-no-effort-tiers-not-xai/max -> {reasoning_effort:"max"}
relay-no-effort-tiers-not-xai/ultra -> {reasoning_effort:"max"}
xai-catalog-silent/off -> {reasoning_effort:"none"}
xai-catalog-silent/low -> {reasoning_effort:"low"}
xai-catalog-silent/medium -> {reasoning_effort:"medium"}
xai-catalog-silent/high -> {reasoning_effort:"high"}
xai-catalog-silent/xhigh -> {reasoning_effort:"xhigh"}
xai-catalog-silent/max -> {reasoning_effort:"max"}
xai-catalog-silent/ultra -> {reasoning_effort:"max"}
xai-no-effort-tiers-on-unified/off -> {reasoning_effort:"minimal"}
xai-no-effort-tiers-on-unified/low -> {reasoning_effort:"low"}
xai-no-effort-tiers-on-unified/medium -> {reasoning_effort:"medium"}
xai-no-effort-tiers-on-unified/high -> {reasoning_effort:"high"}
xai-no-effort-tiers-on-unified/xhigh -> {reasoning_effort:"xhigh"}
xai-no-effort-tiers-on-unified/max -> {reasoning_effort:"max"}
xai-no-effort-tiers-on-unified/ultra -> {reasoning_effort:"max"}
qwen-on-unified/off -> {enable_thinking:false,extra_body:{enable_thinking:false,thinking_budget:null}}
qwen-on-unified/low -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:4096},thinking_budget:4096}
qwen-on-unified/medium -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:6144},thinking_budget:6144}
qwen-on-unified/high -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:6144},thinking_budget:6144}
qwen-on-unified/xhigh -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:6144},thinking_budget:6144}
qwen-on-unified/max -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:6144},thinking_budget:6144}
qwen-on-unified/ultra -> {enable_thinking:true,extra_body:{enable_thinking:true,thinking_budget:6144},thinking_budget:6144}
gpt5-on-unified/off -> {reasoning_effort:"minimal"}
gpt5-on-unified/low -> {reasoning_effort:"low"}
gpt5-on-unified/medium -> {reasoning_effort:"medium"}
gpt5-on-unified/high -> {reasoning_effort:"high"}
gpt5-on-unified/xhigh -> {reasoning_effort:"xhigh"}
gpt5-on-unified/max -> {reasoning_effort:"max"}
gpt5-on-unified/ultra -> {reasoning_effort:"max"}
mimo-on-unified/off -> {}
mimo-on-unified/low -> {reasoning_effort:"low"}
mimo-on-unified/medium -> {reasoning_effort:"medium"}
mimo-on-unified/high -> {reasoning_effort:"high"}
mimo-on-unified/xhigh -> {reasoning_effort:"xhigh"}
mimo-on-unified/max -> {reasoning_effort:"max"}
mimo-on-unified/ultra -> {reasoning_effort:"max"}
qwen-on-openrouter/off -> {}
qwen-on-openrouter/low -> {reasoning:{effort:"low"}}
qwen-on-openrouter/medium -> {reasoning:{effort:"medium"}}
qwen-on-openrouter/high -> {reasoning:{effort:"high"}}
qwen-on-openrouter/xhigh -> {reasoning:{effort:"xhigh"}}
qwen-on-openrouter/max -> {reasoning:{effort:"max"}}
qwen-on-openrouter/ultra -> {reasoning:{effort:"max"}}
deepseek-v4-on-openrouter/off -> {}
deepseek-v4-on-openrouter/low -> {reasoning:{effort:"low"}}
deepseek-v4-on-openrouter/medium -> {reasoning:{effort:"medium"}}
deepseek-v4-on-openrouter/high -> {reasoning:{effort:"high"}}
deepseek-v4-on-openrouter/xhigh -> {reasoning:{effort:"xhigh"}}
deepseek-v4-on-openrouter/max -> {reasoning:{effort:"max"}}
deepseek-v4-on-openrouter/ultra -> {reasoning:{effort:"max"}}
minimax-on-tiers-only/off -> {}
minimax-on-tiers-only/low -> {reasoning_effort:"low"}
minimax-on-tiers-only/medium -> {reasoning_effort:"medium"}
minimax-on-tiers-only/high -> {reasoning_effort:"high"}
minimax-on-tiers-only/xhigh -> {reasoning_effort:"high"}
minimax-on-tiers-only/max -> {reasoning_effort:"high"}
minimax-on-tiers-only/ultra -> {reasoning_effort:"high"}
glm-declares-off-tier/off -> {reasoning_effort:"none"}
glm-declares-off-tier/low -> {reasoning_effort:"low"}
glm-declares-off-tier/medium -> {reasoning_effort:"medium"}
glm-declares-off-tier/high -> {reasoning_effort:"high"}
glm-declares-off-tier/xhigh -> {reasoning_effort:"high"}
glm-declares-off-tier/max -> {reasoning_effort:"high"}
glm-declares-off-tier/ultra -> {reasoning_effort:"high"}
kimi-declares-off-tier/off -> {reasoning_effort:"none"}
kimi-declares-off-tier/low -> {reasoning_effort:"low"}
kimi-declares-off-tier/medium -> {reasoning_effort:"low"}
kimi-declares-off-tier/high -> {reasoning_effort:"high"}
kimi-declares-off-tier/xhigh -> {reasoning_effort:"high"}
kimi-declares-off-tier/max -> {reasoning_effort:"max"}
kimi-declares-off-tier/ultra -> {reasoning_effort:"max"}
minimax-declares-off-tier/off -> {reasoning_effort:"none"}
minimax-declares-off-tier/low -> {reasoning_effort:"low"}
minimax-declares-off-tier/medium -> {reasoning_effort:"medium"}
minimax-declares-off-tier/high -> {reasoning_effort:"high"}
minimax-declares-off-tier/xhigh -> {reasoning_effort:"high"}
minimax-declares-off-tier/max -> {reasoning_effort:"high"}
minimax-declares-off-tier/ultra -> {reasoning_effort:"high"}
vendorx-on-tiers-only/off -> {}
vendorx-on-tiers-only/low -> {reasoning_effort:"low"}
vendorx-on-tiers-only/medium -> {reasoning_effort:"low"}
vendorx-on-tiers-only/high -> {reasoning_effort:"high"}
vendorx-on-tiers-only/xhigh -> {reasoning_effort:"high"}
vendorx-on-tiers-only/max -> {reasoning_effort:"high"}
vendorx-on-tiers-only/ultra -> {reasoning_effort:"high"}
authoritative-on-tiers-only-offvalue-declared/off -> {}
authoritative-on-tiers-only-offvalue-declared/low -> {reasoning_effort:"low"}
authoritative-on-tiers-only-offvalue-declared/medium -> {reasoning_effort:"medium"}
authoritative-on-tiers-only-offvalue-declared/high -> {reasoning_effort:"high"}
authoritative-on-tiers-only-offvalue-declared/xhigh -> {reasoning_effort:"high"}
authoritative-on-tiers-only-offvalue-declared/max -> {reasoning_effort:"high"}
authoritative-on-tiers-only-offvalue-declared/ultra -> {reasoning_effort:"high"}
nonauthoritative-on-tiers-only-offvalue-declared/off -> {reasoning_effort:"low"}
nonauthoritative-on-tiers-only-offvalue-declared/low -> {reasoning_effort:"low"}
nonauthoritative-on-tiers-only-offvalue-declared/medium -> {reasoning_effort:"medium"}
nonauthoritative-on-tiers-only-offvalue-declared/high -> {reasoning_effort:"high"}
nonauthoritative-on-tiers-only-offvalue-declared/xhigh -> {reasoning_effort:"high"}
nonauthoritative-on-tiers-only-offvalue-declared/max -> {reasoning_effort:"high"}
nonauthoritative-on-tiers-only-offvalue-declared/ultra -> {reasoning_effort:"high"}
authoritative-declares-off-tier/off -> {reasoning_effort:"none"}
authoritative-declares-off-tier/low -> {reasoning_effort:"low"}
authoritative-declares-off-tier/medium -> {reasoning_effort:"low"}
authoritative-declares-off-tier/high -> {reasoning_effort:"high"}
authoritative-declares-off-tier/xhigh -> {reasoning_effort:"high"}
authoritative-declares-off-tier/max -> {reasoning_effort:"high"}
authoritative-declares-off-tier/ultra -> {reasoning_effort:"high"}
authoritative-no-declared-tiers/off -> {reasoning_effort:"none"}
authoritative-no-declared-tiers/low -> {reasoning_effort:"low"}
authoritative-no-declared-tiers/medium -> {reasoning_effort:"medium"}
authoritative-no-declared-tiers/high -> {reasoning_effort:"high"}
authoritative-no-declared-tiers/xhigh -> {reasoning_effort:"xhigh"}
authoritative-no-declared-tiers/max -> {reasoning_effort:"max"}
authoritative-no-declared-tiers/ultra -> {reasoning_effort:"max"}
"""#

    // MARK: - Liveness of the authoritative guard

    /// Asserts the authoritative guard is REACHABLE, as a claim in its own right rather than as a line
    /// buried in the golden block.
    func testAuthoritativeFlagIsLoadBearingForOffTier() {
        let tiers = ["low", "medium", "high"]

        let authoritative = emit(
            model: model("minimax-m3", effortValues: tiers, authoritative: true),
            level: .off, isOpenRouter: false, maxTokens: 8192,
            offEffort: "low", unified: false
        )
        let heuristic = emit(
            model: model("minimax-m3", effortValues: tiers, authoritative: false),
            level: .off, isOpenRouter: false, maxTokens: 8192,
            offEffort: "low", unified: false
        )

        XCTAssertNotEqual(
            authoritative, heuristic,
            """
            The authoritative off-tier guard is no longer reachable.

            Same model, same declared tiers, same off value — only
            `effortDeclarationIsAuthoritative` differs, so these two MUST differ. That they
            agree means the guard added by 621b0f27 no longer fires, and a catalog entry
            describing THIS endpoint can no longer withhold an off tier the vendor never
            documented (the MiniMax M3 vision 400).

            Do not delete this test to make the suite green. Either restore the guard, or
            establish that the older membership check at ThinkingRuleResolver.swift:468 now
            subsumes it — and if so, remove the guard deliberately and say so.
            """
        )

        XCTAssertEqual(authoritative, "{}",
                       "An authoritative catalog that declares no off tier must suppress it.")
        XCTAssertEqual(heuristic, #"{reasoning_effort:"low"}"#,
                       "A non-authoritative guess must never override the user's explicit off.")
    }

    /// Utility: prints the current matrix so the expectation above can be seeded.
    func testPrintCurrentSnapshot() {
        var lines: [String] = []
        for c in matrix() {
            for level in levels {
                let out = emit(
                    model: c.model, level: level, isOpenRouter: c.isOpenRouter,
                    maxTokens: c.maxTokens, offEffort: c.offEffort, unified: c.unified,
                    isXAI: c.isXAI
                )
                lines.append("\(c.label)/\(level.rawValue) -> \(out)")
            }
        }
        print("===GOLDEN-SNAPSHOT-BEGIN===")
        print(lines.joined(separator: "\n"))
        print("===GOLDEN-SNAPSHOT-END===")
    }
}
