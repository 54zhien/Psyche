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
        try checkExecutionTarget()
        checkToolPolicy()
        try checkProfile()
        print("Phase 1 Bot model checks passed.")
    }

    // MARK: - Execution target

    private static func checkExecutionTarget() throws {
        let local = BotExecutionTarget.localIOS
        assert(local.isLocal, "localIOS must report isLocal")
        let decodedLocal = try roundTrip(local)
        assert(decodedLocal == local, "localIOS JSON round-trip")

        let remote = BotExecutionTarget.remoteHost(hostId: "win-1", agentKind: "claude-code")
        assert(!remote.isLocal, "remoteHost must not report isLocal")
        let decodedRemote = try roundTrip(remote)
        assert(decodedRemote == remote, "remoteHost JSON round-trip")
        if case .remoteHost(let hostId, let agentKind) = decodedRemote {
            assert(hostId == "win-1", "remoteHost hostId survives JSON")
            assert(agentKind == "claude-code", "remoteHost agentKind survives JSON")
        } else {
            assertionFailure("remoteHost decoded as the wrong case")
        }

        let encoded = try JSONEncoder().encode(remote)
        let json = String(decoding: encoded, as: UTF8.self)
        assert(json.contains("\"remoteHost\""), "remoteHost kind is written to JSON")
        assert(json.contains("\"hostId\""), "remoteHost hostId key is written to JSON")
        assert(json.contains("\"agentKind\""), "remoteHost agentKind key is written to JSON")

        let unknown = Data(#"{"kind":"quantum-host","hostId":"x","agentKind":"y"}"#.utf8)
        let fallback = try JSONDecoder().decode(BotExecutionTarget.self, from: unknown)
        assert(fallback == .localIOS, "unknown execution kind falls back to localIOS")
    }

    // MARK: - Tool policy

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
            accentHex: "#7C5CFF",
            roleSummary: "Finds and summarizes sources",
            isMain: false,
            isPrivate: true,
            pinnedAt: pinned,
            executionTarget: .remoteHost(hostId: "win-1", agentKind: "claude-code"),
            modelGroupId: "group-1",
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
        assert(decoded.executionTarget == profile.executionTarget,
               "execution target survives BotProfile JSON")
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
