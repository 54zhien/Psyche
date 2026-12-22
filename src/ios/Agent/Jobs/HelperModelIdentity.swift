import Foundation

struct HelperModelIdentity: Equatable, Codable {
    /// Legacy: only ever set on payloads written before sub agents replaced the tier mechanism.
    var tierRequested: String?
    var tierUsed: String?
    /// "pinned" / "inherited".
    var modelOrigin: String?
    var resolvedEntryId: String?
    var resolvedProviderLabel: String?
    var resolvedProviderType: String?
    var resolvedModelId: String?
    var resolvedModelName: String?
    var effectiveEntryId: String?
    var effectiveProviderLabel: String?
    var effectiveProviderType: String?
    var effectiveModelId: String?
    var effectiveModelName: String?
    var responseModel: String?
    /// "response" | "request" | nil (not confirmed yet / never reported).
    var effectiveSource: String?
    /// True when the sub agent PINNED a model group that could not be routed, so the run fell back to
    /// inheriting the parent's model.
    var modelGroupUnavailable: Bool = false
    /// Name of the Model Group the strategy chose (a pinned group, or the user's Default / Sub group). nil
    /// when the child simply inherited the conversation's model, which names no group.
    var modelGroupName: String?

    init(tierRequested: String? = nil, tierUsed: String? = nil, modelOrigin: String? = nil) {
        self.tierRequested = tierRequested
        self.tierUsed = tierUsed
        self.modelOrigin = modelOrigin
    }

    // MARK: - Derived views

    /// "Anthropic (53) · Claude Sonnet 5" - provider instance label + model display name; falls back to
    /// whichever half is known.
    var resolvedLabel: String? {
        Self.joinLabel(provider: resolvedProviderLabel, model: resolvedModelName ?? resolvedModelId)
    }

    /// The effective model as ONE id-like string: the API-reported name when the response carried one, else
    /// the request-side model id, else nil.
    var effectiveModel: String? {
        if let r = responseModel, !r.isEmpty { return r }
        if let m = effectiveModelId, !m.isEmpty { return m }
        return nil
    }

    /// Provider label + display name of the effective entry (request side) - what a Provider fallback shows
    /// in the detail card.
    var effectiveLabel: String? {
        Self.joinLabel(provider: effectiveProviderLabel, model: effectiveModelName ?? effectiveModelId)
    }

    /// True when the tier the run used differs from the one requested.
    var tierDegraded: Bool {
        guard let r = tierRequested, let u = tierUsed else { return false }
        return r != u
    }

    /// True when the run served turns on a different configured entry than the resolver picked (group
    /// fallback / provider fallback).
    var entryFellBack: Bool {
        guard let r = resolvedEntryId, let e = effectiveEntryId else { return false }
        return r != e
    }

    /// True when a confirmed effective model is, after normalisation, the same model the resolver picked -
    /// the "no surprise" case the compact surfaces collapse into one name.
    var effectiveMatchesResolved: Bool {
        guard let e = effectiveModel, let r = resolvedModelId else { return false }
        return Self.normalizedModelId(e) == Self.normalizedModelId(r)
    }

    var hasEffective: Bool { effectiveModel != nil }

    // MARK: - Merging live facts

    /// Fold in what the child's send loop recorded for its latest turn.
    mutating func merge(_ live: EffectiveModelRecord?) {
        guard let live else { return }
        if let eid = live.entryId, !eid.isEmpty {
            effectiveEntryId = eid
            effectiveProviderLabel = live.providerLabel
            effectiveProviderType = live.providerType
            effectiveModelId = live.modelId
            effectiveModelName = live.modelName
        }
        if let rm = live.responseModel, !rm.isEmpty {
            responseModel = rm
        }
        if responseModel != nil { effectiveSource = "response" }
        else if effectiveModelId != nil { effectiveSource = "request" }
    }

    // MARK: - JSON payload (tool_result / agent_status / debug)

