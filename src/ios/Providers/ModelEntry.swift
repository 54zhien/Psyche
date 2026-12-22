import Foundation

/// User-editable overrides layered on top of a model's API-reported metadata.
struct ModelOverrides: Codable, Hashable, Sendable {
    var displayName: String?
    var maxOutputTokens: Int?
    /// User-set modality override.
    var modalityOverride: ModelModality?
    /// User-set context-window override in tokens.
    var contextWindow: Int?
    /// User-set thinking/reasoning capability flag.
    var supportsReasoning: Bool?
    var maxThinkingLevel: ThinkingLevel?

    // MARK: - [T-model-custom-params] User-set request parameters

    /// Sampling temperature. nil = leave the provider's default alone.
    var temperature: Double?

    /// Nucleus-sampling cutoff. nil = leave the provider's default alone.
    var topP: Double?

    /// Extra HTTP headers for this model's requests. nil (not `[:]`) means unset, so an empty dictionary
    /// the user deliberately created is not silently the same as never having configured one.
    var customHeaders: [String: String]?

    /// Free-form body parameters passed through to the provider.
    var extraBodyParams: [String: String]?

    init(displayName: String? = nil,
         maxOutputTokens: Int? = nil,
         modalityOverride: ModelModality? = nil,
         contextWindow: Int? = nil,
         supportsReasoning: Bool? = nil,
         maxThinkingLevel: ThinkingLevel? = nil,
         temperature: Double? = nil,
         topP: Double? = nil,
         customHeaders: [String: String]? = nil,
         extraBodyParams: [String: String]? = nil) {
        self.displayName = displayName
        self.maxOutputTokens = maxOutputTokens
        self.modalityOverride = modalityOverride
        self.contextWindow = contextWindow
        self.supportsReasoning = supportsReasoning
        self.maxThinkingLevel = maxThinkingLevel
        self.temperature = temperature
        self.topP = topP
        self.customHeaders = customHeaders
        self.extraBodyParams = extraBodyParams
    }

    /// True when the user has not set any override.
    var isEmpty: Bool {
        displayName == nil
            && maxOutputTokens == nil
            && modalityOverride == nil
            && contextWindow == nil
            && supportsReasoning == nil
            && maxThinkingLevel == nil
            && temperature == nil
            && topP == nil
            && customHeaders == nil
            && extraBodyParams == nil
    }

    private enum CodingKeys: String, CodingKey {
        case displayName, maxOutputTokens, modalityOverride, contextWindow, supportsReasoning, maxThinkingLevel
        case temperature, topP, customHeaders, extraBodyParams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        self.maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        self.modalityOverride = try container.decodeIfPresent(ModelModality.self, forKey: .modalityOverride)
        self.contextWindow = try container.decodeIfPresent(Int.self, forKey: .contextWindow)
        self.supportsReasoning = try container.decodeIfPresent(Bool.self, forKey: .supportsReasoning)
        if let raw = try container.decodeIfPresent(String.self, forKey: .maxThinkingLevel) {
            self.maxThinkingLevel = ThinkingLevel.decoded(raw)
        } else {
            self.maxThinkingLevel = nil
        }
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature)
        self.topP = try container.decodeIfPresent(Double.self, forKey: .topP)
        self.customHeaders = try container.decodeIfPresent([String: String].self, forKey: .customHeaders)
        self.extraBodyParams = try container.decodeIfPresent([String: String].self, forKey: .extraBodyParams)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(displayName, forKey: .displayName)
        try container.encodeIfPresent(maxOutputTokens, forKey: .maxOutputTokens)
        try container.encodeIfPresent(modalityOverride, forKey: .modalityOverride)
        try container.encodeIfPresent(contextWindow, forKey: .contextWindow)
        try container.encodeIfPresent(supportsReasoning, forKey: .supportsReasoning)
        try container.encodeIfPresent(maxThinkingLevel?.rawValue, forKey: .maxThinkingLevel)
        try container.encodeIfPresent(temperature, forKey: .temperature)
        try container.encodeIfPresent(topP, forKey: .topP)
        try container.encodeIfPresent(customHeaders, forKey: .customHeaders)
        try container.encodeIfPresent(extraBodyParams, forKey: .extraBodyParams)
    }
}

/// A model available through a specific provider instance.
struct ModelEntry: Identifiable, Codable, Hashable {
    /// Per-device random uuid.
    let uuid: String
    /// Stable cross-device identity = "{providerInstanceId}/{baseModel.id}".
    var id: String { compositeKey }
    var compositeKey: String { "\(providerInstanceId)/\(baseModel.id)" }
    /// The pre-composite-key legacy composite (":" separator).
    var legacyColonCompositeKey: String { "\(providerInstanceId):\(baseModel.id)" }
    let providerInstanceId: String
    /// API-reported model metadata.
    let baseModel: LLMModel
    /// User-editable overrides.
    var overrides: ModelOverrides
    var isCustom: Bool
    var isHidden: Bool
    /// Timestamp of the last user modification to `overrides`, `isHidden`, or `isCustom`.
    var userModifiedAt: Date?

    /// When the provider's `/v1/models` first stopped listing this model, or nil while the provider is
    /// still reporting it.
    var absentSince: Date?

