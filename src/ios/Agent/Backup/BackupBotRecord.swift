//
//  BackupBotRecord.swift
//  Psyche - wire record for the `bots` backup category (Agent/Backup)
//
//  The package is a versioned cross-platform format, so a Bot is written as its
//  own record rather than by encoding `BotProfile` directly: the on-disk shape
//  must not drift with an internal model, and §2.2 says a reader ignores unknown
//  fields and defaults missing ones. Every field that is not structurally
//  required therefore decodes with `decodeIfPresent`.
//
//  Foundation-only (plus BotModels) so it typechecks standalone via swiftc.
//

import Foundation

struct BackupBotRecord: Codable, Equatable {
    var id: String
    var name: String
    var icon: String
    var accentHex: String?
    var roleSummary: String
    var isMain: Bool
    var isPrivate: Bool
    var pinnedAt: Date?
    var executionTarget: BotExecutionTarget
    var modelGroupId: String?
    var modelIdOverride: String?
    /// `ThinkingLevel.rawValue`, kept as a string like `BotProfile` does.
    var thinkingLevelOverride: String?
    var toolPolicy: BotToolPolicy
    var activeSessionId: String?
    var createdAt: Date
    var updatedAt: Date

    init(_ bot: BotProfile) {
        id = bot.id
        name = bot.name
        icon = bot.icon
        accentHex = bot.accentHex
        roleSummary = bot.roleSummary
        isMain = bot.isMain
        isPrivate = bot.isPrivate
        pinnedAt = bot.pinnedAt
        executionTarget = bot.executionTarget
        modelGroupId = bot.modelGroupId
        modelIdOverride = bot.modelIdOverride
        thinkingLevelOverride = bot.thinkingLevelOverrideRaw
        toolPolicy = bot.toolPolicy
        activeSessionId = bot.activeSessionId
        createdAt = bot.createdAt
        updatedAt = bot.updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Only the identity is required: a record with no id cannot be placed.
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Bot"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        roleSummary = try c.decodeIfPresent(String.self, forKey: .roleSummary) ?? ""
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        executionTarget = (try? c.decodeIfPresent(BotExecutionTarget.self, forKey: .executionTarget)) ?? .localIOS
        modelGroupId = try c.decodeIfPresent(String.self, forKey: .modelGroupId)
        modelIdOverride = try c.decodeIfPresent(String.self, forKey: .modelIdOverride)
        thinkingLevelOverride = try c.decodeIfPresent(String.self, forKey: .thinkingLevelOverride)
        toolPolicy = (try? c.decodeIfPresent(BotToolPolicy.self, forKey: .toolPolicy)) ?? .default
        activeSessionId = try c.decodeIfPresent(String.self, forKey: .activeSessionId)
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        let updated = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        createdAt = created ?? updated ?? Date(timeIntervalSince1970: 0)
        updatedAt = updated ?? created ?? Date(timeIntervalSince1970: 0)
    }

    /// The profile to persist locally.
    ///
    /// `isMain` is only honoured for the stable Main Bot id: the Main Bot is
    /// permanent and unique, so a package must not be able to mint a second
    /// one (or demote the real one) by carrying a different flag.
    func makeProfile() -> BotProfile {
        BotProfile(
            id: id,
            name: name,
            icon: icon,
            accentHex: accentHex,
            roleSummary: roleSummary,
            isMain: id == BotProfile.defaultMainId,
            isPrivate: isPrivate,
            pinnedAt: pinnedAt,
            executionTarget: executionTarget,
            modelGroupId: modelGroupId,
            modelIdOverride: modelIdOverride,
            thinkingLevelOverrideRaw: thinkingLevelOverride,
            toolPolicy: toolPolicy,
            activeSessionId: activeSessionId,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
