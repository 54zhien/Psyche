import Foundation

/// One-button bidirectional force sync for the management views (Memory / Providers / Model Groups /
/// etc).
@available(iOS 17.0, *)
enum ForceSyncHelper {

    /// Mark every dirty-eligible row of these types and trigger send + full fetch.
    @MainActor
    @discardableResult
    static func bidirectionalSync(recordTypes: [String]) async -> Int {
        _ = recordTypes
        Task.detached {
            await SyncCore.shared.sendNow(trigger: .manual)
            await SyncCore.shared.fullFetchAndReconcile(trigger: .manual)
        }
        return 0
    }

    /// Convenience for record types whose local rows live in a single place the implementation can
    /// enumerate from this file (singletons + memory dir).
    @MainActor
    @discardableResult
    static func markMemoryDirty() async -> Int {
        let fm = FileManager.default
        let memDir = AIChatViewModel.psycheMemoryPersistentDir
        var count = 0
        let globalURL = memDir.appendingPathComponent("GLOBAL.md")
        if fm.fileExists(atPath: globalURL.path) {
            await ChatStore.shared.markDirty(recordType: "MemoryGlobalV2",
                                             recordId: "memory-global")
            count += 1
        }
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        if let entries = try? fm.contentsOfDirectory(at: memDir,
                                                     includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) {
            for url in entries where url.pathExtension == "md"
                && url.lastPathComponent != "GLOBAL.md" {
                let stem = (url.lastPathComponent as NSString).deletingPathExtension
                if let fileDate = fmt.date(from: stem), fileDate >= cutoff {
                    await ChatStore.shared.markDirty(recordType: "MemoryDailyV2",
                                                     recordId: stem)
                    count += 1
                }
            }
        }
        return count
    }

    /// Mark the ProviderConfig singleton dirty (covers both providers and model groups - they share the
    /// same record).
    @MainActor
    @discardableResult
    static func markProvidersDirty() async -> Int {
        var count = 0
        let store = ProviderConfigStore.shared
        for inst in store.instances {
            await ChatStore.shared.markDirty(recordType: "ProviderInstanceV3", recordId: inst.id)
            count += 1
        }
        for entry in store.modelEntries {
            await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entry.uuid)
            count += 1
        }
        for group in store.modelGroups {
            await ChatStore.shared.markDirty(recordType: "ProviderModelGroupV3", recordId: group.id)
            count += 1
        }
        if let db = store.db {
            for rid in await db.allCustomThinkingRuleIds() {
                await ChatStore.shared.markDirty(recordType: "ProviderThinkingRuleV3", recordId: rid)
                count += 1
            }
        }
        for def in SubAgentStore.shared.subAgents {
            await ChatStore.shared.markDirty(recordType: "SubAgentV3", recordId: def.id)
            count += 1
        }
        ICloudSharedZoneTransport.resetProviderConfigAnchors()
        return count
    }

    /// Mark SOUL.md dirty for push.
    @MainActor
    @discardableResult
    static func markSoulDirty() async -> Int {
        let url = SoulStore.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        await ChatStore.shared.markDirty(recordType: "SoulV2", recordId: "soul")
        return 1
    }
}
