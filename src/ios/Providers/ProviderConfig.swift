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
    /// package IS the user's intent: they deleted a provider, then explicitly asked
    /// for their backup back. Keeping the tombstone made the merger drop the
    /// very provider the user was restoring, silently, while reporting success.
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
    var defaultPrimaryEntryId: String?
    var defaultSubEntryId: String?
    /// Stores per-session model bindings keyed by sessionId.
    var sessionBindings: [String: SessionModelBinding]
    /// ModelEntry IDs for individual models available in agent loop (psyche-model-use).
    var agentLoopModelEntryIds: [String]
    var visionEntryId: String?
    /// Per-session inference settings (thinking toggle, etc.).
    var sessionInferenceConfigs: [String: SessionInferenceConfig]
    /// Soft-delete tombstones. Required to make deletes survive
    /// `mergeProviderConfig`'s union-by-id merge — without them a peer's
    /// older snapshot of the same id resurrects an instance/entry
    /// the user already deleted on this device.
    var deletedInstances: [ProviderConfigTombstone]
    var deletedModelEntries: [ProviderConfigTombstone]
    // [T-subagent-own-store] `subAgents` used to live here. It moved to
    // SubAgentStore: it is not provider configuration, and riding in this
    // struct meant the v3 SQLite mirror (which has no sub-agent table)
    // silently emptied the roster on every launch. See SubAgentStore's
    // header for the full account.

    init(instances: [ProviderInstance], modelEntries: [ModelEntry],
         defaultPrimaryEntryId: String? = nil, defaultSubEntryId: String? = nil,
         sessionBindings: [String: SessionModelBinding],
         agentLoopModelEntryIds: [String] = [],
         visionEntryId: String? = nil,
         sessionInferenceConfigs: [String: SessionInferenceConfig] = [:],
         deletedInstances: [ProviderConfigTombstone] = [],
         deletedModelEntries: [ProviderConfigTombstone] = []
        ) {
        self.instances = instances
        self.modelEntries = modelEntries
        self.defaultPrimaryEntryId = defaultPrimaryEntryId
        self.defaultSubEntryId = defaultSubEntryId
        self.sessionBindings = sessionBindings
        self.agentLoopModelEntryIds = agentLoopModelEntryIds
        self.visionEntryId = visionEntryId
        self.sessionInferenceConfigs = sessionInferenceConfigs
        self.deletedInstances = deletedInstances
        self.deletedModelEntries = deletedModelEntries
    }

    // Backwards-compatible decode: newer fields may be absent in old data.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instances = try container.decode([ProviderInstance].self, forKey: .instances)
        modelEntries = try container.decode([ModelEntry].self, forKey: .modelEntries)
        defaultPrimaryEntryId = try container.decodeIfPresent(String.self, forKey: .defaultPrimaryEntryId)
        defaultSubEntryId = try container.decodeIfPresent(String.self, forKey: .defaultSubEntryId)
        // Decode independently so a retired selection cannot invalidate the
        // provider list or another session's direct binding.
        struct BindingRecord: Decodable {
            let binding: SessionModelBinding?
            init(from decoder: Decoder) { binding = try? SessionModelBinding(from: decoder) }
        }
        sessionBindings = try container.decodeIfPresent([String: BindingRecord].self, forKey: .sessionBindings)?
            .compactMapValues(\.binding) ?? [:]
        agentLoopModelEntryIds = try container.decodeIfPresent([String].self, forKey: .agentLoopModelEntryIds) ?? []
        visionEntryId = try container.decodeIfPresent(String.self, forKey: .visionEntryId)
        sessionInferenceConfigs = try container.decodeIfPresent([String: SessionInferenceConfig].self, forKey: .sessionInferenceConfigs) ?? [:]
        deletedInstances = try container.decodeIfPresent([ProviderConfigTombstone].self, forKey: .deletedInstances) ?? []
        deletedModelEntries = try container.decodeIfPresent([ProviderConfigTombstone].self, forKey: .deletedModelEntries) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case instances, modelEntries, defaultPrimaryEntryId, defaultSubEntryId
        case sessionBindings, agentLoopModelEntryIds, sessionInferenceConfigs
        case visionEntryId
        case deletedInstances, deletedModelEntries
    }

    static let empty = ProviderConfig(
        instances: [],
        modelEntries: [],
        defaultPrimaryEntryId: nil,
        defaultSubEntryId: nil,
        sessionBindings: [:],
        agentLoopModelEntryIds: []
    )
}