    static let payloadKeys: [String] = [
        "tier_requested", "tier_used", "model_origin",
        "model_resolved", "model_resolved_entry_id", "model_resolved_provider", "model_resolved_provider_type",
        "model_resolved_id", "model_resolved_name",
        "model_effective", "model_effective_entry_id", "model_effective_provider", "model_effective_provider_type",
        "model_effective_id", "model_effective_name", "model_effective_source", "model_response",
        "model_group_unavailable",
    ]

    /// Snake_case keys, nil fields omitted. `model_resolved` / `model_effective` are the one-line human
    /// forms the model reads; the `_id` / `_entry_id` keys are what the UI re-derives fallback and equality
    /// from.
    func payload() -> [String: Any] {
        var d: [String: Any] = [:]
        func put(_ k: String, _ v: String?) { if let v, !v.isEmpty { d[k] = v } }
        put("tier_requested", tierRequested)
        put("tier_used", tierUsed)
        put("model_origin", modelOrigin)
        put("model_resolved", resolvedLabel)
        put("model_resolved_entry_id", resolvedEntryId)
        put("model_resolved_provider", resolvedProviderLabel)
        put("model_resolved_provider_type", resolvedProviderType)
        put("model_resolved_id", resolvedModelId)
        put("model_resolved_name", resolvedModelName)
        put("model_effective", effectiveModel)
        put("model_effective_entry_id", effectiveEntryId)
        put("model_effective_provider", effectiveProviderLabel)
        put("model_effective_provider_type", effectiveProviderType)
        put("model_effective_id", effectiveModelId)
        put("model_effective_name", effectiveModelName)
        put("model_effective_source", effectiveSource)
        put("model_response", responseModel)
        if modelGroupUnavailable { d["model_group_unavailable"] = true }
        put("model_group_name", modelGroupName)
        return d
    }

