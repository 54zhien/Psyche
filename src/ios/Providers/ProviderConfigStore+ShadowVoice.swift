import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Shadow Voice Providers [T-mimo-shadow-voice]

    /// True if `instance` has any model entry with an audio input/output modality.
    func hasVoiceModels(for instanceId: String) -> Bool {
        config.modelEntries.contains { e in
            e.providerInstanceId == instanceId && e.baseModel.isVoiceCandidate
        }
    }

    /// Per-instance UserDefaults flag: user hid this instance's shadow voice entry ("I only want the text
    /// models, not the Voice Services row").
    private static func voiceShadowDisabledKey(_ instanceId: String) -> String {
        "voiceShadowDisabled.\(instanceId)"
    }
    func isVoiceShadowDisabled(_ instanceId: String) -> Bool {
        UserDefaults.standard.bool(forKey: Self.voiceShadowDisabledKey(instanceId))
    }
    func setVoiceShadowDisabled(_ disabled: Bool, for instanceId: String) {
        UserDefaults.standard.set(disabled, forKey: Self.voiceShadowDisabledKey(instanceId))
        objectWillChange.send()
    }

    /// A read-only MIRROR of a Chat/OpenAI instance's voice capability, surfaced in Voice Services.
    struct ShadowVoiceProvider: Identifiable {
        let instanceId: String
        var id: String { instanceId }
        let displayName: String
        let inputModels: [ModelEntry]
        let outputModels: [ModelEntry]
    }

    /// Normalize a base URL for cross-instance de-dup: lowercased, trailing "/v1"/"/" stripped.
    static func normalizedShadowKey(_ baseURL: String?) -> String {
        guard var s = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return "" }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s = String(s.dropLast(3)) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// All shadow voice providers to show in Voice Services.
    func shadowVoiceProviders() -> [ShadowVoiceProvider] {
        let candidates = config.instances.filter { inst in
            inst.isEnabled
            && hasVoiceModels(for: inst.id)
            && !isVoiceShadowDisabled(inst.id)
            && VoiceProviderFactory.supportsVoice(for: inst)
        }
        var byKey: [String: [ProviderInstance]] = [:]
        for inst in candidates {
            let key = Self.normalizedShadowKey(inst.effectiveCustomBaseURL)
            let bucket = key.isEmpty ? "id:\(inst.id)" : key
            byKey[bucket, default: []].append(inst)
        }
        func mostRecentModified(_ instanceId: String) -> Date {
            config.modelEntries
                .filter { $0.providerInstanceId == instanceId }
                .compactMap { $0.userModifiedAt }
                .max() ?? .distantPast
        }
        var result: [ShadowVoiceProvider] = []
        for (_, insts) in byKey {
            let rep = insts.sorted { a, b in
                if a.isEnabled != b.isEnabled { return a.isEnabled }
                let ma = mostRecentModified(a.id), mb = mostRecentModified(b.id)
                if ma != mb { return ma > mb }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id < b.id
            }.first!
            let entries = config.modelEntries.filter { $0.providerInstanceId == rep.id }
            let inputs = entries.filter { $0.baseModel.isVoiceInputCandidate }
            let outputs = entries.filter { $0.baseModel.isVoiceOutputCandidate }
            result.append(ShadowVoiceProvider(
                instanceId: rep.id,
                displayName: rep.label,
                inputModels: inputs,
                outputModels: outputs
            ))
        }
        return result.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
    }

    /// True when ≥2 enabled instances share a normalized base URL AND have voice models - the migration/dup
    /// case (scenario B).
    func hasFoldedShadowDuplicates() -> Bool {
        var seen = Set<String>()
        for inst in config.instances where inst.isEnabled && hasVoiceModels(for: inst.id) {
            let key = Self.normalizedShadowKey(inst.effectiveCustomBaseURL)
            guard !key.isEmpty else { continue }
            if !seen.insert(key).inserted { return true }
        }
        return false
    }
}
