
import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

extension AIChatViewModel {
    /// Set thinking level — persists if session exists, otherwise holds in memory.
    func setThinkingLevel(_ level: ThinkingLevel) {
        let maxLevel = resolveCurrentEntry()?.effectiveMaxThinkingLevel ?? .xhigh
        let clamped = level == .off ? level : min(level, maxLevel)
        if let sid = sessionId {
            var cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) ?? SessionInferenceConfig()
            cfg.thinkingLevel = clamped
            ProviderConfigStore.shared.setInferenceConfig(cfg, for: sid)
        } else {
            pendingThinkingLevel = clamped
        }
        if !transitionSuspended { objectWillChange.send() }
    }


    var currentThinkingLevel: ThinkingLevel {
        let stored: ThinkingLevel = {
            if let sid = sessionId, let cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) {
                return cfg.thinkingLevel
            }
            return pendingThinkingLevel ?? activeBotProfile?.thinkingLevelOverride ?? .off
        }()
        guard stored.isEnabled else { return stored }
        guard let entry = resolveCurrentEntry() else { return min(stored, .xhigh) }
        let clamped = min(stored, entry.effectiveMaxThinkingLevel)
        // [T-thinking-levels-data-driven] The offered set can be SPARSE (a model
        // declaring ["high","max"] offers only High/Max), and a level persisted
        // before that was known — or carried over from another model — may not
        // be in it. Snap onto the nearest offered tier at or below, mirroring
        // `clampEffort`'s prefer-downgrade rule, so the pill and the checkmark
        // agree with the value actually sent.
        let levels = entry.selectableThinkingLevels
        guard !levels.isEmpty, !levels.contains(clamped) else { return clamped }
        return levels.last(where: { $0 <= clamped }) ?? levels[0]
    }

    @discardableResult
    func flushPendingThinkingLevel() -> Bool {
        guard let pending = pendingThinkingLevel, let sid = sessionId else { return false }
        var cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) ?? SessionInferenceConfig()
        cfg.thinkingLevel = pending
        ProviderConfigStore.shared.setInferenceConfig(cfg, for: sid)
        pendingThinkingLevel = nil
        return true
    }
}