    /// True while the provider is not currently listing this model.
    var isUnavailableFromProvider: Bool { absentSince != nil }

    /// True if this entry carries any user intent that should propagate via iCloud sync.
    var isUserModified: Bool {
        isCustom || isHidden || !overrides.isEmpty
    }

    /// Effective model as seen by the rest of the app: `baseModel` with `overrides` applied.
    var model: LLMModel {
        guard !overrides.isEmpty else { return baseModel }
        var rebuilt = LLMModel(
            id: baseModel.id,
            displayName: overrides.displayName ?? baseModel.displayName,
            provider: baseModel.provider,
            modalityOverride: overrides.modalityOverride ?? baseModel.modalityOverride,
            contextWindow: overrides.contextWindow ?? baseModel.contextWindow,
            maxOutputTokens: overrides.maxOutputTokens ?? baseModel.maxOutputTokens,
            supportsReasoning: overrides.supportsReasoning ?? baseModel.supportsReasoning,
            interleavedReasoningField: baseModel.interleavedReasoningField
        )
        // Not an init parameter, so the rebuild would drop it and a renamed or
        // re-moded OpenRouter entry would fall back to the audio-bit rule.
        // [T-openrouter-voice-catalog]
        rebuilt.voiceRole = baseModel.voiceRole
        rebuilt.limitsReportedByEndpoint = baseModel.limitsReportedByEndpoint
        return rebuilt
    }

    init(
        uuid: String = UUID().uuidString,
        providerInstanceId: String,
        model: LLMModel,
        overrides: ModelOverrides = ModelOverrides(),
        isCustom: Bool = false,
        isHidden: Bool = false,
        userModifiedAt: Date? = nil,
        absentSince: Date? = nil
    ) {
        self.uuid = uuid
        self.providerInstanceId = providerInstanceId
        self.baseModel = model
        self.overrides = overrides
        self.isCustom = isCustom
        self.isHidden = isHidden
        self.userModifiedAt = userModifiedAt
        self.absentSince = absentSince
    }

    private enum CodingKeys: String, CodingKey {
        case uuid, providerInstanceId, model, overrides, isCustom, isHidden, userModifiedAt
        case absentSince
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.uuid = try container.decodeIfPresent(String.self, forKey: .uuid) ?? UUID().uuidString
        self.providerInstanceId = try container.decode(String.self, forKey: .providerInstanceId)
        self.baseModel = try container.decode(LLMModel.self, forKey: .model)
        self.overrides = try container.decodeIfPresent(ModelOverrides.self, forKey: .overrides) ?? ModelOverrides()
        self.isCustom = try container.decode(Bool.self, forKey: .isCustom)
        self.isHidden = try container.decode(Bool.self, forKey: .isHidden)
        self.userModifiedAt = try container.decodeIfPresent(Date.self, forKey: .userModifiedAt)
        self.absentSince = try container.decodeIfPresent(Date.self, forKey: .absentSince)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(uuid, forKey: .uuid)
        try container.encode(providerInstanceId, forKey: .providerInstanceId)
        try container.encode(baseModel, forKey: .model)
        if !overrides.isEmpty {
            try container.encode(overrides, forKey: .overrides)
        }
        try container.encode(isCustom, forKey: .isCustom)
        try container.encode(isHidden, forKey: .isHidden)
        try container.encodeIfPresent(userModifiedAt, forKey: .userModifiedAt)
        try container.encodeIfPresent(absentSince, forKey: .absentSince)
    }

    static func == (lhs: ModelEntry, rhs: ModelEntry) -> Bool {
        lhs.uuid == rhs.uuid &&
        lhs.providerInstanceId == rhs.providerInstanceId &&
        lhs.baseModel == rhs.baseModel &&
        lhs.overrides == rhs.overrides &&
        lhs.isCustom == rhs.isCustom &&
        lhs.isHidden == rhs.isHidden &&
        lhs.userModifiedAt == rhs.userModifiedAt &&
        lhs.absentSince == rhs.absentSince
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(uuid)
        hasher.combine(providerInstanceId)
        hasher.combine(baseModel)
        hasher.combine(overrides)
        hasher.combine(isCustom)
        hasher.combine(isHidden)
        hasher.combine(userModifiedAt)
        hasher.combine(absentSince)
    }
}

extension ModelEntry {
    var effectiveMaxThinkingLevel: ThinkingLevel {
        overrides.maxThinkingLevel ?? model.catalogMaxThinkingLevel
    }

    /// The thinking levels to OFFER for this entry, in ascending order and never including `.off`.
    var selectableThinkingLevels: [ThinkingLevel] {
        let ceiling = effectiveMaxThinkingLevel
        guard ceiling != .off else { return [] }
        let declared = model.selectableThinkingLevels
        guard !declared.isEmpty else {
            return ThinkingLevel.allCases.filter { $0 != .off && $0 <= ceiling }
        }
        let capped = declared.filter { $0 <= ceiling }
        if let declaredTop = declared.last, ceiling > declaredTop {
            let above = ThinkingLevel.allCases.filter { $0 != .off && $0 > declaredTop && $0 <= ceiling }
            return capped + above
        }
        return capped.isEmpty ? [declared[0]] : capped
    }
}
