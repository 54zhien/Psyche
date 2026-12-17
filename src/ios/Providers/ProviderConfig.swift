import CryptoKit
import Foundation
import Security
import UIKit
import os.log

// MARK: - Persisted Config

/// One soft-delete record. Persisted in `ProviderConfig` so the deletion
/// can travel through iCloud sync as positive data, and so `mergeProviderConfig`'s
/// set-union semantics can be told "this id is intentionally gone, don't
/// resurrect it from the other side's snapshot".
struct ProviderConfigTombstone: Codable, Hashable {
    let id: String
    let deletedAt: Date
}

// [T-backup-restore-tombstone] BEGIN restore-tombstone-rule
extension ProviderConfigTombstone {
    /// The local tombstones that survive a backup RESTORE carrying `restoring`.
    ///
    /// Sync and restore disagree on what a tombstone means. For sync it is a
    /// peer's delete intent that must beat a stale snapshot. For a restore the
    /// package IS the user's intent: they deleted a group, then explicitly asked
    /// for their backup back. Keeping the tombstone made the merger drop the
    /// very group the user was restoring, silently, while reporting success.
    ///
    /// So on restore an id the package carries clears its local tombstone, and
    /// the package's OWN tombstones are not applied at all: the restore
    /// confirmation promises "Nothing is deleted". Ids the package does not
    /// carry keep their tombstones untouched.
    static func survivingRestore(_ local: [ProviderConfigTombstone],
                                 restoring: Set<String>) -> [ProviderConfigTombstone] {
        local.filter { !restoring.contains($0.id) }
    }
}
// [T-backup-restore-tombstone] END restore-tombstone-rule

/// Top-level JSON structure for provider-config.json.
struct ProviderConfig: Codable, Equatable {
    var instances: [ProviderInstance]
    var modelEntries: [ModelEntry]
    var modelGroups: [ModelGroup]
    var defaultPrimaryGroupId: String?
    /// [T-sub-agents-v1] Read by delegation ONLY through the Auto path: a sub
    /// agent whose definition pins no group runs on whichever of these the
    /// delegating model asks for (`model_choice: sub_model` -> this group,
    /// `default_model` -> `defaultPrimaryGroupId`, `same_as_me` -> the parent's
    /// own binding). A definition that pins a group ignores all of it.
    ///
    /// There is no automatic downgrade: nothing routes work here just because
    /// the group exists. The delegating model picks it deliberately for work it
    /// judges simple and self-verifiable, and an unconfigured or unroutable
    /// group falls back to the parent's model rather than to the other group.
    ///
    /// Also read by voice correction, title generation and the Model Groups
    /// picker.
    var defaultSubGroupId: String?
    /// Stores per-session model bindings keyed by sessionId.
    var sessionBindings: [String: SessionModelBinding]
    /// ModelEntry IDs for individual models available in agent loop (psyche-model-use).
    var agentLoopModelEntryIds: [String]
    /// ModelGroup IDs whose members are available in agent loop (psyche-model-use).
    var agentLoopGroupIds: [String]
    /// Model group used for voice INPUT (speech-to-text), parallel to the
    /// Default Primary/Sub group selectors. Per-device (local-only, not synced).
    /// nil = offline System voice. The resolver picks the first audio-capable
    /// member of this group, else falls back to System.
    var voiceInputGroupId: String?
    /// Model group used for voice OUTPUT (text-to-speech). Same semantics.
    var voiceOutputGroupId: String?
    /// [T-ios-vision-group #182] Model group used for IMAGE UNDERSTANDING when the
    /// session's own model has no native vision. Same per-device, local-only
    /// semantics as the voice group selectors — a plain pointer at an ordinary
    /// ModelGroup, so the existing fallback/loadBalance routing is reused as-is
    /// and `ModelGroup` needs no purpose/kind field. nil = feature off (a
    /// non-vision model simply doesn't get the `read_image` tool, as before).
    var visionGroupId: String?
    /// Per-session inference settings (thinking toggle, etc.).
    var sessionInferenceConfigs: [String: SessionInferenceConfig]
    /// Soft-delete tombstones. Required to make deletes survive
    /// `mergeProviderConfig`'s union-by-id merge — without them a peer's
    /// older snapshot of the same id resurrects an instance/group/entry
    /// the user already deleted on this device.
    var deletedInstances: [ProviderConfigTombstone]
    var deletedModelEntries: [ProviderConfigTombstone]
    var deletedModelGroups: [ProviderConfigTombstone]
    // [T-subagent-own-store] `subAgents` used to live here. It moved to
    // SubAgentStore: it is not provider configuration, and riding in this
    // struct meant the v3 SQLite mirror (which has no sub-agent table)
    // silently emptied the roster on every launch. See SubAgentStore's
    // header for the full account.

