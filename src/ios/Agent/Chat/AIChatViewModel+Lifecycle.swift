//
//  AIChatViewModel+Lifecycle.swift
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
    /// On foreground return, mark still-running browser tool blocks that spanned the just-ended background
    /// period and have now run longer than `bgHintBrowserThreshold`.
    @MainActor
    func markLongBackgroundBrowserTasks() {
        defer { bgHintBackgroundEntryDate = nil }
        guard let bgEntry = bgHintBackgroundEntryDate else { return }
        guard !BackgroundKeepAliveManager.shared.enhancedBackgroundEffective else { return }
        let now = Date()
        if let lastTick = BackgroundKeepAliveManager.shared.continuedLastBackgroundTick, lastTick >= bgEntry {
            markToolsThatRanOnContinuedTask(from: bgEntry, to: lastTick, now: now)
        }
        for msg in messages where msg.role == .assistant {
            for block in msg.blocks {
                guard case .browserTool = block.kind else { continue }
                guard case .running = block.toolStatus else { continue }
                guard let start = block.toolStartTime,
                      now.timeIntervalSince(start) > Self.bgHintBrowserThreshold else { continue }
                block.wasBackgroundSuspended = true
            }
        }
    }

    static let bgHintContinuedMinOverlap: TimeInterval = 10

    @MainActor
    private func markToolsThatRanOnContinuedTask(from start: Date, to end: Date, now: Date) {
        var marked = 0
        for msg in messages where msg.role == .assistant {
            for block in msg.blocks where block.toolStatus != nil {
                switch block.kind {
                case .userAskTool, .delegateTool: continue
                default: break
                }
                guard let toolStart = block.toolStartTime else { continue }
                let toolEnd = block.toolDuration.map { toolStart.addingTimeInterval($0) } ?? now
                let overlap = min(toolEnd, end).timeIntervalSince(max(toolStart, start))
                guard overlap >= Self.bgHintContinuedMinOverlap else { continue }
                ContinuedRunHintStore.blockIds.insert(block.id)
                if !block.wasBackgroundSuspended { block.wasBackgroundSuspended = true }
                marked += 1
            }
        }
        if marked > 0 {
            logger.info("[BKA][ContinuedHint] marked \(marked) tool block(s) that ran on the continued task in the background")
        }
    }

    /// Clear all cached attributed strings so they re-render with the new font size.
    @MainActor
    func invalidateAttributedStringCaches() {
        for msg in messages {
            for block in msg.blocks {
                if block.cachedAttributedString != nil {
                    block.cachedAttributedString = nil
                }
            }
        }
        if !transitionSuspended { objectWillChange.send() }
    }

    // MARK: - [T-vmcache-release] Non-destructive teardown

    /// Free everything a cached VM holds for DISPLAY, without touching any work it owns.
    @MainActor
    func releaseForEviction() {
        releaseRenderState()
        logger.info("♻️ releaseForEviction session=\(self.sessionId ?? "nil") vm=\(self.vmInstanceId) messages=\(self.messages.count)")
    }

    /// Drop render-only state (parsed markdown + laid-out attributed strings) while keeping the message
    /// text itself.
    @MainActor
    func releaseRenderState() {
        var cleared = 0
        for msg in messages {
            for block in msg.blocks {
                if block.cachedAttributedString != nil { block.cachedAttributedString = nil; cleared += 1 }
                if block.cachedMarkdown != nil { block.cachedMarkdown = nil }
            }
            SelectableMarkdownView.dropRenderer(for: msg.id)
        }
        if cleared > 0 { logger.info("♻️ releaseRenderState session=\(self.sessionId ?? "nil") cleared=\(cleared) block cache(s)") }
    }
}

/// Tool blocks whose ⓘ means "ran slowly on the continued-processing task" rather than "may have been
/// paused".
@MainActor
enum ContinuedRunHintStore {
    static var blockIds = Set<UUID>()
}
