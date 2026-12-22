import CryptoKit
import Foundation
import Security
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

extension ProviderConfigStore {
    // MARK: - Thinking rules (Phase 2 §2)

    /// Reload every instance's user-authored thinking rules into the synchronous cache the resolver reads.
    func reloadThinkingRuleCache() async {
        guard let db else { return }
        var map: [String: [ThinkingRule]] = [:]
        for inst in config.instances {
            let rules = await db.loadThinkingRules(instanceId: inst.id)
            if !rules.isEmpty { map[inst.id] = rules }
        }
        ThinkingRuleCache.shared.replaceAll(map)
        logger.info("[ThinkingRules] cache primed: \(map.count) instance(s) with custom rules")
    }

    /// Rules for one instance, for the UI.
    func thinkingRules(for instanceId: String) async -> [ThinkingRule] {
        guard let db else { return [] }
        return await db.loadThinkingRules(instanceId: instanceId)
    }

    /// Create or update one rule, then refresh the cache so the next request sees it.
    @discardableResult
    func saveThinkingRule(_ rule: ThinkingRule, instanceId: String, sortOrder: Int) async -> Bool {
        guard let db else { return false }
        let ok = await db.upsertThinkingRule(rule, instanceId: instanceId, sortOrder: sortOrder)
        await reloadThinkingRuleCache()
        if ok {
            await ChatStore.shared.markDirty(recordType: "ProviderThinkingRuleV3",
                                             recordId: rule.id, operation: "upsert")
        }
        return ok
    }

    /// Delete one rule locally and propagate the deletion.
    @discardableResult
    func deleteThinkingRule(id: String, instanceId: String) async -> Bool {
        guard let db else { return false }
        let ok = await db.deleteThinkingRule(id: id)
        await reloadThinkingRuleCache()
        await ChatStore.shared.markDirty(recordType: "ProviderThinkingRuleV3",
                                         recordId: id, operation: "delete")
        return ok
    }

    /// Reordering changes each affected rule's `sort_order`, and order IS priority (first match wins), so
    /// every id in the list needs its own upsert - a single record cannot express "the list moved".
    @discardableResult
    func reorderThinkingRules(instanceId: String, orderedIds: [String]) async -> Bool {
        guard let db else { return false }
        let ok = await db.reorderThinkingRules(instanceId: instanceId, orderedIds: orderedIds)
        await reloadThinkingRuleCache()
        if ok {
            for rid in orderedIds {
                await ChatStore.shared.markDirty(recordType: "ProviderThinkingRuleV3",
                                                 recordId: rid, operation: "upsert")
            }
        }
        return ok
    }
}
