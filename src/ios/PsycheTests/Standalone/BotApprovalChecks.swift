//
//  BotApprovalChecks.swift
//  Standalone Foundation-only checks for per-Bot approval policy, profile
//  compatibility, and pause gates.
//
//  Build/run alongside the model and policy files, for example:
//  swiftc src/ios/Agent/Bots/BotModels.swift \
//          src/ios/Agent/Bots/BotApprovalPolicy.swift \
//          src/ios/Agent/Bots/BotPausePolicy.swift \
//          src/ios/PsycheTests/Standalone/BotApprovalChecks.swift \
//          -o /tmp/BotApprovalChecks && /tmp/BotApprovalChecks
//

import Foundation

private struct LegacyBotProfileRecord: Encodable {
    let id: String
    let name: String
    let icon: String
    let roleSummary: String
    let isMain: Bool
    let isPrivate: Bool
    let executionTarget: BotExecutionTarget
    let toolPolicy: BotToolPolicy
    let createdAt: Date
    let updatedAt: Date
}

@main
enum BotApprovalChecks {
    private static func makeProfile(
        mode: BotApprovalMode = .auto,
        rules: BotAutoApproveRules = BotAutoApproveRules(
            ownFileReads: true,
            readOnlyShell: false,
            readOnlyBrowser: false,
            webSearch: true
        ),
        alwaysAllow: [String] = [],
        toolsOff: [String] = [],
        pausedAt: Date? = nil
    ) -> BotProfile {
        BotProfile(
            id: "check-bot",
            name: "Check Bot",
            roleSummary: "Checks",
            approvalMode: mode,
            autoApproveRules: rules,
            alwaysAllow: alwaysAllow,
            toolsOff: toolsOff,
            pausedAt: pausedAt
        )
    }

    static func main() {
        var failures = 0
        func expect(_ condition: Bool, _ message: String) {
            if !condition {
                failures += 1
                print("FAIL: \(message)")
            }
        }

        do {
            try runProfileChecks(expect: expect)
            try runApprovalChecks(expect: expect)
            runPauseChecks(expect: expect)
        } catch {
            print("FAIL: unexpected error \(error)")
            failures += 1
        }

        if failures > 0 {
            print("\(failures) Bot approval check(s) failed.")
            exit(1)
        }
        print("Bot approval, profile, and pause checks passed.")
    }

    // MARK: - Profile defaults and Codable compatibility

