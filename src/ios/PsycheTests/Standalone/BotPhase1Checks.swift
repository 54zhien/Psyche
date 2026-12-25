//
//  BotPhase1Checks.swift
//  PsycheTests - standalone Phase 1 Bot model checks
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotModels.swift \
//      src/ios/PsycheTests/Standalone/BotPhase1Checks.swift \
//      -o /tmp/psyche-bot-phase1-checks
//
//  Foundation only on purpose: BotModels.swift must stay typecheckable by
//  itself, so this file may not import UIKit, SwiftUI, XCTest, or Psyche.
//

import Foundation

@main
enum BotPhase1Checks {
    static func main() {
        do {
            try run()
        } catch {
            fatalError("BotPhase1Checks failed to encode/decode: \(error)")
        }
    }

    private static func run() throws {
        let template = "---\nname: Psyche\n---\n"
        precondition(BotCreationRules.needsFirstBot(sessionCount: 0, legacyFile: nil, defaultFile: template))
        precondition(BotCreationRules.needsFirstBot(sessionCount: 0, legacyFile: template, defaultFile: template))
        precondition(!BotCreationRules.needsFirstBot(sessionCount: 1, legacyFile: template, defaultFile: template))
        precondition(!BotCreationRules.needsFirstBot(sessionCount: 0, legacyFile: "Custom", defaultFile: template))
        precondition(!BotCreationRules.canSave(isNew: true, selectedID: nil, availableIDs: ["default"]))
        precondition(!BotCreationRules.canSave(isNew: true, selectedID: "missing", availableIDs: ["other"]))
        precondition(BotCreationRules.canSave(isNew: true, selectedID: "chosen", availableIDs: ["chosen"]))
        precondition(BotCreationRules.canSave(isNew: false, selectedID: nil, availableIDs: []))
        precondition(BotCreationRules.canSave(isNew: false, selectedID: "old", availableIDs: []))
        checkToolPolicy()
        try checkProfile()
        print("Phase 1 Bot model checks passed.")
    }


    private static func checkToolPolicy() {
        let defaults = BotToolPolicy.default
        assert(defaults.shellEnabled && defaults.browserEnabled
                && defaults.memoryEnabled && defaults.subAgentsEnabled,
               "default policy enables every capability")
        assert(defaults.allowedMCPServerIds == nil, "default policy inherits all MCP servers")
        assert(defaults.allowedSkillIds == nil, "default policy inherits all skills")

        let defaultRoundTrip = try! roundTrip(defaults)
        assert(defaultRoundTrip == defaults, "default BotToolPolicy JSON round-trip")

        let custom = BotToolPolicy(
            shellEnabled: false,
            browserEnabled: true,
            memoryEnabled: false,
            subAgentsEnabled: true,
            allowedMCPServerIds: ["filesystem", "github"],
            allowedSkillIds: ["research"]
        )
        let customRoundTrip = try! roundTrip(custom)
        assert(customRoundTrip == custom, "custom BotToolPolicy JSON round-trip")
        assert(customRoundTrip.allowedMCPServerIds == ["filesystem", "github"],
               "MCP allowlist order survives JSON")
        assert(customRoundTrip.allowedSkillIds == ["research"],
               "skill allowlist survives JSON")
    }

    // MARK: - Profile

    private static func checkProfile() throws {
        assert(BotProfile.defaultMainId == "default-main", "stable Main Bot id")

        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let updated = Date(timeIntervalSince1970: 1_700_000_100)
        let pinned = Date(timeIntervalSince1970: 1_700_000_050)

        let profile = BotProfile(
            id: "bot-phase1-check",
            name: "Researcher",
            flatColor: "#7C5CFF",
            roleSummary: "Finds and summarizes sources",
            isMain: false,
            isPrivate: true,
            pinnedAt: pinned,
            flatShape: .cloud,
            flatExpression: .happy,
            modelIdOverride: "model-override",
            thinkingLevelOverrideRaw: "high",
            toolPolicy: BotToolPolicy(
                shellEnabled: false,
                browserEnabled: true,
                memoryEnabled: false,
                subAgentsEnabled: true,
                allowedMCPServerIds: ["filesystem"],
                allowedSkillIds: ["research"]
            ),
            activeSessionId: "session-1",
            createdAt: created,
            updatedAt: updated
        )

        let decoded = try roundTrip(profile)
        assert(decoded == profile, "BotProfile JSON round-trip")
        assert(decoded.id == "bot-phase1-check", "profile id survives JSON")
        assert(decoded.createdAt == created, "createdAt survives JSON")
        assert(decoded.updatedAt == updated, "updatedAt survives JSON")
        assert(decoded.flatShape == .cloud && decoded.flatExpression == .happy, "avatar shape survives BotProfile JSON")
        assert(decoded.toolPolicy == profile.toolPolicy,
               "tool policy survives BotProfile JSON")

        assert(profile.isPinned, "non-nil pinnedAt is pinned")
        var unpinned = profile
        unpinned.pinnedAt = nil
        assert(!unpinned.isPinned, "nil pinnedAt is not pinned")

        // Cheap Equatable/Hashable contract: same identity + updatedAt is
        // equal; a newer updatedAt alone is not.
        let same = profile
        assert(same == profile, "identical profiles compare equal")
        assert(same.hashValue == profile.hashValue, "equal profiles hash equally")
        assert(Set([profile, same]).count == 1, "equal profiles dedupe in a Set")

        var newer = profile
        newer.updatedAt = updated.addingTimeInterval(1)
        assert(newer != profile, "different updatedAt compares unequal")
    }

    // MARK: - Helpers

    private static func roundTrip<T: Codable>(_ value: T) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
