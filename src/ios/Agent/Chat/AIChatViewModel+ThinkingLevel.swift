//
//  AIChatViewModel+ThinkingLevel.swift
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

extension AIChatViewModel {
    /// Set thinking level - persists if session exists, otherwise holds in memory.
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

    /// Default thinking level the first send will seed, or .off.
    private var defaultGroupThinkingLevel: ThinkingLevel {
        let store = ProviderConfigStore.shared
        guard let groupId = initialGroupId ?? store.defaultPrimaryGroupId,
              let group = store.group(for: groupId) else { return .off }
        return group.defaultThinkingLevel ?? .off
    }

    /// Current thinking level for this session.
    var currentThinkingLevel: ThinkingLevel {
        let stored: ThinkingLevel = {
            if let sid = sessionId, let cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) {
                return cfg.thinkingLevel
            }
            return pendingThinkingLevel ?? defaultGroupThinkingLevel
        }()
        guard stored.isEnabled else { return stored }
        guard let entry = resolveCurrentEntry() else { return min(stored, .xhigh) }
        let clamped = min(stored, entry.effectiveMaxThinkingLevel)
        let levels = entry.selectableThinkingLevels
        guard !levels.isEmpty, !levels.contains(clamped) else { return clamped }
        return levels.last(where: { $0 <= clamped }) ?? levels[0]
    }

    /// Flush pending thinking level to the store once sessionId is available.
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