    private static func runProfileChecks(expect: (Bool, String) -> Void) throws {
        let modes = BotApprovalMode.allCases.map { $0.rawValue }
        expect(modes == ["ask", "edits", "auto", "full", "custom"], "approval mode raw values mirror upstream")
        expect(BotApprovalMode.defaultMode == .full, "default approval mode matches upstream full")
        expect(BotApprovalMode.ask.rank == 0 && BotApprovalMode.full.rank == 3, "approval mode ranks mirror upstream")

        let defaults = BotProfile(name: "Defaults")
        expect(defaults.approvalMode == .full, "profile defaults to full approval mode")
        expect(defaults.autoApproveRules == .default, "profile defaults to default safe auto-approve rules")
        expect(defaults.autoApproveRules.ownFileReads, "own-file reads safe rule is on by default")
        expect(!defaults.autoApproveRules.readOnlyShell, "read-only shell safe rule is opt-in")
        expect(!defaults.autoApproveRules.readOnlyBrowser, "read-only browser safe rule is opt-in")
        expect(defaults.autoApproveRules.webSearch, "web search safe rule is on by default")
        expect(defaults.alwaysAllow.isEmpty, "profile always-allow starts empty")
        expect(defaults.toolsOff.isEmpty, "profile tools-off starts empty")
        expect(defaults.pausedAt == nil && !defaults.isPaused, "profile starts unpaused")
        expect(defaults.title.isEmpty, "profile title defaults empty")
        expect(defaults.description.isEmpty, "profile description defaults empty")
        expect(defaults.playbooks.isEmpty, "profile playbooks default empty")
        expect(defaults.maxThreads == nil, "profile maxThreads defaults nil")
        expect(defaults.visibility == .public, "non-private profile visibility is public")
        expect(BotProfile(name: "Priv", isPrivate: true).visibility == .private, "private profile visibility is private")

        // Old persisted JSON has none of the new keys: decoding must fill defaults.
        let legacy = LegacyBotProfileRecord(
            id: "legacy-bot",
            name: "Legacy",
            icon: "🤖",
            roleSummary: "Old profile",
            isMain: false,
            isPrivate: true,
            executionTarget: .localIOS,
            toolPolicy: .default,
            createdAt: Date(timeIntervalSince1970: 1_600_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_600_000_100)
        )
        let legacyData = try JSONEncoder().encode(legacy)
        let decodedLegacy = try JSONDecoder().decode(BotProfile.self, from: legacyData)
        expect(decodedLegacy.id == "legacy-bot" && decodedLegacy.name == "Legacy", "legacy profile keeps old fields")
        expect(decodedLegacy.approvalMode == .full, "legacy profile missing approvalMode defaults to full")
        expect(decodedLegacy.autoApproveRules == .default, "legacy profile missing rules defaults safely")
        expect(decodedLegacy.alwaysAllow.isEmpty, "legacy profile missing alwaysAllow defaults empty")
        expect(decodedLegacy.toolsOff.isEmpty, "legacy profile missing toolsOff defaults empty")
        expect(decodedLegacy.pausedAt == nil && !decodedLegacy.isPaused, "legacy profile missing pausedAt is unpaused")
        expect(decodedLegacy.title.isEmpty && decodedLegacy.description.isEmpty, "legacy profile missing metadata defaults empty")
        expect(decodedLegacy.playbooks.isEmpty && decodedLegacy.maxThreads == nil, "legacy profile missing metadata defaults nil/empty")

        // New fields survive an encode/decode round-trip and participate in equality.
        let pauseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let full = BotProfile(
            id: "roundtrip-bot",
            name: "Round Trip",
            icon: "🤖",
            roleSummary: "Round-trip",
            isPrivate: true,
            createdAt: Date(timeIntervalSince1970: 1_600_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_600_000_100),
            approvalMode: .auto,
            autoApproveRules: BotAutoApproveRules(
                ownFileReads: true,
                readOnlyShell: true,
                readOnlyBrowser: false,
                webSearch: true
            ),
            alwaysAllow: ["shell_execute", "mcp__*__read_*"],
            toolsOff: ["browser_use"],
            pausedAt: pauseDate,
            title: "Subtitle",
            description: "Longer description",
            playbooks: ["Daily", "Ops"],
            maxThreads: 3
        )
        let roundTripData = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(BotProfile.self, from: roundTripData)
        expect(roundTripped == full, "profile with new fields round-trips equal")
        expect(roundTripped.approvalMode == .auto, "round-trip preserves approvalMode")
        expect(roundTripped.autoApproveRules == full.autoApproveRules, "round-trip preserves autoApproveRules")
        expect(roundTripped.alwaysAllow == full.alwaysAllow, "round-trip preserves alwaysAllow")
        expect(roundTripped.toolsOff == full.toolsOff, "round-trip preserves toolsOff")
        expect(roundTripped.pausedAt == pauseDate && roundTripped.isPaused, "round-trip preserves pause state")
        expect(roundTripped.title == "Subtitle" && roundTripped.description == "Longer description", "round-trip preserves metadata")
        expect(roundTripped.playbooks == ["Daily", "Ops"] && roundTripped.maxThreads == 3, "round-trip preserves playbooks/maxThreads")

        // Unknown persisted approval mode fails closed to Ask; missing rules keys use defaults.
        let invalidMode = try JSONDecoder().decode(BotApprovalMode.self, from: Data("\"bogus\"".utf8))
        expect(invalidMode == .ask, "unknown approvalMode fails closed to ask")
        let validMode = try JSONDecoder().decode(BotApprovalMode.self, from: Data("\"auto\"".utf8))
        expect(validMode == .auto, "known approvalMode decodes from upstream raw string")
        let partialRules = try JSONDecoder().decode(BotAutoApproveRules.self, from: Data("{\"readOnlyShell\":true}".utf8))
        expect(partialRules.ownFileReads && partialRules.readOnlyShell, "partial rules JSON uses per-field defaults")
        expect(!partialRules.readOnlyBrowser && partialRules.webSearch, "partial rules JSON keeps other defaults")
    }

