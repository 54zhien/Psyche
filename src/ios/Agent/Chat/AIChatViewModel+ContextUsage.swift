//
//  AIChatViewModel+ContextUsage.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Session-level token totals.
    var sessionTokenStats: (input: Int, output: Int, cacheRead: Int, cacheWrite: Int, context: Int, loopCount: Int) {
        var context = 0
        var toolCalls = 0
        for msg in messages where msg.role == .assistant {
            if let u = msg.usage, u.latestContextTokens > 0 {
                context = u.latestContextTokens
            }
            for block in msg.blocks {
                switch block.kind {
                case .text, .info: break
                default: toolCalls += 1
                }
            }
        }
        let assistantCount = messages.filter({ $0.role == .assistant }).count
        return (sessionInputTokens, sessionOutputTokens, sessionCacheReadTokens, sessionCacheWriteTokens, context, max(toolCalls, assistantCount))
    }

    /// Context window size of the current model (from models.dev or heuristic).
    var currentModelContextWindow: Int? {
        guard let entry = resolveCurrentEntry() else { return nil }
        return effectiveContextWindow(for: entry.model)
    }

    /// Recompute `contextUsage` from the newest assistant message that carries a non-zero
    /// `latestContextTokens`, against the current model's window.
    func publishContextUsage(liveContextTokens: Int? = nil) {
        let reported = messages.last(where: {
            $0.role == .assistant && ($0.usage?.latestContextTokens ?? 0) > 0
        })
        var used = liveContextTokens ?? (reported?.usage?.latestContextTokens ?? 0)
        if liveContextTokens == nil, cachedLatestMarker != nil, let reported,
           reported.id == usageReportSupersededByCompaction || reported.isCompactedHistory {
            ensureContextFixedTokens()
            let measured = measureOutboundContextTokens()
            if measured > 0 { used = measured }
        }
        let window = currentModelContextWindow ?? 0
        let next: ContextUsage? = (used > 0 && window > 0)
            ? ContextUsage(usedTokens: used, windowTokens: window) : nil
        if next != contextUsage { contextUsage = next }
    }

    /// Called when a compaction (manual or automatic - every path goes through `compactBefore`) has
    /// installed its marker.
    func announceContextUsageAfterCompaction() {
        usageReportSupersededByCompaction = messages.last(where: {
            $0.role == .assistant && ($0.usage?.latestContextTokens ?? 0) > 0
        })?.id
        // Live measured size, not the message-derived path: it also works when
        // no turn has reported usage yet.
        publishMeasuredContextUsage()
        guard let usage = contextUsage else {
            logger.info("[ContextUsageHint] post-compact → NO hint: usage unknown")
            return
        }
        let now = Date()
        _ = contextTierTracker.observe(usage.tier, now: now)
        guard inputText.isEmpty else {
            logger.info("[ContextUsageHint] post-compact → NO hint: composer not empty (\(usage.usedTokens)/\(usage.windowTokens))")
            return
        }
        contextUsageHintGeneration += 1
        contextUsageHint = ContextUsageHint.make(usage: usage, generation: contextUsageHintGeneration,
                                                              quota: composerQuotaPart())
        logger.info("[ContextUsageHint] post-compact → hint gen\(contextUsageHintGeneration) '\(contextUsageHint?.text ?? "")' (\(usage.usedTokens)/\(usage.windowTokens))")
    }

    /// The current model's quota for the composer's usage line, from data the quota store already holds (no
    /// request here: the store refreshes on its own schedule).
    func composerQuotaPart() -> ContextUsageHint.QuotaPart? {
        guard let entry = resolveCurrentEntry() else { return nil }
        let quota = QuotaStore.shared
        let view = quota.modelView(instanceId: entry.providerInstanceId, modelId: entry.baseModel.id)
        guard let seg = QuotaComposerHintRules.segment(view, pools: quota.pools) else { return nil }
        let tier: ContextUsage.Tier
        switch seg.level {
        case .normal: tier = .normal
        case .low: tier = .warning
        case .depleted: tier = .critical
        }
        return ContextUsageHint.QuotaPart(text: seg.text, highlight: seg.highlight, tier: tier)
    }

    /// Called after every API call inside the agent loop with that call's context size.
    func noteContextUsageMidLoop(liveContextTokens: Int) {
        publishContextUsage(liveContextTokens: liveContextTokens)
        guard let usage = contextUsage else { return }
        let now = Date()
        guard contextTierTracker.observe(usage.tier, now: now) else { return }
        guard !userDidCancel, !programmaticSilentTurn, inputText.isEmpty else {
            logger.info("[ContextUsageHint] mid-loop crossing → \(usage.tier) NOT shown: cancel=\(userDidCancel) silent=\(programmaticSilentTurn) inputEmpty=\(inputText.isEmpty) (\(usage.usedTokens)/\(usage.windowTokens))")
            return
        }
        contextUsageHintGeneration += 1
        contextUsageHint = ContextUsageHint.make(usage: usage, generation: contextUsageHintGeneration,
                                                              quota: composerQuotaPart())
        contextTierTracker.markFired(usage.tier, now: now)
        logger.info("[ContextUsageHint] mid-loop crossing → \(usage.tier) hint gen\(contextUsageHintGeneration) '\(contextUsageHint?.text ?? "")' (\(usage.usedTokens)/\(usage.windowTokens))")
    }

    /// Whether the current model (or any model in the group) supports reasoning/thinking.
    var currentModelSupportsReasoning: Bool {
        let store = ProviderConfigStore.shared

        if let sid = sessionId, let binding = store.binding(for: sid) {
            return checkBindingSupportsReasoning(binding, store: store)
        }

        if let entry = resolveCurrentEntry() {
            return Self.entryAllowsReasoning(entry, store: store)
        }

        return (pendingThinkingLevel ?? .off) != .off
    }

    var availableThinkingLevels: [ThinkingLevel] {
        guard let entry = resolveCurrentEntry() else {
            return ThinkingLevel.allCases.filter { $0 != .off && $0 <= .xhigh }
        }
        return entry.selectableThinkingLevels
    }

    /// Whether a model entry should expose the thinking toggle.
    static func entryAllowsReasoning(_ entry: ModelEntry, store: ProviderConfigStore) -> Bool {
        if entry.model.supportsReasoning != false {
            return true
        }
        guard let instance = store.instance(for: entry.providerInstanceId) else { return false }
        switch instance.providerType {
        case .openAI, .openAIResponses:
            return instance.customBaseURL?.isEmpty == false
        case .openRouter, .xAI, .kimiCode:
            return true
        case .anthropic, .gemini, .antigravity, .githubCopilot, .unsupported:
            return false
        }
    }

    private func checkBindingSupportsReasoning(_ binding: SessionModelBinding, store: ProviderConfigStore) -> Bool {
        switch binding.primarySource {
        case .directEntry(let id, _):
            guard let entry = store.entry(for: id) else { return false }
            return Self.entryAllowsReasoning(entry, store: store)
        case .group(let groupId, let resolvedId):
            if let entry = store.entry(for: resolvedId),
               Self.entryAllowsReasoning(entry, store: store) {
                return true
            }
            guard let group = store.group(for: groupId) else { return false }
            return group.memberEntryIds.contains { memberId in
                guard let entry = store.entry(for: memberId) else { return false }
                return Self.entryAllowsReasoning(entry, store: store)
            }
        }
    }

    /// Max output tokens of the current model (from models.dev).
    var currentModelMaxOutputTokens: Int? {
        guard let sid = sessionId,
              let binding = ProviderConfigStore.shared.binding(for: sid) else { return nil }
        let entryId: String? = switch binding.primarySource {
        case .directEntry(let id, _): id
        case .group(_, let resolvedId): resolvedId
        }
        guard let entryId, let entry = ProviderConfigStore.shared.entry(for: entryId) else { return nil }
        return entry.model.maxOutputTokens
    }

    /// Thinking mode info for the current model.
    var currentModelThinkingInfo: (supported: Bool, enabled: Bool, level: String)? {
        guard let sid = sessionId,
              let binding = ProviderConfigStore.shared.binding(for: sid) else { return nil }
        let entryId: String? = switch binding.primarySource {
        case .directEntry(let id, _): id
        case .group(_, let resolvedId): resolvedId
        }
        guard let entryId else { return nil }
        let entry: ModelEntry?
        if let e = ProviderConfigStore.shared.entry(for: entryId) {
            entry = e
        } else if case .group(let gid, _) = binding.primarySource,
                  let group = ProviderConfigStore.shared.group(for: gid),
                  let firstId = group.memberEntryIds.first {
            entry = ProviderConfigStore.shared.entry(for: firstId)
        } else {
            entry = nil
        }
        guard let entry,
              let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId) else { return nil }
        let model = entry.model
        let supported = Self.entryAllowsReasoning(entry, store: ProviderConfigStore.shared)
        let cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) ?? SessionInferenceConfig()
        let enabled = cfg.thinkingEnabled

        let level: String
        if !enabled {
            level = "—"
        } else {
            let thinkLvl = cfg.thinkingLevel
            switch instance.providerType {
            case .anthropic:
                level = "budget: \(AnthropicAgentProvider.thinkingBudget(for: model, maxTokens: 64000, level: thinkLvl))"
            case .gemini:
                level = thinkLvl.displayName
            case .openAI, .openAIResponses, .openRouter, .xAI, .kimiCode, .githubCopilot:
                level = OpenAIAgentProvider.reasoningEffort(for: model, level: thinkLvl) ?? "—"
            case .unsupported:
                level = "—"
            case .antigravity:
                let lid = model.id.lowercased()
                if lid.contains("claude") { level = "budget: \(AnthropicAgentProvider.thinkingBudget(for: model, maxTokens: 64000, level: thinkLvl))" }
                else { level = thinkLvl.displayName }
            }
        }
        return (supported, enabled, level)
    }

    /// Average output tokens per second across this session.
    var sessionOutputTokensPerSecond: Double {
        guard sessionStreamDuration > 0 else { return 0 }
        return Double(sessionStreamOutputTokens) / sessionStreamDuration
    }
}