    init(instances: [ProviderInstance], modelEntries: [ModelEntry], modelGroups: [ModelGroup],
         defaultPrimaryGroupId: String?, defaultSubGroupId: String?,
         sessionBindings: [String: SessionModelBinding],
         agentLoopModelEntryIds: [String] = [], agentLoopGroupIds: [String] = [],
         voiceInputGroupId: String? = nil, voiceOutputGroupId: String? = nil,
         visionGroupId: String? = nil,
         sessionInferenceConfigs: [String: SessionInferenceConfig] = [:],
         deletedInstances: [ProviderConfigTombstone] = [],
         deletedModelEntries: [ProviderConfigTombstone] = [],
         deletedModelGroups: [ProviderConfigTombstone] = [],
        ) {
        self.instances = instances
        self.modelEntries = modelEntries
        self.modelGroups = modelGroups
        self.defaultPrimaryGroupId = defaultPrimaryGroupId
        self.defaultSubGroupId = defaultSubGroupId
        self.sessionBindings = sessionBindings
        self.agentLoopModelEntryIds = agentLoopModelEntryIds
        self.agentLoopGroupIds = agentLoopGroupIds
        self.voiceInputGroupId = voiceInputGroupId
        self.voiceOutputGroupId = voiceOutputGroupId
        self.visionGroupId = visionGroupId
        self.sessionInferenceConfigs = sessionInferenceConfigs
        self.deletedInstances = deletedInstances
        self.deletedModelEntries = deletedModelEntries
        self.deletedModelGroups = deletedModelGroups
    }

    // Backwards-compatible decode: newer fields may be absent in old data.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instances = try container.decode([ProviderInstance].self, forKey: .instances)
        modelEntries = try container.decode([ModelEntry].self, forKey: .modelEntries)
        if let groups = try? container.decode([ModelGroup].self, forKey: .modelGroups) {
            modelGroups = groups
        } else {
            modelGroups = Self.decodeModelGroupsLeniently(container: container, key: .modelGroups)
        }
        defaultPrimaryGroupId = try container.decodeIfPresent(String.self, forKey: .defaultPrimaryGroupId)
        defaultSubGroupId = try container.decodeIfPresent(String.self, forKey: .defaultSubGroupId)
        sessionBindings = try container.decode([String: SessionModelBinding].self, forKey: .sessionBindings)
        agentLoopModelEntryIds = try container.decodeIfPresent([String].self, forKey: .agentLoopModelEntryIds) ?? []
        agentLoopGroupIds = try container.decodeIfPresent([String].self, forKey: .agentLoopGroupIds) ?? []
        voiceInputGroupId = try container.decodeIfPresent(String.self, forKey: .voiceInputGroupId)
        voiceOutputGroupId = try container.decodeIfPresent(String.self, forKey: .voiceOutputGroupId)
        visionGroupId = try container.decodeIfPresent(String.self, forKey: .visionGroupId)
        sessionInferenceConfigs = try container.decodeIfPresent([String: SessionInferenceConfig].self, forKey: .sessionInferenceConfigs) ?? [:]
        deletedInstances = try container.decodeIfPresent([ProviderConfigTombstone].self, forKey: .deletedInstances) ?? []
        deletedModelEntries = try container.decodeIfPresent([ProviderConfigTombstone].self, forKey: .deletedModelEntries) ?? []
        deletedModelGroups = try container.decodeIfPresent([ProviderConfigTombstone].self, forKey: .deletedModelGroups) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case instances, modelEntries, modelGroups, defaultPrimaryGroupId, defaultSubGroupId
        case sessionBindings, agentLoopModelEntryIds, agentLoopGroupIds, sessionInferenceConfigs
        case voiceInputGroupId, voiceOutputGroupId, visionGroupId
        case deletedInstances, deletedModelEntries, deletedModelGroups
    }

    private static func decodeModelGroupsLeniently(
        container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys
    ) -> [ModelGroup] {
        struct Failable<T: Decodable>: Decodable {
            let value: T?
            init(from decoder: Decoder) throws {
                value = try? T(from: decoder)
            }
        }
        guard let wrappers = try? container.decode([Failable<ModelGroup>].self, forKey: key) else {
            return []
        }
        return wrappers.compactMap(\.value)
    }

    static let empty = ProviderConfig(
        instances: [],
        modelEntries: [],
        modelGroups: [],
        defaultPrimaryGroupId: nil,
        defaultSubGroupId: nil,
        sessionBindings: [:],
        agentLoopModelEntryIds: [],
        agentLoopGroupIds: []
    )
}