    // MARK: - Approval policy

    private static func runApprovalChecks(expect: (Bool, String) -> Void) throws {
        // Normalization, validation, matching, and 200-entry cap.
        expect(BotApprovalPolicy.normalizeAlwaysAllowEntry("  Shell_Execute ") == "shell_execute", "always-allow entry trims and lowercases")
        expect(BotApprovalPolicy.normalizeAlwaysAllowEntry("") == nil, "empty always-allow entry is invalid")
        expect(BotApprovalPolicy.normalizeAlwaysAllowEntry("bad entry") == nil, "whitespace inside entry is invalid")
        expect(BotApprovalPolicy.validateAlwaysAllowEntry(String(repeating: "a", count: 129)) == .tooLong, "overlong entry is rejected")
        expect(BotApprovalPolicy.matchesToolPattern("shell_execute", toolName: "Shell_Execute"), "exact tool matching is case-insensitive")
        expect(BotApprovalPolicy.matchesToolPattern("mcp__*__send*", toolName: "mcp__gmail__send_message"), "MCP wildcard pattern matches full tool name")
        expect(BotApprovalPolicy.matchesToolPattern("send_*", toolName: "mcp__gmail__send_message"), "pattern can match bare MCP tool name")
        expect(!BotApprovalPolicy.matchesToolPattern("send_*", toolName: "mcp__gmail__read_message"), "non-matching pattern does not match")
        expect(BotApprovalPolicy.matchesToolPattern("*", toolName: "anything"), "star matches any tool")
        expect(BotApprovalPolicy.matchesToolPattern("read_?", toolName: "read_a"), "question mark matches one character")

        var list: [String] = []
        for index in 0..<BotApprovalPolicy.maxAlwaysAllowEntries {
            switch BotApprovalPolicy.addAlwaysAllowEntry("tool_\(index)", to: list) {
            case .success(let next):
                list = next
            case .failure(let error):
                expect(false, "unexpected add failure at \(index): \(error)")
            }
        }
        expect(list.count == 200, "always-allow list accepts 200 entries")
        switch BotApprovalPolicy.addAlwaysAllowEntry("tool_200", to: list) {
        case .failure(.capReached):
            break
        default:
            expect(false, "201st always-allow entry is rejected at cap")
        }
        switch BotApprovalPolicy.addAlwaysAllowEntry(" TOOL_0 ", to: list) {
        case .failure(.duplicate):
            break
        default:
            expect(false, "duplicate always-allow entry is rejected")
        }
        expect(list.count == 200, "refused adds never drop existing grants")
        let normalizedFromMany = BotApprovalPolicy.normalizedAlwaysAllowList((0..<205).map { "T\($0)" })
        expect(normalizedFromMany.count == 200, "normalized list is capped at 200")
        let normalized = BotApprovalPolicy.normalizedAlwaysAllowList([" A ", "a", "b", "", "c d"])
        expect(normalized == ["a", "b"], "normalized list trims, dedupes, and drops invalid entries")
        let encodedAllow = try BotApprovalPolicy.encodeAlwaysAllow([" A ", "a", "B"])
        let decodedAllow = try BotApprovalPolicy.decodeAlwaysAllow(encodedAllow)
        expect(decodedAllow == ["a", "b"], "always-allow JSON helpers normalize on encode and decode")

        let defaultAuto = makeProfile(mode: .auto)

        // Safe reads and own-file boundary.
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_read", args: ["path": "notes.txt"], profile: defaultAuto) == .allow,
            "relative own file read is auto-approved"
        )
        let ownReadAssessment = BotApprovalPolicy.assess(
            toolName: "file_read",
            args: ["path": "notes.txt"],
            profile: defaultAuto
        )
        expect(ownReadAssessment.reason == .ownFilesRead, "own file read reports own-files reason")
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_read", args: ["path": "/etc/passwd"], profile: defaultAuto) == .ask,
            "absolute outside-workspace file read asks"
        )
        let rooted = BotApprovalContext(workspaceRoots: ["/var/psyche/workspaces/check-bot"])
        expect(
            BotApprovalPolicy.evaluate(
                toolName: "file_read",
                args: ["path": "/var/psyche/workspaces/check-bot/SOUL.md"],
                profile: defaultAuto,
                context: rooted
            ) == .allow,
            "file read inside workspace root is allowed"
        )
        expect(
            BotApprovalPolicy.evaluate(
                toolName: "file_read",
                args: ["path": "/var/psyche/workspaces/check-bot/../secret"],
                profile: defaultAuto,
                context: rooted
            ) == .ask,
            "traversal outside workspace root asks"
        )

        // Below Full access, writes/destructive/unknown ask unless edits mode
        // is auto-accepting files or the person saved an always-allow grant.
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_write", args: ["path": "notes.txt"], profile: defaultAuto) == .ask,
            "file write asks in auto mode"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_edit", args: ["path": "notes.txt"], profile: defaultAuto) == .ask,
            "file edit asks in auto mode"
        )
        let allSafeRules = BotAutoApproveRules(
            ownFileReads: true,
            readOnlyShell: true,
            readOnlyBrowser: true,
            webSearch: true
        )
        for mode in [BotApprovalMode.ask, .auto, .custom] {
            let profile = makeProfile(mode: mode, rules: allSafeRules)
            expect(
                BotApprovalPolicy.evaluate(toolName: "file_write", args: ["path": "notes.txt"], profile: profile) == .ask,
                "\(mode.rawValue): file write asks without explicit always-allow"
            )
            expect(
                BotApprovalPolicy.evaluate(toolName: "rm", args: [:], profile: profile) == .ask,
                "\(mode.rawValue): unknown/destructive tool asks without always-allow"
            )
        }

        // Auto-accept edits approves file writes/edits and nothing else.
        let editsProfile = makeProfile(mode: .edits, rules: allSafeRules)
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_write", args: ["path": "notes.txt"], profile: editsProfile) == .allow,
            "edits mode auto-approves file writes"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_edit", args: ["path": "notes.txt"], profile: editsProfile) == .allow,
            "edits mode auto-approves file edits"
        )
        let editsAssessment = BotApprovalPolicy.assess(
            toolName: "file_edit",
            args: ["path": "notes.txt"],
            profile: editsProfile
        )
        expect(editsAssessment.reason == .fileEdit, "edits mode reports the file-edit reason")
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "rm -rf notes.txt"], profile: editsProfile) == .ask,
            "edits mode still asks before destructive shell commands"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "mcp__gmail__send_message", args: [:], profile: editsProfile) == .ask,
            "edits mode still asks before network sends"
        )

        // Ask mode: safe reads only; always-allow grants still work.
        let askProfile = makeProfile(mode: .ask)
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_read", args: ["path": "notes.txt"], profile: askProfile) == .allow,
            "ask mode still allows own file reads"
        )
        expect(
            BotApprovalPolicy.evaluate(
                toolName: "shell_execute",
                args: ["command": "ls -la"],
                profile: makeProfile(
                    mode: .ask,
                    rules: BotAutoApproveRules(ownFileReads: true, readOnlyShell: true, readOnlyBrowser: true, webSearch: true)
                )
            ) == .ask,
            "ask mode does not auto-approve read-only shell"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_write", args: ["path": "notes.txt"], profile: makeProfile(mode: .ask, alwaysAllow: ["file_write"])) == .allow,
            "explicit always-allow permits a write in ask mode"
        )

        // Shell safe classifier: opt-in read-only commands only.
        let shellAuto = makeProfile(
            mode: .auto,
            rules: BotAutoApproveRules(
                ownFileReads: true,
                readOnlyShell: true,
                readOnlyBrowser: false,
                webSearch: true
            )
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "ls -la"], profile: shellAuto) == .allow,
            "ls is a read-only shell command"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "cat notes.txt"], profile: shellAuto) == .allow,
            "cat is a read-only shell command"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "head -n 5 notes.txt"], profile: shellAuto) == .allow,
            "head -n is a read-only shell command"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "wc -l notes.txt"], profile: shellAuto) == .allow,
            "wc is a read-only shell command"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "grep -n foo notes.txt"], profile: shellAuto) == .allow,
            "grep is a read-only shell command"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "sed -n '1,5p' notes.txt"], profile: shellAuto) == .allow,
            "sed print-only script is read-only"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "rm -rf notes.txt"], profile: shellAuto) == .ask,
            "rm is never auto-approved"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "cat notes.txt > out.txt"], profile: shellAuto) == .ask,
            "shell redirection is never auto-approved"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "ls && rm notes.txt"], profile: shellAuto) == .ask,
            "shell command chaining is never auto-approved"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "sed -i 's/a/b/' notes.txt"], profile: shellAuto) == .ask,
            "in-place sed is never auto-approved"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "cat /etc/passwd"], profile: shellAuto) == .ask,
            "absolute shell path outside roots asks"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "cat notes.txt"], profile: makeProfile(mode: .auto)) == .ask,
            "read-only shell is opt-in, default rule asks"
        )
        expect(
            BotApprovalPolicy.evaluate(
                toolName: "shell_execute",
                args: ["command": "cat /var/psyche/workspaces/check-bot/notes.txt"],
                profile: shellAuto,
                context: rooted
            ) == .allow,
            "absolute shell path inside workspace root is allowed"
        )

        // Browser read-only actions and web search.
        let browserAuto = makeProfile(
            mode: .auto,
            rules: BotAutoApproveRules(
                ownFileReads: true,
                readOnlyShell: false,
                readOnlyBrowser: true,
                webSearch: true
            )
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "browser_use", args: ["action": "get_text"], profile: browserAuto) == .allow,
            "read-only browser action is allowed when opted in"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "browser_use", args: ["action": "navigate", "url": "https://example.com"], profile: browserAuto) == .allow,
            "http(s) navigate is read-only browser action"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "browser_use", args: ["action": "navigate", "url": "file:///etc/passwd"], profile: browserAuto) == .ask,
            "local file navigate asks"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "browser_use", args: ["action": "execute_js", "script": "fetch('/x')"], profile: browserAuto) == .ask,
            "browser execute_js is not auto-approved"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "browser_use", args: ["action": "get_text"], profile: defaultAuto) == .ask,
            "read-only browser actions are opt-in"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "web_search", args: ["query": "swift"], profile: defaultAuto) == .allow,
            "web search is auto-approved in auto mode"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "web_search", args: ["query": "swift"], profile: makeProfile(mode: .auto, rules: BotAutoApproveRules(ownFileReads: true, readOnlyShell: false, readOnlyBrowser: false, webSearch: false))) == .ask,
            "web search respects its safe rule toggle"
        )

        // Full access is upstream's literal grant: every residual permission
        // request is auto-approved, including writes, destructive commands,
        // network sends, and sandbox widening.
        let full = makeProfile(
            mode: .full,
            rules: BotAutoApproveRules(ownFileReads: false, readOnlyShell: false, readOnlyBrowser: false, webSearch: false)
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "ls"], profile: full) == .allow,
            "full access auto-approves read-only safe operations regardless of toggles"
        )
        let fullWrite = BotApprovalPolicy.assess(
            toolName: "file_write",
            args: ["path": "notes.txt"],
            profile: full
        )
        expect(fullWrite.decision == .allow && fullWrite.reason == .fullAccess, "full access auto-approves writes with the full-access reason")
        expect(
            BotApprovalPolicy.evaluate(toolName: "file_edit", args: ["path": "notes.txt"], profile: full) == .allow,
            "full access auto-approves file edits"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "shell_execute", args: ["command": "rm -rf notes.txt"], profile: full) == .allow,
            "full access auto-approves destructive shell commands"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "mcp__gmail__send_message", args: [:], profile: full) == .allow,
            "full access auto-approves network sends"
        )
        let fullExplicit = BotApprovalPolicy.assess(
            toolName: "file_write",
            args: ["path": "notes.txt"],
            profile: full,
            context: BotApprovalContext(requiresExplicitApproval: true)
        )
        expect(fullExplicit.decision == .allow && fullExplicit.reason == .fullAccess, "full access answers explicit sandbox-widening requests")

        // Network sends and explicit always-allow.
        expect(
            BotApprovalPolicy.evaluate(toolName: "mcp__gmail__send_message", args: [:], profile: defaultAuto) == .ask,
            "MCP send asks by default"
        )
        let grantedSend = makeProfile(mode: .auto, alwaysAllow: ["mcp__*__send_message"])
        expect(
            BotApprovalPolicy.evaluate(toolName: "mcp__gmail__send_message", args: [:], profile: grantedSend) == .allow,
            "explicit wildcard always-allow permits a network send"
        )
        let sendAssessment = BotApprovalPolicy.assess(
            toolName: "mcp__gmail__send_message",
            args: [:],
            profile: grantedSend
        )
        expect(sendAssessment.reason == .alwaysAllowed, "always-allow reason is reported")

        // Questions always wait for a person, even with wildcard grants/full access.
        let allGranted = makeProfile(mode: .full, alwaysAllow: ["*"])
        for askTool in ["user_ask", "ask_user", "mcp__server__AskUserQuestion"] {
            let assessment = BotApprovalPolicy.assess(toolName: askTool, args: [:], profile: allGranted)
            expect(assessment.decision == .ask && assessment.reason == .asksPerson, "\(askTool) always reaches a person")
        }

        // toolsOff denies even with full access and always-allow; explicit
        // approval context asks below Full access and blocks saved grants too.
        let off = makeProfile(mode: .full, alwaysAllow: ["shell_execute"], toolsOff: ["shell_*"])
        let offAssessment = BotApprovalPolicy.assess(toolName: "shell_execute", args: ["command": "ls"], profile: off)
        expect(offAssessment.decision == .deny && offAssessment.reason == .toolDisabled, "toolsOff denies tool calls")
        let explicitContext = BotApprovalContext(requiresExplicitApproval: true)
        let explicitAssessment = BotApprovalPolicy.assess(
            toolName: "file_write",
            args: ["path": "notes.txt"],
            profile: makeProfile(mode: .auto, alwaysAllow: ["file_write"]),
            context: explicitContext
        )
        expect(explicitAssessment.decision == .ask && explicitAssessment.reason == .explicitApprovalRequired, "requiresExplicitApproval blocks grants below full access")

        // Local memory read is a safe read in non-ask modes.
        expect(
            BotApprovalPolicy.evaluate(toolName: "memory_get", args: [:], profile: defaultAuto) == .allow,
            "memory_get is allowed as a safe local read in auto mode"
        )
        expect(
            BotApprovalPolicy.evaluate(toolName: "memory_get", args: [:], profile: askProfile) == .ask,
            "ask mode asks before memory_get"
        )
    }

    // MARK: - Pause policy

    private static func runPauseChecks(expect: (Bool, String) -> Void) {
        var profile = BotProfile(name: "Pause Check")
        expect(!profile.isPaused && !BotPausePolicy.isPaused(profile), "new profile starts unpaused")
        expect(BotPausePolicy.canAcceptMessage(profile) == .allowed, "unpaused accepts messages")
        expect(BotPausePolicy.canFireRoutine(profile) == .allowed, "unpaused fires routines")
        expect(BotPausePolicy.canStartHandoff(profile) == .allowed, "unpaused accepts handoffs")
        expect(BotPausePolicy.canRunRoomMember(profile) == .allowed, "unpaused runs room member turns")
        expect(BotPausePolicy.canServeAPI(profile) == .allowed, "unpaused serves API requests")
        expect(BotPausePolicy.apiResponse(for: profile) == nil, "unpaused API has no held response")

        let pauseDate = Date(timeIntervalSince1970: 1_700_000_000)
        expect(BotPausePolicy.pause(&profile, at: pauseDate), "pause changes unpaused profile")
        expect(profile.pausedAt == pauseDate && profile.isPaused, "pause stores timestamp")
        expect(!BotPausePolicy.pause(&profile, at: pauseDate.addingTimeInterval(60)), "second pause is idempotent")
        expect(profile.pausedAt == pauseDate, "second pause preserves original timestamp")

        expect(BotPausePolicy.canFireRoutine(profile) == .skipped(.paused), "paused routine is skipped quietly")
        expect(BotPausePolicy.canRunRoomMember(profile) == .skipped(.paused), "paused room member is skipped quietly")
        expect(BotPausePolicy.canStartHandoff(profile) == .refused(.paused), "paused handoff is refused")
        expect(BotPausePolicy.canAcceptMessage(profile) == .refused(.paused), "paused message is refused")
        expect(BotPausePolicy.canServeAPI(profile) == .refused(.paused), "paused API request is refused")
        expect(BotPausePolicy.canAcceptMessage(profile).reason == .paused, "refused message carries paused reason")
        expect(
            BotPausePolicy.refusalMessage(for: BotPausePolicy.canAcceptMessage(profile), gate: .message) == BotPausePolicy.pausedMessage,
            "paused message includes guidance to resume"
        )
        expect(BotPausePolicy.pausedMessage.contains("paused") && BotPausePolicy.pausedMessage.contains("Resume"), "paused message explains state and resume")
        expect(BotPausePolicy.refusalMessage(for: BotPausePolicy.canFireRoutine(profile), gate: .routine) == nil, "routine skip has no delivered refusal text")
        expect(BotPausePolicy.refusalMessage(for: BotPausePolicy.canStartHandoff(profile), gate: .handoff) == BotPausePolicy.handoffRefusalMessage, "handoff refusal is told paused")

        let apiResponse = BotPausePolicy.apiResponse(for: profile)
        expect(apiResponse?.httpStatus == 409, "paused API returns 409")
        expect(apiResponse?.code == "bot_held", "paused API returns bot_held code")
        expect(apiResponse?.message == BotPausePolicy.pausedMessage, "paused API message explains pause")

        expect(BotPausePolicy.shouldStopRunningWork(wasPaused: false, isPaused: true), "pausing stops running work immediately")
        expect(!BotPausePolicy.shouldStopRunningWork(wasPaused: true, isPaused: true), "already-paused profile does not trigger another stop")
        expect(!BotPausePolicy.shouldStopRunningWork(wasPaused: true, isPaused: false), "resuming does not stop work")
        expect(
            BotPausePolicy.pausedAt(afterSetting: true, existing: pauseDate, at: pauseDate.addingTimeInterval(5)) == pauseDate,
            "pause toggle keeps existing pause date"
        )
        expect(
            BotPausePolicy.pausedAt(afterSetting: true, existing: nil, at: pauseDate) == pauseDate,
            "new pause uses supplied date"
        )
        expect(BotPausePolicy.pausedAt(afterSetting: false, existing: pauseDate) == nil, "resume toggle clears pause date")

        expect(BotPausePolicy.resume(&profile), "resume changes paused profile")
        expect(profile.pausedAt == nil && !profile.isPaused, "resume clears timestamp")
        expect(!BotPausePolicy.resume(&profile), "second resume is idempotent")
        expect(BotPausePolicy.canAcceptMessage(profile) == .allowed, "resumed profile accepts messages")
        expect(BotPausePolicy.canFireRoutine(profile) == .allowed, "resumed profile fires routines")
        expect(BotPausePolicy.canStartHandoff(profile) == .allowed, "resumed profile accepts handoffs")
        expect(BotPausePolicy.apiResponse(for: profile) == nil, "resumed API is no longer held")
    }
}
