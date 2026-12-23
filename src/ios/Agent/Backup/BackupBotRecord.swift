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
    var approvalMode: BotApprovalMode?
    var autoApproveRules: BotAutoApproveRules?
    var alwaysAllow: [String]?
    var toolsOff: [String]?
    var pausedAt: Date?
    var title: String?
    var description: String?
    var playbooks: [String]?
    var maxThreads: Int?

    init(_ bot: BotProfile) {
        id = bot.id
        name = bot.name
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
        approvalMode = bot.approvalMode
        autoApproveRules = bot.autoApproveRules
        alwaysAllow = bot.alwaysAllow
        toolsOff = bot.toolsOff
        pausedAt = bot.pausedAt
        title = bot.title
        description = bot.description
        playbooks = bot.playbooks
        maxThreads = bot.maxThreads
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Only the identity is required: a record with no id cannot be placed.
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Bot"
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
        approvalMode = try c.decodeIfPresent(BotApprovalMode.self, forKey: .approvalMode)
        autoApproveRules = try c.decodeIfPresent(BotAutoApproveRules.self, forKey: .autoApproveRules)
        alwaysAllow = try c.decodeIfPresent([String].self, forKey: .alwaysAllow)
        toolsOff = try c.decodeIfPresent([String].self, forKey: .toolsOff)
        pausedAt = try c.decodeIfPresent(Date.self, forKey: .pausedAt)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        playbooks = try c.decodeIfPresent([String].self, forKey: .playbooks)
        maxThreads = try c.decodeIfPresent(Int.self, forKey: .maxThreads)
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
    func makeProfile(preserving local: BotProfile? = nil) -> BotProfile {
        let legacy = approvalMode == nil
        return BotProfile(
            id: id,
            name: name,
            accentHex: accentHex,
            roleSummary: roleSummary,
            isMain: id == BotProfile.defaultMainId,
            isPrivate: isPrivate || (legacy && local?.isPrivate == true),
            pinnedAt: pinnedAt,
            executionTarget: executionTarget,
            modelGroupId: modelGroupId,
            modelIdOverride: modelIdOverride,
            thinkingLevelOverrideRaw: thinkingLevelOverride,
            toolPolicy: legacy ? (local?.toolPolicy ?? toolPolicy) : toolPolicy,
            activeSessionId: activeSessionId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            approvalMode: approvalMode ?? local?.approvalMode ?? .ask,
            autoApproveRules: autoApproveRules ?? local?.autoApproveRules ?? .default,
            alwaysAllow: alwaysAllow ?? local?.alwaysAllow ?? [],
            toolsOff: toolsOff ?? local?.toolsOff ?? [],
            pausedAt: legacy ? (pausedAt ?? local?.pausedAt) : pausedAt,
            title: title ?? local?.title ?? "",
            description: description ?? local?.description ?? "",
            playbooks: playbooks ?? local?.playbooks ?? [],
            maxThreads: legacy ? (maxThreads ?? local?.maxThreads) : maxThreads
        )
    }
}
