import Foundation


enum SpeedTier: String, CaseIterable, Equatable {
    case standard
    case fast
    case ultrafast

    /// `service_tier` for a Responses-API request; nil = omit the field.
    var wireValue: String? {
        switch self {
        case .standard: return nil
        case .fast: return "priority"
        case .ultrafast: return "ultrafast"
        }
    }
}

enum SpeedTierSettings {
    /// New String key holding the tier (`SpeedTier.rawValue`).
    static let tierDefaultsKey = "codexSpeedTier"
    /// The pre-tier Bool ("Enable Fast Mode").
    static let legacyFastModeKey = "codexFastModeEnabled"

    // BEGIN storedTier
    /// The user's chosen tier, independent of any model.
    static func storedTier(in defaults: UserDefaults = .standard) -> SpeedTier {
        if let raw = defaults.string(forKey: tierDefaultsKey), let tier = SpeedTier(rawValue: raw) {
            return tier
        }
        return defaults.bool(forKey: legacyFastModeKey) ? .fast : .standard
    }

    /// Writes the tier AND the legacy Bool (on for Fast and Ultrafast), so any reader of the old key -
    /// including an older build after a downgrade - still sees "fast mode on" whenever a faster tier is
    /// chosen.
    static func setTier(_ tier: SpeedTier, in defaults: UserDefaults = .standard) {
        defaults.set(tier.rawValue, forKey: tierDefaultsKey)
        defaults.set(tier != .standard, forKey: legacyFastModeKey)
    }
    // END storedTier

    // BEGIN supportsUltrafast
    /// Models offered Ultrafast by the fallback WHITELIST, matched as a lowercased id prefix.
    static let ultrafastModelPrefixes = ["gpt-6-astra"]

    /// Lowercased ids whose Codex catalogue entry declares an "ultrafast" tier, written by every successful
    /// discovery (replacing the previous list, so a withdrawn declaration disappears).
    static let catalogUltrafastKey = "codexCatalogUltrafastModels"

    static func supportsUltrafast(modelId: String, in defaults: UserDefaults = .standard) -> Bool {
        let lid = modelId.lowercased()
        if (defaults.stringArray(forKey: catalogUltrafastKey) ?? []).contains(lid) { return true }
        return ultrafastModelPrefixes.contains { lid.hasPrefix($0) }
    }

    /// Does one catalogue entry declare Ultrafast?
    static func catalogDeclaresUltrafast(_ item: [String: Any]) -> Bool {
        let tierIds = ((item["service_tiers"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        let speedTiers = (item["additional_speed_tiers"] as? [String]) ?? []
        return (tierIds + speedTiers).contains { $0.lowercased() == "ultrafast" }
    }

    static func recordCatalogUltrafast(modelIds: [String], in defaults: UserDefaults = .standard) {
        defaults.set(modelIds.map { $0.lowercased() }, forKey: catalogUltrafastKey)
    }
    // END supportsUltrafast

    // BEGIN requestTiers
    /// The tier a Responses-API request for `modelId` actually uses.
    static func effectiveTier(_ stored: SpeedTier, modelId: String,
                              in defaults: UserDefaults = .standard) -> SpeedTier {
        if stored == .ultrafast, !supportsUltrafast(modelId: modelId, in: defaults) { return .fast }
        return stored
    }

    /// `service_tier` for the Responses path (Codex OAuth and Responses relays), gated on a gpt-family id
    /// exactly as Fast Mode was.
    static func responsesServiceTier(stored: SpeedTier, modelId: String,
                                     in defaults: UserDefaults = .standard) -> String? {
        guard modelId.lowercased().contains("gpt") else { return nil }
        return effectiveTier(stored, modelId: modelId, in: defaults).wireValue
    }

    /// A log line for a request where Ultrafast was chosen but is not what the model / account supports, or
    /// nil when there is nothing to report (another tier chosen, or Ultrafast declared by the account's
    /// catalogue).
    static func ultrafastUnsupportedNote(stored: SpeedTier, modelId: String,
                                         in defaults: UserDefaults = .standard) -> String? {
        let lid = modelId.lowercased()
        guard stored == .ultrafast, lid.contains("gpt") else { return nil }
        let declared = defaults.stringArray(forKey: catalogUltrafastKey) ?? []
        let sent = responsesServiceTier(stored: stored, modelId: modelId, in: defaults) ?? "none"
        if !supportsUltrafast(modelId: modelId, in: defaults) {
            return "Ultrafast not supported for model=\(modelId) (whitelist=\(ultrafastModelPrefixes), catalogue declares=\(declared)); sending service_tier=\(sent)"
        }
        if !declared.contains(lid) {
            return "Ultrafast for model=\(modelId) comes from the fallback whitelist only; the account catalogue declares it for \(declared) - an account without the entitlement is likely served at Standard (service_tier=\(sent))"
        }
        return nil
    }

    /// xAI Priority Processing only has "priority": Fast and Ultrafast both map to it, never to
    /// "ultrafast".
    static func xaiServiceTier(stored: SpeedTier) -> String? {
        stored == .standard ? nil : "priority"
    }
    // END requestTiers

    // BEGIN routingHint
    /// Value of `x-codex-routing-hint`, which the official Codex client sends on every ChatGPT-backend
    /// Responses request (codex-rs/core/src/client.rs `build_routing_hint_header`).
    static func codexRoutingHint(model: String?, serviceTier: String?) -> String? {
        guard let model, !model.isEmpty else { return nil }
        if let serviceTier, !serviceTier.isEmpty { return "model=\(model);tier=\(serviceTier)" }
        return "model=\(model)"
    }

    static let routingHintHeaderField = "x-codex-routing-hint"
    // END routingHint
}