    /// nil when the payload carries none of the `model_*` identity keys (a pre-identity build's result, a
    /// rejection) - the tier keys alone are not an identity, every older payload has `tier_used`.
    init?(payload obj: [String: Any]) {
        func s(_ k: String) -> String? { (obj[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard Self.payloadKeys.contains(where: { $0.hasPrefix("model_") && obj[$0] != nil }) else { return nil }
        tierRequested = s("tier_requested")
        tierUsed = s("tier_used")
        modelOrigin = s("model_origin")
        modelGroupName = s("model_group_name")
        if let b = obj["model_group_unavailable"] as? Bool {
            modelGroupUnavailable = b
        } else if let n = obj["model_group_unavailable"] as? NSNumber {
            modelGroupUnavailable = n.boolValue
        } else {
            modelGroupUnavailable = (s("model_group_unavailable")?.lowercased() == "true")
        }
        resolvedEntryId = s("model_resolved_entry_id")
        resolvedProviderLabel = s("model_resolved_provider")
        resolvedProviderType = s("model_resolved_provider_type")
        resolvedModelId = s("model_resolved_id")
        resolvedModelName = s("model_resolved_name")
        if resolvedModelName == nil, resolvedProviderLabel == nil, let line = s("model_resolved") {
            resolvedModelName = line
        }
        effectiveEntryId = s("model_effective_entry_id")
        effectiveProviderLabel = s("model_effective_provider")
        effectiveProviderType = s("model_effective_provider_type")
        effectiveModelId = s("model_effective_id")
        effectiveModelName = s("model_effective_name")
        responseModel = s("model_response")
        effectiveSource = s("model_effective_source")
        if effectiveModelId == nil, responseModel == nil, let line = s("model_effective") {
            effectiveModelId = line
            if effectiveSource == nil { effectiveSource = "request" }
        }
    }

    // MARK: - Compact text (inline block / thumbnail / nav bar)

    /// The short model text for one-line surfaces.
    func compactLine(maxModel: Int = 18) -> String? {
        let resolvedShort = Self.shortName(resolvedModelName ?? resolvedModelId ?? "", max: maxModel)
        guard let eff = effectiveModel else {
            return resolvedShort.isEmpty ? nil : resolvedShort
        }
        if resolvedShort.isEmpty { return Self.shortName(eff, max: maxModel) }
        if effectiveMatchesResolved { return resolvedShort + " ✓" }
        return resolvedShort + " → " + Self.shortName(eff, max: maxModel)
    }

    /// The tightest form for the 100×65 thumbnail: the effective model when confirmed, otherwise the
    /// resolved display name.
    func thumbnailLine(max: Int = 22) -> String? {
        if let eff = effectiveModel {
            if effectiveMatchesResolved, let name = resolvedModelName { return Self.shortName(name, max: max) }
            return Self.shortName(eff, max: max)
        }
        if let name = resolvedModelName ?? resolvedModelId { return Self.shortName(name, max: max) }
        return nil
    }

    // MARK: - Normalisation

    /// Lower-case, alphanumerics only, trailing 8-digit date snapshot dropped - so "claude-sonnet-5" and
    /// "Claude-Sonnet-5-20260101" compare equal while "gpt-5" and "gpt-5-mini" do not.
    static func normalizedModelId(_ s: String) -> String {
        var t = s.lowercased()
        if let slash = t.lastIndex(of: "/") { t = String(t[t.index(after: slash)...]) }
        if t.count > 9, t.suffix(8).allSatisfy(\.isNumber), t.dropLast(8).last == "-" {
            t = String(t.dropLast(9))
        }
        return t.filter { $0.isLetter || $0.isNumber }
    }

    /// "Which model was this sub agent told to use" in the user's terms - the first of the card's two model
    /// lines.
    var strategyLabel: String? {
        guard let origin = modelOrigin else { return nil }
        let named: (String) -> String = { base in
            guard let g = self.modelGroupName, !g.isEmpty else { return base }
            return "\(base) · \(g)"
        }
        switch origin {
        case "pinned":
            return named(AppLocalized("Pinned group"))
        case "inherited":
            return AppLocalized("Auto · same as this conversation")
        case "default_group":
            return named(AppLocalized("Auto · default group"))
        case "sub_group":
            return named(AppLocalized("Auto · light group"))
        default:
            return origin
        }
    }

    /// The concrete model this sub agent actually ran on, as "Gemini 3.8 Flash (Google Gemini API)" - model
    /// first, because that is what the user is looking.
    var actualModelLabel: String? {
        let name = effectiveModelName ?? resolvedModelName ?? effectiveModelId ?? resolvedModelId
        guard let name, !name.isEmpty else { return nil }
        let provider = effectiveProviderLabel ?? resolvedProviderLabel
        guard let provider, !provider.isEmpty else { return name }
        return "\(name)（\(provider)）"
    }

    static func shortName(_ s: String, max: Int) -> String {
        guard s.count > max, max >= 5 else { return s }
        let head = max / 2
        let tail = max - head - 1
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }

    private static func joinLabel(provider: String?, model: String?) -> String? {
        switch (provider?.isEmpty == false ? provider : nil, model?.isEmpty == false ? model : nil) {
        case (let p?, let m?): return "\(p) · \(m)"
        case (nil, let m?): return m
        case (let p?, nil): return p
        default: return nil
        }
    }
}

/// What one served turn of an agent loop ran on - recorded by the send loop on the vm
/// (`lastEffectiveModel`) so the parent's HelperRunner / registry can read it without reaching into the
/// loop.
struct EffectiveModelRecord: Equatable {
    var entryId: String?
    var providerLabel: String?
    var providerType: String?
    var modelId: String?
    var modelName: String?
    var responseModel: String?
}

// MARK: - Construction from live config

extension HelperModelIdentity {
    /// The identity a child starts with: tiers from the request / resolver, the resolved entry's provider
    /// label + display name.
    @MainActor
    static func make(resolution: HelperModelResolution,
                     store: ProviderConfigStore? = nil) -> HelperModelIdentity {
        let store = store ?? .shared
        var id = HelperModelIdentity(modelOrigin: resolution.origin.rawValue)
        id.modelGroupUnavailable = resolution.modelGroupUnavailable
        if case .group(let gid, _) = resolution.source {
            id.modelGroupName = store.group(for: gid)?.name
        }
        let entry = resolution.entry
        id.resolvedEntryId = entry.id
        id.resolvedModelId = entry.model.id
        id.resolvedModelName = entry.model.displayName
        if let inst = store.instance(for: entry.providerInstanceId) {
            id.resolvedProviderLabel = inst.label
            id.resolvedProviderType = inst.providerType.rawValue
        } else {
            id.resolvedProviderType = entry.model.provider
        }
        return id
    }
}

extension EffectiveModelRecord {
    /// Request-side facts for the entry the send loop is serving a turn on.
    @MainActor
    static func make(entryId: String, store: ProviderConfigStore? = nil) -> EffectiveModelRecord? {
        let store = store ?? .shared
        guard let entry = store.entry(for: entryId) else { return nil }
        var rec = EffectiveModelRecord()
        rec.entryId = entry.id
        rec.modelId = entry.model.id
        rec.modelName = entry.model.displayName
        if let inst = store.instance(for: entry.providerInstanceId) {
            rec.providerLabel = inst.label
            rec.providerType = inst.providerType.rawValue
        } else {
            rec.providerType = entry.model.provider
        }
        return rec
    }
}

// MARK: - Recording on the vm

extension AIChatViewModel {
    /// The send loop is about to serve (or has just served) a turn on `entryId` - after group fallback
    /// moved it, this is the backup entry.
    func noteEffectiveEntry(_ entryId: String?) {
        guard let entryId, !entryId.isEmpty else { return }
        if lastEffectiveModel?.entryId == entryId { return }
        guard var rec = EffectiveModelRecord.make(entryId: entryId) else { return }
        rec.responseModel = nil
        lastEffectiveModel = rec
        logger.info("[ModelIdentity] effective entry=\(entryId) model=\(rec.modelId ?? "?") provider=\(rec.providerLabel ?? "?") sid=\(sessionId?.prefix(8) ?? "nil")")
    }

    /// The API named the model serving the current turn.
    func noteResponseModel(_ reported: String) {
        let trimmed = reported.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var rec = lastEffectiveModel ?? EffectiveModelRecord()
        guard rec.responseModel != trimmed else { return }
        rec.responseModel = trimmed
        lastEffectiveModel = rec
        logger.info("[ModelIdentity] response model=\(trimmed) entry=\(rec.entryId ?? "?") sid=\(sessionId?.prefix(8) ?? "nil")")
    }
}

// MARK: - Recovery after a restart (transcript page without a live job)

extension HelperModelIdentity {
    /// Rebuild the identity for a child session when no AgentJob is alive (the registry is in-memory).
    @MainActor
    static func recover(childSessionId: String) async -> HelperModelIdentity? {
        if let job = AgentJobRegistry.shared.list().first(where: { $0.runSessionId == childSessionId }),
           let id = job.modelIdentity {
            return id
        }
        guard let session = await ChatStore.shared.getSession(childSessionId) else { return nil }
        if let parent = session.parentSessionId {
            let raws = await ChatStore.shared.loadMessages(sessionId: parent)
            let toolUseId = session.parentToolUseId ?? ""
            for raw in raws where raw.role == .user {
                for part in raw.parts {
                    switch part {
                    case .toolResult(let tr) where !toolUseId.isEmpty && tr.toolUseId == toolUseId:
                        if let obj = AIChatViewModel.parseDelegateResult(tr.output),
                           let id = HelperModelIdentity(payload: obj) { return id }
                    case .text(let t) where AgentCallback.isCallbackText(t):
                        if let cb = AgentCallback.parse(t), cb.childSessionId == childSessionId,
                           let id = cb.modelIdentity { return id }
                    default:
                        continue
                    }
                }
            }
        }
        let rows = await ChatStore.shared.loadMessages(sessionId: childSessionId)
        guard let last = rows.last(where: { $0.role == .assistant && $0.modelId != nil }) else { return nil }
        var id = HelperModelIdentity()
        id.effectiveModelId = last.modelId
        id.effectiveModelName = last.modelDisplayName
        id.effectiveProviderType = last.providerType
        if let iid = last.providerInstanceId, let inst = ProviderConfigStore.shared.instance(for: iid) {
            id.effectiveProviderLabel = inst.label
        }
        id.effectiveSource = "request"
        return id
    }
}

private let logger = AppLogger(category: "HelperModelIdentity")
