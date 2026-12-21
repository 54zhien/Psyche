//
//  BotDirectoryLayout.swift
//  Psyche - per-Bot persistent directory layout (Agent/Bots)
//
//  Every Bot owns an isolated subtree under the App Group container:
//
//      <psycheAppGroupRoot>/bots/<botId>/
//          SOUL.md
//          SOUL.icon.png
//          workspace/
//          memory/BOT_MEMORY.md
//          browser/
//          private_shared/       (Private Bots only)
//
//  The layout is the single source of truth for both the Swift file tools
//  (AIChatViewModel+FileTools / RequestBudget) and the iSH path router
//  (PsycheFsRouter), so `psyche://` URLs, direct FileManager access and
//  `shell_execute` all resolve to the same host path for a Bot session.
//

import Foundation

enum BotDirectoryLayout {

    /// A Bot id becomes one path component under `botsRootURL`. Reject
    /// anything that could escape that component before it reaches the
    /// filesystem.
    nonisolated static func isValidBotId(_ botId: String) -> Bool {
        guard PsycheURLScope.isSafeHostSegment(botId) else { return false }
        // `isSafeHostSegment` already rejects "", ".", ".." and "/".
        // Backslashes and control characters are never valid in an id either;
        // `..` anywhere in the id is rejected too so a relative component can
        // never be assembled by prefix/suffix tricks.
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

    /// Create the full directory skeleton for a Bot. Never touches a path
    /// outside `botsRootURL/<botId>`.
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

    /// Delete a Bot's subtree. The default Main Bot is permanent and is
    /// never removed here.
    nonisolated static func removeDirectories(for botId: String) {
        guard isValidBotId(botId), botId != BotProfile.defaultMainId else { return }
        try? FileManager.default.removeItem(at: botRoot(for: botId))
    }
}
