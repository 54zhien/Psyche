//
//  BotDirectoryLayout.swift
//  Psyche
//

import Foundation

enum BotDirectoryLayout {

    /// A Bot id becomes one path component under `botsRootURL`.
    nonisolated static func isValidBotId(_ botId: String) -> Bool {
        guard PsycheURLScope.isSafeHostSegment(botId) else { return false }
        guard !botId.contains("\\") else { return false }
        guard !botId.contains("..") else { return false }
        guard !botId.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        return true
    }

    /// Root of all per-Bot directories.
    nonisolated static var botsRootURL: URL {
        AIChatViewModel.psycheAppGroupRoot.appendingPathComponent("bots", isDirectory: true)
    }

    nonisolated static func botRoot(for botId: String) -> URL {
        precondition(isValidBotId(botId), "BotDirectoryLayout: invalid bot id '\(botId)'")
        return botsRootURL.appendingPathComponent(botId, isDirectory: true)
    }

    nonisolated static func soulFileURL(for botId: String) -> URL {
        botRoot(for: botId).appendingPathComponent("SOUL.md")
    }

    nonisolated static func workspaceDir(for botId: String) -> URL {
        botRoot(for: botId).appendingPathComponent("workspace", isDirectory: true)
    }

    nonisolated static func memoryDir(for botId: String) -> URL {
        botRoot(for: botId).appendingPathComponent("memory", isDirectory: true)
    }

    nonisolated static func botMemoryFileURL(for botId: String) -> URL {
        memoryDir(for: botId).appendingPathComponent("BOT_MEMORY.md")
    }

    nonisolated static func browserDir(for botId: String) -> URL {
        botRoot(for: botId).appendingPathComponent("browser", isDirectory: true)
    }

    nonisolated static func privateSharedDir(for botId: String) -> URL {
        botRoot(for: botId).appendingPathComponent("private_shared", isDirectory: true)
    }

    /// Create the full directory skeleton for a Bot.
    nonisolated static func ensureDirectories(for botId: String) {
        guard isValidBotId(botId) else { return }
        let fm = FileManager.default
        let dirs = [
            botRoot(for: botId),
            workspaceDir(for: botId),
            memoryDir(for: botId),
            browserDir(for: botId),
            privateSharedDir(for: botId),
        ]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Delete a Bot's subtree.
    nonisolated static func removeDirectories(for botId: String) {
        guard isValidBotId(botId), botId != BotProfile.defaultMainId else { return }
        try? FileManager.default.removeItem(at: botRoot(for: botId))
    }
}
